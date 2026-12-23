"""Core NAC operations: offline check, remote check, RAM test, dual-backup install, PC/device restore."""

from __future__ import annotations

import io
import re
import shlex
import shutil
import subprocess
import tarfile
import tempfile
import time
from datetime import datetime
from pathlib import Path
from typing import Callable

from components.cluster_map.calibration import Calibration
from components.recipe import FIRMWARES, Target, sha
from components.true_fullscreen.profile import CARPLAY_RESOLUTIONS, apply_resolution as apply_fullscreen_resolution
from core.models import (
    BACKUP_FILES,
    COMPONENTS,
    DEVICE_BACKUPS_ROOT,
    REMOTE_STAGE,
    ComponentSpec,
    ComponentStatus,
    ConsoleObserver,
    InstallerError,
    ProgressObserver,
    app_data_root,
    resolve_components,
    split_components_for_firmware,
)
from core.scanner import parse_ipv4
from core.ssh_client import SSHClient


def find_sh() -> str | None:
    """Locate a POSIX sh binary (handles Windows PATH without Git Bash)."""
    found = shutil.which("sh")
    if found:
        return found
    for candidate in (
        Path(r"D:\Git\bin\sh.exe"),
        Path(r"D:\Git\usr\bin\sh.exe"),
        Path(r"C:\Program Files\Git\bin\sh.exe"),
        Path(r"C:\Program Files\Git\usr\bin\sh.exe"),
    ):
        if candidate.is_file():
            return str(candidate)
    return None


def check_firmware(release_text: str) -> str:
    m = re.search(r'^VERSION_ID=["\']?NAC_SOC_SYS_([0-9.]+)_NAC(?:-r[^"\'\s]+)?["\']?$', release_text, re.M)
    if not m:
        raise InstallerError(
            "Unable to verify NAC CN Wave 4 firmware from /etc/os-release "
            f"(supported: {', '.join(FIRMWARES)})."
        )
    fw = m.group(1)
    if fw not in FIRMWARES:
        raise InstallerError(f"Unsupported firmware {fw!r}; supported versions: {', '.join(FIRMWARES)}.")
    return fw


def build_profile_tsv(targets: list[Target]) -> bytes:
    lines = ["# before\tafter\tmode\tpath"]
    for item in targets:
        lines.append(f"{item.before}\t{item.after}\t{item.permissions}\t{item.path}")
    return ("\n".join(lines) + "\n").encode("utf-8")


def add_bytes_to_tar(tar: tarfile.TarFile, arcname: str, data: bytes, mode: int = 0o644) -> None:
    info = tarfile.TarInfo(name=arcname)
    info.size = len(data)
    info.mode = mode
    info.uid = 0
    info.gid = 0
    info.uname = "root"
    info.gname = "root"
    info.mtime = int(time.time())
    tar.addfile(info, io.BytesIO(data))


def build_stage_tar(
    deploy_script: Path,
    targets: list[Target],
    *,
    firmware: str | None = None,
    read_fn: Callable[[str], bytes] | None = None,
    include_payload: bool = False,
    backup_dir: Path | None = None,
) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as tar:
        add_bytes_to_tar(tar, "deploy.sh", deploy_script.read_bytes(), mode=0o755)
        if deploy_script.parent.name in {"wireless_carplay", "cluster_map"}:
            helper = deploy_script.parent.parent / "dipo-ram-preload.sh"
            add_bytes_to_tar(tar, helper.name, helper.read_bytes(), mode=0o755)
        add_bytes_to_tar(tar, "profile.tsv", build_profile_tsv(targets), mode=0o644)
        if firmware is not None:
            add_bytes_to_tar(tar, "expected-firmware", (firmware + "\n").encode("ascii"), mode=0o644)

        if include_payload:
            if read_fn is None:
                raise ValueError("read_fn is required when include_payload=True")
            for item in targets:
                if item.guard:
                    continue
                data = item.materialize(read_fn)
                mode = 0o755 if item.permissions == "755" else 0o644
                add_bytes_to_tar(tar, f"files/{item.path}", data, mode=mode)

        if backup_dir is not None:
            for fname in BACKUP_FILES:
                if fname == "component":
                    continue
                fpath = backup_dir / fname
                if fpath.is_file():
                    add_bytes_to_tar(tar, f"backup/{fname}", fpath.read_bytes(), mode=0o644)

    return buf.getvalue()


def parse_kv(stdout: str) -> dict[str, str]:
    kv: dict[str, str] = {}
    for line in stdout.splitlines():
        if "=" in line and line.split("=", 1)[0].isupper():
            k, v = line.split("=", 1)
            kv[k.strip()] = v.strip()
    return kv


def upload_stage(ssh: SSHClient, tar_bytes: bytes) -> None:
    ssh.run(
        f"rm -rf {shlex.quote(REMOTE_STAGE)} && mkdir -p {shlex.quote(REMOTE_STAGE)} && "
        f"tar -xf - -C {shlex.quote(REMOTE_STAGE)}",
        stdin_bytes=tar_bytes,
    )


def cleanup_stage(ssh: SSHClient) -> None:
    ssh.run(f"rm -rf {shlex.quote(REMOTE_STAGE)}", check=False)


def make_batch_remote_reader(ssh: SSHClient, targets: list[Target]) -> Callable[[str], bytes]:
    """Fetch all non-helper target files in one tar stream on first read."""
    paths = [t.path for t in targets if not t.guard and not t.is_helper]
    cache: dict[str, bytes] = {}
    fetched = False

    def ensure_fetched() -> None:
        nonlocal fetched
        if fetched:
            return
        fetched = True
        if not paths:
            return
        quoted = " ".join(shlex.quote(p) for p in paths)
        res = ssh.run(
            f"tar -chf - -C / {quoted} 2>/dev/null || tar -cf - -C / {quoted}",
            capture_binary=True,
            timeout=180,
            check=False,
        )
        if res.returncode == 0 and isinstance(res.stdout, (bytes, bytearray)) and res.stdout:
            try:
                with tarfile.open(fileobj=io.BytesIO(res.stdout), mode="r:*") as tar:
                    for m in tar.getmembers():
                        if m.isfile():
                            f = tar.extractfile(m)
                            if f is not None:
                                cache[m.name.lstrip("./")] = f.read()
            except tarfile.TarError:
                cache.clear()

    def read_fn(rel_path: str) -> bytes:
        ensure_fetched()
        if rel_path in cache:
            return cache[rel_path]
        return ssh.run(f"cat {shlex.quote('/' + rel_path)}", capture_binary=True).stdout

    return read_fn


