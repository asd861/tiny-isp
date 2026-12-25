"""Unit tests for spu_gamma_tone golden model, CLI, and DV vectors."""

import os
import shutil
import tempfile
import time
import unittest

from general.axis import (
    Beat,
    TUSER_LEFT_RAW,
    TUSER_SOF,
    check_video_stream,
    read_memh,
    read_trace,
)
from submodules.spu_gamma_tone import (
    CURVE_NAMES,
    GAMMA_LINEAR,
    GAMMA_NIGHT,
    GAMMA_SCURVE,
    GAMMA_SRGB,
    build_lut16,
    build_lut6,
    process_pixel,
    process_stream,
    tone_curve6,
)
from submodules.spu_gamma_tone.__main__ import (
    VECTOR_FRAMES,
    VECTOR_HEIGHT,
    VECTOR_WIDTH,
    format_lut6_table,
    generate_vectors,
    main as cli_main,
)

# Independently hand-derived 4x64 expected LUT from the frozen formulas:
#   sel 0 (Linear):
#     f(v) = v
#   sel 1 (sRGB-approx):
#     v<8: 2v | v<24: d=v-8, 16+d+(d>>2) | v<48: d=v-24, 36+(d>>1)+(d>>2)
#     else: d=v-48, 54+(d>>1)+(d>>3)
#   sel 2 (Night Vision):
#     v<8: 4v | v<24: 32+(v-8) | else: min(63, 48+((v-24)>>1))
#   sel 3 (High-Contrast S):
#     v<16: v>>1 | v<48: d=v-16, 8+d+(d>>1) | else: 56+((v-48)>>1)
EXPECTED_LUT6 = {
    0: [
         0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14, 15,
        16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31,
        32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47,
        48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63,
    ],
    1: [
         0,  2,  4,  6,  8, 10, 12, 14, 16, 17, 18, 19, 21, 22, 23, 24,
        26, 27, 28, 29, 31, 32, 33, 34, 36, 36, 37, 37, 39, 39, 40, 40,
        42, 42, 43, 43, 45, 45, 46, 46, 48, 48, 49, 49, 51, 51, 52, 52,
        54, 54, 55, 55, 56, 56, 57, 57, 59, 59, 60, 60, 61, 61, 62, 62,
    ],
    2: [
         0,  4,  8, 12, 16, 20, 24, 28, 32, 33, 34, 35, 36, 37, 38, 39,
        40, 41, 42, 43, 44, 45, 46, 47, 48, 48, 49, 49, 50, 50, 51, 51,
        52, 52, 53, 53, 54, 54, 55, 55, 56, 56, 57, 57, 58, 58, 59, 59,
        60, 60, 61, 61, 62, 62, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63,
    ],
    3: [
         0,  0,  1,  1,  2,  2,  3,  3,  4,  4,  5,  5,  6,  6,  7,  7,
         8,  9, 11, 12, 14, 15, 17, 18, 20, 21, 23, 24, 26, 27, 29, 30,
        32, 33, 35, 36, 38, 39, 41, 42, 44, 45, 47, 48, 50, 51, 53, 54,
        56, 56, 57, 57, 58, 58, 59, 59, 60, 60, 61, 61, 62, 62, 63, 63,
    ],
}

EXPECTED_FILES = [
    'directed_in.axis',
    'directed_in.memh',
    'directed_out_sel0.axis',
    'directed_out_sel0.memh',
    'directed_out_sel1.axis',
    'directed_out_sel1.memh',
    'directed_out_sel2.axis',
    'directed_out_sel2.memh',
    'directed_out_sel3.axis',
    'directed_out_sel3.memh',
    'directed_out_bypass.axis',
    'directed_out_bypass.memh',
    'lut6.txt',
]


