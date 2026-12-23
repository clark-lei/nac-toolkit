"""Individual card widget representing one NAC CN Wave 4 enhancement component."""

from __future__ import annotations

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (
    QCheckBox,
    QComboBox,
    QFrame,
    QHBoxLayout,
    QLabel,
    QPushButton,
    QSizePolicy,
    QVBoxLayout,
    QWidget,
)

from core.models import ComponentSpec, ComponentStatus


class ComponentCard(QFrame):
    """Displays component selection, live install/service/backup state, and single-item actions."""

    sig_action = Signal(str, str)  # component_key, action ("test"|"untest"|"install"|"restore_device")

    def __init__(self, spec: ComponentSpec, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.spec = spec
        self._unsupported_firmware: str | None = None
        self._has_device_backup = False
        self.setFrameShape(QFrame.Shape.StyledPanel)
        self.setObjectName("componentCard")
        self.setMinimumSize(240, 148)

        root = QVBoxLayout(self)
        root.setContentsMargins(10, 8, 10, 8)
        root.setSpacing(4)

        head = QHBoxLayout()
        head.setSpacing(6)
        self.checkbox = QCheckBox(spec.title)
        self.checkbox.setChecked(False)
        chk_font = self.checkbox.font()
        chk_font.setBold(True)
        self.checkbox.setFont(chk_font)

        self.state_badge = QLabel("未检查")
        self.state_badge.setObjectName("badge")
        self._apply_badge_style(self.state_badge, "#6e7681", "#f0f6fc")

        self.backup_badge = QLabel("备份: 未知")
        self.backup_badge.setObjectName("badge")
        self._apply_badge_style(self.backup_badge, "#30363d", "#8b949e")

        head.addWidget(self.checkbox, 1)
        head.addWidget(self.backup_badge)
        head.addWidget(self.state_badge)
        root.addLayout(head)

        desc = QLabel(spec.description)
        desc.setWordWrap(True)
        desc.setAlignment(Qt.AlignmentFlag.AlignTop | Qt.AlignmentFlag.AlignLeft)
        desc.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.MinimumExpanding)
        desc.setMinimumHeight(32)
        desc.setStyleSheet("color: #c9d1d9; font-size: 12px; background-color: transparent;")
        root.addWidget(desc, 1)

        detail_row = QHBoxLayout()
        detail_row.setSpacing(6)
        self.detail_label = QLabel("服务: -   |   目标: -")
        self.detail_label.setStyleSheet("color: #8b949e; font-size: 11px; background-color: transparent;")
        detail_row.addWidget(self.detail_label, 1)
        self.resolution_combo: QComboBox | None = None
        if spec.key == "fullscreen":
            self.resolution_combo = QComboBox()
            self.resolution_combo.setStyleSheet("font-size: 11px; padding: 1px 6px;")
            self.resolution_combo.addItem("1920×720 全屏（默认）", "1920x720")
            self.resolution_combo.addItem("1912×720（解决偏右）", "1912x720")
            self.resolution_combo.addItem("1740×720（DS9）", "1740x720")
            detail_row.addWidget(self.resolution_combo)
        root.addLayout(detail_row)

        actions = QHBoxLayout()
        actions.setSpacing(6)
        self.btn_test = QPushButton("测试")
        self.btn_untest = QPushButton("卸测")
        self.btn_install = QPushButton("安装")
        self.btn_restore = QPushButton("车机还原")
        self.btn_restore.setEnabled(False)

        for btn, act in (
            (self.btn_test, "test"),
            (self.btn_untest, "untest"),
            (self.btn_install, "install"),
            (self.btn_restore, "restore_device"),
        ):
            btn.clicked.connect(lambda _=False, a=act: self.sig_action.emit(self.spec.key, a))
            if spec.key in ("themes", "camera") and act in ("test", "untest", "install"):
                btn.hide()
                continue
            actions.addWidget(btn)
        root.addLayout(actions)

    def _apply_badge_style(self, lbl: QLabel, bg: str, fg: str) -> None:
        lbl.setStyleSheet(
            f"background-color: {bg}; color: {fg}; padding: 2px 7px; border-radius: 4px; font-size: 11px;"
        )

    def selected_mode(self) -> str:
        return "fullscreen"

    def selected_resolution(self) -> str:
        if self.resolution_combo is None:
            return "1920x720"
        data = self.resolution_combo.currentData()
        return str(data) if data in ("1920x720", "1912x720", "1740x720") else "1920x720"

    def set_busy(self, busy: bool, has_device_backup: bool = False) -> None:
        self._has_device_backup = has_device_backup
        locked = self._unsupported_firmware is not None
        self.checkbox.setEnabled((not busy) and not locked)
        if self.resolution_combo is not None:
            self.resolution_combo.setEnabled((not busy) and not locked)
        self.btn_test.setEnabled((not busy) and not locked)
        self.btn_untest.setEnabled((not busy) and not locked)
        self.btn_install.setEnabled((not busy) and not locked)
        self.btn_restore.setEnabled((not busy) and (not locked) and has_device_backup)

    def set_unsupported_firmware(self, firmware: str | None) -> None:
        """Mark this card as unsupported for the connected firmware (grayed out)."""
        self._unsupported_firmware = firmware
        if firmware:
            self.checkbox.setChecked(False)
            self.state_badge.setText("固件不支持")
            self._apply_badge_style(self.state_badge, "#6e7681", "#f0f6fc")
            self.detail_label.setText(f"该组件暂不支持固件 {firmware}")
        else:
            self.state_badge.setText("未检查")
            self._apply_badge_style(self.state_badge, "#6e7681", "#f0f6fc")
            self.detail_label.setText("服务: -   |   目标: -")
        self.set_busy(False, has_device_backup=self._has_device_backup)

    def update_status(self, st: ComponentStatus) -> None:
        if self._unsupported_firmware:
            return
        label = st.state_label
        if label == "已安装":
            self._apply_badge_style(self.state_badge, "#1f6feb", "#ffffff")
        elif label == "RAM测试中":
            self._apply_badge_style(self.state_badge, "#9e6a03", "#ffffff")
        elif label == "哈希异常":
            self._apply_badge_style(self.state_badge, "#b62324", "#ffffff")
        else:
            self._apply_badge_style(self.state_badge, "#30363d", "#c9d1d9")
        self.state_badge.setText(f"{label} ({st.installed}/{st.total})")

        if st.device_backup:
            self._apply_badge_style(self.backup_badge, "#238636", "#ffffff")
            self.backup_badge.setText("/opt 已备份")
            self.btn_restore.setEnabled(True)
        else:
            self._apply_badge_style(self.backup_badge, "#30363d", "#8b949e")
            self.backup_badge.setText("无 /opt 备份")
            self.btn_restore.setEnabled(False)

        svc_txt = f"{st.service_enabled}/{st.service_active}" if self.spec.service else "drop-in"
        mode_raw = st.raw.get("CHECK_CARLIFE_MODE") if self.spec.key == "carlife" else None
        mode_suffix = f" ({mode_raw})" if mode_raw else ""
        self.detail_label.setText(
            f"服务: {svc_txt}{mode_suffix}  |  挂载: /={st.root_mount}, mmc={st.mmc_mount}"
        )
