"""Bit-exact Q2.2, signed AE feedback and AXI4-Stream framing checks."""

import contextlib
import io
import os
from pathlib import Path
import tempfile
import unittest

from general import axis
from general.axis import Beat, TUSER_LEFT_RAW, TUSER_SOF, check_video_stream
from submodules.spu_wb_gain import apply_q22_gain, process_pixel, process_stream
from submodules.spu_wb_gain import __main__ as cli


def _rgb(r, g, b):
    """Pack native 5/6/5-bit channel values."""
    return (r << 11) | (g << 5) | b


class TestWbGain(unittest.TestCase):
    def test_all_channel_values_and_gains(self):
        for limit in (31, 63):
            for value in range(limit + 1):
                # Truncate the half and quarter independently, even for 0.75x.
                half, quarter = value // 2, value // 4
                fractions = (0, quarter, half, half + quarter)
                for gain in range(16):
                    whole, fraction = divmod(gain, 4)
                    expected = min(limit, value * whole + fractions[fraction])
                    self.assertEqual(apply_q22_gain(value, gain, limit), expected,
                                     msg='value={} gain={} limit={}'.format(value, gain, limit))

    def test_unity_all_rgb565_codes(self):
        for pixel in range(65536):
            self.assertEqual(process_pixel(pixel), pixel)

    def test_independent_channels_and_truncation(self):
        # Red at 1.75x gives 11 + 5 + 2 = 18. A single final floor gives 19.
        actual = process_pixel(_rgb(11, 41, 29), gain_r=7, gain_g=8, gain_b=3)
        self.assertEqual(actual, _rgb(18, 63, 21))
        self.assertEqual(process_pixel(0xFFFF, 15, 15, 15), 0xFFFF)

    def test_limits_before_narrowing(self):
        # Doubling (16,32,16) must saturate instead of wrapping to black.
        for pixel, expected in [(0x0000, 0x0000), (0x7BEF, 0xF7DE),
                                (0x8410, 0xFFFF), (0xFFFF, 0xFFFF)]:
            self.assertEqual(process_pixel(pixel, 8, 8, 8), expected)
        # (4,4,4) makes the clamped codes observable, even at both extremes.
        for gains, bias, expected in [
            ((0, 0, 0), -8, (1, 1, 1)),        # raw sums -8
            ((8, 9, 10), -8, (1, 1, 2)),       # raw sums 0, 1, 2
            ((7, 8, 9), 7, (14, 15, 15)),      # raw sums 14, 15, 16
            ((15, 15, 15), 7, (15, 15, 15)),   # raw sums 22
        ]:
            result = process_pixel(_rgb(4, 4, 4), *gains, ae_delta=bias, auto_ae_en=1)
            self.assertEqual(result, _rgb(*expected))

    def test_register_limits(self):
        for config in [dict(gain_r=-1), dict(gain_g=16), dict(gain_b=1.5),
                       dict(ae_delta=-9), dict(ae_delta=8), dict(auto_ae_en=2)]:
            with self.subTest(config=config), self.assertRaises(ValueError):
                process_pixel(0, **config)
        for bad_pixel in (-1, 0x10000, 1.5):
            with self.subTest(pixel=bad_pixel), self.assertRaises(ValueError):
                process_pixel(bad_pixel)
        with self.assertRaises(ValueError):
            process_stream([], en_wb=2)
        with self.assertRaises(ValueError):
            apply_q22_gain(32, 4, 31)
        with self.assertRaises(ValueError):
            apply_q22_gain(0, 4, 255)

    def test_cli_trace_and_memh(self):
        beats = [Beat(_rgb(4, 8, 4), int(i == 0), int(i % 4 == 3)) for i in range(16)]
        info = axis.StreamInfo(4, 4, 1, 'RGB565')
        with tempfile.TemporaryDirectory() as folder:
            src = os.path.join(folder, 'input.axis')
            dst = os.path.join(folder, 'output.axis')
            axis.write_trace(src, beats, info)
            rc = cli.main(['run', '--in', src, '--out', dst, '--memh',
                           '--wb-gain', '3', '4', '6', '--auto-ae-en', '1', '--ae-delta', '-1'])
            self.assertEqual(rc, 0)
            expected = [b._replace(tdata=_rgb(2, 6, 5)) for b in beats]
            self.assertEqual(axis.read_trace(dst), (expected, info))
            self.assertEqual(axis.read_memh(os.path.join(folder, 'output.memh')), expected)

    def test_cli_rejects_invalid_traces_and_preserves_input(self):
        info = axis.StreamInfo(4, 4, 1, 'RGB565')
        valid = [Beat(1, int(i == 0), int(i % 4 == 3)) for i in range(16)]
        cases = [
            ('missing SOF', [Beat(1, 0, 0)] + valid[1:], [], 'output.axis'),
            ('truncated', valid[:-1], [], 'output.axis'),
            ('invalid AE', valid, ['--ae-delta', '8'], 'output.axis'),
            ('same file', valid, [], 'input.axis'),
            ('MEMH collision', valid, ['--memh'], 'input.axis'),
        ]
        for case, beats, flags, name in cases:
            with self.subTest(case=case), tempfile.TemporaryDirectory() as folder:
                src = Path(folder) / ('input.memh' if case == 'MEMH collision' else 'input.axis')
                axis.write_trace(str(src), beats, info)
                before = src.read_bytes()
                args = ['run', '--in', str(src), '--out', os.path.join(folder, name)] + flags
                with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as exc:
                    cli.main(args)
                self.assertEqual(exc.exception.code, 2)
                self.assertEqual(src.read_bytes(), before)
                self.assertEqual(os.listdir(folder), [src.name])

    def test_all_ae_codes_auto_and_manual(self):
        # With input 4, Q2.2 scaling yields the effective register code directly.
        pixel = _rgb(4, 4, 4)
        for code in range(16):
            for delta in range(-8, 8):
                with self.subTest(code=code, delta=delta):
                    gains = (code, 15 - code, (code + 7) % 16)
                    auto = _rgb(*(max(1, min(15, g + delta)) for g in gains))
                    self.assertEqual(process_pixel(pixel, *gains, ae_delta=delta, auto_ae_en=1), auto)
                    self.assertEqual(process_pixel(pixel, *gains, ae_delta=delta), _rgb(*gains))

    def test_new_configuration_applies_at_first_pixel_of_each_frame(self):
        frame = [Beat(_rgb(8, 16, 8), int(i == 0), int(i % 4 == 3)) for i in range(16)]
        result = []
        for delta, rgb in [(-2, (4, 8, 4)), (1, (10, 20, 10)), (0, (8, 16, 8))]:
            out = process_stream(iter(frame), auto_ae_en=1, ae_delta=delta)
            self.assertEqual(out, [b._replace(tdata=_rgb(*rgb)) for b in frame])
            result.extend(out)
        self.assertEqual(check_video_stream(result, 4, 4), [])

    def test_signed_ae_offset_and_clamping(self):
        # Multiples of four make the effective gains directly observable.
        pixel = _rgb(4, 8, 4)
        gains = dict(gain_r=0, gain_g=7, gain_b=12)
        for delta, expected in [
            (-8, (1, 2, 4)),
            (-1, (1, 12, 11)),
            (0, (1, 14, 12)),
            (1, (1, 16, 13)),
            (7, (7, 28, 15)),
        ]:
            with self.subTest(delta=delta):
                actual = process_pixel(pixel, ae_delta=delta, auto_ae_en=1, **gains)
                self.assertEqual(actual, _rgb(*expected))
                manual = process_pixel(pixel, ae_delta=delta, auto_ae_en=0, **gains)
                self.assertEqual(manual, _rgb(0, 14, 12))

    def test_two_frames_split_bypass_and_sidebands(self):
        beats, expected = [], []
        for i in range(32):
            # First 4x4 frame is split. Second frame processes even the SOF beat.
            raw = i < 16 and i % 4 < 2
            user = TUSER_SOF if i % 16 == 0 else 0
            if raw:
                user |= TUSER_LEFT_RAW
            last = int(i % 4 == 3)
            pixel = _rgb(i, i + 1, 31 - i)
            beats.append(Beat(pixel, user, last))
            adjusted = _rgb(min(31, 2 * i), (i + 1) // 2, 31 - i)
            expected.append(Beat(pixel if raw else adjusted, user, last))

        original = list(beats)
        cfg = dict(gain_r=6, gain_g=0, gain_b=2, ae_delta=2, auto_ae_en=1)
        out = process_stream(beats, **cfg)
        self.assertEqual(out, expected)
        self.assertEqual(check_video_stream(out, 4, 4), [])
        self.assertEqual(beats, original)
        self.assertEqual(process_stream(beats, en_wb=0, **cfg), original)
        self.assertEqual(beats, original)


if __name__ == '__main__':
    unittest.main()
