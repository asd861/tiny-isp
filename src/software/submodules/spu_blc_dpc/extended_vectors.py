"""Additional coverage for independently exhaustive DPC channels and combined BLC+DPC."""

from pathlib import Path

from general import axis
from .blc_dpc import _repair, process_stream
from .vectors import _frame


def write_channel(path, bits):
    """Threshold code, left, right, center in ascending order. One byte per result."""
    if bits not in (5, 6):
        raise ValueError("Channel width must be 5 or 6 bits")
    levels = range(1 << bits)
    with Path(path).open("wb") as stream:
        for code in range(32):
            t = code if bits == 5 else 2 * code
            for left in levels:
                for right in levels:
                    stream.write(bytes(_repair(left, center, right, t) for center in levels))


def combined_frame(offset, threshold, split):
    """Probe the threshold in column 4 and test the BLC clamp in row 6."""
    def level(base, step):
        # Construct values in the native domain. Green has a one-code
        # boundary step even though its offset and threshold are doubled.
        rb = min(31, max(0, base + step))
        g = min(63, max(0, 2 * base + step))
        return (rb << 11) | (g << 5) | rb

    words = []
    for margin in (-1, 0, 1):
        near = level(offset + threshold, margin)
        # x=4 is the candidate, x=3 and x=5 are its neighbors. The
        # surrounding spikes catch feedback of a repaired left neighbor.
        words.extend([0xffff, 0, 0xffff, 0, near, 0, 0xffff, 0])
        words.extend([0, 0xffff, 0, near, 0, near, 0, 0xffff])
    below, at, above = (level(offset, v) for v in (-1, 0, 1))
    words.extend([at, above, 0xffff, below, at, above, 0, 0xffff])
    words.extend([0, 0xf81f, 0x07e0, 0xffff, 0, above, 0xffff, below])
    return _frame(words, 8, split)


def write_combined(directory):
    """For every configuration send an 8x8 whole frame and an 8x8 split frame."""
    root = Path(directory)
    root.mkdir(parents=True, exist_ok=True)
    inputs, outputs, configs = [], [], []
    for split in (0, 2):
        for offset in range(32):
            for threshold in range(32):
                frame = combined_frame(offset, threshold, split)
                inputs.extend(frame)
                outputs.extend(process_stream(frame, 8, 1, 1, offset, threshold))
                configs.append(0xc00 | (offset << 5) | threshold)
    axis.write_memh(root / "input.memh", inputs)
    axis.write_memh(root / "expected.memh", outputs)
    with (root / "config.memh").open("w", encoding="ascii") as stream:
        stream.writelines("{:03X}\n".format(cfg) for cfg in configs)
    return len(inputs), len(configs)
