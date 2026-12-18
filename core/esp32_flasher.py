"""Cross-platform ESP32-S3 (open-my-nac) serial detector, flasher, and eraser."""

from __future__ import annotations

import contextlib
import re
import threading
from pathlib import Path
from typing import Iterable

from core.models import ConsoleObserver, InstallerError, ProgressObserver, SerialPortCandidate, resource_root

VARIANT_FILES = {
    "default": "open-my-nac.bin",
    "aio2": "open-my-nac-aio2.bin",
    "wave1": "open-my-nac-wave1.bin",
}

VARIANT_LABELS = {
    "default": "Wave 2 / Wave 3 / Wave 4（国内 CN Wave 4 默认选此项）",
    "aio2": "AIO Wave 2",
    "wave1": "Wave 1",
}

COMMON_FLASH_OFFSETS = (
    ("0x0", "bootloader.bin"),
    ("0x8000", "partition-table.bin"),
    ("0xf000", "ota_data_initial.bin"),
)

USB_UART_VIDS = {
    0x303A: "Espressif USB-JTAG/Serial",
    0x10C4: "Silicon Labs CP210x",
    0x1A86: "WCH CH340/CH343/CH9102",
    0x0403: "FTDI USB-UART",
}

KEYWORD_HINTS = ("esp", "jtag", "cp210", "ch340", "ch343", "ch910", "usb serial", "uart", "usbmodem")
_ESP_LOCK = threading.Lock()


def score_serial_port(port: object) -> tuple[int, str]:
    """Score a serial port candidate by likelihood of being an ESP32-S3 board."""
    device = str(getattr(port, "device", ""))
    desc = str(getattr(port, "description", "") or "")
    hwid = str(getattr(port, "hwid", "") or "")
    manufacturer = str(getattr(port, "manufacturer", "") or "")
    combined = f"{device.lower()} {desc.lower()} {hwid.lower()} {manufacturer.lower()}"

    if "bthenum" in combined or "bluetooth" in combined:
        return (-100, "蓝牙虚拟串口（排除）")

    score = 0
    reasons: list[str] = []
    vid = getattr(port, "vid", None)
    if vid in USB_UART_VIDS:
        score += 70 if vid == 0x303A else 50
        reasons.append(USB_UART_VIDS[vid])
    if any(kw in combined for kw in KEYWORD_HINTS):
        score += 20
        reasons.append("名称匹配 USB/UART/ESP")
    if "usb" in hwid.lower() or "ttyacm" in device.lower() or "ttyusb" in device.lower() or "cu.usb" in device.lower():
        score += 10
    return score, ("，".join(reasons) if reasons else "普通串口")


def list_serial_candidates() -> list[SerialPortCandidate]:
    """Enumerate non-Bluetooth serial ports sorted with ESP32-S3 candidates first."""
    try:
        from serial.tools import list_ports  # type: ignore
    except ImportError as exc:
        raise InstallerError("Missing pyserial dependency; install with pip install pyserial.") from exc

    scored: list[SerialPortCandidate] = []
    for port in list_ports.comports():
        score, reason = score_serial_port(port)
        if score < 0:
            continue
        vid = getattr(port, "vid", None)
        pid = getattr(port, "pid", None)
        vid_pid = f"{vid:04X}:{pid:04X}" if vid is not None and pid is not None else "N/A"
        scored.append(
            SerialPortCandidate(
                device=str(port.device),
                description=str(getattr(port, "description", "") or port.device),
                vid_pid=vid_pid,
                reason=reason,
                score=score,
            )
        )
    scored.sort(key=lambda item: (-item.score, item.device))
    return scored


def resolve_prebuilt_dir(custom_dir: Path | None, variant: str) -> Path:
    """Locate a directory containing bootloader, partition table, ota data, and variant firmware."""
    if variant not in VARIANT_FILES:
        raise InstallerError(f"Unsupported ESP32 variant: {variant!r}")
    app_bin = VARIANT_FILES[variant]
    required = [name for _, name in COMMON_FLASH_OFFSETS] + [app_bin]

    candidates: list[Path] = []
    if custom_dir is not None:
        base = custom_dir.expanduser().resolve()
        candidates.extend((base, base / "prebuilt"))
    else:
        root = resource_root()
        candidates.extend(
            (
                root / "esp32" / "prebuilt",
                root / "esp32" / "open-my-nac" / "prebuilt",
                Path.cwd() / "esp32" / "prebuilt",
            )
        )

    for folder in candidates:
        if folder.is_dir() and all((folder / fn).is_file() for fn in required):
            return folder

    raise InstallerError(
        f"Could not find all ESP32 firmware binaries ({', '.join(required)}) in: "
        + ", ".join(str(p) for p in candidates)
    )


