"""Generate pin expectations and compare the XSim trace, rising edge by rising edge."""
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "common"))
from vector_check import run
from submodules.opu_stream_pack import behavior
from submodules.opu_sync_ctrl import Sync


def vectors(full, stats):
    valid = starts = dones = stopped = 0

    def clock(code, rst=1, run=1):
        nonlocal valid, starts, dones, stopped
        nib = (behavior.Nibble(code & 15, bool(code & 32), bool(code & 16))
               if code & 64 else None)
        p = model.step(nib, run=run, rst_n=rst)
        valid += p.out_valid
        starts += p.out_sof
        dones += p.opu_frame_done
        stopped += not (rst and run)
        stim = rst << 16 | run << 15 | h << 7 | code
        actual = (p.opu_frame_done << 10 | p.uio_oe << 6 | p.out_sof << 5 |
                  p.out_valid << 4 | p.pix_out)
        return stim, actual, 0x7ff

    # Every encoded height and every valid/sof/eol/data pattern, including
    # invalid-sideband noise. Also complete an independent frame for each H.
    heights = range(256) if full else [0, 1, 30, 255]
    for h in heights:
        model = Sync(h * 4)
        yield clock(0, rst=0)
        for code in range(128):
            yield clock(code)
        yield clock(0, run=0)
        for y in range(h * 4):
            yield clock(0x60 if y == 0 else 0x40)
            yield clock(0x5f)
        tail = clock(0)
        assert bool(tail[1] & 0x400) == bool(h)
        yield tail
    stats.update(height_codes=len(heights), port_cross=128 * len(heights),
                 complete_height_frames=len(heights) - 1)
    h = 1
    model = Sync(4)
    for gate in ((0, 1), (1, 0)):
        yield clock(0, rst=0)
        for code in [0x60, 0x50, 0x50, 0x50, 0x5f]:
            yield clock(code)
        yield clock(0, *gate)
        yield clock(0)
    seeds = [0x1A2B3C4D, 0xDEADBEEF, 0xC0FFEE01]
    for seed in seeds:
        rng = random.Random(seed)
        yield clock(0, rst=0)
        for _ in range(4096):
            code = rng.randrange(16)
            code |= (rng.randrange(3) != 0) << 6
            code |= (rng.randrange(30) == 0) << 5
            code |= (rng.randrange(4) == 0) << 4
            yield clock(code, int(rng.randrange(193) != 0), int(rng.randrange(127) != 0))
        yield clock(0)
        yield clock(0)
    stats.update(random_cycles=12288, random_seeds=seeds, valid=valid,
                 frame_starts=starts, frame_done=dones, reset_or_stop=stopped)


if __name__ == "__main__":
    run("opu_sync_ctrl", vectors)
