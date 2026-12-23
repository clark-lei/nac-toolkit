"""Read-only stock firmware file extractor for adapting new NAC CN Wave 4 versions."""

from __future__ import annotations

import hashlib
import io
import json
import re
import shlex
import tarfile
import zipfile
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from components.recipe import FIRMWARES
from core.models import (
    COMPONENTS,
    ConsoleObserver,
    InstallerError,
    ProgressObserver,
    app_data_root,
)
from core.scanner import parse_ipv4
from core.ssh_client import SSHClient

EXTRA_CHECK_PATHS = (
    "opt/nac-carplay-fullscreen/sidebar-state.awk",
    "media/datastore/ui/HMIResources/Universes/Pixel_hd/assets/images/ambiance_1/FOND_trame_whd.png",
)


@dataclass(frozen=True)
class ExtractResult:
    """Summary of a completed stock extraction run."""

    version_id: str
    out_dir: Path
    zip_path: Path
    extracted_count: int
    missing_count: int
    present_helpers: tuple[str, ...]


def collect_target_paths() -> tuple[list[str], list[str]]:
    """Collect unique stock (guard/patch) paths and helper paths from all component recipes."""
    stock_paths: list[str] = []
    helper_paths: list[str] = []
    for comp in COMPONENTS.values():
        for fw in comp.supported_firmwares:
            if fw not in FIRMWARES:
                continue
            for t in comp.load_targets(fw):
                if t.is_helper:
                    if t.path not in helper_paths:
                        helper_paths.append(t.path)
                elif t.path not in stock_paths:
                    stock_paths.append(t.path)
    return stock_paths, helper_paths


def _device_path(rel: str) -> str:
    return f"/mnt/mmc_ovip/{rel}" if rel.startswith("media/datastore/") else f"/{rel}"


def extract_stock_from_device(
    host: str,
    *,
    output_root: Path | None = None,
    user: str = "root",
    port: int = 22,
    password: str | None = None,
    observer: ProgressObserver | None = None,
) -> ExtractResult:
    """Pull stock target files read-only over SSH, generate manifest.json, and zip."""
    obs = observer or ConsoleObserver()
    ip = parse_ipv4(host)
    stock_paths, helper_paths = collect_target_paths()
    base_dir = (output_root or (app_data_root() / "nac-stock-exports")).resolve()
    base_dir.mkdir(parents=True, exist_ok=True)

    with SSHClient(ip, user=user, port=port, password=password) as ssh:
        obs.progress(10, "读取车机系统与环境信息...")
        os_rel = ssh.run("cat /etc/os-release 2>/dev/null || true", check=False).stdout
        m = re.search(r'^VERSION_ID=["\']?([^"\'\n]+)["\']?', os_rel, re.M)
        version_id = m.group(1) if m else "unknown"
        obs.log(f"检测到车机固件版本：{version_id}")

        env_out = ssh.run(
            "echo '=== uname ==='; uname -a; "
            "echo '=== fb0 ==='; cat /sys/class/graphics/fb0/mode 2>/dev/null || true; "
            "echo '=== mount ==='; mount | grep -E ' / | /opt |mmc_ovip' || true",
            check=False,
        ).stdout

        obs.progress(30, f"打包提取 {len(stock_paths)} 个原厂目标文件（只读）...")
        dev_to_rel = {_device_path(p).lstrip("/"): p for p in stock_paths}
        abs_list = " ".join(shlex.quote(_device_path(p)) for p in stock_paths)
        tar_res = ssh.run(
            f"EXIST=''; for f in {abs_list}; do [ -e \"$f\" ] && EXIST=\"$EXIST $f\"; done; "
            "if [ -n \"$EXIST\" ]; then tar -cf - $EXIST 2>/dev/null; fi",
            capture_binary=True,
            timeout=180,
            check=False,
        )

        safe_ver = re.sub(r"[^A-Za-z0-9._-]", "_", version_id)
        ts = datetime.now().strftime("%Y%m%d_%H%M%S")
        out_dir = base_dir / f"nac-stock-{safe_ver}-{ts}"
        out_dir.mkdir(parents=True, exist_ok=True)

        extracted: dict[str, dict[str, object]] = {}
        raw_tar = tar_res.stdout if isinstance(tar_res.stdout, (bytes, bytearray)) else b""
        if raw_tar:
            with tarfile.open(fileobj=io.BytesIO(raw_tar), mode="r:*") as tf:
                for member in tf.getmembers():
                    if not member.isfile():
                        continue
                    rel = dev_to_rel.get(member.name.lstrip("./"))
                    if rel is None:
                        continue
                    data = tf.extractfile(member).read()
                    dest = out_dir / rel
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    dest.write_bytes(data)
                    extracted[rel] = {
                        "sha256": hashlib.sha256(data).hexdigest(),
                        "size": len(data),
                    }
        missing = [p for p in stock_paths if p not in extracted]
        obs.log(f"原厂文件提取完成：成功 {len(extracted)} 个，缺失 {len(missing)} 个。")

        obs.progress(70, "检查车机是否残留第三方修改...")
        check_paths = [*helper_paths, *EXTRA_CHECK_PATHS]
        chk_args = " ".join(shlex.quote(_device_path(p)) for p in check_paths)
        chk_out = ssh.run(
            f"for f in {chk_args}; do if [ -e \"$f\" ]; then echo \"PRESENT $f\"; else echo \"ABSENT $f\"; fi; done",
            check=False,
        ).stdout
        helper_status: dict[str, str] = {}
        for line in chk_out.splitlines():
            parts = line.split(" ", 1)
            if len(parts) == 2 and parts[0] in ("PRESENT", "ABSENT"):
                helper_status[parts[1]] = parts[0]
        present = tuple(p for p, s in helper_status.items() if s == "PRESENT")
        if present:
            obs.log(f"提示：检测到 {len(present)} 个辅助路径已存在（非纯原厂状态）。", level="warn")

        obs.progress(85, "生成 manifest.json 并打包 ZIP...")
        manifest = {
            "tool": "nac-toolkit-stock-extractor",
            "created_at": datetime.now().isoformat(timespec="seconds"),
            "host": ip,
            "version_id": version_id,
            "os_release": os_rel,
            "env": env_out,
            "files": extracted,
            "missing": missing,
            "helper_paths": helper_status,
        }
        (out_dir / "manifest.json").write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False),
            encoding="utf-8",
        )

        zip_path = out_dir.with_suffix(".zip")
        with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as zf:
            for p in sorted(out_dir.rglob("*")):
                if p.is_file():
                    zf.write(p, p.relative_to(out_dir.parent))
        obs.log(f"已打包导出：{zip_path}")

    if not extracted:
        raise InstallerError("未从车机提取到任何文件，请检查 SSH 连接与权限。")
    obs.progress(100, "固件原厂文件提取完成")
    return ExtractResult(
        version_id=version_id,
        out_dir=out_dir,
        zip_path=zip_path,
        extracted_count=len(extracted),
        missing_count=len(missing),
        present_helpers=present,
    )
