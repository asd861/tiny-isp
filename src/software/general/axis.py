"""AXI4-Stream Video transaction types, trace/memh/VCD I/O, and checkers."""

import collections
import os
import random

Beat = collections.namedtuple("Beat", "tdata tuser tlast")
StreamInfo = collections.namedtuple("StreamInfo", "width height frames fmt")

TUSER_SOF = 1
TUSER_LEFT_RAW = 2

# Chip frame-geometry limits: FRAME_W_DIV4 / FRAME_H_DIV4 registers hold size / 4 (1..255).
FRAME_DIM_STEP = 4
FRAME_DIM_MIN = 4
FRAME_DIM_MAX = 1020

# Nominal chip clock (info.yaml clock_hz) used for cycle-level VCD output.
CLOCK_HZ = 24000000
_VCD_HALF_PERIOD_PS = 20833  # 41.666 ns period ~= 24 MHz at 1 ps timescale

_TRACE_MAGIC = "# tiny-isp AXI4-Stream Video trace v1"
_MAX_CHECK_ERRORS = 50


def check_frame_size(width, height):
    """Raise ValueError unless width/height are legal chip frame dimensions.

    The chip stores the frame size in FRAME_W_DIV4 / FRAME_H_DIV4 (size / 4), so both
    dimensions must be multiples of 4 in the range 4..1020.
    """
    for name, val in (("width", width), ("height", height)):
        if not isinstance(val, int):
            raise ValueError("frame {} must be an int, got {!r}".format(name, val))
        if val < FRAME_DIM_MIN or val > FRAME_DIM_MAX or val % FRAME_DIM_STEP != 0:
            raise ValueError(
                "frame {} {} is not supported by the chip: must be a multiple of {} "
                "in {}..{} (FRAME_W_DIV4 / FRAME_H_DIV4 hold size/4)".format(
                    name, val, FRAME_DIM_STEP, FRAME_DIM_MIN, FRAME_DIM_MAX
                )
            )


def _ensure_parent_dir(path):
    parent = os.path.dirname(os.path.abspath(path))
    if parent and not os.path.isdir(parent):
        os.makedirs(parent)


def _format_comment(line):
    text = str(line).rstrip("\r\n")
    if text.startswith("#"):
        return text
    return "# " + text


def write_trace(path, beats, info, comments=(), annotate=False):
    """Write an AXI4-Stream Video beat list to a .axis text trace file."""
    _ensure_parent_dir(path)
    width = int(info.width)
    height = int(info.height)
    frames = int(info.frames)
    fmt = str(info.fmt)

    header = [
        _TRACE_MAGIC,
        "# width={} height={} frames={} format={}".format(width, height, frames, fmt),
    ]
    for c in comments:
        header.append(_format_comment(c))

    can_annotate = annotate and width > 0 and height > 0
    chunk_size = 8192

    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(header) + "\n")
        if can_annotate:
            f = 0
            y = 0
            x = 0
            buf = []
            for beat in beats:
                buf.append(
                    "{:04X} {:X} {:d}  # f={} y={} x={}".format(
                        beat.tdata, beat.tuser, beat.tlast, f, y, x
                    )
                )
                x += 1
                if x == width:
                    x = 0
                    y += 1
                    if y == height:
                        y = 0
                        f += 1
                if len(buf) >= chunk_size:
                    fh.write("\n".join(buf) + "\n")
                    buf = []
            if buf:
                fh.write("\n".join(buf) + "\n")
        else:
            buf = []
            for beat in beats:
                buf.append(
                    "{:04X} {:X} {:d}".format(beat.tdata, beat.tuser, beat.tlast)
                )
                if len(buf) >= chunk_size:
                    fh.write("\n".join(buf) + "\n")
                    buf = []
            if buf:
                fh.write("\n".join(buf) + "\n")


