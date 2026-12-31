"""Replay a post-WB trace and export the 3A Golden result for each frame."""

import argparse
from pathlib import Path

from general import axis
from .stats_3a import analyze_stream
from .timing_vectors import read_snoop
from .vectors import write_results


def _read(args):
    path = args.source
    width, height = args.width, args.height
    if path.suffix.lower() == ".axis":
        if args.snoop:
            raise ValueError("--snoop requires 22-bit .memh input")
        beats, info = axis.read_trace(path)
        if info.fmt.upper() != "RGB565":
            raise ValueError("expected an RGB565 trace after WB")
        if ((width is not None and width != info.width) or
                (height is not None and height != info.height)):
            raise ValueError("dimensions conflict with .axis header")
        if info.frames <= 0 or len(beats) != info.width * info.height * info.frames:
            raise ValueError("invalid frame count or dimensions in .axis header")
        return beats, info.width, info.height
    if path.suffix.lower() != ".memh":
        raise ValueError("expected .axis or .memh input")
    if width is None or height is None:
        raise ValueError(".memh input requires --width and --height")
    axis.check_frame_size(width, height)
    beats = read_snoop(path, width, height) if args.snoop else axis.read_memh(path)
    return beats, width, height


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["run"])
    parser.add_argument("--in", required=True, dest="source", type=Path)
    parser.add_argument("--out", required=True, type=Path, help="per-frame JSON output")
    parser.add_argument("--width", type=int)
    parser.add_argument("--height", type=int)
    parser.add_argument("--snoop", action="store_true", help="decode a 22-bit per-clock .memh")
    parser.add_argument("--ae-target-lo", type=int, default=96)
    parser.add_argument("--ae-target-hi", type=int, default=160)
    parser.add_argument("--prev-ae-delta", type=int, default=0)
    parser.add_argument("--auto-ae-en", type=int, choices=[0, 1], default=1)
    args = parser.parse_args(argv)
    try:
        if args.out.exists() and args.out.samefile(args.source):
            raise ValueError("input and output must be distinct files")
        beats, width, height = _read(args)
        config = dict(width=width, height=height, ae_target_lo=args.ae_target_lo,
                      ae_target_hi=args.ae_target_hi, prev_ae_delta=args.prev_ae_delta,
                      auto_ae_en=args.auto_ae_en)
        results = analyze_stream(beats, **config)
        write_results(args.out, config, results)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    print(f"{len(results)} frames ({width}x{height}) -> {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
