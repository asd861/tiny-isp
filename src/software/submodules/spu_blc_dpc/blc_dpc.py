"""Stub golden model for tiny-isp SPU Stage 1 (spu_blc_dpc).

Implements Black Level Correction (BLC) followed by 1x3 horizontal
same-sign spike Dead-Pixel Correction (DPC) with line-edge protection.
See spec.md in this folder for exact bit-width integer equations.
"""

from general.axis import Beat, TUSER_LEFT_RAW  # noqa: F401


def process_stream(beats, width, en_blc=1, en_dpc=1, blc_offset=0, dpc_thresh=6):
    """Apply BLC and 1x3 horizontal DPC to an AXI4-Stream Video Beat list.

    Parameters:
      beats: ordered list of general.axis.Beat (frame-major, row-major)
      width: frame width in pixels (used for col==0 and EOL edge protection)
      en_blc: shadow ISP_EN[0] (@0x06), 1 enables BLC subtraction
      en_dpc: shadow ISP_EN[1] (@0x06), 1 enables 1x3 spike replacement
      blc_offset: shadow BLC_OFFSET[4:0] (@0x08), 0..31 (G subtracts 2*blc)
      dpc_thresh: shadow DPC_THRESH[4:0] (@0x09), 0..31 (G uses 2*dpc_thresh)

    Preserves tuser and tlast. Pixels with (tuser & TUSER_LEFT_RAW) pass raw.
    """
    raise NotImplementedError("spu_blc_dpc golden model is not yet implemented; see spec.md")
