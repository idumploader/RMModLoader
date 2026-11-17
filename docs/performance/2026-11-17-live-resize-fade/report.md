# Live resolution change: incomplete fade

User reproduction: increasing resolution during play leaves the bottom/right of the map visible during transfers. Starting the process at the larger resolution works.

Live installation: `C:/Program Files (x86)/Steam/steamapps/common/BLACK SOULS II_ModLoader`. HTTP observation: initially Title 1600x900; user loaded a map and increased to 1920x1080. Original map size enabled; parallel renderer mode 0. All three map viewports were 1920x1080, while GameFrame brightness and frozen-transition sprites/surfaces remained 1600x900.

IDA confirms `real_resize_screen` at RVA 0x20D0 only resizes Screen. Startup allocates GameFrame+0x24C/0x254 surfaces and binds +0x250/+0x258 sprites. Graphics.brightness uses +0x250. Native RxSprite surface setter at RVA 0x1D180 takes `(this, surface, RECT*)` (ret 8) and refreshes source/destination bounds without changing blend/opacity/visibility/z. The IDA database is a separate RGSS dump; live addresses, vtable and dimensions were cross-checked in the user's process.

Fix: `HRFixScreenBuffers` prepares replacement CPU canvas, brightness and transition buffers before resizing. Allocation failures leave existing buffers intact. After successful resize it rebinds sprites with the native setter, updates GameFrame ownership and destroys superseded surfaces. Buffers already matching the target size are retained. Existing renderer/overlay shutdown and resize rollback remain in place.

Validation:

- MSVC x86 Release ModLoader/Loader build PASS. Missing cached Ninja was restored from the installed VS Ninja executable; project generator and CRT unchanged.
- A small x86 helper compiled from the exact production header repaired the running 1920x1080 process (old installed ModLoader DLL remains loaded).
- Before repair: brightness 0 left 40 nonblack points out of 187 grid samples. After repair: 0/187. Brightness 123 preserved across rebinding; repeated same-size repair successful. See `live-repair.json`.
- White test layer below engine brightness: full RGBA equality against a uniform expected image at brightness 0, 128, 255 PASS (actual 0, 127, 255). Repeated after Graphics.freeze/transition(1): PASS. See `full-frame.json`, `transition-and-session-fix.json`.
- Brightness restored to 255; scene/map/player progress not changed by probes. Temporary Ruby wrapper repairs buffers after later resolution changes in this process. It is not installed on disk and uses `.tools/fade-buffer-check.dll`.
- Added full-frame brightness coverage to the existing live resize regression script; Ruby syntax PASS. The complete historical multi-resolution/F12 runner has not been rerun in this environment.

No FPS/timing benchmark or copy-volume measurement: this is a rendering correctness repair. Native fix in the new full DLL has not yet been installed/tested end-to-end in a fresh game process. Build includes the workspace's pre-existing uncommitted changes. No CI, commit or push changes.

Delivery: `.tools/live-resize-fade-preview.zip` includes ModLoader.dll and the previously requested Co-op/Display menu scripts and Russian translations; no game configuration, saves or NVRAM. DLL SHA256 `7d5ee5d1dacdfdda31440cdf61aefc8ae804809058b82481fc243e31a0510bc7`. Installed game files remain unchanged because the directory is outside writable roots.
