"""Data models, component registry, resource resolution, and observer interface."""

from __future__ import annotations

import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Protocol

from components.carlife_fullscreen import profile as carlife_profile
from components.carplay_media import profile as carplay_media_profile
from components.cluster_map import profile as cluster_profile
from components.debloating import profile as debloat_profile
from components.rear_camera import profile as camera_profile
from components.recipe import FIRMWARES, Target
from components.speed_touch import profile as speed_profile
from components.themes_menus import profile as themes_profile
from components.true_fullscreen import profile as fullscreen_profile
from components.wifi_route import profile as wifi_route_profile
from components.wireless_carplay import profile as wireless_profile

VERSION = "1.0.8"
DEVICE_BACKUPS_ROOT = "/opt/nac-cn-wave4-backups"
REMOTE_STAGE = "/tmp/nac-cn-wave4-stage"
BACKUP_FILES = (
    "profile.tsv",
    "before.tsv",
    "before-link",
    "before-dir",
    "backup.tar",
    "device-host-key",
    "device-hardware-id",
    "component",
)


class InstallerError(RuntimeError):
    """Operational error raised by scanner, SSH, engine, or ESP32 modules."""


class CancelledError(InstallerError):
    """Raised when the user cancels a running scan, SSH operation, or ESP32 task."""


def resource_root() -> Path:
    """Locate bundled project root cleanly in source, onefile (--onefile), or onedir mode."""
    meipass = getattr(sys, "_MEIPASS", None)
    if meipass:
        return Path(meipass).resolve()
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    return Path(__file__).resolve().parent.parent


def app_data_root() -> Path:
    """Writable directory next to the executable (or repo root in source mode) for local backups."""
    if getattr(sys, "frozen", False):
        exe_parent = Path(sys.executable).resolve().parent
        # macOS .app bundle: store backups next to the .app rather than inside Contents/MacOS
        if sys.platform == "darwin" and exe_parent.name == "MacOS" and exe_parent.parent.name == "Contents":
            return exe_parent.parent.parent.parent
        return exe_parent
    return Path(__file__).resolve().parent.parent


@dataclass(frozen=True)
class ComponentSpec:
    """Descriptor for an installable NAC CN Wave 4 feature component."""

    key: str
    title: str
    description: str
    subpath: str
    service: str | None
    health_checks: tuple[tuple[str, str], ...]
    load_targets: Callable[[str], list[Target]]
    firmwares: tuple[str, ...] | None = None

    @property
    def directory(self) -> Path:
        return resource_root() / "components" / self.subpath

    @property
    def deploy_script(self) -> Path:
        return self.directory / "deploy.sh"

    @property
    def supported_firmwares(self) -> tuple[str, ...]:
        """Firmware versions this component supports (defaults to all)."""
        return self.firmwares or FIRMWARES

    def supports_firmware(self, firmware: str) -> bool:
        return firmware in self.supported_firmwares


