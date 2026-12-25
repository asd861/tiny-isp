"""Stub golden model for tiny-isp OPU hardware test pattern generator (opu_test_pat).

Generates deterministic RGB565 color-bar AXI4-Stream Video frames when
SYS_CTRL[6] (opu_test_pat @0x00) is set, enabling silicon bring-up without a camera.
See spec.md in this folder.
"""

from general.axis import Beat, StreamInfo, TUSER_SOF  # noqa: F401


def generate_color_bars(width=160, height=120, frames=1):
    """Generate deterministic SMPTE-style RGB565 color-bar AXI4-Stream Beats."""
    raise NotImplementedError("opu_test_pat golden model is not yet implemented; see spec.md")
