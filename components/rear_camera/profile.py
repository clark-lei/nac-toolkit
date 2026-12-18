"""Firmware-specific recipes for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) Rear Camera Tweaks."""

from __future__ import annotations

from pathlib import Path

from components.recipe import FIRMWARES, HASH_RE, ProfileError, Target, load_targets_from, sha

DIRECTORY = Path(__file__).resolve().parent
SERVICE = "nac-rear-camera.service"
EXPECTED_COUNT = 13
EXPECTED_GUARDS = 6


def load_targets(firmware: str) -> list[Target]:
    """Load and validate the Rear Camera Tweaks recipe for *firmware*."""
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
