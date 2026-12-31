"""Transaction-level OTU motion guard. Sampled quadrant means in Q8.4."""

from itertools import islice

from general import axis
from general.rgb565 import to888


def _check_threshold(value):
    if type(value) is not int or not 0 <= value <= 0xFF:
        raise ValueError("motion_thresh must be an unsigned 8-bit integer")


def _check_signature(values):
    if (not isinstance(values, (tuple, list)) or len(values) != 4 or
            any(type(v) is not int or not 0 <= v <= 0xFFF for v in values)):
        raise ValueError("expected four unsigned 12-bit signature values")


def _positions(d):
    """Local positions on one quadrant axis, with d = frame length >> 2."""
    if d <= 2:
        return tuple(range(d << 1))
    if d == 3:
        return (0, 2, 3, 5)
    twice = d << 1
    four = d << 2
    first = (d >> 3, (twice + d) >> 3, (four + d) >> 3,
             (four + twice + d) >> 3)
    return first + tuple(twice - 1 - p for p in reversed(first))


def _sample_grid(width, height):
    """Return the sorted x and y offsets within each quadrant."""
    axis.check_frame_size(width, height)
    return _positions(width >> 2), _positions(height >> 2)


def _luma(word):
    """Expand RGB565 and evaluate BT.601 weights using fixed shifts and adds."""
    r, g, b = to888(word)
    red = (r << 6) + (r << 3) + (r << 2) + r
    green = (g << 7) + (g << 4) + (g << 2) + (g << 1)
    blue = (b << 4) + (b << 3) + (b << 2) + b
    return (red + green + blue) >> 8


def _signature(frame, width, height):
    errors = axis.check_video_stream(frame, width, height)
    if errors:
        raise ValueError(errors[0])
    # Check framing on every transfer, even those outside the sample grid.
    if any(beat.tuser & axis.TUSER_LEFT_RAW for beat in frame):
        raise ValueError("OTU input requires TUSER[1] = 0")

    half_w, half_h = width >> 1, height >> 1
    xs, ys = _sample_grid(width, height)
    rows = set(ys)
    sums = [0, 0, 0, 0]
    start = 0
    for y in range(height):
        bottom = y >= half_h
        if (y - half_h if bottom else y) in rows:
            q = 2 if bottom else 0
            for x in xs:
                sums[q] += _luma(frame[start + x].tdata)
                sums[q + 1] += _luma(frame[start + half_w + x].tdata)
        start += width

    # N is 4, 8, 16, 32 or 64. Shift the exact 14-bit sum only once.
    log_n = (len(xs).bit_length() - 1) + (len(ys).bit_length() - 1)
    shift = log_n - 4
    return tuple(s >> shift if shift >= 0 else s << -shift for s in sums)


def compute_quadrant_signature(beats, width, height):
    """Return sampled TL, TR, BL, BR unsigned 8.4 codes for one complete frame."""
    axis.check_frame_size(width, height)
    size = width * height
    frame = list(islice(beats, size + 1))
    if len(frame) != size:
        raise ValueError("expected exactly one frame of {} beats".format(size))
    return _signature(frame, width, height)


def detect_motion(prev_sig, cur_sig, motion_thresh=0x10):
    """Compare unsigned 8.4 codes. None denotes a missing reference after reset."""
    _check_threshold(motion_thresh)
    _check_signature(cur_sig)
    if prev_sig is None:
        return False
    _check_signature(prev_sig)
    limit = motion_thresh << 2
    return any(abs(cur - prev) >= limit for prev, cur in zip(prev_sig, cur_sig))


def _process_stream(beats, width, height, motion_thresh=0x10):
    """Consume one reset interval of handshaken beats, returning (signature, hit) per frame."""
    axis.check_frame_size(width, height)
    _check_threshold(motion_thresh)
    stream = iter(beats)
    size = width * height
    results = []
    prev = None
    while True:
        frame = list(islice(stream, size))
        if not frame:
            break
        if len(frame) != size:
            raise ValueError("incomplete frame {}: {} of {} beats".format(
                len(results), len(frame), size))
        cur = _signature(frame, width, height)
        results.append((cur, detect_motion(prev, cur, motion_thresh)))
        prev = cur
    if not results:
        raise ValueError("expected at least one complete frame")
    return results
