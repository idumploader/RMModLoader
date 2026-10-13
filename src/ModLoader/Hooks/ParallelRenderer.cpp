#include "ParallelRenderer.hpp"
#include "Renderer/MemoryBudget.hpp"
#include "Renderer/SurfaceResources.hpp"
#include "Renderer/SnapshotReplay.hpp"
#include "Renderer/WorkerQueue.hpp"
#include "MapFrameProbe.hpp"
#include "RenderIntegration.hpp"
#include "ViewportEffectsHooks.hpp"
#include "HRFixHooks.hpp"
#include "SteamOverlayHooks.hpp"
#include "../ModLoader.hpp"
#include "../RMGlobal.hpp"
#include "../Hook.hpp"

#include <chrono>
#include <atomic>
#include <array>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <cmath>
#include <limits>

namespace rm_modloader {
namespace {
    using Clock = std::chrono::steady_clock;
    using renderer::OwnedSurface;
    using renderer::SharedSurface;
    using renderer::make_surface;
    using renderer::pixels;
    using renderer::stride;
    RubyValue viewport_class, bitmap_class;
    // A worker must not suppress effects on the game's concurrent render walk.
    thread_local bool drawing = false;
    constexpr size_t max_nodes = 8192;
    using renderer::default_pixel_limit_mib;
    using renderer::pixel_limit_mib;
    using renderer::max_pixel_bytes;
    using renderer::renderer_bytes;
    using renderer::renderer_peak_bytes;
    using renderer::SnapshotCapacity;
    using renderer::MemoryCharge;
    constexpr size_t max_table_bytes = 64 * 1024 * 1024;
    bool tilemap_hrfix = false;
    using renderer::TileSpriteSnapshot;
    using renderer::tile_vtable;
    using renderer::plane_vtable;

    OwnedSurface rotation_scratch;
    DWORD owner_thread = 0;
    struct FrameState {
        int mode = 0;
        uint64_t submits=0, collects=0, checks=0;
        uint64_t repeats=0;
        SharedSurface presented;
        bool validation=false;
        double age_ms=0;
        Clock::time_point last_present{};
        uint64_t intervals=0, intervals_over25=0, intervals_over40=0, skipped=0;
        double interval_ms=0, interval_max_ms=0;
        double submit_ms=0, wait_ms=0, copy_ms=0, worker_ms=0;
        std::string error;
        bool fallback=false;
        uint64_t fallbacks=0;
        bool capacity_fallback=false;
        Clock::time_point retry_at{};
        unsigned capacity_backoff_ms=100;
    } frames;
    SharedSurface strip_canvas;
    SharedSurface last_screen_frame, last_live_canvas;
    Surface* last_borrowed_surface=nullptr;
    bool last_frame_enabled=false, last_frame_valid=false;
    int last_frame_rows=0;
    uint64_t last_frame_copies=0, last_frame_hits=0;
    double last_frame_capture_ms=0, last_frame_read_ms=0;
    bool presentation_active=false, strip_checked=false, strip_ready=false;
    uint64_t strip_frames=0, strip_copies=0;
    uint64_t strip_checks=0;
    struct LiveViewportEffect : std::runtime_error {
        LiveViewportEffect() : std::runtime_error("Custom ViewportEffects require live rendering") {}
    };
    int optimization = 0; // 0: baseline, 1: source cache, 2: cache + target pool
    renderer::SurfaceCache surface_cache;
    uint64_t target_reuses=0;
    void clear_surface_cache() { surface_cache.clear(); }
    void invalidate_surface(Surface* source) {
        if (GetCurrentThreadId()==owner_thread) surface_cache.invalidate(source);
    }
    BOOL (__cdecl* original_bitmap_changed)(void*);
    void invalidate_last_borrow(Surface* source) {
        if (GetCurrentThreadId()==owner_thread && source && source==last_borrowed_surface) {
            last_borrowed_surface=nullptr; last_frame_valid=false;
        }
    }
    BOOL __cdecl bitmap_changed(void* wrapper) {
        invalidate_last_borrow(at_address<Surface*>(wrapper,8));
        invalidate_surface(at_address<Surface*>(wrapper, 8));
        return original_bitmap_changed(wrapper);
    }
    RubyValue (__cdecl* original_set_pixel)(RubyValue, RubyValue, RubyValue, RubyValue);
    RubyValue __cdecl set_pixel_hook(RubyValue self, RubyValue x, RubyValue y, RubyValue color) {
        auto* wrapper = get_rb_data_data<unsigned char>(self);
        if (wrapper) invalidate_last_borrow(at_address<Surface*>(wrapper,8));
        if (wrapper) invalidate_surface(at_address<Surface*>(wrapper, 8));
        return original_set_pixel(self, x, y, color);
    }
    struct SurfaceTracking : Surface {
        static void (__thiscall Surface::* original_destroy)();
        static int (__thiscall Surface::* original_init)(int, int);
        static DWORD (__thiscall Surface::* original_release_dc)();
        DWORD __thiscall release_dc_hook() {
            // Native freeze/snap_to_bitmap write through an image DC, bypassing
            // Ruby Bitmap mutation hooks. Drop the cached version after GDI use.
            const auto result=(this->*original_release_dc)();
            if (!presentation_active) invalidate_last_borrow(this);
            invalidate_surface(this);
            return result;
        }
        void __thiscall destroy_hook() {
            invalidate_last_borrow(this);
            invalidate_surface(this);
            (this->*original_destroy)();
        }
        int __thiscall init_hook(int w, int h) {
            invalidate_last_borrow(this);
            invalidate_surface(this);
            return (this->*original_init)(w, h);
        }
    };
    void (__thiscall Surface::* SurfaceTracking::original_destroy)() = nullptr;
    int (__thiscall Surface::* SurfaceTracking::original_init)(int, int) = nullptr;
    DWORD (__thiscall Surface::* SurfaceTracking::original_release_dc)() = nullptr;

    // Never call an engine Sprite destructor on these byte copies: they were
    // not registered with the engine and do not own engine drawlist allocations.
    struct Node {
        MemoryCharge memory;
        std::unique_ptr<unsigned char[]> data;
        std::vector<Sprite*> children;
        void* container = nullptr; // engine checked-iterator proxy -> copied vector
        Sprite* get() const { return reinterpret_cast<Sprite*>(data.get()); }
    };

    struct Snapshot {
        struct ViewportScale {
            int width=0,height=0;
            OwnedSurface target;
            std::array<unsigned char,0x38> attributes{};
        };
        std::unordered_map<const Sprite*,ViewportScale> viewport_scales;
        struct TileState {
            MemoryCharge memory;
            RxTilemap value{};
            std::vector<int16_t> map, flags, flash;
        };
        std::unordered_map<const RxTilemap*, std::unique_ptr<TileState>> tilemaps;
        std::vector<std::unique_ptr<Node>> nodes;
        std::unordered_map<Surface*, SharedSurface> surfaces;
        bool source_tree;
        explicit Snapshot(bool sources = false) : source_tree(sources) {}
        std::unordered_set<const Sprite*> visited;
        Sprite parent{}; // non-null ancestor marker for a detached viewport root
        size_t pixel_bytes = 0;
        size_t node_bytes = 0;
        size_t table_bytes = 0;

        RxTilemap* copy_tilemap(const RxTilemap* source) {
            if (!source) throw std::runtime_error("Missing Tilemap state");
            auto found = tilemaps.find(source);
            if (found != tilemaps.end()) return &found->second->value;
            auto owned = std::make_unique<TileState>();
            auto* state = owned.get();
            state->memory.add(sizeof(TileState));
            state->value = *source;
            auto& copy = state->value;
            copy.viewport = nullptr;
            copy.tilemap_sprite8 = copy.tilemap_spriteC = nullptr;
            auto table_copy = [&](const int16_t* data, size_t count, std::vector<int16_t>& target) -> int16_t* {
                if (!data) return nullptr;
                if (count > (max_table_bytes-table_bytes)/sizeof(int16_t))
                    throw std::runtime_error("Snapshot exceeds 64 MiB of Tilemap tables");
                state->memory.add(count*sizeof(int16_t));
                target.assign(data, data+count);
                table_bytes += count*sizeof(int16_t);
                return target.data();
            };
            auto cells = [](DWORD w, DWORD h, DWORD d) -> size_t {
                if (!w || !h || !d || w > 16384 || h > 16384 || d > 16)
                    throw std::runtime_error("Unsupported Tilemap table dimensions");
                const uint64_t count = uint64_t(w)*h*d;
                if (count > max_table_bytes/2) throw std::runtime_error("Oversized Tilemap table");
                return size_t(count);
            };
            if (source->map_data && source->depth < 4)
                throw std::runtime_error("Tilemap map_data must have at least four layers");
            copy.map_data = table_copy(source->map_data, source->map_data ? cells(source->width,source->height,source->depth) : 0, state->map);
            copy.flags = table_copy(source->flags, source->flags_count, state->flags);
            if (!copy.flags) copy.flags_count = 0;
            const auto* flash = source->flash_data;
            copy.flash_data = table_copy(flash, flash ? cells(source->flash_data_width,source->flash_data_height,source->flash_data_depth) : 0, state->flash);
            for (int i=0; i<9; ++i) copy.tilesets_surfaces[i] = copy_surface(source->tilesets_surfaces[i]);
            tilemaps.emplace(source, std::move(owned));
            node_bytes += sizeof(TileState);
            return &state->value;
        }

