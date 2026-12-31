"""OTU DVP camera model. One input sample per clk_opp, one Beat per pixel."""

from itertools import chain, repeat

from general import axis, nibble

MIN_PCLK_PERIOD = 5
MIN_SYNC_LEVEL = 2
MIN_SYNC_GAP = 96


def _bit(value, name):
    if not isinstance(value, int) or value not in (0, 1):
        raise ValueError("{} must be 0 or 1, got {!r}".format(name, value))


def _check_pins(n, h, v):
    if not isinstance(n, int) or not 0 <= n <= 15:
        raise ValueError("pix4 outside 0..15: {!r}".format(n))
    _bit(h, "href")
    _bit(v, "vsync")


def _pins_to_dvp(pins, pclk_pol=0, cycles_per_sample=6):
    """Expand (pix4, href, vsync) tuples into stable raw samples with PCLK.

    Each period starts at the inactive PCLK level and contains one selected
    edge. Pin data are held for that entire period. Input is consumed lazily.
    """
    _bit(pclk_pol, "pclk_pol")
    if not isinstance(cycles_per_sample, int) or cycles_per_sample < MIN_PCLK_PERIOD:
        raise ValueError("cycles_per_sample must be an integer >= 5")
    setup = cycles_per_sample // 2
    for n, h, v in pins:
        _check_pins(n, h, v)
        yield from repeat((n, h, v, pclk_pol), setup)
        yield from repeat((n, h, v, 1 - pclk_pol), cycles_per_sample - setup)


def _clock_samples(samples, pclk_en, pclk_pol):
    """Keep each raw cycle for VSYNC checks and tag the DVP sampling edges."""
    if not pclk_en:
        for t, (n, h, v, p) in enumerate(samples):
            _bit(p, "pclk")
            yield t, n, h, v, True
        return

    # Model two registered stages with matched data delay. Before cycle 0
    # assume idle PCLK. Drain the two pending stages without inventing edges.
    empty = object()
    ff1 = ff2 = empty
    prev = pclk_pol
    last_edge = None
    for t, sample in enumerate(chain(samples, (empty, empty))):
        if sample is not empty:
            try:
                n, h, v, p = sample
            except (TypeError, ValueError) as exc:
                raise ValueError("cycle {}: expected (pix4, href, vsync, pclk)".format(t)) from exc
            _bit(p, "pclk")
            sample = (n, h, v, p)
        ready, ff2, ff1 = ff2, ff1, sample
        if ready is empty:
            continue
        n, h, v, p = ready
        edge = t - 2
        selected = p != prev and p != pclk_pol
        if selected:
            if last_edge is not None and edge - last_edge < MIN_PCLK_PERIOD:
                raise ValueError("PCLK edges at cycles {} and {} are < 5 clocks apart".format(
                    last_edge, edge))
            last_edge = edge
        yield edge, n, h, v, selected
        prev = p


def _checked_pins(cycles, href_pol, vsync_pol, frame_nibbles, strict_blanking):
    # The common decoder checks pixel counts, but a dangling partial pixel
    # after a complete frame could otherwise be discarded by the next VSYNC.
    count = 0
    prev_v = False
    last_data = None
    raw_v = level_start = None
    for cycle, n, h, v, selected in cycles:
        # CRU sees VSYNC on every clk_opp, including cycles between PCLK edges.
        # Only levels bounded by two observed transitions have a known width.
        if strict_blanking:
            _bit(v, "vsync")
            if raw_v is not None and v != raw_v:
                if level_start is not None and cycle - level_start < MIN_SYNC_LEVEL:
                    raise ValueError("cycle {}: VSYNC level shorter than 2 clk_opp cycles".format(
                        cycle))
                if v != vsync_pol and last_data is not None and cycle - last_data < MIN_SYNC_GAP:
                    raise ValueError("cycle {}: VSYNC gap {} is below {} clk_opp cycles".format(
                        cycle, cycle - last_data, MIN_SYNC_GAP))
                level_start = cycle
            raw_v = v
        if not selected:
            continue
        _check_pins(n, h, v)
        active_v = v != vsync_pol
        if active_v and not prev_v:
            count = 0
        prev_v = active_v
        if h != href_pol:
            if count >= frame_nibbles:
                raise ValueError("cycle {}: extra nibble after complete frame".format(cycle))
            count += 1
            last_data = cycle
        yield n, h, v


def dvp_to_beats(dvp_samples, width, height, fmt_gray8=0, nibble_lsb_first=0):
    """Decode (pix4, href, vsync, pclk) samples using the project camera defaults.

    Sample rising PCLK edges with active-high HREF and VSYNC. Return RGB565
    Beat objects in raster order, including frame-start and line-end markers.
    """
    return _decode(dvp_samples, width, height, fmt_gray8, nibble_lsb_first)


def _decode(dvp_samples, width, height, fmt_gray8=0, nibble_lsb_first=0, *,
            pclk_en=1, pclk_pol=0, href_pol=0, vsync_pol=0, strict_blanking=False):
    """Decode raw (pix4, href, vsync, pclk) samples to a list of RGB565 Beats.

    With pclk_en=1, select rising (pclk_pol=0) or falling (1) edges. With
    pclk_en=0, each tuple is one sample, independent of the PCLK level.
    HREF/VSYNC are active high by default. strict_blanking checks raw
    VSYNC levels and the 96-clock gap from the last sampled nibble to the
    next raw VSYNC assertion, including transitions between PCLK edges.
    """
    axis.check_frame_size(width, height)
    for name, flag in (("fmt_gray8", fmt_gray8), ("nibble_lsb_first", nibble_lsb_first),
                       ("pclk_en", pclk_en), ("pclk_pol", pclk_pol),
                       ("href_pol", href_pol), ("vsync_pol", vsync_pol),
                       ("strict_blanking", strict_blanking)):
        _bit(flag, name)
    cycles = _clock_samples(dvp_samples, pclk_en, pclk_pol)
    pins = _checked_pins(cycles, href_pol, vsync_pol,
                         width * height * (2 if fmt_gray8 else 4), strict_blanking)
    beats = nibble.nibbles_to_beats(pins, width, height,
                                    "GRAY8" if fmt_gray8 else "RGB565",
                                    nibble_lsb_first, href_pol, vsync_pol)
    errors = axis.check_video_stream(beats, width, height)
    if errors:
        raise ValueError("Invalid DVP output: " + errors[0])
    return beats
