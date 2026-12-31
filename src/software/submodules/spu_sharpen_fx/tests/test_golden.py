"""Independent whole-row / cycle comparison, fixed vectors and full channel domains."""

from itertools import product
from pathlib import Path
import random
import unittest

from general.axis import Beat, StreamInfo, read_memh, read_trace, write_memh, write_trace
from submodules.spu_sharpen_fx import Sharpen, process_stream
from submodules.spu_sharpen_fx.sharpen_fx import _sharp


VECTORS = Path(__file__).resolve().parents[1] / "vectors"


def directed():
    rows = [
        [0, 0, 16 << 5, 24 << 5, 16 << 5, 16 << 5, 16 << 5, 16 << 5],
        [0, 65535, 0, 65535, 0, 0xf800, 0x07e0, 0x001f],
        [640, 640, 672, 640, 640, 608, 640, 640],
        [0x7bef, 0x07e0, 0xf800, 0xffff, 0x001f, 0, 0x7800, 0x1234],
    ]
    pixels = [Beat(word, 2 * int(y == 0 and x < 2) + int(x == y == 0), int(x == 7))
              for y, row in enumerate(rows) for x, word in enumerate(row)]
    yield "directed_in", pixels
    yield "directed_out_bypass", process_stream(pixels, 8, en_sharp=0)
    for mode in range(4):
        yield f"directed_out_fx{mode}", process_stream(pixels, 8, fx_mode=mode)


def cycle_stream(src, cfg, random_stalls=False):
    model = Sharpen()
    rng = random.Random(0x5FAC)
    out = []
    index, pending = 0, None
    for _ in range(12 * len(src) + 64):
        if pending is None and index < len(src) and (not random_stalls or rng.randrange(3)):
            pending = src[index]
        ready = not random_stalls or rng.randrange(3) != 0
        ok, result = model.step(pending, ready, **cfg)
        if ok and pending is not None:
            pending = None
            index += 1
        if result is not None and ready:
            out.append(result)
        if len(out) == len(src):
            return out
    raise AssertionError("stream did not drain")


class Golden(unittest.TestCase):
    def test_vectors(self):
        for name, expected in directed():
            beats, info = read_trace(VECTORS / (name + ".axis"))
            self.assertEqual(info, StreamInfo(8, 4, 1, "RGB565"))
            self.assertEqual(beats, expected)
            self.assertEqual(read_memh(VECTORS / (name + ".memh")), expected)

    def test_all_config_words(self):
        rng = random.Random(0x51A)
        for en, mode, k, t in product(range(2), range(4), range(4), range(4)):
            cfg = dict(en_sharp=en, fx_mode=mode, sharp_k=k, sharp_coring=t)
            src = [Beat(rng.randrange(65536), (2 if rng.randrange(5) == 0 else 0)
                        | int(i % 128 == 0), int(i % 16 == 15)) for i in range(256)]
            self.assertEqual(process_stream(src, 16, **cfg), cycle_stream(src, cfg, True))

    def test_all_pixel_words(self):
        src = [Beat(x, int(x == 0), int(x % 256 == 255)) for x in range(65536)]
        for mode in (2, 3):
            cfg = dict(fx_mode=mode)
            self.assertEqual(process_stream(src, 256, **cfg), cycle_stream(src, cfg))

    def test_all_sharp_neighborhoods(self):
        # R and B use the same 5-bit function. Cover every triple and every gain/threshold.
        for maximum in (31, 63):
            for a, b, c in product(range(maximum + 1), repeat=3):
                hp = 2 * b - a - c
                for threshold in (0, 1, 2, 4):
                    h = hp if abs(hp) >= threshold else 0
                    for gain, delta in ((0, 0), (1, h >> 2), (2, h >> 1), (4, h)):
                        expected = min(maximum, max(0, b + delta))
                        if _sharp(a, b, c, maximum, gain, threshold) != expected:
                            self.fail((a, b, c, maximum, gain, threshold))

    def test_bad_streams(self):
        for bad in ([Beat(0, 1, 1)], [Beat(0, 1, 0)], [Beat(0, 1, 0), Beat(1, 1, 1)],
                    [Beat(0x10000, 0, 0)], [Beat(0, 4, 0)], [Beat(0, 0, 2)]):
            with self.assertRaises(ValueError):
                process_stream(bad, 2)
        for cfg in (dict(sharp_k=4), dict(en_sharp=-1), dict(fx_mode=-1), dict(sharp_coring=4)):
            with self.assertRaises(ValueError):
                process_stream([], 1, **cfg)
        self.assertEqual(process_stream([Beat(0xffff, 0, 1)], 1, fx_mode=2), [Beat(0xffff, 0, 1)])


if __name__ == "__main__":
    for stem, words in directed():
        write_trace(VECTORS / (stem + ".axis"), words, StreamInfo(8, 4, 1, "RGB565"), annotate=True)
        write_memh(VECTORS / (stem + ".memh"), words)