def read_trace(path):
    """Read a .axis text trace file and return (beats, StreamInfo)."""
    beats = []
    meta = {}
    beat_ctor = Beat
    append = beats.append

    with open(path, "r", encoding="utf-8") as fh:
        for lineno, raw_line in enumerate(fh, 1):
            hash_idx = raw_line.find("#")
            if hash_idx != -1:
                comment_part = raw_line[hash_idx + 1:].strip()
                data_part = raw_line[:hash_idx].strip()
                # Parse header key=value tokens only on pure comment lines
                # so inline annotations like "# f=0 y=0 x=0" do not pollute metadata.
                if not data_part and "=" in comment_part:
                    for token in comment_part.split():
                        if "=" in token:
                            k, v = token.split("=", 1)
                            if k and v:
                                meta[k.lower()] = v
            else:
                data_part = raw_line.strip()

            if not data_part:
                continue

            parts = data_part.split()
            if len(parts) != 3:
                raise ValueError(
                    "{}:{}: expected 3 fields (TDATA TUSER TLAST), got {!r}".format(
                        path, lineno, data_part
                    )
                )
            tdata = int(parts[0], 16)
            tuser = int(parts[1], 16)
            tlast = int(parts[2], 10)
            append(beat_ctor(tdata, tuser, tlast))

    width = int(meta["width"]) if "width" in meta else 0
    height = int(meta["height"]) if "height" in meta else 0
    fmt = meta.get("format", meta.get("fmt", "RGB565"))
    if "frames" in meta:
        frames = int(meta["frames"])
    elif width > 0 and height > 0 and len(beats) % (width * height) == 0:
        frames = len(beats) // (width * height)
    else:
        frames = 0

    return beats, StreamInfo(width, height, frames, fmt)


def write_memh(path, beats):
    """Write beats as Verilog $readmemh-compatible 19-bit words (5 hex digits/line).

    Word layout: (tlast << 18) | (tuser << 16) | tdata
    """
    _ensure_parent_dir(path)
    chunk_size = 8192
    buf = []
    with open(path, "w", encoding="utf-8") as fh:
        for beat in beats:
            word = ((beat.tlast & 0x1) << 18) | ((beat.tuser & 0x3) << 16) | (beat.tdata & 0xFFFF)
            buf.append("{:05X}".format(word))
            if len(buf) >= chunk_size:
                fh.write("\n".join(buf) + "\n")
                buf = []
        if buf:
            fh.write("\n".join(buf) + "\n")


def read_memh(path):
    """Read a Verilog $readmemh-compatible 19-bit hex file into a list of Beat."""
    beats = []
    beat_ctor = Beat
    append = beats.append

    with open(path, "r", encoding="utf-8") as fh:
        for lineno, raw_line in enumerate(fh, 1):
            line = raw_line
            slash_idx = line.find("//")
            if slash_idx != -1:
                line = line[:slash_idx]
            hash_idx = line.find("#")
            if hash_idx != -1:
                line = line[:hash_idx]
            line = line.strip()
            if not line:
                continue
            for token in line.split():
                if token.startswith("@"):
                    # Ignore optional Verilog address markers only if not used as data.
                    continue
                word = int(token, 16)
                if not (0 <= word <= 0x7FFFF):
                    raise ValueError(
                        "{}:{}: memh word out of 19-bit range: {!r}".format(
                            path, lineno, token
                        )
                    )
                append(
                    beat_ctor(
                        word & 0xFFFF,
                        (word >> 16) & 0x3,
                        (word >> 18) & 0x1,
                    )
                )
    return beats


def _bin_str(val, width):
    return format(val & ((1 << width) - 1), "0{}b".format(width))


