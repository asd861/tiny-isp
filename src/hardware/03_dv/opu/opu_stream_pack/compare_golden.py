"""逐拍生成打包器的两路输入与九位期望值，交由通用检查器比对。"""

from itertools import product
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "common"))
from vector_check import run

from general.axis import Beat
from submodules.opu_stream_pack import Pack


SEED = 0x5041434B
MASK = 0x1FF


def _encode(beat):
    if beat is None:
        return 0
    return (1 << 19) | (beat.tlast << 18) | (beat.tuser << 16) | beat.tdata


def _raster(word, test):
    """One 256 x 256 frame. Test pixels never set LEFT_RAW."""
    user = int(word == 0) | (2 if not test and word % 256 < 128 else 0)
    return Beat(word, user, int(word % 256 == 255))


def _suite(test, gray, lsb, full, stats, rng):
    model = Pack(gray, lsb)
    p = 2 if gray else 4
    cfg = (test << 42) | (gray << 43) | (lsb << 44)
    blocked = Beat(0x1234, 1, 1)

    def tick(selected=None, *, other=blocked, run=True, rst_n=True):
        spu, pat = (other, selected) if test else (selected, other)
        sr, pr, nib = model.step_dual(spu, pat, test=test, run=run, rst_n=rst_n)
        if (test and sr) or (not test and pr):
            raise AssertionError("unselected source saw ready")
        ready = sr or pr
        active = run and rst_n
        if selected is not None and ready:
            stats["accepted_pat" if test else "accepted_spu"] += 1
            if nib is not None:
                stats["reload_on_last"] += 1
        elif selected is not None and active:
            stats["backpressure"] += 1
        if active and selected is None and other is not None and ready:
            stats["only_unselected_valid"] += 1
        stats["reset"] += int(not rst_n)
        stats["stop"] += int(not run)
        stim = cfg | (run << 41) | (rst_n << 40) | (_encode(pat) << 20) | _encode(spu)
        expected = (pr << 8) | (sr << 7)
        if nib is not None:
            expected |= (nib.eol << 6) | (nib.sof << 5) | (1 << 4) | nib.data
            stats["valid_nibbles"] += 1
        return stim, expected, MASK

    # Keep the unselected path valid even while the selected input is idle.
    yield tick(run=False, rst_n=False)
    yield tick()
    yield tick(Beat(0xFFE0, 1, 0))
    second = Beat(0x07FF, 0, 1)
    for _ in range(p):
        yield tick(second)
    for _ in range(p + 1):
        yield tick()

    # Cancel before every possible segment, including the last/reload edge.
    for gate in ({"run": False}, {"rst_n": False}):
        for phase in range(p):
            yield tick(Beat(0xFFFF, 1, 1))
            for _ in range(phase):
                yield tick(second)
            yield tick(second, **gate)
            yield tick()

    # Random source gaps and cancellation. An offered beat stays stable on stall.
    yield tick(other=None, rst_n=False)
    pending = None
    for _ in range(1024 if full else 256):
        enabled = rng.randrange(37) != 0
        reset_n = rng.randrange(47) != 0
        if pending is None and rng.randrange(4):
            pending = Beat(rng.randrange(65536), rng.randrange(2 if test else 4), rng.randrange(2))
        ready = model.ready
        yield tick(pending, other=None, run=enabled, rst_n=reset_n)
        if ready or not (enabled and reset_n):
            pending = None
    yield tick(other=None, rst_n=False)

    # Continuous traffic. Check the model itself using independent hex digits
    # and known handshake positions before giving the vectors to the testbench.
    count = 65536 if full else 256
    words = range(count) if full else range(0, 65536, 257)
    ready_bit = 1 << (8 if test else 7)
    initial = tick(_raster(0, test))
    if initial[1] != ready_bit:
        raise AssertionError("first pixel must load an empty slot")
    yield initial
    for j, word in enumerate(words):
        following = _raster(words[j + 1], test) if j + 1 < count else None
        green = word // 32 % 64
        digits = format(green * 4 + green // 16, "02X") if gray else format(word, "04X")
        for i, digit in enumerate(digits[::-1] if lsb else digits):
            vector = tick(following)
            oracle = 0x10 | int(digit, 16)
            if word == 0 and i == 0:
                oracle |= 0x20
            if i == p - 1:
                oracle |= ready_bit
                if word % 256 == 255:
                    oracle |= 0x40
            if vector[1] != oracle:
                raise AssertionError((test, gray, lsb, word, i, vector[1], oracle))
            yield vector
        stats["swept_pixels"] += 1
    yield tick()
    yield tick(run=False)


def vectors(full, stats):
    stats.update(seed=SEED, accepted_spu=0, accepted_pat=0, reload_on_last=0,
                 backpressure=0, only_unselected_valid=0, reset=0, stop=0,
                 valid_nibbles=0, swept_pixels=0)
    rng = random.Random(SEED)
    for test, gray, lsb in product((False, True), repeat=3):
        yield from _suite(test, gray, lsb, full, stats, rng)


if __name__ == "__main__":
    run("opu_stream_pack", vectors)
