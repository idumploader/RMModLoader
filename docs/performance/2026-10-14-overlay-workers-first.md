

## 2026-10-14 — Steam Overlay raster workers, first remote comparison

Ryzen 7 2700 / RTX 4060 / Win10, user game Map108 at [22,10], 1920x1080, HRFix native-original map, renderer mode3, 3 raster threads, parallel viewport stretch and direct output ON. Steam interface left open by the user. Two measurements per overlay mode, order0/1/2/3/4/4/3/2/1/0, two-second warmup then eight-second sample; wall duration includes final SSH status retrieval (~8.7–9.0s). FPS here is native new completed images (collects minus skipped), not physical display presents or Steam's counter. Counter deltas are sampled at the game thread. No changes to scripts, config or saves. No GC attribution.

| Overlay mode | New images/s | Overlay ms/frame | Worker ms/collect (includes shared dispatch wait) | Copied bytes/frame |
| --- | --- | --- | --- | --- |
| 0 | 11.19–11.27 | 68.50–68.56 | 12.20–12.34 | 8294400 |
| 1 | 21.45–21.63 | 29.51–29.63 | 25.97–26.61 | 8294400 |
| 2 | 21.89–21.94 | 29.23–29.29 | 12.32–12.35 | 8294400 |
| 3 | 21.37–21.60 | 29.43–29.51 | 25.82–26.36 | 8294400 |
| 4 | 21.89–21.94 | 29.35–29.50 | 12.26–12.63 | 8294400 |

Mode0 serial/copy; mode1 shared-pool/copy; mode2 separate-pool/copy; mode3 shared-pool/COW; mode4 separate-pool/COW. Shared and separate pools approximately double throughput with open Steam, but sharing doubles measured game worker time because its coordinator waits for the same dispatch barrier. Separate helpers therefore are preferable here, though both pools can contend for memory and CPU resources. Every parallel sample recorded three large split operations per overlay frame. Capture missing stayed zero and renderer mode remained3. This series has only initial scene/map/position metadata; it lacks an independently recorded final position, so avoid claiming comprehensive movement/scene stability.

COW did NOT activate in this first DLL: borrowed_frames and materialized_frames stayed zero in modes3/4, all frames still copied8,294,400 bytes (~1.6ms). Thus modes3/4 do not prove any copy reduction. This negative result is retained. Next revision supports tightly packed negative pitch and records last native capture pitch; separate validation is required.

x86 Release build PASS. Native last-frame/snap/menu/title regression PASS (Steam OFF). Standalone actual overlay compositor versus old serial reference:576 full RGBA comparisons PASS, both orientations and1/2/3 threads, shared/separate pools, ordered layers, alpha, out-of-range/reversed UV and clipping. Frame ownership/COW isolation tests PASS. Follow-up signed-pitch tests also pass. Synthetic timing on local PC for40 large textured rectangles after8 warmups:1080p29.07/14.74/9.89ms (1/2/3 threads),1440p51.91/26.82/18.31ms. This is NOT game FPS, not a pure hardware comparison, and a short separate native last-frame runner overlapped the tail of the local test; subsequent development reruns overlapped compilation and are not controlled performance baselines.

Raw logs: `docs/performance/2026-10-14-remote2-overlay-workers-open-181639/`, `docs/performance/2026-10-14-overlay-workers-local-181531/`, `docs/performance/2026-10-14-last-frame-181541/`. First installed experimental DLL SHA2567a55449ccc4a8b37fe8ff6bd9413a098bc52d2b2f08f14d6b2920382f5ff5bdb, remote backup originalfe05 under `C:/Users/ADMIN/codex-overlay-diagnostics/backup-20261014-181554`; install manifest `docs/performance/2026-10-14-render-overlay-workers-181557/`. Default experimentOFF, session-only diagnostic setter; not committed, CI unchanged.
