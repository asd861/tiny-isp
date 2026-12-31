"""Generate self-checking cycles and independently compare the recorded output."""

from itertools import product
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "common"))
from vector_check import run
from general.axis import Beat, read_memh
from submodules.spu_sharpen_fx import Sharpen, process_stream


def _packed(p):
    if p is None:
        return 0
    return (1 << 19) | (p.tlast << 18) | (p.tuser << 16) | p.tdata


def _triples():
    """Concatenate length 1 and 3 Lyndon words for a cyclic B(64,3)."""
    seq = []
    for a in range(64):
        seq.append(a)
        for b in range(a, 64):
            for c in range(a + 1, 64):
                seq.extend((a, b, c))
    seq.extend(seq[:4])
    seen = bytearray(64 ** 3)
    frame = []
    for start in range(0, 64 ** 3, 512):
        row = seq[start:start + 516]  # two lookahead values plus two alignment pixels
        for x in range(512):
            seen[(row[x] << 12) | (row[x + 1] << 6) | row[x + 2]] = 1
        for x, g in enumerate(row):
            word = ((g & 31) << 11) | (g << 5) | (31 - (g & 31))
            frame.append(Beat(word, int(start == 0 and x == 0), int(x == 515)))
    if not all(seen):
        raise AssertionError("missing green neighborhood")
    return frame


def vectors(full, stats):
    rng = random.Random(0x51A4)
    model = Sharpen()
    stats.update(seed=0x51A4, accepted=0, delivered=0, blocked=0, bubbles=0,
                 resets=0, configs=0, row_compared=0)
    default = (1, 0, 1, 0)

    def tick(p=None, ready=True, cfg=default, reset=False):
        en, mode, k, t = cfg
        ok, out = model.step(p, ready, en_sharp=en, fx_mode=mode, sharp_k=k,
                             sharp_coring=t, rst_n=not reset)
        stats["resets"] += int(reset)
        stats["accepted"] += int(ok and p is not None)
        stats["delivered"] += int(ready and out is not None)
        stats["blocked"] += int(not ready and out is not None)
        stats["bubbles"] += int(not reset and p is None)
        stim = (_packed(p) | (ready << 20) | ((not reset) << 21) | (en << 22)
                | (mode << 23) | (k << 25) | (t << 27))
        result = (ok << 20) | _packed(out)
        return stim, result, 0x1fffff if out is not None else 0x180000

    def frame(src, width, cfg, stalls=False, periodic=False):
        expected = process_stream(src, width, *cfg)
        i = j = 0
        pending = None
        for cycle in range(32 * len(src) + 100):
            if pending is None and i < len(src) and (not stalls or rng.randrange(3)):
                if not periodic or cycle % 4 == 0:
                    pending = src[i]
            ready = (cycle % 4 == 1) if periodic else (not stalls or rng.randrange(4) != 0)
            # Change active pins inside a frame, hold the SOF configuration until accepted.
            pins = cfg if not stalls or (pending and pending.tuser & 1) else (0, 3, 3, 3)
            trace = tick(pending, ready, pins)
            yield trace
            if pending is not None and trace[1] & (1 << 20):
                i += 1
                pending = None
            if ready and trace[1] & (1 << 19):
                if j >= len(expected) or (trace[1] & 0xfffff) != _packed(expected[j]):
                    raise AssertionError(f"cycle and row models disagree at {cfg}, pixel {j}")
                j += 1
                stats["row_compared"] += 1
            if i == j == len(src):
                break
        else:
            raise AssertionError("frame failed to drain")

    yield tick(reset=True)
    # First SOF pending under backpressure, two consecutive frames, reset both slots.
    a, b, c = Beat(65535, 3, 0), Beat(65535, 0, 1), Beat(65535, 1, 1)
    for _ in range(2):
        yield tick(a, cfg=(1, 3, 0, 0))
        yield tick(b)
        yield tick(c, False, (1, 2, 0, 0))
        yield tick(c, True, (1, 2, 0, 0))
        yield tick(None, False)
        if _ == 0:
            yield tick(reset=True)
        else:
            yield tick()
            yield tick()
    # Empty center accepts a pixel even if the previous EOL is stalled.
    yield tick(c, ready=False)
    yield tick(None, ready=False)
    yield tick(c, ready=False)
    yield tick()
    yield tick()
    src = read_memh(Path(__file__).resolve().parents[4] /
                    "software/submodules/spu_sharpen_fx/vectors/directed_in.memh")
    yield from frame(src, 8, default, periodic=True)
    for cfg in product(range(2), range(4), range(4), range(4)):
        yield from frame(src, 8, cfg, stalls=True)
        stats["configs"] += 1
    for width in (1, 2, 3, 4, 64):
        for mode in range(4):
            pixels = [Beat(rng.randrange(65536), int(i == 0) | (2 * int(rng.randrange(4) == 0)),
                           int(i % width == width - 1)) for i in range(width * 8)]
            yield from frame(pixels, width, (1, mode, 3, 2), stalls=True)
    for _ in range(32):
        for i in range(rng.randint(1, 20)):
            yield tick(Beat(rng.randrange(65536), int(i == 0), 0), True)
        yield tick(reset=True)
    if full:
        words = [Beat(x, int(x == 0), int(x % 256 == 255)) for x in range(65536)]
        for mode in (2, 3):
            yield from frame(words, 256, (1, mode, 1, 0))
        stats["rgb565_words_per_pixel_mode"] = 65536
        triples = _triples()
        for gain, coring in product(range(4), repeat=2):
            yield from frame(triples, 516, (1, 0, gain, coring))
        # Edge is independent of the central value, gain, and coring.
        yield from frame(triples, 516, (1, 1, 3, 3))
        stats["sharp_gain_coring_settings"] = 16
        stats["edge_lr_pairs_rgb"] = [32 ** 2, 64 ** 2, 32 ** 2]
        stats["sharp_triples_rgb"] = [32 ** 3, 64 ** 3, 32 ** 3]
    yield tick()
    yield tick()


if __name__ == "__main__":
    run("spu_sharpen_fx", vectors)
