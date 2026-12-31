"""Run the WB Golden on a saved AXI4-Stream trace from src/software/."""

import argparse
import os
import sys

from general import axis
from .wb_gain import process_stream


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command')
    commands.required = True
    run = commands.add_parser('run', help='Apply white balance to an RGB565 .axis trace')
    run.add_argument('--in', dest='source', required=True)
    run.add_argument('--out', dest='target', required=True)
    run.add_argument('--wb-gain', type=int, nargs=3, metavar=('R', 'G', 'B'),
                     default=(4, 4, 4), help='Q2.2 register codes, 0..15 (default: 4 4 4)')
    run.add_argument('--en-wb', type=int, choices=(0, 1), default=1)
    run.add_argument('--auto-ae-en', type=int, choices=(0, 1), default=0)
    run.add_argument('--ae-delta', type=int, default=0, help='Signed AE bias, -8..7')
    run.add_argument('--memh', action='store_true', help='Write a sibling .memh for RTL')
    args = parser.parse_args(argv)

    if args.memh and not args.target.lower().endswith('.axis'):
        parser.error('--memh requires an .axis output path')
    outputs = [args.target]
    if args.memh:
        outputs.append(os.path.splitext(args.target)[0] + '.memh')
    try:
        for path in outputs:
            if os.path.exists(path) and os.path.samefile(args.source, path):
                parser.error('Choose separate output files to preserve the input trace')
        beats, info = axis.read_trace(args.source)
        axis.check_frame_size(info.width, info.height)
        if info.fmt != 'RGB565' or len(beats) != info.width * info.height * info.frames:
            raise ValueError('Expected RGB565 data matching the trace dimensions')
        errors = axis.check_video_stream(beats, info.width, info.height)
        if errors:
            raise ValueError(errors[0])
        r, g, b = args.wb_gain
        output = process_stream(beats, en_wb=args.en_wb, gain_r=r, gain_g=g, gain_b=b,
                                auto_ae_en=args.auto_ae_en, ae_delta=args.ae_delta)
        config = 'spu_wb_gain en_wb={} gain_r={} gain_g={} gain_b={} auto_ae_en={} ae_delta={}'.format(
            args.en_wb, r, g, b, args.auto_ae_en, args.ae_delta)
        axis.write_trace(args.target, output, info, comments=(config,))
        if args.memh:
            axis.write_memh(outputs[1], output)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    print('{} frames, {} RGB565 pixels -> {}'.format(info.frames, len(output), args.target))
    return 0


if __name__ == '__main__':
    sys.exit(main())
