"""End-to-end checks for the next-frame WB feedback demo."""

import contextlib
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest

from PIL import Image

from submodules.spu_3a_stats import demo


class TestStatsDemo(unittest.TestCase):
    def test_only_next_frame_changes(self):
        gray = Image.new("RGB", (4, 4), (64, 64, 64))
        inputs, outputs, rows = demo.feedback([gray, gray])
        self.assertEqual([r["prev_ae_delta"] for r in rows], [0, 1])
        self.assertEqual([r["gain_code"] for r in rows], [4, 5])
        self.assertEqual(inputs[0].tobytes(), outputs[0].tobytes())
        self.assertEqual(outputs[0].getpixel((0, 0)), (66, 65, 66))
        self.assertEqual(outputs[1].getpixel((0, 0)), (82, 81, 82))
        self.assertEqual([r["stats"]["ae_mean"] for r in rows], [65, 81])

    def test_saturated_feedback_and_gain(self):
        black = Image.new("RGB", (4, 4), "black")
        white = Image.new("RGB", (4, 4), "white")
        _, _, rows = demo.feedback([black] * 10 + [white] * 12)
        self.assertEqual(rows[9]["prev_ae_delta"], 7)
        self.assertEqual(rows[10]["gain_code"], 11)
        self.assertEqual(rows[10]["stats"]["next_ae_delta"], 6)
        self.assertTrue(all(r["gain_code"] >= 1 for r in rows))
        self.assertTrue(any(r["prev_ae_delta"] < 0 for r in rows))

    def test_offline_scene(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            with contextlib.redirect_stdout(StringIO()):
                self.assertEqual(demo.main(["--out", str(out)]), 0)
            records = json.loads((out / "frames.json").read_text(encoding="utf-8"))["frames"]
            self.assertEqual(len(records), 24)
            for index, record in enumerate(records):
                self.assertEqual(record["frame"], index)
                self.assertEqual(record["accumulators"]["n"], 4800)
                if index:
                    self.assertEqual(record["prev_ae_delta"],
                                     records[index - 1]["stats"]["next_ae_delta"])
            self.assertLess(records[0]["stats"]["ae_mean"], 96)
            self.assertGreater(records[12]["stats"]["ae_mean"], 160)
            self.assertEqual(records[13]["gain_code"], records[12]["gain_code"] - 1)
            self.assertTrue(96 <= records[-1]["stats"]["ae_mean"] <= 160)
            page = (out / "ae_demo.html").read_text(encoding="utf-8")
            self.assertEqual(page.count("data:image/png;base64,"), 2)
            self.assertNotIn("@DATA@", page)
            for name in ("input.gif", "wb_output.gif"):
                with Image.open(out / name) as img:
                    self.assertEqual(img.size, (160, 120))
                    self.assertEqual(img.n_frames, 24)

    def test_still_input_and_preservation(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            src = out / "input.gif"
            Image.new("RGB", (8, 8), "white").save(src)
            saved = src.read_bytes()
            with contextlib.redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                demo.main(["--input", str(src), "--out", str(out)])
            with contextlib.redirect_stdout(StringIO()):
                demo.main(["--input", str(src), "--out", str(out / "demo")])
            self.assertEqual(saved, src.read_bytes())
            report = json.loads((out / "demo/frames.json").read_text(encoding="utf-8"))
            self.assertFalse(report["built_in"])
            self.assertEqual(len(report["frames"]), 1)
            self.assertEqual(report["frames"][0]["stats"]["ae_mean"], 255)
