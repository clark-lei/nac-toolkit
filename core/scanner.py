"""Cross-platform (Windows / macOS / Linux) LAN & ARP scanner for PSA NAC head units."""

from __future__ import annotations

import concurrent.futures
import ipaddress
import locale
import logging
import re
import shutil
import socket
import subprocess
import sys
import threading

from components.recipe import FIRMWARES
from core.models import (
    CancelledError,
    ConsoleObserver,
    InstallerError,
    NacCandidate,
    ProgressObserver,
    observer_is_cancelled,
)
from core.ssh_client import SSHClient

NAC_MAC_OUIS = {
    "00:54:af": "Continental Automotive (NAC)",
}


def parse_ipv4(raw: str) -> str:
    try:
        return str(ipaddress.IPv4Address(raw.strip()))
    except ipaddress.AddressValueError as exc:
        raise InstallerError(f"Invalid IPv4 address: {raw!r}") from exc


def normalize_mac(raw: str) -> str | None:
    cleaned = raw.strip().lower().replace("-", ":")
    parts = cleaned.split(":")
    if len(parts) != 6:
        return None
    try:
        octets = [int(p, 16) for p in parts]
    except ValueError:
        return None
    if any(not (0 <= o <= 255) for o in octets):
        return None
    return ":".join(f"{o:02x}" for o in octets)


def _decode_console_bytes(raw: bytes | None) -> str:
    """Decode subprocess stdout/stderr across UTF-8 and Windows GBK/CP936 locales."""
    if not raw:
        return ""
    preferred = locale.getpreferredencoding(False)
    for enc in ("utf-8", preferred, "gbk", "cp936"):
        if not enc:
            continue
        try:
            return raw.decode(enc)
        except (LookupError, UnicodeDecodeError):
            continue
    return raw.decode("utf-8", errors="replace")


def _run_captured(cmd: list[str], *, timeout: float | None = None) -> tuple[int, str, str]:
    res = subprocess.run(cmd, capture_output=True, text=False, timeout=timeout)
    return res.returncode, _decode_console_bytes(res.stdout), _decode_console_bytes(res.stderr)


def read_arp_table() -> dict[str, str]:
    entries: dict[str, str] = {}
    for cmd in (["arp", "-an"], ["arp", "-a"]):
        try:
            rc, out, _ = _run_captured(cmd, timeout=5)
        except (OSError, subprocess.SubprocessError):
            continue
        if rc != 0 and not out:
            continue
        for line in out.splitlines():
            m = re.search(
                r"(\d{1,3}(?:\.\d{1,3}){3})\D+([0-9a-fA-F]{1,2}(?:[:-][0-9a-fA-F]{1,2}){5})",
                line,
            )
            if m:
                mac = normalize_mac(m.group(2))
                if mac and mac != "ff:ff:ff:ff:ff:ff":
                    entries[m.group(1)] = mac
        if entries:
            break
    return entries


def _is_scannable_ipv4(ip: ipaddress.IPv4Address) -> bool:
    if ip.is_loopback or ip.is_link_local or ip.is_multicast:
        return False
    if ip in ipaddress.IPv4Network("198.18.0.0/15"):
        return False
    return ip.is_private


def _clamp_to_slash24(ip: ipaddress.IPv4Address, net: ipaddress.IPv4Network) -> ipaddress.IPv4Network:
    if net.prefixlen < 24:
        return ipaddress.IPv4Network(f"{ip}/24", strict=False)
    return net