def kv_to_component_status(comp: ComponentSpec, firmware: str, kv: dict[str, str]) -> ComponentStatus:
    return ComponentStatus(
        key=comp.key,
        firmware=firmware,
        total=int(kv.get("CHECK_TOTAL", "0") or 0),
        installed=int(kv.get("CHECK_INSTALLED", "0") or 0),
        pending=int(kv.get("CHECK_PENDING", "0") or 0),
        mismatch=int(kv.get("CHECK_MISMATCH", "0") or 0),
        bind_mounts=int(kv.get("CHECK_BIND_MOUNTS", "0") or 0),
        service_enabled=kv.get("CHECK_SERVICE_ENABLED", "unknown"),
        service_active=kv.get("CHECK_SERVICE_ACTIVE", "unknown"),
        root_mount=kv.get("CHECK_ROOT_MOUNT", "unknown"),
        mmc_mount=kv.get("CHECK_MMC_MOUNT", "unknown"),
        device_backup=(kv.get("CHECK_DEVICE_BACKUP") == "present"),
        display=kv.get("CHECK_DISPLAY", ""),
        hardware_id=kv.get("CHECK_HARDWARE_ID", ""),
        raw=kv,
    )


def run_remote_check(
    ssh: SSHClient,
    comp: ComponentSpec,
    targets: list[Target],
    firmware: str,
    observer: ProgressObserver,
) -> ComponentStatus:
    tar_bytes = build_stage_tar(comp.deploy_script, targets, firmware=firmware, include_payload=False)
    upload_stage(ssh, tar_bytes)
    dev_bkp = f"{DEVICE_BACKUPS_ROOT}/{comp.key}/before.tsv"
    try:
        res = ssh.run(
            f"sh {shlex.quote(REMOTE_STAGE + '/deploy.sh')} check --stage {shlex.quote(REMOTE_STAGE)} && "
            f"if [ -f {shlex.quote(dev_bkp)} ]; then echo CHECK_DEVICE_BACKUP=present; "
            f"else echo CHECK_DEVICE_BACKUP=absent; fi"
        )
    finally:
        cleanup_stage(ssh)
    if res.stdout.strip():
        observer.log(res.stdout.rstrip())
    kv = parse_kv(res.stdout)
    status = kv_to_component_status(comp, firmware, kv)
    observer.component_status(status)
    return status


def detect_backup_component(backup_dir: Path) -> ComponentSpec:
    marker = backup_dir / "component"
    if marker.is_file():
        key = marker.read_text(encoding="utf-8").strip()
        if key not in COMPONENTS:
            raise InstallerError(f"Unknown component in backup marker: {key!r}")
        return COMPONENTS[key]
    return COMPONENTS["fullscreen"]


def verify_backup_dir(backup_dir: Path, targets: list[Target], firmware: str = "") -> None:
    before_tsv = backup_dir / "before.tsv"
    backup_tar = backup_dir / "backup.tar"
    if not before_tsv.is_file() or not backup_tar.is_file():
        raise InstallerError(f"Backup directory missing before.tsv or backup.tar: {backup_dir}")

    expected: dict[str, str] = {}
    for line in before_tsv.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        bsha, rel = line.split("\t", 1)
        expected[rel] = bsha

    target_map = {t.path: t for t in targets}
    legacy_carlife_paths = {
        "opt/nac-carlife-fullscreen/" + name for name in (
            "sidebar-runtime.sh", "sidebar-watch.sh", "sidebar.tsv",
            "LWHDScreenUILogicZ5.qml", "LWHDScreenUILogicZ5_DS.qml",
            "RWHDScreenUILogicZ5.qml", "RWHDScreenUILogicZ5_DS.qml",
        )
    }
    wide_paths = {
        "opt/nac-carlife-fullscreen/libnac-carlife-wide.so",
        "etc/systemd/system/oip-pi-carlife.service.d/50-nac-carlife-wide.conf",
        "usr/lib/libCarlifeService.so",
    }
    inventory = set(target_map)
    valid_inventory = set(expected) == inventory
    if wide_paths <= inventory:
        valid_inventory |= set(expected) == inventory - wide_paths
        valid_inventory |= set(expected) == inventory - wide_paths - legacy_carlife_paths
    if not valid_inventory:
        fw_label = firmware or "target"
        raise InstallerError(f"Backup inventory paths do not match {fw_label} targets.")

    with tarfile.open(backup_tar, mode="r") as tar:
        members: dict[str, bytes] = {}
        for m in tar.getmembers():
            if m.isfile():
                rel = m.name.lstrip("./")
                f = tar.extractfile(m)
                if f is None:
                    raise InstallerError(f"Cannot read {m.name} from backup archive")
                members[rel] = f.read()

    for rel, bsha in expected.items():
        if bsha == "absent":
            continue
        if rel not in members or sha(members[rel]) != bsha:
            raise InstallerError(f"Backup file failed SHA-256 check: {rel}")


def pack_backup_dir(backup_dir: Path) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as tar:
        for fname in BACKUP_FILES:
            fpath = backup_dir / fname
            if fpath.is_file():
                add_bytes_to_tar(tar, fname, fpath.read_bytes(), mode=0o644)
    return buf.getvalue()


