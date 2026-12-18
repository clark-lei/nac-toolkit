"""Firmware-specific recipes for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) CarPlay True Fullscreen."""

from __future__ import annotations

from pathlib import Path

from components.recipe import FIRMWARES, HASH_RE, ProfileError, Target, load_targets_from, sha

DIRECTORY = Path(__file__).resolve().parent
SERVICE = "nac-projection-watch.service"
EXPECTED_COUNT = 9
EXPECTED_GUARDS = 1


def load_targets(firmware: str) -> list[Target]:
    """Load and validate the True Fullscreen recipe for *firmware*."""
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
