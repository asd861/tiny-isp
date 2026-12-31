"""Golden WB input, post-WB pixels and frame-end words for the closed-loop bench."""

from pathlib import Path

from general import axis, bridge
from . import demo


def _beats(frames):
    # RGB565 expanded by bit replication round-trips exactly via frames_to_beats.
    for frame in frames:
        yield from bridge.frames_to_beats([frame])[0]


def write_vectors(directory):
    """Replay the same light change and exposure decisions as ae_demo.html."""
    root = Path(directory)
    root.mkdir(parents=True, exist_ok=True)
    inputs, outputs, rows = demo.feedback(demo._scene())
    axis.write_memh(root / "feedback_in.memh", _beats(inputs))
    axis.write_memh(root / "feedback_wb.memh", _beats(outputs))
    with (root / "feedback_stats.memh").open("w", encoding="ascii", newline="\n") as fp:
        for row in rows:
            # {mean, clip_hi, clip_lo, r_mean, g_mean, b_mean, signed_delta[3:0]}
            regs = row["registers"]
            addresses = ("0x11", "0x12", "0x13", "0x14", "0x15", "0x16")
            values = "".join(f"{regs[addr]:02X}" for addr in addresses)
            fp.write(values + f"{regs['0x17']:X}\n")
    width, height = inputs[0].size
    return width * height * len(rows), len(rows)
