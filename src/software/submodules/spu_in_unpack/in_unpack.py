"""SPU Stage 0. Direct 4-bit pins or accepted OTU beats to tagged RGB565."""

from general.axis import Beat, TUSER_LEFT_RAW, TUSER_SOF, check_frame_size
from general.rgb565 import gray8_to565


def _check_uint(name, value, high):
    if not isinstance(value, int) or not 0 <= value <= high:
        raise ValueError("{} must be an integer in 0..{}, got {!r}".format(name, high, value))


def _direct_pixels(pins, frame_size, gray, lsb_first, href_pol, vsync_pol):
    """One input tuple per clock. Yield a word only on its last valid nibble."""
    per_pixel = 2 if gray else 4
    frame = -1
    count = phase = word = 0
    prev_vsync = False
    for clk, sample in enumerate(pins):
        try:
            nibble, href, vsync = sample
        except (TypeError, ValueError):
            raise ValueError("clock {}: expected (nibble, href, vsync)".format(clk)) from None
        # Check the external widths before shifting. Masking would hide e.g. 0x10.
        _check_uint("nibble", nibble, 15)
        _check_uint("href", href, 1)
        _check_uint("vsync", vsync, 1)
        h_active = href ^ href_pol
        v_active = vsync ^ vsync_pol
        if v_active and not prev_vsync:
            if frame >= 0 and (count != frame_size or phase):
                raise ValueError("clock {}: VSYNC interrupted frame {} after {} pixels "
                                 "and {} nibbles".format(clk, frame, count, phase))
            frame += 1
            count = 0
        prev_vsync = v_active
        if not h_active:
            continue  # A gap can occur even in the middle of one pixel.
        if v_active:
            raise ValueError("clock {}: HREF active during VSYNC".format(clk))
        if frame < 0:
            raise ValueError("clock {}: data before first VSYNC".format(clk))
        if count == frame_size:
            raise ValueError("clock {}: extra nibble after frame {}".format(clk, frame))

        # Each phase fills a distinct 4-bit field, from bit 0 or the top end.
        slot = phase if lsb_first else per_pixel - 1 - phase
        word |= nibble << (4 * slot)
        phase += 1
        if phase == per_pixel:
            yield gray8_to565(word) if gray else word
            count += 1
            word = phase = 0

    if frame < 0:
        raise ValueError("no VSYNC in direct video stream")
    if count != frame_size or phase:
        raise ValueError("incomplete frame {}: {} of {} pixels, {} stray nibbles".format(
            frame, count, frame_size, phase))


def process_stream(nibbles, width, height, fmt_gray8=0, nibble_lsb_first=0,
                   split_demo_en=0, split_x=40, *, ov_mode=0, otu_beats=None,
                   href_pol=0, vsync_pol=0):
    """Return complete frames of Beat(tdata, tuser, tlast) for one configuration.

    ov_mode=0 takes (nibble, href, vsync) pin levels from nibbles.
    ov_mode=1 takes already assembled RGB565 transfers from otu_beats.
    The inactive source is never consumed. Only the direct path uses format,
    nibble order and pin polarity. split_x is the register code, in pixel pairs.
    """
    check_frame_size(width, height)
    for name, value in (("ov_mode", ov_mode), ("fmt_gray8", fmt_gray8),
                        ("nibble_lsb_first", nibble_lsb_first), ("href_pol", href_pol),
                        ("vsync_pol", vsync_pol), ("split_demo_en", split_demo_en)):
        _check_uint(name, value, 1)
    _check_uint("split_x", split_x, 255)
    frame_size = width * height
    boundary = 2 * split_x if split_demo_en else 0  # 9 bits, maximum 510
    try:
        source = iter(otu_beats if ov_mode else nibbles)
    except TypeError:
        name = "otu_beats" if ov_mode else "nibbles"
        raise ValueError("ov_mode={} requires iterable {}".format(ov_mode, name)) from None
    if not ov_mode:
        source = _direct_pixels(source, frame_size, fmt_gray8, nibble_lsb_first,
                                href_pol, vsync_pol)

    beats = []
    for i, sample in enumerate(source):
        # Coordinates advance once per complete pixel, including bypass pixels.
        x = i % width
        sof = TUSER_SOF if i % frame_size == 0 else 0
        eol = int(x == width - 1)
        if ov_mode:
            try:
                pixel, user, last = sample
            except (TypeError, ValueError):
                raise ValueError("OTU beat {}: expected (tdata, tuser, tlast)".format(i)) from None
            _check_uint("tdata", pixel, 0xffff)
            if isinstance(pixel, bool):
                raise ValueError("OTU beat {}: expected an integer RGB565 word".format(i))
            _check_uint("tuser", user, 3)
            _check_uint("tlast", last, 1)
            if (user & TUSER_SOF) != sof or last != eol:
                raise ValueError("OTU beat {}: SOF or TLAST mismatch".format(i))
        else:
            pixel = sample
        # The SPU owns LEFT_RAW. Replace any old tag from a saved OTU trace.
        user = sof | (TUSER_LEFT_RAW if x < boundary else 0)
        beats.append(Beat(pixel, user, eol))
    if not beats or len(beats) % frame_size:
        raise ValueError("expected complete frames of {} pixels, got {}".format(
            frame_size, len(beats)))
    return beats
