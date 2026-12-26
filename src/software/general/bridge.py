"""Conversions between PIL RGB Image sequences and AXI4-Stream Video beats."""

from PIL import Image

from .axis import Beat, StreamInfo, TUSER_LEFT_RAW, TUSER_SOF, check_frame_size
from .rgb565 import get_to888_lut


def _check_frames(frames):
    if not frames:
        raise ValueError("frames must be a non-empty list of PIL RGB Images")
    width, height = frames[0].size
    if width <= 0 or height <= 0:
        raise ValueError("invalid frame dimensions: {}x{}".format(width, height))
    rgb_frames = []
    for idx, frame in enumerate(frames):
        if frame.size != (width, height):
            raise ValueError(
                "frame {} size {} does not match frame 0 size {}".format(
                    idx, frame.size, (width, height)
                )
            )
        if frame.mode != "RGB":
            frame = frame.convert("RGB")
        rgb_frames.append(frame)
    return rgb_frames, width, height


def frames_to_beats(frames, split_x=None):
    """Convert a list of same-size PIL RGB Images to (beats, StreamInfo).

    Beat order is frame-major, row-major, left-to-right.
    Pixel (y=0, x=0) of every frame has TUSER_SOF set.
    Pixels with x < split_x have TUSER_LEFT_RAW set. This is a convenience for
    testing individual ISP stages; in the chip, spu_in_unpack sets TUSER_LEFT_RAW
    from the SPLIT_X register and the 4-bit pins never carry it.
    Pixels with x == width - 1 have TLAST set.
    Frame size must be legal for the chip (see axis.check_frame_size).
    """
    rgb_frames, width, height = _check_frames(frames)
    check_frame_size(width, height)
    num_frames = len(rgb_frames)

    if split_x is not None:
        split_val = int(split_x)
        row_raw = [TUSER_LEFT_RAW if x < split_val else 0 for x in range(width)]
    else:
        row_raw = [0] * width

    tuser_frame = row_raw * height
    tuser_frame[0] |= TUSER_SOF

    row_last = [0] * (width - 1) + [1]
    tlast_frame = row_last * height

    beats = []
    extend = beats.extend
    beat_ctor = Beat

    for frame in rgb_frames:
        pixels = frame.getdata()
        extend(
            beat_ctor(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3), u, l)
            for (r, g, b), u, l in zip(pixels, tuser_frame, tlast_frame)
        )

    info = StreamInfo(width, height, num_frames, "RGB565")
    return beats, info


def beats_to_frames(beats, info):
    """Convert an AXI4-Stream Video beat list back to PIL RGB Images.

    RGB565 values are expanded to RGB888 by MSB bit replication.
    """
    width = int(info.width)
    height = int(info.height)
    if width <= 0 or height <= 0:
        raise ValueError("invalid stream dimensions: {}x{}".format(width, height))

    frame_size = width * height
    total = len(beats)
    if total == 0:
        raise ValueError("cannot decode empty beat list")
    if total % frame_size != 0:
        raise ValueError(
            "beat count {} is not a multiple of frame size {} ({}x{})".format(
                total, frame_size, width, height
            )
        )

    lut = get_to888_lut()
    num_frames = total // frame_size
    frames = []
    for f in range(num_frames):
        start = f * frame_size
        end = start + frame_size
        img = Image.new("RGB", (width, height))
        img.putdata([lut[b.tdata & 0xFFFF] for b in beats[start:end]])
        frames.append(img)
    return frames


def quantize_frames(frames):
    """Pass frames through RGB888 -> RGB565 -> bit-replicated RGB888.

    Used as the reference image sequence for lossless bridge round-trip checks.
    """
    rgb_frames, width, height = _check_frames(frames)
    lut = get_to888_lut()
    out = []
    for frame in rgb_frames:
        img = Image.new("RGB", (width, height))
        img.putdata(
            [
                lut[((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)]
                for (r, g, b) in frame.getdata()
            ]
        )
        out.append(img)
    return out
