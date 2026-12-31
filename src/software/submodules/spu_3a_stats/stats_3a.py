"""Bit-exact statistics on accepted RGB565 transfers after white balance."""

from general.axis import TUSER_LEFT_RAW, TUSER_SOF, check_frame_size
from general.rgb565 import to888


def _check_int(name, value, low, high):
    if type(value) is not int or not low <= value <= high:
        raise ValueError(f"{name} must be an integer in {low}..{high}, got {value!r}")


def _check_config(lo, hi, prev, enabled):
    _check_int("ae_target_lo", lo, 0, 255)
    _check_int("ae_target_hi", hi, 0, 255)
    if lo > hi:
        raise ValueError("ae_target_lo must not exceed ae_target_hi")
    _check_int("prev_ae_delta", prev, -8, 7)
    if not isinstance(enabled, int) or enabled not in (0, 1):
        raise ValueError("auto_ae_en must be 0 or 1")


def _clip_flags(y8):
    return y8 >= 240, y8 <= 15


def next_ae_delta(ae_mean, ae_target_lo=96, ae_target_hi=160, prev_ae_delta=0,
                  auto_ae_en=1, *, sample_count=1):
    """One signed, saturating step. Disabling AE clears feedback even with N=0."""
    _check_config(ae_target_lo, ae_target_hi, prev_ae_delta, auto_ae_en)
    _check_int("ae_mean", ae_mean, 0, 255)
    _check_int("sample_count", sample_count, 0, 510 * 510)
    if not auto_ae_en:
        return 0
    if sample_count == 0:
        return prev_ae_delta
    if ae_mean < ae_target_lo:
        return min(7, prev_ae_delta + 1)
    if ae_mean > ae_target_hi:
        return max(-8, prev_ae_delta - 1)
    return prev_ae_delta


def _finish(frame, counts, lo, hi, prev, enabled):
    n = counts["n"]
    # With no samples all numerators are zero. Use a safe divisor, but keep
    # the real count for the AE decision so an empty frame is not a dark one.
    divisor = n or 1
    mean = counts["sum_y"] // divisor
    # A full-frame clip ratio gives 256. Clamp before writing the 8-bit CSR.
    stats = {
        "ae_mean": mean,
        "ae_clip_hi": min(255, (counts["n_hi"] << 8) // divisor),
        "ae_clip_lo": min(255, (counts["n_lo"] << 8) // divisor),
        "awb_r_mean": counts["sum_r"] // divisor,
        "awb_g_mean": counts["sum_g"] // divisor,
        "awb_b_mean": counts["sum_b"] // divisor,
        "next_ae_delta": next_ae_delta(mean, lo, hi, prev, enabled, sample_count=n),
    }
    registers = {
        "0x11": mean, "0x12": stats["ae_clip_hi"], "0x13": stats["ae_clip_lo"],
        "0x14": stats["awb_r_mean"], "0x15": stats["awb_g_mean"],
        "0x16": stats["awb_b_mean"], "0x17": stats["next_ae_delta"] & 0x0F,
    }
    return {"frame": frame, "prev_ae_delta": prev, "accumulators": counts,
            "stats": stats, "registers": registers}


def _analyze(beats, width, height, lo, hi, prev, enabled, *, single):
    check_frame_size(width, height)
    _check_config(lo, hi, prev, enabled)
    try:
        source = iter(beats)
    except TypeError:
        raise ValueError("expected an iterable of accepted RGB565 transfers") from None

    results = []
    x = y = 0
    n = sum_y = sum_r = sum_g = sum_b = hi_count = lo_count = 0
    for i, beat in enumerate(source):
        if single and results:
            raise ValueError("expected exactly one frame")
        try:
            pixel, user, last = beat
        except (TypeError, ValueError):
            raise ValueError(f"beat {i}: expected (tdata, tuser, tlast)") from None
        # Validate even unsampled and LEFT_RAW transfers before advancing.
        if (type(pixel) is not int or not 0 <= pixel <= 0xffff or
                not isinstance(user, int) or not 0 <= user <= 3 or
                not isinstance(last, int) or last not in (0, 1)):
            raise ValueError(f"beat {i}: invalid RGB565, TUSER or TLAST")
        if bool(user & TUSER_SOF) != (x == 0 and y == 0) or last != (x == width - 1):
            raise ValueError(f"beat {i} at ({x},{y}): SOF or TLAST mismatch")

        if x % 2 == 0 and y % 2 == 0 and not (user & TUSER_LEFT_RAW):
            r, g, b = to888(pixel)
            # Truncate EACH luma before summing, using a 10-bit numerator.
            light = (r + (g << 1) + b) >> 2
            bright, dark = _clip_flags(light)
            n += 1
            sum_y += light
            sum_r += r
            sum_g += g
            sum_b += b
            hi_count += bright
            lo_count += dark

        x += 1
        if x < width:
            continue
        x = 0
        y += 1
        if y == height:
            counts = {"n": n, "sum_y": sum_y, "sum_r": sum_r, "sum_g": sum_g,
                      "sum_b": sum_b, "n_hi": hi_count, "n_lo": lo_count}
            result = _finish(len(results), counts, lo, hi, prev, enabled)
            results.append(result)
            prev = result["stats"]["next_ae_delta"]
            y = 0
            n = sum_y = sum_r = sum_g = sum_b = hi_count = lo_count = 0
    if not results or x or y:
        raise ValueError(f"expected complete {width}x{height} frames, stopped at ({x},{y})")
    return results


def analyze_frame(beats, width, height, ae_target_lo=96, ae_target_hi=160,
                  prev_ae_delta=0, auto_ae_en=1):
    """Return one frame's accumulators, statistics and 0x11..0x17 register bytes."""
    return _analyze(beats, width, height, ae_target_lo, ae_target_hi,
                    prev_ae_delta, auto_ae_en, single=True)[0]


def compute_frame_stats(beats, width, height, ae_target_lo=96, ae_target_hi=160,
                        prev_ae_delta=0, auto_ae_en=1):
    """Return just the six normalized statistics and signed next_ae_delta."""
    return analyze_frame(beats, width, height, ae_target_lo, ae_target_hi,
                         prev_ae_delta, auto_ae_en)["stats"]


def analyze_stream(beats, width, height, ae_target_lo=96, ae_target_hi=160,
                   prev_ae_delta=0, auto_ae_en=1):
    """Analyze complete post-WB frames, carrying only the AE offset forward.

    The pixels are already gain-adjusted. To close the feedback loop on new
    images, run WB once per frame using the preceding frame's next_ae_delta.
    """
    return _analyze(beats, width, height, ae_target_lo, ae_target_hi,
                    prev_ae_delta, auto_ae_en, single=False)