        Surface* copy_surface(Surface* source) {
            if (!source) return nullptr;
            auto found = surfaces.find(source);
            if (found != surfaces.end()) return found->second.get();
            const auto* info = source->info.bitmap;
            if (!info || info->bmiHeader.biBitCount != 32 || info->bmiHeader.biCompression != BI_RGB)
                throw std::runtime_error("Only 32-bit BI_RGB surfaces are supported");
            const int w = info->bmiHeader.biWidth, h = info->bmiHeader.biHeight;
            if (w <= 0 || h <= 0 || w > 16384 || h > 16384)
                throw std::runtime_error("Unsupported surface dimensions/orientation");
            const size_t bytes = size_t(w) * size_t(h) * 4;
            if (bytes > max_pixel_bytes - pixel_bytes)
                throw SnapshotCapacity();
            auto shared=surface_cache.copy(source,source_tree,optimization!=0);
            auto* result=shared.get();
            surfaces.emplace(source,std::move(shared));
            pixel_bytes += bytes;
            return result;
        }

        Sprite* copy_node(const Sprite* source, Sprite* ancestor, unsigned depth = 0) {
            if (!source || depth > 64 || nodes.size() >= max_nodes || !visited.insert(source).second)
                throw std::runtime_error("Invalid, cyclic or oversized render tree");
            const auto vt = reinterpret_cast<uintptr_t>(source->vftable) - reinterpret_cast<uintptr_t>(rgss_module);
            size_t bytes;
            int source_width=0,source_height=0;
            switch (vt) {
            case 0x22f24c:
                if (depth || source != (*rgss_game)->screen)
                    throw std::runtime_error("Screen is only supported as the frame root");
                // Only slots 9 (clear background) and 10 (no-op) are used.
                // Never call the engine destructor or presentation methods.
                bytes = sizeof(Screen);
                break;
            case 0x1a9220:
                bytes = sizeof(RxViewport);
                if (viewport_has_custom_effect(source) &&
                    !viewport_snapshot_source_size(source,source_width,source_height))
                    throw LiveViewportEffect();
                break;
            case 0x1a8b78:
                bytes = sizeof(RxSprite);
                if (static_cast<const RxSprite*>(source)->angle != 0.0 && at_address<DWORD>(const_cast<Sprite*>(source),0x150)) {
                    // Native rotation preparation reads the live viewport registry.
                    // Execute it on the owner only, before copying the sprite.
                    if (!rotation_scratch) {
                        rotation_scratch=make_surface(1,1);
                    }
                    using Render = int (__thiscall*)(Sprite*,Surface*,RECT*);
                    auto render=reinterpret_cast<Render*>(source->vftable)[9];
                    RECT clip{0,0,1,1};
                    render(const_cast<Sprite*>(source),rotation_scratch.get(),&clip);
                }
                break;
            case 0x22f3cc: bytes = sizeof(SurfaceSprite); break;
            case 0x1a91ec: bytes = sizeof(TileSpriteSnapshot); break;
            case 0x1a8b40: bytes = sizeof(RxPlane); break;
            default:
                throw std::runtime_error("Unsupported node vtable RVA " + std::to_string(vt));
            }
            auto owned = std::make_unique<Node>();
            auto* node = owned.get();
            node->memory.add(bytes+sizeof(Node));
            node->data = std::make_unique<unsigned char[]>(bytes);
            std::memcpy(node->data.get(), source, vt == 0x1a91ec ? sizeof(RxTilemapSprite) : bytes);
            nodes.push_back(std::move(owned));
            node_bytes += bytes;
            auto* copy = node->get();
            copy->ancestor = ancestor;
            std::array<unsigned char,0x38> scale_attrs{};
            if (source_width>0 && viewport_snapshot_source_size(source,source_width,source_height,scale_attrs.data())) {
                const int64_t w=int64_t(copy->rect.left)+source_width;
                const int64_t h=int64_t(copy->rect.top)+source_height;
                if (copy->rect.left<0 || copy->rect.top<0 || w<=0 || h<=0 ||
                    w>16384 || h>16384)
                    throw std::runtime_error("Unsupported scaled viewport bounds");
                if (w*h>int64_t((max_pixel_bytes-pixel_bytes)/4))
                    throw SnapshotCapacity();
                pixel_bytes+=size_t(w*h)*4;
                auto target=make_surface(int(w),int(h));
                viewport_scales.emplace(copy,ViewportScale{source_width,source_height,std::move(target),scale_attrs});
            }

            const uintptr_t begin = reinterpret_cast<uintptr_t>(source->child_begin);
            const uintptr_t end = reinterpret_cast<uintptr_t>(source->child_end);
            if (end < begin || (end - begin) % sizeof(Sprite*) ||
                (end - begin) / sizeof(Sprite*) > max_nodes || (!begin && end))
                throw std::runtime_error("Invalid child range");
            const size_t count = (end - begin) / sizeof(Sprite*);
            node->memory.add((count+1)*sizeof(Sprite*));
            // Keep a real address even for an empty range (engine iterator checks).
            node->children.resize(count + 1, nullptr);
            for (size_t i = 0; i < count; ++i)
                node->children[i] = copy_node(source->child_begin[i], copy, depth + 1);
            copy->child_begin = node->children.data();
            copy->child_end = copy->child_begin + count;
            // RGSS's old checked vector occupies +78..8F: proxy at +78,
            // begin/end/capacity at +84/+88/+8C. The public Sprite declaration
            // stops before capacity; +8C is gap8C[0] in both supported subclasses.
            node->container = node->data.get() + 0x78;
            at_address<void*>(copy, 0x78) = &node->container;
            at_address<DWORD>(copy, 0x7c) = 0;
            at_address<DWORD>(copy, 0x80) = 0;
            at_address<Sprite**>(copy, 0x8c) = copy->child_end;
            if (vt != 0x1a9220 && vt != 0x22f24c) {
                auto* leaf = static_cast<SurfaceSprite*>(copy);
                leaf->surface90 = copy_surface(leaf->surface90);
                if (vt == 0x1a8b40) {
                    auto* plane=static_cast<RxPlane*>(copy);
                    const auto rect=at_address<RECT>(plane,0x100);
                    const double w=(rect.right-rect.left)*plane->doubleD8;
                    const double h=(rect.bottom-rect.top)*plane->doubleE0;
                    if (!std::isfinite(w) || !std::isfinite(h) || w<0 || h<0 || w>INT_MAX/2 || h>INT_MAX/2)
                        throw std::runtime_error("Unsupported Plane zoom/dimensions");
                    if (source->ancestor && reinterpret_cast<uintptr_t>(source->ancestor->vftable)-reinterpret_cast<uintptr_t>(rgss_module)==0x1a9220) {
                        // Native viewport getters 0x179a0 / 0x179c0, sampled on owner thread.
                        at_address<DWORD>(plane,0xcc) += at_address<DWORD>(source->ancestor,0xa8);
                        at_address<DWORD>(plane,0xd0) += at_address<DWORD>(source->ancestor,0xac);
                    }
                    plane->vftable=reinterpret_cast<SpriteVFTable*>(plane_vtable.data());
                }
                // +AC is part of the draw attributes, not the source bitmap;
                // it is not an owning pointer despite the old RMClasses name.
                if (vt == 0x1a8b78) {
                    auto* cache=at_address<Surface*>(copy,0x14c);
                    if (static_cast<RxSprite*>(copy)->angle!=0.0 && cache) {
                        // Native rotation writes bypass Bitmap notifications. Never
                        // reuse a cached version from a previous capture.
                        invalidate_surface(cache);
                        at_address<Surface*>(copy,0x14c)=copy_surface(cache);
                    } else at_address<Surface*>(copy,0x14c)=nullptr;
                    // The worker must never regenerate the cache via live registry.
                    at_address<DWORD>(copy,0x150)=0;
                }
                if (vt == 0x1a91ec) {
                    auto* tile = static_cast<TileSpriteSnapshot*>(copy);
                    const auto* live = static_cast<const RxTilemapSprite*>(source);
                    tile->tilemap = copy_tilemap(live->tilemap);
                    tile->columns = 21; tile->rows = 16;
                    if (tilemap_hrfix) {
                        tile->columns = (tile->rect.right-tile->rect.left)/32+1;
                        tile->rows = (tile->rect.bottom-tile->rect.top)/32+1;
                        if (!is_cut_disabled_map(live->tilemap)) {
                            tile->columns = (std::min)(tile->columns, int(tile->tilemap->width));
                            tile->rows = (std::min)(tile->rows, int(tile->tilemap->height));
                        }
                    }
                    if (tile->columns < 0 || tile->rows < 0 || tile->columns > 127 || tile->rows > 127)
                        throw std::runtime_error("Unsupported Tilemap render bounds");
                    tile->vftable = reinterpret_cast<SpriteVFTable*>(tile_vtable.data());
                }
            }
            return copy;
        }
    };

