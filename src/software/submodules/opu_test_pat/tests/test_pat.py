"""批量图案、逐拍协议与交付向量交叉检查。"""

import random
import unittest
from pathlib import Path

from general.axis import Beat, StreamInfo, check_video_stream, read_memh, read_trace
from submodules.opu_test_pat import Pattern, generate_color_bars


class PatternGolden(unittest.TestCase):
    def test_default_and_extreme_sizes(self):
        self.assertEqual(len(generate_color_bars()), 160 * 120)
        for gray in (False, True):
            stream = generate_color_bars(1020, 1020, gray=gray)
            self.assertEqual(len(stream), 1020 * 1020)
            self.assertEqual(stream[0], Beat(0xFFFF, 1, 0))
            self.assertEqual(stream[-1], Beat(0, 0, 1))
            self.assertEqual(stream[-1020], Beat(0xFFFF, 0, 0))
        self.assertEqual([b.tdata for b in generate_color_bars(4, 4)[:4]],
                         [0xFFFF, 0x07FF, 0xF81F, 0x001F])

    def test_illegal_config(self):
        for size in (0, 1, 6, -4, 1024, 4.0):
            for w, h in ((size, 4), (4, size)):
                with self.assertRaises(ValueError):
                    generate_color_bars(w, h)
            if size == 0:
                self.assertIsNone(Pattern(0, 0).step(True))
            else:
                with self.assertRaises(ValueError):
                    Pattern(size, 4)
        for n in (False, 0, -1, 1.5):
            with self.assertRaises(ValueError):
                generate_color_bars(frames=n)
        with self.assertRaises(ValueError):
            generate_color_bars(gray=2)

    def test_both_models_every_column(self):
        for gray in (False, True):
            for width in range(4, 1021, 4):
                pat = Pattern(width, 4, gray)
                row = generate_color_bars(width, 4, gray=gray)[:width]
                self.assertEqual(row, [pat.step(True) for _ in range(width)])

    def test_gray_recovered_bytes(self):
        row = generate_color_bars(8, 4, gray=True)[:8]
        greens = [(b.tdata >> 5) & 63 for b in row]
        self.assertEqual([(g << 2) | (g >> 4) for g in greens],
                         [255, 219, 182, 146, 109, 73, 36, 0])

    def test_random_stalls_and_exact_gap(self):
        rng = random.Random(0x8BA2)
        for gray in (False, True):
            pat = Pattern(12, 4, gray)
            stream = generate_color_bars(12, 4, 3, gray)
            self.assertEqual(check_video_stream(stream, 12, 4), [])
            for index, expected in enumerate(stream):
                if index and expected.tuser:
                    for _ in range(97 if gray else 99):
                        self.assertIsNone(pat.step(rng.randrange(2), force_sleep=True))
                for _ in range(rng.randrange(5)):
                    self.assertEqual(pat.step(False), expected)
                self.assertEqual(pat.step(True), expected)

    def test_checked_in_vectors(self):
        directory = Path(__file__).resolve().parents[1] / "vectors"
        for gray, name in enumerate(("rgb565", "gray8")):
            expected = generate_color_bars(12, 4, gray=gray)
            stream, info = read_trace(directory / (name + ".axis"))
            self.assertEqual(info, StreamInfo(12, 4, 1, "RGB565"))
            self.assertEqual(stream, expected)
            self.assertEqual(read_memh(directory / (name + ".memh")), expected)
