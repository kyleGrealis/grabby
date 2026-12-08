# Project Decision Log

This document records technical and architectural decisions made throughout the lifecycle of this project.

Entries are ordered chronologically with newest entries at the top.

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
