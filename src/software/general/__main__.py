"""CLI entry point for general (video <-> AXI4-Stream Video bridge).

Usage (from src/software):
    python3 -m general encode --input X|--scene NAME --out f.axis
        [--width W --height H --frames N --fit crop|stretch|pad --split-x S --memh m.memh
         --vcd v.vcd --vcd-max-beats M --vcd-stall-prob P --vcd-seed SEED
         --annotate --nibble n.nib --nibble-fmt RGB565|GRAY8 --nibble-lsb-first
         --nibble-gap-prob P]
    python3 -m general decode --in f.axis --out out.gif|out_dir/|out.y4m
        [--sprite s.png --fps 12]
    python3 -m general check --in f.axis
    python3 -m general scenes
"""

import argparse
import os
import sys

from . import axis, bridge, nibble, scenes, video_io


def _cmd_encode(args):
    if args.input and args.scene:
        sys.stderr.write("error: specify only one of --input or --scene\n")
        return 2
    if not args.input and not args.scene:
        sys.stderr.write("error: must specify --input or --scene\n")
        return 2

    if args.scene:
        frames = scenes.make_scene(
            args.scene, width=args.width, height=args.height, frames=args.frames
        )
        source_comment = "source=scene:{}".format(args.scene)
    else:
        frames = video_io.load_video(
            args.input, width=args.width, height=args.height, max_frames=args.frames,
            fit=args.fit,
        )
        source_comment = "source={} fit={}".format(args.input, args.fit)

    beats, info = bridge.frames_to_beats(frames, split_x=args.split_x)
    comments = [source_comment]
    if args.split_x is not None:
        comments.append("split_x={}".format(args.split_x))

    axis.write_trace(args.out, beats, info, comments=comments, annotate=args.annotate)

    if args.memh:
        axis.write_memh(args.memh, beats)
    if args.vcd:
        axis.write_vcd(
            args.vcd,
            beats,
            max_beats=args.vcd_max_beats,
            stall_prob=args.vcd_stall_prob,
            seed=args.vcd_seed,
        )
    if args.nibble:
        timing = nibble.PinTiming(gap_prob=args.nibble_gap_prob)
        nibs = nibble.frames_to_nibbles(
            frames,
            fmt=args.nibble_fmt,
            nibble_lsb_first=args.nibble_lsb_first,
            timing=timing,
        )
        nibble.write_nibble_trace(
            args.nibble,
            nibs,
            comments=[
                "width={} height={} frames={} format={}".format(
                    info.width, info.height, info.frames, args.nibble_fmt
                ),
                "nibble_lsb_first={}".format(1 if args.nibble_lsb_first else 0),
                "timing: " + " ".join(
                    "{}={}".format(k, v) for k, v in sorted(timing.as_dict().items())
                ),
            ],
        )

    print(
        "encoded {}x{}x{} ({} beats) -> {}".format(
            info.width, info.height, info.frames, len(beats), args.out
        )
    )
    return 0


def _cmd_decode(args):
    beats, info = axis.read_trace(args.infile)
    frames = bridge.beats_to_frames(beats, info)

    out_path = args.out
    ext = os.path.splitext(out_path)[1].lower()
    if out_path.endswith(os.sep) or (ext == "" and not os.path.isfile(out_path)):
        video_io.save_png_frames(frames, out_path)
        print("decoded {} frames -> dir {}".format(len(frames), out_path))
    elif ext == ".gif":
        video_io.save_gif(frames, out_path, fps=args.fps)
        print("decoded {} frames -> {}".format(len(frames), out_path))
    elif ext == ".y4m":
        video_io.save_y4m(frames, out_path, fps=args.fps)
        print("decoded {} frames -> {}".format(len(frames), out_path))
    else:
        sys.stderr.write(
            "error: unsupported decode output {!r} (use .gif, .y4m, or a directory)\n".format(
                out_path
            )
        )
        return 2

    if args.sprite:
        video_io.save_sprite(frames, args.sprite)
        print("saved sprite -> {}".format(args.sprite))
    return 0


