#pragma once
#include "../RMClasses.hpp"
#include <cstdint>

namespace rm_modloader {
    struct RenderFrameCounters {
        int mode;
        uint64_t collects, skipped, repeats, fallbacks, present_intervals;
        double present_ms, submit_ms, copy_ms, wait_ms, worker_ms;
    };
    RenderFrameCounters render_frame_counters();
    // Snapshot ownership and worker backend; Display keeps it off by default.
    void apply_render_snapshot_probe();
    // Called on the game thread, outside DllMain, before leaving rgss_main.
    void finish_render_snapshot_probe();
    // Recursive walker hooks must use only captured state while replaying.
    // Native tone and isolated logical-source scaling are supported.
    bool render_snapshot_probe_drawing();
    bool render_snapshot_viewport_scale(const Sprite*, int&, int&, Surface*&, const void*&);
    // Full-frame renderer, called only inside Graphics.update.
    bool render_snapshot_frame(Screen*, Surface*, int, int, RECT*);
}
