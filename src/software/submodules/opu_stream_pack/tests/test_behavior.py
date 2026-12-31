"""All 16-bit inputs, both nibble orders and transfer markers."""

import unittest

from general.axis import Beat
from submodules.opu_stream_pack.behavior import Nibble, Pack


class PackBehavior(unittest.TestCase):
    def test_all_pixel_values(self):
        for gray in (False, True):
            count = 2 if gray else 4
            for lsb in (False, True):
                pack = Pack(gray, lsb)
                for word in range(65536):
                    ready, nib = pack.step(Beat(word, 3, 1))
                    self.assertEqual((ready, nib), (True, None))
                    # Unpack with independent string ordering, including leading zeros.
                    g = (word // 32) % 64
                    digits = format(g * 4 + g // 16, "02x") if gray else format(word, "04x")
                    for i, digit in enumerate(digits[::-1] if lsb else digits):
                        ready, nib = pack.step(None)
                        self.assertEqual(ready, i == count - 1)
                        self.assertEqual(nib, Nibble(int(digit, 16), i == 0, i == count - 1))

    def test_stop_discards_remaining_segments(self):
        for gate in ({"run": False}, {"rst_n": False}):
            pack = Pack()
            pack.step(Beat(0xABCD, 1, 1))
            self.assertEqual(pack.step(None), (False, Nibble(10, True, False)))
            self.assertEqual(pack.step(Beat(0, 1, 1), **gate), (False, None))
            self.assertEqual(pack.step(None), (True, None))