def _cmd_check(args):
    beats, info = axis.read_trace(args.infile)
    errors = axis.check_video_stream(beats, info.width, info.height)
    if errors:
        for err in errors:
            print("ERROR: {}".format(err))
        print("FAIL: {} error(s) in {}".format(len(errors), args.infile))
        return 1
    print(
        "PASS: {} ({}x{}x{}, {} beats)".format(
            args.infile, info.width, info.height, info.frames, len(beats)
        )
    )
    return 0


def _cmd_scenes(_args):
    for name in scenes.list_scenes():
        print(name)
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="python3 -m general",
        description="Convert between video/images and tiny-isp AXI4-Stream Video traces.",
    )
    sub = parser.add_subparsers(dest="cmd")

    p_enc = sub.add_parser("encode", help="Encode video or synthetic scene to .axis trace")
    p_enc.add_argument("--input", help="Input video/image path (.gif, .y4m, still, or dir)")
    p_enc.add_argument("--scene", help="Built-in scene name")
    p_enc.add_argument("--out", required=True, help="Output .axis trace file")
    p_enc.add_argument("--width", type=int, default=160, help="Frame width (default 160)")
    p_enc.add_argument("--height", type=int, default=120, help="Frame height (default 120)")
    p_enc.add_argument("--frames", type=int, default=24, help="Frame count / max frames (default 24)")
    p_enc.add_argument("--fit", choices=list(video_io.FIT_MODES), default="crop",
                       help="Aspect-ratio handling for --input (default crop)")
    p_enc.add_argument("--split-x", type=int, default=None, help="Set TUSER_LEFT_RAW for x < split_x")
    p_enc.add_argument("--memh", help="Optional Verilog $readmemh output path")
    p_enc.add_argument("--vcd", help="Optional cycle-level VCD output path")
    p_enc.add_argument("--vcd-max-beats", type=int, default=None, help="Limit beats dumped to VCD")
    p_enc.add_argument("--vcd-stall-prob", type=float, default=0.0, help="VCD stall probability [0, 1)")
    p_enc.add_argument("--vcd-seed", type=int, default=1, help="RNG seed for VCD stalls")
    p_enc.add_argument("--annotate", action="store_true", help="Annotate each trace line with f/y/x")
    p_enc.add_argument("--nibble", help="Optional provisional 4-bit pin nibble trace path")
    p_enc.add_argument("--nibble-fmt", choices=list(nibble.FORMATS), default="RGB565",
                       help="Pin pixel format (default RGB565)")
    p_enc.add_argument("--nibble-lsb-first", action="store_true", help="Emit low nibble first")
    p_enc.add_argument("--nibble-gap-prob", type=float, default=0.0,
                       help="Probability of random href-low stall cycles (default 0)")

    p_dec = sub.add_parser("decode", help="Decode .axis trace to GIF, PNG dir, or Y4M")
    p_dec.add_argument("--in", dest="infile", required=True, help="Input .axis trace file")
    p_dec.add_argument("--out", required=True, help="Output .gif, .y4m, or directory path")
    p_dec.add_argument("--sprite", help="Optional lossless vertical sprite PNG path")
    p_dec.add_argument("--fps", type=int, default=12, help="Output GIF/Y4M fps (default 12)")

    p_chk = sub.add_parser("check", help="Validate framing and ranges of an .axis trace")
    p_chk.add_argument("--in", dest="infile", required=True, help="Input .axis trace file")

    sub.add_parser("scenes", help="List built-in synthetic scenes")

    args = parser.parse_args(argv)
    handlers = {
        "encode": _cmd_encode,
        "decode": _cmd_decode,
        "check": _cmd_check,
        "scenes": _cmd_scenes,
    }
    handler = handlers.get(args.cmd)
    if handler is None:
        parser.print_help()
        return 2
    try:
        return handler(args)
    except (ValueError, FileNotFoundError) as exc:
        sys.stderr.write("error: {}\n".format(exc))
        return 2


if __name__ == "__main__":
    sys.exit(main())