    std::unique_ptr<Snapshot> snapshot;
    std::string last_error;
    double capture_ms = 0, draw_ms = 0;

    double elapsed(Clock::time_point start) {
        return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
    }

    template<typename T>
    T* native(RubyValue value, RubyValue klass) {
        // Exact classes deliberately: arbitrary T_DATA does not imply the RGSS
        // wrapper layout. The Ruby facade makes this restriction visible.
        if (rb_type(value) != RUBY_T_DATA || reinterpret_cast<RubyRBasic*>(value)->klass != klass)
            throw std::runtime_error("Expected an exact native Viewport/Bitmap instance");
        auto* wrapper = get_rb_data_data<unsigned char>(value);
        if (!wrapper || !at_address<T*>(wrapper, 8))
            throw std::runtime_error("Object has no live native resource");
        return at_address<T*>(wrapper, 8);
    }

    template<typename F>
    RubyValue attempt(F&& action, bool allow_frame_mode = false) {
        try {
            if (frames.mode && !allow_frame_mode)
                throw std::runtime_error("Disable automatic frame mode before manual snapshot operations");
            if (GetCurrentThreadId() != owner_thread)
                throw std::runtime_error("Parallel renderer must run on the game thread");
            last_error.clear();
            action();
            return ruby_true;
        } catch (const std::exception& e) {
            last_error = e.what();
            return ruby_false;
        }
    }

    Sprite* live_root(RubyValue viewport) {
        if (viewport == ruby_nil) {
            if (!*rgss_game || !(*rgss_game)->screen) throw std::runtime_error("No live Screen");
            return (*rgss_game)->screen;
        }
        auto* root = native<RxViewport>(viewport, viewport_class);
        if (at_address<DWORD>(root, 0xcc)) throw std::runtime_error("Viewport is disposed");
        return root;
    }

    // Walk directly into an independently owned Bitmap; save/restore its mutable
    // clip/origin so later Bitmap operations do not inherit walker state.
    thread_local Snapshot* drawing_snapshot=nullptr;
    void draw(Sprite* root, Surface* destination, Snapshot* tree=nullptr) {
        invalidate_surface(destination);
        const auto* info = destination->info.bitmap;
        if (!info || info->bmiHeader.biBitCount != 32 || info->bmiHeader.biWidth <= 0 || info->bmiHeader.biHeight <= 0)
            throw std::runtime_error("Invalid destination bitmap");
        struct Restore {
            Surface* surface;
            int x, y;
            RECT clip;
            bool was_drawing;
            Snapshot* previous;
            ~Restore() {
                surface->left_offset = x; surface->top_offset = y; surface->rect = clip;
                drawing = was_drawing;
                drawing_snapshot=previous;
            }
        } restore{destination, destination->left_offset, destination->top_offset, destination->rect, drawing,drawing_snapshot};
        drawing = tree!=nullptr;
        drawing_snapshot=tree;
        destination->left_offset = destination->top_offset = 0;
        RECT clip{0, 0, info->bmiHeader.biWidth, info->bmiHeader.biHeight};
        destination->rect = clip;
        DWORD origin[2]{};
        int offset[2]{};
        renderer::render_walk(root,destination,origin,offset,&clip);
    }

    struct WorkerJob {
        Clock::time_point captured_at;
        SharedSurface expected;
        std::unique_ptr<Snapshot> tree;
        SharedSurface target;
        MemoryCharge background_memory;
        std::unique_ptr<unsigned char[]> background;
        size_t background_bytes=0;
        unsigned char* target_pixels = nullptr;
        int width = 0, height = 0, pitch = 0, repeats = 0;
        std::atomic<int> completed{0};
        std::atomic<bool> done{false};
        DWORD thread_id = 0;
        uint64_t frame_id = 0;
        bool restore_snapshot = false;
        double render_ms = 0;
        std::string error;
    };
    DWORD last_worker_thread = 0;
    double last_worker_ms = 0;
    int last_worker_repeats = 0;
    uint64_t last_frame_id = 0;
    double last_wait_ms = 0, last_collect_ms = 0, last_submit_ms = 0;
    double original_clear_ms = 0, original_draw_ms = 0, original_total_ms = 0;
    int original_frames = 0;

    void render_worker_job(WorkerJob& work) {
        work.thread_id = GetCurrentThreadId();
        const auto start = Clock::now();
        try {
            for (int i = 0; i < work.repeats; ++i) {
                for (int y = 0; y < work.height; ++y)
                    std::memcpy(work.target_pixels + ptrdiff_t(y) * work.pitch,
                        work.background.get() + size_t(y) * work.width * 4, size_t(work.width) * 4);
                draw(work.tree->nodes.front()->get(), work.target.get(),work.tree.get());
                work.completed.store(i + 1, std::memory_order_relaxed);
            }
        } catch (const std::exception& e) { work.error = e.what(); }
        catch (...) { work.error = "Unknown worker exception"; }
        work.render_ms = elapsed(start);
    }

    using WorkerQueue = renderer::WorkerQueue<WorkerJob, 2>;
    // Explicit lifecycle outside DllMain; never join under the DLL loader lock.
    WorkerQueue* worker_queue = nullptr;
    WorkerQueue& queue() {
        if (!worker_queue) worker_queue = new WorkerQueue(&render_worker_job);
        return *worker_queue;
    }
    void discard_worker() { if (worker_queue) worker_queue->drain(optimization==2); }

    // Reject live-only viewport composition before allocating/copying full-screen
    // targets or drawing the bootstrap frame. Original-map-size scaling also uses
    // these effects and can remain active for the entire scene.
    void check_frame_effects(const Sprite* node, size_t& count, unsigned depth=0) {
        if (!node || depth>64 || ++count>max_nodes)
            throw std::runtime_error("Invalid, cyclic or oversized render tree");
        int width=0,height=0;
        if (viewport_has_custom_effect(node) && !viewport_snapshot_source_size(node,width,height))
            throw LiveViewportEffect();
        const uintptr_t begin=reinterpret_cast<uintptr_t>(node->child_begin);
        const uintptr_t end=reinterpret_cast<uintptr_t>(node->child_end);
        if (end<begin || (end-begin)%sizeof(Sprite*) ||
            (end-begin)/sizeof(Sprite*)>max_nodes || (!begin && end))
            throw std::runtime_error("Invalid child range");
        const size_t children=(end-begin)/sizeof(Sprite*);
        for (size_t i=0;i<children;++i) check_frame_effects(node->child_begin[i],count,depth+1);
    }

    std::unique_ptr<Snapshot> capture_tree(RubyValue viewport) {
        auto* root = live_root(viewport);
        auto next = std::make_unique<Snapshot>(true);
        next->copy_node(root, viewport == ruby_nil ? nullptr : &next->parent);
        next->visited.clear();
        return next;
    }

    std::unique_ptr<WorkerJob> prepare_surface_job(Surface* source, int repeats) {
        if (repeats < 1 || repeats > 10000)
            throw std::runtime_error("Worker repeats must be between 1 and 10000");
        auto next = queue().take_recycled(optimization==2);
        Snapshot staging;
        const auto* info = source->info.bitmap;
        if (!info || info->bmiHeader.biBitCount != 32 || info->bmiHeader.biCompression != BI_RGB)
            throw std::runtime_error("Only 32-bit BI_RGB templates are supported");
        if (!next->target || next->width != info->bmiHeader.biWidth || next->height != info->bmiHeader.biHeight) {
            staging.copy_surface(source);
            next->target = std::move(staging.surfaces.at(source));
        } else {
            ++target_reuses;
        }
        next->width = next->target->info.bitmap->bmiHeader.biWidth;
        next->height = next->target->info.bitmap->bmiHeader.biHeight;
        next->pitch = stride(next->target.get());
        next->target_pixels = pixels(next->target.get());
        const size_t background_bytes=size_t(next->width)*next->height*4;
        if (next->background_bytes!=background_bytes) {
            next->background.reset(); next->background_memory.clear(); next->background_bytes=0;
            next->background_memory.add(background_bytes);
            next->background=std::make_unique<unsigned char[]>(background_bytes);
            next->background_bytes=background_bytes;
        }
        const auto* src = pixels(source);
        const int src_pitch = stride(source);
        if (!src || (src_pitch > -next->width * 4 && src_pitch < next->width * 4))
            throw std::runtime_error("Invalid template pixel layout");
        for (int y = 0; y < next->height; ++y)
            std::memcpy(next->background.get() + size_t(y) * next->width * 4,
                src + ptrdiff_t(y) * src_pitch, size_t(next->width) * 4);
        next->repeats = repeats;
        next->completed.store(0);
        next->done.store(false);
        next->thread_id = 0;
        next->render_ms = 0;
        next->error.clear();
        next->restore_snapshot = false;
        next->expected.reset();
        return next;
    }

