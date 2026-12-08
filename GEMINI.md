# GEMINI.md - Grabby

Cross-platform, zero-bloat screenshot capture and annotation app (GPL-3.0) for **Linux/Wayland** (`thinkMitters`) and **macOS** (`macMitters`).

## Repository Layout

- `linux/` - Native Wayland app (Tauri v2: strict TypeScript + Vite + HTML5 Canvas frontend, Rust backend for `grim`/`slurp`/`wl-copy` and `~/Pictures/Grabby/` I/O).
  - `linux/src/` - TypeScript frontend (`models.ts`, `renderer.ts`, `main.ts`, `styles.css`).
  - `linux/src-tauri/` - Rust Tauri v2 shell (`src/main.rs`, `Cargo.toml`, `tauri.conf.json`).
  - `linux/scripts/build-linux.sh` - Runs `tsc --noEmit && vite build`, compiles release binary, installs `~/.local/bin/grabby`, 512px icon, and `com.kylegrealis.grabby.desktop`.
- `macos/` - Native macOS menu-bar app (SwiftPM, SwiftUI + AppKit + CoreImage + Carbon hotkeys).
  - `macos/Package.swift` - Swift 5.10 package manifest (macOS 14+).
  - `macos/Sources/Grabby/` - App source (`AppDelegate`, `HotkeyManager`, `CaptureService`, `Models`, `ImageRenderer`, `EditorCanvasView`, `EditorWindowView`).
  - `macos/Resources/AppIcon.icns` - Multi-resolution Retina macOS squircle icon.
  - `macos/scripts/build-app.sh` - Builds release binary, packages `/Applications/Grabby.app` (override with `INSTALL_DIR`), and signs with `"Grabby Dev"` cert if present (falls back to ad-hoc `-`).
- `assets/` - Source icon artwork (`grabby-icon.jpg`).
- `.github/workflows/release-macos.yml` - Builds downloadable `Grabby-macOS.zip` on `v*` tag push.

## Build & Verify

### Linux (`thinkMitters`)
```bash
chmod +x linux/scripts/build-linux.sh && ./linux/scripts/build-linux.sh
grabby --latest
```

### macOS (`macMitters`)
```bash
./macos/scripts/build-app.sh
pkill -x Grabby || true
open /Applications/Grabby.app
```

## Engineering Notes & Gotchas

- **Cross-Platform Parity:** Keep single-key shortcuts (`V/A/R/N/T/B/S/C`), draggable handles on arrows/boxes, `~/Pictures/Grabby/Grabby_YYYY-MM-DD_HH-mm-ss.png` auto-save naming, and `Copy` / `Save` / `Save & Copy` behavior aligned between `linux/` and `macos/`.
- **App ID:** Both platforms use `com.kylegrealis.grabby` (used by Wayland compositors like Niri for floating window rules and by macOS bundle/TCC identity).
- **macOS CommandLineTools `@State` Macro:** macOS 27 CommandLineTools does not bundle `libSwiftUIMacros.dylib`; use `ObservableObject` + `@ObservedObject` instead of `@State` in SwiftUI views so `swift build` works without full Xcode.
- **macOS Global Hotkey (`PrtSc`):** Default binding is `kVK_F13` (`keyCode 105`), which macOS maps from USB HID `Print` (`KC_PSCR`). Configurable via the built-in Hotkey Recorder.
