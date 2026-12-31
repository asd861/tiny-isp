"""SPU Stage 2 white balance and digital exposure golden model."""

from .wb_gain import apply_q22_gain, process_pixel, process_stream

STATUS = "implemented"

__all__ = ["STATUS", "apply_q22_gain", "process_pixel", "process_stream"]
