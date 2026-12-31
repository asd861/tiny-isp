"""Deterministic OTU stream tests with an independent clock driver and scoreboard."""

import itertools
import random
import unittest

from general.axis import Beat
from submodules.otu_dvp_rx import dvp_to_beats
from submodules.otu_dvp_rx.dvp_rx import _decode
from submodules.otu_motion_guard import detect_motion
from submodules.otu_motion_guard.motion_guard import _process_stream


def _frames(rng, width, height, gray):
    size = width * height
    top = 255 if gray else 65535
    black, white = [0] * size, [top] * size
    noise = [rng.randrange(top + 1) for _ in range(size)]
    changed = noise.copy()
    q = rng.randrange(4)
    for y in range(height):
        for x in range(width):
            if (x >= width // 2) + 2 * (y >= height // 2) == q:
                changed[y * width + x] = top
    return [black, white, white, black, noise, noise, changed, noise]


def _encode(frames, width, gray, lsb, hp, vp, rng):
    """Allow at least 96 clocks from the final sampled nibble to the next raw VSYNC."""
    for frame in frames:
        for _ in range(rng.randint(2, 5)):
            yield rng.randrange(16), hp, 1 - vp
        for _ in range(rng.randint(2, 8)):
            yield rng.randrange(16), hp, vp
        for index, value in enumerate(frame):
            digits = format(value, "02X" if gray else "04X")
            for digit in (digits[::-1] if lsb else digits):
                if rng.random() < 0.16:
                    for _ in range(rng.randint(1, 4)):
                        yield rng.randrange(16), hp, vp
                yield int(digit, 16), 1 - hp, vp
            if (index + 1) % width == 0:
                # 95 idle clocks put the next VSYNC edge exactly 96 clocks later.
                blank = rng.randint(95, 112) if index + 1 == len(frame) else rng.randint(1, 6)
                for _ in range(blank):
                    yield rng.randrange(16), hp, vp


def _jitter(pins, en, pol, hp, vp, rng, periods, phases):
    """One selected edge every 5..13 clocks, high and low each >= 2 clocks."""
    if not en:
        for n, h, v in pins:
            yield n, h, v, rng.randrange(2)
        return
    phase = rng.randrange(8)
    phases.add(phase)
    for _ in range(phase):
        yield 0, hp, vp, pol
    for n, h, v in pins:
        period = rng.randint(5, 13)
        periods.add(period)
        pulse = rng.randint(2, period - 2)
        yield n, h, v, pol  # Setup cycle before each selected edge.
        for _ in range(pulse):
            yield n, h, v, 1 - pol
        # Deliberately different data on the unselected edge.
        for _ in range(period - pulse - 1):
            yield n ^ 15, h, v, pol


def _rgb565(word, gray):
    if not gray:
        return word
    bits = format(word, "08b")
    return int(bits[:5] + bits[:6] + bits[:5], 2)


def _signature(words, width, height):
    """RGB bit replication and luma independently from the repository helpers."""
    levels = []
    for word in words:
        digits = format(word, "016b")
        channels = (digits[:5], digits[5:11], digits[11:])
        r, g, b = (int((bits * 2)[:8], 2) for bits in channels)
        levels.append((77 * r + 150 * g + 29 * b) // 256)
    # Random geometry is limited to 4, 8, 12 and 16 pixels per axis.
    positions = {4: (0, 1), 8: (0, 1, 2, 3), 12: (0, 2, 3, 5), 16: tuple(range(8))}
    xs, ys = positions[width], positions[height]
    means = []
    for top in (0, height // 2):
        for left in (0, width // 2):
            total = sum(levels[(top+y)*width + left+x] for y in ys for x in xs)
            means.append(16 * total // (len(xs) * len(ys)))
    return tuple(means)


class TestRandomOTU(unittest.TestCase):
    def test_camera_timing_and_motion(self):
        periods, phases = set(), set()
        rng = random.Random(0xD0F565)
        cases = frames_checked = pixels_checked = hits = 0
        for gray, lsb, en, pol, hp, vp in itertools.product((0, 1), repeat=6):
            for _ in range(2):
                seed = rng.getrandbits(32)
                with self.subTest(seed=seed, gray=gray, lsb=lsb, en=en, pol=pol, hp=hp, vp=vp):
                    case_rng = random.Random(seed)
                    w, h = (4 * case_rng.randint(1, 4) for _ in range(2))
                    data = _frames(case_rng, w, h, gray)
                    pins = _encode(data, w, gray, lsb, hp, vp, case_rng)
                    raw = _jitter(pins, en, pol, hp, vp, case_rng, periods, phases)
                    beats = _decode(
                        raw, w, h, gray, lsb, pclk_en=en, pclk_pol=pol,
                        href_pol=hp, vsync_pol=vp, strict_blanking=True)
                    words = [[_rgb565(word, gray) for word in frame] for frame in data]
                    expected = [Beat(word, int(i == 0), int((i + 1) % w == 0))
                                for frame in words for i, word in enumerate(frame)]
                    self.assertEqual(len(beats), len(expected))
                    for i, (beat, ref) in enumerate(zip(beats, expected)):
                        self.assertEqual(beat, ref, "beat {}".format(i))
                    threshold = case_rng.choice([0, 1, 16, 255, case_rng.randrange(256)])
                    actual = _process_stream(iter(beats), w, h, threshold)
                    self.assertEqual(len(actual), len(data))
                    prev = None
                    for frame, (sig, hit) in zip(words, actual):
                        ref = _signature(frame, w, h)
                        self.assertEqual(sig, ref)
                        wake = prev is not None and max(
                            abs(a - b) for a, b in zip(ref, prev)) >= threshold * 4
                        self.assertEqual(hit, wake)
                        prev = ref
                        hits += hit
                    cases += 1
                    frames_checked += len(data)
                    pixels_checked += len(beats)
        self.assertEqual(periods, set(range(5, 14)))
        self.assertEqual(phases, set(range(8)))
        print("OTU seed=0xD0F565 cases={} frames={} pixels={} hits={} "
              "periods=5..13 phases=0..7".format(cases, frames_checked, pixels_checked, hits))

    def test_threshold_codes_both_directions(self):
        # Last valid register code becomes 1020 rather than wrapping to 252.
        rng = random.Random(0x84)
        for threshold in range(256):
            for difference in {max(0, threshold * 4 - 1), threshold * 4, threshold * 4 + 1}:
                q = rng.randrange(4)
                prev = [rng.randint(0, 4080 - difference) for _ in range(4)]
                cur = prev.copy()
                cur[q] += difference
                for a, b in ((prev, cur), (cur, prev)):
                    self.assertEqual(detect_motion(a, b, threshold), difference >= threshold * 4)

    def test_invalid_raw_samples_and_overflow(self):
        for invalid in [None, (), (0, 0, 1), (16, 0, 1, 1), (-1, 0, 1, 1)]:
            with self.subTest(sample=invalid):
                with self.assertRaises(ValueError):
                    dvp_to_beats([invalid], 4, 4)
        for threshold in (-1, 256):
            with self.assertRaises(ValueError):
                detect_motion(None, (0,) * 4, threshold)


if __name__ == "__main__":
    unittest.main()
