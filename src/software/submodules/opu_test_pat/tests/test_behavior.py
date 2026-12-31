"""Color pattern at minimum, fractional and maximum bar widths."""

import unittest

from general.axis import Beat
from submodules.opu_test_pat.behavior import Pattern


class PatternBehavior(unittest.TestCase):
    def test_all_legal_widths(self):
        colors = [0xFFFF, 0xFFE0, 0x07FF, 0x07E0, 0xF81F, 0xF800, 0x001F, 0]
        for w in range(4, 1021, 4):
            pat = Pattern(w, 4)
            cuts = [(i * (w // 4) + 1) // 2 for i in range(1, 8)]
            for x in range(w):
                bar = sum(x >= cut for cut in cuts)
                self.assertEqual(pat.step(True), Beat(colors[bar], int(x == 0), int(x == w - 1)))

    def test_sleep_during_stalled_sof_drains_one_frame(self):
        pat = Pattern(4, 4)
        self.assertIsNone(pat.step(True, force_sleep=True))
        first = pat.step(False)
        self.assertEqual(first, Beat(0xFFFF, 1, 0))
        self.assertEqual(pat.step(False, force_sleep=True), first)
        outputs = [pat.step(True, force_sleep=True) for _ in range(160)]
        self.assertEqual(outputs[0], first)
        self.assertEqual(sum(p is not None for p in outputs), 16)
        self.assertEqual([i for i, p in enumerate(outputs) if p and p.tlast], [3, 7, 11, 15])
        self.assertEqual(pat.step(True), first)

    def test_disable_and_reset_restart(self):
        for gate in ({"enable": False}, {"run": False}, {"rst_n": False}):
            pat = Pattern(8, 4)
            first = pat.step(True)
            self.assertIsNone(pat.step(True, **gate))
            self.assertEqual(pat.step(True), first)
        for w, h in [(0, 4), (4, 0)]:
            self.assertIsNone(Pattern(w, h).step(True))
