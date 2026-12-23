"""Stock firmware extractor tab with explicit notice and consent confirmation."""

from __future__ import annotations

from pathlib import Path

from PySide6.QtCore import Signal
from PySide6.QtGui import QDesktopServices
from PySide6.QtCore import QUrl
from PySide6.QtWidgets import (
    QCheckBox,
    QFileDialog,
    QGroupBox,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QMessageBox,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from core.models import app_data_root
from core.stock_extractor import extract_stock_from_device
from gui.workers import QtObserver


class StockExtractTab(QWidget):
    """Tab for read-only extraction of stock firmware files for new version adaptation."""

    sig_request_task = Signal(str, object)

    def __init__(self, connection_params) -> None:
        super().__init__()
        self._connection_params = connection_params

        root = QVBoxLayout(self)
        root.setContentsMargins(10, 10, 10, 10)
        root.setSpacing(10)

        notice_box = QGroupBox("提取须知与风险告知（请仔细阅读）")
        notice_lay = QVBoxLayout(notice_box)
        notice_text = QLabel(
            "1. 本功能仅通过 SSH 以【只读方式】从车机拉取用于适配新固件的系统库、配置清单与环境信息，"
            "不会向车机写入、修改或删除任何文件。\n"
            "2. 导出的压缩包仅用于个人学习研究与新固件适配分析，请勿用于商业用途或传播受版权保护的二进制文件。\n"
            "3. 提取过程中请保持车辆供电与 Wi-Fi 热点连接稳定，切勿在车辆行驶过程中操作。\n"
            "4. 点击「确认并开始提取」即代表您已充分知悉上述内容并自愿承担操作风险。"
        )
        notice_text.setWordWrap(True)
        notice_text.setStyleSheet("color: #f0f6fc; line-height: 1.5; background-color: transparent;")
        notice_lay.addWidget(notice_text)

        self.agree_chk = QCheckBox("我已阅读并同意以上提取须知，确认继续提取（风险自担）")
        self.agree_chk.toggled.connect(self._sync_button_state)
        notice_lay.addWidget(self.agree_chk)
        root.addWidget(notice_box)

        out_box = QGroupBox("导出位置")
        out_lay = QHBoxLayout(out_box)
        default_dir = str((app_data_root() / "nac-stock-exports").resolve())
        self.out_edit = QLineEdit(default_dir)
        self.browse_btn = QPushButton("选择目录...")
        self.open_btn = QPushButton("打开目录")
        self.browse_btn.clicked.connect(self._choose_dir)
        self.open_btn.clicked.connect(self._open_dir)
        out_lay.addWidget(QLabel("保存路径:"))
        out_lay.addWidget(self.out_edit, 1)
        out_lay.addWidget(self.browse_btn)
        out_lay.addWidget(self.open_btn)
        root.addWidget(out_box)

        act_row = QHBoxLayout()
        self.extract_btn = QPushButton("确认并开始提取（打包 ZIP）")
        self.extract_btn.setProperty("accent", True)
        self.extract_btn.setEnabled(False)
        self.extract_btn.clicked.connect(self._on_extract)
        act_row.addWidget(self.extract_btn)
        act_row.addStretch(1)
        root.addLayout(act_row)

        self.status_label = QLabel("请先勾选同意提取须知，然后点击「确认并开始提取」。")
        self.status_label.setWordWrap(True)
        self.status_label.setStyleSheet("color: #8b949e;")
        root.addWidget(self.status_label)
        root.addStretch(1)

    def _sync_button_state(self) -> None:
        self.extract_btn.setEnabled(self.agree_chk.isChecked())

    def set_busy(self, busy: bool) -> None:
        self.agree_chk.setEnabled(not busy)
        self.browse_btn.setEnabled(not busy)
        self.out_edit.setEnabled(not busy)
        self.extract_btn.setEnabled((not busy) and self.agree_chk.isChecked())

    def _choose_dir(self) -> None:
        chosen = QFileDialog.getExistingDirectory(self, "选择导出目录", self.out_edit.text().strip())
        if chosen:
            self.out_edit.setText(chosen)

    def _open_dir(self) -> None:
        path = Path(self.out_edit.text().strip() or ".").resolve()
        path.mkdir(parents=True, exist_ok=True)
        QDesktopServices.openUrl(QUrl.fromLocalFile(str(path)))

    def _on_extract(self) -> None:
        if not self.agree_chk.isChecked():
            QMessageBox.warning(self, "未确认须知", "请先勾选同意提取须知。")
            return
        params = self._connection_params()
        if not params:
            return
        ip, port, user, pwd = params
        reply = QMessageBox.question(
            self,
            "确认提取原厂文件",
            f"即将从车机 {ip} 只读提取原厂固件文件并生成 ZIP 压缩包。\n\n"
            "点击「是 (Yes)」即表示您已阅读并同意提取须知，自愿承担操作风险。",
        )
        if reply != QMessageBox.StandardButton.Yes:
            return

        out_root = Path(self.out_edit.text().strip() or (app_data_root() / "nac-stock-exports"))
        self.status_label.setText(f"正在从 {ip} 提取中，请勿断电或断开 Wi-Fi...")

        def job(obs: QtObserver) -> None:
            res = extract_stock_from_device(
                ip,
                output_root=out_root,
                user=user,
                port=port,
                password=pwd,
                observer=obs,
            )
            obs.log(
                f"提取汇总：固件={res.version_id}，成功={res.extracted_count}，缺失={res.missing_count}，"
                f"压缩包={res.zip_path}"
            )

        self.sig_request_task.emit("提取车机原厂文件", job)
