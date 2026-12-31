from pathlib import Path
import random
import unittest

from PIL import Image
from submodules.opu_stream_pack.behavior import Nibble
from submodules.opu_sync_ctrl import Pins, Sync, sync_stream
from submodules.preview import render


class SyncControlTest(unittest.TestCase):
    def test_vectors(self):
        data, expected = [], [Pins()]
        path = Path(__file__).resolve().parents[1] / "vectors/four_lines.txt"
        for row in path.read_text().splitlines():
            if not row.startswith("#"):
                a = [int(v, 16) for v in row.split()]
                data.append(Nibble(*a[:3]))
                expected.append(Pins(*a[3:]))
        self.assertEqual(sync_stream(data, 4), expected)

    def test_all_heights(self):
        rng = random.Random(0x341)
        for h in range(4, 1021, 4):
            data = [Nibble(i & 15, i == 0, 1) for i in range(h)]
            data.insert(rng.randrange(h), None)
            ref = sync_stream(data, h)
            self.assertEqual(sum(p.opu_frame_done for p in ref), 1)
            self.assertTrue(ref[-1].opu_frame_done)
            sync = Sync(h)
            self.assertEqual(ref, [sync.step(n) for n in data + [None]])

    def test_random_restarts(self):
        rng = random.Random(0x775)
        fragments = [None if rng.randrange(3) == 0 else
                     Nibble(rng.randrange(16), rng.randrange(41) == 0, rng.randrange(5) == 0)
                     for _ in range(8192)]
        sync = Sync(4)
        self.assertEqual(sync_stream(fragments, 4),
                         [sync.step(n) for n in fragments + [None]])

    def test_preview(self):
        im = Image.new("RGB", (8, 4), (255, 0, 0))
        for lsb in (False, True):
            out = render("opu_sync_ctrl", im, lsb=lsb)
            self.assertEqual(out.tobytes(), im.tobytes())
            out = render("opu_sync_ctrl", im, gray=True, lsb=lsb)
            self.assertEqual(out.getpixel((0, 0)), (0, 0, 0))

    def test_invalid(self):
        for height in (0, 1, 1024):
            with self.assertRaises(ValueError):
                sync_stream([], height)
        with self.assertRaises(ValueError):
            sync_stream([Nibble(16, 0, 1)])
