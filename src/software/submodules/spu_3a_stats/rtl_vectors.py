"""Frame-level 3A scoreboards for the 22-bit cycle replay bench."""

import json
from pathlib import Path
from random import Random

from general import axis
from .stats_3a import analyze_frame
from .timing_vectors import _clocks
from .vectors import write_vectors


def pack_reference(cfg, row):
    # 17 config bits, 166 accumulator bits at C0, 52 result bits at C56.
    acc = row["accumulators"]
    csr = row["registers"]
    fields = [(1, cfg["auto_ae_en"]), (8, cfg["ae_target_lo"]), (8, cfg["ae_target_hi"]),
              (18, acc["n"])]
    fields.extend((28, acc["sum_" + channel]) for channel in "yrgb")
    fields.extend([(18, acc["n_hi"]), (18, acc["n_lo"])])
    fields.extend((8, csr[f"0x{address:02X}"]) for address in range(0x11, 0x17))
    fields.append((4, csr["0x17"]))
    word = 0
    for width, value in fields:
        if not 0 <= value < (1 << width):
            raise ValueError(f"3A value {value} exceeds {width} bits")
        word = (word << width) | value
    return word


def _expected_word(cfg, row):
    return f"{pack_reference(cfg, row):059X}\n"


def write_snoop_expected(directory, seeds):
    """Pack the JSON already checked against the no-stall WB reference."""
    for seed in seeds:
        base = Path(directory) / f"snoop_{seed}_expected"
        cfg = json.loads(base.with_suffix(".json").read_text(encoding="utf-8"))
        lines = [_expected_word(cfg, row) for row in cfg["frames"]]
        base.with_suffix(".memh").write_text("".join(lines), encoding="ascii")


def _grid(width, height, pixel, raw=lambda x, y: False):
    return [axis.Beat(pixel(x, y), int(x == y == 0) | (int(raw(x, y)) << 1),
                      int(x == width - 1))
            for y in range(height) for x in range(width)]


def _frames(directory, rng):
    write_vectors(directory / "hand")
    hand = axis.read_memh(directory / "hand/post_wb.memh")
    for i in range(0, len(hand), 16):
        yield 4, 4, hand[i:i+16], 1, 96, 160

    # Around Y=15 (not representable), 240 and both default AE boundaries.
    for code in (0x1062, 0x1082, 0xef7d, 0xdf9f, 0x5b0c, 0x62ec, 0x5b2c,
                 0x9d13, 0x7db3, 0xa4f4):
        yield 4, 4, _grid(4, 4, lambda x, y: code), 1, 96, 160
    for enabled, lo, hi, code in ((0, 0, 255, 0), (1, 0, 0, 0xffff),
                                  (1, 255, 255, 0), (1, 96, 96, 0x62ec)):
        yield 4, 4, _grid(4, 4, lambda x, y: code), enabled, lo, hi
    # Exactly one retained sample and a full range of integer clip quotients.
    yield 4, 4, _grid(4, 4, lambda x, y: 0x5b0c, lambda x, y: (x, y) != (2, 2)), 1, 96, 160
    for high in (0, 1, 2, 127, 128, 129, 254, 255, 256):
        def bw(x, y):
            return 0xffff if (y // 2) * 16 + x // 2 < high else 0
        yield 32, 32, _grid(32, 32, bw), 1, 96, 160
    for _ in range(24):
        w, h = 4 * rng.randint(1, 19), 4 * rng.randint(1, 15)
        lo, hi = sorted([rng.randrange(256), rng.randrange(256)])
        beats = _grid(w, h, lambda x, y: rng.randrange(65536),
                      lambda x, y: rng.randrange(5) == 0)
        yield w, h, beats, rng.randrange(2), lo, hi
    # One selected sample of every representable color at even x and y.
    yield 512, 512, _grid(512, 512, lambda x, y: ((y // 2) << 8) | (x // 2)), 1, 96, 160


def write_rtl_vectors(directory, seed=42):
    """Generate the standalone replay without depending on previous WB runs."""
    root = Path(directory)
    root.mkdir(parents=True, exist_ok=True)
    rows = []
    pixels = prev = 0
    timing_rng = Random(seed)
    with (root / "replay.memh").open("w", encoding="ascii", newline="\n") as ticks, \
            (root / "replay_expected.memh").open("w", encoding="ascii", newline="\n") as expected:
        for w, h, beats, enabled, lo, hi in _frames(root, Random(seed)):
            cfg = dict(width=w, height=h, ae_target_lo=lo, ae_target_hi=hi,
                       prev_ae_delta=prev, auto_ae_en=enabled)
            row = analyze_frame(beats, **cfg)
            rows.append(dict(row, frame=len(rows), config=cfg))
            expected.write(_expected_word(cfg, row))
            prev = row["stats"]["next_ae_delta"]
            pixels += len(beats)
            for word in _clocks(beats, len(beats), timing_rng):
                ticks.write(f"{word:06X}\n")
    data = dict(seed=seed, pixels=pixels, frames=rows)
    (root / "replay_expected.json").write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    return pixels, len(rows)
