# 2026-10-14: direct output, viewport scaling and saved renderer controls

Implemented optional row-parallel captured viewport alpha-stretch, retaining the original input/output rectangles and RGSS fixed-point clipping phase. General sprite scaling/mirror stays on the serial path. Helpers own separate custom/dynamic draw contexts. Three drawing threads work on one frame; queue capacity remains two jobs with one coordinator. No duplicated full-screen targets per helper.

Direct output hooks native Screen::U_draw_to_DCs (RGSS+0x10fd90). RGSS acquires its original source DC before render_all_to_screen, so a late Screen.surface pointer swap is insufficient. The hook reads the immutable completed target through its native image DC instead of materializing it in the engine target. Owner holds frames.presented; recycling checks shared ownership; completion is published with the existing atomic release/acquire flag. GdiFlush finishes native reads before releasing the source DC. Strip/snapshot/freeze/fallback paths remain materialized. Steam capture reads the effective completed source and still uses its independent CPU buffer. Per successful full output this avoids8,294,400bytes at1080 or14,745,600bytes at1440; it does not remove the window/DirectDraw transfer or Steam capture.

## Local controlled comparison

Ryzen7 8745HS/Radeon780M from earlier inventory; isolated freshnewgame Map108[22,14],27characters/20events,2560x1440,HRFixON/originalMapON,SteamOFF,budget512MiB,optimization2,workers3. One process; each option pair twice in forward/reverse order. Each case48validationupdates then90warm and360traceupdates; validationOFF during timing. Software images=clock between trace rows with collects-skipped>0; p99 nearest rank. Hardware present, effective clocks and memory bandwidth not measured. Raw docs/performance/2026-10-14-workers-2560x1440-170523.

| Trial | Direct | Stretch | Images/s | Updates/s | Image p99 ms | Worker ms/job | Stretch ms/job | Copy ms/job |
|---|---|---|---:|---:|---:|---:|---:|---:|
| 1 | False | False | 47.64 | 60.01 | 35.08 | 15.67 | 4.55 | 2.85 |
| 2 | True | False | 48.47 | 60.01 | 35.27 | 15.50 | 4.27 | 0.00 |
| 3 | False | True | 54.32 | 60.00 | 35.64 | 13.00 | 2.30 | 3.07 |
| 4 | True | True | 56.49 | 60.00 | 35.23 | 12.47 | 2.36 | 0.00 |
| 5 | True | True | 57.67 | 60.01 | 34.02 | 12.35 | 2.33 | 0.00 |
| 6 | False | True | 57.49 | 60.00 | 34.87 | 13.52 | 2.41 | 3.32 |
| 7 | True | False | 49.82 | 60.02 | 35.18 | 14.64 | 4.11 | 0.00 |
| 8 | False | False | 49.46 | 60.02 | 35.53 | 15.78 | 4.52 | 2.81 |

Local1440 baseline47.64..49.46images/s; direct-only48.47..49.82 (small gain); stretch-only54.32..57.49; combined56.49..57.67. Stretch4.11..4.55→2.30..2.41ms/job. Direct output copy counter0; earlier2.8..3.3ms/job includes repeated-frame copies and is not an isolated memcpy microbenchmark. Main improvement comes from scaling; low cadence still variable. Older row/full-frame rejected prototypes remain recorded in2026-10-14-remote2-raster-164216/report.md.

## Second PC controlled comparison

Live saved game Map108[22,13],1920x1080 HRFixON/originalMapON,SteamON with interface closed,workers3,budget320MiB,optimization2,Ryzen7 2700/RTX4060. Eight2s warm+8s traces, same forward/reverse option order. Scene/map/position/resolution stable; error/fallback/missingcapture/dropped0. Status delta perjob includes RPC intervals outside the trace. Different PC/save/mod/Steam conditions from local; not a pure hardwareAB.

