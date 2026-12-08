#!/usr/bin/env bash
set -euo pipefail

LINUX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN_DIR="${HOME}/.local/bin"
APP_DIR="${HOME}/.local/share/applications"
ICON_DIR="${HOME}/.local/share/icons/hicolor/512x512/apps"

cd "${LINUX_DIR}"
echo "Installing frontend dependencies & typechecking..."
npm install --no-audit --no-fund
npm run build

echo "Building Grabby (Rust + Tauri v2 release)..."
(cd src-tauri && cargo build --release --features custom-protocol)

BIN_PATH="${LINUX_DIR}/src-tauri/target/release/grabby"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: compiled binary not found at ${BIN_PATH}" >&2
  exit 1
fi

mkdir -p "${BIN_DIR}" "${APP_DIR}" "${ICON_DIR}"
cp "${BIN_PATH}" "${BIN_DIR}/grabby.tmp"
chmod +x "${BIN_DIR}/grabby.tmp"
mv -f "${BIN_DIR}/grabby.tmp" "${BIN_DIR}/grabby"

if [[ -f "${LINUX_DIR}/src-tauri/icons/icon.png" ]]; then
  cp "${LINUX_DIR}/src-tauri/icons/icon.png" "${ICON_DIR}/com.kylegrealis.grabby.png"
fi

cat > "${APP_DIR}/com.kylegrealis.grabby.desktop" <<EOF
[Desktop Entry]
Name=Grabby
Comment=Fast screenshot capture and annotation
Exec=${BIN_DIR}/grabby --latest
Icon=com.kylegrealis.grabby
Terminal=false
Type=Application
Categories=Graphics;Utility;
StartupWMClass=com.kylegrealis.grabby
EOF

echo "Installed: ${BIN_DIR}/grabby"
echo "Desktop entry: ${APP_DIR}/com.kylegrealis.grabby.desktop"
