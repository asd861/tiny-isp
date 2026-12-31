"""Unittest coverage for the OTU DVP golden model."""

import contextlib
import inspect
import io
import itertools
import os
import tempfile
import unittest

from general import Beat, axis, nibble
from submodules import otu_dvp_rx
from submodules.otu_dvp_rx import dvp_to_beats
from submodules.otu_dvp_rx.dvp_rx import _decode, _pins_to_dvp
from submodules.otu_dvp_rx.__main__ import main


def frame(data, width=4):
    return [Beat(v, int(i == 0), int(i % width == width - 1)) for i, v in enumerate(data)]


RGB = [0xF800, 0x07E0, 0x001F, 0xABCD, 0, 65535, 1, 65534] * 2
Y = [0x00, 0x03, 0x04, 0x80, 0xA8, 0xAB, 0xAC, 0xFF] * 2
GRAY = [0x0000, 0x0000, 0x0020, 0x8410, 0xAD55, 0xAD55, 0xAD75, 0xFFFF] * 2


def raw_pins(words=RGB, gray=False, lsb=False, hp=0, vp=0):
    """Independent text-digit serializer, no use of the general encoder."""
    yield 0, hp, 1 - vp
    for word in words:
        digits = format(word, '02X' if gray else '04X')
        for digit in (digits[::-1] if lsb else digits):
            yield int(digit, 16), 1 - hp, vp


def synchronous(pins):
    return ((n, h, v, 0) for n, h, v in pins)


def timed_frames(en, pol, hp, vp, sync_gap=96, pulse=2, glitch=False):
    """Two 4x4 frames with independent raw sync and qualified data edge times."""
    payload = [n for n, _, _ in list(raw_pins())[1:]]
    stride = 5 if en else 1
    last = 10 + stride * (len(payload) - 1)
    data = {start + i * stride: n for start in (10, last + 112)
            for i, n in enumerate(payload)}
    # The selected PCLK edge is legal at +96 even for an illegal raw
    # VSYNC edge at +95. Data always resumes later, at +112.
    edges = set(data) | {2, last + max(sync_gap, 96)}
    for t in range(max(data) + 1):
        active = 2 <= t < 4 or last + sync_gap <= t < last + sync_gap + pulse
        if glitch and t == last + sync_gap + 2:
            active = False
        pclk = pol ^ (t in edges or t - 1 in edges)
        yield data.get(t, 0), hp ^ (t in data), vp ^ active, pclk