| Trial | Direct | Stretch | Images/s | Updates/s | Image p99 ms | Worker ms/job | Stretch ms/job | Copy ms/job |
|---|---|---|---:|---:|---:|---:|---:|---:|
| 1 | False | False | 57.89 | 59.01 | 33.40 | 13.72 | 5.11 | 1.80 |
| 2 | True | False | 57.44 | 59.67 | 37.36 | 13.03 | 3.84 | 0.00 |
| 3 | False | True | 58.49 | 59.01 | 26.61 | 12.42 | 1.67 | 1.83 |
| 4 | True | True | 56.98 | 59.81 | 49.50 | 12.58 | 2.06 | 0.00 |
| 5 | True | True | 59.35 | 59.79 | 18.50 | 12.53 | 2.25 | 0.00 |
| 6 | False | True | 57.20 | 58.21 | 33.29 | 11.63 | 1.64 | 1.78 |
| 7 | True | False | 55.50 | 59.78 | 50.12 | 12.71 | 3.44 | 0.00 |
| 8 | False | False | 58.22 | 59.22 | 32.62 | 13.11 | 4.70 | 1.81 |

Closed Steam UI: baseline57.89..58.22images/s, direct-only55.50..57.44 (regression in these short intervals), stretch-only57.20..58.49, combined56.98..59.35. No consistent additional FPS gain at1080 over the already enabled3threads; viewport time falls3.44..5.11→1.64..2.25ms/job and copy0 with direct. Report slow and irregular trials, not only59.35. Initial three-thread improvement versusOriginal44 remains the separate earlier experiment, not caused solely by these new options.

Remaining lag is not attributed to GC: no GC pause telemetry was captured. Combined trial3 had27repeat rows but only3Graphics intervals>25ms; two had scheduler~17ms, one had~32ms interval with Graphics~0.025ms. Trial4 had3repeat rows and2intervals>25ms, one mostly outsideGraphics and another scheduler~16.8ms. A repeated image does not by itself prove a GC stop. OutsideGraphics delay can be game/Ruby/GC/OS and needs dedicated evidence.

## Open Steam interface

User confirmed ShiftTab opens and the game image looks normal. User requested the open-UI measurement: two10s traces in2026-10-14-remote2-overlay-open-171829 gave12.972/12.961images/s,56.742/57.775updates/s,overlay57.65/57.69ms per overlay frame,capture1.548/1.563ms per overlay frame,missingcapture/dropped0. Overlay_ms per Graphics.update is13ms because many updates do not render; do not confuse it with58ms per overlay frame.

Same open UI, subsequent3/0/0/3 comparison2026-10-14-remote2-overlay-modes-171958:parallel11.34/12.91images/s,Original11.87/11.78; no meaningful rendering-mode solution to this dominant open-UI cost. UI paint flag g_drew_this_frame(PDB6e43RVA0x486c95)20/20read-only samplestrue. AFTER timing,30brief main-thread stack samples:19Tex_DrawRect,8win32u,3RGSS301. Software overlay rasterizer dominates these samples; GDI also contributes. This is separate from the earlier600ms DC-readback bug, which remains removed. No overlay rasterizer optimization included in this renderer commit. Overlay trace modes restored3 and new optionsON.

## Correctness, UI and persistence

x86ReleasePASS. FullRGBAworker/reference plus GDI source RGB tests:1920x1080(...workers-1920x1080-165954)21cases×6;2560x1440(...workers-2560x1440-170438)23cases×6, including odd clip,blends0/1/2,tone/color,Plane,mirror/scaled serial andfractional641x479source for2/3threads. Native mode2/3 additionally exercised. Local option matrix each8cases×6RGBA and4directcases×6RGB PASS. GDI ignores alpha; fullRGBA is the compositor comparison, not the GDI check.