def save_device_backup(ssh: SSHClient, comp: ComponentSpec, backup_dir: Path) -> str:
    tar_bytes = pack_backup_dir(backup_dir)
    needed_kb = (len(tar_bytes) + 1023) // 1024 + 4096
    dst_dir = f"{DEVICE_BACKUPS_ROOT}/{comp.key}"
    tmp_dir = f"{DEVICE_BACKUPS_ROOT}/.tmp.{comp.key}"
    expected_before = sha((backup_dir / "before.tsv").read_bytes())
    expected_tar = sha((backup_dir / "backup.tar").read_bytes())
    remote_script = (
        f"set -e; "
        f"if ! awk '$1 != \"rootfs\" && $2 == \"/opt\" && $4 ~ /(^|,)rw(,|$)/ {{f=1}} END {{exit !f}}' /proc/mounts; then "
        f"mount -o remount,rw /opt; fi; "
        f"mkdir -p {shlex.quote(DEVICE_BACKUPS_ROOT)}; "
        f"free_kb=$(df -Pk {shlex.quote(DEVICE_BACKUPS_ROOT)} | tail -n 1 | awk '{{print $4}}'); "
        f"if [ \"${{free_kb:-0}}\" -lt {needed_kb} ]; then "
        f"echo \"Insufficient space on /opt: need {needed_kb} KB, have $free_kb KB\" >&2; exit 1; fi; "
        f"rm -rf {shlex.quote(tmp_dir)} && mkdir -p {shlex.quote(tmp_dir)} && "
        f"tar -xf - -C {shlex.quote(tmp_dir)} && "
        f"got_before=$(sha256sum {shlex.quote(tmp_dir + '/before.tsv')} | awk '{{print $1}}'); "
        f"got_tar=$(sha256sum {shlex.quote(tmp_dir + '/backup.tar')} | awk '{{print $1}}'); "
        f"[ \"$got_before\" = {shlex.quote(expected_before)} ] && [ \"$got_tar\" = {shlex.quote(expected_tar)} ] && "
        f"rm -rf {shlex.quote(dst_dir)} && mv -f {shlex.quote(tmp_dir)} {shlex.quote(dst_dir)} && sync"
    )
    ssh.run(remote_script, stdin_bytes=tar_bytes, timeout=180)
    return dst_dir


def resolve_device_restore_jobs(
    ssh: SSHClient,
    component_arg: str | None,
    staging_root: Path,
) -> list[tuple[ComponentSpec, Path]]:
    res = ssh.run(
        f"for d in {shlex.quote(DEVICE_BACKUPS_ROOT)}/*; do "
        f"[ -f \"$d/before.tsv\" ] && [ -f \"$d/backup.tar\" ] && basename \"$d\"; "
        f"done || true"
    )
    available = {line.strip() for line in res.stdout.splitlines() if line.strip()}
    if not available:
        raise InstallerError(f"No on-device backups found under {DEVICE_BACKUPS_ROOT}")

    requested = resolve_components(component_arg or "all")
    if component_arg is None or component_arg == "all":
        chosen = [c for c in requested if c.key in available]
    else:
        missing = [c.key for c in requested if c.key not in available]
        if missing:
            raise InstallerError(
                f"On-device backup missing for {', '.join(missing)} under {DEVICE_BACKUPS_ROOT} "
                f"(available: {', '.join(sorted(available))})."
            )
        chosen = requested

    jobs: list[tuple[ComponentSpec, Path]] = []
    for comp in chosen:
        remote_dir = f"{DEVICE_BACKUPS_ROOT}/{comp.key}"
        out_dir = staging_root / comp.key
        out_dir.mkdir(parents=True, exist_ok=True)
        tar_res = ssh.run(
            f"tar -cf - -C {shlex.quote(remote_dir)} .",
            capture_binary=True,
            timeout=180,
        )
        with tarfile.open(fileobj=io.BytesIO(tar_res.stdout), mode="r:*") as tar:
            tar.extractall(path=out_dir, filter="data")
        jobs.append((comp, out_dir))
    return jobs


def resolve_restore_jobs(backup_root: Path, component_arg: str | None) -> list[tuple[ComponentSpec, Path]]:
    if (backup_root / "before.tsv").is_file():
        comp = COMPONENTS[component_arg] if component_arg in COMPONENTS else detect_backup_component(backup_root)
        if component_arg == "all":
            raise InstallerError(f"{backup_root} is a single-component backup ({comp.key}); omit --component all.")
        return [(comp, backup_root)]

    sub_jobs = [
        (comp, backup_root / comp.key)
        for comp in resolve_components(component_arg or "all")
        if (backup_root / comp.key / "before.tsv").is_file()
    ]
    if sub_jobs:
        return sub_jobs
    raise InstallerError(f"Backup directory missing before.tsv or backup.tar: {backup_root}")


def take_backup(
    ssh: SSHClient,
    comp: ComponentSpec,
    targets: list[Target],
    backup_dir: Path,
    firmware: str,
    observer: ProgressObserver,
    *,
    device_backup: bool = True,
) -> None:
    backup_dir.mkdir(parents=True, exist_ok=True)
    tar_bytes = build_stage_tar(comp.deploy_script, targets, include_payload=False)
    upload_stage(ssh, tar_bytes)
    try:
        res = ssh.run(
            f"sh {shlex.quote(REMOTE_STAGE + '/deploy.sh')} backup --stage {shlex.quote(REMOTE_STAGE)}",
            capture_binary=True,
            timeout=180,
        )
    finally:
        cleanup_stage(ssh)

    with tarfile.open(fileobj=io.BytesIO(res.stdout), mode="r:*") as tar:
        tar.extractall(path=backup_dir, filter="data")

    (backup_dir / "component").write_text(comp.key + "\n", encoding="utf-8")
    verify_backup_dir(backup_dir, targets, firmware=firmware)
    hwid_file = backup_dir / "device-hardware-id"
    hwid = hwid_file.read_text(encoding="utf-8").strip() if hwid_file.is_file() else "unknown"
    observer.log(f"Verified PC stock backup at {backup_dir} ({comp.title}, hardware ID: {hwid})")
    if device_backup:
        dev_path = save_device_backup(ssh, comp, backup_dir)
        observer.log(f"Verified on-device stock backup at {dev_path}")


def trigger_reboot(ssh: SSHClient, observer: ProgressObserver) -> str | None:
    boot_id_res = ssh.run("cat /proc/sys/kernel/random/boot_id", check=False)
    prev_boot_id = boot_id_res.stdout.strip() or None
    observer.log("Rebooting NAC via NSM (/sbin/reboot)...")
    res = ssh.run(
        "sync && DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket /sbin/reboot",
        check=False,
    )
    if res.stdout.strip():
        observer.log(f"  {res.stdout.strip()}")
    ssh.close()
    return prev_boot_id


def _probe_boot_id(host: str, user: str, port: int, password: str | None) -> str | None:
    try:
        with SSHClient(host, user=user, port=port, password=password, connect_timeout=3.0) as ssh:
            res = ssh.run("cat /proc/sys/kernel/random/boot_id", check=False, timeout=5)
            if res.returncode == 0:
                return res.stdout.strip() or None
    except InstallerError:
        return None
    return None