COMPONENTS: dict[str, ComponentSpec] = {
    "fullscreen": ComponentSpec(
        key="fullscreen",
        title="全屏 CarPlay (03)",
        description="支持 1920x720 / 1912x720(解决偏右) / 1740x720(DS9) 协商上报、CarPlay 地图单指拖动，Qt 共享内存隐藏侧栏并与倒车联动。",
        subpath="true_fullscreen",
        service=fullscreen_profile.SERVICE,
        health_checks=(
            ("CHECK_DIPO", "active"),
            ("CHECK_CARPLAY", "active"),
            ("CHECK_HMI", "active"),
            ("CHECK_DRIVE", "active"),
        ),
        load_targets=fullscreen_profile.load_targets,
    ),
    "wireless": ComponentSpec(
        key="wireless",
        title="无线 CarPlay (02)",
        description="Wi-Fi + 蓝牙自动触发无线 CarPlay（已重定位国内 libiap.so 偏移）。可以使用，但是很卡，建议使用有线carplay",
        subpath="wireless_carplay",
        service=wireless_profile.SERVICE,
        health_checks=(("CHECK_DIPO", "active"), ("CHECK_MMS", "active")),
        load_targets=wireless_profile.load_targets,
        firmwares=("41.02.29.40", "41.02.35.50", "41.02.65.42", "41.03.05.20", "41.03.05.22", "41.03.06.16", "41.03.09.42"),
    ),
    "carlife": ComponentSpec(
        key="carlife",
        title="百度 CarLife (04)",
        description="默认 1920x720 原生全屏（可独立隐藏侧栏），支持一键切回 1280x720 原比例高清。",
        subpath="carlife_fullscreen",
        service=carlife_profile.SERVICE,
        health_checks=(("CHECK_CARLIFE", "active"), ("CHECK_HMI", "active")),
        load_targets=carlife_profile.load_targets,
        firmwares=("41.02.29.40", "41.02.35.50", "41.02.65.40", "41.02.65.42", "41.03.05.20", "41.03.05.22", "41.03.06.16", "41.03.09.42"),
    ),
    "speed": ComponentSpec(
        key="speed",
        title="49Hz 与快速触控 (05)",
        description="解锁 49Hz 满帧率刷新并旁路触摸驱动 90ms 延迟队列。",
        subpath="speed_touch",
        service=speed_profile.SERVICE,
        health_checks=(("CHECK_WAYLAND", "active"),),
        load_targets=speed_profile.load_targets,
    ),
    "debloat": ComponentSpec(
        key="debloat",
        title="系统监控精简 (07)",
        description="通过 drop-in 禁用 4 个冗余 DLT 性能监控服务，降低 CPU 占用。",
        subpath="debloating",
        service=debloat_profile.SERVICE,
        health_checks=(("CHECK_THERMOMETERS_INACTIVE", "1"),),
        load_targets=debloat_profile.load_targets,
    ),
    "camera": ComponentSpec(
        key="camera",
        title="倒车影像全屏与锐化 (08)",
        description="OpenGL ES2 倒车滤波与全宽视图（建议先 --test 实车验证）。",
        subpath="rear_camera",
        service=camera_profile.SERVICE,
        health_checks=(("CHECK_PARKAID", "active"), ("CHECK_DRIVE", "active")),
        load_targets=camera_profile.load_targets,
        firmwares=("41.02.65.42", "41.03.05.22"),
    ),
    "themes": ComponentSpec(
        key="themes",
        title="Pixel 主题扩展 (09)",
        description="开机无损挂载互换 3/5 号主题，并新增 7 SAPPHIRE / 8 CASHMERE。",
        subpath="themes_menus",
        service=themes_profile.SERVICE,
        health_checks=(("CHECK_UI_MASTER", "active"),),
        load_targets=themes_profile.load_targets,
        firmwares=("41.02.65.42", "41.03.05.22"),
    ),
    "cluster": ComponentSpec(
        key="cluster",
        title="仪表台导航投屏 (06)",
        description="CarPlay 仪表副屏地图投屏解码与 800x480 适配（支持两指双击中控屏实时调校）。",
        subpath="cluster_map",
        service=cluster_profile.SERVICE,
        health_checks=(
            ("CHECK_CPDEC", "active"),
            ("CHECK_DIPO", "active"),
            ("CHECK_CARPLAY", "active"),
        ),
        load_targets=cluster_profile.load_targets,
        firmwares=("41.02.29.40", "41.02.35.50", "41.02.65.40", "41.02.65.42", "41.03.05.20", "41.03.05.22", "41.03.06.16", "41.03.09.42"),
    ),
    "carplay_media": ComponentSpec(
        key="carplay_media",
        title="CarPlay 歌名与封面 (10)",
        description="全版本通用特征码启用 CarPlay 歌名/歌词、专辑封面及切歌刷新（与 02/06 无安装顺序限制）。",
        subpath="carplay_media",
        service=carplay_media_profile.SERVICE,
        health_checks=(),
        load_targets=carplay_media_profile.load_targets,
    ),
    "wifi_route": ComponentSpec(
        key="wifi_route",
        title="Wi-Fi 优先上网 (11)",
        description="连上任意 Wi-Fi 后自动将默认路由切到 unifi0，不拔 ATB 盒子线也能正常联网更新高德地图。",
        subpath="wifi_route",
        service=wifi_route_profile.SERVICE,
        health_checks=(),
        load_targets=wifi_route_profile.load_targets,
    ),
}
COMPONENT_CHOICES = (*COMPONENTS.keys(), "all")


