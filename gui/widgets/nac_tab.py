"""NAC CN Wave 4 enhancement components management tab."""

from __future__ import annotations

from pathlib import Path

from PySide6.QtCore import Signal, Slot
from PySide6.QtWidgets import (
    QCheckBox,
    QComboBox,
    QFileDialog,
    QFrame,
    QGridLayout,
    QGroupBox,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QMessageBox,
    QPushButton,
    QScrollArea,
    QVBoxLayout,
    QWidget,
)

from core.engine import (
    check_components,
    install_components,
    restore_from_device,
    restore_from_pc,
    test_components,
    untest_components,
)
from core.models import COMPONENTS, ComponentStatus, NacCandidate
from core.scanner import scan_nac_devices
from core.ssh_terminal import open_ssh_terminal
from gui.widgets.component_card import ComponentCard


class NacTab(QWidget):
    """Main NAC head-unit control panel (LAN scan, 8 cards, batch install/restore)."""

    sig_request_task = Signal(str, object)
    sig_cancel_task = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._cards: dict[str, ComponentCard] = {}
        self._has_device_backup: dict[str, bool] = {}
        self._candidates: list[NacCandidate] = []
        self._scanning = False
        self._build_ui()

    def _build_ui(self) -> None:
        root = QVBoxLayout(self)
        root.setContentsMargins(6, 6, 6, 6)
        root.setSpacing(6)

        # 1. Connection & Scan bar
        conn_box = QGroupBox("车机连接与扫描（确保已连上车机 Wi-Fi 或同一局域网）")
        self.connection_bar = conn_box
        conn_lay = QVBoxLayout(conn_box)
        conn_lay.setSpacing(6)

        scan_row = QHBoxLayout()
        self.subnet_edit = QLineEdit()
        self.subnet_edit.setPlaceholderText("可选指定网段 (例 192.168.43.0/24)")
        self.subnet_edit.setFixedWidth(210)
        self.scan_btn = QPushButton("扫描局域网车机")
        self.cand_combo = QComboBox()
        self.cand_combo.setMinimumWidth(340)
        self.cand_combo.addItem("请先扫描或直接下方输入车机 IP...", "")

        scan_row.addWidget(self.scan_btn)
        scan_row.addWidget(self.subnet_edit)
        scan_row.addWidget(QLabel("发现设备:"))
        scan_row.addWidget(self.cand_combo, 1)
        conn_lay.addLayout(scan_row)

        auth_row = QHBoxLayout()
        self.ip_edit = QLineEdit()
        self.ip_edit.setPlaceholderText("车机 IP (例 192.168.43.113 或 192.168.1.x)")
        self.port_edit = QLineEdit("22")
        self.port_edit.setFixedWidth(55)
        self.user_edit = QLineEdit("root")
        self.user_edit.setFixedWidth(75)
        self.pass_edit = QLineEdit()
        self.pass_edit.setEchoMode(QLineEdit.EchoMode.Password)
        self.pass_edit.setPlaceholderText("SSH 密码（免密留空）")
        self.pass_edit.setFixedWidth(155)
        self.check_all_btn = QPushButton("连接并检查全部状态")
        self.check_all_btn.setProperty("accent", True)

        auth_row.addWidget(QLabel("IP:"))
        auth_row.addWidget(self.ip_edit, 1)
        auth_row.addWidget(QLabel("端口:"))
        auth_row.addWidget(self.port_edit)
        auth_row.addWidget(QLabel("用户:"))
        auth_row.addWidget(self.user_edit)
        auth_row.addWidget(QLabel("密码:"))
        auth_row.addWidget(self.pass_edit)
        auth_row.addWidget(self.check_all_btn)
        conn_lay.addLayout(auth_row)

        self.device_info_label = QLabel(
            "未连接检查（41.02.65.42 / 41.03.05.22 支持全部模块；41.02.29.40 / 41.03.05.20 / 41.03.09.42 支持 02/03/04/05/06/07；41.02.65.40 支持 03/04/05/06/07；41.03.06.16 支持 03/05/07）"
        )
        self.device_info_label.setStyleSheet("color: #58a6ff; font-size: 12px;")
        conn_lay.addWidget(self.device_info_label)
        root.addWidget(conn_box)

        # 2. 8-component grid
        grid_head = QHBoxLayout()
        grid_head.addWidget(QLabel("功能模块（勾选用于批量操作，也可单卡片直接测试/安装/从车机还原）："))
        self.select_all_btn = QPushButton("全选")
        self.select_none_btn = QPushButton("全不选")
        grid_head.addStretch(1)
        grid_head.addWidget(self.select_all_btn)
        grid_head.addWidget(self.select_none_btn)
        root.addLayout(grid_head)

        cards_host = QWidget()
        grid = QGridLayout(cards_host)
        grid.setContentsMargins(0, 0, 4, 0)
        grid.setSpacing(8)
        visible_specs = [(key, spec) for key, spec in COMPONENTS.items() if key not in {"camera", "themes", "carplay_media", "wifi_route"}]
        for idx, (key, spec) in enumerate(visible_specs):
            card = ComponentCard(spec)
            card.sig_action.connect(self._on_card_action)
            self._cards[key] = card
            self._has_device_backup[key] = False
            grid.addWidget(card, idx // 3, idx % 3)

        cards_scroll = QScrollArea()
        cards_scroll.setWidgetResizable(True)
        cards_scroll.setFrameShape(QFrame.Shape.NoFrame)
        cards_scroll.setWidget(cards_host)
        cards_scroll.setMinimumHeight(80)
        root.addWidget(cards_scroll, 1)

        # 3. Batch operations & backup options
        batch_box = QGroupBox("批量操作与备份还原选项")
        batch_lay = QVBoxLayout(batch_box)
        batch_lay.setSpacing(6)

        opt_row = QHBoxLayout()
        self.no_reboot_chk = QCheckBox("操作后暂不自动重启 (--no-reboot)")
        self.pc_only_chk = QCheckBox("仅备份到电脑本地（不写车机 /opt）")
        opt_row.addWidget(self.no_reboot_chk)
        opt_row.addWidget(self.pc_only_chk)
        opt_row.addStretch(1)
        batch_lay.addLayout(opt_row)

        act_row = QHBoxLayout()
        self.batch_test_btn = QPushButton("批量内存测试 (--test)")
        self.batch_untest_btn = QPushButton("批量卸载测试 (--untest)")
        self.batch_install_btn = QPushButton("批量安装（PC + /opt 双备份）")
        self.batch_install_btn.setProperty("accent", True)
        self.batch_restore_dev_btn = QPushButton("从车机 /opt 备份还原")
        self.batch_restore_pc_btn = QPushButton("从电脑备份目录还原...")

        act_row.addWidget(self.batch_test_btn)
        act_row.addWidget(self.batch_untest_btn)
        act_row.addWidget(self.batch_install_btn)
        act_row.addStretch(1)
        act_row.addWidget(self.batch_restore_dev_btn)
        act_row.addWidget(self.batch_restore_pc_btn)
        batch_lay.addLayout(act_row)
        root.addWidget(batch_box)

        self.scan_btn.clicked.connect(self._on_scan_clicked)
        self.cand_combo.currentIndexChanged.connect(self._on_candidate_picked)
        self.check_all_btn.clicked.connect(self._on_check_all_clicked)
        self.select_all_btn.clicked.connect(lambda: self._set_all_checked(True))
        self.select_none_btn.clicked.connect(lambda: self._set_all_checked(False))

        self.batch_test_btn.clicked.connect(lambda: self._run_batch("test"))
        self.batch_untest_btn.clicked.connect(lambda: self._run_batch("untest"))
        self.batch_install_btn.clicked.connect(lambda: self._run_batch("install"))
        self.batch_restore_dev_btn.clicked.connect(lambda: self._run_batch("restore_device"))
        self.batch_restore_pc_btn.clicked.connect(self._on_restore_pc_clicked)

    def set_busy(self, busy: bool, scanning: bool = False) -> None:
        self._scanning = busy and scanning
        if self._scanning:
            self.scan_btn.setText("停止扫描")
            self.scan_btn.setProperty("danger", True)
            self.scan_btn.setEnabled(True)
        else:
            self.scan_btn.setText("扫描局域网车机")
            self.scan_btn.setProperty("danger", False)
            self.scan_btn.setEnabled(not busy)
        self.scan_btn.style().unpolish(self.scan_btn)
        self.scan_btn.style().polish(self.scan_btn)

        for w in (
            self.check_all_btn,
            self.select_all_btn,
            self.select_none_btn,
            self.batch_test_btn,
            self.batch_untest_btn,
            self.batch_install_btn,
            self.batch_restore_dev_btn,
            self.batch_restore_pc_btn,
        ):
            w.setEnabled(not busy)
        for key, card in self._cards.items():
            card.set_busy(busy, self._has_device_backup.get(key, False))

    @Slot(object)
    def on_component_status(self, st: ComponentStatus) -> None:
        self._has_device_backup[st.key] = st.device_backup
        card = self._cards.get(st.key)
        if card is not None:
            card.update_status(st)
        disp = st.display or "未知"
        hwid = st.hardware_id or "未知"
        self.device_info_label.setText(f"已连接固件：{st.firmware}  |  分辨率：{disp}  |  车机硬件ID：{hwid}")

    @Slot(object)
    def handle_scan_results(self, candidates: object) -> None:
        if not isinstance(candidates, list):
            return
        self._candidates = candidates
        self.cand_combo.blockSignals(True)
        self.cand_combo.clear()
        if not candidates:
            self.cand_combo.addItem("未扫描到可用设备", "")
        else:
            for c in candidates:
                fw_tag = c.supported_firmware or c.version_id or "未知固件"
                self.cand_combo.addItem(f"{c.ip}  |  {c.mac}  |  {fw_tag}  {c.fb_mode}".strip(), c.ip)
            self.cand_combo.setCurrentIndex(0)
            self.ip_edit.setText(candidates[0].ip)
        self.cand_combo.blockSignals(False)

    def connection_params(self) -> tuple[str, int, str, str | None] | None:
        ip = self.ip_edit.text().strip()
        if not ip:
            QMessageBox.warning(self, "缺少车机 IP", "请先点击“扫描局域网车机”或手动填写车机 IP 地址。")
            return None
        try:
            port = int(self.port_edit.text().strip() or "22")
        except ValueError:
            QMessageBox.warning(self, "端口无效", "SSH 端口必须是数字（默认 22）。")
            return None
        user = self.user_edit.text().strip() or "root"
        pwd = self.pass_edit.text() or None
        return ip, port, user, pwd

    def _checked_keys(self) -> list[str]:
        return [key for key, card in self._cards.items() if card.checkbox.isChecked()]

    def _set_all_checked(self, state: bool) -> None:
        for card in self._cards.values():
            card.checkbox.setChecked(state)

    @Slot()
    def _on_scan_clicked(self) -> None:
        if self._scanning:
            self.scan_btn.setEnabled(False)
            self.scan_btn.setText("正在停止...")
            self.sig_cancel_task.emit()
            return
        try:
            port = int(self.port_edit.text().strip() or "22")
        except ValueError:
            QMessageBox.warning(self, "端口无效", "SSH 端口必须是数字。")
            return
        user = self.user_edit.text().strip() or "root"
        pwd = self.pass_edit.text() or None
        subnet = self.subnet_edit.text().strip() or None

        def job(obs):
            res = scan_nac_devices(port=port, user=user, password=pwd, subnet=subnet, observer=obs)
            return ("SCAN_DONE", res)

        self.sig_request_task.emit("扫描局域网车机", job)

    @Slot(int)
    def _on_candidate_picked(self, idx: int) -> None:
        ip = self.cand_combo.itemData(idx)
        if ip:
            self.ip_edit.setText(str(ip))

    @Slot(str)
    def apply_firmware_support(self, firmware: str) -> None:
        """After a successful check-all, gray out cards not supported by this firmware."""
        self.device_info_label.setText(f"已连接固件: {firmware}（不支持的模块已置灰）")
        for card in self._cards.values():
            if card.spec.supports_firmware(firmware):
                card.set_unsupported_firmware(None)
            else:
                card.set_unsupported_firmware(firmware)

    @Slot()
    def open_terminal(self) -> None:
        params = self.connection_params()
        if params:
            ip, port, user, _ = params
            self.sig_request_task.emit("打开 SSH 终端", lambda obs: open_ssh_terminal(ip, port, user))

    @Slot()
    def _on_check_all_clicked(self) -> None:
        params = self.connection_params()
        if not params:
            return
        ip, port, user, pwd = params

        visible_components = ",".join(self._cards.keys())

        def job(obs):
            return check_components(ip, component=visible_components, user=user, port=port, password=pwd, observer=obs)

        self.sig_request_task.emit("检查全部组件状态", job)

    @Slot(str, str)
    def _on_card_action(self, key: str, action: str) -> None:
        self._dispatch_action([key], action)

    def _run_batch(self, action: str) -> None:
        keys = self._checked_keys()
        if not keys:
            QMessageBox.warning(self, "未勾选组件", "请至少勾选一个功能组件。")
            return
        self._dispatch_action(keys, action)

    def _dispatch_action(self, keys: list[str], action: str) -> None:
        params = self.connection_params()
        if not params:
            return
        ip, port, user, pwd = params
        comp_arg = ",".join(keys)
        no_reboot = self.no_reboot_chk.isChecked()
        pc_only = self.pc_only_chk.isChecked()
        carlife_card = self._cards.get("carlife")
        carlife_mode = carlife_card.selected_mode() if carlife_card is not None else "fullscreen"
        fullscreen_card = self._cards.get("fullscreen")
        carplay_resolution = fullscreen_card.selected_resolution() if fullscreen_card is not None else "1920x720"
        mode_lines = []
        if "fullscreen" in keys:
            mode_lines.append(f"CarPlay 分辨率：{carplay_resolution}")
        if "carlife" in keys:
            mode_lines.append(f"CarLife 模式：{carlife_mode}")
        mode_line = ("\n" + "\n".join(mode_lines)) if mode_lines else ""

        if action in ("install", "restore_device"):
            act_cn = "持久化安装（自动备份）" if action == "install" else "从车机 /opt 备份还原"
            reboot_tip = "完成后不会自动重启" if no_reboot else "完成后将自动重启车机并校验"
            reply = QMessageBox.question(
                self,
                f"确认{act_cn}",
                f"目标车机：{ip}\n组件清单：{comp_arg}{mode_line if action == 'install' else ''}\n重启策略：{reboot_tip}\n\n确认继续执行？",
            )
            if reply != QMessageBox.StandardButton.Yes:
                return

        if action == "test":
            job = lambda obs: test_components(
                ip,
                component=comp_arg,
                user=user,
                port=port,
                password=pwd,
                carlife_mode=carlife_mode,
                carplay_resolution=carplay_resolution,
                observer=obs,
            )
            self.sig_request_task.emit(f"RAM 测试 ({comp_arg})", job)
        elif action == "untest":
            job = lambda obs: untest_components(ip, component=comp_arg, user=user, port=port, password=pwd, observer=obs)
            self.sig_request_task.emit(f"卸载测试 ({comp_arg})", job)
        elif action == "install":
            job = lambda obs: install_components(
                ip,
                component=comp_arg,
                user=user,
                port=port,
                password=pwd,
                pc_only_backup=pc_only,
                no_reboot=no_reboot,
                carlife_mode=carlife_mode,
                carplay_resolution=carplay_resolution,
                observer=obs,
            )
            self.sig_request_task.emit(f"持久化安装 ({comp_arg})", job)
        elif action == "restore_device":
            job = lambda obs: restore_from_device(
                ip,
                component=comp_arg,
                user=user,
                port=port,
                password=pwd,
                no_reboot=no_reboot,
                observer=obs,
            )
            self.sig_request_task.emit(f"车机备份还原 ({comp_arg})", job)

    @Slot()
    def _on_restore_pc_clicked(self) -> None:
        params = self.connection_params()
        if not params:
            return
        ip, port, user, pwd = params
        chosen = QFileDialog.getExistingDirectory(self, "选择电脑本地备份目录 (nac-installer-backups/...)")
        if not chosen:
            return
        keys = self._checked_keys()
        comp_arg = ",".join(keys) if keys else None
        no_reboot = self.no_reboot_chk.isChecked()
        reply = QMessageBox.question(
            self,
            "确认从电脑备份还原",
            f"目标车机：{ip}\n备份目录：{chosen}\n指定组件：{comp_arg or '按备份目录自动识别'}\n\n确认还原为原厂状态？",
        )
        if reply != QMessageBox.StandardButton.Yes:
            return

        bpath = Path(chosen)
        job = lambda obs: restore_from_pc(
            bpath,
            ip,
            component=comp_arg,
            user=user,
            port=port,
            password=pwd,
            no_reboot=no_reboot,
            observer=obs,
        )
        self.sig_request_task.emit("从电脑备份还原", job)
