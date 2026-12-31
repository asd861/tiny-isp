from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from PIL import Image

from submodules.spu_pipeline.vectors import _source, config, edge_frames, reference, write_vectors
from submodules.spu_pipeline.viewer import _frame_rows


class PipelineTests(unittest.TestCase):
    def test_three_inputs_repair_the_same_white_pixel(self):
        image = Image.new("RGB", (4, 4), (24, 24, 24))
        image.putpixel((2, 0), (255, 255, 255))
        for mode in ("rgb565", "gray8", "otu"):
            with self.subTest(mode=mode):
                source = _source(image, mode, 0)
                if mode != "otu":
                    low = int(mode == "gray8")
                    self.assertEqual(source[0][1:], (low, low ^ 1))
                    self.assertEqual(source[1][1:], (low ^ 1, low))
                    self.assertEqual(sum(h ^ low for _, h, _ in source), 32 if low else 64)
                unpack, blc, wb, row = reference(source, mode, 4, 4, config(), 0)
                self.assertEqual([p.tdata for p in unpack[:4]], [0x18C3, 0x18C3, 0xFFFF, 0x18C3])
                self.assertEqual([p.tdata for p in blc], [0] * 16)
                self.assertEqual(wb, blc)
                for beats in (unpack, blc, wb):
                    self.assertEqual([p.tuser for p in beats], [1] + [0] * 15)
                    self.assertEqual([p.tlast for p in beats], [0, 0, 0, 1] * 4)
                self.assertEqual(row["accumulators"]["n"], 4)
                self.assertEqual(row["stats"]["ae_clip_lo"], 255)
                self.assertEqual(row["stats"]["next_ae_delta"], 1)

    def test_split_replaces_incoming_tag_and_excludes_raw_from_3a(self):
        image = Image.new("RGB", (4, 4), "white")
        source = _source(image, "otu", 0)
        cfg = config(split_demo_en=1, split_x=1, blc_offset=31)
        unpack, blc, wb, row = reference(source, "otu", 4, 4, cfg, 0)
        self.assertEqual([b.tuser & 2 for b in unpack], [2, 2, 0, 0] * 4)
        for beats in (blc, wb):
            self.assertEqual([b.tdata for b in beats], [0xFFFF, 0xFFFF, 0x20, 0x20] * 4)
        self.assertEqual(row["accumulators"]["n"], 2)
        self.assertEqual(row["stats"]["ae_clip_hi"], 0)

    def test_feedback_is_delayed_and_saturates_in_both_directions(self):
        with TemporaryDirectory() as folder:
            cfg = write_vectors(folder, "otu", edge_frames())
            rows = cfg["frames"]
            deltas = [row["stats"]["next_ae_delta"] for row in rows]
            self.assertEqual([r["prev_ae_delta"] for r in rows], [0] + deltas[:-1])
            self.assertEqual(deltas[:9], [1, 2, 3, 4, 5, 6, 7, 7, 7])
            self.assertEqual(deltas[9:27], list(range(6, -9, -1)) + [-8] * 3)
            self.assertEqual(rows[27]["accumulators"]["n"], 0)
            self.assertEqual(deltas[27:29], [-8, 0])
            words = (Path(folder) / "frames.memh").read_text(encoding="ascii").split()
            self.assertEqual(len(words), len(rows))
            self.assertTrue(all(len(w) == 68 and int(w, 16) < 2**269 for w in words))
            self.assertEqual(words[0][-13:], "0000FF0000001")
            self.assertEqual(words[27][-13:], "0000000000008")
            stats = Path(folder) / "rtl_stats.memh"
            stats.write_text("\n".join(w[-13:] for w in words), encoding="ascii")
            decoded = _frame_rows(Path(folder), cfg)
            self.assertEqual([r["measured"][-1] for r in decoded], deltas)
            self.assertEqual([r["previous"] for r in decoded], [0] + deltas[:-1])
            stats.write_text(words[0][-13:], encoding="ascii")
            with self.assertRaisesRegex(ValueError, "one 52-bit"):
                _frame_rows(Path(folder), cfg)

    def test_incomplete_or_mixed_input_rejected(self):
        with self.assertRaises(ValueError):
            reference([], "unknown", 4, 4, config(), 0)
        with TemporaryDirectory() as folder:
            with self.assertRaisesRegex(ValueError, "No frames"):
                write_vectors(folder, "otu", [])
            with self.assertRaisesRegex(ValueError, "dimensions changed"):
                write_vectors(folder, "otu", [(Image.new("RGB", size), config())
                                               for size in [(4, 4), (4, 8)]])
