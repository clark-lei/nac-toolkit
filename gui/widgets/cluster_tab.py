"""CarPlay cluster calibration using the toolkit's existing RAM deployment."""
from dataclasses import replace
from pathlib import Path

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (QCheckBox, QComboBox, QFileDialog, QFormLayout, QGroupBox,
                               QHBoxLayout, QInputDialog, QLabel, QMessageBox, QPushButton, QSpinBox, QScrollArea, QSizePolicy,
                               QVBoxLayout, QWidget)

from components.cluster_map.calibration import Calibration, CONFIG
from core.engine import (
    apply_cluster_config_to_device,
    restore_cluster_config_on_device,
    test_components,
    untest_components,
)
from core.scanner import parse_ipv4
from core.ssh_client import SSHClient
from gui.widgets.cluster_canvas import ClusterCanvas, ResultPreview, NAMES, snap

PHYSICAL_PRESETS = ((155, 93), (207, 124), (248, 149), (310, 186), (400, 240), (500, 300))
SRC_FULL_PRESETS = (
    ("大", (120, 40, 560, 240), "裁剪 560×240 由硬件放大（元素最大）"),
    ("中", (0, 0, 800, 330), "默认 800×330（1:1 比例）"),
    ("小", (0, 0, 800, 480), "全画幅 800×480（视野最广、元素最小）"),
)

HELP = (
    "框住希望在仪表大地图上看到的部分。",
    "移动或缩小提示区，让转向和到达时间卡片落在大地图取景范围内。",
    "框住仪表小窗需要显示的地图部分。",
    "框住仪表弹出地图时需要显示的部分。",
)