def build_flash_args(port: str, baud: int, prebuilt_dir: Path, variant: str) -> list[str]:
    app_bin = VARIANT_FILES[variant]
    args = [
        "--chip",
        "esp32s3",
        "-p",
        port,
        "-b",
        str(baud),
        "--before",
        "default_reset",
        "--after",
        "watchdog_reset",
        "write_flash",
    ]
    for offset, filename in COMMON_FLASH_OFFSETS:
        args.extend((offset, str(prebuilt_dir / filename)))
    args.extend(("0x20000", str(prebuilt_dir / app_bin)))
    return args


def build_erase_args(port: str, baud: int) -> list[str]:
    return [
        "--chip",
        "esp32s3",
        "-p",
        port,
        "-b",
        str(baud),
        "--before",
        "default_reset",
        "--after",
        "hard_reset",
        "erase_flash",
    ]


class _LineStream:
    """Thread-safe stream adapter forwarding esptool stdout/stderr to ProgressObserver."""

    def __init__(self, observer: ProgressObserver, level: str = "info") -> None:
        self._observer = observer
        self._level = level
        self._buf = ""

    def write(self, data: str) -> int:
        self._buf += data
        parts = re.split(r"[\r\n]+", self._buf)
        self._buf = parts[-1]
        for line in parts[:-1]:
            text = line.strip()
            if not text:
                continue
            self._observer.log(text, self._level)
            m = re.search(r"\((\d{1,3})\s*%\)", text)
            if m:
                pct = max(0, min(100, int(m.group(1))))
                self._observer.progress(pct, text)
        return len(data)

    def flush(self) -> None:
        text = self._buf.strip()
        if text:
            self._observer.log(text, self._level)
            self._buf = ""

    def isatty(self) -> bool:
        return False


def _invoke_esptool(argv: list[str], observer: ProgressObserver) -> None:
    try:
        import esptool  # type: ignore
    except ImportError as exc:
        raise InstallerError("Missing esptool dependency; install with pip install esptool.") from exc

    out_stream = _LineStream(observer, "info")
    err_stream = _LineStream(observer, "error")
    with _ESP_LOCK:
        with contextlib.redirect_stdout(out_stream), contextlib.redirect_stderr(err_stream):
            try:
                esptool.main(argv)
            except SystemExit as exc:
                code = exc.code if isinstance(exc.code, int) else 1
                if code != 0:
                    raise InstallerError(f"esptool failed with exit code {code}") from exc
            except Exception as exc:
                raise InstallerError(f"esptool error: {exc}") from exc
            finally:
                out_stream.flush()
                err_stream.flush()


def flash_esp32(
    *,
    port: str,
    variant: str = "default",
    baud: int = 460800,
    custom_dir: Path | None = None,
    dry_run: bool = False,
    observer: ProgressObserver | None = None,
) -> list[str]:
    obs = observer or ConsoleObserver()
    prebuilt_dir = resolve_prebuilt_dir(custom_dir, variant)
    argv = build_flash_args(port, baud, prebuilt_dir, variant)
    obs.log(f"[ESP32] Firmware dir: {prebuilt_dir} (variant={variant} -> {VARIANT_FILES[variant]})")
    obs.log(f"[ESP32] Port={port}, Baud={baud}")
    obs.log("[ESP32] esptool " + " ".join(argv))
    if dry_run:
        obs.log("[ESP32] dry-run mode: skipped actual flash write.")
        return argv

    obs.progress(5, "正在连接 ESP32-S3（若卡在 Connecting，请按住 BOOT 不放 → 点按 RESET → 松开 BOOT）...")
    _invoke_esptool(argv, obs)
    obs.progress(100, "ESP32-S3 烧录完成！")
    obs.log("[ESP32] Flash complete! Next: plug ESP32-S3 OTG port into NAC USB, join Wi-Fi OPEN-MY-NAC (openmynac).")
    return argv


def erase_esp32(
    *,
    port: str,
    baud: int = 460800,
    dry_run: bool = False,
    observer: ProgressObserver | None = None,
) -> list[str]:
    obs = observer or ConsoleObserver()
    argv = build_erase_args(port, baud)
    obs.log(f"[ESP32] Port={port}, Baud={baud}")
    obs.log("[ESP32] esptool " + " ".join(argv))
    if dry_run:
        obs.log("[ESP32] dry-run mode: skipped actual erase.")
        return argv

    obs.progress(10, "正在整片擦除 ESP32-S3 Flash...")
    _invoke_esptool(argv, obs)
    obs.progress(100, "ESP32-S3 擦除完成！")
    obs.log("[ESP32] Full chip erase completed.")
    return argv
