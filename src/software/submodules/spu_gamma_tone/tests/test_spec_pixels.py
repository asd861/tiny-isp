"""按规格独立验收四条曲线、RGB565 打包和旁路，不依赖模型内部中间量。"""

import math
import sys
import unittest
from fractions import Fraction
from itertools import product
from pathlib import Path

if not __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parents[3]))

from submodules.spu_gamma_tone import process_pixel, tone_curve6


def reference6(v, mode):
    """用直线的上下包络求结果。保留半码精度，最后一次性取整与限幅。"""
    if mode == 0:
        twice = 2 * v
    elif mode == 1:
        # v=7 时两条线给出 24.5 和 24，向下取整均为 24。
        twice = 0 if v == 0 else min(5 * v + 14, 2 * v + 34, v + 63)
    elif mode == 2:
        twice = min(8 * v, 2 * v + 48, v + 72)
    elif mode == 3:
        # 将中段 1.5v - 16 限制在两条斜率为 0.5 的直线之间。
        twice = max(v, min(3 * v - 32, v + 64))
    else:
        raise ValueError("invalid mode")
    return min(63, max(0, twice // 2))


def rescale(x, old_max, new_max):
    """归一化后就近取整。31 和 63 都是奇数，不存在恰好半码的取舍。"""
    return round(Fraction(x * new_max, old_max))


class TestSpecPixels(unittest.TestCase):
    def test_all_256_curve_codes(self):
        for mode in range(4):
            values = [tone_curve6(v, mode) for v in range(64)]
            for v, actual in enumerate(values):
                with self.subTest(mode=mode, v=v):
                    self.assertIs(type(actual), int)
                    self.assertEqual(actual, reference6(v, mode))
            self.assertEqual((values[0], values[-1]), (0, 63))
            self.assertEqual(values, sorted(values))

    def test_knees_and_saturation(self):
        cases = (
            (1, (0, 1, 7, 8, 28, 29, 62, 63), (0, 9, 24, 25, 45, 46, 62, 63)),
            (2, (7, 8, 23, 24, 53, 54, 55, 63), (28, 32, 47, 48, 62, 63, 63, 63)),
            (3, (1, 15, 16, 32, 47, 48, 62, 63), (0, 7, 8, 32, 54, 56, 63, 63)),
        )
        for mode, inputs, expected in cases:
            with self.subTest(mode=mode):
                self.assertEqual(tuple(tone_curve6(x, mode) for x in inputs), expected)

    def test_12_rgb565_examples_in_all_modes(self):
        # 首列既是输入，也是 00 的预期输出。直接采用规格样例作独立锚点。
        rows = (
            (0x0000, 0x0000, 0x0000, 0x0000),
            (0x1082, 0x4228, 0x4208, 0x0841),
            (0x2104, 0x632C, 0x8410, 0x1082),
            (0x4208, 0x8430, 0xA514, 0x2104),
            (0x8410, 0xC5F8, 0xD69A, 0x8410),
            (0xCB26, 0xE54E, 0xF612, 0xE2A3),
            (0x07C0, 0x07C0, 0x07E0, 0x07E0),
            (0x06A0, 0x0740, 0x07C0, 0x0740),
            (0x06C0, 0x0740, 0x07E0, 0x0760),
            (0x7800, 0xB800, 0xC800, 0x7000),
            (0x8000, 0xC000, 0xD000, 0x8000),
            (0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF),
        )
        for row in rows:
            with self.subTest(pixel=f"0x{row[0]:04X}"):
                self.assertEqual(tuple(process_pixel(row[0], m) for m in range(4)), row)

    def test_all_1048576_pixel_and_control_inputs(self):
        """每个输入字覆盖 4 种模式、2 种使能和 2 种分屏标记。"""
        checked = 0
        for mode in range(4):
            green = [reference6(x, mode) for x in range(64)]
            rb = [rescale(green[rescale(x, 31, 63)], 63, 31) for x in range(32)]
            for enabled, raw in product((0, 1), repeat=2):
                for pixel in range(65536):
                    expected = pixel
                    if enabled and not raw:
                        r, gb = divmod(pixel, 2048)
                        g, b = divmod(gb, 32)
                        expected = 2048 * rb[r] + 32 * green[g] + rb[b]
                    actual = process_pixel(pixel, mode, en_gamma=enabled, left_raw=raw)
                    if actual != expected or type(actual) is not int:
                        self.fail(
                            f"pixel=0x{pixel:04X} sel={mode:02b} en={enabled} LEFT_RAW={raw} "
                            f"expected=0x{expected:04X} got={actual!r}"
                        )
                    checked += 1
        self.assertEqual(checked, 1_048_576)

    def test_srgb_within_one_code_per_output_channel(self):
        """与标准曲线比较时允许 1 码，与整数规格比较时始终要求完全相等。"""
        for name, weight, peak in (("R", 2048, 31), ("G", 32, 63), ("B", 1, 31)):
            for x in range(peak + 1):
                u = rescale(x, peak, 63) / 63
                encoded = 12.92 * u if u <= 0.0031308 else 1.055 * u ** (1 / 2.4) - 0.055
                target = rescale(math.floor(encoded * 63 + 0.5), 63, peak)
                actual = process_pixel(x * weight, 1) // weight
                with self.subTest(channel=name, x=x):
                    self.assertLessEqual(abs(actual - target), 1)

    def test_out_of_range_fields_raise_value_error(self):
        for value, mode in ((-1, 0), (64, 0), (0, -1), (0, 4)):
            with self.subTest(value=value, mode=mode):
                self.assertRaises(ValueError, tone_curve6, value, mode)
        for args in ((-1, 1), (65536, 1), (0, -1), (0, 4),
                     (0, 1, -1), (0, 1, 2), (0, 1, 1, -1), (0, 1, 1, 2)):
            with self.subTest(args=args):
                self.assertRaises(ValueError, process_pixel, *args)


if __name__ == "__main__":
    unittest.main(verbosity=2)
