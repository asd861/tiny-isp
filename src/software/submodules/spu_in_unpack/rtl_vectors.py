"""Generate Stage 0 pin samples, OTU words and expected transfers for Icarus."""

from dataclasses import dataclass
from pathlib import Path

from general import axis, nibble, scenes
from submodules.spu_blc_dpc import process_stream as blc
from .in_unpack import process_stream
from .vectors import write_vectors


@dataclass(frozen=True)
class Replay:
    name: str
    samples: int
    pixels: int
    width: int
    height: int
    otu: int
    gray: int
    lsb: int
    hpol: int
    vpol: int
    split: int
    code: int


def _export(root, name, source, width, height, *, otu=0, gray=0, lsb=0,
            hpol=0, vpol=0, split=1, code=1):
    # Stream large traces to disk as Golden reads them. No 4M tuple pin buffer.
    count = 0

    def capture(file):
        nonlocal count
        for sample in source:
            data, a, b = sample
            if otu:
                file.write(f"{b << 18 | a << 16 | data:05X}\n")
            else:
                file.write(f"{data << 2 | a << 1 | b:02X}\n")
            count += 1
            yield sample

    with (root / (name + "_in.memh")).open("w", encoding="ascii", newline="\n") as f:
        stream = capture(f)
        beats = process_stream(None if otu else stream, width, height, gray, lsb,
                               split, code, ov_mode=otu, otu_beats=stream if otu else None,
                               href_pol=hpol, vsync_pol=vpol)
    axis.write_memh(root / (name + "_out.memh"), beats)
    return Replay(name, count, len(beats), width, height, otu, gray, lsb,
                  hpol, vpol, split, code)


def _pins(values, gray, lsb, hpol, vpol):
    yield 0, hpol, 1 - vpol
    shifts = range(0, 8 if gray else 16, 4)
    if not lsb:
        shifts = shifts[::-1]
    for value in values:
        for shift in shifts:
            yield (value >> shift) & 15, 1 - hpol, vpol


def _otu(values, width):
    # Deliberately supply a stale LEFT_RAW flag, including outside the split.
    for i, value in enumerate(values):
        yield axis.Beat(value, 2 | int(i == 0), int(i % width == width - 1))


def write_extended_vectors(directory):
    """Cross direct format, order and both polarities. Then sweep all OTU seams."""
    root = Path(directory)
    root.mkdir(parents=True, exist_ok=True)
    for mask in range(16):
        gray, lsb, hp, vp = ((mask >> k) & 1 for k in (3, 2, 1, 0))
        size = 16 if gray else 256
        pins = _pins(range(size * size), gray, lsb, hp, vp)
        yield _export(root, f"pins_{mask:04b}", pins, size, size, gray=gray,
                      lsb=lsb, hpol=hp, vpol=vp, code=size // 4)

    # At width 512 every legal boundary (0..510, step 2) is visible.
    # Each group of 32 frames visits every 16-bit color exactly once.
    def words(expected):
        for code in range(256):
            first = (code % 32) * 2048
            frame = _otu(range(first, first + 2048), 512)
            if expected:
                frame = process_stream(None, 512, 4, 0, 0, 1, code, ov_mode=1, otu_beats=frame)
            yield from frame

    axis.write_memh(root / "otu_splits_in.memh", words(False))
    axis.write_memh(root / "otu_splits_out.memh", words(True))
    yield Replay("otu_splits", 524288, 524288, 512, 4, 1, 0, 0, 0, 0, 1, 0)


def write_rtl_vectors(directory):
    """Yield replay descriptions. Each file pair includes every pin or OTU sample."""
    root = Path(directory)
    write_vectors(root)
    rgb = axis.read_memh(root / "rgb565_expected.memh")
    axis.write_memh(root / "blc_expected.memh", blc(rgb, 4, blc_offset=3, dpc_thresh=6))
    for gray, fmt in enumerate(("rgb565", "gray8")):
        for low, order in enumerate(("msb", "lsb")):
            name = fmt + "_" + order
            pins = nibble.read_nibble_trace(root / (name + ".nib"))
            yield _export(root, name, pins, 4, 4, gray=gray, lsb=low)
    yield _export(root, "otu_table", axis.read_memh(root / "otu_input.memh"), 4, 4, otu=1)
    # A zero boundary must clear LEFT_RAW even when the source was tagged.
    # Camera format and direct pin options must not reinterpret an OTU word.
    yield _export(root, "otu_zero", rgb, 4, 4, otu=1, gray=1, lsb=1, hpol=1, vpol=1, code=0)
    yield _export(root, "direct_zero", nibble.read_nibble_trace(root / "rgb565_msb.nib"),
                  4, 4, code=0)

    # Exhaust all input values in each order, and cover all four pin polarities.
    for gray, size in ((0, 256), (1, 16)):
        for low in (0, 1):
            pins = _pins(range(size * size), gray, low, low, gray)
            name = ("gray" if gray else "rgb") + "_all_" + ("lsb" if low else "msb")
            yield _export(root, name, pins, size, size, gray=gray, lsb=low,
                          hpol=low, vpol=gray, code=size // 2)

    # Same two saved frames and pin timing as the interactive sunset_ball demo.
    frames = scenes.make_scene("sunset_ball", frames=24)[:2]
    for gray, fmt in enumerate(("RGB565", "GRAY8")):
        pins = nibble.frames_to_nibbles(frames, fmt=fmt,
                                        timing=nibble.PinTiming(gap_prob=0.03, seed=7))
        yield _export(root, "video_" + fmt.lower(), pins, 160, 120,
                      gray=gray, split=0, code=40)
    video = axis.read_memh(root / "video_rgb565_out.memh")
    yield _export(root, "video_otu", video, 160, 120, otu=1, code=40)

    # Alternating extrema and near-extrema. Exercise long rows, tall frames
    # and both 10-bit counters at their legal maximum on all three paths.
    for width, height, code in ((4, 1020, 254), (1020, 4, 254), (1020, 1020, 255)):
        for mode in ("rgb", "gray", "otu"):
            gray, otu = int(mode == "gray"), int(mode == "otu")
            high = 255 if gray else 65535
            pattern = (0, 1, high - 1, high)
            values = (pattern[i % 4] for i in range(width * height))
            source = _otu(values, width) if otu else _pins(values, gray, 0, 0, 0)
            yield _export(root, f"{mode}_{width}x{height}", source, width, height,
                          gray=gray, otu=otu, code=code)
