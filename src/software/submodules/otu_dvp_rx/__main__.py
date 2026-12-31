"""Decode a project .nib trace through the OTU camera model."""

import argparse
import os

from general import axis, nibble
from .dvp_rx import _decode, _pins_to_dvp


# The shared .nib reader intentionally returns only N H V tuples. The OTU
# CLI also needs the leading metadata emitted by general encode and the UIs.
def _configure_trace(args):
    fields = {
        "width": ("width", 160), "height": ("height", 120),
        "format": ("fmt", "RGB565"), "nibble_lsb_first": ("lsb_first", 0),
        "pclk_pol": ("pclk_pol", 0), "href_pol": ("href_pol", 0),
        "vsync_pol": ("vsync_pol", 0),
    }
    header = {}
    with open(args.source, encoding="utf-8") as trace:
        for line in trace:
            line = line.strip()
            if not line:
                continue
            if not line.startswith("#"):
                break
            for token in line[1:].split():
                key, sep, value = token.partition("=")
                if not sep or (key not in fields and key != "frames"):
                    continue
                if key == "format":
                    value = value.upper()
                    if value not in nibble.FORMATS:
                        raise ValueError("unknown .nib format " + value)
                else:
                    value = int(value)
                if key in header and header[key] != value:
                    raise ValueError("conflicting .nib header values for " + key)
                header[key] = value

    for key, (attr, default) in fields.items():
        explicit = getattr(args, attr)
        if key in header and explicit is not None and explicit != header[key]:
            raise ValueError("CLI conflicts with .nib header {}={}".format(key, header[key]))
        if explicit is None:
            setattr(args, attr, header.get(key, default))
    return header.get("frames")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["run"])
    parser.add_argument("--in", dest="source", required=True, help="N H V trace (.nib)")
    parser.add_argument("--out", required=True, help="RGB565 trace (.axis)")
    parser.add_argument("--width", type=int)
    parser.add_argument("--height", type=int)
    parser.add_argument("--fmt", type=str.upper, choices=nibble.FORMATS)
    order = parser.add_mutually_exclusive_group()
    order.add_argument("--lsb-first", dest="lsb_first", action="store_true")
    order.add_argument("--msb-first", dest="lsb_first", action="store_false")
    parser.set_defaults(lsb_first=None)
    parser.add_argument("--pclk-en", type=int, choices=[0, 1], default=1)
    parser.add_argument("--pclk-pol", type=int, choices=[0, 1])
    parser.add_argument("--href-pol", type=int, choices=[0, 1])
    parser.add_argument("--vsync-pol", type=int, choices=[0, 1])
    args = parser.parse_args(argv)
    if os.path.exists(args.out) and os.path.samefile(args.source, args.out):
        parser.error("input and output paths must be distinct")
    try:
        expected_frames = _configure_trace(args)
        pins = nibble.read_nibble_trace(args.source)
        if args.pclk_en:
            samples = _pins_to_dvp(pins, args.pclk_pol)
        else:
            samples = ((n, h, v, 0) for n, h, v in pins)
        beats = _decode(
            samples, args.width, args.height, args.fmt == "GRAY8", args.lsb_first,
            pclk_en=args.pclk_en, pclk_pol=args.pclk_pol, href_pol=args.href_pol,
            vsync_pol=args.vsync_pol)
        count = len(beats) // (args.width * args.height)
        if expected_frames is not None and count != expected_frames:
            raise ValueError("frame count does not match the .nib header")
        info = axis.StreamInfo(args.width, args.height, count, "RGB565")
        axis.write_trace(args.out, beats, info)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    print("otu_dvp_rx: {} frames, {} RGB565 beats".format(count, len(beats)))


if __name__ == "__main__":
    main()
