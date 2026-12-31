"""OTU quadrant motion detection golden model."""

from .motion_guard import compute_quadrant_signature, detect_motion

STATUS = "implemented"

__all__ = ["STATUS", "compute_quadrant_signature", "detect_motion"]
