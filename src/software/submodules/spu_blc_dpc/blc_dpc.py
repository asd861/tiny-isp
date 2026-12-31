"""Bit-exact RGB565 black-level and horizontal dead-pixel correction."""

from general.axis import Beat, TUSER_LEFT_RAW, TUSER_SOF
from general.rgb565 import unpack565


def _check_range(name, value, high):
    if not isinstance(value, int) or not 0 <= value <= high:
        raise ValueError('{} must be an integer in 0..{}, got {!r}'.format(name, high, value))


def _subtract_black(rgb, offset):
    r, g, b = rgb
    # Clamp the signed difference before returning to unsigned 5/6/5 bits.
    return max(0, r - offset), max(0, g - 2 * offset), max(0, b - offset)


def _repair(left, center, right, threshold):
    # Keep the full sums (6 bits on R/B, 7 on G). Equality is not a spike.
    hot = center > left + threshold and center > right + threshold
    dead = center + threshold < left and center + threshold < right
    return (left + right) >> 1 if hot or dead else center


def _pack(rgb, user, last):
    # Channels are already in their native bit widths, not RGB888.
    r, g, b = rgb
    return Beat((r << 11) | (g << 5) | b, user, last)


def process_stream(beats, width, en_blc=1, en_dpc=1, blc_offset=0, dpc_thresh=6):
    """Process accepted transfers with a fixed configuration, returning a new list.

    Parameters:
      beats: ordered list of general.axis.Beat (frame-major, row-major)
      width: frame width in pixels (used for col==0 and EOL edge protection)
      en_blc: shadow ISP_EN[0] (@0x06), 1 enables BLC subtraction
      en_dpc: shadow ISP_EN[1] (@0x06), 1 enables 1x3 spike replacement
      blc_offset: shadow BLC_OFFSET[4:0] (@0x08), 0..31 (G subtracts 2*blc)
      dpc_thresh: shadow DPC_THRESH[4:0] (@0x09), 0..31 (G uses 2*dpc_thresh)

    Complete rows are required. A LEFT_RAW pixel bypasses both operations
    and remains a raw neighbor in the window. Call once per configuration.
    """
    if not isinstance(width, int) or width <= 0:
        raise ValueError('width must be a positive integer')
    _check_range('en_blc', en_blc, 1)
    _check_range('en_dpc', en_dpc, 1)
    _check_range('blc_offset', blc_offset, 31)
    _check_range('dpc_thresh', dpc_thresh, 31)

    output = []
    col = 0
    left = center = None
    center_user = 0
    for data, user, last in beats:
        _check_range('tdata', data, 0xFFFF)
        _check_range('tuser', user, 3)
        _check_range('tlast', last, 1)
        if last != (col == width - 1):
            raise ValueError('TLAST mismatch at column {} for width {}'.format(col, width))
        if col and user & TUSER_SOF:
            raise ValueError('SOF inside a row at column {}'.format(col))

        right = unpack565(data)
        if en_blc and not (user & TUSER_LEFT_RAW):
            right = _subtract_black(right, blc_offset)

        # The incoming pixel provides the right neighbor of the pending pixel.
        # A pending center cannot be EOL, since EOL is flushed immediately.
        if center is not None:
            result = center
            if en_dpc and left is not None and not (center_user & TUSER_LEFT_RAW):
                result = (
                    _repair(left[0], center[0], right[0], dpc_thresh),
                    _repair(left[1], center[1], right[1], 2 * dpc_thresh),
                    _repair(left[2], center[2], right[2], dpc_thresh),
                )
            output.append(_pack(result, center_user, 0))

        if last:
            output.append(_pack(right, user, last))
            col = 0
            left = center = None
        else:
            # Only post-BLC samples enter the window. Never feed DPC back.
            left, center, center_user = center, right, user
            col += 1

    if col:
        raise ValueError('Incomplete final row: {} of {} pixels'.format(col, width))
    return output