def wait_for_reboot(
    host: str,
    user: str,
    port: int,
    prev_boot_id: str | None,
    observer: ProgressObserver,
    *,
    password: str | None = None,
    timeout_down: int = 60,
    timeout_up: int = 180,
) -> bool:
    observer.log("Waiting for NAC reboot...")
    start = time.time()
    deadline_down = start + timeout_down
    went_down = False
    while time.time() < deadline_down:
        bid = _probe_boot_id(host, user, port, password)
        if bid is None:
            went_down = True
            break
        if prev_boot_id and bid != prev_boot_id:
            break
        observer.progress(65, "等待车机重启下线...")
        time.sleep(2)

    if not went_down:
        bid = _probe_boot_id(host, user, port, password)
        if prev_boot_id and bid == prev_boot_id:
            raise InstallerError(f"NAC ({user}@{host}) did not reboot (boot_id unchanged).")

    time.sleep(5)
    deadline_up = time.time() + timeout_up
    while time.time() < deadline_up:
        elapsed = int(time.time() - start)
        observer.progress(75, f"等待车机重新上线... ({elapsed}s)")
        bid = _probe_boot_id(host, user, port, password)
        if bid is not None:
            if prev_boot_id and bid == prev_boot_id:
                time.sleep(2)
                continue
            observer.log("NAC is back online; waiting 8s for systemd services to settle...")
            observer.progress(88, "车机已上线，等待服务就绪...")
            time.sleep(8)
            return True
        time.sleep(3)

    observer.log("Reboot verification timed out.", level="error")
    return False


def assert_healthy_after_install(
    status: ComponentStatus,
    firmware: str,
    comp: ComponentSpec,
    observer: ProgressObserver,
) -> int:
    kv = status.raw
    checks: list[tuple[str, str]] = [
        ("CHECK_FIRMWARE", f"NAC_SOC_SYS_{firmware}_NAC"),
        ("CHECK_PENDING", "0"),
        ("CHECK_MISMATCH", "0"),
        ("CHECK_BIND_MOUNTS", "0"),
        ("CHECK_ROOT_MOUNT", "ro"),
        ("CHECK_MMC_MOUNT", "ro"),
    ]
    if comp.service is not None:
        checks.extend([("CHECK_SERVICE_ENABLED", "enabled"), ("CHECK_SERVICE_ACTIVE", "active")])
    checks.extend(comp.health_checks)
    ok = True
    for k, expected in checks:
        got = kv.get(k)
        if got != expected:
            observer.log(f"VERIFY FAIL [{comp.key}]: {k}={got!r} (expected {expected!r})", level="error")
            ok = False
    if kv.get("CHECK_INSTALLED") != kv.get("CHECK_TOTAL") or not kv.get("CHECK_TOTAL"):
        observer.log(
            f"VERIFY FAIL [{comp.key}]: installed {kv.get('CHECK_INSTALLED')}/{kv.get('CHECK_TOTAL')}",
            level="error",
        )
        ok = False
    if ok:
        svc_desc = (
            f"{comp.service}={kv.get('CHECK_SERVICE_ENABLED')}/{kv.get('CHECK_SERVICE_ACTIVE')}"
            if comp.service is not None
            else "drop-ins=active"
        )
        observer.log(
            f"VERIFIED HEALTHY [{comp.key}]: {kv.get('CHECK_INSTALLED')}/{kv.get('CHECK_TOTAL')} targets, "
            f"{svc_desc}, mounts={kv.get('CHECK_ROOT_MOUNT')}/{kv.get('CHECK_MMC_MOUNT')}"
        )
        return 0
    return 1


def check_components(
    host: str,
    *,
    component: str = "all",
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    observer: ProgressObserver | None = None,
) -> tuple[str, list[ComponentStatus]]:
    obs = observer or ConsoleObserver()
    ip = parse_ipv4(host)
    selected = resolve_components(component)
    results: list[ComponentStatus] = []
    obs.progress(5, f"连接车机 {ip}...")
    with SSHClient(ip, user=user, port=port, password=password) as ssh:
        firmware = check_firmware(ssh.run("cat /etc/os-release").stdout)
        obs.log(f"Detected firmware: {firmware}")
        selected, skipped = split_components_for_firmware(selected, firmware)
        if skipped:
            names = ", ".join(c.key for c in skipped)
            if not selected:
                raise InstallerError(f"Firmware {firmware} does not support the selected components: {names}")
            obs.log(f"Firmware {firmware} does not support: {names} (skipped)", level="warn")
        total = len(selected)
        for idx, comp in enumerate(selected, 1):
            obs.progress(5 + int(90 * (idx - 1) / total), f"检查 {comp.title}...")
            obs.log(f"--- Checking component: {comp.title} ---")
            targets = comp.load_targets(firmware)
            results.append(run_remote_check(ssh, comp, targets, firmware, obs))
    obs.progress(100, "状态检查完成")
    return firmware, results


def _restart_ram_test_services(
    ssh: SSHClient,
    selected: list[ComponentSpec],
    observer: ProgressObserver,
    *,
    strict: bool,
) -> None:
    """Restart affected NAC systemd services once in strict dependency order after RAM overlays settle."""
    keys = {comp.key for comp in selected}
    touches_carplay = "fullscreen" in keys or "wireless" in keys or "cluster" in keys
    touches_carlife = "carlife" in keys
    cmds: list[str] = []
    stage_desc: list[str] = []

    # Stop projection apps before restarting DIPO/UIFramework so a stale session
    # cannot race with teardown and keep old negotiation parameters.
    if touches_carplay:
        cmds.append("systemctl stop ovip-sys-conn-carplayapplication.service || true")
        stage_desc.append("stop carplayapplication")
    if touches_carlife:
        cmds.append("systemctl stop ovip-sys-conn-carlifeapplication.service || true")
        stage_desc.append("stop carlifeapplication")
    if touches_carplay or touches_carlife:
        cmds.append("sleep 1")

    stages: list[tuple[list[str], int]] = []
    if "themes" in keys:
        stages.append((["ovip-sys-hmi-uifwkmasterprocess.service"], 2))

    core_units: list[str] = []
    if "wireless" in keys:
        core_units.append("mms.service")
    if touches_carplay:
        core_units.append("oip-pi-dipo.service")
    if touches_carlife:
        core_units.append("oip-pi-carlife.service")
    if "camera" in keys:
        core_units.append("ovip-parking-aid.service")
    if core_units:
        stages.append((core_units, 2 if touches_carplay else 1))

    app_units: list[str] = []
    if "fullscreen" in keys or "carlife" in keys:
        app_units.append("ovip-sys-hmi-uifwkappprocess.service")
    if "fullscreen" in keys or "camera" in keys:
        app_units.append("ovip-sys-veh-drive-app.service")
    if app_units:
        stages.append((app_units, 2 if ("fullscreen" in keys or "carlife" in keys) else 1))

    final_units: list[str] = []
    if touches_carplay:
        final_units.append("ovip-sys-conn-carplayapplication.service")
    if touches_carlife:
        final_units.append("ovip-sys-conn-carlifeapplication.service")
    if final_units:
        stages.append((final_units, 0))

    if not stages:
        return

    for units, wait_s in stages:
        joined = " ".join(units)
        stage_desc.append(joined)
        cmds.append(f"systemctl restart {joined}" if strict else f"systemctl restart {joined} || true")
        if wait_s > 0:
            cmds.append(f"sleep {wait_s}")

    observer.log("Restarting affected services in dependency order: " + " -> ".join(stage_desc))
    ssh.run(" && ".join(cmds), timeout=180)


