"""Independent RGB565 statistics, clipping, exposure and stream-boundary checks."""

from itertools import chain, repeat
from random import Random
import unittest

from general.axis import Beat
from submodules.spu_3a_stats import analyze_frame, analyze_stream, compute_frame_stats, next_ae_delta
from submodules.spu_3a_stats.stats_3a import _clip_flags


def _frame(words, width=4, raw_columns=0):
    for i, word in enumerate(words):
        x = i % width
        user = int(i == 0) + 2 * int(x < raw_columns)
        yield Beat(word, user, int(x == width - 1))


def _solid(pixel, width=4, height=4, raw_columns=0):
    return _frame(repeat(pixel, width * height), width, raw_columns)


def _channels(word):
    # Independent reference using arithmetic on the native fields.
    r, g, b = word // 2048, word // 32 % 64, word % 32
    red, green, blue = r * 8 + r // 4, g * 4 + g // 16, b * 8 + b // 4
    return red, green, blue, (red + 2 * green + blue) // 4


class TestStats3A(unittest.TestCase):
    def test_four_selected_pixels_and_registers(self):
        # The only samples are (0,0) black, (2,0) white, (0,2) red, (2,2) green.
        # Other pixels are blue so a linear "every fourth" sample is detectable.
        words = [0x001f] * 16
        words[0], words[2], words[8], words[10] = 0, 0xffff, 0xf800, 0x07e0
        frame = list(_frame(words))
        saved = frame[:]
        stats = dict(ae_mean=111, ae_clip_hi=64, ae_clip_lo=64,
                     awb_r_mean=127, awb_g_mean=127, awb_b_mean=63, next_ae_delta=-2)
        result = analyze_frame(iter(frame), 4, 4, prev_ae_delta=-2)
        self.assertEqual(result["accumulators"], dict(
            n=4, sum_y=445, sum_r=510, sum_g=510, sum_b=255, n_hi=1, n_lo=1))
        self.assertEqual(result["stats"], stats)
        self.assertEqual(result["registers"], {
            "0x11": 111, "0x12": 64, "0x13": 64, "0x14": 127,
            "0x15": 127, "0x16": 63, "0x17": 0x0e})
        self.assertEqual(compute_frame_stats(frame, 4, 4, 96, 160, -2), stats)
        self.assertEqual(frame, saved)

    def test_split_excludes_raw_and_preserves_sample_phase(self):
        # Only x=6 survives the split. Its six sample rows yield 0, 255, 255 twice.
        words = [0] * (8 * 12)
        for y in range(0, 12, 2):
            words[y * 8 + 6] = 0 if y % 6 == 0 else 0xffff
        result = analyze_frame(_frame(words, 8, 6), 8, 12, prev_ae_delta=-2)
        self.assertEqual(result["accumulators"]["n"], 6)
        self.assertEqual(result["stats"], dict(
            ae_mean=170, ae_clip_hi=170, ae_clip_lo=85,
            awb_r_mean=170, awb_g_mean=170, awb_b_mean=170, next_ae_delta=-3))
        self.assertEqual(result["registers"]["0x17"], 13)

    def test_all_raw_zero_denominator_and_auto_disable_priority(self):
        for enabled, delta in ((1, -8), (0, 0)):
            result = analyze_frame(_solid(0xffff, raw_columns=4), 4, 4,
                                   prev_ae_delta=-8, auto_ae_en=enabled)
            self.assertEqual(set(result["accumulators"].values()), {0})
            self.assertEqual(result["stats"], dict(
                ae_mean=0, ae_clip_hi=0, ae_clip_lo=0, awb_r_mean=0,
                awb_g_mean=0, awb_b_mean=0, next_ae_delta=delta))
            self.assertEqual(result["registers"]["0x17"], delta % 16)

    def test_clipping_neighbors_and_saturation(self):
        # RGB565 bit replication cannot produce Y=15. The closest codes
        # on either side yield 14 and 16. At 100% the quotient 256 clips to 255.
        for pixel, mean, low, high in (
                (0x0000, 0, 255, 0), (0x1062, 14, 255, 0), (0x1082, 16, 0, 0),
                (0xef7d, 239, 0, 0), (0xdf9f, 240, 0, 255), (0xffff, 255, 0, 255)):
            with self.subTest(pixel=hex(pixel)):
                s = compute_frame_stats(_solid(pixel), 4, 4)
                self.assertEqual((s["ae_mean"], s["ae_clip_lo"], s["ae_clip_hi"]),
                                 (mean, low, high))

    def test_clip_comparators_all_8bit_levels(self):
        # Exercise Y=15 directly at the comparator even though no RGB565 word
        # can produce it after expansion and the weighted luminance calculation.
        for level in range(256):
            self.assertEqual(_clip_flags(level), (level >= 240, level <= 15), level)

    def test_all_rgb565_codes_at_sample_positions(self):
        # A 512x512 frame has exactly 65,536 selected pixels.
        words = ((y // 2) * 256 + x // 2 for y in range(512) for x in range(512))
        result = analyze_frame(_frame(words, 512), 512, 512)
        levels = [_channels(p)[3] for p in range(65536)]
        self.assertNotIn(15, levels)
        self.assertEqual(result["accumulators"], dict(
            n=65536, sum_r=8355840, sum_g=8355840, sum_b=8355840, sum_y=sum(levels),
            n_hi=sum(y >= 240 for y in levels), n_lo=sum(y <= 15 for y in levels)))

    def test_exposure_window_and_every_signed_bias(self):
        for pixel, mean, step in ((0x5b0c, 95, 1), (0x62ec, 96, 0), (0x5b2c, 97, 0),
                                  (0x9d13, 159, 0), (0x7db3, 160, 0), (0xa4f4, 161, -1)):
            for prev in range(-8, 8):
                with self.subTest(mean=mean, prev=prev):
                    r = analyze_frame(_solid(pixel), 4, 4, prev_ae_delta=prev)
                    expected = max(-8, min(7, prev + step))
                    self.assertEqual(r["stats"]["ae_mean"], mean)
                    self.assertEqual(r["stats"]["next_ae_delta"], expected)
                    self.assertEqual(r["registers"]["0x17"], expected % 16)
                    off = compute_frame_stats(_solid(pixel), 4, 4, prev_ae_delta=prev,
                                              auto_ae_en=0)
                    self.assertEqual(off, dict(r["stats"], next_ae_delta=0))

    def test_target_register_extremes_and_equal_targets(self):
        for pixel, target, step in ((0, 0, 0), (0, 1, 1), (0xffff, 254, -1),
                                    (0xffff, 255, 0), (0, 255, 1), (0xffff, 0, -1)):
            s = compute_frame_stats(_solid(pixel), 4, 4, target, target)
            self.assertEqual(s["next_ae_delta"], step)

    def test_ae_helper_limits_and_invalid_inputs(self):
        self.assertEqual(next_ae_delta(0, prev_ae_delta=7, sample_count=1), 7)
        self.assertEqual(next_ae_delta(255, prev_ae_delta=-8, sample_count=260100), -8)
        self.assertEqual(next_ae_delta(0, prev_ae_delta=-3, sample_count=0), -3)
        for bad in (-1, 256, 2.5):
            with self.subTest(mean=bad), self.assertRaises(ValueError):
                next_ae_delta(bad)
        for bad in (-1, 260101, 1.5):
            with self.subTest(n=bad), self.assertRaises(ValueError):
                next_ae_delta(0, sample_count=bad)

    def test_feedback_moves_only_once_per_frame(self):
        source = chain(_solid(0), _solid(0), _solid(0xffff, raw_columns=4),
                       _solid(0xffff), _solid(0x62ec))
        frames = analyze_stream(source, 4, 4, prev_ae_delta=6)
        self.assertEqual([f["frame"] for f in frames], list(range(5)))
        self.assertEqual([f["prev_ae_delta"] for f in frames], [6, 7, 7, 7, 6])
        self.assertEqual([f["stats"]["next_ae_delta"] for f in frames], [7, 7, 7, 6, 6])
        self.assertEqual([f["accumulators"]["n"] for f in frames], [4, 4, 0, 4, 4])

    def test_random_frames_against_independent_coordinate_reference(self):
        rng = Random(2026)
        for width, height in ((4, 1020), (1020, 4), (160, 120), (28, 36)):
            for split in (0, 2, width - 2):
                words = [rng.randrange(65536) for _ in range(width * height)]
                samples = [_channels(words[y * width + x])
                           for y in range(0, height, 2) for x in range(split, width, 2)]
                n = len(samples)
                red, green, blue, lum = zip(*samples)
                mean = sum(lum) // n
                low, high = sorted(rng.sample(range(256), 2))
                prev = rng.randint(-8, 7)
                target = max(-8, min(7, prev + (mean < low) - (mean > high)))
                actual = compute_frame_stats(_frame(words, width, split), width, height,
                                             low, high, prev)
                self.assertEqual(actual, dict(
                    ae_mean=mean, ae_clip_hi=min(255, 256 * sum(v >= 240 for v in lum) // n),
                    ae_clip_lo=min(255, 256 * sum(v <= 15 for v in lum) // n),
                    awb_r_mean=sum(red) // n, awb_g_mean=sum(green) // n,
                    awb_b_mean=sum(blue) // n, next_ae_delta=target))

    def test_maximum_frame_counts_and_sums(self):
        # Repeat rows so the million-pixel input consumes only one row of storage.
        for pixel, hi, lo in ((0xffff, 260100, 0), (0, 0, 260100)):
            row = list(_solid(pixel, 1020, 1))
            first_row = row[:]
            row[0] = Beat(pixel, 0, 0)
            frame = chain(first_row, chain.from_iterable(repeat(row, 1019)))
            result = analyze_frame(frame, 1020, 1020)
            total = 66325500 if pixel else 0
            self.assertEqual(result["accumulators"], dict(
                n=260100, sum_y=total, sum_r=total, sum_g=total, sum_b=total,
                n_hi=hi, n_lo=lo))
            self.assertEqual(result["stats"]["ae_clip_hi"], 255 if hi else 0)
            self.assertEqual(result["stats"]["ae_clip_lo"], 255 if lo else 0)

    def test_bad_dimensions_and_configuration(self):
        for size in (-4, 0, 3, 5, 1021, 1024, 4.0):
            for w, h in ((size, 4), (4, size)):
                with self.subTest(w=w, h=h), self.assertRaises(ValueError):
                    compute_frame_stats(_solid(0), w, h)
        for key, invalid in (("ae_target_lo", (-1, 256, 1.5)),
                             ("ae_target_hi", (-1, 256, 1.5)),
                             ("prev_ae_delta", (-9, 8, 0.5)),
                             ("auto_ae_en", (-1, 2, 0.5))):
            for bad in invalid:
                with self.subTest(key=key, bad=bad), self.assertRaises(ValueError):
                    compute_frame_stats(_solid(0), 4, 4, **{key: bad})
        with self.assertRaises(ValueError):
            compute_frame_stats(_solid(0), 4, 4, 150, 149)

    def test_malformed_frames_and_unselected_beats(self):
        good = list(_solid(0))
        for field, bad_values in (("tdata", [-1, 65536, 1.25]),
                                  ("tuser", [-1, 4, 0.5]), ("tlast", [-1, 2, 0.5])):
            for bad in bad_values:
                corrupted = good[:]
                corrupted[1] = Beat(0, 2, 0)._replace(**{field: bad})
                with self.subTest(field=field, bad=bad), self.assertRaises(ValueError):
                    compute_frame_stats(corrupted, 4, 4)
        for index, word in ((0, Beat(0, 0, 0)), (5, Beat(0, 1, 0)),
                            (2, Beat(0, 0, 1)), (15, Beat(0, 0, 0)), (1, (0, 0))):
            corrupted = good[:]
            corrupted[index] = word
            with self.subTest(index=index), self.assertRaises(ValueError):
                compute_frame_stats(corrupted, 4, 4)
        for invalid in ([], good[:-1], good + good[:1], good + good):
            with self.subTest(length=len(invalid)), self.assertRaises(ValueError):
                compute_frame_stats(iter(invalid), 4, 4)
        for invalid in ([], good + good[:-1], good + good[1:]):
            with self.assertRaises(ValueError):
                analyze_stream(iter(invalid), 4, 4)
