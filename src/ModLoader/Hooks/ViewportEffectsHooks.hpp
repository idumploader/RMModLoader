#pragma once

namespace rm_modloader {
    // Native geometric effects (zoom / angle / wave) for a whole Viewport, reusing the
    // engine's own RxSprite render kernel instead of Zeus Map Effects' Ruby snapshot
    // (Graphics.snap_to_bitmap full-framebuffer readback + per-frame Bitmap alloc).
    //
    // Enabled by "viewport_effects" or required by HRFix's original map size.
    // Viewport#source_size(w,h) captures logical source coordinates and scales
    // that layer to the viewport rect; source_size(0,0) restores normal sizing.
    void apply_viewport_effects();
}
