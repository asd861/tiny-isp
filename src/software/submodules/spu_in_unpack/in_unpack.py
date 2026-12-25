"""Stub golden model for tiny-isp SPU Stage 0 (spu_in_unpack).

Arbitrates OTU 16-bit AXI4-Stream vs CRU 4-bit direct video nibbles,
maintains col_cnt/row_cnt, and sets TUSER_LEFT_RAW for split-screen mode.
See spec.md in this folder.
"""

from general.axis import Beat, TUSER_LEFT_RAW, TUSER_SOF  # noqa: F401


def process_stream(nibbles, width, height, fmt_gray8=0, nibble_lsb_first=0,
                   split_demo_en=0, split_x=40):
    """Unpack 4-bit synchronous nibbles into RGB565 AXI4-Stream Video Beats.

    Parameters:
      nibbles: list of (nibble_4b, href, vsync) tuples (see general.nibble)
      width, height: frame geometry in pixels
      fmt_gray8: SYS_CTRL[1] (@0x00), 0=RGB565 (4 clk/px), 1=Gray8 (2 clk/px)
      nibble_lsb_first: CAM_IF_CFG[4] (@0x02), 0=MSB nibble first
      split_demo_en: shadow ISP_EN[5] (@0x06), 1 enables TUSER_LEFT_RAW tagging
      split_x: shadow SPLIT_X[7:0] (@0x07), split boundary column = split_x * 2
    """
    raise NotImplementedError("spu_in_unpack golden model is not yet implemented; see spec.md")