    std::unique_ptr<WorkerJob> prepare_job(RubyValue bitmap,RubyValue count) {
        return prepare_surface_job(native<Surface>(bitmap,bitmap_class),rb_parse_int(count));
    }

    void submit_screen_job(WorkerQueue& worker,Screen* screen,Surface* dest,
        Clock::time_point submit_start,bool timestamp_capture) {
        auto job=prepare_surface_job(dest,1);
        if (timestamp_capture) job->captured_at=Clock::now();
        job->tree=capture_tree(ruby_nil);
        if (frames.validation && frames.submits<6) {
            Snapshot validation;
            validation.copy_surface(dest);
            job->expected=std::move(validation.surfaces.at(dest));
            draw(screen,job->expected.get());
        }
        worker.enqueue(std::move(job));
        ++frames.submits;
        frames.submit_ms+=elapsed(submit_start);
    }

    RubyValue __cdecl frame_mode_api(RubyValue, RubyValue mode) {
        return attempt([&] {
            const int value=rb_parse_int(mode);
            if (value<0 || value>3) throw std::runtime_error("Expected frame mode 0..3");
            last_borrowed_surface=nullptr;
            last_screen_frame.reset(); last_live_canvas.reset(); last_frame_valid=false;
            frames.mode=0;
            discard_worker(); snapshot.reset();
            frames.presented.reset(); frames.repeats=0; frames.age_ms=0;
            strip_canvas.reset(); strip_checked=strip_ready=false;
            strip_frames=strip_copies=0;
            strip_checks=0;
            if (!value) {
                delete worker_queue; worker_queue=nullptr;
                rotation_scratch.reset(); clear_surface_cache();
            }
            frames.last_present={}; frames.intervals=frames.intervals_over25=frames.intervals_over40=frames.skipped=0;
            frames.interval_ms=frames.interval_max_ms=0;
            frames.submits=frames.collects=frames.checks=0;
            frames.submit_ms=frames.wait_ms=frames.copy_ms=frames.worker_ms=0;
            frames.error.clear();
            frames.fallback=false; frames.fallbacks=0;
            frames.capacity_fallback=false; frames.retry_at={}; frames.capacity_backoff_ms=100;
            frames.mode=value;
        }, true);
    }

    RubyValue __cdecl pixel_limit_get_api(RubyValue) {
        return rb_make_number(pixel_limit_mib);
    }

    RubyValue __cdecl pixel_limit_set_api(RubyValue, RubyValue value) {
        return attempt([&] {
            const int mib=rb_parse_int(value);
            if (mib<32 || mib>512)
                throw std::runtime_error("Expected renderer memory limit 32..512 MiB");
            if (GetCurrentThreadId()!=owner_thread)
                throw std::runtime_error("Renderer memory limit must be changed on the game thread");
            pixel_limit_mib=static_cast<unsigned>(mib);
            max_pixel_bytes=size_t(pixel_limit_mib)*1024*1024;
            if (renderer_bytes.load()>max_pixel_bytes) {
                last_borrowed_surface=nullptr;
                last_screen_frame.reset(); last_live_canvas.reset(); last_frame_valid=false;
                discard_worker();
                frames.presented.reset(); strip_canvas.reset(); snapshot.reset();
                delete worker_queue; worker_queue=nullptr;
                clear_surface_cache(); rotation_scratch.reset();
                strip_checked=strip_ready=false;
            }
            frames.retry_at={}; // a raised limit may allow the next frame immediately
            frames.capacity_backoff_ms=100;
        },true);
    }

    RubyValue __cdecl frame_status_api(RubyValue) {
        const auto report=nlohmann::json{{"mode",frames.mode},{"submits",frames.submits},
            {"collects",frames.collects},{"checks",frames.checks},{"submit_ms",frames.submit_ms},
            {"wait_ms",frames.wait_ms},{"copy_ms",frames.copy_ms},{"worker_ms",frames.worker_ms},
            {"repeated_frames",frames.repeats},{"age_ms",frames.age_ms},
            {"present_intervals",frames.intervals},{"present_interval_ms",frames.interval_ms},
            {"present_interval_max_ms",frames.interval_max_ms},{"present_over25",frames.intervals_over25},
            {"present_over40",frames.intervals_over40},{"skipped_results",frames.skipped},
            {"fallback",frames.fallback},{"fallback_frames",frames.fallbacks},
            {"capacity_fallback",frames.capacity_fallback},{"capacity_backoff_ms",frames.capacity_backoff_ms},
            {"pixel_limit_mib",pixel_limit_mib},
            {"memory_limit_mib",pixel_limit_mib},{"memory_bytes",renderer_bytes.load()},
            {"memory_peak_bytes",renderer_peak_bytes.load()},{"worker_running",worker_queue!=nullptr},
            {"validation",frames.validation},{"strip_frames",strip_frames},{"strip_copies",strip_copies},
            {"strip_checks",strip_checks},
            {"source_copied_bytes",surface_cache.statistics().copied_bytes},{"cache_hits",surface_cache.statistics().hits},{"cache_misses",surface_cache.statistics().misses},
            {"overlay_ready",steam_overlay_ready()},{"overlay_frames",steam_overlay_frame_count()},
            {"overlay_ms",steam_overlay_render_ms()},
            {"error",frames.error}}.dump();
        return rb_str_new(report.data(),static_cast<long>(report.size()));
    }

    RubyValue __cdecl start_api(RubyValue, RubyValue bitmap, RubyValue count) {
        return attempt([&] {
            if (worker_queue && worker_queue->pending()) throw std::runtime_error("Worker result is pending; collect or clear it first");
            if (!snapshot) throw std::runtime_error("No captured snapshot");
            const auto start = Clock::now();
            auto next = prepare_job(bitmap, count);
            auto& worker = queue(); // create thread before moving the synchronous snapshot
            next->restore_snapshot = true;
            next->tree = std::move(snapshot);
            worker.enqueue(std::move(next));
            last_submit_ms = elapsed(start);
        });
    }

    RubyValue __cdecl submit_api(RubyValue, RubyValue viewport, RubyValue bitmap, RubyValue count) {
        return attempt([&] {
            auto& worker = queue();
            if (worker.pending() == WorkerQueue::capacity)
                throw std::runtime_error("Render queue is full (two pending frames)");
            const auto start = Clock::now();
            auto next = prepare_job(bitmap, count);
            next->tree = capture_tree(viewport);
            worker.enqueue(std::move(next));
            last_submit_ms = elapsed(start);
        });
    }

    RubyValue __cdecl collect_api(RubyValue, RubyValue bitmap) {
        return attempt([&] {
            auto* job = worker_queue ? worker_queue->front() : nullptr;
            if (!job) throw std::runtime_error("No worker result");
            auto* destination = native<Surface>(bitmap, bitmap_class);
            const auto* info = destination->info.bitmap;
            if (!info || info->bmiHeader.biBitCount != 32 ||
                info->bmiHeader.biWidth != job->width || info->bmiHeader.biHeight != job->height)
                throw std::runtime_error("Worker destination dimensions must match the template");
            const auto wait_start = Clock::now();
            worker_queue->wait(*job);
            last_wait_ms = elapsed(wait_start);
            if (!job->error.empty()) throw std::runtime_error(job->error);
            const auto copy_start = Clock::now();
            invalidate_surface(destination);
            auto* dest_pixels = pixels(destination);
            const int dest_pitch = stride(destination);
            if (!dest_pixels || (dest_pitch > -job->width * 4 && dest_pitch < job->width * 4))
                throw std::runtime_error("Invalid worker destination pixel layout");
            for (int y = 0; y < job->height; ++y)
                std::memcpy(dest_pixels + ptrdiff_t(y) * dest_pitch,
                    job->target_pixels + ptrdiff_t(y) * job->pitch, size_t(job->width) * 4);
            draw_ms = job->render_ms;
            last_worker_thread = job->thread_id;
            last_worker_ms = job->render_ms;
            last_worker_repeats = job->completed.load(std::memory_order_relaxed);
            last_frame_id = job->frame_id;
            if (job->restore_snapshot) snapshot = std::move(job->tree);
            worker_queue->pop(optimization==2);
            last_collect_ms = elapsed(copy_start);
        });
    }

