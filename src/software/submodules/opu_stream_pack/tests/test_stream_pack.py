"""Validate the transaction API, both ready lines and the shared pixel slot."""

import unittest
from pathlib import Path

from general.axis import Beat
from submodules.opu_stream_pack import Nibble, Pack, pack_stream


class PackStreamTests(unittest.TestCase):
    def test_directed_table(self):
        path = Path(__file__).resolve().parents[1] / "vectors" / "directed.txt"
        table = [s.split() for s in path.read_text(encoding="ascii").splitlines()
                 if s and not s.startswith("#")]
        pixels = [Beat(int(w, 16), int(user), int(last)) for w, user, last, *_ in table]
        for gray in (0, 1):
            for lsb in (0, 1):
                expected = []
                for row, beat in zip(table, pixels):
                    digits = row[3 + 2 * gray + lsb]
                    expected.extend(Nibble(int(d, 16), bool(beat.tuser & 1) and i == 0,
                                           bool(beat.tlast) and i == len(digits) - 1)
                                    for i, d in enumerate(digits))
                self.assertEqual(pack_stream(iter(pixels), gray, lsb), expected)
        self.assertEqual(pack_stream([]), [])

    def test_two_sources_and_last_segment_reload(self):
        # Section 5.3 of the hardware spec, then exchange the two sources.
        blocked = Beat(0x1234, 1, 1)
        first = Beat(0xFFE0, 1, 0)
        second = Beat(0x07FF, 0, 1)
        offered = [None, first, second, second, second, second, None, None, None, None, None]
        outputs = [None, None] + [Nibble(int(d, 16), i == 0, i == 7)
                                  for i, d in enumerate("FFE007FF")] + [None]
        for test in (False, True):
            dut = Pack()
            for i, (pixel, nibble) in enumerate(zip(offered, outputs)):
                spu, pat = (blocked, pixel) if test else (pixel, blocked)
                ready = i in (0, 1, 5, 9, 10)
                self.assertEqual(dut.step_dual(spu, pat, test=test),
                                 (ready and not test, ready and test, nibble))

    def test_clear_at_every_phase(self):
        pixel = Beat(0xABCD, 1, 1)
        for gray in (0, 1):
            for test in (0, 1):
                for stop in ({"run": False}, {"rst_n": False}):
                    for phase in range(2 if gray else 4):
                        dut = Pack(gray)
                        dut.step_dual(pixel, pixel, test=test)
                        for _ in range(phase):
                            dut.step_dual(None, None, test=test)
                        self.assertEqual(dut.step_dual(pixel, pixel, test=test, **stop),
                                         (False, False, None))
                        self.assertEqual(dut.step_dual(None, None, test=test),
                                         (not test, bool(test), None))

    def test_legal_field_widths(self):
        for bad in (Beat(-1, 0, 0), Beat(65536, 0, 0), Beat(1, 4, 0), Beat(1, 0, 2)):
            with self.assertRaises(ValueError):
                pack_stream([bad])
        for gray, lsb in ((2, 0), (0, -1)):
            with self.assertRaises(ValueError):
                pack_stream([], gray, lsb)
            with self.assertRaises(ValueError):
                Pack(gray, lsb)
        with self.assertRaises(ValueError):
            Pack().step_dual(None, None, test=2)
