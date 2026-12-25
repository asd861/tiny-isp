"""Planned golden model for OTU motion guard (otu_motion_guard)."""

from .motion_guard import compute_quadrant_signature, detect_motion

STATUS = "planned"

__all__ = ["STATUS", "compute_quadrant_signature", "detect_motion"]
