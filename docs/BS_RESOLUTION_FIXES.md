# High-resolution game UI fixes

Scripts410,454,455,456 correct original-map event activation/weather and scale game-specific HUD, dialog, battle, item, equipment, status, title, save and exit windows. Kiseki artwork/portraits use the bounded owned bitmap cache in454; source assets remain borrowed. Text is drawn at final bitmap size. Save portraits sit after the slot label with a gap. Item notices allocate separate name/quantity/description columns and truncate long names without changing database data.

ModMenu has an independent restrained scale: main font25, description23, line27 and padding14 at1400x800 and larger. Root width907 at1400 and909 at1920;640x480 retains font22 and512px width. Long submenus retain scrolling.

Validation on2026-10-12: ModMenu host34 tests/246 assertions PASS; native RGSS1.9.2 at640x480,1400x800,1920x1080:12 checks per process PASS. Menu/notification suite70 checks per process PASS at all three resolutions. Weather Map080/Map093 uses the original-map viewport with pixel coverage checks in four quadrants and unchanged particle count. These are correctness checks, not FPS measurements.

Raw logs in workspace docs/performance/2026-10-12-bs-resolution-001656 (weather),003601 (menus),011602 (final ModMenu); full history in workspace docs/PERFORMANCE.md. Earlier ModMenu test010317 failed on a nonexistent screenshot method, corrected to ModLoader.dump_as_bmp. Current live2560x1800 header probe confirmed font25/line27 after fixing initial contents font reset.

Native test scripts require the game assets and existing Map080Benchmark harness. Configuration, scripts and NVRAM are restored by the isolated runner. No CI changes.
