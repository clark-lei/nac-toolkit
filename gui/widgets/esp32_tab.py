"""ESP32-S3 (open-my-nac) flasher and chip-eraser UI tab."""

from __future__ import annotations

from pathlib import Path
from typing import Callable

from PySide6.QtCore import Signal, Slot
from PySide6.QtWidgets import (
    QComboBox,
    QFileDialog,
    QFormLayout,
    QGroupBox,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QMessageBox,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from core.esp32_flasher import (
    VARIANT_FILES,
    VARIANT_LABELS,
    erase_esp32,
    flash_esp32,
    list_serial_candidates,
    resolve_prebuilt_dir,
)
from core.models import SerialPortCandidate


class Esp32Tab(QWidget):
    """Cross-platform UI tab to detect USB-serial port and flash/erase ESP32-S3."""

    sig_request_task = Signal(str, object)  # task_name, callable(observer)
    sig_go_nac_tab = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._ports: list[SerialPortCandidate] = []
        self._busy = False
        self._build_ui()
        self.refresh_ports()

    def _build_ui(self) -> None:
        root = QVBoxLayout(self)
        root.setSpacing(12)

        intro = QGroupBox("ESP32-S3（open-my-nac）用于给原厂锁定的车机首次开启 SSH")
        intro_lay = QVBoxLayout(intro)
        guide = QLabel(
            "使用步骤：\n"
            "1. 用 USB 数据线将 ESP32-S3（16MB Flash，建议接原生 USB/OTG 或板载串口）连到电脑；\n"
            "2. 选择固件版本（国内 41.02 / 41.03 选默认的 default - Wave 2/3/4）并点击“烧录固件”；\n"
            "   若卡在 Connecting...，请按住开发板 BOOT 键不放 → 点按一下 RESET → 再松开 BOOT；\n"
            "3. 烧录完成后拔下 ESP32-S3 插到车机 USB 口约 10 秒，车机连接 Wi-Fi 热点 OPEN-MY-NAC（密码 openmynac），\n"
            "   等绿灯常亮开启 SSH 后，切换到上方“NAC 功能增强”页签开始刷写。"
        )
        guide.setWordWrap(True)
        intro_lay.addWidget(guide)
        root.addWidget(intro)

        cfg_box = QGroupBox("串口与固件设置")
        form = QFormLayout(cfg_box)
        form.setSpacing(10)

        port_row = QHBoxLayout()
        self.port_combo = QComboBox()
        self.port_combo.setMinimumWidth(360)
        self.refresh_btn = QPushButton("刷新串口")
        port_row.addWidget(self.port_combo, 1)
        port_row.addWidget(self.refresh_btn)
        form.addRow("USB 串口:", port_row)

        self.variant_combo = QComboBox()
        for key in VARIANT_FILES:
            self.variant_combo.addItem(f"{key} — {VARIANT_LABELS[key]}", key)
        form.addRow("固件版本:", self.variant_combo)

        self.baud_combo = QComboBox()
        for baud in (460800, 115200, 921600):
            label = f"{baud}" + ("（推荐默认）" if baud == 460800 else ("（稳定慢速）" if baud == 115200 else "（高速）"))
            self.baud_combo.addItem(label, baud)
        form.addRow("波特率:", self.baud_combo)

        dir_row = QHBoxLayout()
        self.dir_edit = QLineEdit()
        self.dir_edit.setPlaceholderText("留空使用软件内置 prebuilt 镜像（支持完全离线烧录）")
        self.browse_dir_btn = QPushButton("选择自定义目录...")
        dir_row.addWidget(self.dir_edit, 1)
        dir_row.addWidget(self.browse_dir_btn)
        form.addRow("固件目录:", dir_row)

        self.builtin_status_label = QLabel()
        form.addRow("内置镜像:", self.builtin_status_label)
        root.addWidget(cfg_box)

        btn_row = QHBoxLayout()
        self.flash_btn = QPushButton("开始烧录 open-my-nac 固件")
        self.flash_btn.setProperty("accent", True)
        self.erase_btn = QPushButton("整片擦除 Flash (erase_flash)")
        self.erase_btn.setProperty("danger", True)
        self.next_tab_btn = QPushButton("已开启 SSH，前往 NAC 功能增强 →")

        btn_row.addWidget(self.flash_btn)
        btn_row.addWidget(self.erase_btn)
        btn_row.addStretch(1)
        btn_row.addWidget(self.next_tab_btn)
        root.addLayout(btn_row)
        root.addStretch(1)

        self.refresh_btn.clicked.connect(self.refresh_ports)
        self.variant_combo.currentIndexChanged.connect(self._update_prebuilt_status)
        self.dir_edit.textChanged.connect(self._update_prebuilt_status)
        self.browse_dir_btn.clicked.connect(self._browse_dir)
        self.flash_btn.clicked.connect(self._on_flash_clicked)
        self.erase_btn.clicked.connect(self._on_erase_clicked)
        self.next_tab_btn.clicked.connect(self.sig_go_nac_tab.emit)

        self._update_prebuilt_status()

    def set_busy(self, busy: bool) -> None:
        self._busy = busy
        for w in (self.refresh_btn, self.flash_btn, self.erase_btn, self.browse_dir_btn):
            w.setEnabled(not busy)

    @Slot()
    def refresh_ports(self) -> None:
        self.port_combo.clear()
        try:
            self._ports = list_serial_candidates()
        except Exception as exc:
            self.port_combo.addItem(f"无法枚举串口: {exc}", "")
            return
        if not self._ports:
            self.port_combo.addItem("未检测到 USB 串口（请插好数据线后点击“刷新串口”）", "")
            return
        for cand in self._ports:
            text = f"{cand.device}  |  {cand.vid_pid}  |  {cand.description} ({cand.reason}, 匹配度={cand.score})"
            self.port_combo.addItem(text, cand.device)

    def _custom_dir(self) -> Path | None:
        raw = self.dir_edit.text().strip()
        return Path(raw) if raw else None

    @Slot()
    def _update_prebuilt_status(self) -> None:
        variant = self.variant_combo.currentData() or "default"
        try:
            folder = resolve_prebuilt_dir(self._custom_dir(), variant)
            self.builtin_status_label.setText(f"就绪：{folder}（{VARIANT_FILES[variant]}）")
        except Exception as exc:
            self.builtin_status_label.setText(f"未找到固件：{exc}")

    @Slot()
    def _browse_dir(self) -> None:
        chosen = QFileDialog.getExistingDirectory(self, "选择 open-my-nac prebuilt 目录")
        if chosen:
            self.dir_edit.setText(chosen)

    def _selected_port(self) -> str | None:
        port = self.port_combo.currentData()
        if not port:
            QMessageBox.warning(self, "未选择串口", "请先连接 ESP32-S3 并点击“刷新串口”选择一个有效的 USB 串口。")
            return None
        return str(port)

    @Slot()
    def _on_flash_clicked(self) -> None:
        port = self._selected_port()
        if not port:
            return
        variant = str(self.variant_combo.currentData() or "default")
        baud = int(self.baud_combo.currentData() or 460800)
        custom_dir = self._custom_dir()
        reply = QMessageBox.question(
            self,
            "确认烧录 ESP32-S3",
            f"确认向串口 {port}（波特率 {baud}）烧录 open-my-nac 固件 [{variant}]？",
        )
        if reply != QMessageBox.StandardButton.Yes:
            return

        def job(obs):
            return flash_esp32(port=port, variant=variant, baud=baud, custom_dir=custom_dir, observer=obs)

        self.sig_request_task.emit(f"ESP32 烧录 ({variant})", job)

    @Slot()
    def _on_erase_clicked(self) -> None:
        port = self._selected_port()
        if not port:
            return
        baud = int(self.baud_combo.currentData() or 460800)
        reply = QMessageBox.warning(
            self,
            "危险操作：整片擦除 ESP32-S3",
            f"即将对 {port} 执行整片擦除（erase_flash），板上所有数据与 Wi-Fi 配置将被清空！\n确认继续？",
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            QMessageBox.StandardButton.No,
        )
        if reply != QMessageBox.StandardButton.Yes:
            return

        def job(obs):
            return erase_esp32(port=port, baud=baud, observer=obs)

        self.sig_request_task.emit("ESP32 整片擦除", job)
