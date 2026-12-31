"""Small, readable Stage 0 pin and OTU examples for future RTL comparison."""

from pathlib import Path

from PIL import Image

from general import axis, nibble
from .in_unpack import process_stream


def write_vectors(directory):
    """Both nibble orders must reconstruct the same split-tagged 4x4 frame."""
    root = Path(directory)
    info = axis.StreamInfo(4, 4, 1, "RGB565")
    words = [0xabcd, 0, 0xffff, 0x1234,
             0xf800, 0x07e0, 0x001f, 0x0020,
             0x3800, 0x3800, 0x7800, 0x3800,
             0x6800, 0xf800, 0x7800, 0x7800]
    otu = [axis.Beat(word, int(i == 0), int(i % 4 == 3)) for i, word in enumerate(words)]
    axis.write_trace(root / "otu_input.axis", otu, info, annotate=True)
    axis.write_memh(root / "otu_input.memh", otu)
    # On a monochrome source the integer luma equals the input byte.
    mono = Image.new("L", (4, 4))
    mono.putdata([0xab, 0, 255, 0x12, 1, 3, 4, 7, 8, 15, 16, 31, 127, 128, 253, 254])
    split = dict(split_demo_en=1, split_x=1)
    timing = nibble.PinTiming(gap_prob=0.1, seed=7)
    for fmt in ("RGB565", "GRAY8"):
        gray = int(fmt == "GRAY8")
        expected = None
        for low, suffix in enumerate(("msb", "lsb")):
            config = dict(fmt=fmt, nibble_lsb_first=low, timing=timing)
            pins = (nibble.frames_to_nibbles([mono], **config) if gray else
                    nibble.beats_to_nibbles(otu, 4, 4, **config))
            path = root / (fmt.lower() + "_" + suffix + ".nib")
            nibble.write_nibble_trace(path, pins, comments=(
                "width=4 height=4 frames=1 format=" + fmt,
                "nibble_lsb_first={} href_pol=0 vsync_pol=0".format(low)))
            beats = process_stream(pins, 4, 4, fmt_gray8=gray, nibble_lsb_first=low, **split)
            if expected is not None and beats != expected:
                raise ValueError("Bit order changed the decoded frame")
            expected = beats
        if not gray and process_stream(None, 4, 4, ov_mode=1, otu_beats=otu, **split) != expected:
            raise ValueError("OTU and direct RGB565 paths disagree")
        stem = fmt.lower() + "_expected"
        axis.write_trace(root / (stem + ".axis"), expected, info, annotate=True,
                         comments=("split_demo_en=1 split_x=1",))
        axis.write_memh(root / (stem + ".memh"), expected)


if __name__ == "__main__":
    directory = Path(__file__).resolve().parents[2] / "out/unpack/vectors"
    write_vectors(directory)
    print("Wrote 4x4 direct and OTU examples to", directory)
