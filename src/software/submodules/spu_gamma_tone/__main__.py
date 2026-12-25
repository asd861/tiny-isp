"""CLI and DV vector generator for spu_gamma_tone.

Usage (run from tiny-isp/src/software):
  python3 -m submodules.spu_gamma_tone run --in a.axis --out b.axis --gamma-sel N [--en-gamma 0|1] [--memh]
  python3 -m submodules.spu_gamma_tone lut
  python3 -m submodules.spu_gamma_tone vectors
"""

import argparse
import os
import random
import sys

from general.axis import (
    Beat,
    StreamInfo,
    TUSER_LEFT_RAW,
    TUSER_SOF,
    read_trace,
    write_memh,
    write_trace,
)
from .gamma_tone import (
    CURVE_NAMES,
    GAMMA_LINEAR,
    GAMMA_NIGHT,
    GAMMA_SCURVE,
    GAMMA_SRGB,
    build_lut6,
    process_stream,
)

VECTOR_WIDTH = 64
VECTOR_HEIGHT = 4
VECTOR_FRAMES = 2
VECTOR_SPLIT_X = 16
VECTOR_RANDOM_SEED = 0x5A17


def format_lut6_table():
    """Return the deterministic human-readable 4x64 LUT text."""
    lines = [
        '# spu_gamma_tone 6-bit tone curve LUT (4 curves x 64 entries)',
        '# Every entry is an integer in 0..63; shift terms floored separately.',
    ]
    for sel in (GAMMA_LINEAR, GAMMA_SRGB, GAMMA_NIGHT, GAMMA_SCURVE):
        lut = build_lut6(sel)
        lines.append('')
        lines.append('# sel=%d (%s)' % (sel, CURVE_NAMES[sel]))
        for row_start in range(0, 64, 16):
            chunk = lut[row_start:row_start + 16]
            vals = ' '.join('%2d' % v for v in chunk)
            lines.append('%2d..%2d: %s' % (row_start, row_start + 15, vals))
    return '\n'.join(lines) + '\n'


def _pack_rgb565(r5, g6, b5):
    return ((r5 & 0x1F) << 11) | ((g6 & 0x3F) << 5) | (b5 & 0x1F)


def build_directed_input():
    """Construct the deterministic 64x4, 2-frame directed DV input stream.

    Frame 0 rows:
      y=0: R ramp (R5 = x>>1, G6 = 0,    B5 = 0)
      y=1: G ramp (R5 = 0,    G6 = x,    B5 = 0)
      y=2: B ramp (R5 = 0,    G6 = 0,    B5 = x>>1)
      y=3: Gray   (R5 = x>>1, G6 = x,    B5 = x>>1)
    Frame 1:
      Seeded random RGB565 pixels with TUSER_LEFT_RAW set on cols x < 16.
    """
    rng = random.Random(VECTOR_RANDOM_SEED)
    beats = []

    for frame_idx in range(VECTOR_FRAMES):
        for y in range(VECTOR_HEIGHT):
            for x in range(VECTOR_WIDTH):
                if frame_idx == 0:
                    if y == 0:
                        tdata = _pack_rgb565(x >> 1, 0, 0)
                    elif y == 1:
                        tdata = _pack_rgb565(0, x, 0)
                    elif y == 2:
                        tdata = _pack_rgb565(0, 0, x >> 1)
                    else:
                        tdata = _pack_rgb565(x >> 1, x, x >> 1)
                    tuser = TUSER_SOF if (y == 0 and x == 0) else 0
                else:
                    tdata = rng.randint(0, 0xFFFF)
                    tuser = 0
                    if y == 0 and x == 0:
                        tuser |= TUSER_SOF
                    if x < VECTOR_SPLIT_X:
                        tuser |= TUSER_LEFT_RAW
                tlast = 1 if x == VECTOR_WIDTH - 1 else 0
                beats.append(Beat(tdata, tuser, tlast))

    info = StreamInfo(VECTOR_WIDTH, VECTOR_HEIGHT, VECTOR_FRAMES, 'RGB565')
    return beats, info


def _memh_path_for(axis_path):
    if axis_path.endswith('.axis'):
        return axis_path[:-5] + '.memh'
    return axis_path + '.memh'


def _write_vector_pair(dirpath, stem, beats, info, comments, annotate=True):
    axis_path = os.path.join(dirpath, stem + '.axis')
    memh_path = os.path.join(dirpath, stem + '.memh')
    write_trace(axis_path, beats, info, comments=comments, annotate=annotate)
    write_memh(memh_path, beats)