    RubyValue __cdecl capture_api(RubyValue, RubyValue viewport) {
        return attempt([&] {
            // Failure invalidates the old snapshot; never replay a stale frame.
            discard_worker();
            snapshot.reset();
            capture_ms = draw_ms = 0;
            const auto start = Clock::now();
            auto next = capture_tree(viewport);
            capture_ms = elapsed(start);
            snapshot = std::move(next);
        });
    }

    RubyValue __cdecl draw_api(RubyValue, RubyValue bitmap) {
        return attempt([&] {
            if (!snapshot) throw std::runtime_error("No captured snapshot");
            auto* destination = native<Surface>(bitmap, bitmap_class);
            const auto start = Clock::now();
            draw(snapshot->nodes.front()->get(), destination,snapshot.get());
            draw_ms = elapsed(start);
        });
    }

    RubyValue __cdecl reference_api(RubyValue, RubyValue viewport, RubyValue bitmap) {
        return attempt([&] {
            auto* root = live_root(viewport);
            auto* destination = native<Surface>(bitmap, bitmap_class);
            // Validate the same supported subset before calling any virtual render
            // function on the live tree. Reference rendering must not admit the
            // Rotation-cache writes intentionally excluded from Bitmap version tracking.
            Snapshot validation;
            validation.copy_node(root, viewport == ruby_nil ? nullptr : &validation.parent);
            if (validation.surfaces.find(destination) != validation.surfaces.end())
                throw std::runtime_error("Destination cannot also be a source bitmap");
            draw(root, destination);
        });
    }

    RubyValue __cdecl clear_api(RubyValue) {
        return attempt([] { discard_worker(); snapshot.reset(); capture_ms = draw_ms = 0; });
    }

    // Controlled native benchmark: validation/copying is entirely outside the
    // timer. Ruby cannot change the live tree during this synchronous call.
    RubyValue benchmark_api(RubyValue viewport, RubyValue bitmap, RubyValue count, bool use_snapshot) {
        return attempt([&] {
            if (worker_queue && worker_queue->pending()) throw std::runtime_error("Clear pending frames before benchmarking live rendering");
            const int frames = rb_parse_int(count);
            if (frames < 1 || frames > 10000) throw std::runtime_error("Expected 1..10000 benchmark frames");
            auto* original_root = live_root(viewport);
            if (use_snapshot && !snapshot) throw std::runtime_error("Capture before benchmarking snapshot rendering");
            Sprite* root = use_snapshot ? snapshot->nodes.front()->get() : original_root;
            auto* destination = native<Surface>(bitmap, bitmap_class);
            Snapshot validation;
            validation.copy_node(original_root, viewport == ruby_nil ? nullptr : &validation.parent);
            if (validation.surfaces.find(destination) != validation.surfaces.end())
                throw std::runtime_error("Destination cannot also be a source bitmap");
            using Fill = int (__thiscall*)(Surface*, RECT*, DWORD);
            auto fill = at_offset<Fill>(rgss_module, 0x10c450);
            invalidate_surface(destination);
            // Warm up the live paths and destination before starting the timer.
            fill(destination, nullptr, 0);
            draw(root, destination,use_snapshot ? snapshot.get() : nullptr);
            original_clear_ms = original_draw_ms = 0;
            original_frames = frames;
            const auto begin = Clock::now();
            for (int i = 0; i < frames; ++i) {
                const auto clear_begin = Clock::now();
                fill(destination, nullptr, 0);
                const auto draw_begin = Clock::now();
                original_clear_ms += std::chrono::duration<double, std::milli>(draw_begin - clear_begin).count();
                draw(root, destination,use_snapshot ? snapshot.get() : nullptr);
                original_draw_ms += elapsed(draw_begin);
            }
            original_total_ms = elapsed(begin);
        });
    }

    RubyValue __cdecl original_benchmark_api(RubyValue, RubyValue vp, RubyValue bitmap, RubyValue count) {
        return benchmark_api(vp, bitmap, count, false);
    }
    RubyValue __cdecl snapshot_benchmark_api(RubyValue, RubyValue vp, RubyValue bitmap, RubyValue count) {
        return benchmark_api(vp, bitmap, count, true);
    }

    RubyValue __cdecl optimization_api(RubyValue, RubyValue value) {
        return attempt([&] {
            const int mode = rb_parse_int(value);
            if (mode < 0 || mode > 2) throw std::runtime_error("Expected optimization mode 0..2");
            if (worker_queue && worker_queue->pending()) throw std::runtime_error("Collect or clear pending frames before switching optimization");
            snapshot.reset();
            clear_surface_cache();
            if (worker_queue) worker_queue->clear_recycled();
            optimization = mode;
            surface_cache.reset_counters(); target_reuses=0;
        });
    }
    RubyValue __cdecl invalidate_api(RubyValue, RubyValue bitmap) {
        return attempt([&] { invalidate_surface(native<Surface>(bitmap, bitmap_class)); });
    }
    RubyValue __cdecl pixels_equal_api(RubyValue, RubyValue a, RubyValue b) {
        bool equal = true;
        const auto ok = attempt([&] {
            auto* left = native<Surface>(a, bitmap_class);
            auto* right = native<Surface>(b, bitmap_class);
            const auto* li = left->info.bitmap;
            const auto* ri = right->info.bitmap;
            if (!li || !ri || li->bmiHeader.biBitCount != 32 || ri->bmiHeader.biBitCount != 32)
                throw std::runtime_error("Expected 32-bit comparison surfaces");
            const int w = li->bmiHeader.biWidth, h = li->bmiHeader.biHeight;
            if (w != ri->bmiHeader.biWidth || h != ri->bmiHeader.biHeight) { equal = false; return; }
            const auto* lp = pixels(left);
            const auto* rp = pixels(right);
            const int ls = stride(left), rs = stride(right);
            if (!lp || !rp || w <= 0 || h <= 0 ||
                (ls > -w * 4 && ls < w * 4) || (rs > -w * 4 && rs < w * 4))
                throw std::runtime_error("Invalid comparison pixel layout");
            for (int y = 0; y < h; ++y)
                if (std::memcmp(lp + ptrdiff_t(y) * ls, rp + ptrdiff_t(y) * rs, size_t(w) * 4)) { equal = false; break; }
        },true); // Pixel comparison does not access the automatic renderer queue.
        return ok == ruby_true && equal ? ruby_true : ruby_false;
    }

