"""Golden model CLI. Raw RGB565 input codes, no implicit transfer-function change."""

import argparse
from pathlib import Path

from PIL import Image
from general import bridge, scenes, video_io
from general.axis import check_frame_size, check_video_stream
from general.rgb565 import to888
from .opu_stream_pack.behavior import Pack
from .opu_sync_ctrl import sync_stream


def decode(parts, width, height, gray=False, lsb=False):
    """Reconstruct a single image in pin order. Check SOF and exact word count."""
    p = 2 if gray else 4
    pixels = []
    word = count = 0
    for value, sof in parts:
        if bool(sof) != (count == 0) or not 0 <= value < 16:
            raise ValueError("unexpected SOF or invalid segment")
        shift = count % p if lsb else p - 1 - count % p
        word |= value << (4 * shift)
        count += 1
        if count % p == 0:
            pixels.append((word,) * 3 if gray else to888(word))
            word = 0
    if count != width * height * p:
        raise ValueError("frame length mismatch")
    image = Image.new("RGB", (width, height))
    image.putdata(pixels)
    return image


def serialize(beats, gray, lsb):
    pack = Pack(gray, lsb)
    for b in beats:
        while not pack.ready:
            yield pack.step(None)[1]
        yield pack.step(b)[1]
    for _ in range(2 if gray else 4):
        yield pack.step(None)[1]


def render(name, image, *, split=0, mode=0, gain=1, coring=0, gray=False, lsb=False):
    """Render one independent frame with the selected module."""
    width, height = image.size
    data, info = bridge.frames_to_beats([image], split_x=split)
    if name == "spu_sharpen_fx":
        from .spu_sharpen_fx import process_stream
        output = process_stream(data, width, fx_mode=mode, sharp_k=gain, sharp_coring=coring)
        if check_video_stream(output, width, height):
            raise ValueError("invalid sharpened frame")
        return bridge.beats_to_frames(output, info)[0]
    if name == "opu_test_pat":
        from .opu_test_pat import generate_color_bars
        data = generate_color_bars(width, height, gray=gray)
    nibbles = serialize(data, gray, lsb)
    if name == "opu_sync_ctrl":
        pins = sync_stream(nibbles, height)
        if sum(p.opu_frame_done for p in pins) != 1 or not pins[-1].opu_frame_done:
            raise ValueError("frame completion out of phase")
        parts = ((p.pix_out, p.out_sof) for p in pins if p.out_valid)
    else:
        parts = ((n.data, n.sof) for n in nibbles if n is not None)
    return decode(parts, width, height, gray, lsb)


def main(name, renderer=render):
    cli = argparse.ArgumentParser(description=__doc__)
    has_input = name != "opu_test_pat"
    if has_input:
        cli.add_argument("--input", help="image, GIF, Y4M, video or PNG directory")
        cli.add_argument("--scene", choices=scenes.list_scenes(), default="night_street")
    cli.add_argument("--out", type=Path, default=Path("out") / name)
    for flag, default in (("width", 160), ("height", 120), ("frames", 4)):
        cli.add_argument("--" + flag, type=int, default=default)
    if name == "spu_sharpen_fx" or renderer is not render:
        for flag, default in (("mode", 0), ("gain", 1), ("coring", 0)):
            cli.add_argument("--" + flag, type=int, choices=range(4), default=default)
        cli.add_argument("--split", type=int, default=0)
    if name != "spu_sharpen_fx":
        cli.add_argument("--gray", action="store_true")
        cli.add_argument("--lsb", action="store_true")
    if renderer is not render:
        cli.add_argument("--gamma", type=int, choices=range(4), default=1)
        cli.add_argument("--test", action="store_true")
    args = vars(cli.parse_args())
    dst = args.pop("out")
    width, height, count = [args.pop(k) for k in ("width", "height", "frames")]
    check_frame_size(width, height)
    if count <= 0 or not 0 <= args.get("split", 0) <= width:
        cli.error("frames must be positive and split must be within the row")
    source, scene = args.pop("input", None), args.pop("scene", None)
    if not has_input or args.get("test"):
        frames = [Image.new("RGB", (width, height))] * count
        has_input = False
    elif source:
        frames = video_io.load_video(source, width, height, count)
    else:
        frames = scenes.make_scene(scene, width, height, count)
    outputs = [renderer(name, img, **args) for img in frames]
    dst.mkdir(parents=True, exist_ok=True)
    for label, images in ([("input", frames)] if has_input else []) + [("output", outputs)]:
        images[0].save(dst / (label + ".png"))
        video_io.save_gif(images, str(dst / (label + ".gif")))
        video_io.save_y4m(images, str(dst / (label + ".y4m")))
    print(name, len(outputs), "frames", width, height, dst.resolve())
