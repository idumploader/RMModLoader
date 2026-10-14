# Steam Overlay raster worker experiment

The software Steam compositor splits large DrawRect operations into disjoint row bands. Each operation finishes before the next rectangle begins, preserving layer order, original UV sampling, color modulation and straight-alpha rounding. Small rectangles stay serial (128K clipped pixels / at least eight rows per band). Worker count follows the renderer's existing 1..3 setting.

Diagnostic Ruby API: `ModLoader.steam_overlay_set_optimizations(mode)`:

| Mode | Raster pool | Capture |
| --- | --- | --- |
| 0 (default) | Serial | Private copy |
| 1 | Shared renderer pool; separate fallback if unavailable | Private copy |
| 2 | Separate overlay pool | Private copy |
| 3 | Shared renderer pool; separate fallback if unavailable | Borrow completed owned full frame, copy on first visible DrawRect |
| 4 | Separate overlay pool | Borrow completed owned full frame, copy on first visible DrawRect |

Settings are experimental and session only. Ruby conversion uses the existing protected renderer API boundary and owner-thread check. Pool operations and texture cache updates are synchronous; helpers only read immutable texture data and write their assigned destination rows. Shared dispatch can compete with the game's rendering coordinator. Separate pools add helper threads and can compete for CPU resources and memory bandwidth instead.

Borrowing requires a retained renderer surface, a full-screen capture, and tightly packed signed pitch. Negative pitch exposes the physical bottom-up buffer to Steam; copy-on-write normalizes it to top-down before painting. Reusable native strips and all other sources continue to use private copies. The shared surface reference prevents renderer reuse while Steam reads it. First DrawRect materializes the private buffer before any helper writes, keeping the original game frame immutable. Screenshots can read the borrowed surface. Private buffer capacity is still allocated, so this reduces copying rather than reserved memory. Overlay texture storage, composition buffer and thread stacks remain separate from the renderer's existing owned-data budget.

Native frame status exposes `overlay_optimizations`, cumulative `overlay_parallel_operations`, `overlay_borrowed_frames`, `overlay_materialized_frames`, capture bytes/time and total overlay time. Materialization is part of both capture timing and total overlay timing; do not add those timings together. F12/exit release overlay helper pools, retained surfaces and write callbacks.

Verification: x86 Release build; 576 full RGBA comparisons against the original serial compositor across 641x479, 1920x1080 and 2560x1440, both buffer orientations, 1/2/3 threads, shared/separate dispatch, clipped and reversed/out-of-range UVs, alpha and ordered layers. Frame tests cover retained-owner lifetime, copy-on-write source isolation, full frames, strips, tiles, negative pitch and malformed capture rejection. Native last-frame/snapshot/menu/title tests also pass with direct output enabled. Synthetic rectangle timing is not game FPS. Remote comparison logs are stored under the workspace `docs/performance/` directory.
