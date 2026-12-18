"""Shared progress bar and monospace real-time log console."""

from __future__ import annotations

import time
from pathlib import Path

from PySide6.QtCore import Slot
from PySide6.QtGui import QColor, QFont, QTextCharFormat, QTextCursor
from PySide6.QtWidgets import (
    QFileDialog,
    QHBoxLayout,
    QLabel,
    QPlainTextEdit,
    QProgressBar,
    QPushButton,
    QVBoxLayout,
    QWidget,
)


class LogConsole(QWidget):
    """Displays progress bar, status line, scrollable monospace logs, and export action."""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        root = QVBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(6)

        bar_row = QHBoxLayout()
        self.status_label = QLabel("就绪")
        self.progress_bar = QProgressBar()
        self.progress_bar.setRange(0, 100)
        self.progress_bar.setValue(0)
        self.progress_bar.setTextVisible(True)
        self.progress_bar.setFixedWidth(220)

        self.clear_btn = QPushButton("清空日志")
        self.export_btn = QPushButton("导出日志...")

        bar_row.addWidget(QLabel("运行状态:"))
        bar_row.addWidget(self.status_label, 1)
        bar_row.addWidget(self.progress_bar)
        bar_row.addWidget(self.clear_btn)
        bar_row.addWidget(self.export_btn)
        root.addLayout(bar_row)

        self.console = QPlainTextEdit()
        self.console.setReadOnly(True)
        self.console.setMaximumBlockCount(5000)
        mono = QFont("Consolas" if hasattr(QFont, "Monospace") else "Menlo")
        mono.setStyleHint(QFont.StyleHint.Monospace)
        mono.setPointSize(10)
        self.console.setFont(mono)
        self.console.setMinimumHeight(110)
        root.addWidget(self.console, 1)

        self.clear_btn.clicked.connect(self.clear)
        self.export_btn.clicked.connect(self._export_log)

    @Slot(str, str)
    def append_log(self, message: str, level: str = "info") -> None:
        stamp = time.strftime("%H:%M:%S")
        line = f"[{stamp}] {message}"
        cursor = self.console.textCursor()
        cursor.movePosition(QTextCursor.MoveOperation.End)
        fmt = QTextCharFormat()
        if level == "error":
            fmt.setForeground(QColor("#e5534b"))
        elif level == "warn":
            fmt.setForeground(QColor("#d29922"))
        else:
            fmt.setForeground(QColor("#d0d7de"))
        cursor.insertText(line + "\n", fmt)
        self.console.setTextCursor(cursor)
        self.console.ensureCursorVisible()

    @Slot(int, str)
    def set_progress(self, percent: int, status: str = "") -> None:
        self.progress_bar.setValue(max(0, min(100, percent)))
        if status:
            self.status_label.setText(status)

    @Slot()
    def clear(self) -> None:
        self.console.clear()

    def _export_log(self) -> None:
        path_str, _ = QFileDialog.getSaveFileName(
            self,
            "导出运行日志",
            f"nac-toolkit-{time.strftime('%Y%m%d_%H%M%S')}.log",
            "Log Files (*.log *.txt);;All Files (*)",
        )
        if not path_str:
            return
        Path(path_str).write_text(self.console.toPlainText(), encoding="utf-8")
        self.append_log(f"日志已保存到: {path_str}")