def detect_local_subnets() -> list[ipaddress.IPv4Network]:
    nets: dict[str, ipaddress.IPv4Network] = {}

    def add_candidate(ip_str: str, mask_or_prefix: str) -> None:
        try:
            ip = ipaddress.IPv4Address(ip_str)
            if not _is_scannable_ipv4(ip):
                return
            if mask_or_prefix.startswith("0x"):
                mask_int = int(mask_or_prefix, 16)
                mask_str = str(ipaddress.IPv4Address(mask_int))
                net = ipaddress.IPv4Network(f"{ip_str}/{mask_str}", strict=False)
            else:
                net = ipaddress.IPv4Network(f"{ip_str}/{mask_or_prefix}", strict=False)
            net = _clamp_to_slash24(ip, net)
            nets[str(net)] = net
        except ValueError:
            return

    if sys.platform == "win32":
        try:
            _, out, _ = _run_captured(["ipconfig"], timeout=5)
        except (OSError, subprocess.SubprocessError):
            out = ""
        cur_ip: str | None = None
        for line in out.splitlines():
            ip_m = re.search(r"IPv4[^:]*:\s*(\d{1,3}(?:\.\d{1,3}){3})", line)
            if ip_m:
                cur_ip = ip_m.group(1)
            mask_m = re.search(r"(?:Subnet Mask|子网掩码)[^:]*:\s*(\d{1,3}(?:\.\d{1,3}){3})", line)
            if mask_m and cur_ip:
                add_candidate(cur_ip, mask_m.group(1))
                cur_ip = None
    else:
        ip_cmd = shutil.which("ip")
        if ip_cmd:
            try:
                _, out, _ = _run_captured([ip_cmd, "-o", "-4", "addr", "show"], timeout=5)
            except (OSError, subprocess.SubprocessError):
                out = ""
            for line in out.splitlines():
                m = re.search(r"inet\s+(\d{1,3}(?:\.\d{1,3}){3})/(\d+)", line)
                if m:
                    add_candidate(m.group(1), m.group(2))
        if not nets:
            ifconfig_cmd = shutil.which("ifconfig") or "/sbin/ifconfig"
            try:
                _, out, _ = _run_captured([ifconfig_cmd], timeout=5)
            except (OSError, subprocess.SubprocessError):
                out = ""
            for line in out.splitlines():
                m = re.search(
                    r"inet\s+(\d{1,3}(?:\.\d{1,3}){3})\s+netmask\s+(0x[0-9a-fA-F]+|\d{1,3}(?:\.\d{1,3}){3})",
                    line,
                )
                if m:
                    add_candidate(m.group(1), m.group(2))

    return list(nets.values())


def probe_ssh_port(
    ip: str,
    port: int = 22,
    timeout: float = 0.45,
    cancel_event: threading.Event | None = None,
) -> tuple[str, str] | None:
    if cancel_event is not None and cancel_event.is_set():
        return None
    try:
        with socket.create_connection((ip, port), timeout=timeout) as sock:
            sock.settimeout(timeout)
            try:
                banner = sock.recv(128).decode("utf-8", errors="replace").strip()
            except OSError:
                banner = ""
            # Only treat real SSH daemons (sending "SSH-...") as SSH candidates;
            # corporate firewalls/proxies often accept TCP 22 without an SSH banner.
            if not banner.startswith("SSH-"):
                return None
            return ip, banner
    except OSError:
        return None


def probe_nac_identity(
    ip: str,
    user: str = "root",
    port: int = 22,
    password: str | None = None,
) -> dict[str, str] | None:
    try:
        with SSHClient(
            ip,
            user=user,
            port=port,
            password=password,
            connect_timeout=2.0,
            allow_agent=False,
        ) as ssh:
            res = ssh.run(
                "cat /etc/os-release; echo '---FB0---'; "
                "cat /sys/class/graphics/fb0/mode 2>/dev/null || "
                "head -n 1 /sys/class/graphics/fb0/modes 2>/dev/null",
                timeout=4,
            )
    except InstallerError:
        return None
    os_rel, _, fb0 = res.stdout.partition("---FB0---")
    version_id = ""
    for line in os_rel.splitlines():
        if line.startswith("VERSION_ID="):
            version_id = line.removeprefix("VERSION_ID=").strip().strip('"').strip("'")
            break
    return {"version_id": version_id, "fb_mode": fb0.strip()}