def test_components(
    host: str,
    *,
    component: str = "fullscreen",
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    carlife_mode: str = "fullscreen",
    carplay_resolution: str = "1920x720",
    cluster_calibration: Calibration | None = None,
    observer: ProgressObserver | None = None,
) -> None:
    if carlife_mode not in ("fullscreen", "hd"):
        raise InstallerError(f"Unsupported CarLife mode: {carlife_mode}")
    if carplay_resolution not in CARPLAY_RESOLUTIONS:
        raise InstallerError(f"Unsupported CarPlay resolution: {carplay_resolution}")
    obs = observer or ConsoleObserver()
    ip = parse_ipv4(host)
    selected = resolve_components(component)
    comp_targets: list[tuple[ComponentSpec, list[Target]]] = []
    with SSHClient(ip, user=user, port=port, password=password) as ssh:
        firmware = check_firmware(ssh.run("cat /etc/os-release").stdout)
        obs.log(f"Detected firmware: {firmware}")
        selected, skipped = split_components_for_firmware(selected, firmware)
        if skipped:
            names = ", ".join(c.key for c in skipped)
            if not selected:
                raise InstallerError(f"Firmware {firmware} does not support the selected components: {names}")
            obs.log(f"Firmware {firmware} does not support: {names} (skipped)", level="warn")
        for idx, comp in enumerate(selected, 1):
            obs.progress(int(55 * (idx - 1) / len(selected)), f"准备内存测试 {comp.title}...")
            obs.log(f"--- RAM test: {comp.title} ---")
            targets = comp.load_targets(firmware)
            if comp.key == "fullscreen":
                try:
                    targets = apply_fullscreen_resolution(targets, firmware, carplay_resolution)
                except ValueError as exc:
                    raise InstallerError(str(exc)) from exc
            if comp.key == "cluster" and cluster_calibration is not None:
                targets = cluster_calibration.apply(targets)
            comp_targets.append((comp, targets))
            stage_tar = build_stage_tar(
                comp.deploy_script,
                targets,
                firmware=firmware,
                read_fn=make_batch_remote_reader(ssh, targets),
                include_payload=True,
            )
            upload_stage(ssh, stage_tar)
            try:
                mode_arg = f" --mode {shlex.quote(carlife_mode)}" if comp.key == "carlife" else ""
                res = ssh.run(
                    f"sh {shlex.quote(REMOTE_STAGE + '/deploy.sh')} test --stage {shlex.quote(REMOTE_STAGE)}{mode_arg} --no-restart"
                )
                if res.stdout.strip():
                    obs.log(res.stdout.rstrip())
            finally:
                cleanup_stage(ssh)

        obs.progress(65, "按依赖顺序重启相关服务...")
        _restart_ram_test_services(ssh, selected, obs, strict=True)

        for idx, (comp, targets) in enumerate(comp_targets, 1):
            obs.progress(72 + int(25 * (idx - 1) / len(comp_targets)), f"校验测试状态 {comp.title}...")
            run_remote_check(ssh, comp, targets, firmware, obs)
    obs.progress(100, "内存测试已启动")


def untest_components(
    host: str,
    *,
    component: str = "fullscreen",
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    observer: ProgressObserver | None = None,
) -> None:
    obs = observer or ConsoleObserver()
    ip = parse_ipv4(host)
    selected = resolve_components(component)
    comp_targets: list[tuple[ComponentSpec, list[Target]]] = []
    with SSHClient(ip, user=user, port=port, password=password) as ssh:
        firmware = check_firmware(ssh.run("cat /etc/os-release").stdout)
        selected, skipped = split_components_for_firmware(selected, firmware)
        if skipped:
            names = ", ".join(c.key for c in skipped)
            if not selected:
                raise InstallerError(f"Firmware {firmware} does not support the selected components: {names}")
            obs.log(f"Firmware {firmware} does not support: {names} (skipped)", level="warn")
        for idx, comp in enumerate(reversed(selected), 1):
            obs.progress(int(55 * (idx - 1) / len(selected)), f"卸载内存测试 {comp.title}...")
            obs.log(f"--- Stopping RAM test: {comp.title} ---")
            targets = comp.load_targets(firmware)
            comp_targets.append((comp, targets))
            stage_tar = build_stage_tar(comp.deploy_script, targets, firmware=firmware, include_payload=False)
            upload_stage(ssh, stage_tar)
            try:
                res = ssh.run(
                    f"sh {shlex.quote(REMOTE_STAGE + '/deploy.sh')} untest --stage {shlex.quote(REMOTE_STAGE)} --no-restart"
                )
                if res.stdout.strip():
                    obs.log(res.stdout.rstrip())
            finally:
                cleanup_stage(ssh)

        obs.progress(65, "按依赖顺序恢复原厂服务...")
        _restart_ram_test_services(ssh, selected, obs, strict=False)

        for idx, (comp, targets) in enumerate(reversed(comp_targets), 1):
            obs.progress(72 + int(25 * (idx - 1) / len(comp_targets)), f"校验卸测状态 {comp.title}...")
            run_remote_check(ssh, comp, targets, firmware, obs)
    obs.progress(100, "已卸载内存测试")


