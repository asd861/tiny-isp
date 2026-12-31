"""Generate BLC/DPC demo traces, a synthetic sensor video and RTL vectors."""

from pathlib import Path
import random

from general import axis, bridge, scenes, video_io
from .blc_dpc import process_stream


def _frame(words, width, split=0):
    return [axis.Beat(word, (axis.TUSER_SOF if i == 0 else 0) |
                      (axis.TUSER_LEFT_RAW if i % width < split else 0),
                      int(i % width == width - 1)) for i, word in enumerate(words)]


def _directed_frames():
    rows = [
        [10] * 16,                                      # constant background
        [10] * 4 + [31] + [10] * 6 + [0] + [10] * 4,  # bright and dark spikes
        [4] * 8 + [28] * 8,                           # genuine step
        [31] + [1] * 14 + [31],                       # edges and BLC underflow
    ]
    words = [(v << 11) | ((2 * v) << 5) | v for row in rows for v in row]
    for mode, split in (("normal", 0), ("split", 8)):
        yield mode, _frame(words, 16, split)


def write_vectors(directory):
    """Write one normal and one split frame with the same pixel pattern."""
    root = Path(directory)
    info = axis.StreamInfo(16, 4, 1, "RGB565")
    for mode, src in _directed_frames():
        dst = process_stream(src, info.width, blc_offset=2, dpc_thresh=6)
        for name, beats in (("input", src), ("expected", dst)):
            stem = str(root / (mode + "_" + name))
            axis.write_trace(stem + ".axis", beats, info, annotate=True,
                             comments=("en_blc=1 en_dpc=1 blc_offset=2 dpc_thresh=6",))
            axis.write_memh(stem + ".memh", beats)


def sensor_frames(count=24):
    """A fixed sensor defect map over a moving, deterministic 160x120 scene."""
    rng = random.Random(186)
    # Reserve 24 RGB888 levels of headroom. Adding 24 to each channel
    # introduces exactly (+3,+6,+3) codes when the bridge truncates to RGB565.
    levels = [24 + i * 231 // 255 for i in range(256)]
    faults = [(12, 0, (255, 255, 255))]
    for y in range(1, 120):
        for half in (0, 80):
            intensity = 255 if rng.getrandbits(1) else 0
            faults.append((half + rng.randrange(2, 78), y, (intensity,) * 3))
    frames = []
    for frame in scenes.make_scene("sunset_ball", width=160, height=120, frames=count):
        source = frame.point(levels * 3)
        for x, y, color in faults:
            source.putpixel((x, y), color)
        frames.append(source)
    return frames


def _threshold_frame(threshold):
    """8x8 frame with the closer neighbour on either side of each spike."""
    words = []
    for margin in (-1, 0, 1):
        # The G threshold doubles, but the boundary step is one native G code.
        rb = min(31, max(0, threshold + margin))
        g = max(0, 2 * threshold + margin)
        near = (rb << 11) | (g << 5) | rb
        cold = [0xffff, 0, near, near, near, near, 0, 0xffff]
        words.extend(cold)
        words.extend(0xffff ^ word for word in cold)
    words.extend([0, 0xffff, 0, 0, 0xffff, 0, 0xffff, 0xffff])
    # Red hot, green cold and blue close to one neighbour. Both sums are odd.
    mixed = [0x07e3, 0xf80a, 0x1fc9, 0x1fc9]
    words.extend(mixed + mixed[::-1])
    return _frame(words, 8)


def write_rtl_vectors(directory):
    """Write 19-bit input/expected streams and a 12-bit config per SOF."""
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    inputs, expected, configs = [], [], []

    def add(beats, width, en_blc=1, en_dpc=1, offset=0, threshold=6):
        inputs.extend(beats)
        expected.extend(process_stream(beats, width, en_blc, en_dpc, offset, threshold))
        configs.append((en_blc << 11) | (en_dpc << 10) | (offset << 5) | threshold)

    # The first 128 transfers are the two traces in the hardware spec, A.2.
    for _, src in _directed_frames():
        add(src, 16, offset=2)

    # Minimum-size frames include the red-channel examples and the split seam.
    red = [r << 11 for r in (7, 7, 15, 7, 13, 31, 15, 15, 0, 31, 0, 31, 10, 18, 12, 12)]
    for blc in (0, 1):
        for dpc in (0, 1):
            add(_frame(red, 4), 4, blc, dpc, offset=3)
    for split in (0, 2):
        add(_frame(red, 4, split), 4, offset=2)
    add(_frame([0] * 16, 4), 4, offset=31, threshold=31)
    add(_frame([0xffff] * 16, 4), 4, offset=31, threshold=0)

    # Every native channel value at every offset. Starting at white makes a
    # stale offset on the first pixel of a new frame immediately visible.
    ramp = _frame([((i % 32) << 11) | (i << 5) | (i >> 1) for i in range(63, -1, -1)], 16)
    for code in range(32):
        add(ramp, 16, en_dpc=0, offset=code)
        add(_threshold_frame(code), 8, en_blc=0, offset=31, threshold=code)

    # Motion depends on the clip length. Match the first two frames of the
    # 24-frame demo exactly, including the position of the moving ball.
    for frame in sensor_frames()[:2]:
        beats, info = bridge.frames_to_beats([frame])
        add(beats, info.width, offset=3)

    axis.write_memh(directory / "input.memh", inputs)
    axis.write_memh(directory / "expected.memh", expected)
    with (directory / "config.memh").open("w", encoding="ascii") as fp:
        for value in configs:
            fp.write("{:03X}\n".format(value))
    return len(inputs), len(configs)


if __name__ == "__main__":
    out = Path(__file__).resolve().parents[2] / "out/blc_dpc"
    write_vectors(out / "vectors")
    video_io.save_png_frames(sensor_frames(), str(out / "input/sensor_faults"))
    print("Wrote 16x4 vectors and synthetic sensor frames under", out)