    RubyValue __cdecl status_api(RubyValue) {
        auto* job = worker_queue ? worker_queue->front() : nullptr;
        const bool done = job && job->done.load(std::memory_order_acquire);
        const std::string text = nlohmann::json{
            {"original_frames", original_frames}, {"original_clear_ms", original_clear_ms},
            {"original_draw_ms", original_draw_ms}, {"original_total_ms", original_total_ms},
            {"optimization", optimization}, {"source_copied_bytes", surface_cache.statistics().copied_bytes},
            {"cache_hits", surface_cache.statistics().hits}, {"cache_misses", surface_cache.statistics().misses}, {"cache_bytes", surface_cache.statistics().bytes},
            {"target_reuses", target_reuses},
            {"mode", job ? "worker" : "synchronous"}, {"captured", bool(snapshot)},
            {"worker_pending", job != nullptr}, {"worker_done", done},
            {"worker_completed", job ? job->completed.load(std::memory_order_relaxed) : 0},
            {"worker_repeats", job ? job->repeats : 0},
            {"worker_thread", done ? job->thread_id : 0}, {"owner_thread", owner_thread},
            {"worker_ms", done ? job->render_ms : 0}, {"worker_error", done ? job->error : ""},
            {"last_worker_thread", last_worker_thread}, {"last_worker_ms", last_worker_ms},
            {"last_worker_repeats", last_worker_repeats},
            {"queue_depth", worker_queue ? worker_queue->pending() : 0}, {"queue_capacity", WorkerQueue::capacity},
            {"next_frame", job ? job->frame_id : 0}, {"last_frame", last_frame_id},
            {"last_submit_ms", last_submit_ms}, {"last_wait_ms", last_wait_ms}, {"last_collect_ms", last_collect_ms},
            {"nodes", snapshot ? snapshot->nodes.size() : 0},
            {"surfaces", snapshot ? snapshot->surfaces.size() : 0},
            {"node_bytes", snapshot ? snapshot->node_bytes : 0},
            {"tilemaps", snapshot ? snapshot->tilemaps.size() : 0},
            {"table_bytes", snapshot ? snapshot->table_bytes : 0},
            {"pixel_bytes", snapshot ? snapshot->pixel_bytes : 0},
            {"pixel_limit_mib",pixel_limit_mib},
            {"memory_limit_mib",pixel_limit_mib},{"memory_bytes",renderer_bytes.load()},
            {"memory_peak_bytes",renderer_peak_bytes.load()},{"worker_running",worker_queue!=nullptr},
            {"capture_ms", capture_ms}, {"draw_ms", draw_ms}, {"error", last_error}
        }.dump();
        return rb_str_new(text.data(), static_cast<long>(text.size()));
    }
}

bool parallel_renderer_drawing() { return drawing; }

bool render_snapshot_viewport_scale(const Sprite* node,int& width,int& height,Surface*& target,const void*& attributes) {
    if (!drawing_snapshot) return false;
    const auto found=drawing_snapshot->viewport_scales.find(node);
    if (found==drawing_snapshot->viewport_scales.end()) return false;
    width=found->second.width; height=found->second.height; target=found->second.target.get();
    attributes=found->second.attributes.data();
    return true;
}

static bool render_snapshot_full_frame(Screen* screen,Surface* dest,int x,int y,RECT* rect) {
    if (!frames.mode || GetCurrentThreadId()!=owner_thread) return false;
    // A transition can briefly keep the map and battle render trees alive.
    // Retry an oversized snapshot after a short pause, without recopying up to
    // 128 MiB on every frame while both trees coexist.
    if (frames.capacity_fallback && Clock::now()<frames.retry_at) {
        ++frames.fallbacks;
        return false;
    }
    try {
        const auto& size=dest->info.bitmap->bmiHeader;
        const auto* previous=worker_queue ? worker_queue->front() : nullptr;
        if ((frames.presented && (frames.presented->info.bitmap->bmiHeader.biWidth!=size.biWidth ||
             frames.presented->info.bitmap->bmiHeader.biHeight!=size.biHeight)) ||
            (previous && (previous->width!=size.biWidth || previous->height!=size.biHeight))) {
            discard_worker(); frames.presented.reset();
            delete worker_queue; worker_queue=nullptr;
        }
        if (screen!=(*rgss_game)->screen || x || y ||
            (rect && std::memcmp(rect,&screen->rect,sizeof(RECT))))
            throw std::runtime_error("Parallel rendering requires a full Screen draw");
        const auto start=Clock::now();
        size_t effect_nodes=0;
        check_frame_effects(screen,effect_nodes);
        if (frames.mode==1) {
            auto tree=capture_tree(ruby_nil);
            frames.submit_ms+=elapsed(start);
            const auto render_start=Clock::now();
            draw(tree->nodes.front()->get(),dest,tree.get());
            frames.worker_ms+=elapsed(render_start);
            ++frames.submits; ++frames.collects;
            return true;
        }
        auto& worker=queue();
        if (frames.mode==3) {
            // One rendering job plus at most one queued snapshot keeps the worker
            // busy between Graphics.update calls without an unbounded backlog.
            // Present only the newest completed result and never wait here.
            bool received=false;
            auto* ready=worker.front();
            while (ready && ready->done.load(std::memory_order_acquire)) {
                if (!ready->error.empty()) throw std::runtime_error(ready->error);
                if (ready->expected) {
                    auto* expected=pixels(ready->expected.get());
                    const int expected_pitch=stride(ready->expected.get());
                    for (int row=0;row<ready->height;++row)
                        if (std::memcmp(expected+ptrdiff_t(row)*expected_pitch,
                            ready->target_pixels+ptrdiff_t(row)*ready->pitch,size_t(ready->width)*4))
                            throw std::runtime_error("Nonblocking Screen pixels differ from captured reference");
                    ++frames.checks;
                }
                frames.presented=ready->target;
                frames.worker_ms+=ready->render_ms;
                frames.age_ms+=elapsed(ready->captured_at);
                ++frames.collects;
                if (received) ++frames.skipped;
                received=true;
                worker.pop(optimization==2);
                ready=worker.front();
            }
            if (received) {
                const auto presented_at=Clock::now();
                if (frames.last_present!=Clock::time_point{}) {
                    const double interval=std::chrono::duration<double,std::milli>(presented_at-frames.last_present).count();
                    ++frames.intervals; frames.interval_ms+=interval;
                    frames.interval_max_ms=(std::max)(frames.interval_max_ms,interval);
                    if (interval>25) ++frames.intervals_over25;
                    if (interval>40) ++frames.intervals_over40;
                }
                frames.last_present=presented_at;
            } else if (worker.pending()) {
                ++frames.repeats;
            }
            if (!frames.presented) {
                // Bootstrap once with a current image, never an uninitialized buffer.
                Snapshot initial;
                initial.copy_surface(dest);
                frames.presented=std::move(initial.surfaces.at(dest));
                draw(screen,frames.presented.get());
            }
            if (worker.pending()<WorkerQueue::capacity) {
                submit_screen_job(worker,screen,dest,Clock::now(),true);
            }
            if (frames.presented->info.bitmap->bmiHeader.biWidth!=dest->info.bitmap->bmiHeader.biWidth ||
                frames.presented->info.bitmap->bmiHeader.biHeight!=dest->info.bitmap->bmiHeader.biHeight)
                throw std::runtime_error("Screen resized with a pending frame");
            const auto copy_start=Clock::now();
            invalidate_surface(dest);
            auto* out=pixels(dest);
            const auto* source=pixels(frames.presented.get());
            const int pitch=stride(dest), source_pitch=stride(frames.presented.get());
            const int width=dest->info.bitmap->bmiHeader.biWidth, height=dest->info.bitmap->bmiHeader.biHeight;
            for (int row=0;row<height;++row)
                std::memcpy(out+ptrdiff_t(row)*pitch,source+ptrdiff_t(row)*source_pitch,size_t(width)*4);
            frames.copy_ms+=elapsed(copy_start);
            frames.fallback=false; frames.error.clear();
            frames.capacity_fallback=false; frames.capacity_backoff_ms=100;
            return true;
        }
        const bool priming=worker.pending()==0;
        submit_screen_job(worker,screen,dest,start,false);
        // Show the original first frame, then present the previous completed job.
        // One job remains outstanding so the next Ruby update overlaps rendering.
        if (priming) {
            frames.fallback=false; frames.error.clear();
            frames.capacity_fallback=false; frames.capacity_backoff_ms=100;
            return false;
        }
        auto* ready=worker.front();
        const auto wait_start=Clock::now();
        worker.wait(*ready);
        frames.wait_ms+=elapsed(wait_start);
        if (!ready->error.empty()) throw std::runtime_error(ready->error);
        if (ready->width!=dest->info.bitmap->bmiHeader.biWidth || ready->height!=dest->info.bitmap->bmiHeader.biHeight)
            throw std::runtime_error("Screen resized with a pending frame");
        if (ready->expected) {
            auto* expected=pixels(ready->expected.get());
            const int expected_pitch=stride(ready->expected.get());
            for (int row=0;row<ready->height;++row)
                if (std::memcmp(expected+ptrdiff_t(row)*expected_pitch,ready->target_pixels+ptrdiff_t(row)*ready->pitch,size_t(ready->width)*4))
                    throw std::runtime_error("Pipelined Screen pixels differ from captured reference");
            ++frames.checks;
        }
        const auto copy_start=Clock::now();
        invalidate_surface(dest);
        auto* out=pixels(dest);
        const int pitch=stride(dest);
        for (int row=0;row<ready->height;++row)
            std::memcpy(out+ptrdiff_t(row)*pitch,ready->target_pixels+ptrdiff_t(row)*ready->pitch,size_t(ready->width)*4);
        frames.copy_ms+=elapsed(copy_start);
        frames.worker_ms+=ready->render_ms;
        ++frames.collects;
        if (last_frame_enabled) frames.presented=ready->target;
        worker.pop(optimization==2);
        frames.fallback=false; frames.error.clear();
        frames.capacity_fallback=false; frames.capacity_backoff_ms=100;
        return true;
    } catch (const std::exception& error) {
        frames.error=error.what();
        // Known live-only effects temporarily use the original renderer in either
        // parallel mode. Waiting for frames must not turn a transient effect into
        // a permanent shutdown of the renderer.
        // Retry on the next update; once the effect ends, asynchronous frames resume.
        const bool capacity=dynamic_cast<const SnapshotCapacity*>(&error)!=nullptr;
        frames.capacity_fallback=(frames.mode==2 || frames.mode==3) && capacity;
        frames.fallback=(frames.mode==2 || frames.mode==3) &&
            (capacity || dynamic_cast<const LiveViewportEffect*>(&error));
        if (frames.fallback) {
            ++frames.fallbacks;
            if (frames.capacity_fallback) {
                frames.retry_at=Clock::now()+std::chrono::milliseconds(frames.capacity_backoff_ms);
                frames.capacity_backoff_ms=(std::min)(frames.capacity_backoff_ms*2u,2000u);
            }
        }
        else {
            frames.mode=0;
            mod_loader->log_warning("Frame snapshot disabled: {}", frames.error);
        }
        discard_worker();
        frames.presented.reset(); frames.last_present={};
        if (capacity || frames.mode==0) {
            snapshot.reset(); strip_canvas.reset(); strip_ready=false;
            delete worker_queue; worker_queue=nullptr;
            clear_surface_cache(); rotation_scratch.reset();
        }
        return false; // restore normal live rendering on failure
    }
}

void begin_snapshot_presentation() {
    presentation_active=true;
    strip_checked=strip_ready=false;
}
void end_snapshot_presentation(HDC target,int left,int top,int result) {
    presentation_active=false;
    if (!frames.validation || !strip_ready || !strip_canvas || !target || !result || strip_checks>=6) return;
    try {
        const int width=strip_canvas->info.bitmap->bmiHeader.biWidth;
        const int height=strip_canvas->info.bitmap->bmiHeader.biHeight;
        auto actual=make_surface(width,height);
        if (!BitBlt(actual->dc,0,0,width,height,target,left,top,SRCCOPY))
            throw std::runtime_error("Cannot read assembled strip frame for validation");
        GdiFlush();
        auto* a=pixels(actual.get()); const auto* b=pixels(strip_canvas.get());
        const int ap=stride(actual.get()), bp=stride(strip_canvas.get());
        for (int y=0;y<height;++y) for (int x=0;x<width;++x)
            if (std::memcmp(a+ptrdiff_t(y)*ap+x*4,b+ptrdiff_t(y)*bp+x*4,3))
                throw std::runtime_error("Assembled strip pixels differ from the full frame");
        ++strip_checks;
    } catch (const std::exception& error) {
        frames.error=error.what(); frames.mode=0;
        discard_worker(); snapshot.reset(); frames.presented.reset();
        strip_canvas.reset(); strip_ready=false;
        delete worker_queue; worker_queue=nullptr;
        clear_surface_cache(); rotation_scratch.reset();
        mod_loader->log_warning("Parallel renderer validation failed: {}",frames.error);
    }
}

bool render_snapshot_frame(Screen* screen,Surface* dest,int x,int y,RECT* rect) {
    if (!frames.mode || GetCurrentThreadId()!=owner_thread) return false;
    const auto& full=screen->rect;
    const int width=full.right-full.left, height=full.bottom-full.top;
    const auto& info=dest->info.bitmap->bmiHeader;
    const bool partial=rect && (std::memcmp(rect,&full,sizeof(RECT)) ||
        info.biWidth!=width || info.biHeight!=height);
    if (!partial) return render_snapshot_full_frame(screen,dest,x,y,rect);
    if (!presentation_active || x || y) return false;
    try {
        if (!strip_checked) {
            strip_checked=true;
            if (!strip_canvas || strip_canvas->info.bitmap->bmiHeader.biWidth!=width ||
                strip_canvas->info.bitmap->bmiHeader.biHeight!=height) {
                strip_canvas.reset();
                strip_canvas=make_surface(width,height);
                auto* data=pixels(strip_canvas.get());
                const int pitch=stride(strip_canvas.get());
                for (int row=0;row<height;++row) std::memset(data+ptrdiff_t(row)*pitch,0,size_t(width)*4);
            }
            strip_ready=render_snapshot_full_frame(screen,strip_canvas.get(),0,0,&screen->rect);
            if (strip_ready) ++strip_frames;
        }
        if (!strip_ready) return false;
        const int left=rect->left-full.left, top=rect->top-full.top;
        const int w=rect->right-rect->left, h=rect->bottom-rect->top;
        if (left<0 || top<0 || w<0 || h<0 || left+w>width || top+h>height ||
            w>info.biWidth || h>info.biHeight) return false;
        invalidate_surface(dest);
        const auto copy_start=Clock::now();
        auto* out=pixels(dest);
        const auto* source=pixels(strip_canvas.get());
        const int pitch=stride(dest), source_pitch=stride(strip_canvas.get());
        for (int row=0;row<h;++row)
            std::memcpy(out+ptrdiff_t(row)*pitch,source+ptrdiff_t(top+row)*source_pitch+size_t(left)*4,size_t(w)*4);
        ++strip_copies;
        frames.copy_ms+=elapsed(copy_start);
        return true;
    } catch (const std::exception& error) {
        frames.error=error.what();
        const bool capacity=dynamic_cast<const SnapshotCapacity*>(&error)!=nullptr;
        frames.capacity_fallback=frames.fallback=capacity && (frames.mode==2 || frames.mode==3);
        if (frames.fallback) {
            ++frames.fallbacks;
            frames.retry_at=Clock::now()+std::chrono::milliseconds(frames.capacity_backoff_ms);
            frames.capacity_backoff_ms=(std::min)(frames.capacity_backoff_ms*2u,2000u);
        } else {
            frames.mode=0;
            mod_loader->log_warning("Parallel renderer disabled: {}",frames.error);
        }
        discard_worker(); snapshot.reset(); frames.presented.reset(); strip_canvas.reset();
        delete worker_queue; worker_queue=nullptr;
        clear_surface_cache(); rotation_scratch.reset();
        return false;
    }
}

RenderFrameCounters render_frame_counters() {
    return {frames.mode, frames.collects, frames.skipped, frames.repeats,
            frames.fallbacks, frames.intervals, frames.interval_ms,
            frames.submit_ms, frames.copy_ms, frames.wait_ms, frames.worker_ms};
}

void finish_parallel_renderer() {
    reset_render_integration();
    last_borrowed_surface=nullptr;
    last_screen_frame.reset(); last_live_canvas.reset(); last_frame_valid=false;
    reset_map_frame_probe();
    frames.mode=0;
    frames.fallback=false;
    frames.capacity_fallback=false; frames.retry_at={}; frames.capacity_backoff_ms=100;
    rotation_scratch.reset();
    frames.presented.reset();
    strip_canvas.reset(); strip_checked=strip_ready=false; presentation_active=false;
    delete worker_queue; worker_queue = nullptr; snapshot.reset(); clear_surface_cache();
}

template<typename R,typename... A>
void register_renderer_api(std::string_view legacy,R(__cdecl* function)(RubyValue,A...)) {
    std::string name="parallel_renderer";
    name+=legacy.substr(std::string_view("render_snapshot_probe").size());
    const auto pixel=name.find("pixel_limit");
    if (pixel!=std::string::npos) name.replace(pixel,11,"memory_limit");
    mod_loader->register_ruby_method(name,function);
    mod_loader->register_ruby_method(legacy,function);
}

void begin_last_frame_presentation() {
    last_borrowed_surface=nullptr;
    last_frame_valid=false;
    last_frame_rows=0;
}

void preserve_last_frame_before_render() {
    if (!last_frame_valid || !last_borrowed_surface || GetCurrentThreadId()!=owner_thread) return;
    try {
        const auto start=Clock::now();
        const auto& info=last_borrowed_surface->info.bitmap->bmiHeader;
        const int w=info.biWidth,h=info.biHeight;
        last_live_canvas=make_surface(w,h);
        auto* out=pixels(last_live_canvas.get()); const auto* in=pixels(last_borrowed_surface);
        const int op=stride(last_live_canvas.get()),ip=stride(last_borrowed_surface);
        for (int row=0;row<h;++row)
            std::memcpy(out+ptrdiff_t(row)*op,in+ptrdiff_t(row)*ip,size_t(w)*4);
        last_screen_frame=last_live_canvas;
        last_borrowed_surface=nullptr;
        ++last_frame_copies; last_frame_capture_ms+=elapsed(start);
    } catch (const std::exception&) {
        last_borrowed_surface=nullptr; last_frame_valid=false;
        last_screen_frame.reset(); last_live_canvas.reset();
    }
}

void remember_screen_frame(Screen* screen,Surface* source,int x,int y,RECT* rect,bool parallel) {
    if (!last_frame_enabled || !renderer::surface_resources_ready() || GetCurrentThreadId()!=owner_thread ||
        screen!=(*rgss_game)->screen || x || y) return;
    try {
        const auto& full=screen->rect;
        const int w=full.right-full.left, h=full.bottom-full.top;
        const RECT region=rect ? *rect : full;
        if (region.left!=full.left || region.right!=full.right ||
            region.top-full.top!=last_frame_rows || region.bottom>full.bottom) return;
        const int rows=region.bottom-region.top;
        if (rows<=0) return;
        if (parallel && strip_ready && strip_canvas) {
            last_screen_frame=strip_canvas;
            last_live_canvas.reset();
        } else if (parallel && frames.presented && rows==h) {
            last_screen_frame=frames.presented;
            last_live_canvas.reset();
        } else if (source==screen->surface && rows==h &&
                   source->info.bitmap->bmiHeader.biWidth==w &&
                   source->info.bitmap->bmiHeader.biHeight==h) {
            // The engine owns this persistent full-screen buffer. Its lifecycle
            // and mutation hooks invalidate the borrow; readback owns only its copy.
            last_screen_frame.reset(); last_live_canvas.reset();
            last_borrowed_surface=source;
        } else {
            const auto start=Clock::now();
            const auto& info=source->info.bitmap->bmiHeader;
            if (info.biWidth<w || info.biHeight<rows) return;
            if (!last_live_canvas || last_live_canvas->info.bitmap->bmiHeader.biWidth!=w ||
                last_live_canvas->info.bitmap->bmiHeader.biHeight!=h) {
                last_screen_frame.reset(); last_live_canvas.reset();
                last_live_canvas=make_surface(w,h);
            }
            auto* out=pixels(last_live_canvas.get());
            const auto* in=pixels(source);
            const int op=stride(last_live_canvas.get()), ip=stride(source);
            for (int row=0;row<rows;++row)
                std::memcpy(out+ptrdiff_t(last_frame_rows+row)*op,in+ptrdiff_t(row)*ip,size_t(w)*4);
            last_screen_frame=last_live_canvas;
            ++last_frame_copies;
            last_frame_capture_ms+=elapsed(start);
        }
        last_frame_rows+=rows;
    } catch (const std::exception&) {
        last_borrowed_surface=nullptr;
        last_screen_frame.reset(); last_live_canvas.reset(); last_frame_rows=-1;
    }
}

void end_last_frame_presentation(int result) {
    if (!last_frame_enabled || !*rgss_game || !(*rgss_game)->screen) return;
    const auto& full=(*rgss_game)->screen->rect;
    last_frame_valid=result && (last_screen_frame || last_borrowed_surface) && last_frame_rows==full.bottom-full.top;
    if (!last_frame_valid) { last_screen_frame.reset(); last_borrowed_surface=nullptr; }
}

void apply_parallel_renderer() {
    const auto* fast = mod_loader->get_config().get("fast_render");
    if (fast && fast->get<bool>()) {
        return;
    }
    static_assert(sizeof(void*) == 4);
    static_assert(offsetof(Sprite, child_begin) == 0x84);
    static_assert(offsetof(Sprite, child_end) == 0x88);
    // RGSS301 is enforced by the loader. The walker may already be detoured by
    // ViewportEffects; its hook explicitly bypasses live effects during replay.
    renderer::initialize_snapshot_replay();
    const auto* hrfix_config=mod_loader->get_config().get("hrfix_enable");
    tilemap_hrfix=hrfix_config && hrfix_config->get<bool>();
    renderer::initialize_surface_resources(tilemap_hrfix);
    // IDA: every standard Bitmap pixel writer except set_pixel calls 0x6100.
    // Hook the native entries, so Ruby aliases also remain covered.
    mod_loader->hook_function(0x6100, &bitmap_changed, &original_bitmap_changed);
    mod_loader->hook_function(0x6a90, &set_pixel_hook, &original_set_pixel);
    mod_loader->hook_method(0x10b2d0, &SurfaceTracking::destroy_hook, &SurfaceTracking::original_destroy);
    mod_loader->hook_method(0x10b3b0, &SurfaceTracking::init_hook, &SurfaceTracking::original_init);
    mod_loader->hook_method(0x10b720, &SurfaceTracking::release_dc_hook, &SurfaceTracking::original_release_dc);
    mod_loader->add_preinit_handler([] {
        owner_thread = GetCurrentThreadId();
        finish_parallel_renderer();
        snapshot.reset(); // F12 must release the previous run's owned resources
        last_error.clear();
        capture_ms = draw_ms = 0;
        viewport_class = eval_rb_cstr_noerr("Viewport");
        bitmap_class = eval_rb_cstr_noerr("Bitmap");
        mod_loader->register_ruby_method("last_frame_enable", +[](RubyValue,RubyValue enabled) -> RubyValue {
            return attempt([&] {
                last_frame_enabled=enabled==ruby_true;
                if (!last_frame_enabled) {
                    last_borrowed_surface=nullptr;
                    last_screen_frame.reset(); last_live_canvas.reset(); last_frame_valid=false;
                    if (frames.mode==2) frames.presented.reset();
                }
            },true);
        });
        mod_loader->register_ruby_method("last_frame_copy", +[](RubyValue,RubyValue bitmap) -> RubyValue {
            if (GetCurrentThreadId()!=owner_thread || !last_frame_valid) return ruby_false;
            return attempt([&] {
                auto* source=last_borrowed_surface ? last_borrowed_surface : last_screen_frame.get();
                if (!source) throw std::runtime_error("No completed screen frame");
                auto* dest=native<Surface>(bitmap,bitmap_class);
                const auto& info=dest->info.bitmap->bmiHeader;
                const auto& full=(*rgss_game)->screen->rect;
                const int w=full.right-full.left, h=full.bottom-full.top;
                if (info.biWidth!=w || info.biHeight!=h ||
                    source->info.bitmap->bmiHeader.biWidth!=w ||
                    source->info.bitmap->bmiHeader.biHeight!=h)
                    throw std::runtime_error("Last frame dimensions changed");
                const auto start=Clock::now();
                invalidate_surface(dest);
                auto* out=pixels(dest); const auto* in=pixels(source);
                const int op=stride(dest), ip=stride(source);
                for (int row=0;row<h;++row)
                    std::memcpy(out+ptrdiff_t(row)*op,in+ptrdiff_t(row)*ip,size_t(w)*4);
                ++last_frame_hits; last_frame_read_ms+=elapsed(start);
            },true);
        });
        mod_loader->register_ruby_method("last_frame_status", +[](RubyValue) -> RubyValue {
            const auto report=nlohmann::json{{"enabled",last_frame_enabled},{"valid",last_frame_valid},
                {"borrowed",last_borrowed_surface!=nullptr},
                {"hits",last_frame_hits},{"capture_copies",last_frame_copies},
                {"capture_ms",last_frame_capture_ms},{"read_ms",last_frame_read_ms}}.dump();
            return rb_str_new(report.data(),static_cast<long>(report.size()));
        });
        register_renderer_api("render_snapshot_probe_capture", capture_api);
        register_renderer_api("render_snapshot_probe_draw", draw_api);
        register_renderer_api("render_snapshot_probe_reference", reference_api);
        register_renderer_api("render_snapshot_probe_clear", clear_api);
        register_renderer_api("render_snapshot_probe_status", status_api);
        register_renderer_api("render_snapshot_probe_start", start_api);
        register_renderer_api("render_snapshot_probe_collect", collect_api);
        register_renderer_api("render_snapshot_probe_submit", submit_api);
        register_renderer_api("render_snapshot_probe_optimization", optimization_api);
        register_renderer_api("render_snapshot_probe_invalidate", invalidate_api);
        register_renderer_api("render_snapshot_probe_pixels_equal", pixels_equal_api);
        register_renderer_api("render_snapshot_probe_snapshot_benchmark", snapshot_benchmark_api);
        register_renderer_api("render_snapshot_probe_original_benchmark", original_benchmark_api);
        register_renderer_api("render_snapshot_probe_frame_mode", frame_mode_api);
        register_renderer_api("render_snapshot_probe_frame_status", frame_status_api);
        mod_loader->register_ruby_method("parallel_renderer_current_mode", +[](RubyValue) -> RubyValue {
            return rb_make_number(frames.mode);
        });
        mod_loader->register_ruby_method("parallel_renderer_last_error", +[](RubyValue) -> RubyValue {
            return rb_str_new(frames.error.data(),static_cast<long>(frames.error.size()));
        });
        mod_loader->register_ruby_method("parallel_renderer_health", +[](RubyValue) -> RubyValue {
            // No status JSON or heap allocation on the notification polling path.
            return rb_make_number(frames.error.empty() ? 0 : frames.mode==0 ? 2 : frames.capacity_fallback ? 3 : 1);
        });
        mod_loader->register_ruby_method("parallel_renderer_validation", +[](RubyValue, RubyValue enabled) -> RubyValue {
            return attempt([&] {
                frames.validation=enabled==ruby_true;
            },true);
        });
        register_renderer_api("render_snapshot_probe_pixel_limit_mib", pixel_limit_get_api);
        register_renderer_api("render_snapshot_probe_set_pixel_limit_mib", pixel_limit_set_api);
        register_renderer_api("render_snapshot_probe_frame_barrier", +[](RubyValue) -> RubyValue {
            return attempt([] {
                if (frames.mode) { discard_worker(); frames.presented.reset(); frames.last_present={}; }
            },true);
        });
        register_renderer_api("render_snapshot_probe_finish", +[](RubyValue) -> RubyValue {
            return attempt([] { finish_parallel_renderer(); },true);
        });
    });
    mod_loader->log_info("Parallel rendering support ready\n");
}
}
