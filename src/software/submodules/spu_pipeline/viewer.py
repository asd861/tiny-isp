"""Build an offline inspector from actual RTL transfers and Python references."""

import base64
from io import BytesIO
import json
from pathlib import Path

from PIL import Image

from general import axis, bridge, video_io


def _sprite(frames):
    """One lossless PNG per stage. Keep the GIF out of numeric comparisons."""
    width, height = frames[0].size
    strip = Image.new("RGB", (width, height * len(frames)))
    for i, frame in enumerate(frames):
        strip.paste(frame, (0, i * height))
    buf = BytesIO()
    strip.save(buf, "PNG")
    return base64.b64encode(buf.getvalue()).decode("ascii")


def _frame_rows(root, config):
    words = (root / "rtl_stats.memh").read_text(encoding="ascii").split()
    frames = config["frames"]
    if not frames or len(words) != len(frames):
        raise ValueError("Expected one 52-bit 3A result per frame")
    fields = ("ae_mean", "ae_clip_hi", "ae_clip_lo", "awb_r_mean",
              "awb_g_mean", "awb_b_mean", "next_ae_delta")
    rows = []
    previous = 0
    for index, (ref, token) in enumerate(zip(frames, words)):
        if len(token) != 13 or any(c not in "0123456789ABCDEFabcdef" for c in token):
            raise ValueError(f"Invalid 52-bit 3A result at frame {index}")
        values = [int(token[i:i+2], 16) for i in range(0, 12, 2)]
        delta = int(token[-1], 16)
        values.append(delta - 16 if delta >= 8 else delta)
        expected = [ref["stats"][key] for key in fields]
        rows.append(dict(cfg=ref["config"], measured=values, expected=expected,
                         previous=previous))
        previous = values[-1]
    return rows


def _change(before, after):
    """Find one high-contrast correction using the native R5, G6 and B5 codes."""
    changed = peak = where = 0
    for i, (a, b) in enumerate(zip(before, after)):
        u, v = a.tdata, b.tdata
        if u == v:
            continue
        changed += 1
        diff = (2 * abs((u >> 11) - (v >> 11)) +
                abs(((u >> 5) & 63) - ((v >> 5) & 63)) +
                2 * abs((u & 31) - (v & 31)))
        if diff > peak:
            peak, where = diff, i
    return changed, where


def build_viewer(directory):
    """Export pipeline.html and rtl_wb.gif for a complete, recorded run."""
    root = Path(directory)
    config = json.loads((root / "config.json").read_text(encoding="utf-8"))
    rows = _frame_rows(root, config)
    w, h = config["width"], config["height"]
    axis.check_frame_size(w, h)
    size = w * h
    info = axis.StreamInfo(w, h, len(rows), "RGB565")
    sheets = []
    previous = None
    for stage in ("rtl_unpack", "rtl_blc", "rtl_wb", "wb"):
        words = axis.read_memh(root / (stage + ".memh"))
        if len(words) != size * len(rows):
            raise ValueError(f"{stage}: expected {size * len(rows)} transfers, got {len(words)}")
        errors = axis.check_video_stream(words, w, h)
        if errors:
            raise ValueError(f"{stage}: {errors[0]}")
        images = bridge.beats_to_frames(words, info)
        sheets.append(_sprite(images))
        if stage == "rtl_wb":
            wb_images = images
        for i, row in enumerate(rows):
            span = slice(i * size, (i + 1) * size)
            current = words[span]
            if stage == "rtl_blc":
                row["blcCount"], row["peak"] = _change(previous[span], current)
            elif stage == "rtl_wb":
                row["wbCount"] = sum(a.tdata != b.tdata for a, b in zip(previous[span], current))
                # Decode the actual LEFT_RAW prefix, including a fully bypassed frame.
                boundary = sum(bool(b.tuser & axis.TUSER_LEFT_RAW) for b in current[:w])
                if any(bool(b.tuser & axis.TUSER_LEFT_RAW) != (j % w < boundary)
                       for j, b in enumerate(current)):
                    raise ValueError(f"Unexpected split markers in frame {i}")
                row["raw"] = boundary
                row["samples"] = ((w - boundary) // 2) * (h // 2)
            elif stage == "wb":
                row["errors"] = 0
                for j, (actual, expected) in enumerate(zip(previous[span], current)):
                    if actual != expected:
                        row.setdefault("first", j)
                        row["errors"] += 1
        previous = words

    payload = dict(width=w, height=h, rows=rows, sheets=sheets, mode=config["mode"],
                   builtIn=config.get("built_in", False))
    data = json.dumps(payload, separators=(",", ":")).replace("<", r"\u003c")
    template = Path(__file__).with_name("pipeline.html.in").read_text(encoding="utf-8")
    page = root / "pipeline.html"
    page.write_text(template.replace("@PIPELINE_DATA@", data), encoding="utf-8")
    video_io.save_gif(wb_images, root / "rtl_wb.gif", fps=4)
    return page
