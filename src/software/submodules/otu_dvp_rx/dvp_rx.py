"""Stub golden model for tiny-isp OTU camera DVP receiver (otu_dvp_rx).

Models 2-FF oversampled cam_pclk edge capture of 4-bit DVP camera signals
(HM01B0 native 4-bit Gray8 or split OV7670 RGB565) into 16-bit AXI4-Stream.
See spec.md in this folder.
"""

from general.axis import Beat  # noqa: F401


def dvp_to_beats(dvp_samples, width, height, fmt_gray8=0, nibble_lsb_first=0):
    """Convert sampled 4-bit DVP camera data to RGB565 AXI4-Stream Video Beats.

    Parameters:
      dvp_samples: iterable of (pix4, href, vsync, pclk) samples
      width, height: frame geometry in pixels
      fmt_gray8: SYS_CTRL[1] (@0x00), 0=RGB565 (4 clk/px), 1=Gray8 (2 clk/px)
      nibble_lsb_first: CAM_IF_CFG[4] (@0x02), 0=MSB nibble first
    """
    raise NotImplementedError("otu_dvp_rx golden model is not yet implemented; see spec.md")
