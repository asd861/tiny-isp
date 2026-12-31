"""Drive the real exposure loop to each rail before testing WB frame capture."""

from itertools import product
from pathlib import Path

from PIL import Image

from .vectors import config, write_vectors


# Testbench schedule only: pending AE, operation, stall length, pending RGB.
LOAD, HOLD, PRIME, PROBE, FOLLOW = range(5)
GAINS = (0, 4, 15)
BIASES = (-8, 0, 7)
WAITS = (0, 1, 5, 32)


def combinations():
    return product(GAINS, BIASES, (0, 1), (0, 1), WAITS)


def write_config_vectors(directory):
    """Keep shadow writes separate from the per-frame Golden expectations."""
    root = Path(directory)
    events = []
    # Every component of this pixel is 4 in RGB565, so after WB each
    # component directly exposes the effective gain code (unless raw).
    sample = Image.new("RGB", (4, 4), (32, 16, 32))
    dark = Image.new("RGB", (4, 4), "black")
    bright = Image.new("RGB", (4, 4), "white")

    def frame(op, image, gains, auto, split=0, wait=0, writes=0, next_ae=0):
        events.append((next_ae << 21) | (op << 18) | (wait << 12) | writes)
        r, g, b = gains
        return image, config(blc_offset=0, gain_r=r, gain_g=g, gain_b=b,
                             auto_ae_en=auto, split_demo_en=split, split_x=1)

    def cases():
        high = (15, 15, 15)
        for gain, bias, auto, raw, wait in combinations():
            gains = (gain, (gain + 5) % 16, 15 - gain)
            word = (gains[0] << 8) | (gains[1] << 4) | gains[2]
            # Stage AE=1 and three gains. HOLD must keep all four active
            # fields unchanged, even in cases that do not need priming.
            yield frame(LOAD, sample, high, 0, writes=word, next_ae=1)
            yield frame(HOLD, sample, high, 0, writes=0xfff if bias else word,
                        next_ae=1 if bias else auto)
            for remaining in range(abs(bias), 0, -1):
                yield frame(PRIME, dark if bias > 0 else bright, high, 1,
                            writes=word if remaining == 1 else 0xfff,
                            next_ae=auto if remaining == 1 else 1)
            # Red is written on the copy edge. AE is disabled later in PROBE.
            yield frame(PROBE, sample, gains, auto, raw, wait, writes=(15-gain) << 8)
            yield frame(FOLLOW, sample, (15-gain, gains[1], gains[2]), 0, writes=0xfff)

    data = write_vectors(root, "otu", cases())
    probes = [r for e, r in zip(events, data["frames"]) if (e >> 18) & 7 == PROBE]
    if [r["prev_ae_delta"] for r in probes] != [key[1] for key in combinations()]:
        raise ValueError("Priming frames failed to establish requested AE offsets")
    (root / "events.memh").write_text("".join(f"{e:06x}\n" for e in events), encoding="ascii")
    return data
