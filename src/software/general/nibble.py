"""PROVISIONAL chip-pin 4-bit nibble stream encoder/decoder (full_info.md section 3.2).

Models the external 4-bit synchronous video pins in direct-video mode:
    ui_in[3:0] = pix_in[3:0], ui_in[4] = cam_href / pix_valid, ui_in[5] = cam_vsync / frame_sync
(and symmetrically pix_out[3:0] from opu_stream_pack). PROVISIONAL until spu_in_unpack /
otu_dvp_rx RTL sign-off.

Pixel formats:
  - RGB565 (4 nibbles/pixel): nibble_lsb_first=False (default, CAM_IF_CFG[4]=0) sends
        p[15:12], p[11:8], p[7:4], p[3:0]; nibble_lsb_first=True sends them reversed.
  - GRAY8 (2 nibbles/pixel): Y[7:4], Y[3:0] (reversed if nibble_lsb_first=True).
    Y comes from RGB888 via BT.601 integer luma Y = (77R + 150G + 29B) >> 8.
    The chip maps Y back to RGB565 as {Y[7:3], Y[7:2], Y[7:3]} (rgb565.gray8_to565).

Camera-like (DVP) timing, one tuple per pixel clock: (nibble, href_pin, vsync_pin)
  per frame:
    vsync_width clocks : vsync active, href inactive        (vertical sync pulse)
    v_back clocks      : both inactive                       (vertical back porch)
    per line:
      active nibbles   : href active; with probability gap_prob, extra idle clocks
                         (href inactive) are inserted before a nibble to model stalls
      h_blank clocks   : href inactive                       (horizontal blanking)
  Idle clocks drive nibble 0. href is never active while vsync is active.
  Pin levels honor CAM_IF_CFG polarity: href_pol / vsync_pol = 0 -> active-high,
  1 -> active-low (pin = active XOR pol).

The pins carry no split-screen marker: decoded beats only have SOF (TUSER[0]) and
EOL (TLAST). Line boundaries come from the frame width (FRAME_W_DIV4), not from href.

Text trace format (.nib), one clock per line:  N H V
  N = uppercase hex nibble (0-F), H = href pin level (0/1), V = vsync pin level (0/1).
"""

import os
import random

from .axis import Beat, TUSER_SOF, check_frame_size
from .rgb565 import gray8_to565, rgb888_to_gray8, get_to888_lut

FORMATS = ("RGB565", "GRAY8")
_NIB_MAGIC = "# tiny-isp 4-bit pin nibble trace v2 (PROVISIONAL)"


class PinTiming(object):
    """Camera-like DVP timing parameters for the 4-bit pin stream."""

    __slots__ = ("vsync_width", "v_back", "h_blank", "gap_prob", "seed", "href_pol", "vsync_pol")

    def __init__(self, vsync_width=2, v_back=2, h_blank=4, gap_prob=0.0, seed=1,
                 href_pol=0, vsync_pol=0):
        if vsync_width < 1:
            raise ValueError("vsync_width must be >= 1, got {}".format(vsync_width))
        if v_back < 0 or h_blank < 0:
            raise ValueError("v_back and h_blank must be >= 0")
        if not (0.0 <= gap_prob < 1.0):
            raise ValueError("gap_prob must be in [0.0, 1.0), got {}".format(gap_prob))
        if href_pol not in (0, 1) or vsync_pol not in (0, 1):
            raise ValueError("href_pol and vsync_pol must be 0 or 1")
        self.vsync_width = int(vsync_width)
        self.v_back = int(v_back)
        self.h_blank = int(h_blank)
        self.gap_prob = float(gap_prob)
        self.seed = seed
        self.href_pol = int(href_pol)
        self.vsync_pol = int(vsync_pol)

    def as_dict(self):
        return dict((k, getattr(self, k)) for k in self.__slots__)

    def __eq__(self, other):
        return isinstance(other, PinTiming) and self.as_dict() == other.as_dict()

    def __ne__(self, other):
        return not self.__eq__(other)

    def __repr__(self):
        return "PinTiming({})".format(
            ", ".join("{}={!r}".format(k, getattr(self, k)) for k in self.__slots__)
        )


