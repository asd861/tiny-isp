"""SPU Stage 1 black-level and dead-pixel correction Golden."""

from .blc_dpc import process_stream

STATUS = "implemented"

__all__ = ["STATUS", "process_stream"]
