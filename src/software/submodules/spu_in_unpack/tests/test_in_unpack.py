"""SPU input arbitration, nibble order, framing and split-screen boundaries."""

from itertools import chain, product, repeat
import unittest

from general.axis import Beat, TUSER_LEFT_RAW, TUSER_SOF, check_video_stream
from submodules.spu_in_unpack import process_stream


def _pins(words, digits=4, reverse=False):
    """Encode one frame using hexadecimal digits independent of the shift logic."""
    yield (0, 0, 1)
    for word in words:
        text = format(word, '0{}x'.format(digits))
        for digit in text[::-1] if reverse else text:
            yield (int(digit, 16), 1, 0)


def _frame(words, width, raw_columns=0):
    return [Beat(p, (TUSER_SOF if i == 0 else 0) |
                 (TUSER_LEFT_RAW if i % width < raw_columns else 0),
                 int(i % width == width - 1)) for i, p in enumerate(words)]


def _unused():
    raise AssertionError("The inactive source must not be read")
    yield


class TestInUnpack(unittest.TestCase):
    def test_every_rgb565_word_both_orders(self):
        for low_first in (0, 1):
            pins = _pins(range(65536), reverse=low_first)
            beats = process_stream(pins, 256, 256, nibble_lsb_first=low_first)
            self.assertEqual(len(beats), 65536)
            self.assertTrue(all(b.tdata == i for i, b in enumerate(beats)))
            self.assertEqual(check_video_stream(beats, 256, 256), [])

    def test_every_gray8_code_both_orders(self):
        # Truncate 8-bit luma independently for the 5/6/5 fields.
        expected = _frame([(y // 8) * 2049 + (y // 4) * 32 for y in range(256)], 16, 8)
        for low_first in (0, 1):
            pins = _pins(range(256), digits=2, reverse=low_first)
            actual = process_stream(pins, 16, 16, 1, low_first, 1, 4)
            self.assertEqual(actual, expected)

    def test_gaps_polarities_and_consecutive_frames(self):
        # Hold VSYNC for two clocks. Idle cycles within a pixel keep partial
        # nibbles. No gap at the line boundary, and the idle data is nonzero.
        frames = [[0x1234, 0xabcd, 0, 0xffff] * 4, [0x9876, 0x5001, 2, 3] * 4]
        for h, v in product((0, 1), repeat=2):
            with self.subTest(href_pol=h, vsync_pol=v):
                idle = (15, h, v)
                pins = [idle]
                for words in frames:
                    pins.extend([(0, h, 1-v)] * 2 + [idle])
                    for i, (n, _, _) in enumerate(list(_pins(words))[1:]):
                        if i % 4 == 2:
                            pins.extend([idle, idle])
                        pins.append((n, 1-h, v))
                actual = process_stream(iter(pins), 4, 4, split_demo_en=1, split_x=1,
                                        href_pol=h, vsync_pol=v)
                self.assertEqual(actual, _frame(frames[0], 4, 2) + _frame(frames[1], 4, 2))
                self.assertEqual(actual[0], Beat(0x1234, 3, 0))
                self.assertEqual(actual[-1], Beat(3, 0, 1))

    def test_source_selection_and_otu_retagging(self):
        words = [0x1234, 0xabcd, 0, 0xffff] * 4
        otu = _frame(words, 4, 4) + _frame(words[::-1], 4)
        saved = list(otu)
        direct = process_stream(_pins(words), 4, 4, otu_beats=_unused())
        self.assertEqual(direct, _frame(words, 4))
        for enable, code, raw in [(0, 255, 0), (1, 0, 0), (1, 1, 2), (1, 255, 4)]:
            # Even in the camera's Gray8 mode, OTU provides packed RGB565.
            result = process_stream(_unused(), 4, 4, fmt_gray8=1, nibble_lsb_first=1,
                                    split_demo_en=enable, split_x=code,
                                    ov_mode=1, otu_beats=iter(otu))
            self.assertEqual(result, _frame(words, 4, raw) + _frame(words[::-1], 4, raw))
        self.assertEqual(otu, saved)

    def test_default_split_register_and_full_width(self):
        words = list(range(160 * 4))
        self.assertEqual(process_stream(_pins(words), 160, 4, split_demo_en=1),
                         _frame(words, 160, 80))
        for code, count in [(0, 0), (1, 2), (79, 158), (80, 160), (81, 160), (255, 160)]:
            actual = process_stream(_pins(words), 160, 4, split_demo_en=1, split_x=code)
            self.assertEqual(actual, _frame(words, 160, count))

    def test_maximum_frame_and_split_code(self):
        # Stream a 1020x1020 frame without allocating millions of pin tuples.
        # 255 * 2 = 510 requires 9 bits. Columns 509 and 510 must differ.
        size = 1020
        pair = [(0, 1, 0)] * 2 + [(15, 1, 0)] * 2
        pins = chain([(0, 0, 1)], chain.from_iterable(repeat(pair, size * size // 2)))
        output = process_stream(pins, size, size, fmt_gray8=1, split_demo_en=1, split_x=255)
        self.assertEqual(len(output), 1040400)
        self.assertTrue(all(b.tdata == (0xffff if i % 2 else 0) for i, b in enumerate(output)))
        self.assertEqual(check_video_stream(output, size, size), [])
        self.assertTrue(all(bool(b.tuser & 2) == (i % size < 510) for i, b in enumerate(output)))
        self.assertEqual(output[509:511], [Beat(0xffff, 2, 0), Beat(0, 0, 0)])
        self.assertEqual(output[-1], Beat(0xffff, 0, 1))

    def test_bad_frame_size_and_registers(self):
        for bad in (-4, 0, 3, 5, 1021, 1024, 4.0):
            for w, h in ((bad, 4), (4, bad)):
                with self.subTest(w=w, h=h), self.assertRaises(ValueError):
                    process_stream(_pins([0] * 16), w, h)
        for name in ('ov_mode', 'fmt_gray8', 'nibble_lsb_first', 'href_pol', 'vsync_pol',
                     'split_demo_en', 'split_x'):
            for bad in (-1, 256 if name == 'split_x' else 2, 0.5):
                with self.subTest(name=name, bad=bad), self.assertRaises(ValueError):
                    process_stream(_pins([0] * 16), 4, 4, **{name: bad})

    def test_invalid_pin_levels_and_words(self):
        valid = list(_pins([0] * 16))
        for bad in [(-1, 1, 0), (16, 1, 0), (1.5, 1, 0), (0, -1, 0), (0, 2, 0),
                    (0, 1, -1), (0, 1, 2), (0, 1), (0, 1, 0, 0)]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                process_stream(valid[:1] + [bad] + valid[2:], 4, 4)

    def test_invalid_sync_length_and_trailing_nibbles(self):
        good = list(_pins([0x1234] * 16))
        for bad in [None, [], [(0, 0, 0)], good[1:], [(0, 1, 1)] + good, good[:1],
                    good[:-4], good[:-1], good[:-1] + good, good + good[-4:],
                    good + good[-1:], good + good[-1:] + good, good + good[:1]]:
            with self.subTest(length=None if bad is None else len(bad)), self.assertRaises(ValueError):
                process_stream(bad, 4, 4)

    def test_invalid_otu_payload_and_framing(self):
        src = _frame(range(16), 4)
        cases = [None, [], src[:-1], src + src[:1], src + src[1:] + src[:1]]
        for bad in [None, (0, 1), (0, 1, 0, 0), Beat(True, 1, 0),
                    Beat(-1, 1, 0), Beat(65536, 1, 0), Beat(0, -1, 0), Beat(0, 4, 0),
                    Beat(0, 1, -1), Beat(0, 1, 2), Beat(0, 0, 0), Beat(0, 1, 1)]:
            cases.append([bad] + src[1:])
        cases.append(src[:3] + [Beat(3, 0, 0)] + src[4:])
        cases.append(src[:1] + [Beat(1, 1, 0)] + src[2:])
        for i, bad in enumerate(cases):
            with self.subTest(case=i), self.assertRaises(ValueError):
                process_stream(None, 4, 4, ov_mode=1, otu_beats=bad)


if __name__ == '__main__':
    unittest.main()