Three initial1440 direct-output validator attempts170109/170223/170332 failed at desktop/window readback with actual0 at(0,0). GetClipBox exposed2538x1440 despite logical2560x1440 (monitor2560x1600). Full windowDC readback was not a reliable full-frame oracle. Validator now BitBlts the exact selected source bitmap into an independent full-sized offscreen target and compares RGB; all supported source pixels pass. This verifies native source DC output and compositor pixels, not that hidden/clipped window pixels are displayed. Failed logs retained.

Native lastframe/snapshots/menu/fallback/title backgrounds mode0/2/3 onMap0931920x1080(HRFixON,map_originalOFF)PASS:2026-10-14-last-frame-170719. Freeze/transition center-color sequences versusOriginal mode0/2/3PASS...workers-1920x1080-171603; first171533 lacked the optional Ruby lastframe wrapper and failed before comparison, fixed with native last_frame_copy. F12Map0931920x1080PASS...direct-f12-170819 and170952; second explicitly resets validation counters after reset and checks six NEWRGBA/RGB comparisons. Initial Python adapter quoting error occurred before test launch; fixed before successful run.

Display→Rendering now includesRender threads1..3,Parallel viewport scaling,Direct frame output. English keys and Russian strings use existing I18n; no hardcoded Russian UI. Defaults1/OFF/OFF, stored:display keys:render_threads/:parallel_stretch/:direct_output. Applies immediately, restores nextprocess/F12 independently of menu; invalid settings ignored; missing optional APIs do not break old mode restoration; failed setters do not overwrite saved settings. Ruby facade workers=/parallel_stretch=/direct_output= shares persistence. Scale disabled for1thread orrendererOFF; direct disabled forrendererOFF. Old measuredpreview getter falls back to status only for menu reads; final native getter avoids that poll.

Host Display21tests/126assertionsPASS, facade15/79PASS. Native menu apply→diskNVRAMStore reread→resetnativeoptions→restore→6RGBA+6GDIRGB→OFFmemory0PASS:...workers-1920x1080-173530 and173723; second opens actual menu and captures renderer-menu-options.bmp, visually checked. Saved-options F12PASS...menu-options-f12-174004. Final x86 buildfe05efc1e48097bd351774b186072e7ef3be71d82f0da9c57f024f1ae9a861d8 differs from measured6e43 only by the added native boolean getter.

Second-PC installation: initial direct/stretch6e43 DLL backup171147,settings source scripts13/996 backed upmenu-backup20261014-173932 and replaced with packed legacy equivalents of framework sources. No unrelated scripts/config/saves replaced. Options3/ON/ON saved throughRendererSettings. With game later closed, finalDLLfe05 installed backup174420 and interactive task launch removed. New process18892 verifiedScene_Title,mode3/workers3/stretchtrue/directtrue/overlayready/missing0 fromsavedNVRAM (...render-direct-stretch-174422/restart-options.json). Both options now persist, superseding earlier notes about process-only selection. Local installed game remains unchanged. Russian translation merge preserves old file text/keys, backup.ru.rb.renderer-backup; labels verified by UTF8 codepoints (HTTP raw text has a legacy charset presentation issue). Two translationHTTP requests failed because game was closed, not code/policy; retry after restart succeeded; stdout CP1251 printing failure was diagnostic-only.

Glyph question was observation only, noGlyphCachechanges: liveHRFixbeforemenu99896ownedbytes,198entries/6fonts,evictions0,hits79936/calls80230. Afteruseropenedmenu194460ownedbytes(~190KiB,2.3% of8MiB),595entries/11fonts,evictions0,hits338783/calls339653; raw2026-10-14-glyph-menu/menu-status.json. Cumulative totals across different times, not controlled menu allocation benchmark; allocator overhead excluded. HRFix viewport upscaling does not itself scale glyph masks; actual font descriptions/sizes determine working set.

All recording sessions ended. Changes are ready for the requested scoped renderer/menu commit; CI/push and unrelated existing modifications excluded. Raw reports remain in workspace docs/performance; this report is also copied into the repository for review.
