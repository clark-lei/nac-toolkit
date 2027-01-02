"""Geometry of a native 800 × 480 cluster display."""
from dataclasses import dataclass, replace
from pathlib import Path
import re

from components.recipe import Target, sha

CONFIG = Path(__file__).with_name("helpers") / "config"
LAYERS = ("SRC_FULL", "CARPLAY_PICTURE", "SRC_WINDOW", "SRC_POPUP")
Rect = tuple[int, int, int, int]


@dataclass(frozen=True)
class Calibration:
    boxes: tuple[Rect, ...]
    height: int
    physical_mm: tuple[int, int]
    card_mode: str = "long"

    def __post_init__(self):
        if self.card_mode not in ("long", "short"):
            raise ValueError("CARD_MODE 须为 long 或 short")
        if len(self.physical_mm) != 2 or any(type(mm) is not int or mm <= 0 for mm in self.physical_mm):
            raise ValueError("CARPLAY_PW 和 CARPLAY_PH 须为正整数毫米")
        if len(self.boxes) != len(LAYERS) or not 16 <= self.height <= 480 or self.height % 2:
            raise ValueError("仪表高度须为 16 至 480 的偶数")
        for key, (x, y, w, h) in zip(LAYERS, self.boxes):
            if min(x, y) < 0 or min(w, h) <= 0 or x + w > 800 or y + h > 480:
                raise ValueError(f"{key} 超出 800×480 画布")
            if key != "CARPLAY_PICTURE" and min(w, h) < 16:
                raise ValueError(f"{key} 的宽高至少为 16 像素")
            if key != "CARPLAY_PICTURE" and (x % 8 or w % 8 or y % 2 or h % 2):
                raise ValueError(f"{key} 的 X、宽须对齐 8 像素，Y、高须为偶数")

    @classmethod
    def parse(cls, text):
        # Config files are data here. Never evaluate their shell contents.
        values = dict(re.findall(r'^([A-Z_]+)=(.*?)\s*$', text, re.M))
        if (values.get("CARPLAY_W", "800"), values.get("CARPLAY_H", "480")) != ("800", "480"):
            raise ValueError("调校页适用于 800×480 直出配置")
        def rect(key, pattern):
            match = re.fullmatch(pattern, values.get(key, "").strip('"'))
            if not match:
                raise ValueError(f"无法读取 {key}")
            return tuple(map(int, match.groups()))
        xywh = r'(\d+),(\d+),(\d+),(\d+)'
        card_mode = values.get("CARD_MODE", "long").strip('"').lower() or "long"
        return cls((rect("SRC_FULL", xywh),
                    rect("CARPLAY_PICTURE", r'sx=(\d+) sy=(\d+) sw=(\d+) sh=(\d+)'),
                    rect("SRC_WINDOW", xywh), rect("EXTRA", r'--popup --src-popup ' + xywh)),
                   int(values.get("FULL_HEIGHT", "0")),
                   (int(values.get("CARPLAY_PW", "310")), int(values.get("CARPLAY_PH", "186"))),
                   card_mode=card_mode)

    def render(self, template):
        full, picture, window, popup = self.boxes
        def csv(rect):
            return ",".join(map(str, rect))
        values = dict(CARPLAY_PW=str(self.physical_mm[0]), CARPLAY_PH=str(self.physical_mm[1]),
                      SRC_FULL=csv(full), SRC_WINDOW=csv(window), FULL_HEIGHT=str(self.height),
                      EXTRA=f'"--popup --src-popup {csv(popup)}"',
                      CARPLAY_PICTURE='"sx=%d sy=%d sw=%d sh=%d"' % picture,
                      CARD_MODE=self.card_mode)
        rendered = re.sub(r'^([A-Z_]+)=.*$', lambda m: m[1] + '=' + values[m[1]] if m[1] in values else m[0],
                          template, flags=re.M)
        if not re.search(r'^CARD_MODE=', rendered, flags=re.M):
            if rendered and not rendered.endswith("\n"):
                rendered += "\n"
            rendered += f"CARD_MODE={self.card_mode}\n"
        return rendered

    def apply(self, targets: list[Target]) -> list[Target]:
        result = []
        for target in targets:
            if target.path == "opt/nac-cluster-map/config":
                data = self.render(target.helper.decode()).encode()
                target = replace(target, helper=data, after=sha(data))
            result.append(target)
        return result