class DvpTests(unittest.TestCase):
    def test_project_api(self):
        self.assertEqual(otu_dvp_rx.__all__, ["STATUS", "dvp_to_beats"])
        self.assertEqual({name for name, obj in vars(otu_dvp_rx).items()
                          if callable(obj) and not name.startswith("_")}, {"dvp_to_beats"})
        self.assertEqual(str(inspect.signature(dvp_to_beats)),
                         "(dvp_samples, width, height, fmt_gray8=0, nibble_lsb_first=0)")
        self.assertEqual(dvp_to_beats(_pins_to_dvp(raw_pins()), 4, 4), frame(RGB))
        for gray, lsb in itertools.product((0, 1), repeat=2):
            pins = raw_pins(Y if gray else RGB, gray, lsb)
            got = dvp_to_beats(dvp_samples=_pins_to_dvp(pins), width=4, height=4,
                               fmt_gray8=gray, nibble_lsb_first=lsb)
            self.assertEqual(got, frame(GRAY if gray else RGB))
            self.assertTrue(all(isinstance(beat, Beat) for beat in got))

    def test_all_register_combinations(self):
        for gray, lsb, hp, vp, en, pol in itertools.product((0, 1), repeat=6):
            with self.subTest(gray=gray, lsb=lsb, href=hp, vsync=vp, en=en, pclk=pol):
                pins = raw_pins(Y if gray else RGB, gray, lsb, hp, vp)
                samples = _pins_to_dvp(pins, pol, 5) if en else synchronous(pins)
                got = _decode(
                    samples, 4, 4, gray, lsb, pclk_en=en, pclk_pol=pol, href_pol=hp, vsync_pol=vp)
                self.assertEqual(got, frame(GRAY if gray else RGB))

    def test_nibble_gaps_and_multiframe(self):
        expected = frame(RGB) + frame(list(reversed(RGB)))
        timing = nibble.PinTiming(gap_prob=0.4, seed=7, h_blank=16)
        pins = nibble.beats_to_nibbles(expected, 4, 4, timing=timing)
        received = _decode(_pins_to_dvp(pins), 4, 4, strict_blanking=True)
        self.assertEqual(received, expected)
        self.assertEqual(sum(b.tuser for b in received), 2)
        self.assertEqual(sum(b.tlast for b in received), 8)

    def test_edge_alignment_and_flush(self):
        # Only the selected edge carries the target sample. The last
        # transition is the final input tuple with no trailing clocks.
        for pol in (0, 1):
            samples = []
            for n, h, v in raw_pins():
                samples.extend([(9, 0, 0, pol)] * 2)
                samples.append((n, h, v, 1 - pol))
                samples.extend([(9, 0, 0, 1 - pol)] * 2)
            self.assertEqual(_decode(samples[:-2], 4, 4, pclk_pol=pol), frame(RGB))

    def test_clock_and_frame_spacing(self):
        with self.assertRaisesRegex(ValueError, "cycles_per_sample"):
            list(_pins_to_dvp(raw_pins(), cycles_per_sample=4))
        with self.assertRaisesRegex(ValueError, "PCLK"):
            dvp_to_beats([(0, 0, 0, p) for p in (0, 1, 1, 0, 0, 1)], 4, 4)

    def test_source_timing_boundaries(self):
        for en, pol, hp, vp in itertools.product((0, 1), repeat=4):
            with self.subTest(en=en, pol=pol, href=hp, vsync=vp):
                def decode(**timing):
                    samples = timed_frames(en, pol, hp, vp, **timing)
                    return _decode(samples, 4, 4, pclk_en=en, pclk_pol=pol,
                                   href_pol=hp, vsync_pol=vp, strict_blanking=True)

                with self.assertRaisesRegex(ValueError, "VSYNC gap 95 is below 96"):
                    decode(sync_gap=95)
                self.assertEqual(decode(sync_gap=96), frame(RGB) * 2)
                self.assertEqual(decode(sync_gap=97, pulse=3), frame(RGB) * 2)
                with self.assertRaisesRegex(ValueError, "VSYNC level shorter than 2"):
                    decode(pulse=1)
                # A one-clock inactive glitch can fall entirely between PCLK edges.
                with self.assertRaisesRegex(ValueError, "VSYNC level shorter than 2"):
                    decode(pulse=5, glitch=True)

    def test_partial_sync_levels_at_trace_limits(self):
        # An active level already in progress at t=0 has no known start.
        got = _decode(synchronous(raw_pins()), 4, 4, pclk_en=0, strict_blanking=True)
        self.assertEqual(got, frame(RGB))
        # End between PCLK edges, one clock into a new VSYNC of unknown width.
        samples = list(_pins_to_dvp(raw_pins())) + [(0, 0, 0, 0)] * 96 + [(0, 0, 1, 0)]
        self.assertEqual(_decode(samples, 4, 4, strict_blanking=True), frame(RGB))

    def test_reject_malformed_stream(self):
        good = list(raw_pins())
        for pins in ([], [(0, 0, 0)], good[1:], [(0, 1, 1)], good[:-1],
                     good[:-1] + good, good + [(5, 1, 0)] + good,
                     [(16, 0, 1)] + good[1:], [(0, 2, 1)], [(0, 0, -1)]):
            with self.assertRaises(ValueError):
                _decode(synchronous(pins), 4, 4, pclk_en=0)
        with self.assertRaises(ValueError):
            dvp_to_beats([(0, 0, 1, 2)], 4, 4)
        with self.assertRaises(ValueError):
            dvp_to_beats([(0, 0, 0)], 4, 4)

    def test_geometry_and_config(self):
        for width, height in ((2, 4), (4, 1024), (0, 4)):
            with self.assertRaises(ValueError):
                dvp_to_beats([], width, height)
        for width, height in ((1020, 4), (4, 1020)):
            words = [65535, 0] * (width * height // 2)
            got = _decode(synchronous(raw_pins(words)), width, height, pclk_en=0)
            self.assertEqual(got, frame(words, width))
        for key in ("fmt_gray8", "nibble_lsb_first", "pclk_pol", "href_pol", "vsync_pol",
                    "pclk_en", "strict_blanking"):
            with self.assertRaises(ValueError):
                _decode(_pins_to_dvp(raw_pins()), 4, 4, **{key: 2})

    def test_cli_reads_both_header_layouts(self):
        with tempfile.TemporaryDirectory() as root:
            source = os.path.join(root, "pins.nib")
            dest = os.path.join(root, "out.axis")
            for header in [
                    ("format=GRAY8 width=4 height=4 frames=1",
                     "nibble_lsb_first=1 pclk_pol=1"),
                    ("width=4 height=4 frames=1 format=GRAY8", "nibble_lsb_first=1",
                     "timing: gap_prob=0.03 href_pol=1 seed=1 vsync_pol=1")]:
                inverted = int(header[-1].startswith("timing:"))
                pins = raw_pins(Y, gray=True, lsb=True, hp=inverted, vp=inverted)
                nibble.write_nibble_trace(source, pins, comments=header)
                main(["run", "--in", source, "--out", dest])
                self.assertEqual(axis.read_trace(dest)[0], frame(GRAY))

    def test_cli_rejects_inconsistent_settings_before_writing(self):
        with tempfile.TemporaryDirectory() as root:
            source = os.path.join(root, "pins.nib")
            dest = os.path.join(root, "out.axis")
            base = "width=4 height=4 format=RGB565 nibble_lsb_first=0"
            for suffix, flag in [("frames=1", ["--lsb-first"]), ("frames=2", []),
                                 ("frames=1", ["--fmt", "GRAY8"]), ("nibble_lsb_first=1", [])]:
                nibble.write_nibble_trace(source, raw_pins(), comments=(base, suffix))
                with self.assertRaises(SystemExit) as err, contextlib.redirect_stderr(io.StringIO()):
                    main(["run", "--in", source, "--out", dest] + flag)
                self.assertEqual(err.exception.code, 2)
                self.assertFalse(os.path.exists(dest))

    def test_cli_files(self):
        with tempfile.TemporaryDirectory() as root:
            prefix = os.path.join(root, "frame")
            nibble.write_nibble_trace(prefix + ".nib", raw_pins(Y, gray=True, lsb=True))
            main(["run", "--in", prefix + ".nib", "--out", prefix + ".axis",
                  "--width", "4", "--height", "4", "--fmt", "GRAY8",
                  "--pclk-pol", "1", "--lsb-first"])
            self.assertEqual(axis.read_trace(prefix + ".axis"),
                             (frame(GRAY), axis.StreamInfo(4, 4, 1, "RGB565")))


if __name__ == "__main__":
    unittest.main()
