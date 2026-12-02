# Aerial Screensaver for Omarchy

A native, hardware-accelerated Apple TV Aerial video screensaver plugin for [Omarchy](https://omarchy.org/).

![Aerial Screensaver for Omarchy](preview.png)

**Aerial Screensaver** runs directly inside `omarchy-shell` using Quickshell's native `WlrLayer.Overlay` and `QtMultimedia` (Qt 6 / FFmpeg VA-API hardware HEVC decode). When inactive, the overlay and decoder are completely unmounted for **0 MB VRAM** and **0% CPU/GPU** overhead.

## Features

- **100% native & zero external dependencies:** Runs directly in `omarchy-shell` with Qt 6 Multimedia (FFmpeg hardware VA-API HEVC decode).
- **Zero idle overhead:** The fullscreen overlay and hardware video decoder are only instantiated while the screensaver is running and are fully destroyed after fade-out.
- **Instant start with hybrid streaming + bounded LRU cache:** Streams immediately on first launch while silently prefetching clips into `~/.cache/aerial-omarchy/videos/` with an automatic LRU disk cap (`2` / `5` / `10` / `20 GB`), one-click **Fill Cache Now** to pre-populate up to your cap, and a **Cycle through cached scenes only?** option (`Always`, `On battery`, or `Never`) to save battery and bandwidth.
- **Smart Auto quality & smooth slow-motion playback:** Defaults to calm `0.5×` half-speed playback (`0.25×` / `0.5×` / `0.75×` / `1×` configurable). Automatically prefers Apple's 240 fps FRC 4K HEVC masters on AC power with high-resolution/ultrawide displays (`>= 2560px`) for silky-smooth `120 fps` half-speed playback at ~46% lower streaming bandwidth per minute, and clamps 30 fps clips (`1080p HEVC` on battery or `<= 1920px` panels, or previously cached 30 fps clips) at cinema `24 fps` (`0.8×`) so motion is never choppy.
- **Time-of-day & category filtering:** Matches daytime/nighttime aerials to your local clock (`Auto`, `All`, `Day`, `Night`) and filters across `Landscape`, `Cityscape`, `Underwater`, and `Space` (152 Apple Aerial clips), plus optional local video folders (`MP4`, `MOV`, `MKV`, `WEBM`).
- **Multi-monitor native:** Covers every connected monitor simultaneously with synchronized playback (`Synced`, default) or distinct clips per screen (`Different`), cropped cleanly with `PreserveAspectCrop` so 16:9 aerials fill 16:10 and 21:9 ultrawides edge-to-edge.
- **Apple TV-style HUD:** Toggleable minimal clock and location caption overlay, plus `Right` / `Space` / `N` to skip to the next clip without dismissing.
- **Seamless Omarchy idle & lock integration:** Reads `idle.screensaver` directly from `~/.config/omarchy/shell.json`, respects Wayland fullscreen video inhibitors and Omarchy's **Stay Awake** toggle, stops playback immediately when the session locks, and cleanly suppresses/restores Omarchy's built-in ASCII screensaver when toggled on or off.

## Install

```bash
omarchy plugin add https://github.com/rmbusch/aerial-omarchy.git --enable
```

The widget defaults to the `tray` section of the bar. Move it anywhere on the bar with:

```bash
omarchy bar move rmbusch.aerial-screensaver --section right
```

## Update

```bash
omarchy plugin update rmbusch.aerial-screensaver && omarchy restart shell
```

## Remove

```bash
omarchy plugin remove rmbusch.aerial-screensaver
```

If you want to restore Omarchy's built-in ASCII screensaver first, toggle Aerial **Off** in the panel before removing (or run `omarchy toggle screensaver`). Cached videos and settings live under `~/.cache/aerial-omarchy` and `~/.config/aerial-omarchy` and can be removed anytime:

```bash
rm -rf ~/.cache/aerial-omarchy ~/.config/aerial-omarchy ~/.local/state/aerial-omarchy
```

## Usage

### Bar / tray icon (`󰿎`)
- **Left click:** Open the Aerial settings panel
- **Middle click:** Launch a preview immediately
- **Right click:** Toggle Aerial screensaver on/off

### Panel shortcuts
- `P`: Launch preview
- `E`: Toggle enabled / disabled
- `Esc`: Close panel
- `Tab`: Switch to adjacent Omarchy panel

### While the screensaver is playing
- `Right Arrow`, `Space`, or `N`: Skip to the next Aerial clip without dismissing
- Any other key, mouse click, or mouse movement: Dismiss immediately

### Optional Hyprland hotkey

Add a shortcut to `~/.config/hypr/bindings.lua` (falls back to Omarchy's stock ASCII screensaver if Aerial is disabled):

```lua
o.bind("CTRL + ALT + S", "Launch screensaver", "omarchy-shell aerial-screensaver launch >/dev/null 2>&1 || omarchy-launch-screensaver force")
```

## IPC Reference

```bash
omarchy-shell aerial-screensaver launch                        # Start screensaver immediately
omarchy-shell aerial-screensaver stop                          # Dismiss screensaver
omarchy-shell aerial-screensaver next                          # Skip to next aerial while active
omarchy-shell aerial-screensaver toggle                        # Toggle active screensaver
omarchy-shell aerial-screensaver status                        # Print live JSON status
omarchy-shell aerial-screensaver prefetchNow                   # Prefetch one clip into cache
omarchy-shell aerial-screensaver fillCache                     # Prefetch clips until cache limit is met
omarchy-shell aerial-screensaver stopFillCache                 # Stop an in-progress cache fill
omarchy-shell aerial-screensaver refreshCatalog                # Re-sync catalog metadata (also runs daily)
omarchy-shell aerial-screensaver clearCache                    # Delete cached video files
omarchy-shell aerial-screensaver setSetting <key> <jsonValue>  # Update a setting
```

## Configuration & Local Videos

Settings are saved automatically in `~/.config/aerial-omarchy/settings.json`:

| Key | Default | Values |
| --- | --- | --- |
| `enabled` | `true` | `true` / `false` |
| `quality` | `"auto"` | `"auto"`, `"4k"`, `"1080p"`, `"1080p-h264"` |
| `playbackRate` | `0.5` | `0.25`–`2.0` (automatically enforces a 24 fps smoothness floor on 30 fps clips) |
| `timeOfDay` | `"auto"` | `"auto"`, `"all"`, `"day"`, `"night"` |
| `categories` | all 4 | `["landscape", "cityscape", "underwater", "space"]` |
| `multiMonitor` | `"same"` | `"same"`, `"different"` |
| `showClock` | `true` | `true` / `false` |
| `showCaption` | `true` | `true` / `false` |
| `cacheLimitGb` | `5` | `0`–`100` (`0` disables caching) |
| `cacheOnlyMode` | `"battery"` | `"always"`, `"battery"`, `"never"` |
| `prefetchEnabled` | `true` | `true` / `false` |
| `localVideoDir` | `""` | Optional folder of local `.mov`/`.mp4`/`.mkv`/`.webm` clips |

To mix in your own local videos:

```bash
omarchy-shell aerial-screensaver setSetting localVideoDir '"/path/to/your/videos"'
```

### Files written by the plugin
- `~/.config/aerial-omarchy/settings.json` — persisted user settings
- `~/.cache/aerial-omarchy/catalog.json` — sanitized Apple Aerial metadata cache
- `~/.cache/aerial-omarchy/videos/` — LRU-bounded video cache
- `~/.local/state/aerial-omarchy/status.json` — live status shared between service and bar panel

## Network & Privacy Disclosure

This plugin sends **no telemetry** and requires **no credentials**. It only contacts two fixed public endpoints:

1. `https://raw.githubusercontent.com/OrangeJedi/Aerial/master/videos.json` — synced on startup and once daily while on AC power (or via `refreshCatalog` IPC) to fetch clip metadata and Apple CDN URLs (4 MB cap, 15s timeout, sanitized strictly before saving).
2. `http://sylvan.apple.com/...` — Apple's Aerial video CDN for streaming and optional background prefetching. Only URLs hosted on `sylvan.apple.com` with video extensions are accepted; HTTP is used because Apple's `sylvan.apple.com` HTTPS endpoint serves an Apple-internal CA certificate that is not in standard Linux trust stores.

Background caching seeds the first 3 clips on initial install (so cached-only playback always has scenes ready even on battery), then prefetches one clip at a time up to your configured `cacheLimitGb` cap unless paused by **Cycle through cached scenes only?** or disabled by setting `cacheLimitGb` to `0`.

## Requirements

- Omarchy 4.0+ (`omarchy-shell` / Quickshell)
- `qt6-multimedia` and `qt6-multimedia-ffmpeg` (pre-installed on Omarchy)
- `python3` (standard library only, used by `bin/aerial-cache.py`)

## Development & Testing

```bash
node tests/test_model.mjs
python3 tests/test_cache.py
omarchy plugin validate .
```

## Credits & Disclaimer

- Aerial video footage is served directly from Apple's public Aerial CDN and remains the property of Apple Inc.
- Video catalog metadata is sourced from [OrangeJedi/Aerial](https://github.com/OrangeJedi/Aerial).
- Unofficial community plugin for Omarchy — not affiliated with or endorsed by Apple Inc.

## License

[MIT](LICENSE)
