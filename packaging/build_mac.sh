#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$ROOT/.venv/bin/python"
if [ ! -x "$PY" ]; then
    PY="python3"
fi

cd "$ROOT"

# Optional app icon: only passed to PyInstaller when the asset exists.
# "${ICON_ARGS[@]:+${ICON_ARGS[@]}}" stays safe on macOS's bash 3.2 with set -u.
ICON_ARGS=()
if [ -f "$ROOT/assets/app_icon.icns" ]; then
    ICON_ARGS=(--icon "$ROOT/assets/app_icon.icns" --add-data "assets:assets")
fi

"$PY" -m PyInstaller \
    --noconfirm \
    --clean \
    --windowed \
    --osx-bundle-identifier "com.psa.nac-toolkit" \
    --name "NAC-Toolkit" \
    --add-data "components:components" \
    --add-data "esp32/prebuilt:esp32/prebuilt" \
    --collect-submodules esptool \
    --collect-data esptool \
    --hidden-import serial.tools.list_ports \
    ${ICON_ARGS[@]:+${ICON_ARGS[@]}} \
    gui_main.py

APP_PATH="$ROOT/dist/NAC-Toolkit.app"
DMG_PATH="$ROOT/dist/NAC-Toolkit-macOS.dmg"
if [ -d "$APP_PATH" ] && command -v hdiutil >/dev/null 2>&1; then
    rm -f "$DMG_PATH"
    hdiutil create -volname "NAC-Toolkit" -srcfolder "$APP_PATH" -ov -format UDZO "$DMG_PATH"
    echo "DMG created: $DMG_PATH"
fi
