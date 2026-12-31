import unittest

from submodules.opu_stream_pack.behavior import Nibble
from submodules.opu_sync_ctrl.behavior import Pins, Sync


class SyncBehavior(unittest.TestCase):
    def test_restart_and_ignore_stray_segments(self):
        sync = Sync(4)
        first, eol = Nibble(10, True, False), Nibble(13, False, True)
        self.assertEqual(sync.step(eol), Pins())
        self.assertEqual(sync.step(first), Pins())
        self.assertEqual(sync.step(eol), Pins(10, True, True))
        self.assertEqual(sync.step(None), Pins(13, True))
        self.assertEqual(sync.step(first), Pins())
        self.assertEqual(sync.step(None), Pins(10, True, True))
        for row in range(4):
            self.assertEqual(sync.step(eol), Pins())
            self.assertEqual(sync.step(None), Pins(13, True, False, 15, row == 3))
        for _ in range(5):
            self.assertEqual(sync.step(eol), Pins())

    def test_isolation_suppresses_pending_done(self):
        for gate in ({"run": False}, {"rst_n": False}):
            sync = Sync(4)
            sync.step(Nibble(3, True, False))
            for _ in range(4):
                sync.step(Nibble(5, False, True))
            self.assertEqual(sync.step(None, **gate), Pins(uio_oe=0))
            self.assertEqual(sync.step(None), Pins())

    def test_height_limits(self):
        for height in (0, 1020):
            sync = Sync(height)
            sync.step(Nibble(1, True, False))
            for y in range(1020):
                sync.step(Nibble(0, False, True))
                pins = sync.step(None)
                self.assertEqual(pins.out_valid, height != 0)
                self.assertEqual(pins.opu_frame_done, y == height - 1)
