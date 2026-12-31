"""OPU registered output timing."""

from .behavior import Sync, Pins
from .sync_ctrl import sync_stream

STATUS = "implemented"
__all__ = ["Sync", "Pins", "sync_stream"]
