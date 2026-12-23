"""Firmware-specific recipes for NAC CN Wave 4 (41.02.65.42 / 41.03.05.22) CarPlay True Fullscreen."""

from __future__ import annotations

from dataclasses import replace
from pathlib import Path

from components.recipe import FIRMWARES, HASH_RE, ProfileError, Target, load_targets_from, sha

DIRECTORY = Path(__file__).resolve().parent
SERVICE = "nac-projection-watch.service"
EXPECTED_COUNT = 9
EXPECTED_GUARDS = 1
CARPLAY_RESOLUTIONS = ("1920x720", "1912x720", "1740x720")

# Exact ARM32 patch overrides + verified SHA-256 digests for non-1920x720 widths.
_RESOLUTION_OVERRIDES: dict[tuple[str, str], dict[str, tuple[list[tuple[int, int, str]], str]]] = {
    ("41.02.65.42", "1912x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "780700e3"), (756584, 756588, "22c100e3"), (757284, 757288, "f2b0a0e3")],
            "d872d16d410da7244e9cf62de9d521d2e87e5a6e1250528bbd3c208c38fb9e1a",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397136, 397172, "773700e3")],
            "46e849331d16304047be6dc01f7ae3aa209ea3fe7f13eb560e042d27b3d14ff2",
        ),
    },
    ("41.02.65.42", "1740x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "cc0600e3"), (756584, 756588, "08c100e3"), (757284, 757288, "dcb0a0e3")],
            "d64cf6ed72528383af8515770c62c0eb25dd19c26ba54b2e55537bb821ddc9e6",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397136, 397172, "cb3600e3")],
            "6bd0dd6de1ac48000f10d53ea3efe8269b73cf2fae3ac640fe15a70d0ef53821",
        ),
    },
    ("41.03.05.22", "1912x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "780700e3"), (756584, 756588, "22c100e3"), (757284, 757288, "f2b0a0e3")],
            "9981a7d1688707046a6fdf9bee60e9c548aeb87fe0c0c3c590bb4d2d422a3d97",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "773700e3")],
            "1e2ef9b5f1436b0a31a0dcf839006121a3be9a59dd8213f1b9f205ce73876bd8",
        ),
    },
    ("41.03.05.22", "1740x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "cc0600e3"), (756584, 756588, "08c100e3"), (757284, 757288, "dcb0a0e3")],
            "4c79c9deb5f55a851cc568dcc24241167af20b331ae4920e4c026f63da9b00bb",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "cb3600e3")],
            "edeb61931a1d30d83c83cdded3a29c7cd49d42a2b4b5e550c5e62c48f33a2f14",
        ),
    },
    ("41.03.06.16", "1912x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428864, 428868, "780700e3"), (756616, 756620, "22c100e3"), (757316, 757320, "f2b0a0e3")],
            "85d1e24785807c18baed5fe1cff27a7cf0c047035c2fe699e142b9ca1ebbd7e9",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "773700e3")],
            "e94c876d434f37d000802ecb6f1101c25210a2716b293870a91e9507d0298295",
        ),
    },
    ("41.03.06.16", "1740x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428864, 428868, "cc0600e3"), (756616, 756620, "08c100e3"), (757316, 757320, "dcb0a0e3")],
            "a070f6df9b75c921224495ad9677ad1fd236659f54bca4ad35a2a25635ab842e",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "cb3600e3")],
            "271ff166194d738c2162b3c78d05e9a33f68e67937e44d7ea97a1ea4e8926986",
        ),
    },
}


def apply_resolution(targets: list[Target], firmware: str, resolution: str) -> list[Target]:
    """Return *targets* adjusted for *resolution* ('1920x720', '1912x720', or '1740x720')."""
    if resolution == "1920x720":
        return targets
    if resolution not in CARPLAY_RESOLUTIONS:
        raise ValueError(f"Unsupported CarPlay resolution: {resolution}")
    overrides = _RESOLUTION_OVERRIDES.get((firmware, resolution))
    if overrides is None:
        raise ValueError(f"固件 {firmware} 暂仅支持 1920x720 分辨率。")

    result: list[Target] = []
    for t in targets:
        spec = overrides.get(t.path)
        if spec is None:
            result.append(t)
            continue
        patch_edits, new_after = spec
        if t.path.endswith("libCarPlayAL.so.1.0.0"):
            new_edits = tuple((s, e, bytes.fromhex(h)) for s, e, h in patch_edits)
        else:
            # Replace the width movw immediate (7f3700e3 = 1919) inside the 36-byte HMI trampoline.
            _, _, new_w_hex = patch_edits[0]
            new_w = bytes.fromhex(new_w_hex)
            orig_w = bytes.fromhex("7f3700e3")
            new_edits = tuple(
                (s, e, rep.replace(orig_w, new_w) if orig_w in rep else rep)
                for s, e, rep in t.edits
            )
        result.append(replace(t, edits=new_edits, after=new_after))
    return result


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
