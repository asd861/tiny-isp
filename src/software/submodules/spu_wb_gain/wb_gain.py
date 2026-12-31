"""Bit-exact RGB565 white balance and digital exposure for SPU Stage 2."""

from general.axis import Beat, TUSER_LEFT_RAW
from general.rgb565 import unpack565


def _check_range(name, value, low, high):
    if not isinstance(value, int) or not low <= value <= high:
        raise ValueError('{} must be an integer in {}..{}, got {!r}'.format(
            name, low, high, value))


def apply_q22_gain(val, gain_q22, max_val):
    """Scale one channel. Each right shift discards its own fractional bits."""
    if max_val not in (31, 63):
        raise ValueError('RGB565 channel maximum must be 31 or 63')
    _check_range('val', val, 0, max_val)
    _check_range('gain_q22', gain_q22, 0, 15)

    # For gain 0b0111 and val 11, the three terms are 11 + 5 + 2 = 18.
    total = 0
    if gain_q22 & 0b1000:
        total += val << 1    # 2.00x
    if gain_q22 & 0b0100:
        total += val         # 1.00x
    if gain_q22 & 0b0010:
        total += val >> 1    # 0.50x
    if gain_q22 & 0b0001:
        total += val >> 2    # 0.25x

    # Keep the full sum until saturation, so a bright channel cannot wrap.
    return min(max_val, total)


def _effective_gains(gain_r, gain_g, gain_b, ae_delta, auto_ae_en):
    """Return three register codes with the optional signed frame bias applied."""
    gains = (gain_r, gain_g, gain_b)
    for name, gain in zip(('gain_r', 'gain_g', 'gain_b'), gains):
        _check_range(name, gain, 0, 15)
    _check_range('ae_delta', ae_delta, -8, 7)
    _check_range('auto_ae_en', auto_ae_en, 0, 1)
    if not auto_ae_en:
        return gains  # Manual mode permits a zero gain.
    return tuple(min(15, max(1, gain + ae_delta)) for gain in gains)


def _scale_pixel(tdata, gains):
    _check_range('tdata', tdata, 0, 0xFFFF)
    r, g, b = unpack565(tdata)
    r_out = apply_q22_gain(r, gains[0], 31)
    g_out = apply_q22_gain(g, gains[1], 63)
    b_out = apply_q22_gain(b, gains[2], 31)
    # Channels already have 5/6/5 bits. pack565() expects 8-bit inputs.
    return (r_out << 11) | (g_out << 5) | b_out


def process_pixel(tdata, gain_r=4, gain_g=4, gain_b=4, ae_delta=0, auto_ae_en=0):
    """Apply per-channel gain to a single RGB565 pixel. Code 4 means unity."""
    gains = _effective_gains(gain_r, gain_g, gain_b, ae_delta, auto_ae_en)
    return _scale_pixel(tdata, gains)


def process_stream(beats, en_wb=1, gain_r=4, gain_g=4, gain_b=4, ae_delta=0, auto_ae_en=0):
    """Process accepted AXI4-Stream transfers with a fixed register snapshot.

    Call once per frame when the gain settings or AE feedback change at SOF.
    Disabled and LEFT_RAW pixels bypass gain with their metadata intact.
    """
    _check_range('en_wb', en_wb, 0, 1)
    gains = _effective_gains(gain_r, gain_g, gain_b, ae_delta, auto_ae_en)
    output = []
    for tdata, tuser, tlast in beats:
        if en_wb and not (tuser & TUSER_LEFT_RAW):
            tdata = _scale_pixel(tdata, gains)
        output.append(Beat(tdata, tuser, tlast))
    return output
