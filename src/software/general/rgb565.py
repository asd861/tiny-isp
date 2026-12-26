"""RGB565 / RGB888 / Gray8 pixel format conversion helpers for tiny-isp.

Internal pixel bus format:
    tdata[15:0] = {R[4:0], G[5:0], B[4:0]}

RGB888 -> RGB565 uses MSB truncation:
    R5 = R8 >> 3, G6 = G8 >> 2, B5 = B8 >> 3

RGB565 -> RGB888 uses MSB bit replication:
    R8 = (R5 << 3) | (R5 >> 2)
    G8 = (G6 << 2) | (G6 >> 4)
    B8 = (B5 << 3) | (B5 >> 2)

Gray8 -> RGB565 maps Y to {Y[7:3], Y[7:2], Y[7:3]}.

RGB888 -> Gray8 (test-bench side, used to build Gray8 pin streams) uses BT.601
integer luma:
    Y = (77*R + 150*G + 29*B) >> 8
"""

_TO888_LUT = None


def pack565(r8, g8, b8):
    """Pack 8-bit RGB888 channels into a 16-bit RGB565 integer by truncation."""
    if not (0 <= r8 <= 255 and 0 <= g8 <= 255 and 0 <= b8 <= 255):
        raise ValueError(
            "RGB888 channels must be in 0..255, got ({}, {}, {})".format(r8, g8, b8)
        )
    return ((r8 >> 3) << 11) | ((g8 >> 2) << 5) | (b8 >> 3)


def unpack565(p):
    """Unpack a 16-bit RGB565 integer into (r5, g6, b5)."""
    if not (0 <= p <= 0xFFFF):
        raise ValueError("RGB565 pixel must be in 0..65535, got {}".format(p))
    return ((p >> 11) & 0x1F, (p >> 5) & 0x3F, p & 0x1F)


def to888(p):
    """Expand a 16-bit RGB565 integer to (r8, g8, b8) via bit replication."""
    if not (0 <= p <= 0xFFFF):
        raise ValueError("RGB565 pixel must be in 0..65535, got {}".format(p))
    r5 = (p >> 11) & 0x1F
    g6 = (p >> 5) & 0x3F
    b5 = p & 0x1F
    return (
        (r5 << 3) | (r5 >> 2),
        (g6 << 2) | (g6 >> 4),
        (b5 << 3) | (b5 >> 2),
    )


def gray8_to565(y):
    """Convert an 8-bit grayscale value Y to 16-bit RGB565 by truncation."""
    if not (0 <= y <= 255):
        raise ValueError("Gray8 value must be in 0..255, got {}".format(y))
    return ((y >> 3) << 11) | ((y >> 2) << 5) | (y >> 3)


def rgb888_to_gray8(r8, g8, b8):
    """BT.601 integer luma: Y = (77*R + 150*G + 29*B) >> 8 (weights sum to 256)."""
    if not (0 <= r8 <= 255 and 0 <= g8 <= 255 and 0 <= b8 <= 255):
        raise ValueError(
            "RGB888 channels must be in 0..255, got ({}, {}, {})".format(r8, g8, b8)
        )
    return (77 * r8 + 150 * g8 + 29 * b8) >> 8


def get_to888_lut():
    """Return a cached 65536-entry list mapping RGB565 -> (r8, g8, b8)."""
    global _TO888_LUT
    if _TO888_LUT is None:
        _TO888_LUT = [
            (
                (((p >> 11) & 0x1F) << 3) | (((p >> 11) & 0x1F) >> 2),
                (((p >> 5) & 0x3F) << 2) | (((p >> 5) & 0x3F) >> 4),
                ((p & 0x1F) << 3) | ((p & 0x1F) >> 2),
            )
            for p in range(65536)
        ]
    return _TO888_LUT
