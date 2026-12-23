"""Main desktop window combining NAC enhancements tab, ESP32-S3 flasher tab, and log console."""

from __future__ import annotations

import tempfile
from pathlib import Path

from PySide6.QtCore import Qt, Slot
from PySide6.QtGui import QAction, QColor, QPainter, QPainterPath, QPen, QPixmap
from PySide6.QtWidgets import QLabel, QMainWindow, QMessageBox, QPushButton, QSplitter, QTabWidget, QVBoxLayout, QWidget

from components.recipe import FIRMWARES
from core.models import VERSION
from gui.widgets.cluster_tab import ClusterTab
from gui.widgets.donate_tab import DonateTab
from gui.widgets.esp32_tab import Esp32Tab
from gui.widgets.log_console import LogConsole
from gui.widgets.nac_tab import NacTab
from gui.widgets.stock_extract_tab import StockExtractTab
from gui.workers import QtObserver, TaskWorker

def _ensure_check_icon() -> str:
    """Create a crisp 32x32 white checkmark PNG for styled QCheckBox indicators."""
    icon_path = Path(tempfile.gettempdir()) / "nac_toolkit_check_v1.png"
    if not icon_path.is_file():
        pix = QPixmap(32, 32)
        pix.fill(Qt.GlobalColor.transparent)
        painter = QPainter(pix)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        pen = QPen(QColor("#ffffff"))
        pen.setWidthF(3.6)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        painter.setPen(pen)
        path = QPainterPath()
        path.moveTo(7.5, 16.5)
        path.lineTo(13.5, 22.5)
        path.lineTo(24.5, 9.5)
        painter.drawPath(path)
        painter.end()
        pix.save(str(icon_path), "PNG")
    return icon_path.as_posix()


DARK_QSS_TEMPLATE = """
QMainWindow, QWidget {
    background-color: #0d1117;
    color: #e6edf3;
    font-family: "Microsoft YaHei UI", "PingFang SC", "Segoe UI", sans-serif;
    font-size: 13px;
}
QGroupBox {
    border: 1px solid #30363d;
    border-radius: 6px;
    margin-top: 8px;
    padding: 10px 8px 8px 8px;
    font-weight: 600;
}
QGroupBox::title {
    subcontrol-origin: margin;
    left: 10px;
    padding: 0 5px;
    color: #58a6ff;
}
QScrollArea {
    background-color: transparent;
    border: none;
}
QFrame#componentCard {
    background-color: #161b22;
    border: 1px solid #30363d;
    border-radius: 8px;
}
QCheckBox {
    spacing: 8px;
    color: #e6edf3;
    background-color: transparent;
}
QCheckBox::indicator {
    width: 16px;
    height: 16px;
    border: 1.5px solid #6e7681;
    border-radius: 4px;
    background-color: #0d1117;
}
QCheckBox::indicator:hover {
    border-color: #58a6ff;
}
QCheckBox::indicator:checked {
    background-color: #1f6feb;
    border-color: #388bfd;
    image: url(__CHECK_ICON__);
}
QCheckBox::indicator:disabled {
    border-color: #30363d;
    background-color: #161b22;
}
QLineEdit, QComboBox, QPlainTextEdit {
    background-color: #0d1117;
    border: 1px solid #30363d;
    border-radius: 5px;
    padding: 4px 8px;
    color: #e6edf3;
}
QLineEdit:focus, QComboBox:focus {
    border-color: #58a6ff;
}
QPushButton {
    background-color: #21262d;
    border: 1px solid #363b42;
    border-radius: 5px;
    padding: 5px 12px;
    color: #e6edf3;
}
QFrame#componentCard QPushButton {
    padding: 3px 6px;
    min-width: 0px;
}
QPushButton:hover {
    background-color: #30363d;
}
QPushButton:disabled {
    color: #6e7681;
    background-color: #161b22;
}
QPushButton[accent="true"] {
    background-color: #1f6feb;
    border-color: #388bfd;
    color: #ffffff;
    font-weight: 600;
}
QPushButton[accent="true"]:hover {
    background-color: #388bfd;
}
QPushButton[danger="true"] {
    background-color: #8b1d24;
    border-color: #f85149;
    color: #ffffff;
    font-weight: 600;
}
QPushButton[danger="true"]:hover {
    background-color: #b62324;
}
QTabWidget::pane {
    border: 1px solid #30363d;
    border-radius: 6px;
    padding: 6px;
}
QTabBar::tab {
    background-color: #161b22;
    border: 1px solid #30363d;
    padding: 7px 18px;
    margin-right: 4px;
    border-top-left-radius: 6px;
    border-top-right-radius: 6px;
    color: #8b949e;
}
QTabBar::tab:selected {
    background-color: #0d1117;
    color: #e6edf3;
    border-bottom-color: #0d1117;
    font-weight: 600;
}
QProgressBar {
    border: 1px solid #30363d;
    border-radius: 4px;
    background-color: #161b22;
    text-align: center;
}
QProgressBar::chunk {
    background-color: #238636;
    border-radius: 3px;
}
"""


