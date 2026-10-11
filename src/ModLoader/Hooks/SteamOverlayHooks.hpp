#pragma once
#include <cstdint>

namespace rm_modloader {
    struct Screen;
    uint64_t steam_overlay_frame_count();
    double steam_overlay_render_ms();
    bool steam_overlay_ready();

	extern void apply_steam_overlay_hooks();
}
