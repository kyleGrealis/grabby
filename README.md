<p align="center">
  <img src="assets/grabby-logo.png" alt="Grabby logo" width="140" />
</p>

<h1 align="center">Grabby</h1>

<p align="center">
  A fast, zero-bloat, open-source screenshot capture and annotation app for <strong>Linux (Wayland)</strong> and <strong>macOS</strong>, licensed under <strong>GPL-3.0</strong>.
</p>

<p align="center">
  <img src="assets/grabby-example.png" alt="Grabby annotated screenshot example" width="760" />
</p>

## Features

- **Instant capture:** Area selection, full screen, or window capture (`grim` + `slurp` on Wayland; native `screencapture` on macOS).
- **Full annotation suite:**
  - `A` Arrow (draggable start/tip handles to re-aim + drag shaft to move)
  - `R` Box / Rectangle (4 corner resize handles + drag to move)
  - `N` Auto-incrementing Step Badges (`1`, `2`, `3`)
  - `T` Text Callouts
  - `B` Pixelate / Blur redaction
  - `S` Spotlight / Dim outside selection
  - `C` Crop + Resize (`100%` / `75%` / `50%` / `25%`)
  - `V` Select / Move (`Delete` removes selected, Undo/Redo)
  - **Frame toggle:** Rounded corners + drop shadow + gradient backdrop (`Slate`, `Ocean`, `Sunset`, `Light`)
- **Recent Captures tray:** Horizontally scrollable thumbnail strip at the bottom of the editor.
- **Zero-friction output:**
  - **Copy** (`Ctrl+C` / `Cmd+C`) copies to clipboard and keeps editing
  - **Save** (`Ctrl+S` / `Cmd+S`) saves a PNG to `~/Pictures/Grabby/` and keeps editing
  - **Save & Copy** (`Enter`) saves to `~/Pictures/Grabby/`, copies to clipboard, and closes

---

## Install (Linux / Wayland)

### Prerequisites
- Node.js + npm, Rust (`cargo`)
- WebKitGTK (`webkit2gtk-4.1`, `gtk3`)
- Wayland capture & clipboard utilities (`grim`, `slurp`, `wl-clipboard`)

### Build & Install
```bash
git clone https://github.com/kyleGrealis/grabby.git
cd grabby
chmod +x linux/scripts/build-linux.sh
./linux/scripts/build-linux.sh
```

This builds the native Tauri v2 + TypeScript binary and installs `~/.local/bin/grabby`, the app icon, and a `.desktop` launcher (`com.kylegrealis.grabby`).

### CLI Usage
```bash
grabby               # Select region and open editor
grabby --full        # Capture full screen and open editor
grabby --latest      # Open most recent capture from ~/Pictures/Grabby
grabby photo.png     # Annotate an existing image
grim -g "$(slurp)" - | grabby -   # Read PNG from stdin
```

### Compositor Keybinds
Bind any key you like in your Wayland compositor:

- **Niri (`~/.config/niri/cfg/keybinds.kdl`):**
  ```kdl
  Print       { spawn "grabby"; }
  Mod+Shift+S { spawn "grabby"; }
  Ctrl+Print  { spawn "grabby" "--full"; }
  ```
- **Hyprland (`hyprland.conf`):**
  ```ini
  bind = , Print, exec, grabby
  bind = SUPER SHIFT, S, exec, grabby
  ```
- **Sway (`config`):**
  ```text
  bindsym Print exec grabby
  ```

---

## Install (macOS)

### Option 1: Download from GitHub Releases
1. Download `Grabby-macOS.zip` from the latest Release, unzip, and drag **Grabby.app** into `/Applications`.
2. Because Grabby is not notarized with a paid Apple Developer account, macOS Gatekeeper will warn on first launch. Run once in Terminal (or click **Open Anyway** in *System Settings -> Privacy & Security*):
   ```bash
   xattr -cr /Applications/Grabby.app
   ```
3. Launch Grabby (Spotlight `Cmd+Space` -> `Grabby`) and grant **Screen Recording** permission when prompted.
4. Click the menu bar icon -> **Set Hotkey...** to bind any key (defaults to `PrtSc` / `F13`).

### Option 2: Build from Source (requires Xcode Command Line Tools)
```bash
git clone https://github.com/kyleGrealis/grabby.git
cd grabby
./macos/scripts/build-app.sh
open /Applications/Grabby.app
```

---

## Keyboard Shortcuts

| Key | Action |
| :--- | :--- |
| `V` / `A` / `R` / `N` | Select / Arrow / Box / Step Badge |
| `T` / `B` / `S` / `C` | Text / Blur / Spotlight / Crop |
| `Delete` | Delete selected annotation |
| `Ctrl+Z` / `Cmd+Z` | Undo (`+Shift` to Redo) |
| `Ctrl+C` / `Cmd+C` | Copy to clipboard |
| `Ctrl+S` / `Cmd+S` | Save to `~/Pictures/Grabby/` (keep editing) |
| `Enter` | Save, copy, and close editor |

## Planned Features

- **Video screen markups:** Live drawing overlays during screen recording and timestamped post-production annotation compositing (paired with the `talk-cleanup` skill).

## License

GNU General Public License v3.0. See [LICENSE](LICENSE).