class ClusterTab(QWidget):
    sig_request_task = Signal(str, object)
    loaded = Signal(object)

    def __init__(self, connection):
        super().__init__()
        self.connection = connection
        self.default = Calibration.parse(CONFIG.read_text(encoding="utf8"))
        self.canvas = ClusterCanvas(self.default)
        outer = QVBoxLayout(self)
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        editor = QWidget()
        layout = QVBoxLayout(editor)
        layout.setContentsMargins(0, 0, 0, 0)
        scroll.setWidget(editor)
        outer.addWidget(scroll, 1)
        top = QHBoxLayout()
        layout.addLayout(top)
        self.height_choice = QComboBox()
        self.height_choice.addItem(f"FULL_HEIGHT-默认高度-{self.default.height}", self.default.height)
        self.height_choice.addItem("FULL_HEIGHT-全高-480", 480)
        top.addWidget(self.height_choice)
        top.addWidget(QLabel("CARPLAY_PW/CARPLAY_PH-虚拟物理尺寸"))
        self.size_choice = QComboBox()
        self.size_choice.setToolTip("向 iPhone 上报的宽×高（毫米）。密度按 800 像素宽计算，实际字号需在仪表上确认。")
        for size in dict.fromkeys((*PHYSICAL_PRESETS, self.default.physical_mm)):
            self.add_size(size)
        top.addWidget(self.size_choice)
        top.addStretch()
        self.button(top, "导入调校", lambda: self.file(False))
        self.button(top, "导出配置", lambda: self.file(True))
        layers = QHBoxLayout()
        layout.addLayout(layers)
        layers.addWidget(QLabel("要调整的内容"))
        self.select = QComboBox()
        self.select.addItems(NAMES)
        layers.addWidget(self.select)
        self.overlay = QCheckBox("叠加其他取景框")
        self.overlay.toggled.connect(self.refresh_layers)
        layers.addWidget(self.overlay)
        eta = QCheckBox("模拟 ETA")
        eta.setChecked(True)
        eta.toggled.connect(self.toggle_eta)
        layers.addWidget(eta)
        layers.addSpacing(12)
        layers.addWidget(QLabel("地图比例"))
        for label, rect, tip in SRC_FULL_PRESETS:
            btn = QPushButton(label)
            btn.setToolTip(tip)
            btn.clicked.connect(lambda _=False, r=rect: self.apply_scale_preset(r))
            layers.addWidget(btn)
        layers.addStretch()
        body = QHBoxLayout()
        layout.addLayout(body, 1)
        source = QGroupBox("手机提供的地图 · 拖动彩框取景")
        QVBoxLayout(source).addWidget(self.canvas)
        body.addWidget(source, 3)
        panel = QGroupBox("仪表效果示意")
        body.addWidget(panel, 2)
        details = QVBoxLayout(panel)
        self.preview = ResultPreview(self.canvas)
        self.preview.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Expanding)
        details.addWidget(self.preview, 1)
        self.hint = QLabel()
        self.hint.setWordWrap(True)
        details.addWidget(self.hint)
        form = QFormLayout()
        details.addLayout(form)
        self.fields = []
        self.coordinate_labels = []
        for _ in range(4):
            label = QLabel()
            self.coordinate_labels.append(label)
            field = QSpinBox()
            field.setKeyboardTracking(False)
            field.valueChanged.connect(self.numeric)
            form.addRow(label, field)
            self.fields.append(field)
        layout.addWidget(QLabel("左图为 800 × 480 示例地图。拖动框内移动，拖动角点改变大小。"))
        actions = QHBoxLayout()
        outer.addLayout(actions)
        self.button(actions, "读取车机取景参数", lambda: self.remote("read"))
        self.button(actions, "应用到 RAM", lambda: self.remote("test"))
        self.button(actions, "卸载 RAM 测试", lambda: self.remote("untest"))
        actions.addSpacing(12)
        apply_btn = QPushButton("应用到车机")
        apply_btn.setToolTip("将当前调校参数持久化写入已安装车机的 /opt/nac-cluster-map/config，并重启投屏服务立即生效")
        apply_btn.clicked.connect(lambda: self.remote("apply_device"))
        actions.addWidget(apply_btn)
        restore_btn = QPushButton("还原车机配置")
        restore_btn.setToolTip("将已安装车机的 /opt/nac-cluster-map/config 还原为调校前备份（若无备份则恢复默认配置）")
        restore_btn.clicked.connect(lambda: self.remote("restore_device"))
        actions.addWidget(restore_btn)
        actions.addStretch()
        self.canvas.changed.connect(self.display)
        self.loaded.connect(self.import_model)
        self.height_choice.currentIndexChanged.connect(self.change_height)
        self.size_choice.currentIndexChanged.connect(self.change_size)
        self.select.currentIndexChanged.connect(self.select_layer)
        self.display(self.default)

    @staticmethod
    def button(row, label, callback):
        btn = QPushButton(label)
        row.addWidget(btn)
        btn.clicked.connect(callback)

    def refresh_layers(self):
        self.canvas.layers = [self.overlay.isChecked() or i == self.canvas.layer for i in range(4)]
        self.canvas.update()

    def toggle_eta(self, value):
        self.canvas.show_eta = value
        self.canvas.update()
        self.preview.update()

    def select_layer(self, index):
        self.canvas.layer = index
        self.refresh_layers()
        self.display(self.canvas.model)

    def add_size(self, size):
        width, height = size
        label = f"{width}×{height} mm"
        if size == self.default.physical_mm:
            label += "（工具箱默认）"
        self.size_choice.addItem(label, size)
        density = 800 / width
        self.size_choice.setItemData(self.size_choice.count() - 1,
                                     f"横向密度 {density:.2f} px/mm，等效 {density * 25.4:.1f} dpi",
                                     Qt.ItemDataRole.ToolTipRole)

    def change_size(self):
        self.display(replace(self.canvas.model, physical_mm=self.size_choice.currentData()))

    def change_height(self):
        self.display(replace(self.canvas.model, height=self.height_choice.currentData()))

    def apply_scale_preset(self, rect):
        self.select.setCurrentIndex(0)
        self.display(replace(self.canvas.model, boxes=(rect, *self.canvas.model.boxes[1:])))

    def import_model(self, model):
        if self.height_choice.findData(model.height) < 0:
            labels = [self.height_choice.itemText(i) for i in range(self.height_choice.count())]
            label, ok = QInputDialog.getItem(self, "选择仪表高度",
                f"配置中的 FULL_HEIGHT-大地图显示高度为 {model.height} 像素。请选择本次调校的高度。", labels, 0, False)
            if not ok:
                return
            model = replace(model, height=self.height_choice.itemData(labels.index(label)))
        self.display(model)

    def display(self, model):
        self.canvas.model = model
        i = self.canvas.layer
        x, y, w, h = model.boxes[i]
        sx, sy = (1, 1) if i == 1 else (8, 2)
        self.size_choice.blockSignals(True)
        index = next((i for i in range(self.size_choice.count())
                      if self.size_choice.itemData(i) == model.physical_mm), -1)
        if index < 0:
            self.add_size(model.physical_mm)
            index = self.size_choice.count() - 1
        self.size_choice.setCurrentIndex(index)
        self.size_choice.blockSignals(False)
        self.height_choice.blockSignals(True)
        self.height_choice.setCurrentIndex(self.height_choice.findData(model.height))
        self.height_choice.blockSignals(False)
        self.hint.setText(HELP[i])
        keys = ("sx", "sy", "sw", "sh") if i == 1 else ("X", "Y", "W", "H")
        for label, key, name in zip(self.coordinate_labels, keys, ("左边距", "上边距", "宽度", "高度")):
            label.setText(f"{key}-{name}")
        minimum = 1 if i == 1 else 16
        limits = ((x,0,800-w,sx), (y,0,480-h,sy), (w,minimum,800-x,sx),
                  (h,minimum,480-y,sy))
        for field, (value, lo, hi, step) in zip(self.fields, limits):
            field.blockSignals(True)
            field.setRange(lo, hi)
            field.setSingleStep(step)
            field.setValue(value)
            field.blockSignals(False)
        self.canvas.update()

        self.preview.update()

    def numeric(self):
        values = [snap(f.value(), f.singleStep(), f.minimum(), f.maximum()) for f in self.fields]
        boxes = list(self.canvas.model.boxes)
        boxes[self.canvas.layer] = tuple(values[:4])
        self.display(replace(self.canvas.model, boxes=tuple(boxes)))

    def file(self, save):
        choose = QFileDialog.getSaveFileName if save else QFileDialog.getOpenFileName
        name, _ = choose(self, "仪表配置", "cluster.conf" if save else "", "所有文件 (*)")
        if not name:
            return
        try:
            if save:
                Path(name).write_text(self.canvas.model.render(CONFIG.read_text(encoding="utf8")), encoding="utf8")
            else:
                self.import_model(Calibration.parse(Path(name).read_text(encoding="utf8")))
        except (OSError, ValueError) as exc:
            QMessageBox.warning(self, "配置文件", str(exc))

    def remote(self, action):
        params = self.connection()
        if not params:
            return
        if action == "apply_device":
            if QMessageBox.question(
                self,
                "应用到车机",
                "确认将当前仪表调校参数持久化写入车机 /opt/nac-cluster-map/config？\n"
                "（首次写入会自动备份原配置为 config.bak，并重启仪表与 CarPlay 服务）",
            ) != QMessageBox.StandardButton.Yes:
                return
        elif action == "restore_device":
            if QMessageBox.question(
                self,
                "还原车机配置",
                "确认将车机 /opt/nac-cluster-map/config 还原为调校前备份（若无备份则恢复默认配置）？",
            ) != QMessageBox.StandardButton.Yes:
                return
        ip, port, user, pwd = params
        auth = dict(port=port, user=user, password=pwd)
        model = self.canvas.model

        def job(obs):
            if action == "read":
                with SSHClient(parse_ipv4(ip), **auth) as ssh:
                    result = ssh.run("if test -f /tmp/nac-cluster-map-test/opt/nac-cluster-map/config; then "
                                     "cat /tmp/nac-cluster-map-test/opt/nac-cluster-map/config; "
                                     "else cat /opt/nac-cluster-map/config; fi")
                self.loaded.emit(Calibration.parse(result.stdout))
            elif action == "test":
                test_components(ip, component="cluster", cluster_calibration=model, observer=obs, **auth)
            elif action == "untest":
                untest_components(ip, component="cluster", observer=obs, **auth)
            elif action == "apply_device":
                apply_cluster_config_to_device(ip, cluster_calibration=model, observer=obs, **auth)
            else:
                restored_text = restore_cluster_config_on_device(
                    ip,
                    default_config_text=CONFIG.read_text(encoding="utf8"),
                    observer=obs,
                    **auth,
                )
                self.loaded.emit(Calibration.parse(restored_text))

        title = {
            "read": "读取仪表配置",
            "test": "应用仪表 RAM 调校",
            "untest": "卸载仪表 RAM 测试",
            "apply_device": "应用调校到车机",
            "restore_device": "还原车机仪表配置",
        }[action]
        self.sig_request_task.emit(title, job)
