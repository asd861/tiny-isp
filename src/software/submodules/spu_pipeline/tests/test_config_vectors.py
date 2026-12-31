from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from submodules.spu_pipeline.config_vectors import HOLD, PROBE, combinations, write_config_vectors


class TestFrameConfig(unittest.TestCase):
    def test_real_feedback_and_delayed_shadow_write(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            rows = write_config_vectors(root)["frames"]
            events = [int(x, 16) for x in (root / "events.memh").read_text().split()]
            self.assertEqual(len(rows), len(events))
            observed = set()
            for i, e in enumerate(events):
                op = (e >> 18) & 7
                expected_ae = events[i-1] >> 21 if i and op != HOLD else 0
                self.assertEqual(rows[i]["config"]["auto_ae_en"], expected_ae)
                if op == HOLD:
                    self.assertEqual(events[i-1] >> 21, 1)
                if op != PROBE:
                    continue
                c = rows[i]["config"]
                observed.add((c["gain_r"], rows[i]["prev_ae_delta"], c["auto_ae_en"],
                              c["split_demo_en"], (e >> 12) & 63))
                self.assertEqual(rows[i+1]["config"]["gain_r"], e >> 8 & 15)
                self.assertEqual(rows[i+1]["config"]["gain_g"], c["gain_g"])
                self.assertEqual(rows[i+1]["config"]["gain_b"], c["gain_b"])
                self.assertEqual(rows[i]["accumulators"]["n"], 2 if c["split_demo_en"] else 4)
            self.assertEqual(observed, set(combinations()))
            self.assertEqual(len(observed), 144)
