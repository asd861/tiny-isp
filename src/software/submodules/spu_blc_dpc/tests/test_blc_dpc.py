"""Black-level and horizontal spike checks on native RGB565 samples."""

import random
import unittest

from general.axis import Beat, TUSER_LEFT_RAW, TUSER_SOF, check_video_stream
from submodules.spu_blc_dpc import process_stream


def _rgb(r, g, b):
    return (r << 11) | (g << 5) | b


def _frame(pixels, width, raw_columns=0):
    return [Beat(pixel, (TUSER_SOF if i == 0 else 0) |
                 (TUSER_LEFT_RAW if i % width < raw_columns else 0),
                 int(i % width == width - 1)) for i, pixel in enumerate(pixels)]


def _reference(beats, width, en_blc, en_dpc, offset, threshold):
    """Independent whole-plane oracle using signed distance to the neighbour range."""
    words = [0] * len(beats)
    for shift, maximum, scale in [(11, 31, 1), (5, 63, 2), (0, 31, 1)]:
        plane = [(b.tdata >> shift) & maximum for b in beats]
        if en_blc:
            for i, b in enumerate(beats):
                if not b.tuser & TUSER_LEFT_RAW:
                    plane[i] = max(0, plane[i] - offset * scale)
        for i, value in enumerate(plane):
            if en_dpc and 0 < i % width < width - 1 and not beats[i].tuser & TUSER_LEFT_RAW:
                lo, hi = sorted((plane[i - 1], plane[i + 1]))
                if max(lo - value, value - hi) > threshold * scale:
                    value = (lo + hi) // 2
            words[i] |= value << shift
    return [b._replace(tdata=value) for b, value in zip(beats, words)]


