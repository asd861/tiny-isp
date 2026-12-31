"""Generate opu_test_pat stimuli and compare all output bits on every cycle."""

from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "common"))
from vector_check import run
from submodules.opu_test_pat import Pattern


MASK = (1 << 20) - 1
SEED = 0x8BA2


class Source:
    """One stable configuration, with synchronous reset between configurations."""

    def __init__(self, stats, width, height, gray):
        self.stats = stats
        self.pat = Pattern(width, height, gray)
        self.cfg = (width // 4) | ((height // 4) << 8) | (gray << 16)

    def cycle(self, ready=True, *, rst_n=True, run=True, enable=True, sleep=False):
        stim = (self.cfg | (sleep << 17) | (enable << 18) | (run << 19)
                | (rst_n << 20) | (ready << 21))
        beat = self.pat.step(ready, rst_n=rst_n, run=run, enable=enable,
                             force_sleep=sleep)
        stats = self.stats
        stats["reset_cycles"] += int(not rst_n)
        stats["sleep_cycles"] += int(sleep)
        if beat is None:
            stats["invalid_cycles"] += 1
            return stim, 0, MASK
        if ready:
            stats["handshakes"] += 1
            stats["sof"] += beat.tuser
            stats["eol"] += beat.tlast
            stats["complete_frames"] += int(self.pat.gap != 0)
        else:
            stats["stalls"] += 1
        return stim, (1 << 19) | (beat.tlast << 18) | (beat.tuser << 16) | beat.tdata, MASK


def vectors(full, stats):
    rng = random.Random(SEED)
    dims = range(4, 1021, 4) if full else (4, 8, 12, 160, 508, 512, 516, 1020)
    stats.update(seed=SEED, reset_cycles=0, sleep_cycles=0, invalid_cycles=0,
                 handshakes=0, stalls=0, sof=0, eol=0, complete_frames=0,
                 widths_per_format=len(dims), heights_per_format=len(dims),
                 columns_per_format=sum(dims), random_cycles=0)

    for gray in (False, True):
        # Zero is representable by the register interface but suppresses output.
        for w, h in ((0, 0), (0, 1020), (1020, 0)):
            src = Source(stats, w, h, gray)
            yield src.cycle(rst_n=False)
            yield src.cycle()
            yield src.cycle(False)

        # Stop in the middle of a row, hold the very first beat, drain a frame
        # on a sleep request, then verify that a new frame waits for release.
        src = Source(stats, 12, 4, gray)
        for gate in (dict(rst_n=False), dict(run=False), dict(enable=False)):
            yield src.cycle(**gate)
            yield src.cycle(sleep=True)
            yield src.cycle()
            yield src.cycle(False)
        yield src.cycle(rst_n=False)
        yield src.cycle(False)
        for _ in range(8):
            yield src.cycle(False, sleep=True)
        for index in range(48):
            if index % 12 == 11:
                yield src.cycle(False, sleep=True)
            yield src.cycle(sleep=True)
        for _ in range(110):
            yield src.cycle(ready=rng.randrange(2), sleep=True)
        yield src.cycle()

        # Verify consecutive frames, counting through blanking with ready low.
        for _ in range(47):
            yield src.cycle()
        for _ in range(97 if gray else 99):
            yield src.cycle(False)
        yield src.cycle()
        for _ in range(47):
            yield src.cycle()
        yield src.cycle()
        yield src.cycle(rst_n=False)
        yield src.cycle()

        # Every column and every legal end-of-line value. Include the following
        # row's first beat to distinguish EOL from a true frame transition.
        for w in dims:
            src = Source(stats, w, 4, gray)
            yield src.cycle(rst_n=False)
            for _ in range(w + 1):
                yield src.cycle()

        # Four-pixel rows make the exhaustive last-row test tractable.
        for h in dims:
            src = Source(stats, 4, h, gray)
            yield src.cycle(rst_n=False)
            for _ in range(4 * h):
                yield src.cycle()
            yield src.cycle()  # must already be in blanking

        if full:
            src = Source(stats, 160, 120, gray)
            yield src.cycle(rst_n=False)
            for _ in range(160 * 120 + 1):
                yield src.cycle()

        # Small frames repeatedly encounter stalls at SOF/EOL and in blanking.
        for w, h in ((4, 4), (12, 8), (1020, 1020)):
            src = Source(stats, w, h, gray)
            yield src.cycle(rst_n=False)
            for _ in range(4096 if full else 512):
                stats["random_cycles"] += 1
                yield src.cycle(rng.randrange(4) != 0, sleep=rng.randrange(5) == 0,
                                run=rng.randrange(191) != 0, rst_n=rng.randrange(257) != 0)


if __name__ == "__main__":
    run("opu_test_pat", vectors)
