"""PROVISIONAL chip-pin 4-bit nibble stream encoder/decoder (full_info.md §3.2).

NOTE: This module models the external 4-bit synchronous video pins (`pix_in[3:0]`,
`cam_href`, `cam_vsync`) and is PROVISIONAL pending RTL sign-off of
`spu_in_unpack` and `OTU` (`otu_dvp_rx`).

Formats:
  - RGB565 (4 nibbles/pixel):
      nibble_lsb_first=False (default): nibble k = (p >> (12 - 4*k)) & 0xF for k=0..3
      nibble_lsb_first=True:            nibble k = (p >> (4*k)) & 0xF for k=0..3
  - GRAY8 (2 nibbles/pixel):
      nibble_lsb_first=False (default): Y[7:4], Y[3:0]
      nibble_lsb_first=True:            Y[3:0], Y[7:4]
      Gray8 Y is extracted from G6 as (G6 << 2) | (G6 >> 4) and reconstructed
      into RGB565 via gray8_to565(Y).

Text trace format (one clock per line):
    N H V
where N = uppercase hex nibble (0-F), H = href (0/1), V = vsync pulse (1 only on
the first nibble of each frame).
"""

import os

from .axis import Beat, TUSER_SOF
from .rgb565 import gray8_to565


def _ensure_parent_dir(path):
    parent = os.path.dirname(os.path.abspath(path))
    if parent and not os.path.isdir(parent):
        os.makedirs(parent)


def beats_to_nibbles(beats, width, height, fmt="RGB565", nibble_lsb_first=False):
    """Convert AXI4-Stream Video beats to a list of (nibble, href, vsync) tuples."""
    if width <= 0 or height <= 0:
        raise ValueError("invalid dimensions: {}x{}".format(width, height))
    fmt_u = fmt.upper()
    if fmt_u not in ("RGB565", "GRAY8"):
        raise ValueError("unsupported nibble format {!r}; expected RGB565 or GRAY8".format(fmt))

    frame_size = width * height
    out = []
    append = out.append

    if fmt_u == "RGB565":
        shifts = (0, 4, 8, 12) if nibble_lsb_first else (12, 8, 4, 0)
        for idx, beat in enumerate(beats):
            p = beat.tdata & 0xFFFF
            is_frame_start = (idx % frame_size == 0)
            for k, sh in enumerate(shifts):
                vsync = 1 if (is_frame_start and k == 0) else 0
                append(((p >> sh) & 0xF, 1, vsync))
    else:
        shifts = (0, 4) if nibble_lsb_first else (4, 0)
        for idx, beat in enumerate(beats):
            g6 = (beat.tdata >> 5) & 0x3F
            y8 = (g6 << 2) | (g6 >> 4)
            is_frame_start = (idx % frame_size == 0)
            for k, sh in enumerate(shifts):
                vsync = 1 if (is_frame_start and k == 0) else 0
                append(((y8 >> sh) & 0xF, 1, vsync))

    return out


def nibbles_to_beats(nibbles, width, height, fmt="RGB565", nibble_lsb_first=False):
    """Convert a list of (nibble, href, vsync) tuples back to AXI4-Stream beats."""
    if width <= 0 or height <= 0:
        raise ValueError("invalid dimensions: {}x{}".format(width, height))
    fmt_u = fmt.upper()
    if fmt_u not in ("RGB565", "GRAY8"):
        raise ValueError("unsupported nibble format {!r}; expected RGB565 or GRAY8".format(fmt))

    active = [n & 0xF for (n, h, _v) in nibbles if h]
    n_per_pix = 4 if fmt_u == "RGB565" else 2
    if len(active) % n_per_pix != 0:
        raise ValueError(
            "active nibble count {} is not a multiple of {} for {}".format(
                len(active), n_per_pix, fmt_u
            )
        )

    frame_size = width * height
    total_pixels = len(active) // n_per_pix
    if total_pixels % frame_size != 0:
        raise ValueError(
            "pixel count {} is not a multiple of frame size {} ({}x{})".format(
                total_pixels, frame_size, width, height
            )
        )

    beats = []
    append = beats.append
    beat_ctor = Beat
    x = 0
    y = 0

    if fmt_u == "RGB565":
        shifts = (0, 4, 8, 12) if nibble_lsb_first else (12, 8, 4, 0)
        for p_idx in range(total_pixels):
            base = p_idx * 4
            tdata = (
                (active[base] << shifts[0])
                | (active[base + 1] << shifts[1])
                | (active[base + 2] << shifts[2])
                | (active[base + 3] << shifts[3])
            )
            tuser = TUSER_SOF if (y == 0 and x == 0) else 0
            tlast = 1 if x == width - 1 else 0
            append(beat_ctor(tdata, tuser, tlast))
            x += 1
            if x == width:
                x = 0
                y += 1
                if y == height:
                    y = 0
    else:
        shifts = (0, 4) if nibble_lsb_first else (4, 0)
        for p_idx in range(total_pixels):
            base = p_idx * 2
            y8 = (active[base] << shifts[0]) | (active[base + 1] << shifts[1])
            tdata = gray8_to565(y8)
            tuser = TUSER_SOF if (y == 0 and x == 0) else 0
            tlast = 1 if x == width - 1 else 0
            append(beat_ctor(tdata, tuser, tlast))
            x += 1
            if x == width:
                x = 0
                y += 1
                if y == height:
                    y = 0

    return beats


def write_nibble_trace(path, nibbles, comments=()):
    """Write a 4-bit chip-pin nibble stream to a text file ('N H V' per line)."""
    _ensure_parent_dir(path)
    lines = ["# tiny-isp 4-bit pin nibble trace v1 (PROVISIONAL)"]
    for c in comments:
        s = str(c).rstrip("\r\n")
        lines.append(s if s.startswith("#") else "# " + s)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
        chunk = []
        for n, h, v in nibbles:
            chunk.append("{:X} {:d} {:d}".format(n & 0xF, h & 0x1, v & 0x1))
            if len(chunk) >= 8192:
                fh.write("\n".join(chunk) + "\n")
                chunk = []
        if chunk:
            fh.write("\n".join(chunk) + "\n")


def read_nibble_trace(path):
    """Read a 'N H V' 4-bit nibble text trace into a list of (nibble, href, vsync)."""
    out = []
    append = out.append
    with open(path, "r", encoding="utf-8") as fh:
        for lineno, raw in enumerate(fh, 1):
            hash_idx = raw.find("#")
            line = raw[:hash_idx].strip() if hash_idx != -1 else raw.strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) != 3:
                raise ValueError(
                    "{}:{}: expected 3 fields (N H V), got {!r}".format(path, lineno, line)
                )
            append((int(parts[0], 16), int(parts[1], 10), int(parts[2], 10)))
    return out