class MainWindow(QMainWindow):
    """Cross-platform NAC CN Wave 4 & ESP32-S3 desktop controller."""

    def __init__(self) -> None:
        super().__init__()
        self.setWindowTitle(f"PSA NAC CN Wave 4 & ESP32-S3 Toolkit v{VERSION}")
        self.resize(1240, 980)
        self.setMinimumSize(980, 680)
        self.setStyleSheet(DARK_QSS_TEMPLATE.replace("__CHECK_ICON__", _ensure_check_icon()))
        self._build_help_menu()

        self._worker: TaskWorker | None = None
        self._observer = QtObserver(self)

        central = QWidget()
        self.setCentralWidget(central)
        layout = QVBoxLayout(central)
        layout.setContentsMargins(12, 10, 12, 10)
        layout.setSpacing(8)

        splitter = QSplitter(Qt.Orientation.Vertical)
        self.tabs = QTabWidget()
        self.nac_tab = NacTab()
        self.cluster_tab = ClusterTab(self.nac_tab.connection_params)
        self.esp32_tab = Esp32Tab()
        self.donate_tab = DonateTab()
        self.stock_tab = StockExtractTab(self.nac_tab.connection_params)
        self.tabs.addTab(self.nac_tab, "1. NAC 车机功能增强 (41.02 / 41.03)")
        self.tabs.addTab(self.cluster_tab, "2. 仪表调校")
        self.tabs.addTab(self.esp32_tab, "3. ESP32-S3 解锁刷录 (open-my-nac)")
        self.tabs.addTab(self.donate_tab, "4. ☕ 请作者喝一杯 (自愿)")
        self.tabs.addTab(self.stock_tab, "5. 固件提取 (适配新固件)")

        self.ssh_tab = QWidget()
        ssh_layout = QVBoxLayout(self.ssh_tab)
        ssh_layout.addWidget(QLabel("选择车机或填写 IP 后，打开系统终端登录。需要密码时在终端输入。"))
        self.ssh_btn = QPushButton("打开 SSH 终端")
        self.ssh_btn.setProperty("accent", True)
        self.ssh_btn.clicked.connect(self.nac_tab.open_terminal)
        ssh_layout.addWidget(self.ssh_btn, alignment=Qt.AlignmentFlag.AlignLeft)
        ssh_layout.addStretch()
        ssh_tab_index = self.tabs.addTab(self.ssh_tab, "6. 直连车机，高手使用")
        self.tabs.setTabVisible(ssh_tab_index, False)

        self.console = LogConsole()
        splitter.addWidget(self.tabs)
        splitter.addWidget(self.console)
        splitter.setStretchFactor(0, 4)
        splitter.setStretchFactor(1, 1)
        splitter.setSizes([710, 170])
        layout.addWidget(splitter)

        self._observer.sig_log.connect(self.console.append_log)
        self._observer.sig_progress.connect(self.console.set_progress)
        self._observer.sig_component_status.connect(self.nac_tab.on_component_status)

        self.tabs.currentChanged.connect(self._share_connection_bar)
        self.cluster_tab.sig_request_task.connect(self._start_task)
        self.stock_tab.sig_request_task.connect(self._start_task)
        self.nac_tab.sig_request_task.connect(self._start_task)
        self.nac_tab.sig_cancel_task.connect(self._cancel_scan)
        self.esp32_tab.sig_request_task.connect(self._start_task)
        self.esp32_tab.sig_go_nac_tab.connect(lambda: self.tabs.setCurrentWidget(self.nac_tab))

        self.console.append_log(f"NAC CN Wave 4 & ESP32-S3 Toolkit v{VERSION} 已就绪。")

    def _share_connection_bar(self, index):
        page = self.tabs.widget(index)
        parent = page if page in (self.cluster_tab, self.stock_tab, self.ssh_tab) else self.nac_tab
        bar = self.nac_tab.connection_bar
        if bar.parentWidget() is not parent:
            parent.layout().insertWidget(0, bar)
            bar.show()

    def _build_help_menu(self) -> None:
        """Top-right help menu exposing the About dialog."""
        menu = self.menuBar().addMenu("帮助")
        about = QAction("关于", self)
        about.triggered.connect(self._show_about)
        menu.addAction(about)

    @Slot()
    def _show_about(self) -> None:
        QMessageBox.about(
            self,
            "关于",
            "<b>PSA NAC CN Wave 4 &amp; ESP32-S3 Toolkit</b><br>"
            f"版本 v{VERSION}<br><br>"
            f"NAC 支持固件：{' / '.join(FIRMWARES)}<br>"
            "ESP32-S3 解锁刷录 (open-my-nac)：Wave 2/3/4、aio2、wave1",
        )

    def _set_busy(self, busy: bool, *, scanning: bool = False) -> None:
        self.ssh_btn.setEnabled(not busy)
        self.nac_tab.set_busy(busy, scanning=scanning)
        self.esp32_tab.set_busy(busy)
        self.cluster_tab.setEnabled(not busy)
        self.stock_tab.set_busy(busy)

    @Slot()
    def _cancel_scan(self) -> None:
        if self._worker is None or not self._worker.isRunning():
            return
        self.console.set_progress(self.console.progress_bar.value(), "正在停止扫描...")
        self.console.append_log("正在停止局域网扫描...", "warn")
        self._observer.request_cancel()

    @Slot(str, object)
    def _start_task(self, title: str, fn: object) -> None:
        if self._worker is not None and self._worker.isRunning():
            QMessageBox.information(self, "任务进行中", "当前已有任务正在执行，请等待完成后再操作。")
            return
        self._observer.reset()
        is_scan = "扫描" in title
        self._set_busy(True, scanning=is_scan)
        self.console.set_progress(0, f"执行中: {title}")
        self.console.append_log(f"=== 开始任务: {title} ===")

        worker = TaskWorker(fn, self._observer, self)
        worker.sig_succeeded.connect(lambda res: self._on_task_done(title, res))
        worker.sig_cancelled.connect(lambda msg: self._on_task_cancelled(title, msg))
        worker.sig_failed.connect(lambda err: self._on_task_failed(title, err))
        self._worker = worker
        worker.start()

    @Slot(str, object)
    def _on_task_done(self, title: str, result: object) -> None:
        self._set_busy(False)
        if isinstance(result, tuple) and len(result) == 2 and result[0] == "SCAN_DONE":
            self.nac_tab.handle_scan_results(result[1])
        elif isinstance(result, tuple) and len(result) == 2 and title.startswith("检查全部组件状态"):
            firmware, _results = result
            self.nac_tab.apply_firmware_support(str(firmware))
        self.console.set_progress(100, f"完成: {title}")
        self.console.append_log(f"=== 完成任务: {title} ===")
        self._worker = None

    @Slot(str, str)
    def _on_task_cancelled(self, title: str, message: str) -> None:
        self._set_busy(False)
        self.console.set_progress(0, f"已取消: {title}")
        self.console.append_log(f"=== 已取消任务 [{title}]: {message} ===", "warn")
        self._worker = None

    @Slot(str, str)
    def _on_task_failed(self, title: str, error: str) -> None:
        self._set_busy(False)
        self.console.set_progress(0, f"失败: {title}")
        self.console.append_log(f"ERROR [{title}]: {error}", "error")
        QMessageBox.critical(self, f"{title} 失败", error)
        self._worker = None
