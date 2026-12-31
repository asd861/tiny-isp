"""Directed OTU tests, including legal geometry limits and malformed AXI frames."""

import inspect
import json
import os
import tempfile
import unittest

from general import axis
from general.axis import Beat
from submodules import otu_motion_guard
from submodules.otu_motion_guard import compute_quadrant_signature, detect_motion
from submodules.otu_motion_guard.motion_guard import _process_stream, _sample_grid
from submodules.otu_motion_guard.__main__ import main


def solid(word, w=4, h=4):
    """Reuse immutable Beat objects so the maximum-frame test stays small."""
    row = [Beat(word, 0, 0)] * (w - 1) + [Beat(word, 0, 1)]
    frame = row * h
    frame[0] = Beat(word, 1, 0)
    return frame


class TestSignature(unittest.TestCase):
    def test_quadrant_order_and_color_weights(self):
        # 8x4 protects against accidentally exchanging the two axes.
        words = (0xF800, 0x07E0, 0x001F, 0xFFFF)
        frame = solid(0, 8, 4)
        for i, beat in enumerate(frame):
            y, x = divmod(i, 8)
            frame[i] = beat._replace(tdata=words[(y // 2) * 2 + x // 4])
        self.assertEqual(compute_quadrant_signature(iter(frame), 8, 4),
                         (76 * 16, 149 * 16, 28 * 16, 255 * 16))

    def test_fraction_includes_final_beat(self):
        frame = solid(0)
        frame[-1] = Beat(0xFFFF, 0, 1)
        self.assertEqual(compute_quadrant_signature(frame, 4, 4), (0, 0, 0, 1020))

    def test_floor_after_scaling_and_bit_replication(self):
        # Blue 16 expands to 132; luma = floor(29*132/256) = 14.
        frame = solid(0, 12, 4)
        frame[0] = Beat(0x0010, 1, 0)
        # The sampled grid uses 4 x 2 pixels here. 14 * 16 / 8 = 28.
        self.assertEqual(compute_quadrant_signature(frame, 12, 4), (28, 0, 0, 0))
        # Red 16 expands to 132; floor(77*132/256) = 39 (38 without bit replication).
        self.assertEqual(compute_quadrant_signature(solid(0x8000), 4, 4), (39 * 16,) * 4)

    def test_grid_all_axis_sizes(self):
        for d in range(1, 256):
            n = 2 * d
            if n <= 4:
                expected = tuple(range(n))
            elif n == 6:
                expected = (0, 2, 3, 5)
            else:
                # Independent mathematical oracle for all eight offsets.
                first = [(2*k + 1) * d // 8 for k in range(4)]
                expected = tuple(first + [n - 1 - x for x in reversed(first)])
            xs, ys = _sample_grid(4*d, 4*d)
            self.assertEqual((xs, ys), (expected, expected))
            self.assertEqual(tuple(sorted(set(xs))), xs)
            self.assertIn(len(xs), (2, 4, 8))
            self.assertGreaterEqual(xs[0], 0)
            self.assertLess(xs[-1], n)
        self.assertEqual(_sample_grid(160, 120), (
            (5, 15, 25, 35, 44, 54, 64, 74), (3, 11, 18, 26, 33, 41, 48, 56)))

    def test_large_sparse_and_dense_frames(self):
        # A distinct color for each quadrant tests origins and mirroring.
        for w, h in ((20, 12), (12, 20), (160, 120), (1020, 1020)):
            with self.subTest(w=w, h=h):
                xs, ys = _sample_grid(w, h)
                frame = solid(0, w, h)
                for q, word in enumerate((0xF800, 0x07E0, 0x001F, 0xFFFF)):
                    for y in ys:
                        for x in xs:
                            index = (y + (q // 2) * (h // 2)) * w + x + (q % 2) * (w // 2)
                            frame[index] = frame[index]._replace(tdata=word)
                self.assertEqual(compute_quadrant_signature(frame, w, h),
                                 (76 * 16, 149 * 16, 28 * 16, 255 * 16))

    def test_grid_can_miss_or_amplify_local_changes(self):
        black = solid(0, 160, 120)
        strip = black.copy()
        for x in range(80):
            strip[x] = strip[x]._replace(tdata=0xFFFF)
        # A white top row is between sample rows.
        self.assertEqual(_process_stream(black + strip, 160, 120)[1], ((0, 0, 0, 0), False))
        dots = black.copy()
        for x in (5, 15):
            i = 3 * 160 + x
            dots[i] = dots[i]._replace(tdata=0xFFFF)
        # Two white samples produce Q=127 on the grid.
        self.assertEqual(_process_stream(black + dots, 160, 120)[1], ((127, 0, 0, 0), True))

    def test_unsampled_beats_still_require_valid_markers(self):
        frame = solid(0, 32, 32)
        frame[-1] = Beat(0xFFFF, 0, 1)
        self.assertEqual(compute_quadrant_signature(frame, 32, 32), (0, 0, 0, 0))
        for bad in (frame[:-1], frame[:-1] + [Beat(0, 2, 1)], frame[:-1] + [Beat(0, 0, 0)]):
            with self.assertRaises(ValueError):
                compute_quadrant_signature(bad, 32, 32)

    def test_extremes_and_no_accumulator_wrap(self):
        for w, h, word, code in [(4, 4, 0, 0), (160, 120, 0xFFFF, 4080),
                                 (1020, 1020, 0xFFFF, 4080)]:
            with self.subTest(w=w, h=h):
                self.assertEqual(compute_quadrant_signature(solid(word, w, h), w, h),
                                 (code,) * 4)

    def test_reject_invalid_frame(self):
        frame = solid(0)
        for w, h in ((0, 4), (4, 6), (1024, 4), (4, -1)):
            with self.assertRaises(ValueError):
                compute_quadrant_signature(frame, w, h)
        for invalid in ([], frame[:-1], frame + frame):
            with self.assertRaises(ValueError):
                compute_quadrant_signature(invalid, 4, 4)
        for invalid in (Beat(0, 0, 0), Beat(0, 3, 0), Beat(0, 1, 1),
                        Beat(-1, 1, 0), Beat(65536, 1, 0)):
            with self.assertRaises(ValueError):
                compute_quadrant_signature([invalid] + frame[1:], 4, 4)


class TestGuard(unittest.TestCase):
    def test_project_api(self):
        expected = ["STATUS", "compute_quadrant_signature", "detect_motion"]
        self.assertEqual(otu_motion_guard.__all__, expected)
        self.assertEqual({name for name, obj in vars(otu_motion_guard).items()
                          if callable(obj) and not name.startswith("_")}, set(expected[1:]))
        self.assertEqual(str(inspect.signature(compute_quadrant_signature)),
                         "(beats, width, height)")
        self.assertEqual(str(inspect.signature(detect_motion)),
                         "(prev_sig, cur_sig, motion_thresh=16)")
        base = compute_quadrant_signature(beats=solid(0), width=4, height=4)
        self.assertIsInstance(base, tuple)
        self.assertEqual(base, (0, 0, 0, 0))
        self.assertIs(detect_motion(prev_sig=base, cur_sig=(63, 0, 0, 0)), False)
        self.assertIs(detect_motion(prev_sig=base, cur_sig=(64, 0, 0, 0)), True)

    def test_every_quadrant_both_directions(self):
        base = (1600,) * 4
        for q in range(4):
            for sign in (-1, 1):
                for difference in (63, 64, 65):
                    cur = list(base)
                    cur[q] += difference * sign
                    self.assertEqual(detect_motion(base, cur), difference >= 64)

    def test_threshold_limits_and_reset(self):
        black = (0,) * 4
        self.assertFalse(detect_motion(None, black, 0))
        self.assertTrue(detect_motion(black, black, 0))
        self.assertFalse(detect_motion(black, (1019,) * 4, 255))
        self.assertTrue(detect_motion(black, (1020,) * 4, 255))
        self.assertTrue(detect_motion((4095,) * 4, black, 255))

    def test_invalid_configuration(self):
        valid = (0,) * 4
        for thresh in (-1, 256, 1.5, True):
            with self.assertRaises(ValueError):
                detect_motion(None, valid, thresh)
        for invalid in [(), (0, 0, 0), (0, 0, 0, 0, 0), (-1,) * 4, (4096,) * 4,
                        (False,) * 4, (3.0,) * 4]:
            with self.assertRaises(ValueError):
                detect_motion(None, invalid)
            with self.assertRaises(ValueError):
                detect_motion(invalid, valid)

    def test_stream_reference_updates_even_after_hit(self):
        white, black = solid(0xFFFF), solid(0)
        frames = iter(white + white + black + black + white)
        self.assertEqual(_process_stream(frames, 4, 4), [
            ((4080,) * 4, False), ((4080,) * 4, False),
            ((0,) * 4, True), ((0,) * 4, False), ((4080,) * 4, True),
        ])
        self.assertEqual(_process_stream(white, 4, 4), [((4080,) * 4, False)])

    def test_incomplete_or_malformed_stream(self):
        frame = solid(0)
        for invalid in [[], frame + frame[:-1], frame + [Beat(0, 0, 0)] + frame[1:]]:
            with self.assertRaises(ValueError):
                _process_stream(invalid, 4, 4)

    def test_cli(self):
        with tempfile.TemporaryDirectory() as root:
            source = os.path.join(root, "stream.axis")
            output = os.path.join(root, "guard", "motion.json")
            axis.write_trace(source, solid(0) + solid(0xFFFF), axis.StreamInfo(4, 4, 2, "RGB565"))
            self.assertEqual(main(["run", "--in", source, "--out", output,
                                   "--motion-thresh", "0xFF"]), 0)
            with open(output, encoding="utf-8") as f:
                report = json.load(f)
            self.assertEqual(report["motion_thresh"], 255)
            self.assertEqual([entry["motion_hit"] for entry in report["frames"]], [False, True])
            self.assertEqual(report["frames"][1]["signature_q8_4"], [4080] * 4)


if __name__ == "__main__":
    unittest.main()
