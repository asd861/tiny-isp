"""Sanity-check the additional 3A reference formats without running a simulator."""

from random import Random
import unittest

from submodules.spu_3a_stats.rtl_vectors import _grid
from submodules.spu_3a_stats.stats_3a import analyze_frame
from submodules.spu_3a_stats.sweep_vectors import _check_bw, _trace, sample_word
from submodules.spu_3a_stats.timing_vectors import DONE, READY, VALID


class SweepTests(unittest.TestCase):
    def test_fields_and_clip_flags(self):
        cases = [(0x0000, (0, 0, 0, 0, 0, 1)), (0xFFFF, (255, 255, 255, 255, 1, 0)),
                 (0xF800, (63, 255, 0, 0, 0, 0)), (0x07E0, (127, 0, 255, 0, 0, 0)),
                 (0x001F, (63, 0, 0, 255, 0, 0)), (0x1083, (18, 16, 16, 24, 0, 0))]
        for code, expected in cases:
            word = sample_word(code)
            fields = tuple((word >> shift) & 255 for shift in (26, 18, 10, 2))
            self.assertEqual(fields + ((word >> 1) & 1, word & 1), expected)
            self.assertLess(word, 1 << 34)

    def test_ratio_saturation_and_noninteger_floor(self):
        for white in (0, 1, 2, 3):
            beats = _grid(4, 4, lambda x, y: 0xFFFF if y + x // 2 < white else 0,
                          lambda x, y: (x, y) == (2, 2))
            row = analyze_frame(beats, 4, 4)
            _check_bw(row, 3, white)
            self.assertEqual(row["registers"]["0x12"], (0, 85, 170, 255)[white])
            row["registers"]["0x12"] ^= 1
            with self.assertRaisesRegex(ValueError, "reference mismatch"):
                _check_bw(row, 3, white)

    def test_trace_stalls_hold_exact_payload(self):
        beats = _grid(4, 4, lambda x, y: y * 4 + x, lambda x, y: x < 2)
        ticks = list(_trace(beats, Random(42)))
        self.assertEqual(ticks.count(READY | DONE), 1)
        self.assertEqual(ticks[-97:], [READY | DONE] + [READY] * 96)
        expected = [b.tdata | b.tuser << 16 | b.tlast << 18 for b in beats]
        accepted = 0
        held = set()
        for tick in ticks:
            if tick & VALID:
                self.assertEqual(tick & (VALID - 1), expected[accepted])
                if tick & READY:
                    accepted += 1
                else:
                    held.add(accepted)
        self.assertEqual(accepted, len(beats))
        self.assertTrue({0, 3, 7, 10, 11, 15}.issubset(held))
