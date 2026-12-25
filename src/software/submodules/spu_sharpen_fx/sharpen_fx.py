"""Stub golden model for tiny-isp SPU Stage 4 (spu_sharpen_fx).

Implements 1x3 horizontal sharpening with coring threshold and 3 visual
effect modes (edge outline, hardware grayscale, night-vision phosphor green).
See spec.md in this folder for exact bit-width integer equations.
"""

from general.axis import Beat, TUSER_LEFT_RAW  # noqa: F401

FX_SHARP = 0
FX_EDGE = 1
FX_GRAY = 2
FX_NV_GREEN = 3


def process_stream(beats, width, en_sharp=1, fx_mode=0, sharp_k=1, sharp_coring=0):
    """Apply 1x3 sharpening or FX mode to an AXI4-Stream Video Beat list.

    Parameters:
      beats: ordered list of general.axis.Beat (frame-major, row-major)
      width: frame width in pixels (used for col==0 and EOL edge protection)
      en_sharp: shadow ISP_EN[4] (@0x06), 1 enables Stage 4
      fx_mode: shadow ISP_EN[7:6] (@0x06): 0=sharp, 1=edge, 2=gray, 3=nv_green
      sharp_k: shadow GAMMA_SHARP[3:2] (@0x0D): 0->0, 1->1/4, 2->1/2, 3->1x
      sharp_coring: shadow GAMMA_SHARP[5:4] (@0x0D): 0->0, 1->1, 2->2, 3->4

    Preserves tuser and tlast. Pixels with (tuser & TUSER_LEFT_RAW) pass raw.
    """
    raise NotImplementedError("spu_sharpen_fx golden model is not yet implemented; see spec.md")
