"""General video <-> AXI4-Stream Video bridge and common bus utilities for tiny-isp."""

import sys as _sys

try:
    import PIL  # noqa: F401
except ImportError:  # pragma: no cover - environment guard
    raise ImportError(
        "Pillow (PIL) is not installed for this interpreter: {exe} (Python {ver}).\n"
        "Fix one of:\n"
        "  1) install it for this Python:   {exe} -m pip install --user 'Pillow>=5'\n"
        "  2) use the system Python, which already has it:   /usr/bin/python3 -m ui".format(
            exe=_sys.executable, ver=_sys.version.split()[0]
        )
    )

from . import axis
from . import bridge
from . import nibble
from . import rgb565
from . import scenes
from . import video_io
from .axis import Beat, StreamInfo, TUSER_LEFT_RAW, TUSER_SOF, check_frame_size
from .rgb565 import gray8_to565, pack565, rgb888_to_gray8, to888, unpack565

__all__ = [
    "axis",
    "bridge",
    "nibble",
    "rgb565",
    "scenes",
    "video_io",
    "Beat",
    "StreamInfo",
    "TUSER_SOF",
    "TUSER_LEFT_RAW",
    "check_frame_size",
    "pack565",
    "unpack565",
    "to888",
    "gray8_to565",
    "rgb888_to_gray8",
]