class TestToneCurveMath(unittest.TestCase):
    def test_constants(self):
        self.assertEqual(GAMMA_LINEAR, 0)
        self.assertEqual(GAMMA_SRGB, 1)
        self.assertEqual(GAMMA_NIGHT, 2)
        self.assertEqual(GAMMA_SCURVE, 3)
        self.assertEqual(
            CURVE_NAMES,
            {0: 'Linear', 1: 'sRGB', 2: 'Night Vision', 3: 'High-Contrast S'},
        )

    def test_hardcoded_lut6_all_curves(self):
        for sel in (0, 1, 2, 3):
            lut = build_lut6(sel)
            self.assertEqual(len(lut), 64)
            self.assertEqual(lut, EXPECTED_LUT6[sel], msg='Mismatch on sel=%d' % sel)

    def test_endpoints_and_monotonicity(self):
        expected_max = {0: 63, 1: 62, 2: 63, 3: 63}
        for sel in (0, 1, 2, 3):
            lut = build_lut6(sel)
            self.assertEqual(lut[0], 0)
            self.assertEqual(lut[63], expected_max[sel])
            for i in range(63):
                self.assertLessEqual(lut[i], lut[i + 1], msg='Non-monotonic sel=%d v=%d' % (sel, i))
            for v in lut:
                self.assertGreaterEqual(v, 0)
                self.assertLessEqual(v, 63)

    def test_invalid_inputs_raise(self):
        with self.assertRaises(ValueError):
            tone_curve6(-1, 0)
        with self.assertRaises(ValueError):
            tone_curve6(64, 0)
        with self.assertRaises(ValueError):
            tone_curve6(10, 4)
        with self.assertRaises(ValueError):
            process_pixel(-1, 0)
        with self.assertRaises(ValueError):
            process_pixel(0x10000, 0)
        with self.assertRaises(ValueError):
            build_lut6(-1)
        with self.assertRaises(ValueError):
            build_lut16(9)
        with self.assertRaises(ValueError):
            process_stream([], en_gamma=1, gamma_sel=5)


class TestPixelAndStream(unittest.TestCase):
    def test_linear_identity_all_65536(self):
        lut0 = build_lut16(GAMMA_LINEAR)
        for p in range(65536):
            self.assertEqual(process_pixel(p, GAMMA_LINEAR), p)
            self.assertEqual(lut0[p], p)

    def test_build_lut16_matches_process_pixel(self):
        for sel in (0, 1, 2, 3):
            lut = build_lut16(sel)
            self.assertEqual(len(lut), 65536)
            for p in range(65536):
                self.assertEqual(lut[p], process_pixel(p, sel), msg='sel=%d p=0x%04X' % (sel, p))

    def test_build_lut16_returns_independent_copy(self):
        lut_a = build_lut16(GAMMA_SRGB)
        orig = lut_a[100]
        lut_a[100] = 0xDEAD
        lut_b = build_lut16(GAMMA_SRGB)
        self.assertEqual(lut_b[100], orig)

    def test_bypass_and_left_raw_and_sidebands(self):
        beats = [
            Beat(0x1082, TUSER_SOF, 0),
            Beat(0x1082, TUSER_LEFT_RAW, 0),
            Beat(0x1082, TUSER_SOF | TUSER_LEFT_RAW, 1),
            Beat(0xFFFF, 0, 1),
        ]
        # Bypass: en_gamma=0 preserves everything even with non-identity curve
        bypass = process_stream(beats, en_gamma=0, gamma_sel=GAMMA_NIGHT)
        self.assertEqual(bypass, beats)

        # Enabled: LEFT_RAW beats pass tdata through, others transformed
        out = process_stream(beats, en_gamma=1, gamma_sel=GAMMA_NIGHT)
        self.assertEqual(len(out), len(beats))
        self.assertEqual(out[0], Beat(process_pixel(0x1082, GAMMA_NIGHT), TUSER_SOF, 0))
        self.assertNotEqual(out[0].tdata, 0x1082)
        self.assertEqual(out[1], beats[1])
        self.assertEqual(out[2], beats[2])
        self.assertEqual(out[3], Beat(process_pixel(0xFFFF, GAMMA_NIGHT), 0, 1))

    def test_stream_performance_160x120x24(self):
        w, h, frames = 160, 120, 24
        # Warm LUT cache once (still test full process_stream path).
        build_lut16(GAMMA_SRGB)
        base = []
        for f in range(frames):
            for y in range(h):
                for x in range(w):
                    tdata = ((x & 0x1F) << 11) | ((y & 0x3F) << 5) | ((f + x) & 0x1F)
                    tuser = TUSER_SOF if (y == 0 and x == 0) else 0
                    if x < 80:
                        tuser |= TUSER_LEFT_RAW
                    tlast = 1 if x == w - 1 else 0
                    base.append(Beat(tdata, tuser, tlast))
        t0 = time.monotonic()
        out = process_stream(base, en_gamma=1, gamma_sel=GAMMA_SRGB)
        elapsed = time.monotonic() - t0
        self.assertEqual(len(out), w * h * frames)
        self.assertLessEqual(elapsed, 2.0, msg='process_stream took %.3fs (>2.0s)' % elapsed)


