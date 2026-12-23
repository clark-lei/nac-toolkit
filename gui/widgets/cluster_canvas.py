"""Instrument cluster geometry editor in native frame coordinates."""
from dataclasses import replace

from PySide6.QtCore import QPointF, QRectF, Qt, Signal
from PySide6.QtGui import QColor, QImage, QPainter, QPainterPath, QPen
from PySide6.QtWidgets import QWidget


COLORS = ("#58a6ff", "#47dba0", "#d7a5ff", "#ffbb66")


NAMES = (
    "SRC_FULL-大地图取景",
    "CARPLAY_PICTURE-导航提示安全区",
    "SRC_WINDOW-小窗地图取景",
    "EXTRA (--src-popup)-弹窗地图取景",
)


def map_sample(model, show_eta):
    image = QImage(800, 480, QImage.Format_RGB32)
    image.fill(QColor("#1d3441"))
    p = QPainter(image)
    p.setRenderHint(QPainter.Antialiasing)
    p.setPen(QPen(QColor("#405461"), 9))
    for x in range(-180, 820, 130):
        p.drawLine(x, 0, x + 220, 480)
    for y in range(50, 520, 85):
        p.drawLine(0, y, 800, y - 100)
    route = QPainterPath(QPointF(350, 480))
    route.lineTo(330, 310)
    route.lineTo(455, 220)
    route.lineTo(412, 115)
    route.lineTo(660, 85)
    p.setPen(QPen(QColor("#4ea6cd"), 12))
    p.drawPath(route)
    p.setBrush(QColor("#ffffff"))
    p.setPen(QPen(QColor("#1573a2"), 4))
    p.drawEllipse(QPointF(330, 310), 9, 9)
    if show_eta:
        box = QRectF(*model.boxes[1])
        p.setClipRect(box)
        font = p.font()
        font.setPixelSize(18)
        p.setFont(font)
        for y, label in ((box.top()+8, "↱  300 米后右转"), (box.bottom()-45, "14:25 到达 · 12 公里")):
            card = QRectF(box.left()+10, y, 200, 36)
            p.fillRect(card, QColor("#123b38"))
            p.setPen(QColor("#dbfced"))
            p.drawText(card, Qt.AlignCenter, label)
    p.end()
    return image


class ResultPreview(QWidget):
    """Schematic of the selected crop, separate from source coordinates."""
    def __init__(self, canvas):
        super().__init__()
        self.canvas = canvas
        self.setMinimumSize(220, 128)

    def paintEvent(self, event):
        model = self.canvas.model
        index = self.canvas.layer
        source = QRectF(*model.boxes[0 if index == 1 else index])
        area = self.rect().adjusted(4, 4, -4, -4)
        scale = min(area.width()/800, area.height()/480)
        target = QRectF(0, 0, 800*scale, 480*scale)
        target.moveCenter(QPointF(area.center()))
        p = QPainter(self)
        p.fillRect(target, QColor("#0a1018"))
        if index in (0, 1):
            target.setHeight(model.height*scale)
        else:
            # Window/popup positions depend on the cluster. Preview the crop at its own aspect.
            crop_scale = min(target.width()/source.width(), target.height()/source.height())
            target.setSize(source.size()*crop_scale)
        p.drawImage(target, map_sample(model, self.canvas.show_eta), source)
        p.end()


def snap(value, step, low, high):
    return max(low, min(high, round(value / step) * step))


class ClusterCanvas(QWidget):
    changed = Signal(object)

    def __init__(self, model):
        super().__init__()
        self.model = model
        self.layer = 0
        self.layers = [True, False, False, False]
        self.show_eta = True
        self.drag = None
        self.setMinimumSize(300, 200)
        self.setAccessibleName("仪表取景预览")

    def viewport(self):
        scale = min((self.width() - 24) / 800, (self.height() - 24) / 480)
        return QRectF((self.width()-800*scale)/2, (self.height()-480*scale)/2, 800*scale, 480*scale)

    def point(self, event):
        area = self.viewport()
        return (event.position() - area.topLeft()) / (area.width()/800)

    @staticmethod
    def corners(box):
        return ((box.topLeft(), "lt"), (box.topRight(), "rt"),
                (box.bottomLeft(), "lb"), (box.bottomRight(), "rb"))

    def paintEvent(self, event):
        p = QPainter(self)
        area = self.viewport()
        p.translate(area.topLeft())
        p.scale(area.width()/800, area.height()/480)
        p.drawImage(QPointF(0, 0), map_sample(self.model, self.show_eta))
        for i in sorted(range(4), key=lambda k: k == self.layer):
            if not self.layers[i]:
                continue
            box = QRectF(*self.model.boxes[i])
            color = QColor(COLORS[i])
            p.setPen(QPen(color, 3 if i == self.layer else 1))
            p.drawRect(box)
            if i == self.layer:
                p.drawText(box.adjusted(6, 3, -5, -3), Qt.AlignTop | Qt.AlignRight, NAMES[i])
                for pt, _ in self.corners(box):
                    p.fillRect(QRectF(pt - QPointF(5,5), pt + QPointF(5,5)), color)
        p.end()

    def mousePressEvent(self, event):
        if event.button() != Qt.LeftButton:
            return
        pt = self.point(event)
        box = QRectF(*self.model.boxes[self.layer])
        threshold = 9 * 800 / self.viewport().width()
        action = None
        if self.layers[self.layer]:
            action = next((tag for corner, tag in self.corners(box)
                           if (pt-corner).manhattanLength() <= threshold), None)
        if not action and self.layers[self.layer] and box.contains(pt):
            action = "move"
        if action:
            self.drag = action, pt, self.model

    def mouseMoveEvent(self, event):
        if not self.drag:
            return
        action, origin, model = self.drag
        delta = self.point(event) - origin
        boxes = list(model.boxes)
        x, y, w, h = boxes[self.layer]
        sx, sy = (1,1) if self.layer == 1 else (8,2)
        minimum = 1 if self.layer == 1 else 16
        if action == "move":
            x = snap(x + delta.x(), sx, 0, 800-w)
            y = snap(y + delta.y(), sy, 0, 480-h)
        else:
            right, bottom = x+w, y+h
            if "l" in action:
                x = snap(x + delta.x(), sx, 0, right-minimum)
            else:
                right = snap(right + delta.x(), sx, x+minimum, 800)
            if "t" in action:
                y = snap(y + delta.y(), sy, 0, bottom-minimum)
            else:
                bottom = snap(bottom + delta.y(), sy, y+minimum, 480)
            w, h = right-x, bottom-y
        boxes[self.layer] = x, y, w, h
        self.changed.emit(replace(model, boxes=tuple(boxes)))

    def mouseReleaseEvent(self, event):
        self.drag = None