def install_components(
    host: str,
    *,
    component: str = "fullscreen",
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    backup_dir: Path | None = None,
    pc_only_backup: bool = False,
    no_reboot: bool = False,
    carlife_mode: str = "fullscreen",
    carplay_resolution: str = "1920x720",
    observer: ProgressObserver | None = None,
) -> int:
    if carlife_mode not in ("fullscreen", "hd"):
        raise InstallerError(f"Unsupported CarLife mode: {carlife_mode}")
    if carplay_resolution not in CARPLAY_RESOLUTIONS:
        raise InstallerError(f"Unsupported CarPlay resolution: {carplay_resolution}")
    obs = observer or ConsoleObserver()
    ip = parse_ipv4(host)
    selected = resolve_components(component)
    comp_targets: list[tuple[ComponentSpec, list[Target]]] = []

    with SSHClient(ip, user=user, port=port, password=password) as ssh:
        firmware = check_firmware(ssh.run("cat /etc/os-release").stdout)
        obs.log(f"Detected firmware: {firmware}")
        selected, skipped = split_components_for_firmware(selected, firmware)
        if skipped:
            names = ", ".join(c.key for c in skipped)
            if not selected:
                raise InstallerError(f"Firmware {firmware} does not support the selected components: {names}")
            obs.log(f"Firmware {firmware} does not support: {names} (skipped)", level="warn")
        ts = datetime.now().strftime("%Y%m%d_%H%M%S")
        base_backup_dir = (
            backup_dir.resolve()
            if backup_dir
            else app_data_root() / "nac-installer-backups" / f"backup_{firmware}_{ip}_{ts}"
        )

        for idx, comp in enumerate(selected, 1):
            base_pct = int(55 * (idx - 1) / len(selected))
            targets = comp.load_targets(firmware)
            if comp.key == "fullscreen":
                try:
                    targets = apply_fullscreen_resolution(targets, firmware, carplay_resolution)
                except ValueError as exc:
                    raise InstallerError(str(exc)) from exc
            comp_targets.append((comp, targets))

            obs.progress(base_pct + 2, f"[{comp.key}] 安装前校验...")
            obs.log(f"=== [{comp.key}] Step 1/4: Pre-install check ({comp.title}) ===")
            st = run_remote_check(ssh, comp, targets, firmware, obs)
            if st.mismatch != 0:
                raise InstallerError(f"[{comp.key}] Mismatched files found on NAC; aborting.")
            if st.bind_mounts != 0:
                raise InstallerError(f"[{comp.key}] Active RAM test mounts found; run untest first.")

            if st.pending == 0 and st.installed == st.total:
                obs.log(f"[{comp.key}] All targets already match patched hashes.")
            else:
                comp_backup = base_backup_dir / comp.key if len(selected) > 1 else base_backup_dir
                obs.progress(base_pct + 12, f"[{comp.key}] 备份原厂文件...")
                obs.log(f"=== [{comp.key}] Step 2/4: Backing up stock files (PC{' + /opt' if not pc_only_backup else ' only'}) ===")
                take_backup(
                    ssh,
                    comp,
                    targets,
                    comp_backup,
                    firmware,
                    obs,
                    device_backup=not pc_only_backup,
                )

                obs.progress(base_pct + 28, f"[{comp.key}] 写入补丁与服务...")
                obs.log(f"=== [{comp.key}] Step 3/4: Materializing patches & installing ===")
                stage_tar = build_stage_tar(
                    comp.deploy_script,
                    targets,
                    firmware=firmware,
                    read_fn=make_batch_remote_reader(ssh, targets),
                    include_payload=True,
                )
                upload_stage(ssh, stage_tar)
                try:
                    mode_arg = f" --mode {shlex.quote(carlife_mode)}" if comp.key == "carlife" else ""
                    res = ssh.run(
                        f"sh {shlex.quote(REMOTE_STAGE + '/deploy.sh')} install --stage {shlex.quote(REMOTE_STAGE)}{mode_arg}",
                        timeout=180,
                    )
                    if res.stdout.strip():
                        obs.log(res.stdout.rstrip())
                finally:
                    cleanup_stage(ssh)

        if no_reboot:
            obs.progress(100, "安装完成（跳过重启）")
            obs.log("Skipping reboot (--no-reboot).")
            return 0

        obs.progress(60, "正在重启车机...")
        obs.log("=== Step 4/4: Rebooting & verifying ===")
        prev_boot_id = trigger_reboot(ssh, obs)

    if not wait_for_reboot(ip, user, port, prev_boot_id, obs, password=password):
        return 3

    rc = 0
    with SSHClient(ip, user=user, port=port, password=password) as ssh_post:
        for comp, targets in comp_targets:
            post_st = run_remote_check(ssh_post, comp, targets, firmware, obs)
            if assert_healthy_after_install(post_st, firmware, comp, obs) != 0:
                rc = 1
    obs.progress(100, "安装与重启校验完成" if rc == 0 else "安装校验存在异常")
    return rc


def _cleanup_device_backups(ssh: SSHClient, comps: list[ComponentSpec]) -> None:
    rm_targets = " ".join(shlex.quote(f"{DEVICE_BACKUPS_ROOT}/{c.key}") for c in comps)
    if rm_targets:
        ssh.run(
            f"rm -rf {rm_targets} && rmdir {shlex.quote(DEVICE_BACKUPS_ROOT)} 2>/dev/null || true",
            check=False,
        )


