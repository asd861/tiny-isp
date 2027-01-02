#!/usr/bin/env python3
"""Prove models.py against the numbers printed in the gamma and sharpening specs."""
import unittest
from fractions import Fraction

import models as m
import spec_tables as t


class Gamma(unittest.TestCase):
    def test_table_5_5(self):
        for row in t.GAMMA_55:
            for sel in range(4):
                self.assertEqual(m.gamma_pixel(row[0], sel), row[sel], (hex(row[0]), sel))

    def test_table_5_6(self):
        for sel in range(4):
            self.assertEqual(len(t.GAMMA_56[sel]), 64)
            self.assertEqual(m.TONE[sel], t.GAMMA_56[sel])

    def test_integer_column_equals_exact_column(self):
        half = Fraction(1, 2)
        for v in range(64):
            e1 = 0 if v == 0 else (v * 5 * half + 7 if v <= 7 else
                                   v + 17 if v <= 28 else 32 + (v - 1) * half)
            e2 = 4 * v if v <= 7 else (32 + v - 8 if v <= 23 else 48 + (v - 24) * half)
            e3 = v * half if v <= 15 else (8 + 3 * (v - 16) * half if v <= 47 else 56 + (v - 48) * half)
            for sel, z in ((0, v), (1, e1), (2, e2), (3, e3)):
                self.assertEqual(m.tone(sel, v), min(63, max(0, z // 1)))

    def test_srgb_error_at_most_one(self):
        for v in range(64):
            u = v / 63.0
            e = 12.92 * u if u <= 0.0031308 else 1.055 * u ** (1 / 2.4) - 0.055
            self.assertLessEqual(abs(m.tone(1, v) - int(63 * e + 0.5)), 1)

    def test_stream_example_5_5(self):
        words = [0x2104 | m.SOF | m.RAW, 0x2104 | m.RAW, 0x2104, 0x2104 | m.EOL]
        self.assertEqual(m.gamma_stream(words, 1, 2),
                         [0x2104 | m.SOF | m.RAW, 0x2104 | m.RAW, 0x8410, 0x8410 | m.EOL])
        self.assertEqual(m.gamma_stream(words, 0, 2), words)


class Sharpen(unittest.TestCase):
    def test_single_channel(self):
        for top, lcr, k, cor, out in t.SHARP_SINGLE:
            self.assertEqual(m.sharp_channel(lcr[0], lcr[1], lcr[2], top, k, cor), out)

    def test_pixels(self):
        self.assertEqual(m.sharp_pixel(0xF800, 0x07E0, 0x001F, 1, 0, 0), 0xF81F)
        self.assertEqual(m.sharp_pixel(None, 0xFFFF, None, 2, 0, 0), 0xFFDF)
        self.assertEqual(m.sharp_pixel(None, 0x07E0, None, 2, 0, 0), 0x7BEF)
        self.assertEqual(m.sharp_pixel(None, 0xFFFF, None, 3, 0, 0), 0x07E0)
        self.assertEqual(m.sharp_pixel(None, 0xF800, None, 3, 0, 0), 0x0000)

    def row(self, mode):
        w = [g << 5 for g in t.SHARP_ROW_IN]
        w[0] |= m.SOF | m.RAW
        w[1] |= m.RAW
        w[7] |= m.EOL
        return [(x >> 5) & 63 for x in m.sharpen_stream(w, 1, mode, 1, 0)]

    def test_split_row(self):
        self.assertEqual(self.row(0), t.SHARP_ROW_00)
        self.assertEqual(self.row(1), t.SHARP_ROW_01)

    def test_pause_example(self):
        w = [(16 << 5) | m.SOF, 24 << 5, 16 << 5, (16 << 5) | m.EOL]
        self.assertEqual([(x >> 5) & 63 for x in m.sharpen_stream(w, 1, 0, 1, 0)], [16, 28, 14, 16])


if __name__ == "__main__":
    unittest.main()
