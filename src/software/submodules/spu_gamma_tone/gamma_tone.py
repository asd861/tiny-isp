"""Bit-exact golden model for tiny-isp SPU Stage 3 (spu_gamma_tone).

Implements four multiplier-free, ROM-free piecewise-linear tone curves over
6-bit channel intensity (0..63) with RGB565 channel expansion/re-packing.

Hardware register mapping (shadow registers latched at SOF):
  - ISP_EN[3]        (@0x06): en_gamma  (1 = enabled, 0 = bypass)
  - GAMMA_SHARP[1:0] (@0x0D): gamma_sel (0=Linear, 1=sRGB, 2=Night, 3=S-Curve)
"""

from general.axis import Beat, TUSER_LEFT_RAW

GAMMA_LINEAR = 0
GAMMA_SRGB = 1
GAMMA_NIGHT = 2
GAMMA_SCURVE = 3

CURVE_NAMES = {
    GAMMA_LINEAR: 'Linear',
    GAMMA_SRGB: 'sRGB',
    GAMMA_NIGHT: 'Night Vision',
    GAMMA_SCURVE: 'High-Contrast S',
}

_LUT16_CACHE = {}


def _validate_gamma_sel(gamma_sel):
    if gamma_sel not in CURVE_NAMES:
        raise ValueError('gamma_sel must be in {0, 1, 2, 3}, got %r' % (gamma_sel,))


def tone_curve6(v6, gamma_sel):
    """Apply the selected piecewise-linear tone curve to a 6-bit value (0..63).

    Every right shift is floored separately to match hardware shift-add logic.
    """
    _validate_gamma_sel(gamma_sel)
    if v6 < 0 or v6 > 63:
        raise ValueError('v6 must be in 0..63, got %r' % (v6,))

    if gamma_sel == GAMMA_LINEAR:
        return v6

    if gamma_sel == GAMMA_SRGB:
        if v6 < 8:
            return v6 << 1
        if v6 < 24:
            d = v6 - 8
            return 16 + d + (d >> 2)
        if v6 < 48:
            d = v6 - 24
            return 36 + (d >> 1) + (d >> 2)
        d = v6 - 48
        return 54 + (d >> 1) + (d >> 3)

    if gamma_sel == GAMMA_NIGHT:
        if v6 < 8:
            return v6 << 2
        if v6 < 24:
            return 32 + (v6 - 8)
        y = 48 + ((v6 - 24) >> 1)
        return 63 if y > 63 else y

    # GAMMA_SCURVE
    if v6 < 16:
        return v6 >> 1
    if v6 < 48:
        d = v6 - 16
        return 8 + d + (d >> 1)
    return 56 + ((v6 - 48) >> 1)


def build_lut6(gamma_sel):
    """Return the 64-entry 6-bit tone curve LUT for gamma_sel."""
    _validate_gamma_sel(gamma_sel)
    return [tone_curve6(v, gamma_sel) for v in range(64)]


def process_pixel(tdata, gamma_sel):
    """Process one 16-bit RGB565 pixel through the selected tone curve.

    Channel expansion matches hardware:
      R6 = (R5 << 1) | (R5 >> 4)
      B6 = (B5 << 1) | (B5 >> 4)
      G6 = G6
    Output packing:
      R5' = f(R6) >> 1, G6' = f(G6), B5' = f(B6) >> 1
    """
    _validate_gamma_sel(gamma_sel)
    if tdata < 0 or tdata > 0xFFFF:
        raise ValueError('tdata must be in 0..0xFFFF, got %r' % (tdata,))

    r5 = (tdata >> 11) & 0x1F
    g6 = (tdata >> 5) & 0x3F
    b5 = tdata & 0x1F

    r6 = (r5 << 1) | (r5 >> 4)
    b6 = (b5 << 1) | (b5 >> 4)

    r5_out = tone_curve6(r6, gamma_sel) >> 1
    g6_out = tone_curve6(g6, gamma_sel)
    b5_out = tone_curve6(b6, gamma_sel) >> 1

    return (r5_out << 11) | (g6_out << 5) | b5_out


def build_lut16(gamma_sel):
    """Build and return the 65536-entry RGB565 lookup table from process_pixel."""
    _validate_gamma_sel(gamma_sel)
    cached = _LUT16_CACHE.get(gamma_sel)
    if cached is None:
        cached = tuple(process_pixel(p, gamma_sel) for p in range(65536))
        _LUT16_CACHE[gamma_sel] = cached
    return list(cached)


def process_stream(beats, en_gamma=1, gamma_sel=1):
    """Process an ordered sequence of AXI4-Stream Video Beats.

    tuser and tlast always pass through unchanged.
    tdata passes through unchanged when en_gamma == 0 or (tuser & TUSER_LEFT_RAW).
    Uses build_lut16 for the per-beat hot loop.
    """
    _validate_gamma_sel(gamma_sel)
    beat_ctor = Beat
    if not en_gamma:
        return [beat_ctor(tdata, tuser, tlast) for tdata, tuser, tlast in beats]

    lut = build_lut16(gamma_sel)
    left_raw_mask = TUSER_LEFT_RAW
    return [
        beat_ctor(tdata if (tuser & left_raw_mask) else lut[tdata], tuser, tlast)
        for tdata, tuser, tlast in beats
    ]