def resolve_components(choice: str) -> list[ComponentSpec]:
    """Resolve 'all', a single component key, or comma-separated keys in canonical order."""
    if choice == "all":
        return list(COMPONENTS.values())
    parts = [p.strip() for p in choice.split(",") if p.strip()]
    if not parts:
        raise InstallerError(f"不支持的模块: {choice}")
    seen: list[ComponentSpec] = []
    for part in parts:
        if part == "all":
            return list(COMPONENTS.values())
        if part not in COMPONENTS:
            raise InstallerError(f"不支持的模块: {part}")
        spec = COMPONENTS[part]
        if spec not in seen:
            seen.append(spec)
    return seen


def split_components_for_firmware(
    components: list[ComponentSpec], firmware: str
) -> tuple[list[ComponentSpec], list[ComponentSpec]]:
    """Split *components* into (supported, unsupported) lists for *firmware*."""
    supported = [c for c in components if c.supports_firmware(firmware)]
    unsupported = [c for c in components if not c.supports_firmware(firmware)]
    return supported, unsupported


@dataclass(frozen=True)
class ComponentStatus:
    """Snapshot returned by check for one component."""

    key: str
    firmware: str
    total: int
    installed: int
    pending: int
    mismatch: int
    bind_mounts: int
    service_enabled: str
    service_active: str
    root_mount: str
    mmc_mount: str
    device_backup: bool
    display: str = ""
    hardware_id: str = ""
    raw: dict[str, str] = field(default_factory=dict)

    @property
    def state_label(self) -> str:
        if self.bind_mounts > 0:
            return "RAM测试中"
        if self.mismatch > 0:
            return "哈希异常"
        if self.total > 0 and self.installed == self.total and self.pending == 0:
            return "已安装"
        if self.installed > 0 and self.pending > 0:
            return "部分安装"
        return "未安装"


@dataclass(frozen=True)
class NacCandidate:
    """Discovered head unit / SSH candidate from LAN + ARP scan."""

    ip: str
    mac: str
    vendor: str
    ssh_open: bool
    banner: str = ""
    version_id: str = ""
    supported_firmware: str = ""
    fb_mode: str = ""


@dataclass(frozen=True)
class SerialPortCandidate:
    """Scored USB-serial candidate for ESP32-S3 flashing."""

    device: str
    description: str
    vid_pid: str
    reason: str
    score: int


class ProgressObserver(Protocol):
    """Callback sink used by CLI and GUI workers."""

    def log(self, message: str, level: str = "info") -> None:
        ...

    def progress(self, percent: int, status: str = "") -> None:
        ...

    def component_status(self, status: ComponentStatus) -> None:
        ...


class ConsoleObserver:
    """Default terminal observer compatible with existing CLI output."""

    def log(self, message: str, level: str = "info") -> None:
        stamp = time.strftime("%H:%M:%S")
        stream = sys.stderr if level == "error" else sys.stdout
        print(f"{stamp}  {message}", file=stream, flush=True)

    def progress(self, percent: int, status: str = "") -> None:
        return

    def component_status(self, status: ComponentStatus) -> None:
        return

    def is_cancelled(self) -> bool:
        return False

    def check_cancelled(self) -> None:
        if self.is_cancelled():
            raise CancelledError("操作已被用户取消")

    def register_cancel_hook(self, fn: Callable[[], None]) -> None:
        return


def observer_is_cancelled(observer: object | None) -> bool:
    fn = getattr(observer, "is_cancelled", None)
    return bool(fn()) if callable(fn) else False


def observer_check_cancelled(observer: object | None) -> None:
    if observer_is_cancelled(observer):
        raise CancelledError("操作已被用户取消")


def observer_register_cancel_hook(observer: object | None, fn: Callable[[], None]) -> None:
    reg = getattr(observer, "register_cancel_hook", None)
    if callable(reg):
        reg(fn)
