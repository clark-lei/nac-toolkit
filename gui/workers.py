"""Background worker threads and Qt-safe progress observer."""

from __future__ import annotations

import threading
from typing import Any, Callable

from PySide6.QtCore import QObject, QThread, Signal

from core.models import CancelledError, ComponentStatus


class QtObserver(QObject):
    """Thread-safe ProgressObserver forwarding core callbacks to Qt signals with cancellation support."""

    sig_log = Signal(str, str)  # message, level
    sig_progress = Signal(int, str)  # percent, status
    sig_component_status = Signal(object)  # ComponentStatus

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._cancel_event = threading.Event()
        self._hook_lock = threading.Lock()
        self._hooks: list[Callable[[], None]] = []

    def reset(self) -> None:
        self._cancel_event.clear()
        with self._hook_lock:
            self._hooks.clear()

    def request_cancel(self) -> None:
        self._cancel_event.set()
        with self._hook_lock:
            hooks = list(self._hooks)
        for hook in hooks:
            try:
                hook()
            except Exception:
                pass

    def register_cancel_hook(self, fn: Callable[[], None]) -> None:
        with self._hook_lock:
            self._hooks.append(fn)

    def is_cancelled(self) -> bool:
        return self._cancel_event.is_set()

    def check_cancelled(self) -> None:
        if self._cancel_event.is_set():
            raise CancelledError("操作已被用户取消")

    def log(self, message: str, level: str = "info") -> None:
        self.sig_log.emit(message, level)

    def progress(self, percent: int, status: str = "") -> None:
        self.sig_progress.emit(percent, status)

    def component_status(self, status: ComponentStatus) -> None:
        self.sig_component_status.emit(status)


class TaskWorker(QThread):
    """Runs one core operation asynchronously and emits result, cancelled, or error."""

    sig_succeeded = Signal(object)
    sig_cancelled = Signal(str)
    sig_failed = Signal(str)

    def __init__(self, fn: Callable[[QtObserver], Any], observer: QtObserver, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._fn = fn
        self._observer = observer

    def run(self) -> None:
        try:
            result = self._fn(self._observer)
            if self._observer.is_cancelled():
                self.sig_cancelled.emit("操作已取消")
                return
            self.sig_succeeded.emit(result)
        except CancelledError as exc:
            self.sig_cancelled.emit(str(exc))
        except Exception as exc:
            if self._observer.is_cancelled():
                self.sig_cancelled.emit("操作已取消")
            else:
                self.sig_failed.emit(str(exc))
