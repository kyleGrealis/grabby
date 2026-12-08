# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-07

### Added
- **Linux (Wayland) app (`linux/`):** Native Tauri v2 + strict TypeScript + HTML5 Canvas editor with `grim`/`slurp`/`wl-copy` capture and clipboard backend (`app_id: com.kylegrealis.grabby`), CLI flags (`--full`, `--latest`, file path), and automated installer (`linux/scripts/build-linux.sh`).
- **macOS app (`macos/`):** Zero-dependency SwiftPM menu-bar app (`/Applications/Grabby.app`) using `/usr/sbin/screencapture`, CoreImage pixelation, Carbon global hotkey (`PrtSc`/`F13` default + built-in hotkey recorder), dynamic `Cmd+Tab`/Dock activation policy, and Spotlight reopen support.
- **Cross-platform annotation suite:** Vertical left tool rail (`V` Select, `A` Arrow, `R` Box, `N` Auto-incrementing Step Badges, `T` Text Callout, `B` Pixelate/Blur, `S` Spotlight/Dim, `C` Crop), draggable endpoint/corner handles, click-outside deselection, context-sensitive `Low/Med/High` blur strength dropdown, `Thin/Med/Bold` stroke dropdown, live `Frame` rounded shadow backdrop (`Slate`, `Ocean`, `Sunset`, `Light`), `Size` export scaling (`100%`/`75%`/`50%`/`25%`), instant floating hover tooltips, horizontal Recent Captures tray, and `Copy` / `Save` / `Save & Copy` to `~/Pictures/Grabby/`.
- **Packaging & licensing:** GPL-3.0 `LICENSE`, custom crumpled-Polaroid app icon (`AppIcon.icns` & 512px PNG), Linux-first `README.md`, `GEMINI.md`, and GitHub Actions macOS release workflow (`.github/workflows/release-macos.yml`).