def _execute_restore_jobs(
    host: str,
    jobs_loader: Callable[[SSHClient], list[tuple[ComponentSpec, Path]]],
    *,
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    no_reboot: bool = False,
    observer: ProgressObserver | None = None,
) -> int:
    obs = observer or ConsoleObserver()
    ip = parse_ipv4(host)
    comp_targets: list[tuple[ComponentSpec, list[Target]]] = []

    with SSHClient(ip, user=user, port=port, password=password) as ssh:
        firmware = check_firmware(ssh.run("cat /etc/os-release").stdout)
        obs.log(f"Detected firmware: {firmware}")
        jobs = jobs_loader(ssh)
        supported_jobs = [job for job in jobs if job[0].supports_firmware(firmware)]
        skipped_keys = [job[0].key for job in jobs if not job[0].supports_firmware(firmware)]
        if skipped_keys:
            obs.log(f"Firmware {firmware} does not support: {', '.join(skipped_keys)} (skipped)", level="warn")
        if not supported_jobs:
            raise InstallerError(f"Firmware {firmware} does not support any selected component for restore.")
        jobs = supported_jobs
        for idx, (comp, comp_backup_dir) in enumerate(jobs, 1):
            obs.progress(int(55 * (idx - 1) / len(jobs)) + 5, f"[{comp.key}] 还原原厂文件...")
            targets = comp.load_targets(firmware)
            comp_targets.append((comp, targets))
            verify_backup_dir(comp_backup_dir, targets, firmware=firmware)
            obs.log(f"=== [{comp.key}] Step 1/3: Restoring stock files ===")
            stage_tar = build_stage_tar(
                comp.deploy_script,
                targets,
                firmware=firmware,
                include_payload=False,
                backup_dir=comp_backup_dir,
            )
            upload_stage(ssh, stage_tar)
            try:
                res = ssh.run(
                    f"sh {shlex.quote(REMOTE_STAGE + '/deploy.sh')} restore "
                    f"--stage {shlex.quote(REMOTE_STAGE)} "
                    f"--backup {shlex.quote(REMOTE_STAGE + '/backup')}",
                    timeout=180,
                )
                if res.stdout.strip():
                    obs.log(res.stdout.rstrip())
            finally:
                cleanup_stage(ssh)

        if no_reboot:
            _cleanup_device_backups(ssh, [c for c, _ in comp_targets])
            obs.progress(100, "还原完成（跳过重启）")
            obs.log("Skipping reboot (--no-reboot).")
            return 0

        obs.progress(60, "正在重启车机...")
        obs.log("=== Step 2/3: Rebooting ===")
        prev_boot_id = trigger_reboot(ssh, obs)

    if not wait_for_reboot(ip, user, port, prev_boot_id, obs, password=password):
        return 3

    obs.log("=== Step 3/3: Post-restore check ===")
    with SSHClient(ip, user=user, port=port, password=password) as ssh_post:
        for comp, targets in comp_targets:
            post_st = run_remote_check(ssh_post, comp, targets, firmware, obs)
            expected_guards = sum(t.guard for t in targets)
            if not (
                post_st.installed == expected_guards
                and post_st.mismatch == 0
                and post_st.root_mount == "ro"
                and post_st.mmc_mount == "ro"
                and post_st.service_enabled != "enabled"
            ):
                raise InstallerError(f"[{comp.key}] Post-restore check did not match clean stock state.")
        _cleanup_device_backups(ssh_post, [c for c, _ in comp_targets])
        obs.progress(100, "还原校验通过")
        obs.log("RESTORE VERIFIED: clean stock state on read-only mounts.")
        return 0


def restore_from_pc(
    backup_root: Path,
    host: str,
    *,
    component: str | None = None,
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    no_reboot: bool = False,
    observer: ProgressObserver | None = None,
) -> int:
    jobs = resolve_restore_jobs(backup_root.resolve(), component)
    return _execute_restore_jobs(
        host,
        lambda _ssh: jobs,
        user=user,
        port=port,
        password=password,
        no_reboot=no_reboot,
        observer=observer,
    )


def restore_from_device(
    host: str,
    *,
    component: str | None = None,
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    no_reboot: bool = False,
    observer: ProgressObserver | None = None,
) -> int:
    with tempfile.TemporaryDirectory(prefix="nac-dev-bkp-") as tmp_dir:
        tmp_path = Path(tmp_dir)
        return _execute_restore_jobs(
            host,
            lambda ssh: resolve_device_restore_jobs(ssh, component, tmp_path),
            user=user,
            port=port,
            password=password,
            no_reboot=no_reboot,
            observer=observer,
        )


def validate_offline(
    stock_root: Path | None = None,
    firmware: str | None = None,
    component: str = "all",
    observer: ProgressObserver | None = None,
) -> int:
    obs = observer or ConsoleObserver()
    selected_comps = resolve_components(component)
    selected_fws = (firmware,) if firmware else FIRMWARES
    sh_bin = find_sh()
    if sh_bin is None:
        raise InstallerError("POSIX sh not found on PATH; cannot check deploy.sh syntax.")

    target_fw = firmware
    if stock_root is not None:
        if not stock_root.is_dir():
            raise InstallerError(f"Stock root directory not found: {stock_root}")
        if target_fw is None:
            os_release = stock_root / "etc/os-release"
            if os_release.is_file():
                target_fw = check_firmware(os_release.read_text(encoding="utf-8"))
            else:
                raise InstallerError("Pass --firmware when --stock-root does not contain etc/os-release.")

    for comp in selected_comps:
        if not comp.deploy_script.is_file():
            raise InstallerError(f"Missing deploy script: {comp.deploy_script}")
        syn = subprocess.run([sh_bin, "-n", str(comp.deploy_script)], capture_output=True, text=True)
        if syn.returncode != 0:
            raise InstallerError(f"{comp.deploy_script} syntax error:\n{syn.stderr}")

        explicit = component != "all"
        supported_fws = [fw for fw in selected_fws if comp.supports_firmware(fw)]
        skipped_fws = [fw for fw in selected_fws if fw not in supported_fws]
        if skipped_fws:
            if explicit and not supported_fws:
                raise InstallerError(f"[{comp.key}] does not support firmware(s): {', '.join(skipped_fws)}.")
            obs.log(
                f"[{comp.key}] Skipped firmware(s): {', '.join(skipped_fws)} (not supported by this component).",
                level="warn",
            )

        for fw in supported_fws:
            targets = comp.load_targets(fw)
            obs.log(f"[{comp.key}] Validated {fw} recipe ({len(targets)} targets) and helpers.")

        if stock_root is not None and target_fw is not None and comp.supports_firmware(target_fw):
            targets = comp.load_targets(target_fw)

            def read_local(rel: str) -> bytes:
                p = stock_root / rel
                if not p.is_file():
                    raise InstallerError(f"Missing stock file: {p}")
                return p.read_bytes()

            payload = build_stage_tar(
                comp.deploy_script,
                targets,
                firmware=target_fw,
                read_fn=read_local,
                include_payload=True,
            )
            obs.log(
                f"[{comp.key}] Verified all generated {target_fw} payload hashes against {stock_root} "
                f"({len(payload):,} bytes stage tar)."
            )

    if stock_root is None:
        obs.log(f"Validated deploy.sh syntax and recipes for components: {', '.join(c.key for c in selected_comps)}.")
    return 0


_CLUSTER_CFG_PATH = "/opt/nac-cluster-map/config"
_CLUSTER_CFG_BAK = "/opt/nac-cluster-map/config.bak"


