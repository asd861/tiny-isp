"""Run the BLC/DPC Golden on a saved AXI4-Stream trace from src/software/."""

import argparse
import os
import sys

from general import axis
from .blc_dpc import process_stream


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command')
    commands.required = True
    run = commands.add_parser('run', help='Correct black levels and pixel spikes in an RGB565 trace')
    run.add_argument('--in', dest='source', required=True)
    run.add_argument('--out', dest='target', required=True)
    run.add_argument('--en-blc', type=int, choices=(0, 1), default=1)
    run.add_argument('--en-dpc', type=int, choices=(0, 1), default=1)
    run.add_argument('--blc-offset', type=int, choices=range(32), metavar='0..31', default=0,
                     help='Black-level offset for R/B, doubled for G (default: 0)')
    run.add_argument('--dpc-thresh', type=int, choices=range(32), metavar='0..31', default=6,
                     help='Strict spike threshold for R/B, doubled for G (default: 6)')
    run.add_argument('--memh', action='store_true', help='Write a sibling .memh for RTL')
    args = parser.parse_args(argv)

    outputs = [args.target]
    if args.memh:
        if not args.target.lower().endswith('.axis'):
            parser.error('--memh requires an .axis output path')
        outputs.append(os.path.splitext(args.target)[0] + '.memh')
    try:
        for path in outputs:
            if os.path.exists(path) and os.path.samefile(args.source, path):
                parser.error('Choose separate output files to preserve the input trace')
        beats, info = axis.read_trace(args.source)
        axis.check_frame_size(info.width, info.height)
        if info.fmt != 'RGB565' or info.frames < 1 or len(beats) != info.width * info.height * info.frames:
            raise ValueError('Expected nonempty RGB565 data matching the trace dimensions')
        errors = axis.check_video_stream(beats, info.width, info.height)
        if errors:
            raise ValueError(errors[0])
        output = process_stream(beats, info.width, en_blc=args.en_blc, en_dpc=args.en_dpc,
                                blc_offset=args.blc_offset, dpc_thresh=args.dpc_thresh)
        config = 'spu_blc_dpc en_blc={} en_dpc={} blc_offset={} dpc_thresh={}'.format(
            args.en_blc, args.en_dpc, args.blc_offset, args.dpc_thresh)
        axis.write_trace(args.target, output, info, comments=(config,))
        if args.memh:
            axis.write_memh(outputs[1], output)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    print('{} frames, {} RGB565 pixels -> {}'.format(info.frames, len(output), args.target))
    return 0


if __name__ == '__main__':
    sys.exit(main())
