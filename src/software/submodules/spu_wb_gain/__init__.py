"""Planned golden model for SPU Stage 2 (spu_wb_gain)."""

from .wb_gain import apply_q22_gain, process_pixel, process_stream

STATUS = "planned"

__all__ = ["STATUS", "apply_q22_gain", "process_pixel", "process_stream"]
