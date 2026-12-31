"""Check that post-WB data and future RTL vectors use the same frame contract."""

import contextlib
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest

from submodules.spu_3a_stats.__main__ import main
from submodules.spu_3a_stats.vectors import write_vectors


class StatsReplay(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.axis = self.root / "post_wb.axis"
        self.memh = self.root / "post_wb.memh"
        self.target = self.root / "results/actual.json"
        write_vectors(self.root)

    def replay(self, path, *extra):
        with contextlib.redirect_stdout(StringIO()):
            self.assertEqual(main(["run", "--in", str(path), "--out", str(self.target),
                                   *extra]), 0)
        return json.loads(self.target.read_text(encoding="utf-8"))

    def test_five_frames_and_two_formats(self):
        expected = json.loads((self.root / "expected.json").read_text(encoding="utf-8"))
        self.assertEqual(self.replay(self.axis), expected)
        self.assertEqual(self.replay(self.memh, "--width", "4", "--height", "4"), expected)
        frames = expected["frames"]
        self.assertEqual([r["accumulators"]["n"] for r in frames], [4, 2, 0, 4, 4])
        self.assertEqual([r["stats"]["ae_mean"] for r in frames], [111, 191, 0, 0, 255])
        self.assertEqual([r["stats"]["next_ae_delta"] for r in frames], [0, -1, -1, 0, -1])
        self.assertEqual([r["registers"]["0x17"] for r in frames], [0, 15, 15, 0, 15])

    def test_timed_input_including_backpressure(self):
        ticks = []
        for i, value in enumerate(self.memh.read_text(encoding="ascii").split()):
            payload = int(value, 16)
            ticks.extend([payload | 0x80000, payload | 0x180000])
            if i % 16 == 15:
                ticks.extend([0, 0x200000])
        path = self.root / "snoop.memh"
        path.write_text("".join(f"{word:06x}\n" for word in ticks), encoding="ascii")
        self.assertEqual(self.replay(path, "--snoop", "--width", "4", "--height", "4"),
                         self.replay(self.axis))

    def test_targets_and_enable(self):
        frames = self.replay(self.axis, "--prev-ae-delta", "-8",
                             "--ae-target-lo", "112", "--ae-target-hi", "112")["frames"]
        self.assertEqual([r["stats"]["next_ae_delta"] for r in frames], [-7, -8, -8, -7, -8])
        off = self.replay(self.axis, "--prev-ae-delta", "5", "--auto-ae-en", "0")
        self.assertEqual([r["stats"]["next_ae_delta"] for r in off["frames"]], [0] * 5)

    def test_invalid_replay_never_replaces_files(self):
        original = self.axis.read_text(encoding="utf-8")
        bad = self.root / "bad.axis"
        with contextlib.redirect_stderr(StringIO()):
            with self.assertRaises(SystemExit):
                main(["run", "--in", str(self.axis), "--out", str(self.axis)])
            self.assertEqual(self.axis.read_text(encoding="utf-8"), original)
            for old, new in (("frames=5", "frames=4"), ("RGB565", "GRAY8")):
                bad.write_text(original.replace(old, new), encoding="utf-8")
                with self.assertRaises(SystemExit):
                    self.replay(bad)
            for path, flags in [(self.memh, []), (self.axis, ["--snoop"]),
                                (self.axis, ["--height", "8"]),
                                (self.axis, ["--prev-ae-delta", "8"])]:
                with self.assertRaises(SystemExit):
                    self.replay(path, *flags)
        self.assertFalse(self.target.exists())
