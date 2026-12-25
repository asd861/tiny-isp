"""Stub golden model for tiny-isp OPU 4-bit output packer (opu_stream_pack).

Packs processed internal 16-bit RGB565 AXI4-Stream Video back into the
symmetric 4-bit external chip-pin protocol (RGB565: 4 clk/px, Gray8: 2 clk/px).
See spec.md in this folder (and general/nibble.py for provisional format).
"""

from general.axis import Beat  # noqa: F401


def pack_stream(beats, fmt_gray8=0, nibble_lsb_first=0):
    """Serialize RGB565 AXI4-Stream Video Beats into (pix4, out_valid, out_sof) cycles."""
    raise NotImplementedError("opu_stream_pack golden model is not yet implemented; see spec.md")