def write_vcd(path, beats, max_beats=None, stall_prob=0.0, seed=1):
    """Write a cycle-level VCD waveform for AXI4-Stream Video handshaking.

    Signals: aclk, aresetn, tvalid, tready, tdata[15:0], tuser[1:0], tlast.
    When stall_prob > 0, seeded random source bubbles (tvalid=0) and sink
    backpressure (tready=0) are inserted. Per AXI4-Stream rules, once tvalid=1
    with tready=0, tvalid/tdata/tuser/tlast remain stable until handshaken.
    """
    if not (0.0 <= stall_prob < 1.0):
        raise ValueError("stall_prob must be in [0.0, 1.0), got {}".format(stall_prob))

    _ensure_parent_dir(path)
    seq = beats if max_beats is None else beats[:max_beats]
    rng = random.Random(seed)
    half_period = _VCD_HALF_PERIOD_PS  # ~24 MHz (CLOCK_HZ) at 1 ps timescale

    header = [
        "$date today $end",
        "$version tiny-isp axis.py v1 $end",
        "$timescale 1ps $end",
        "$scope module axis_tb $end",
        "$var wire 1 ! aclk $end",
        "$var wire 1 \" aresetn $end",
        "$var wire 1 # tvalid $end",
        "$var wire 1 $ tready $end",
        "$var wire 16 % tdata [15:0] $end",
        "$var wire 2 & tuser [1:0] $end",
        "$var wire 1 ' tlast $end",
        "$upscope $end",
        "$enddefinitions $end",
    ]

    lines = []
    t = 0

    prev = {
        "aclk": None,
        "aresetn": None,
        "tvalid": None,
        "tready": None,
        "tdata": None,
        "tuser": None,
        "tlast": None,
    }

    def emit_state(ts, aclk, aresetn, tvalid, tready, tdata, tuser, tlast):
        changes = []
        if prev["aclk"] != aclk:
            changes.append("{}!".format(aclk))
            prev["aclk"] = aclk
        if prev["aresetn"] != aresetn:
            changes.append("{}\"".format(aresetn))
            prev["aresetn"] = aresetn
        if prev["tvalid"] != tvalid:
            changes.append("{}#".format(tvalid))
            prev["tvalid"] = tvalid
        if prev["tready"] != tready:
            changes.append("{}$".format(tready))
            prev["tready"] = tready
        if prev["tdata"] != tdata:
            changes.append("b{} %".format(_bin_str(tdata, 16)))
            prev["tdata"] = tdata
        if prev["tuser"] != tuser:
            changes.append("b{} &".format(_bin_str(tuser, 2)))
            prev["tuser"] = tuser
        if prev["tlast"] != tlast:
            changes.append("{}'".format(tlast))
            prev["tlast"] = tlast
        if changes:
            lines.append("#{}".format(ts))
            lines.extend(changes)

    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(header) + "\n")

        # Initial dump at t=0
        lines.append("$dumpvars")
        lines.append("0!")
        lines.append("0\"")
        lines.append("0#")
        lines.append("0$")
        lines.append("b0000000000000000 %")
        lines.append("b00 &")
        lines.append("0'")
        lines.append("$end")
        prev["aclk"] = 0
        prev["aresetn"] = 0
        prev["tvalid"] = 0
        prev["tready"] = 0
        prev["tdata"] = 0
        prev["tuser"] = 0
        prev["tlast"] = 0

        # Reset for 2 full clock cycles
        aresetn = 0
        tvalid = 0
        tready = 0
        tdata = 0
        tuser = 0
        tlast = 0
        for _ in range(2):
            t += half_period
            emit_state(t, 1, aresetn, tvalid, tready, tdata, tuser, tlast)
            t += half_period
            emit_state(t, 0, aresetn, tvalid, tready, tdata, tuser, tlast)

        # Release reset and drive all beats
        aresetn = 1
        idx = 0
        total = len(seq)
        holding = False

        while idx < total:
            if not holding:
                if stall_prob > 0.0 and rng.random() < stall_prob:
                    tvalid = 0
                else:
                    beat = seq[idx]
                    tvalid = 1
                    tdata = beat.tdata & 0xFFFF
                    tuser = beat.tuser & 0x3
                    tlast = beat.tlast & 0x1
                    holding = True

            tready = 0 if (stall_prob > 0.0 and rng.random() < stall_prob) else 1

            # Setup signals on falling edge (current t)
            emit_state(t, 0, aresetn, tvalid, tready, tdata, tuser, tlast)
            # Rising edge samples tvalid/tready/tdata/tuser/tlast
            t += half_period
            emit_state(t, 1, aresetn, tvalid, tready, tdata, tuser, tlast)
            if tvalid == 1 and tready == 1:
                idx += 1
                holding = False
            # Falling edge completes cycle
            t += half_period
            emit_state(t, 0, aresetn, tvalid, tready, tdata, tuser, tlast)

            if len(lines) >= 16384:
                fh.write("\n".join(lines) + "\n")
                lines = []

        # Trailing idle cycle
        tvalid = 0
        tready = 1
        tdata = 0
        tuser = 0
        tlast = 0
        emit_state(t, 0, aresetn, tvalid, tready, tdata, tuser, tlast)
        t += half_period
        emit_state(t, 1, aresetn, tvalid, tready, tdata, tuser, tlast)
        t += half_period
        emit_state(t, 0, aresetn, tvalid, tready, tdata, tuser, tlast)

        if lines:
            fh.write("\n".join(lines) + "\n")


