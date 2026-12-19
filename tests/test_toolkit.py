"""Offline unit tests for NAC CN Wave 4 enhancement components, ESP32-S3 flasher, and PySide6 GUI."""

from __future__ import annotations

import importlib.util
import io
import os
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

import main
from components.recipe import FIRMWARES, ProfileError
from core import engine, esp32_flasher, models, scanner


class ToolkitTests(unittest.TestCase):
    def test_load_all_firmware_targets_and_helpers(self) -> None:
        self.assertEqual(FIRMWARES, ("41.02.65.40", "41.02.65.42", "41.03.05.22"))
        expected = {
            "fullscreen": (9, 1, 2),
            "wireless": (10, 3, 7),
            "carlife": (7, 2, 3),
            "speed": (7, 1, 5),
            "debloat": (8, 4, 4),
            "camera": (13, 6, 7),
            "themes": (9, 2, 7),
            "cluster": (10, 2, 8),
        }
        for fw in FIRMWARES:
            for key, (total, guards, helpers) in expected.items():
                if fw not in models.COMPONENTS[key].supported_firmwares:
                    continue
                with self.subTest(component=key, firmware=fw):
                    targets = models.COMPONENTS[key].load_targets(fw)
                    self.assertEqual(len(targets), total)
                    self.assertEqual(sum(t.guard for t in targets), guards)
                    self.assertEqual(sum(t.is_helper for t in targets), helpers)

    def test_firmware_support_matrix(self) -> None:
        self.assertEqual(models.COMPONENTS["fullscreen"].supported_firmwares, FIRMWARES)
        self.assertEqual(models.COMPONENTS["speed"].supported_firmwares, FIRMWARES)
        self.assertEqual(models.COMPONENTS["debloat"].supported_firmwares, FIRMWARES)
        for key in ("wireless", "carlife", "camera", "themes", "cluster"):
            spec = models.COMPONENTS[key]
            self.assertEqual(spec.supported_firmwares, ("41.02.65.42", "41.03.05.22"))
            self.assertFalse(spec.supports_firmware("41.02.65.40"))
            self.assertTrue(spec.supports_firmware("41.03.05.22"))

    def test_41_02_65_40_fullscreen_recipe(self) -> None:
        targets = models.COMPONENTS["fullscreen"].load_targets("41.02.65.40")
        self.assertEqual(len(targets), 9)
        self.assertEqual(sum(t.guard for t in targets), 1)
        self.assertEqual(sum(t.is_helper for t in targets), 2)
        by_path = {t.path: t for t in targets}
        lib_al = by_path["usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0"]
        self.assertEqual(lib_al.before, "dead66505aa70e6335c747534e4ca3f5fc2fa8dd97e917b85661f9485ac152e7")
        self.assertEqual(lib_al.after, "a35d71c3505d245ed9e36f9caeeb8a7def7863ab6d20da62232dfab674272db1")
        lib_hmi = by_path["usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0"]
        self.assertEqual(lib_hmi.before, "29b94a7a8f1179224c24cce296f5d1fa0bc0aaf94c4996bdb8356d7cbd492138")
        self.assertEqual(lib_hmi.after, "05a1c66088813edf9623ae43e3db5832c18b4fc2a08527e1481743381314fb24")

    def test_41_02_65_40_speed_and_debloat_match_42(self) -> None:
        for key in ("speed", "debloat"):
            directory = models.COMPONENTS[key].directory
            fw40 = (directory / "41.02.65.40.json").read_bytes()
            fw42 = (directory / "41.03.05.22.json").read_bytes()
            self.assertEqual(fw40, fw42, msg=f"{key}: 41.02.65.40 recipe must match 41.03.05.22")

    def test_deploy_and_helper_scripts_syntax_and_lf(self) -> None:
        sh_bin = engine.find_sh()
        self.assertIsNotNone(sh_bin, "POSIX sh binary must be available for syntax checks")
        shell_scripts = [
            models.COMPONENTS["fullscreen"].deploy_script,
            models.COMPONENTS["fullscreen"].directory / "helpers" / "projection-watch.sh",
            models.COMPONENTS["wireless"].deploy_script,
            models.COMPONENTS["wireless"].directory / "helpers" / "wireless-cp-run.sh",
            models.COMPONENTS["carlife"].deploy_script,
            models.COMPONENTS["carlife"].directory / "helpers" / "carlife-boot.sh",
            models.COMPONENTS["speed"].deploy_script,
            models.COMPONENTS["speed"].directory / "helpers" / "touchd-run.sh",
            models.COMPONENTS["debloat"].deploy_script,
            models.COMPONENTS["camera"].deploy_script,
            models.COMPONENTS["camera"].directory / "helpers" / "camera-boot.sh",
            models.COMPONENTS["themes"].deploy_script,
            models.COMPONENTS["themes"].directory / "helpers" / "apply.sh",
            models.COMPONENTS["themes"].directory / "helpers" / "confirm.sh",
            models.COMPONENTS["cluster"].deploy_script,
            models.COMPONENTS["cluster"].directory / "helpers" / "cluster-run.sh",
        ]
        for script in shell_scripts:
            with self.subTest(script=str(script)):
                self.assertNotIn(b"\r\n", script.read_bytes(), msg=f"CRLF found in {script}")
                res = subprocess.run([sh_bin, "-n", str(script)], capture_output=True, text=True)
                self.assertEqual(res.returncode, 0, msg=res.stderr)

    def test_check_firmware_and_mac_normalization(self) -> None:
        for fw in FIRMWARES:
            for quote in ('"', "'", ""):
                self.assertEqual(engine.check_firmware(f"VERSION_ID={quote}NAC_SOC_SYS_{fw}_NAC{quote}\n"), fw)
        for bad in (
            'VERSION_ID="NAC_SOC_SYS_44.07.33.32_NAC"',
            'VERSION_ID="NAC_SOC_SYS_41.02.65.42_RCC"',
        ):
            with self.assertRaises(models.InstallerError):
                engine.check_firmware(bad)

        self.assertEqual(scanner.normalize_mac("0:54:af:c3:de:6f"), "00:54:af:c3:de:6f")
        self.assertEqual(scanner.normalize_mac("00-54-AF-C3-DE-6F"), "00:54:af:c3:de:6f")
        self.assertIsNone(scanner.normalize_mac("invalid"))

    def test_dual_device_backup_pack_and_restore_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            bdir = Path(tmp) / "pc_bkp"
            bdir.mkdir()
            (bdir / "before.tsv").write_text("absent\tetc/dummy\n", encoding="utf-8")
            (bdir / "component").write_text("debloat\n", encoding="utf-8")
            tar_buf = io.BytesIO()
            with tarfile.open(fileobj=tar_buf, mode="w") as tf:
                info = tarfile.TarInfo(name="etc/dummy")
                info.size = 2
                tf.addfile(info, io.BytesIO(b"ok"))
            (bdir / "backup.tar").write_bytes(tar_buf.getvalue())

            packed = engine.pack_backup_dir(bdir)

            class FakeSSH:
                def run(self, cmd: str, *, stdin_bytes: bytes | None = None, capture_binary: bool = False, timeout: int = 120):
                    if stdin_bytes is not None:
                        return subprocess.CompletedProcess(cmd, 0, "", "")
                    if "basename" in cmd:
                        return subprocess.CompletedProcess(cmd, 0, "debloat\n", "")
                    if capture_binary:
                        return subprocess.CompletedProcess(cmd, 0, packed, b"")
                    raise AssertionError(f"Unexpected cmd: {cmd}")

            ssh = FakeSSH()
            dest = engine.save_device_backup(ssh, models.COMPONENTS["debloat"], bdir)
            self.assertEqual(dest, "/opt/nac-cn-wave4-backups/debloat")

            jobs = engine.resolve_device_restore_jobs(ssh, "debloat", Path(tmp) / "restored")
            self.assertEqual([c.key for c, _ in jobs], ["debloat"])

    def test_esp32_prebuilt_port_scoring_and_dry_run(self) -> None:
        for variant in esp32_flasher.VARIANT_FILES:
            folder = esp32_flasher.resolve_prebuilt_dir(None, variant)
            self.assertTrue(folder.is_dir())

        bt_port = SimpleNamespace(device="COM3", description="Standard Serial over Bluetooth link", hwid="BTHENUM\\DEV_00", vid=None, pid=None)
        esp_port = SimpleNamespace(device="/dev/cu.usbmodem1101", description="USB JTAG/serial debug unit", hwid="USB VID:PID=303A:1001", vid=0x303A, pid=0x1001, manufacturer="Espressif")
        cp_port = SimpleNamespace(device="COM7", description="Silicon Labs CP210x USB to UART Bridge", hwid="USB VID:PID=10C4:EA60", vid=0x10C4, pid=0xEA60)

        self.assertLess(esp32_flasher.score_serial_port(bt_port)[0], 0)
        self.assertGreater(esp32_flasher.score_serial_port(esp_port)[0], esp32_flasher.score_serial_port(cp_port)[0])

        logs: list[str] = []
        pcts: list[int] = []

        class Obs:
            def log(self, msg: str, level: str = "info") -> None:
                logs.append(msg)

            def progress(self, pct: int, status: str = "") -> None:
                pcts.append(pct)

            def component_status(self, st) -> None:
                pass

        obs = Obs()
        cmd = esp32_flasher.flash_esp32(port="COM5", variant="default", dry_run=True, observer=obs)
        self.assertIn("write_flash", cmd)
        self.assertIn("0x20000", cmd)
        erase_cmd = esp32_flasher.erase_esp32(port="COM5", dry_run=True, observer=obs)
        self.assertIn("erase_flash", erase_cmd)

        stream = esp32_flasher._LineStream(obs)
        stream.write("Writing at 0x00030000... (64 %)\r")
        self.assertIn(64, pcts)

    def test_cli_arg_parsing(self) -> None:
        p = main.build_parser()
        a1 = p.parse_args(["--flash-esp32", "COM5", "--esp32-variant", "aio2", "--dry-run"])
        self.assertEqual(a1.flash_esp32, "COM5")
        self.assertEqual(a1.esp32_variant, "aio2")
        self.assertTrue(a1.dry_run)

        a2 = p.parse_args(["--restore-device", "192.168.43.113", "--component", "camera", "--password", "root"])
        self.assertEqual(a2.restore_device, "192.168.43.113")
        self.assertEqual(a2.component, "camera")
        self.assertEqual(a2.password, "root")

        a3 = p.parse_args(["--test", "192.168.43.113", "--component", "carlife", "--carlife-mode", "hd"])
        self.assertEqual(a3.component, "carlife")
        self.assertEqual(a3.carlife_mode, "hd")

    @unittest.skipUnless(importlib.util.find_spec("PySide6") is not None, "PySide6 not installed in current interpreter")
    def test_gui_window_headless_smoke(self) -> None:
        os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
        from PySide6.QtWidgets import QApplication, QGroupBox, QScrollArea
        from gui.main_window import MainWindow

        app = QApplication.instance() or QApplication([])
        win = MainWindow()
        win.show()
        app.processEvents()
        self.assertEqual(win.tabs.count(), 3)
        self.assertEqual(len(win.nac_tab._cards), 8)
        self.assertTrue(all(not card.checkbox.isChecked() for card in win.nac_tab._cards.values()))
        self.assertEqual(win.nac_tab._cards["carlife"].selected_mode(), "fullscreen")

        sa = win.nac_tab.findChild(QScrollArea)
        gbs = win.nac_tab.findChildren(QGroupBox)
        self.assertIsNotNone(sa)
        self.assertGreaterEqual(len(gbs), 2)
        self.assertGreaterEqual(sa.viewport().height(), 300)
        self.assertLess(sa.geometry().bottom(), gbs[1].geometry().top())

        win.resize(980, 680)
        app.processEvents()
        self.assertLess(sa.geometry().bottom(), gbs[1].geometry().top())
        win.nac_tab.on_component_status(
            models.ComponentStatus(
                key="fullscreen",
                firmware="41.03.05.22",
                total=9,
                installed=9,
                pending=0,
                mismatch=0,
                bind_mounts=0,
                service_enabled="enabled",
                service_active="active",
                root_mount="ro",
                mmc_mount="ro",
                device_backup=True,
                display="U:1920x720p-0",
                hardware_id="00:54:af:11:22:33",
            )
        )
        self.assertEqual(win.nac_tab._cards["fullscreen"].state_badge.text(), "已安装 (9/9)")
        self.assertTrue(win.nac_tab._cards["fullscreen"].btn_restore.isEnabled())

        # Verify scan toggles to "停止扫描", while non-scan tasks lock all buttons
        win._set_busy(True, scanning=True)
        self.assertTrue(win.nac_tab.scan_btn.isEnabled())
        self.assertEqual(win.nac_tab.scan_btn.text(), "停止扫描")
        self.assertFalse(win.nac_tab.check_all_btn.isEnabled())
        self.assertFalse(hasattr(win.console, "cancel_btn"))

        win._on_task_cancelled("扫描局域网车机", "操作已被用户取消")
        self.assertEqual(win.nac_tab.scan_btn.text(), "扫描局域网车机")
        self.assertTrue(win.nac_tab.check_all_btn.isEnabled())

        win._set_busy(True, scanning=False)
        self.assertFalse(win.nac_tab.scan_btn.isEnabled())
        self.assertEqual(win.nac_tab.scan_btn.text(), "扫描局域网车机")
        self.assertFalse(win.nac_tab.batch_install_btn.isEnabled())
        win._set_busy(False)

        win.close()
        app.processEvents()

    def test_scanner_ssh_banner_filter_and_cancellation(self) -> None:
        import socket
        import threading

        # Start two ephemeral TCP servers: one non-SSH empty banner, one SSH banner
        non_ssh = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        non_ssh.bind(("127.0.0.1", 0))
        non_ssh.listen(1)
        ssh_srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        ssh_srv.bind(("127.0.0.1", 0))
        ssh_srv.listen(1)

        def accept_once(srv: socket.socket, banner: bytes) -> None:
            conn, _ = srv.accept()
            if banner:
                conn.sendall(banner)
            conn.close()

        t1 = threading.Thread(target=accept_once, args=(non_ssh, b""), daemon=True)
        t2 = threading.Thread(target=accept_once, args=(ssh_srv, b"SSH-2.0-dropbear\r\n"), daemon=True)
        t1.start()
        t2.start()

        try:
            self.assertIsNone(scanner.probe_ssh_port("127.0.0.1", non_ssh.getsockname()[1], timeout=0.3))
            ok = scanner.probe_ssh_port("127.0.0.1", ssh_srv.getsockname()[1], timeout=0.5)
            self.assertIsNotNone(ok)
            self.assertIn("SSH-2.0-dropbear", ok[1])
        finally:
            non_ssh.close()
            ssh_srv.close()

        ev = threading.Event()
        ev.set()
        with self.assertRaises(models.CancelledError):
            scanner.scan_nac_devices(subnet="192.168.43.0/29", cancel_event=ev)

    @unittest.skipUnless(importlib.util.find_spec("paramiko") is not None, "paramiko not installed")
    def test_ssh_client_passwordless_none_auth(self) -> None:
        from unittest import mock
        import paramiko
        from core import ssh_client

        class FakeTransport:
            def __init__(self) -> None:
                self.authed = False
                self.none_called_with: str | None = None

            def is_active(self) -> bool:
                return True

            def auth_none(self, username: str) -> list[str]:
                self.none_called_with = username
                self.authed = True
                return []

            def is_authenticated(self) -> bool:
                return self.authed

        fake_transport = FakeTransport()

        class FakeParamikoClient:
            def set_missing_host_key_policy(self, policy) -> None:
                pass

            def connect(self, **kwargs) -> None:
                raise paramiko.SSHException("No authentication methods available")

            def get_transport(self):
                return fake_transport

            def close(self) -> None:
                pass

        with mock.patch.object(ssh_client.paramiko, "SSHClient", return_value=FakeParamikoClient()):
            client = ssh_client.SSHClient("192.168.43.113", user="root", password=None)
            client.open()
            self.assertEqual(fake_transport.none_called_with, "root")
            client.cleanup()

    @unittest.skipUnless(importlib.util.find_spec("paramiko") is not None, "paramiko not installed")
    def test_ssh_run_drains_stdout_until_eof_and_profile_error_formats_path(self) -> None:
        import threading
        from core import ssh_client

        err = ProfileError("Unexpected firmware file at {path}.", "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0")
        self.assertEqual(str(err), "Unexpected firmware file at usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0.")

        class FakeChannel:
            def __init__(self) -> None:
                self.status_event = threading.Event()
                self.status_event.set()
                self._polls = 0
                self._chunks = [b"A" * 65536, b"B" * 65536]
                self.eof_received = False

            def settimeout(self, timeout: float) -> None:
                pass

            def exec_command(self, cmd: str) -> None:
                pass

            def shutdown_write(self) -> None:
                pass

            def exit_status_ready(self) -> bool:
                return True

            def recv_ready(self) -> bool:
                self._polls += 1
                if self._polls >= 2 and self._chunks:
                    return True
                if not self._chunks and self._polls >= 3:
                    self.eof_received = True
                return False

            def recv(self, n: int) -> bytes:
                chunk = self._chunks.pop(0)
                if not self._chunks:
                    self.eof_received = True
                return chunk

            def recv_stderr_ready(self) -> bool:
                return False

            def recv_stderr(self, n: int) -> bytes:
                return b""

            def recv_exit_status(self) -> int:
                return 0

            def close(self) -> None:
                pass

        class FakeTransport:
            def is_active(self) -> bool:
                return True

            def open_session(self, timeout: float = 10) -> FakeChannel:
                return FakeChannel()

        class FakeParamikoClient:
            def get_transport(self) -> FakeTransport:
                return FakeTransport()

        client = ssh_client.SSHClient("192.168.43.113")
        client._client = FakeParamikoClient()
        res = client.run("cat /dummy", capture_binary=True)
        self.assertEqual(res.stdout, b"A" * 65536 + b"B" * 65536)

    def test_batch_ram_test_defers_and_orders_service_restarts(self) -> None:
        from unittest import mock

        executed: list[str] = []

        class FakeSSH:
            def __init__(self, *args, **kwargs) -> None:
                pass

            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, tb) -> None:
                pass

            def run(self, cmd: str, *, stdin_bytes: bytes | None = None, capture_binary: bool = False, check: bool = True, timeout: int = 120):
                executed.append(cmd)
                if cmd == "cat /etc/os-release":
                    return subprocess.CompletedProcess(cmd, 0, 'VERSION_ID="NAC_SOC_SYS_41.03.05.22_NAC"\n', "")
                return subprocess.CompletedProcess(cmd, 0, "CHECK_INSTALLED=1\nCHECK_TOTAL=1\n", "")

        with mock.patch.object(engine, "SSHClient", FakeSSH), mock.patch.object(engine, "build_stage_tar", return_value=b""):
            engine.test_components("192.168.43.113", component="fullscreen,wireless,themes")

        test_cmds = [c for c in executed if "deploy.sh test " in c]
        self.assertEqual(len(test_cmds), 3)
        self.assertTrue(all("--no-restart" in c for c in test_cmds))

        restart_cmds = [c for c in executed if "systemctl restart " in c]
        self.assertEqual(len(restart_cmds), 1)
        rcmd = restart_cmds[0]
        stop_pos = rcmd.index("systemctl stop ovip-sys-conn-carplayapplication.service")
        master_pos = rcmd.index("ovip-sys-hmi-uifwkmasterprocess.service")
        dipo_pos = rcmd.index("oip-pi-dipo.service")
        uifwk_pos = rcmd.index("ovip-sys-hmi-uifwkappprocess.service")
        cp_pos = rcmd.index("systemctl restart ovip-sys-conn-carplayapplication.service")
        self.assertLess(stop_pos, master_pos)
        self.assertLess(master_pos, dipo_pos)
        self.assertLess(dipo_pos, uifwk_pos)
        self.assertLess(uifwk_pos, cp_pos)
        self.assertLess(executed.index(rcmd), executed.index(next(c for c in executed if "deploy.sh check " in c)))

    def test_carlife_mode_flag_and_service_restart(self) -> None:
        from unittest import mock

        executed: list[str] = []

        class FakeSSH:
            def __init__(self, *args, **kwargs) -> None:
                pass

            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, tb) -> None:
                pass

            def run(self, cmd: str, *, stdin_bytes: bytes | None = None, capture_binary: bool = False, check: bool = True, timeout: int = 120):
                executed.append(cmd)
                if cmd == "cat /etc/os-release":
                    return subprocess.CompletedProcess(cmd, 0, 'VERSION_ID="NAC_SOC_SYS_41.03.05.22_NAC"\n', "")
                return subprocess.CompletedProcess(cmd, 0, "CHECK_INSTALLED=1\nCHECK_TOTAL=1\n", "")

        with mock.patch.object(engine, "SSHClient", FakeSSH), mock.patch.object(engine, "build_stage_tar", return_value=b""):
            engine.test_components("192.168.43.113", component="carlife", carlife_mode="hd")

        test_cmds = [c for c in executed if "deploy.sh test " in c]
        self.assertEqual(len(test_cmds), 1)
        self.assertIn("--mode hd", test_cmds[0])

        restart_cmds = [c for c in executed if "systemctl restart " in c]
        self.assertEqual(len(restart_cmds), 1)
        rcmd = restart_cmds[0]
        self.assertIn("systemctl stop ovip-sys-conn-carlifeapplication.service", rcmd)
        self.assertIn("ovip-sys-hmi-uifwkappprocess.service", rcmd)
        self.assertIn("systemctl restart ovip-sys-conn-carlifeapplication.service", rcmd)


if __name__ == "__main__":
    unittest.main()
