# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Development]

## [0.2.2] - 2026-12-11

### Added
- **PipeWire microphone picker & toolbar menu on Linux:** Choose any PipeWire/PulseAudio microphone (skipping desktop monitor sinks), mute audio, trigger delayed or fullscreen captures, and toggle cursor/theme from a new compositor-agnostic menu button next to Redo.
- **Custom frame color wheel & clickable swatches on Linux:** Replaced the frame backdrop dropdown with 4 gradient swatches (`Slate`, `Ocean`, `Sunset`, `Light`) plus a 5th custom color-wheel picker.
- **Wrapped, resizable text callouts:** Long text callouts now wrap onto multiple lines automatically with a draggable right-edge handle to adjust width on both Linux and macOS.
- **Persistent custom save folder:** Pick any save directory via *Choose Save Folder...* on both Linux and macOS, persisted across restarts and reboots.

### Changed
- **Fatter default line thicknesses:** Shifted stroke presets to `Thin` (`4.5`), `Med` (`7.5`, new default), and `Bold` (`11`) across Linux and macOS.

### Fixed
- **macOS `Frame` toolbar button wrap:** Locked the `Frame` button to a single line so narrower screenshots never wrap it onto two lines.

## [0.2.1] - 2026-12-11

### Added
- **Microphone selector on macOS:** Pick any connected audio input (or System Default) directly from the new **Microphone** submenu in the menu bar, with your choice saved automatically.

### Fixed
- **Clean microphone audio on macOS:** Fixed clipping static when recording with mono USB microphones (such as the Shure MV7+) and enabled microphone recording on macOS 14+ instead of macOS 15+ only.

## [0.2.0] - 2026-12-08

### Added
- **Screen recording with MP4 and GIF export:** Record any screen area on both macOS and Linux, copy the saved clip straight to your clipboard, and convert recordings to looping GIFs with one click.
- **Microphone audio recording:** Capture microphone audio during screen recordings on Linux (`wf-recorder --audio`, opening Grabby with a preview frame plus **Open Video** and **Export GIF** actions) and macOS (native `SCStream` AAC audio with a **Record Microphone Audio** menu bar toggle).
- **2.5x magnifier loupe on macOS:** Region capture on macOS freezes all displays with a pixel-accurate 2.5x purple loupe, `Space` window snap, and `R` to switch into recording mode.
- **Light/Dark appearance & cursor toggle:** Switch between Light and Dark themes (plus System on macOS) and choose whether to include your mouse cursor in captures, with preferences saved automatically.
- **Recents tray management:** Hide individual items, clear the tray, or restore dismissed items inline, with PNG, MP4, and GIF captures all shown together.

### Changed
- **Single-instance capture swap on Linux:** Taking a new screenshot or finishing a recording while Grabby is already open now updates the existing window in-place instead of opening a second window.
- **Instant headless recording toggle on Linux:** Running `grabby --record` starts and stops recording with zero window flash, styled Catppuccin `slurp` selection, and desktop notifications.
- **Smooth recent switching on macOS:** Selecting a recent capture swaps it in-place without bouncing the editor window.

## [0.1.0] - 2026-12-07

### Added
- **Linux (Wayland) app (`linux/`):** Native Tauri v2 + strict TypeScript + HTML5 Canvas editor with `grim`/`slurp`/`wl-copy` capture and clipboard backend (`app_id: com.kylegrealis.grabby`), CLI flags (`--full`, `--latest`, file path), and automated installer (`linux/scripts/build-linux.sh`).
- **macOS app (`macos/`):** Zero-dependency SwiftPM menu-bar app (`/Applications/Grabby.app`) using `/usr/sbin/screencapture`, CoreImage pixelation, Carbon global hotkey (`PrtSc`/`F13` default + built-in hotkey recorder), dynamic `Cmd+Tab`/Dock activation policy, and Spotlight reopen support.
- **Cross-platform annotation suite:** Vertical left tool rail (`V` Select, `A` Arrow, `R` Box, `N` Auto-incrementing Step Badges, `T` Text Callout, `B` Pixelate/Blur, `S` Spotlight/Dim, `C` Crop), draggable endpoint/corner handles, click-outside deselection, context-sensitive `Low/Med/High` blur strength dropdown, `Thin/Med/Bold` stroke dropdown, live `Frame` rounded shadow backdrop (`Slate`, `Ocean`, `Sunset`, `Light`), `Size` export scaling (`100%`/`75%`/`50%`/`25%`), instant floating hover tooltips, horizontal Recent Captures tray, and `Copy` / `Save` / `Save & Copy` to `~/Pictures/Grabby/`.
- **Packaging & licensing:** GPL-3.0 `LICENSE`, custom crumpled-Polaroid app icon (`AppIcon.icns` & 512px PNG), Linux-first `README.md`, `GEMINI.md`, and GitHub Actions macOS release workflow (`.github/workflows/release-macos.yml`).
