"""Read a tiny-isp .axis trace and write one motion result per frame in JSON."""

import argparse
import json
import os

from general.axis import read_trace
from .motion_guard import _process_stream


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["run"])
    parser.add_argument("--in", dest="source", required=True, help="RGB565 .axis trace")
    parser.add_argument("--out", required=True, help="JSON report path")
    parser.add_argument("--motion-thresh", type=lambda s: int(s, 0), default=0x10,
                        help="unsigned 8-bit register, decimal or 0x-prefixed (default 0x10)")
    args = parser.parse_args(argv)
    try:
        beats, info = read_trace(args.source)
        if info.fmt.upper() != "RGB565":
            raise ValueError("expected an RGB565 trace")
        results = _process_stream(beats, info.width, info.height, args.motion_thresh)
        if len(results) != info.frames:
            raise ValueError("frame count does not match the trace header")
        report = {
            "width": info.width, "height": info.height,
            "motion_thresh": args.motion_thresh,
            "quadrant_order": ["TL", "TR", "BL", "BR"],
            "frames": [{"frame": n, "signature_q8_4": sig, "motion_hit": hit}
                       for n, (sig, hit) in enumerate(results)],
        }
        if os.path.exists(args.out) and os.path.samefile(args.source, args.out):
            raise ValueError("choose a report path different from the input trace")
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w", encoding="utf-8") as output:
            json.dump(report, output, indent=2)
            output.write("\n")
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
