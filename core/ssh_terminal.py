"""Launch an interactive OpenSSH session in the desktop's native terminal."""
import re
import shlex
import shutil
import subprocess
import sys

from core.models import InstallerError
from core.scanner import parse_ipv4


def open_ssh_terminal(host: str, port: int, user: str) -> None:
    host = parse_ipv4(host)
    if not 1 <= port <= 65535:
        raise InstallerError("SSH 端口须为 1 至 65535。")
    if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", user):
        raise InstallerError("请输入有效的车机 SSH 用户名，例如 root。")
    ssh = shutil.which("ssh")
    if not ssh:
        raise InstallerError("未找到系统 SSH 客户端，请先安装 OpenSSH 客户端。")
    command = [ssh, "-p", str(port), "-l", user, host]
    if sys.platform == "win32":
        subprocess.Popen(command, creationflags=subprocess.CREATE_NEW_CONSOLE)
        return
    if sys.platform == "darwin":
        # Pass the command as an argument, never as AppleScript source.
        script = ('on run argv\n'
                  'tell application "Terminal"\n'
                  'do script (item 1 of argv)\n'
                  'activate\n'
                  'end tell\n'
                  'end run')
        result = subprocess.run(["/usr/bin/osascript", "-e", script, shlex.join(command)],
                                capture_output=True, text=True)
        if result.returncode:
            raise InstallerError(f"无法打开系统终端。{result.stderr.strip()}")
        return
    for name, flag in (("x-terminal-emulator", "-e"), ("gnome-terminal", "--"),
                       ("konsole", "-e"), ("xterm", "-e")):
        terminal = shutil.which(name)
        if terminal:
            subprocess.Popen([terminal, flag, *command], start_new_session=True)
            return
    raise InstallerError("未找到可用的图形终端。")