DEFAULT_TIMING = PinTiming()


def _ensure_parent_dir(path):
    parent = os.path.dirname(os.path.abspath(path))
    if parent and not os.path.isdir(parent):
        os.makedirs(parent)


def _fmt_params(fmt, nibble_lsb_first):
    fmt_u = str(fmt).upper()
    if fmt_u not in FORMATS:
        raise ValueError("unsupported nibble format {!r}; expected RGB565 or GRAY8".format(fmt))
    if fmt_u == "RGB565":
        shifts = (0, 4, 8, 12) if nibble_lsb_first else (12, 8, 4, 0)
    else:
        shifts = (0, 4) if nibble_lsb_first else (4, 0)
    return fmt_u, shifts


def _serialize(pixel_values, width, height, shifts, timing):
    """Serialize per-pixel words (frame-major order) into DVP-timed pin tuples."""
    if timing is None:
        timing = DEFAULT_TIMING
    frame_size = width * height
    if len(pixel_values) % frame_size != 0:
        raise ValueError(
            "pixel count {} is not a multiple of frame size {} ({}x{})".format(
                len(pixel_values), frame_size, width, height
            )
        )
    rng = random.Random(timing.seed)
    h_on, h_off = 1 ^ timing.href_pol, timing.href_pol
    v_on, v_off = 1 ^ timing.vsync_pol, timing.vsync_pol
    idle = (0, h_off, v_off)
    gap_prob = timing.gap_prob

    out = []
    append = out.append
    extend = out.extend
    num_frames = len(pixel_values) // frame_size
    for f in range(num_frames):
        extend([(0, h_off, v_on)] * timing.vsync_width)
        extend([idle] * timing.v_back)
        base = f * frame_size
        for y in range(height):
            row = pixel_values[base + y * width: base + (y + 1) * width]
            for p in row:
                for sh in shifts:
                    if gap_prob > 0.0:
                        while rng.random() < gap_prob:
                            append(idle)
                    append(((p >> sh) & 0xF, h_on, v_off))
            extend([idle] * timing.h_blank)
    return out


def beats_to_nibbles(beats, width, height, fmt="RGB565", nibble_lsb_first=False, timing=None):
    """Convert AXI4-Stream Video beats to DVP-timed (nibble, href, vsync) pin tuples.

    GRAY8: Y is computed from the bit-replicated RGB888 of each beat with BT.601 luma.
    Use frames_to_nibbles() to compute Y from the original (unquantized) RGB888 frames.
    TUSER (SOF / LEFT_RAW) is not transmitted; frame starts are marked by vsync.
    """
    check_frame_size(width, height)
    fmt_u, shifts = _fmt_params(fmt, nibble_lsb_first)
    if fmt_u == "RGB565":
        values = [b.tdata & 0xFFFF for b in beats]
    else:
        lut = get_to888_lut()
        values = [rgb888_to_gray8(*lut[b.tdata & 0xFFFF]) for b in beats]
    return _serialize(values, width, height, shifts, timing)


def frames_to_nibbles(frames, fmt="RGB565", nibble_lsb_first=False, timing=None):
    """Convert PIL RGB frames to DVP-timed (nibble, href, vsync) pin tuples.

    RGB565: RGB888 truncated to RGB565. GRAY8: Y = (77R + 150G + 29B) >> 8 from RGB888.
    """
    if not frames:
        raise ValueError("frames must be non-empty")
    width, height = frames[0].size
    check_frame_size(width, height)
    fmt_u, shifts = _fmt_params(fmt, nibble_lsb_first)
    values = []
    for idx, frame in enumerate(frames):
        if frame.size != (width, height):
            raise ValueError("frame {} size {} != frame 0 size {}".format(idx, frame.size, (width, height)))
        rgb = frame.convert("RGB") if frame.mode != "RGB" else frame
        if fmt_u == "RGB565":
            values.extend(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3) for (r, g, b) in rgb.getdata())
        else:
            values.extend((77 * r + 150 * g + 29 * b) >> 8 for (r, g, b) in rgb.getdata())
    return _serialize(values, width, height, shifts, timing)


