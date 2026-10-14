#define NOMINMAX
#include "RenderIntegration.hpp"
#include "ParallelRenderer.hpp"
#include "MapFrameProbe.hpp"
#include "SteamOverlayHooks.hpp"
#include "../ModLoader.hpp"
#include <chrono>

namespace rm_modloader {
namespace {
    thread_local bool in_graphics_update = false;
    RubyValue (__cdecl* original_update)(RubyValue);

    RubyValue __cdecl update_hook(RubyValue self) {
        struct UpdateScope {
            bool previous = in_graphics_update;
            UpdateScope() { in_graphics_update = true; }
            ~UpdateScope() { in_graphics_update = previous; }
        } scope;
        return original_update(self);
    }

    struct ScreenRenderHook : Screen {
        static int (__thiscall Screen::* original_render)(Surface*, int, int, RECT*);
        int __thiscall render_hook(Surface* destination, int x, int y, RECT* rect) {
            if (!in_graphics_update) preserve_last_frame_before_render();
            const auto render = [&] {
                if (in_graphics_update && render_snapshot_frame(this, destination, x, y, rect)) {
                    remember_screen_frame(this, destination, x, y, rect, true);
                    capture_steam_overlay_surface(this, destination, x, y, rect);
                    return 1;
                }
                const int result = (this->*original_render)(destination, x, y, rect);
                if (in_graphics_update && result)
                    remember_screen_frame(this, destination, x, y, rect, false);
                if (result) capture_steam_overlay_surface(this, destination, x, y, rect);
                return result;
            };
            if (!map_frame_probe_capture_enabled()) return render();
            const auto begin = std::chrono::steady_clock::now();
            const int result = render();
            map_frame_probe_rendered(std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - begin).count());
            return result;
        }
    };
    int (__thiscall Screen::* ScreenRenderHook::original_render)(Surface*, int, int, RECT*) = nullptr;

    struct PresentationHook : Screen {
        static int (__thiscall Screen::* original_draw)(HDC, int, int);
        int __thiscall draw_hook(HDC target, int left, int top) {
            if (in_graphics_update) begin_last_frame_presentation();
            begin_snapshot_presentation();
            const int result = (this->*original_draw)(target, left, top);
            end_snapshot_presentation(target, left, top, result);
            if (in_graphics_update) end_last_frame_presentation(result);
            return result;
        }
    };
    int (__thiscall Screen::* PresentationHook::original_draw)(HDC, int, int) = nullptr;
}

void reset_render_integration() {
    // RGSSReset uses a Ruby longjmp, which can bypass UpdateScope's destructor.
    in_graphics_update = false;
}

void apply_render_integration() {
    // Install the scope before the diagnostic update hook, so both native render
    // and presentation callbacks see the same Graphics.update boundary.
    mod_loader->hook_function(0xb080, &update_hook, &original_update);
    mod_loader->hook_method(0x110be0, &ScreenRenderHook::render_hook, &ScreenRenderHook::original_render);
    mod_loader->hook_method(0x10fb40, &PresentationHook::draw_hook, &PresentationHook::original_draw);
}
}
