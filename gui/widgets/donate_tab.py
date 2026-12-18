"""Donation ("buy the author a coffee") display tab."""

from __future__ import annotations

import sys
from pathlib import Path

from PySide6.QtCore import Qt
from PySide6.QtGui import QPixmap
from PySide6.QtWidgets import (
    QGroupBox,
    QHBoxLayout,
    QLabel,
    QVBoxLayout,
    QWidget,
)

# Mirrors the donate table in README.md: (caption, filename under assets/).
QR_ENTRIES: tuple[tuple[str, str], ...] = (
    ("微信赞赏", "wechant_pay.jpg"),
    ("支付宝", "al_pay.jpg"),
)
QR_DISPLAY_SIZE = 240
PLACEHOLDER_QSS = (
    "border: 2px dashed #30363d; border-radius: 6px; padding: 24px; color: #8b949e;"
)


def _asset_path(name: str) -> Path:
    """Resolve an asset both in source mode and inside a PyInstaller bundle."""
    base = getattr(sys, "_MEIPASS", None)
    if base:
        return Path(base) / "assets" / name
    return Path(__file__).resolve().parents[2] / "assets" / name


class DonateTab(QWidget):
    """Static tab showing the donate blurb and QR codes (placeholder until set)."""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._build_ui()

    def _build_ui(self) -> None:
        root = QVBoxLayout(self)
        root.setSpacing(12)

        intro = QGroupBox("☕ 请作者喝一杯（自愿，绝不强求）")
        intro_lay = QVBoxLayout(intro)
        blurb = QLabel(
            "这个工具箱从拆车、抓包、逆向到写代码，作者的头发以肉眼可见的速度离开了头皮。\n\n"
            "如果它：\n"
            "・能让你体验到自己动手的快乐；\n"
            "・让你的车机拥有了 1920x720 全屏 CarPlay 的快乐；\n"
            "・或者只是让你在车友群里小装到了一下——\n\n"
            "那么欢迎请作者喝杯咖啡 / 奶茶 / 冰美式，据说打赏过的车主，"
            "车机都变得更丝滑了（玄学，但可以试试）。"
        )
        blurb.setWordWrap(True)
        intro_lay.addWidget(blurb)
        root.addWidget(intro)

        qr_box = QGroupBox("收款二维码")
        qr_row = QHBoxLayout(qr_box)
        for title, filename in QR_ENTRIES:
            qr_row.addWidget(self._build_qr_cell(title, filename))
        root.addWidget(qr_box)
        root.addStretch(1)

        foot = QLabel(
            "金额随意，心意满格。不打赏也完全没关系——点个 Star、留句「好用」，作者一样美滋滋。"
        )
        foot.setWordWrap(True)
        foot.setAlignment(Qt.AlignmentFlag.AlignCenter)
        root.addWidget(foot)

    def _build_qr_cell(self, title: str, filename: str) -> QWidget:
        """One captioned QR cell; falls back to a dashed placeholder box."""
        path = _asset_path(filename)
        pix = QPixmap(str(path)) if path.is_file() else QPixmap()

        img = QLabel()
        img.setAlignment(Qt.AlignmentFlag.AlignCenter)
        img.setMinimumSize(QR_DISPLAY_SIZE, QR_DISPLAY_SIZE)
        if not pix.isNull():
            img.setPixmap(
                pix.scaled(
                    QR_DISPLAY_SIZE,
                    QR_DISPLAY_SIZE,
                    Qt.AspectRatioMode.KeepAspectRatio,
                    Qt.TransformationMode.SmoothTransformation,
                )
            )
            img.setToolTip(str(path))
        else:
            img.setStyleSheet(PLACEHOLDER_QSS)
            img.setText(
                f"（{title}二维码待放置）\n\n"
                f"assets/{filename}\n\n"
                "放好后重启程序即可显示，打包时自动随 assets/ 携带"
            )

        caption = QLabel(title)
        caption.setAlignment(Qt.AlignmentFlag.AlignCenter)

        cell = QWidget()
        lay = QVBoxLayout(cell)
        lay.setSpacing(6)
        lay.addWidget(img)
        lay.addWidget(caption)
        return cell
