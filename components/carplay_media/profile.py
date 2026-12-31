"""Firmware-specific recipes for NAC CN Wave 4 CarPlay Media Info & Cover (10)."""

from __future__ import annotations

from pathlib import Path

from components.recipe import FIRMWARES, HASH_RE, ProfileError, Target, load_targets_from, sha

DIRECTORY = Path(__file__).resolve().parent
SERVICE: str | None = None
EXPECTED_COUNT = 1
EXPECTED_GUARDS = 0


def load_targets(firmware: str) -> list[Target]:
    """Load and validate the CarPlay Media Info & Cover recipe for *firmware*."""
    return load_targets_from(
        DIRECTORY,
        firmware,
        firmwares=FIRMWARES,
        expected_count=EXPECTED_COUNT,
        expected_guards=EXPECTED_GUARDS,
    )


__all__ = [
    "DIRECTORY",
    "EXPECTED_COUNT",
    "EXPECTED_GUARDS",
    "FIRMWARES",
    "HASH_RE",
    "ProfileError",
    "SERVICE",
    "Target",
    "load_targets",
    "sha",
]