class TestBlcDpc(unittest.TestCase):
    def test_directed_16x4(self):
        # The first two columns stay raw. The remaining pixels lose two codes.
        flat = [1, 31] + [10] * 14
        spikes = [10] * 16
        spikes[5], spikes[10] = 31, 0
        step = [4] * 8 + [28] * 8
        edges = [31] + [10] * 14 + [31]
        samples = flat + spikes + step + edges
        expected = ([1, 31] + [8] * 14 + [10, 10] + [8] * 14 +
                    [4, 4] + [2] * 6 + [26] * 8 + [31, 10] + [8] * 13 + [29])
        source = _frame([_rgb(x, 2 * x, x) for x in samples], 16, 2)
        target = _frame([_rgb(x, 2 * x, x) for x in expected], 16, 2)
        self.assertEqual(process_stream(iter(source), 16, blc_offset=2), target)

    def test_every_blc_code_and_channel_value(self):
        source = _frame([_rgb(i % 32, i, 31 - i % 32) for i in range(64)], 16)
        for offset in range(32):
            actual = process_stream(source, 16, en_dpc=0, blc_offset=offset)
            self.assertEqual(actual, _reference(source, 16, 1, 0, offset, 0))

    def test_threshold_is_strict_and_green_threshold_doubles(self):
        # For every threshold, place a spike one code below, at and one above
        # the threshold. Complementing all bits exchanges hot and dead pixels.
        for threshold in range(32):
            for margin in (-1, 0, 1):
                rb = min(31, max(0, threshold + margin))
                g = max(0, 2 * threshold + margin)
                center = _rgb(rb, g, rb)
                expected = center if margin <= 0 else 0
                if margin > 0 and threshold == 31:
                    expected = _rgb(31, 0, 31)  # Only green has room to exceed 62.
                for base in (0, 0xffff):
                    source = _frame([base, base ^ center, base, base], 4)
                    actual = process_stream(source, 4, dpc_thresh=threshold)
                    self.assertEqual(actual[1].tdata, base ^ expected)

    def test_channel_independence_and_odd_neighbour_sums(self):
        # Red is hot, green dead, blue is close enough to one neighbour.
        right = _rgb(3, 62, 9)
        source = _frame([_rgb(0, 63, 3), _rgb(31, 0, 10), right, right], 4)
        self.assertEqual(process_stream(source, 4)[1].tdata, _rgb(1, 62, 10))

    def test_wide_additions_and_maximum_threshold(self):
        # At the maximum threshold only G can exceed it (63 > 62).
        for side, center, threshold, expected in [
            (0xffff, 0, 0, 0xffff), (0xffff, 0, 31, 0x07e0),
            (0, 0xffff, 31, 0xf81f), (0xffff, 0xffff, 31, 0xffff),
        ]:
            source = _frame([side, center, side, side], 4)
            self.assertEqual(process_stream(source, 4, dpc_thresh=threshold)[1].tdata, expected)

    def test_window_uses_post_blc_samples_without_feedback(self):
        # With offset 5, the neighbours 1 and 9 clamp to 0 and 4 before averaging.
        source = _frame([_rgb(r, 0, 0) for r in (1, 31, 9, 9)], 4)
        self.assertEqual(process_stream(source, 4, blc_offset=5)[1].tdata, _rgb(2, 0, 0))
        source = _frame([0, 0xffff, 0, 0xffff], 4)
        self.assertEqual(process_stream(source, 4), _frame([0, 0, 0xffff, 0xffff], 4))

    def test_raw_neighbour_at_split(self):
        source = _frame([_rgb(r, 0, 0) for r in (0, 10, 31, 9)], 4, 2)
        # Raw 10 and corrected 4 surround the first processed pixel.
        expected = _frame([_rgb(r, 0, 0) for r in (0, 10, 7, 4)], 4, 2)
        self.assertEqual(process_stream(source, 4, blc_offset=5), expected)

    def test_no_cross_row_or_frame_neighbours(self):
        # The first pixel after the frame boundary has two dark neighbours
        # if the last row of the preceding frame is incorrectly reused.
        rows = [31, 5, 5, 5] * 5 + [5, 5, 5, 31] * 3
        source = _frame([_rgb(r, 0, 0) for r in rows[:16]], 4)
        source += _frame([_rgb(r, 0, 0) for r in rows[16:]], 4)
        actual = process_stream(iter(source), 4, blc_offset=1)
        self.assertEqual([b.tdata for b in actual], [_rgb(r - 1, 0, 0) for r in rows])
        self.assertEqual(check_video_stream(actual, 4, 4), [])

    def test_random_streams_all_enable_combinations(self):
        rng = random.Random(436)
        for blc in (0, 1):
            for dpc in (0, 1):
                for offset, threshold in [(0, 0), (31, 31), (3, 6), (7, 1), (0, 31)]:
                    source = _frame([rng.randrange(65536) for _ in range(128)], 16, 6)
                    original = list(source)
                    expected = _reference(source, 16, blc, dpc, offset, threshold)
                    actual = process_stream(source, 16, blc, dpc, offset, threshold)
                    self.assertEqual(actual, expected)
                    self.assertEqual(source, original)

    def test_invalid_parameters(self):
        source = _frame([0] * 4, 4)
        for width in (0, -1, 4.0):
            with self.assertRaises(ValueError):
                process_stream(source, width)
        for name, maximum in [('en_blc', 1), ('en_dpc', 1), ('blc_offset', 31), ('dpc_thresh', 31)]:
            for value in (-1, maximum + 1, 0.5):
                with self.subTest(name=name, value=value), self.assertRaises(ValueError):
                    process_stream(source, 4, **{name: value})

    def test_invalid_beat_or_incomplete_line(self):
        source = _frame([0] * 4, 4)
        cases = [source[:-1], source[:-1] + [Beat(0, 0, 0)],
                 [source[0], Beat(0, TUSER_SOF, 0)] + source[2:]]
        for bad in [Beat(-1, 1, 0), Beat(65536, 1, 0), Beat(0, -1, 0), Beat(0, 4, 0),
                    Beat(0, 1, -1), Beat(0, 1, 2), Beat(0, 1, 1)]:
            cases.append([bad] + source[1:])
        for beats in cases:
            with self.subTest(beats=beats), self.assertRaises(ValueError):
                process_stream(iter(beats), 4)


if __name__ == '__main__':
    unittest.main()
