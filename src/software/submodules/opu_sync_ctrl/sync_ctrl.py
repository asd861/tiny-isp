"""Batch reference for opu_sync_ctrl, independent of the step implementation."""

from general.axis import check_frame_size
from .behavior import Pins


def sync_stream(nibbles, height=120):
    """Return sampled pins with one initial idle sample and the final register drained.

    Each input is Nibble(data, sof, eol) or None for a gap. The input includes
    all clock cycles in a single uninterrupted run, without reset or isolation.
    """
    check_frame_size(4, height)
    remaining = 0
    result = [Pins()]
    for part in nibbles:
        if part is None:
            result.append(Pins())
            continue
        if (not isinstance(part.data, int) or not 0 <= part.data <= 15
                or part.sof not in (0, 1) or part.eol not in (0, 1)):
            raise ValueError("invalid 4-bit segment or flag")
        if part.sof:
            remaining = height
        if not remaining:
            result.append(Pins())
            continue
        remaining -= int(part.eol)
        result.append(Pins(part.data, True, bool(part.sof), 15, remaining == 0))
    return result