def scan_nac_devices(
    *,
    port: int = 22,
    user: str = "root",
    password: str | None = None,
    subnet: str | None = None,
    observer: ProgressObserver | None = None,
    cancel_event: threading.Event | None = None,
) -> list[NacCandidate]:
    obs = observer or ConsoleObserver()

    def is_cancelled() -> bool:
        return (cancel_event is not None and cancel_event.is_set()) or observer_is_cancelled(obs)

    def check_cancel() -> None:
        if is_cancelled():
            raise CancelledError("局域网扫描已取消")

    check_cancel()
    arp_before = read_arp_table()
    check_cancel()
    if subnet:
        try:
            net = ipaddress.IPv4Network(subnet, strict=False)
        except ValueError as exc:
            raise InstallerError(f"Invalid subnet: {subnet!r}") from exc
        if net.num_addresses > 1024:
            raise InstallerError(f"Subnet too large to scan safely ({net.num_addresses} hosts); pass a /24.")
        networks = [net]
    else:
        networks = detect_local_subnets()

    scan_ips: dict[str, None] = {}
    for net in networks:
        for host in net.hosts():
            scan_ips[str(host)] = None
    for arp_ip in arp_before:
        try:
            if _is_scannable_ipv4(ipaddress.IPv4Address(arp_ip)):
                scan_ips[arp_ip] = None
        except ValueError:
            pass

    if not scan_ips:
        obs.log("No active local IPv4 subnets detected. Connect to NAC Wi-Fi/hotspot or specify a /24 subnet.")
        return []

    net_desc = ", ".join(str(n) for n in networks) if networks else "ARP cache"
    obs.log(f"Scanning {len(scan_ips)} host(s) for SSH port {port} on: {net_desc} ...")
    obs.progress(10, "扫描局域网主机...")

    open_ssh: dict[str, str] = {}
    total_hosts = len(scan_ips)
    done_hosts = 0
    pool = concurrent.futures.ThreadPoolExecutor(max_workers=64)
    try:
        futures = [pool.submit(probe_ssh_port, ip, port, 0.45, cancel_event) for ip in scan_ips]
        for fut in concurrent.futures.as_completed(futures):
            if is_cancelled():
                pool.shutdown(wait=False, cancel_futures=True)
                raise CancelledError("局域网扫描已取消")
            done_hosts += 1
            if done_hosts % 16 == 0 or done_hosts == total_hosts:
                obs.progress(10 + int(65 * done_hosts / total_hosts), f"扫描端口 ({done_hosts}/{total_hosts})")
            res = fut.result()
            if res is not None:
                ip, banner = res
                open_ssh[ip] = banner
    finally:
        pool.shutdown(wait=not is_cancelled(), cancel_futures=True)

    check_cancel()
    arp_after = read_arp_table()
    all_candidate_ips = list(open_ssh)
    for ip, mac in arp_after.items():
        if mac[:8] in NAC_MAC_OUIS and ip not in open_ssh:
            all_candidate_ips.append(ip)

    infos: dict[str, dict[str, str] | None] = {}
    ssh_targets = [ip for ip in all_candidate_ips if ip in open_ssh]
    if ssh_targets:
        obs.log(f"Found {len(ssh_targets)} SSH host(s); probing NAC firmware identity...")
        obs.progress(76, f"验证车机身份 (0/{len(ssh_targets)})")
        paramiko_logger = logging.getLogger("paramiko.transport")
        prev_level = paramiko_logger.level
        paramiko_logger.setLevel(logging.CRITICAL)
        probe_pool = concurrent.futures.ThreadPoolExecutor(max_workers=min(12, len(ssh_targets)))
        try:
            future_map = {
                probe_pool.submit(probe_nac_identity, ip, user, port, password): ip
                for ip in ssh_targets
            }
            done_probes = 0
            for fut in concurrent.futures.as_completed(future_map):
                if is_cancelled():
                    probe_pool.shutdown(wait=False, cancel_futures=True)
                    raise CancelledError("局域网扫描已取消")
                ip = future_map[fut]
                try:
                    infos[ip] = fut.result()
                except Exception:
                    infos[ip] = None
                done_probes += 1
                obs.progress(
                    76 + int(22 * done_probes / len(ssh_targets)),
                    f"验证车机身份 ({done_probes}/{len(ssh_targets)})",
                )
        finally:
            paramiko_logger.setLevel(prev_level)
            probe_pool.shutdown(wait=not is_cancelled(), cancel_futures=True)

    candidates: list[NacCandidate] = []
    for ip in all_candidate_ips:
        mac = arp_after.get(ip, "unknown")
        oui = mac[:8] if mac != "unknown" else ""
        vendor = NAC_MAC_OUIS.get(oui, "")
        banner = open_ssh.get(ip, "")
        is_open = ip in open_ssh
        info = infos.get(ip) if is_open else None
        version_id = info["version_id"] if info else ""
        supported = ""
        for fw in FIRMWARES:
            if f"NAC_SOC_SYS_{fw}_NAC" in version_id:
                supported = fw
                break
        candidates.append(
            NacCandidate(
                ip=ip,
                mac=mac,
                vendor=vendor,
                ssh_open=is_open,
                banner=banner,
                version_id=version_id,
                supported_firmware=supported,
                fb_mode=info["fb_mode"] if info else "",
            )
        )

    candidates.sort(
        key=lambda item: (
            0 if item.supported_firmware else 1,
            0 if item.vendor else 1,
            0 if item.version_id else 1,
            0 if item.ssh_open else 1,
            ipaddress.IPv4Address(item.ip),
        )
    )

    obs.progress(100, "扫描完成")
    if not candidates:
        obs.log("No SSH devices or Continental NAC MAC addresses found.")
        return []

    obs.log(f"Found {len(candidates)} candidate(s):")
    for idx, c in enumerate(candidates, 1):
        tags = []
        if c.vendor:
            tags.append(c.vendor)
        tags.append(f"SSH:{port} {'open' if c.ssh_open else 'closed'}")
        if c.version_id:
            tags.append(f"fw={c.version_id}")
        if c.supported_firmware:
            tags.append(f"SUPPORTED:{c.supported_firmware}")
        if c.fb_mode:
            tags.append(f"fb={c.fb_mode}")
        obs.log(f"  [{idx}] {c.ip:<15} MAC={c.mac:<17} ({', '.join(tags)})")
    return candidates
