"""Shared recipe loading and verification helpers for NAC CN Wave 4 components."""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Callable, Iterable

FIRMWARES = ("41.02.29.40", "41.02.35.50", "41.02.65.40", "41.02.65.42", "41.03.05.20", "41.03.05.22", "41.03.06.16", "41.03.09.42")
HASH_RE = re.compile(r"[0-9a-f]{64}")


def sha(data: bytes) -> str:
    """Return lowercase hexadecimal SHA-256 digest of *data*."""
    return hashlib.sha256(data).hexdigest()


class ProfileError(ValueError):
    """Validation error bound to a specific target path in a component recipe."""

    def __init__(self, message: str, path: str) -> None:
        formatted = message.format(path=path) if "{path}" in message else message
        super().__init__(formatted)
        self.path = path


@dataclass(frozen=True)
class Target:
    """Single firmware file target (guard, helper, or byte-patched binary)."""

    path: str
    permissions: str
    before: str
    after: str
    guard: bool = False
    helper: bytes = b""
    size: int = 0
    edits: tuple[tuple[int, int, bytes], ...] = ()

    @property
    def is_helper(self) -> bool:
        return self.before == "absent"

    def materialize(self, read: Callable[[str], bytes]) -> bytes:
        if self.is_helper:
            return self.helper

        data = read(self.path)
        digest = sha(data)
        if digest == self.after:
            return data
        if digest != self.before:
            raise ProfileError("Unexpected firmware file at {path}.", self.path)
        if len(data) != self.size:
            raise ProfileError("Unexpected firmware file size at {path}.", self.path)

        parts: list[bytes] = []
        cursor = 0
        for start, end, replacement in self.edits:
            parts.append(data[cursor:start])
            parts.append(replacement)
            cursor = end
        parts.append(data[cursor:])
        result = b"".join(parts)
        if sha(result) != self.after:
            raise ProfileError("Patch output failed SHA-256 verification at {path}.", self.path)
        return result


def load_targets_from(
    directory: Path,
    firmware: str,
    *,
    firmwares: Iterable[str] = FIRMWARES,
    expected_count: int,
    expected_guards: int = 1,
) -> list[Target]:
    """Load and validate a component recipe JSON for *firmware* under *directory*."""
    if firmware not in firmwares:
        raise ValueError(f"Unsupported firmware profile: {firmware}")

    rows = json.loads((directory / f"{firmware}.json").read_text(encoding="utf-8"))
    targets: list[Target] = []

    for row in rows:
        path = row["path"]
        perms = row["permissions"]
        before = row["before"]
        after = row["after"]

        rel = PurePosixPath(path)
        if (
            not re.fullmatch(r"[a-zA-Z0-9_./-]+", path)
            or rel.is_absolute()
            or rel.as_posix() != path
            or ".." in rel.parts
            or len(rel.parts) < 2
            or rel.parts[0] not in {"usr", "etc", "opt", "media"}
            or not HASH_RE.fullmatch(after)
        ):
            raise ValueError(f"Invalid recipe path or digest: {path}")

        if row.get("guard") is True and before == after and perms == "preserve":
            targets.append(Target(path=path, permissions=perms, before=before, after=after, guard=True))
        elif before == "absent" and perms in {"644", "755"}:
            if row.get("helper") != rel.name:
                raise ValueError(f"Invalid helper filename for {path}: {row.get('helper')!r}")
            helpers = directory / "helpers"
            source = helpers / firmware / rel.name
            if not source.is_file():
                source = helpers / rel.name
            helper = source.read_bytes()
            if sha(helper) != after:
                raise ProfileError("Bundled helper failed SHA-256 verification at {path}.", path)
            targets.append(Target(path=path, permissions=perms, before=before, after=after, helper=helper))
        elif HASH_RE.fullmatch(before) and before != after and perms == "preserve":
            size = row["size"]
            encoding = row["encoding"]
            if type(size) is not int or size < 1:
                raise ValueError(f"Invalid stock file size for {path}")
            if encoding not in {"utf-8", "hex"}:
                raise ValueError(f"Invalid patch encoding for {path}")
            cursor = 0
            edits: list[tuple[int, int, bytes]] = []
            for start, end, encoded in row["edits"]:
                if type(start) is not int or type(end) is not int or not (cursor <= start <= end <= size):
                    raise ValueError(f"Invalid patch offsets for {path}")
                replacement = bytes.fromhex(encoded) if encoding == "hex" else encoded.encode("utf-8")
                edits.append((start, end, replacement))
                cursor = end
            if not edits:
                raise ValueError(f"Empty patch edits for {path}")
            targets.append(
                Target(
                    path=path,
                    permissions=perms,
                    before=before,
                    after=after,
                    size=size,
                    edits=tuple(edits),
                )
            )
        else:
            raise ValueError(f"Invalid recipe target: {path}")

    if len(targets) != expected_count or len({t.path for t in targets}) != expected_count:
        raise ValueError(f"Expected {expected_count} unique targets, got {len(targets)}")
    if sum(t.guard for t in targets) != expected_guards:
        raise ValueError(f"Expected exactly {expected_guards} guard target(s)")
    return targets