def generate_vectors(dirpath=None):
    """Generate all committed DV vectors under spu_gamma_tone/vectors/."""
    if dirpath is None:
        dirpath = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'vectors')
    if not os.path.isdir(dirpath):
        os.makedirs(dirpath)

    in_beats, info = build_directed_input()
    _write_vector_pair(
        dirpath,
        'directed_in',
        in_beats,
        info,
        comments=(
            'spu_gamma_tone directed DV input vector',
            'frame 0: y=0 R ramp, y=1 G ramp, y=2 B ramp, y=3 gray ramp',
            'frame 1: seeded random (seed=0x%X), TUSER_LEFT_RAW on x<%d' % (
                VECTOR_RANDOM_SEED, VECTOR_SPLIT_X
            ),
        ),
        annotate=True,
    )

    for sel in (GAMMA_LINEAR, GAMMA_SRGB, GAMMA_NIGHT, GAMMA_SCURVE):
        out_beats = process_stream(in_beats, en_gamma=1, gamma_sel=sel)
        _write_vector_pair(
            dirpath,
            'directed_out_sel%d' % sel,
            out_beats,
            info,
            comments=(
                'spu_gamma_tone expected output: en_gamma=1 gamma_sel=%d (%s)' % (
                    sel, CURVE_NAMES[sel]
                ),
            ),
            annotate=True,
        )

    bypass_beats = process_stream(in_beats, en_gamma=0, gamma_sel=GAMMA_SRGB)
    _write_vector_pair(
        dirpath,
        'directed_out_bypass',
        bypass_beats,
        info,
        comments=(
            'spu_gamma_tone expected output: en_gamma=0 gamma_sel=%d (%s, bypassed)' % (
                GAMMA_SRGB, CURVE_NAMES[GAMMA_SRGB]
            ),
        ),
        annotate=True,
    )

    lut_path = os.path.join(dirpath, 'lut6.txt')
    with open(lut_path, 'w') as fp:
        fp.write(format_lut6_table())

    return dirpath


def _cmd_run(args):
    beats, info = read_trace(args.input_path)
    out_beats = process_stream(beats, en_gamma=args.en_gamma, gamma_sel=args.gamma_sel)
    comments = (
        'spu_gamma_tone en_gamma=%d gamma_sel=%d (%s)' % (
            args.en_gamma, args.gamma_sel, CURVE_NAMES[args.gamma_sel]
        ),
    )
    out_dir = os.path.dirname(os.path.abspath(args.output_path))
    if out_dir and not os.path.isdir(out_dir):
        os.makedirs(out_dir)
    write_trace(args.output_path, out_beats, info, comments=comments)
    if args.memh:
        write_memh(_memh_path_for(args.output_path), out_beats)
    return 0


def _cmd_lut(_args):
    sys.stdout.write(format_lut6_table())
    return 0


def _cmd_vectors(_args):
    dirpath = generate_vectors()
    print('Generated vectors in %s' % dirpath)
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog='python3 -m submodules.spu_gamma_tone',
        description='SPU Stage 3 (gamma / tone curve) golden model CLI',
    )
    sub = parser.add_subparsers(dest='command')
    sub.required = True

    p_run = sub.add_parser('run', help='Process an .axis video trace')
    p_run.add_argument('--in', dest='input_path', required=True, help='Input .axis trace path')
    p_run.add_argument('--out', dest='output_path', required=True, help='Output .axis trace path')
    p_run.add_argument(
        '--gamma-sel', type=int, required=True, choices=[0, 1, 2, 3],
        help='Curve select: 0=Linear, 1=sRGB, 2=Night Vision, 3=High-Contrast S',
    )
    p_run.add_argument(
        '--en-gamma', type=int, default=1, choices=[0, 1],
        help='Enable gamma stage (default: 1)',
    )
    p_run.add_argument(
        '--memh', action='store_true',
        help='Also write sibling .memh file next to --out',
    )
    p_run.set_defaults(func=_cmd_run)

    p_lut = sub.add_parser('lut', help='Print the 4x64 6-bit tone curve LUT')
    p_lut.set_defaults(func=_cmd_lut)

    p_vec = sub.add_parser('vectors', help='Regenerate committed DV vectors under vectors/')
    p_vec.set_defaults(func=_cmd_vectors)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == '__main__':
    sys.exit(main())
