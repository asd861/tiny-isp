"""Stub golden model for tiny-isp SPU Stage 2 (spu_wb_gain).

Implements Q2.2 shift-and-add white balance and digital exposure gain
(0.00x to 3.75x in 0.25x steps) with saturation and optional Auto-AE offset.
See spec.md in this folder for exact bit-width integer equations.
"""

from general.axis import Beat, TUSER_LEFT_RAW  # noqa: F401


def apply_q22_gain(val, gain_q22, max_val):
    """Apply a 4-bit Q2.2 unsigned gain (gain_q22 / 4.0) with saturation.

    Hardware equation (0 multipliers):
      out = (g[3] ? val<<1 : 0) + (g[2] ? val : 0)
          + (g[1] ? val>>1 : 0) + (g[0] ? val>>2 : 0)
      return min(max_val, out)
    """
    raise NotImplementedError("spu_wb_gain golden model is not yet implemented; see spec.md")


def process_pixel(tdata, gain_r=4, gain_g=4, gain_b=4, ae_delta=0, auto_ae_en=0):
    """Apply per-channel Q2.2 WB/exposure gain to one 16-bit RGB565 pixel."""
    raise NotImplementedError("spu_wb_gain golden model is not yet implemented; see spec.md")


def process_stream(beats, en_wb=1, gain_r=4, gain_g=4, gain_b=4, ae_delta=0, auto_ae_en=0):
    """Apply WB/exposure gain to an AXI4-Stream Video Beat list.

    Preserves tuser and tlast. Passes tdata unchanged if en_wb==0 or
    (tuser & TUSER_LEFT_RAW).
    """
    raise NotImplementedError("spu_wb_gain golden model is not yet implemented; see spec.md")