class TestVectorsAndCLI(unittest.TestCase):
    def setUp(self):
        self.vec_dir = os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
            'vectors',
        )
        self.tmpdir = tempfile.mkdtemp(prefix='spu_gamma_test_')

    def tearDown(self):
        shutil.rmtree(self.tmpdir, ignore_errors=True)

    def test_committed_vectors_match_regeneration_byte_identical(self):
        regen_dir = os.path.join(self.tmpdir, 'vectors')
        generate_vectors(regen_dir)
        for fname in EXPECTED_FILES:
            committed = os.path.join(self.vec_dir, fname)
            regenerated = os.path.join(regen_dir, fname)
            self.assertTrue(os.path.isfile(committed), msg='Missing vector file: %s' % fname)
            with open(committed, 'rb') as f1, open(regenerated, 'rb') as f2:
                self.assertEqual(f1.read(), f2.read(), msg='Mismatch in %s' % fname)

    def test_committed_vectors_valid_video_and_memh_consistent(self):
        in_beats, in_info = read_trace(os.path.join(self.vec_dir, 'directed_in.axis'))
        self.assertEqual((in_info.width, in_info.height, in_info.frames), (VECTOR_WIDTH, VECTOR_HEIGHT, VECTOR_FRAMES))
        self.assertEqual(check_video_stream(in_beats, VECTOR_WIDTH, VECTOR_HEIGHT), [])
        self.assertEqual(read_memh(os.path.join(self.vec_dir, 'directed_in.memh')), in_beats)

        for sel in (0, 1, 2, 3):
            stem = 'directed_out_sel%d' % sel
            out_beats, out_info = read_trace(os.path.join(self.vec_dir, stem + '.axis'))
            self.assertEqual(out_info, in_info)
            self.assertEqual(check_video_stream(out_beats, VECTOR_WIDTH, VECTOR_HEIGHT), [])
            self.assertEqual(read_memh(os.path.join(self.vec_dir, stem + '.memh')), out_beats)
            self.assertEqual(out_beats, process_stream(in_beats, en_gamma=1, gamma_sel=sel))

        bypass_beats, _ = read_trace(os.path.join(self.vec_dir, 'directed_out_bypass.axis'))
        self.assertEqual(bypass_beats, in_beats)
        self.assertEqual(read_memh(os.path.join(self.vec_dir, 'directed_out_bypass.memh')), in_beats)

        with open(os.path.join(self.vec_dir, 'lut6.txt'), 'r') as fp:
            self.assertEqual(fp.read(), format_lut6_table())

    def test_cli_run_with_memh(self):
        in_path = os.path.join(self.vec_dir, 'directed_in.axis')
        out_axis = os.path.join(self.tmpdir, 'out.axis')
        out_memh = os.path.join(self.tmpdir, 'out.memh')
        rc = cli_main([
            'run', '--in', in_path, '--out', out_axis,
            '--gamma-sel', '2', '--en-gamma', '1', '--memh',
        ])
        self.assertEqual(rc, 0)
        got_beats, _ = read_trace(out_axis)
        exp_beats, _ = read_trace(os.path.join(self.vec_dir, 'directed_out_sel2.axis'))
        self.assertEqual(got_beats, exp_beats)
        self.assertEqual(read_memh(out_memh), exp_beats)


if __name__ == '__main__':
    unittest.main()
