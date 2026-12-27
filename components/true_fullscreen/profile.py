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
    ("41.02.29.40", "1912x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "780700e3"), (491792, 491793, "08"), (756636, 756640, "22c100e3"), (757336, 757340, "f2b0a0e3")],
            "9d4f65a14e0a68a0e94c8896a0a14f649b6732f71581e8c49ea0a60be288648f",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397136, 397172, "773700e3")],
            "9ac2640f103103c4e5c824181cbdf7af54fce4102f80872a4a8ba95fc3de635f",
        ),
    },
    ("41.02.29.40", "1740x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "cc0600e3"), (491792, 491793, "08"), (756636, 756640, "08c100e3"), (757336, 757340, "dcb0a0e3")],
            "438ea009cc56254f1c03eeaacd835893c11949669c38440d787a4a7f071cfe8b",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397136, 397172, "253700e3"), (397136, 397172, "5a10a0e3")],
            "4b053ea16993172b00aa8a4905432b4df8be567ad9411058c20c389859454564",
        ),
    },
    ("41.02.65.42", "1912x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "780700e3"), (491796, 491797, "08"), (756584, 756588, "22c100e3"), (757284, 757288, "f2b0a0e3")],
            "0d02e19852651ec2bc0d0ccde39082a66394a33f1a78b4927d9def3ac1be12f6",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397136, 397172, "773700e3")],
            "46e849331d16304047be6dc01f7ae3aa209ea3fe7f13eb560e042d27b3d14ff2",
        ),
    },
    ("41.02.65.42", "1740x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "cc0600e3"), (491796, 491797, "08"), (756584, 756588, "08c100e3"), (757284, 757288, "dcb0a0e3")],
            "08efdba6372e59c8256b28c258cd208b12daa314ed9767330aec4a615af4d39c",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397136, 397172, "253700e3"), (397136, 397172, "5a10a0e3")],
            "a284abcb470ae7dc5ca12289f6045a089886adae44f1ade0a713bd4c17743b26",
        ),
    },
    ("41.03.05.22", "1912x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "780700e3"), (491796, 491797, "08"), (756584, 756588, "22c100e3"), (757284, 757288, "f2b0a0e3")],
            "17cbc213c3043941b79e18dc69d0ddabdf865cbf2a8854907469437ee4175a19",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "773700e3")],
            "1e2ef9b5f1436b0a31a0dcf839006121a3be9a59dd8213f1b9f205ce73876bd8",
        ),
    },
    ("41.03.05.22", "1740x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "cc0600e3"), (491796, 491797, "08"), (756584, 756588, "08c100e3"), (757284, 757288, "dcb0a0e3")],
            "53818cd868d6eecbe02e299af8086521dc08c7cfbd0078e0de5dd5433ac8b364",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "253700e3"), (397148, 397184, "5a10a0e3")],
            "734b5368e7d6483686b99846ac72a4d3d5de5f8b80b0e5f7c09f5e5879f8cccd",
        ),
    },
    ("41.03.06.16", "1912x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428864, 428868, "780700e3"), (491828, 491829, "08"), (756616, 756620, "22c100e3"), (757316, 757320, "f2b0a0e3")],
            "9c4eb65b49972abaca8560130ef4b7c3c29fe3edb269b6e7296fcb21169f1de5",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "773700e3")],
            "e94c876d434f37d000802ecb6f1101c25210a2716b293870a91e9507d0298295",
        ),
    },
    ("41.03.06.16", "1740x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428864, 428868, "cc0600e3"), (491828, 491829, "08"), (756616, 756620, "08c100e3"), (757316, 757320, "dcb0a0e3")],
            "99c5ade8c6955bf657491152a6fcb99a398d349c97ccf43aafa2c30837619cfc",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "253700e3"), (397148, 397184, "5a10a0e3")],
            "6fbb1df464377a626a9abe35acdc857612354d82b5cabe64af143e5a9156e8ce",
        ),
    },
    ("41.03.09.42", "1912x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "780700e3"), (491796, 491797, "08"), (756584, 756588, "22c100e3"), (757284, 757288, "f2b0a0e3")],
            "7d354d31ae279ed02ea3b185f67172fea9e94706986d32f9e723e835e4911869",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "773700e3")],
            "e0cd0bf6759139130cd4dcd30f4bf8192421920ff0cab52f7cc0a63e59d6a732",
        ),
    },
    ("41.03.09.42", "1740x720"): {
        "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": (
            [(428832, 428836, "cc0600e3"), (491796, 491797, "08"), (756584, 756588, "08c100e3"), (757284, 757288, "dcb0a0e3")],
            "7be9134da8a9e4e816c2f93242fc77dd20d3b7f54d120be526c553f7788237bd",
        ),
        "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": (
            [(397148, 397184, "253700e3"), (397148, 397184, "5a10a0e3")],
            "08932c6c529bff26a58831a9bd36a7e91bae65188822b7fdd3b7dfdc1ade1d47",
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
            # Replace x2 (7f3700e3 = 1919) and optional x1 (0010a0e3 = 0) inside the 36-byte HMI trampoline.
            replacements = [(bytes.fromhex("7f3700e3"), bytes.fromhex(patch_edits[0][2]))]
            if len(patch_edits) > 1:
                replacements.append((bytes.fromhex("0010a0e3"), bytes.fromhex(patch_edits[1][2])))

            def _patch_hmi(rep: bytes) -> bytes:
                for orig_b, new_b in replacements:
                    if orig_b in rep:
                        rep = rep.replace(orig_b, new_b)
                return rep

            new_edits = tuple((s, e, _patch_hmi(rep)) for s, e, rep in t.edits)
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