def check_video_stream(beats, width, height):
    """Validate AXI4-Stream Video framing and value ranges.

    Returns a list of error strings ([] means PASS).
    """
    errors = []
    if not isinstance(width, int) or width <= 0:
        errors.append("invalid width: {!r}".format(width))
    if not isinstance(height, int) or height <= 0:
        errors.append("invalid height: {!r}".format(height))
    if errors:
        return errors

    frame_size = width * height
    total = len(beats)
    if total == 0:
        errors.append("beat count is 0 (expected a positive multiple of {}x{}={})".format(
            width, height, frame_size
        ))
        return errors
    if total % frame_size != 0:
        errors.append(
            "beat count {} is not a multiple of frame size {} ({}x{})".format(
                total, frame_size, width, height
            )
        )

    f = 0
    y = 0
    x = 0
    omitted = 0

    def add_err(msg):
        nonlocal omitted
        if len(errors) < _MAX_CHECK_ERRORS:
            errors.append(msg)
        else:
            omitted += 1

    for idx, beat in enumerate(beats):
        tdata = beat.tdata
        tuser = beat.tuser
        tlast = beat.tlast

        if not (isinstance(tdata, int) and not isinstance(tdata, bool) and 0 <= tdata <= 0xFFFF):
            add_err("f={} y={} x={} (idx={}): tdata out of range: {!r}".format(f, y, x, idx, tdata))
        if not (isinstance(tuser, int) and not isinstance(tuser, bool) and 0 <= tuser <= 0x3):
            add_err("f={} y={} x={} (idx={}): tuser out of range: {!r}".format(f, y, x, idx, tuser))
        else:
            expect_sof = 1 if (y == 0 and x == 0) else 0
            got_sof = tuser & TUSER_SOF
            if got_sof != expect_sof:
                add_err(
                    "f={} y={} x={} (idx={}): SOF mismatch: expected {} got {}".format(
                        f, y, x, idx, expect_sof, got_sof
                    )
                )

        if not (isinstance(tlast, int) and not isinstance(tlast, bool) and (tlast == 0 or tlast == 1)):
            add_err("f={} y={} x={} (idx={}): tlast out of range: {!r}".format(f, y, x, idx, tlast))
        else:
            expect_eol = 1 if x == width - 1 else 0
            if tlast != expect_eol:
                add_err(
                    "f={} y={} x={} (idx={}): TLAST mismatch: expected {} got {}".format(
                        f, y, x, idx, expect_eol, tlast
                    )
                )

        x += 1
        if x == width:
            x = 0
            y += 1
            if y == height:
                y = 0
                f += 1

    if omitted > 0:
        errors.append("... and {} more errors omitted".format(omitted))
    return errors


def compare_beats(expected, actual, width=None, height=None, max_report=20):
    """Compare two AXI4-Stream Video beat lists and report mismatches.

    Returns a list of mismatch strings ([] means PASS).
    """
    mismatches = []
    len_exp = len(expected)
    len_act = len(actual)
    if len_exp != len_act:
        mismatches.append(
            "length mismatch: expected {} beats, got {}".format(len_exp, len_act)
        )

    use_coords = width is not None and height is not None and width > 0 and height > 0
    n = min(len_exp, len_act)
    total_data_mismatches = 0
    reported = 0

    for idx in range(n):
        e = expected[idx]
        a = actual[idx]
        if e.tdata != a.tdata or e.tuser != a.tuser or e.tlast != a.tlast:
            total_data_mismatches += 1
            if reported < max_report:
                if use_coords:
                    frame_size = width * height
                    f = idx // frame_size
                    rem = idx % frame_size
                    y = rem // width
                    x = rem % width
                    loc = "f={} y={} x={} (idx={})".format(f, y, x, idx)
                else:
                    loc = "idx={}".format(idx)
                mismatches.append(
                    "{}: expected ({:04X}, {:X}, {:d}) got ({:04X}, {:X}, {:d})".format(
                        loc, e.tdata, e.tuser, e.tlast, a.tdata, a.tuser, a.tlast
                    )
                )
                reported += 1

    extra = total_data_mismatches - reported
    if extra > 0:
        mismatches.append("... and {} more mismatches".format(extra))
    return mismatches
