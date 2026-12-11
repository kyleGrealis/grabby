# Project Decision Log

This document records technical and architectural decisions made throughout the lifecycle of this project.

Entries are ordered chronologically with newest entries at the top.

---

## 2026-12-11: PipeWire Source Filtering & Native Popover/Swatch Controls on Linux

- **Context / Problem**: Bare `wf-recorder --audio` defaulted to PipeWire desktop monitor sinks instead of microphones, and native HTML `<select>` dropdowns in WebKitGTK frequently failed to commit selections under Wayland/Niri.
- **Decision Taken**: Enumerated non-monitor PipeWire/PulseAudio inputs via `pactl list sources` (persisted in `~/.config/grabby/prefs.json` alongside a custom `save_dir`), replaced the Linux frame dropdown with 4 gradient swatch buttons + `<input type="color">`, and moved capture/mic/theme controls into an in-app `popover="auto"` toolbar menu.
- **Rationale & Trade-offs**: Keeps Grabby 100% compositor-agnostic with 0 MB idle RAM while eliminating WebKitGTK `<select>` bugs and matching macOS menu bar ergonomics. Personal top-bar integration lives separately in `dotfiles` as a Noctalia plugin.
- **Related Files**: `linux/src-tauri/src/main.rs`, `linux/index.html`, `linux/src/main.ts`, `linux/src/models.ts`, `linux/src/renderer.ts`

---

## 2026-12-11: Use `AVCaptureSession` + Device Picker for macOS Mic Recording

- **Context / Problem**: Feeding macOS 15+ `SCStreamOutputType.microphone` buffers directly into `AVAssetWriterInput` produced full-scale clipping static on mono 24-bit USB microphones (e.g., Shure MV7+), and users could not select a specific input device inside Grabby.
- **Decision Taken**: Replaced `SCStream` microphone capture with `AVCaptureSession` + `AVCaptureAudioDataOutput` delivering explicit 16-bit 48 kHz mono interleaved PCM re-timed onto `CMClockGetHostTimeClock()`, paired with a menu bar **Microphone** submenu persisted in `AppPreferences`.
- **Rationale & Trade-offs**: AVFoundation automatically resamples and downmixes any connected mic (USB mono, built-in stereo, Bluetooth) without static, and microphone recording now works on macOS 14+ instead of 15+ only. Slightly more capture lifecycle code (`startRunning`/`stopRunning` + PTS clock conversion).
- **Related Files**: `macos/Sources/Grabby/ScreenRecorder.swift`, `macos/Sources/Grabby/AppDelegate.swift`, `macos/Sources/Grabby/AppPreferences.swift`

---

## 2026-12-08: Native `ScreenCaptureKit` Loupe Overlay & `SCStream` Mic Recording on macOS

- **Context / Problem**: Apple's `/usr/sbin/screencapture -i` lacked a magnifier loupe, alignment guides, reliable tooltip/dropdown freezing with cursor preservation, and region video/GIF recording.
- **Decision Taken**: Replaced macOS interactive capture with a `ScreenCaptureKit` (`SCScreenshotManager`) multi-display freeze rendered in borderless `.screenSaver` `NSPanel` overlays (104px 2.5x Catppuccin purple loupe, `Space` window snap, `R` record toggle, with `screencapture` fallback). Region recording uses `SCStream` + `AVAssetWriter` (H.264 video + optional macOS 15+ `SCStreamOutputType.microphone` AAC audio) and native `ImageIO` looping GIF export.
- **Rationale & Trade-offs**: Zero external dependencies, preserves live cursor/tooltips/dropdowns natively, and keeps screenshots 1-step instant without post-drag confirmation bars.
- **Related Files**: `macos/Sources/Grabby/CaptureOverlayController.swift`, `macos/Sources/Grabby/CaptureService.swift`, `macos/Sources/Grabby/ScreenRecorder.swift`, `macos/Sources/Grabby/AppPreferences.swift`

---

## 2026-12-08: Native `slurp` + Headless CLI Recording Toggle & Single-Instance Socket on Linux

