#!/usr/bin/env python3
"""Desktop GUI entry point for Windows and macOS."""

from __future__ import annotations

import sys
from pathlib import Path

from PySide6.QtGui import QIcon
from PySide6.QtWidgets import QApplication

from gui.main_window import MainWindow

# Icon candidates, first match wins: .ico is preferred on Windows,
# .png works everywhere (macOS Dock, Linux window managers).
_ICON_CANDIDATES = ("app_icon.ico", "app_icon.png")


def _asset_path(name: str) -> Path:
    """Resolve an asset both in source mode and inside a PyInstaller bundle."""
    base = getattr(sys, "_MEIPASS", None)
    if base:
        return Path(base) / "assets" / name
    return Path(__file__).resolve().parent / "assets" / name


def _apply_app_icon(app: QApplication) -> None:
    """Set window/taskbar icon; tolerate a missing asset during development."""
    if sys.platform == "win32":
        import ctypes

        # Declare an explicit AppUserModelID so Windows groups the taskbar
        # button under this app instead of python.exe (must run before the
        # first window is created).
        try:
            ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID(
                "psa.nac-toolkit"
            )
        except OSError:
            pass
    for name in _ICON_CANDIDATES:
        icon_path = _asset_path(name)
        if icon_path.is_file():
            app.setWindowIcon(QIcon(str(icon_path)))
            break


def main() -> int:
    app = QApplication(sys.argv)
    app.setApplicationName("NAC-CN-Wave4-Toolkit")
    _apply_app_icon(app)
    win = MainWindow()
    win.show()
    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())