def _ensure_cluster_installed_ready(ssh: SSHClient, obs: ProgressObserver) -> str:
    """Verify cluster component is persistently installed and no RAM test overlay is active."""
    firmware = check_firmware(ssh.run("cat /etc/os-release").stdout)
    obs.log(f"Detected firmware: {firmware}")
    comp = COMPONENTS["cluster"]
    if not comp.supports_firmware(firmware):
        raise InstallerError(f"Firmware {firmware} does not support cluster component.")

    probe = ssh.run(
        "test -f /opt/nac-cluster-map/config && test -x /opt/nac-cluster-map/cluster-run.sh && echo INSTALLED=1 || echo INSTALLED=0; "
        "if mount | grep -q '/opt/nac-cluster-map' || test -d /tmp/nac-cluster-map-test; then echo RAM_TEST=1; else echo RAM_TEST=0; fi"
    )
    kv = parse_kv(probe.stdout)
    if kv.get("INSTALLED") != "1":
        raise InstallerError("车机尚未持久化安装仪表投屏 (06)，请先在「1. NAC 车机功能增强」安装，或使用「应用到 RAM」。")
    if kv.get("RAM_TEST") == "1":
        raise InstallerError("检测到当前正在运行仪表 RAM 测试，请先点击「卸载 RAM 测试」后再操作已安装配置。")
    return firmware


def _write_cluster_config_on_opt(ssh: SSHClient, content: str, *, create_bak: bool) -> None:
    """Write /opt/nac-cluster-map/config atomically, preserving /opt mount mode and optional .bak."""
    tmp_path = f"{_CLUSTER_CFG_PATH}.tmp"
    bak_cmd = (
        f"if [ ! -f {shlex.quote(_CLUSTER_CFG_BAK)} ]; then "
        f"cp -p {shlex.quote(_CLUSTER_CFG_PATH)} {shlex.quote(_CLUSTER_CFG_BAK)}; fi && "
        if create_bak
        else ""
    )
    ssh.run(
        "OPT_WAS_RO=0; "
        "if grep -q ' /opt ' /proc/mounts && awk '$2==\"/opt\"{print $4}' /proc/mounts | grep -qE '(^|,)ro(,|$)'; then "
        "OPT_WAS_RO=1; mount -o remount,rw /opt; fi; "
        f"{bak_cmd}"
        f"cat > {shlex.quote(tmp_path)} && chmod 644 {shlex.quote(tmp_path)} && "
        f"mv -f {shlex.quote(tmp_path)} {shlex.quote(_CLUSTER_CFG_PATH)} && sync; "
        "RC=$?; "
        "if [ \"$OPT_WAS_RO\" = 1 ]; then mount -o remount,ro /opt || true; fi; "
        "exit $RC",
        stdin_bytes=content.encode("utf-8"),
    )


def _restart_installed_cluster_services(ssh: SSHClient, obs: ProgressObserver) -> None:
    """Restart installed cluster & CarPlay services in dependency order so config takes effect."""
    obs.log("Restarting installed cluster services: stop carplayapplication -> nac-cluster-cpdec/map & oip-pi-dipo -> carplayapplication")
    ssh.run(
        "systemctl stop ovip-sys-conn-carplayapplication.service || true && "
        "sleep 1 && "
        "systemctl restart nac-cluster-cpdec.service nac-cluster-map.service oip-pi-dipo.service && "
        "sleep 2 && "
        "systemctl restart ovip-sys-conn-carplayapplication.service",
        timeout=180,
    )


def apply_cluster_config_to_device(
    host: str,
    *,
    cluster_calibration: Calibration,
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    observer: ProgressObserver | None = None,
) -> None:
    """Persist calibrated cluster config to an already-installed NAC head unit and restart services."""
    obs = observer or ConsoleObserver()
    ip = parse_ipv4(host)
    with SSHClient(ip, user=user, port=port, password=password) as ssh:
        obs.progress(15, "检查车机仪表安装状态...")
        _ensure_cluster_installed_ready(ssh, obs)
        obs.progress(35, "读取车机现有配置...")
        current_text = ssh.run(f"cat {shlex.quote(_CLUSTER_CFG_PATH)}").stdout
        new_text = cluster_calibration.render(current_text)
        obs.progress(55, "备份原配置并写入 /opt/nac-cluster-map/config...")
        _write_cluster_config_on_opt(ssh, new_text, create_bak=True)
        obs.log("Updated /opt/nac-cluster-map/config (original backed up at /opt/nac-cluster-map/config.bak).")
        obs.progress(75, "重启仪表与 CarPlay 服务...")
        _restart_installed_cluster_services(ssh, obs)
    obs.progress(100, "已应用到车机（持久化生效）")


def restore_cluster_config_on_device(
    host: str,
    *,
    default_config_text: str | None = None,
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    observer: ProgressObserver | None = None,
) -> str:
    """Restore /opt/nac-cluster-map/config from config.bak (or bundled default) and restart services."""
    obs = observer or ConsoleObserver()
    ip = parse_ipv4(host)
    with SSHClient(ip, user=user, port=port, password=password) as ssh:
        obs.progress(15, "检查车机仪表安装状态...")
        _ensure_cluster_installed_ready(ssh, obs)
        obs.progress(40, "读取恢复目标配置...")
        has_bak = ssh.run(f"test -f {shlex.quote(_CLUSTER_CFG_BAK)} && echo 1 || echo 0").stdout.strip() == "1"
        if has_bak:
            restored_text = ssh.run(f"cat {shlex.quote(_CLUSTER_CFG_BAK)}").stdout
            obs.log("Restoring /opt/nac-cluster-map/config from /opt/nac-cluster-map/config.bak...")
        else:
            if default_config_text is None:
                from components.cluster_map.calibration import CONFIG as DEFAULT_CONFIG

                default_config_text = DEFAULT_CONFIG.read_text(encoding="utf-8")
            restored_text = default_config_text
            obs.log("No config.bak on device; restoring /opt/nac-cluster-map/config to toolkit default...", level="warn")
        obs.progress(60, "还原 /opt/nac-cluster-map/config...")
        _write_cluster_config_on_opt(ssh, restored_text, create_bak=False)
        obs.progress(80, "重启仪表与 CarPlay 服务...")
        _restart_installed_cluster_services(ssh, obs)
    obs.progress(100, "车机仪表配置已还原")
    return restored_text
