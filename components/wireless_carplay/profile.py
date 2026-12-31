"""Firmware-specific recipes for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) Wireless CarPlay."""

from __future__ import annotations

from pathlib import Path

from components.recipe import FIRMWARES, HASH_RE, ProfileError, Target, load_targets_from, sha

DIRECTORY = Path(__file__).resolve().parent
SERVICE = "nac-wireless-cp.service"
EXPECTED_COUNT = {"41.02.29.40": 10, "41.02.35.50": 10, "41.02.65.42": 10, "41.03.05.20": 11, "41.03.05.22": 11, "41.03.06.16": 11, "41.03.09.42": 11}
EXPECTED_GUARDS = 3


def load_targets(firmware: str) -> list[Target]:
    """Load and validate the Wireless CarPlay recipe for *firmware*."""
    return load_targets_from(
        DIRECTORY,
        firmware,
        firmwares=FIRMWARES,
        expected_count=EXPECTED_COUNT.get(firmware),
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