- **Context / Problem**: Attempting to replicate macOS's fullscreen 2.5x loupe inside a Tauri/WebKitGTK window caused Wayland/Niri `xdg_toplevel` startup blips, ~300ms WebKitGTK boot lag, single-monitor lock-in, and editor windows covering recorded areas.
- **Decision Taken**: Keep native `wlr-layer-shell` `slurp` for region selection, handle `--record`/`--stop`/`--discard` in pure Rust CLI *before* Tauri boots (persisting `wf-recorder --audio` state in `$XDG_RUNTIME_DIR/grabby-rec.json`), open Grabby with frame 1 + 1-click GIF export only after recording stops, and route new captures to an already-open Grabby window over `$XDG_RUNTIME_DIR/grabby-app.sock`.
- **Rationale & Trade-offs**: Matches native Wayland speed (<15ms, zero window blips, multi-monitor) across Niri, Hyprland, and Sway without compositor-specific rules. Trade-off is using a separate record hotkey (`grabby --record`) instead of an in-overlay `R` toggle on Linux.
- **Related Files**: `linux/src-tauri/src/main.rs`, `linux/src/main.ts`, `linux/index.html`

---

## 2026-12-07: Dual Native Architecture (Linux Tauri v2 + TypeScript, macOS SwiftUI + AppKit)

- **Context / Problem**: Needed a fast, subscription-free screenshot and annotation tool with identical ergonomics across Linux/Wayland (`thinkMitters`) and macOS (`macMitters`) without Electron memory bloat.
- **Decision Taken**: Built the primary Linux app in `linux/` using Tauri v2 (strict TypeScript + Vite + HTML5 Canvas frontend over a thin Rust shell invoking `grim`, `slurp`, and `wl-copy`) and the macOS counterpart in `macos/` using zero-dependency SwiftPM (SwiftUI + AppKit + CoreImage + Carbon hotkeys).
- **Rationale & Trade-offs**: Produces a 13 MB native Wayland binary with 0 MB idle RAM on Linux (spawned on-demand via compositor keybinds) and an instant-launch native macOS menu-bar `.app` using `screencapture`. Trade-off is maintaining two UI codebases, mitigated by keeping tool IDs, keyboard shortcuts, and `~/Pictures/Grabby/` output conventions strictly aligned.
- **Related Files**: `linux/src/main.ts`, `linux/src-tauri/src/main.rs`, `macos/Sources/Grabby/EditorWindowView.swift`

---

## 2026-12-07: Use `ObservableObject` Instead of `@State` in macOS SwiftPM Builds

- **Context / Problem**: macOS 27 CommandLineTools (`swift build`) without full Xcode fails to compile SwiftUI `@State` properties because `libSwiftUIMacros.dylib` (`SwiftUIMacros.StateMacro`) is not bundled.
- **Decision Taken**: Back all mutable SwiftUI view state with `ObservableObject` + `@ObservedObject` models instead of `@State` macros.
- **Rationale & Trade-offs**: Allows anyone with lightweight Xcode Command Line Tools to build `Grabby.app` from source in ~24 seconds without installing multi-gigabyte Xcode. Slightly more boilerplate for local UI state holders.
- **Related Files**: `macos/Sources/Grabby/AppDelegate.swift`, `macos/Sources/Grabby/EditorCanvasView.swift`, `macos/Sources/Grabby/EditorWindowView.swift`

---

## 2026-12-07: Local Self-Signed Code Signing (`Grabby Dev`) & Dynamic Activation Policy on macOS

- **Context / Problem**: Rebuilding an ad-hoc signed `.app` (`codesign --sign -`) changes its binary CDHash every build, causing macOS TCC to re-prompt for Screen Recording permission; additionally, pure `LSUIElement` menu-bar apps stay hidden from `Cmd+Tab` and can open behind active windows.
- **Decision Taken**: Auto-detect a local `"Grabby Dev"` Code Signing certificate in `macos/scripts/build-app.sh` (falling back to `-` in CI) and dynamically toggle `NSApp.setActivationPolicy` between `.regular` (when an editor window is open, paired with `orderFrontRegardless()`) and `.accessory` (when idle in the menu bar).
- **Rationale & Trade-offs**: Preserves Screen Recording grants across local rebuilds and gives native `Cmd+Tab`/Spotlight reopening without cluttering the Dock while idle. External users downloading GitHub Release zips still clear Gatekeeper once via `xattr -cr`.
- **Related Files**: `macos/scripts/build-app.sh`, `macos/Sources/Grabby/AppDelegate.swift`
