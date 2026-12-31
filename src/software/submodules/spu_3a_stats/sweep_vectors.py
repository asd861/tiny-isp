"""Per-sample Golden deltas and complete clip-ratio sweeps for the 3A replay."""

import json
from pathlib import Path
from random import Random

from general import axis
from .rtl_vectors import _grid, pack_reference
from .stats_3a import analyze_frame
from .timing_vectors import DONE, READY, VALID


def sample_word(pixel):
    """Run a legal 4x4 frame with exactly one selected position, at (2,2)."""
    beats = [axis.Beat(pixel if i == 10 else 0xFFFF,
                       int(i == 0) | (2 if i != 10 else 0), int(i % 4 == 3))
             for i in range(16)]
    a = analyze_frame(beats, 4, 4)["accumulators"]
    if a["n"] != 1:
        raise ValueError("Expected exactly one reference sample")
    return (a["sum_y"] << 26 | a["sum_r"] << 18 | a["sum_g"] << 10 |
            a["sum_b"] << 2 | a["n_hi"] << 1 | a["n_lo"])


def _frames():
    # Consecutive selected samples are 0x0000..0xFFFF. Off-grid pixels
    # intentionally disagree so an off-by-one sample cannot hide in a 2x2 tile.
    def color(x, y):
        code = (y // 2) * 256 + x // 2
        return (code ^ 0xFFFF) if (x % 2 or y % 2) else code

    yield 512, 512, _grid(512, 512, color), None
    # Raw first samples must clear the old totals. An irregular mask exercises
    # coordinate tracking at the tap independently of the upstream split logic.
    for single in (True, False):
        yield 4, 4, _grid(4, 4, lambda x, y: 0xF81F,
                          lambda x, y: not (single and (x, y) == (2, 2))), None
    for width, height in ((28, 36), (32, 32), (20, 52)):
        n = width * height // 4
        for k in range(n + 1):
            def bw(x, y):
                return 0xFFFF if (y // 2) * (width // 2) + x // 2 < k else 0
            yield width, height, _grid(width, height, bw), (n, k)


def _trace(beats, rng):
    """Keep bursts dense while forcing stalls on SOF, EOL and held candidates."""
    for i, beat in enumerate(beats):
        data = (beat.tlast << 18) | (beat.tuser << 16) | beat.tdata
        if i % 31 == 0:
            yield READY
        if i == 0 or i == 10 or (beat.tlast and i < 512) or rng.randrange(32) == 0:
            for _ in range(rng.randint(1, 4)):
                yield VALID | data
        yield READY | VALID | data
    yield READY
    yield READY | DONE
    for _ in range(96):
        yield READY


def _check_bw(row, n, high):
    """Closed-form check independent of the frame model and serial RTL divider."""
    a = row["accumulators"]
    mean = high * 255 // n
    expected = (mean, min(255, high * 256 // n), min(255, (n - high) * 256 // n),
                mean, mean, mean)
    registers = tuple(row["registers"][f"0x{i:02X}"] for i in range(0x11, 0x17))
    if ((a["n"], a["n_hi"], a["n_lo"]) != (n, high, n - high) or
            any(a["sum_" + c] != 255 * high for c in "yrgb") or registers != expected):
        raise ValueError(f"Black/white reference mismatch at N={n}, high={high}")


def write_sweep(directory, seed=42):
    root = Path(directory)
    root.mkdir(parents=True, exist_ok=True)
    with (root / "replay_sample.memh").open("w", encoding="ascii", newline="\n") as table:
        for pixel in range(65536):
            table.write(f"{sample_word(pixel):09X}\n")
    rng = Random(seed)
    pixels = prev = 0
    rows = []
    with (root / "replay.memh").open("w", encoding="ascii", newline="\n") as ticks, \
            (root / "replay_expected.memh").open("w", encoding="ascii", newline="\n") as expected:
        for w, h, beats, counts in _frames():
            cfg = dict(width=w, height=h, ae_target_lo=96, ae_target_hi=160,
                       prev_ae_delta=prev, auto_ae_en=1)
            row = analyze_frame(beats, **cfg)
            if counts is not None:
                _check_bw(row, *counts)
            expected.write(f"{pack_reference(cfg, row):059X}\n")
            rows.append(dict(row, frame=len(rows), config=cfg))
            prev = row["stats"]["next_ae_delta"]
            pixels += len(beats)
            ticks.writelines(f"{word:06X}\n" for word in _trace(beats, rng))
    (root / "replay_expected.json").write_text(
        json.dumps(dict(seed=seed, pixels=pixels, frames=rows), indent=2) + "\n",
        encoding="utf-8")
    return pixels, len(rows)
