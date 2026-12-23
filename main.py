#!/usr/bin/env python3
"""Unified CLI entry point for NAC CN Wave 4 enhancement suite & ESP32-S3 (open-my-nac) flasher."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from components.recipe import FIRMWARES, ProfileError
from core.engine import (
    check_components,
    install_components,
    restore_from_device,
    restore_from_pc,
    test_components,
    untest_components,
    validate_offline,
)
from core.esp32_flasher import VARIANT_FILES, erase_esp32, flash_esp32, list_serial_candidates
from core.models import COMPONENT_CHOICES, DEVICE_BACKUPS_ROOT, InstallerError, VERSION
from core.scanner import scan_nac_devices


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=f"NAC CN Wave 4 ({' / '.join(FIRMWARES)}) & ESP32-S3 Toolkit CLI v{VERSION}"
    )
    ops = parser.add_mutually_exclusive_group(required=True)
    ops.add_argument("--validate-payload", action="store_true", help="Validate recipes, helpers, and deploy.sh offline")
    ops.add_argument("--scan", action="store_true", help="Scan local subnets and ARP cache for NAC head units")
    ops.add_argument("--check", metavar="IP", help="Check firmware, mounts, hashes, and services on NAC")
    ops.add_argument("--test", metavar="IP", help="Run non-persistent RAM tmpfs/bind-mount test on NAC")
    ops.add_argument("--untest", metavar="IP", help="Remove RAM test overlays and restart services")
    ops.add_argument("--install", metavar="IP", help="Back up to PC & /opt, install persistently, and reboot")
    ops.add_argument("--restore", nargs=2, metavar=("BACKUP_DIR", "IP"), help="Restore from PC backup directory (or 'device')")
    ops.add_argument("--restore-device", metavar="IP", help=f"Restore from on-device backups ({DEVICE_BACKUPS_ROOT})")
    ops.add_argument("--esp32-ports", action="store_true", help="List candidate ESP32-S3 serial ports")
    ops.add_argument("--flash-esp32", metavar="PORT", nargs="?", const="AUTO", help="Flash open-my-nac firmware to ESP32-S3")
    ops.add_argument("--erase-esp32", metavar="PORT", nargs="?", const="AUTO", help="Erase full flash of ESP32-S3")

    parser.add_argument("--component", default=None, help=f"Target component(s): {', '.join(COMPONENT_CHOICES)}, or comma list")
    parser.add_argument("--subnet", help="Optional CIDR subnet for --scan (e.g. 192.168.43.0/24)")
    parser.add_argument("--firmware", choices=FIRMWARES, help="Optional firmware profile for --validate-payload")
    parser.add_argument("--stock-root", type=Path, help="Local stock filesystem root for --validate-payload")
    parser.add_argument("--backup-dir", type=Path, help="Custom PC backup output directory for --install")
    parser.add_argument("--pc-only-backup", action="store_true", help="Skip on-device /opt backup during --install")
    parser.add_argument("--no-reboot", action="store_true", help="Skip reboot after --install or --restore")
    parser.add_argument(
        "--carlife-mode",
        choices=("fullscreen", "hd"),
        default="fullscreen",
        help="CarLife mode for component 'carlife': fullscreen (1920x720) or hd (1280x720)",
    )
    parser.add_argument(
        "--carplay-resolution",
        choices=("1920x720", "1912x720", "1740x720"),
        default="1920x720",
        help="CarPlay resolution for component 'fullscreen': 1920x720, 1912x720, or 1740x720",
    )
    parser.add_argument("--user", default="root", help="SSH user (default: root)")
    parser.add_argument("--port", type=int, default=22, help="SSH port (default: 22)")
    parser.add_argument("--password", default=None, help="Optional SSH password (used with Paramiko)")

    parser.add_argument("--esp32-variant", choices=tuple(VARIANT_FILES), default="default", help="ESP32 firmware variant")
    parser.add_argument("--esp32-baud", type=int, default=460800, help="ESP32 flash baud rate (default: 460800)")
    parser.add_argument("--esp32-dir", type=Path, default=None, help="Optional custom ESP32 prebuilt directory")
    parser.add_argument("--dry-run", action="store_true", help="Print ESP32 esptool command without writing")
    parser.add_argument("--version", action="version", version=f"%(prog)s {VERSION}")
    return parser


def _resolve_esp32_port(port_arg: str) -> str:
    if port_arg != "AUTO":
        return port_arg
    candidates = list_serial_candidates()
    if not candidates:
        raise InstallerError("No candidate ESP32-S3 serial ports detected.")
    return candidates[0].device


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(sys.argv[1:] if argv is None else argv)

    if args.stock_root is not None and not args.validate_payload:
        raise InstallerError("--stock-root requires --validate-payload")
    if args.firmware is not None and not args.validate_payload:
        raise InstallerError("--firmware requires --validate-payload")
    if args.subnet is not None and not args.scan:
        raise InstallerError("--subnet requires --scan")

    if args.esp32_ports:
        ports = list_serial_candidates()
        if not ports:
            print("No serial ports found.")
            return 1
        for idx, p in enumerate(ports, 1):
            print(f"  [{idx}] {p.device:<16} VID:PID={p.vid_pid:<9} score={p.score:<3} {p.description} ({p.reason})")
        return 0

    if args.flash_esp32 is not None:
        port = _resolve_esp32_port(args.flash_esp32)
        flash_esp32(
            port=port,
            variant=args.esp32_variant,
            baud=args.esp32_baud,
            custom_dir=args.esp32_dir,
            dry_run=args.dry_run,
        )
        return 0

    if args.erase_esp32 is not None:
        port = _resolve_esp32_port(args.erase_esp32)
        erase_esp32(port=port, baud=args.esp32_baud, dry_run=args.dry_run)
        return 0

    if args.scan:
        scan_nac_devices(port=args.port, user=args.user, password=args.password, subnet=args.subnet)
        return 0

    if args.validate_payload:
        return validate_offline(args.stock_root, args.firmware, component=args.component or "all")

    if args.check:
        check_components(
            args.check,
            component=args.component or "fullscreen",
            user=args.user,
            port=args.port,
            password=args.password,
        )
        return 0

    if args.test:
        test_components(
            args.test,
            component=args.component or "fullscreen",
            user=args.user,
            port=args.port,
            password=args.password,
            carlife_mode=args.carlife_mode,
            carplay_resolution=args.carplay_resolution,
        )
        return 0

    if args.untest:
        untest_components(
            args.untest,
            component=args.component or "fullscreen",
            user=args.user,
            port=args.port,
            password=args.password,
        )
        return 0

    if args.install:
        return install_components(
            args.install,
            component=args.component or "fullscreen",
            user=args.user,
            port=args.port,
            password=args.password,
            backup_dir=args.backup_dir,
            pc_only_backup=args.pc_only_backup,
            no_reboot=args.no_reboot,
            carlife_mode=args.carlife_mode,
            carplay_resolution=args.carplay_resolution,
        )

    if args.restore:
        raw_src, raw_ip = args.restore
        if raw_src.lower() == "device":
            return restore_from_device(
                raw_ip,
                component=args.component,
                user=args.user,
                port=args.port,
                password=args.password,
                no_reboot=args.no_reboot,
            )
        return restore_from_pc(
            Path(raw_src),
            raw_ip,
            component=args.component,
            user=args.user,
            port=args.port,
            password=args.password,
            no_reboot=args.no_reboot,
        )

    if args.restore_device:
        return restore_from_device(
            args.restore_device,
            component=args.component,
            user=args.user,
            port=args.port,
            password=args.password,
            no_reboot=args.no_reboot,
        )

    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (InstallerError, ProfileError) as exc:
        msg = str(exc).format(path=getattr(exc, "path", "")) if isinstance(exc, ProfileError) else str(exc)
        print(f"ERROR: {msg}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        print("\nCancelled.", file=sys.stderr)
        sys.exit(130)
