"""Cross-platform SSH client (Paramiko primary with OpenSSH CLI fallback)."""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

from core.models import CancelledError, InstallerError

try:
    import paramiko  # type: ignore
except ImportError:  # pragma: no cover - optional fallback for bare CLI environments
    paramiko = None  # type: ignore


class SSHClient:
    """Persistent SSH session compatible with Windows and macOS."""

    def __init__(
        self,
        host: str,
        user: str = "root",
        port: int = 22,
        password: str | None = None,
        *,
        connect_timeout: float = 10.0,
        allow_agent: bool = False,
        look_for_keys: bool = True,
    ) -> None:
        self.host = host
        self.user = user
        self.port = port
        self.password = password
        self.connect_timeout = connect_timeout
        self.allow_agent = allow_agent
        self.look_for_keys = look_for_keys
        self.target = f"{user}@{host}"

        self._client: Any = None
        self._ctl_dir: tempfile.TemporaryDirectory[str] | None = None
        self._ctl_path: Path | None = None
        self._use_mux: bool = sys.platform != "win32"

    def _open_paramiko(self) -> Any:
        assert paramiko is not None
        client = paramiko.SSHClient()
        client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
        common_kwargs: dict[str, Any] = {
            "hostname": self.host,
            "port": self.port,
            "username": self.user,
            "timeout": self.connect_timeout,
            "banner_timeout": self.connect_timeout,
            "auth_timeout": self.connect_timeout,
        }

        try:
            if self.password is not None:
                client.connect(
                    **common_kwargs,
                    password=self.password,
                    allow_agent=self.allow_agent,
                    look_for_keys=self.look_for_keys,
                )
                return client

            # Passwordless login (e.g. open-my-nac OpenSSH 'none' auth):
            # Paramiko's SSHClient.connect() never sends the SSH 'none' auth method
            # when password=None, so probe 'none' on the connected transport first.
            allowed_types: set[str] = set()
            last_exc: Exception | None = None
            try:
                client.connect(
                    **common_kwargs,
                    password=None,
                    allow_agent=False,
                    look_for_keys=False,
                )
                return client
            except paramiko.SSHException as exc:
                last_exc = exc
                transport = client.get_transport()
                if transport is None or not transport.is_active():
                    raise
                try:
                    transport.auth_none(self.user)
                    if transport.is_authenticated():
                        return client
                except paramiko.BadAuthenticationType as auth_exc:
                    allowed_types = set(auth_exc.allowed_types)
                    last_exc = auth_exc
                except paramiko.SSHException as auth_exc:
                    last_exc = auth_exc

            if self.allow_agent or self.look_for_keys:
                client.close()
                client = paramiko.SSHClient()
                client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
                try:
                    client.connect(
                        **common_kwargs,
                        password=None,
                        allow_agent=self.allow_agent,
                        look_for_keys=self.look_for_keys,
                    )
                    return client
                except paramiko.SSHException as key_exc:
                    last_exc = key_exc

            if "password" in allowed_types:
                transport = client.get_transport()
                if transport is not None and transport.is_active():
                    try:
                        transport.auth_password(self.user, "")
                        if transport.is_authenticated():
                            return client
                    except paramiko.SSHException as pw_exc:
                        last_exc = pw_exc

            if last_exc is not None:
                raise last_exc
            raise paramiko.AuthenticationException("Authentication failed.")
        except Exception:
            client.close()
            raise

    def open(self) -> None:
        if paramiko is not None:
            try:
                self._client = self._open_paramiko()
            except Exception as exc:
                raise InstallerError(f"Failed to open SSH connection to {self.target}: {exc}") from exc
            return

        ssh_bin = shutil.which("ssh")
        if ssh_bin is None:
            raise InstallerError("Neither paramiko nor system 'ssh' binary is available.")
        if self._use_mux:
            self._ctl_dir = tempfile.TemporaryDirectory(prefix="nac-ssh-")
            self._ctl_path = Path(self._ctl_dir.name) / "ctl"
            cmd = [
                ssh_bin,
                "-p",
                str(self.port),
                "-o",
                f"ConnectTimeout={int(self.connect_timeout)}",
                "-o",
                "ControlPersist=90",
                "-S",
                str(self._ctl_path),
                "-MNf",
                self.target,
            ]
            res = subprocess.run(cmd)
        else:
            cmd = [
                ssh_bin,
                "-T",
                "-p",
                str(self.port),
                "-o",
                "BatchMode=yes",
                "-o",
                f"ConnectTimeout={int(self.connect_timeout)}",
                "-o",
                "StrictHostKeyChecking=accept-new",
                self.target,
                "true",
            ]
            res = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=False)
        if res.returncode != 0:
            raise InstallerError(f"Failed to open SSH connection to {self.target}")

    def run(
        self,
        remote_cmd: str,
        *,
        stdin_bytes: bytes | None = None,
        check: bool = True,
        capture_binary: bool = False,
        timeout: int = 120,
    ) -> subprocess.CompletedProcess[Any]:
        if self._client is not None:
            try:
                transport = self._client.get_transport()
                if transport is None or not transport.is_active():
                    raise InstallerError(f"SSH transport closed to {self.target}")
                channel = transport.open_session(timeout=timeout)
                channel.settimeout(timeout)
                channel.exec_command(remote_cmd)
                if stdin_bytes is not None:
                    channel.sendall(stdin_bytes)
                channel.shutdown_write()

                stdout_chunks: list[bytes] = []
                stderr_chunks: list[bytes] = []
                deadline = time.monotonic() + max(1, timeout)
                while True:
                    did_read = False
                    while channel.recv_ready():
                        data = channel.recv(65536)
                        if data:
                            stdout_chunks.append(data)
                            did_read = True
                    while channel.recv_stderr_ready():
                        err_data = channel.recv_stderr(65536)
                        if err_data:
                            stderr_chunks.append(err_data)
                            did_read = True
                    if (
                        channel.eof_received
                        and channel.exit_status_ready()
                        and not channel.recv_ready()
                        and not channel.recv_stderr_ready()
                    ):
                        break
                    if not transport.is_active():
                        raise CancelledError(f"SSH connection closed during command: {remote_cmd}")
                    if time.monotonic() > deadline:
                        channel.close()
                        raise InstallerError(f"SSH command timed out after {timeout}s: {remote_cmd}")
                    if not did_read:
                        if channel.exit_status_ready():
                            time.sleep(0.005)
                        else:
                            channel.status_event.wait(0.02)

                rc = channel.recv_exit_status()
                while channel.recv_ready():
                    data = channel.recv(65536)
                    if data:
                        stdout_chunks.append(data)
                while channel.recv_stderr_ready():
                    err_data = channel.recv_stderr(65536)
                    if err_data:
                        stderr_chunks.append(err_data)
                channel.close()
                raw_out = b"".join(stdout_chunks)
                raw_err = b"".join(stderr_chunks)
            except InstallerError:
                raise
            except Exception as exc:
                raise InstallerError(f"SSH command error ({remote_cmd}): {exc}") from exc

            if capture_binary:
                proc = subprocess.CompletedProcess(remote_cmd, rc, raw_out, raw_err)
            else:
                proc = subprocess.CompletedProcess(
                    remote_cmd,
                    rc,
                    raw_out.decode("utf-8", errors="replace"),
                    raw_err.decode("utf-8", errors="replace"),
                )
        else:
            cmd = [
                "ssh",
                "-T",
                "-p",
                str(self.port),
                "-o",
                "BatchMode=yes",
                "-o",
                f"ConnectTimeout={int(self.connect_timeout)}",
            ]
            if self._use_mux and self._ctl_path is not None:
                cmd.extend(["-S", str(self._ctl_path)])
            cmd.extend([self.target, remote_cmd])
            run_kwargs: dict[str, Any] = {
                "capture_output": True,
                "text": False,
                "timeout": timeout,
            }
            if stdin_bytes is not None:
                run_kwargs["input"] = stdin_bytes
            else:
                run_kwargs["stdin"] = subprocess.DEVNULL
            proc = subprocess.run(cmd, **run_kwargs)
            if not capture_binary:
                proc = subprocess.CompletedProcess(
                    proc.args,
                    proc.returncode,
                    proc.stdout.decode("utf-8", errors="replace"),
                    proc.stderr.decode("utf-8", errors="replace"),
                )

        if check and proc.returncode != 0:
            err = proc.stderr.decode("utf-8", errors="replace") if capture_binary else proc.stderr
            out = proc.stdout.decode("utf-8", errors="replace") if capture_binary else proc.stdout
            raise InstallerError(
                f"SSH command failed (rc={proc.returncode}): {remote_cmd}\n{out}\n{err}".strip()
            )
        return proc

    def close(self) -> None:
        if self._client is not None:
            try:
                self._client.close()
            finally:
                self._client = None
        if self._ctl_path is not None and self._ctl_path.exists():
            subprocess.run(
                ["ssh", "-p", str(self.port), "-S", str(self._ctl_path), "-O", "exit", self.target],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )

    def cleanup(self) -> None:
        self.close()
        if self._ctl_dir is not None:
            shutil.rmtree(self._ctl_dir.name, ignore_errors=True)
            self._ctl_dir = None

    def __enter__(self) -> "SSHClient":
        self.open()
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.cleanup()
