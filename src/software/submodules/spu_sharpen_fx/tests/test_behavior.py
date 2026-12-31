"""Directed arithmetic, window boundaries, frame configuration and backpressure."""

import random
import unittest

from general.axis import Beat
from submodules.spu_sharpen_fx.behavior import Sharpen


def line(words, raw=0, sof=True):
    return [Beat(word, 2 * (x < raw) + int(sof and x == 0), int(x == len(words) - 1))
            for x, word in enumerate(words)]


def green(values, **kwargs):
    return line([v << 5 for v in values], **kwargs)


class SharpenBehavior(unittest.TestCase):
    def check_stream(self, pixels, expected, **cfg):
        dut = Sharpen()
        rng = random.Random(561)
        index, offered, stalled = 0, None, None
        actual = []
        for _ in range(len(pixels) * 20 + 50):
            if index < len(pixels) and offered is None and rng.randrange(3):
                offered = pixels[index]
            ready = rng.randrange(3) != 0
            accept, result = dut.step(offered, ready, **cfg)
            if stalled is not None:
                self.assertEqual(result, stalled)
            stalled = result if not ready else None
            if accept and offered is not None:
                index += 1
                offered = None
            if result is not None and ready:
                actual.append(result)
        self.assertEqual(index, len(pixels))
        self.assertEqual(actual, expected)

    def test_split_edge_and_eol_flush(self):
        src = green([0, 0, 16, 24, 16, 16, 16, 16], raw=2)
        self.check_stream(src, green([0, 0, 16, 28, 14, 16, 16, 16], raw=2))
        self.check_stream(src, green([0, 0, 16, 0, 8, 0, 0, 16], raw=2), fx_mode=1)
        # Changing the last raw neighbor cannot change any filtered output.
        self.check_stream(green([0, 63, 16, 24, 16], raw=2),
                          green([0, 63, 16, 28, 16], raw=2))

    def test_short_runs_and_raw_breaks(self):
        src = (line([0xFFFF]) + line([7, 8], sof=False)
               + line([1, 2, 3, 4], raw=3, sof=False)
               + [Beat(0, 0, 0), Beat(0xFFFF, 0, 0), Beat(3, 2, 0),
                  Beat(0, 0, 0), Beat(0xFFFF, 0, 1)])
        self.check_stream(src, src, fx_mode=1)

    def test_negative_rounding_threshold_and_saturation(self):
        for coring, middle in enumerate([19, 19, 20, 20]):
            self.check_stream(green([20, 20, 21]), green([20, middle, 21]),
                              sharp_k=1, sharp_coring=coring)
        for gain, middle in enumerate([10, 11, 12, 14]):
            self.check_stream(green([8, 10, 8]), green([8, middle, 8]),
                              sharp_k=gain, sharp_coring=3)
        for row in ([0, 0xFFFF, 0], [0xFFFF, 0, 0xFFFF]):
            self.check_stream(line(row), line(row), sharp_k=3)

    def test_pixel_modes_and_bypass(self):
        src = line([0xFFFF, 0xFFFF, 0x07E0], raw=1)
        self.check_stream(src, line([0xFFFF, 0xFFDF, 0x7BEF], raw=1), fx_mode=2)
        self.check_stream(src, line([0xFFFF, 0x07E0, 0x07E0], raw=1), fx_mode=3)
        self.check_stream(line([0xF800, 0x07E0, 0x001F]),
                          line([0xF800, 0xF81F, 0x001F]), fx_mode=1)
        for mode in range(4):
            self.check_stream(src, src, en_sharp=0, fx_mode=mode)

    def test_sof_latches_only_on_handshake_and_reset_cancels(self):
        dut = Sharpen()
        a, b = line([0xFFFF, 0xFFFF], raw=1)
        c, = line([0xFFFF])
        self.assertEqual(dut.step(a, True, fx_mode=3), (True, None))
        self.assertEqual(dut.step(b, True, fx_mode=1), (True, None))
        self.assertEqual(dut.step(c, False, fx_mode=2), (False, a))
        self.assertEqual(dut.step(c, True, fx_mode=2), (True, a))
        self.assertEqual(dut.step(None, True), (True, Beat(0x07E0, 0, 1)))
        self.assertEqual(dut.step(None, True), (True, Beat(0xFFDF, 1, 1)))
        dut.step(a, True)
        dut.step(b, True)
        self.assertEqual(dut.step(None, False, rst_n=False), (False, None))
        for _ in range(4):
            self.assertEqual(dut.step(None, True), (True, None))
