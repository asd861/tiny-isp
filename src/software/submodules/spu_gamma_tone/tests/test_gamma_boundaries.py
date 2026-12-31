"""Independent RGB565 checks and directed examples for the Gamma hardware spec."""

import unittest

from general.axis import Beat, TUSER_LEFT_RAW, TUSER_SOF
from submodules.spu_gamma_tone import process_pixel, process_stream, tone_curve6
from submodules.spu_gamma_tone.tests.test_gamma_tone import EXPECTED_LUT6


def expected_rgb565(pixel, sel):
    """Reference using base-32/64 digits instead of the model's masks and shifts."""
    lut = EXPECTED_LUT6[sel]
    r, gb = divmod(pixel, 2048)
    g, b = divmod(gb, 32)
    # Nearest 6-bit level is equivalent to copying bit 4 into bit 0.
    red = lut[round(63 * r / 31)] // 2
    blue = lut[round(63 * b / 31)] // 2
    return (red * 64 + lut[g]) * 32 + blue


class TestGammaBoundaries(unittest.TestCase):
    def test_rgb565_against_hand_derived_table(self):
        for sel in EXPECTED_LUT6:
            for pixel in range(65536):
                expected = expected_rgb565(pixel, sel)
                actual = process_pixel(pixel, sel)
                if actual != expected:
                    self.fail(f'sel={sel} input={pixel:04X} expected={expected:04X} got={actual:04X}')

    def test_saturation_and_rounding(self):
        # Night pre-clamp values: 0, 62, 63, 63, 64, 67. A 6-bit temporary
        # before the clamp would turn the last two values into 0 and 3.
        for v, expected in ((0, 0), (53, 62), (54, 63), (55, 63), (56, 63), (63, 63)):
            with self.subTest(green=v):
                self.assertEqual(process_pixel(v << 5, 2), expected << 5)
        self.assertEqual(tone_curve6(27, 1), 44)
        self.assertEqual(tone_curve6(7, 1), 24)  # floor(2.5 * 7 + 7)
        self.assertEqual(process_pixel(0xFFFF, 1), 0xFFFF)
        self.assertEqual(process_pixel(0xFFFF, 2), 0xFFFF)

    def test_nonblack_first_pixel_and_split(self):
        # Static per-frame expectations for future SOF/ready RTL tests. A black
        # first pixel could conceal using the previous frame's curve.
        for sel, mapped in ((2, 0x4208), (1, 0x4228)):
            for split in (False, True):
                with self.subTest(sel=sel, split=split):
                    frame, expected = [], []
                    for i in range(16):
                        x = i % 4
                        raw = split and x < 2
                        user = (TUSER_SOF if i == 0 else 0) | (TUSER_LEFT_RAW if raw else 0)
                        last = int(x == 3)
                        frame.append(Beat(0x1082, user, last))
                        expected.append(Beat(0x1082 if raw else mapped, user, last))
                    self.assertEqual(process_stream(frame, en_gamma=1, gamma_sel=sel), expected)


if __name__ == '__main__':
    unittest.main()