def frames_to_gray8_beats(frames):
    """Expected chip-side AXI4-Stream beats for a GRAY8 pin stream built from frames.

    Each pixel becomes gray8_to565(Y) with Y = BT.601 luma of the original RGB888.
    """
    if not frames:
        raise ValueError("frames must be non-empty")
    width, height = frames[0].size
    check_frame_size(width, height)
    beats = []
    append = beats.append
    for frame in frames:
        rgb = frame.convert("RGB") if frame.mode != "RGB" else frame
        for idx, (r, g, b) in enumerate(rgb.getdata()):
            x = idx % width
            tuser = TUSER_SOF if idx == 0 else 0
            append(Beat(gray8_to565((77 * r + 150 * g + 29 * b) >> 8), tuser, 1 if x == width - 1 else 0))
    return beats


def nibbles_to_beats(nibbles, width, height, fmt="RGB565", nibble_lsb_first=False,
                     href_pol=0, vsync_pol=0):
    """Decode DVP-timed (nibble, href, vsync) pin tuples back to AXI4-Stream beats.

    A frame starts on each vsync assertion (inactive -> active). Nibbles are taken
    only while href is active. Raises ValueError on protocol errors: data before the
    first vsync, href active during vsync, too many / too few pixels in a frame.
    Decoded beats carry SOF on the first pixel of each frame and TLAST at x == width-1.
    """
    check_frame_size(width, height)
    fmt_u, shifts = _fmt_params(fmt, nibble_lsb_first)
    npp = len(shifts)
    frame_size = width * height

    beats = []
    append = beats.append
    in_frame = False
    prev_v = False
    acc = 0
    nib_idx = 0
    pix_in_frame = 0
    frame_no = -1

    for clk, (n, h, v) in enumerate(nibbles):
        v_act = bool(v) != bool(vsync_pol)
        h_act = bool(h) != bool(href_pol)
        if v_act and not prev_v:
            if in_frame and pix_in_frame != frame_size:
                raise ValueError(
                    "clock {}: new vsync but frame {} has {} of {} pixels".format(
                        clk, frame_no, pix_in_frame, frame_size
                    )
                )
            in_frame = True
            frame_no += 1
            pix_in_frame = 0
            acc = 0
            nib_idx = 0
        prev_v = v_act
        if not h_act:
            continue
        if v_act:
            raise ValueError("clock {}: href active during vsync".format(clk))
        if not in_frame:
            raise ValueError("clock {}: pixel data before the first vsync".format(clk))
        acc |= (n & 0xF) << shifts[nib_idx]
        nib_idx += 1
        if nib_idx == npp:
            if pix_in_frame >= frame_size:
                raise ValueError(
                    "clock {}: frame {} has more than {} pixels".format(clk, frame_no, frame_size)
                )
            x = pix_in_frame % width
            tdata = acc if fmt_u == "RGB565" else gray8_to565(acc)
            append(Beat(tdata, TUSER_SOF if pix_in_frame == 0 else 0, 1 if x == width - 1 else 0))
            pix_in_frame += 1
            acc = 0
            nib_idx = 0

    if in_frame and (pix_in_frame != frame_size or nib_idx != 0):
        raise ValueError(
            "stream ended inside frame {} ({} of {} pixels, {} stray nibbles)".format(
                frame_no, pix_in_frame, frame_size, nib_idx
            )
        )
    return beats


def write_nibble_trace(path, nibbles, comments=()):
    """Write a 4-bit pin nibble stream to a text file ('N H V' per clock)."""
    _ensure_parent_dir(path)
    lines = [_NIB_MAGIC]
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
