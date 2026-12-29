"""Stub golden model for tiny-isp OTU 4-quadrant motion guard (otu_motion_guard).

Computes a 48-bit (4 x 12-bit) quadrant luminance signature per frame and
asserts motion_hit when any quadrant changes by >= MOTION_THRESH << 2
(signatures are average brightness in 8.4 fixed point).
See spec.md in this folder.
"""

from general.axis import Beat  # noqa: F401


def compute_quadrant_signature(beats, width, height):
    """Compute the 4-tuple of 12-bit quadrant luminance sums/means for one frame."""
    raise NotImplementedError("otu_motion_guard golden model is not yet implemented; see spec.md")


def detect_motion(prev_sig, cur_sig, motion_thresh=0x10):
    """Return True if any quadrant abs(cur_sig[q] - prev_sig[q]) >= (motion_thresh << 2)."""
    raise NotImplementedError("otu_motion_guard golden model is not yet implemented; see spec.md")
