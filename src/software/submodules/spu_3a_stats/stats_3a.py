"""Stub golden model for tiny-isp SPU side-band 3A statistics (spu_3a_stats).

Taps linear-domain pixels after spu_wb_gain and before spu_gamma_tone.
1/4 pixel subsampling computes AE mean, clip counts, RGB means, and
hysteresis Auto-AE delta for the next frame. See spec.md.
"""

from general.axis import Beat  # noqa: F401


def compute_frame_stats(beats, width, height, ae_target_lo=0x60,
                        ae_target_hi=0xA0, prev_ae_delta=0):
    """Return a dict of frame-end 3A read-only stats and next ae_delta.

    Expected keys: ae_mean, ae_clip_hi, ae_clip_lo, awb_r_mean, awb_g_mean,
    awb_b_mean (all normalized 0..255), and next_ae_delta (signed 4-bit -8..+7).
    """
    raise NotImplementedError("spu_3a_stats golden model is not yet implemented; see spec.md")
