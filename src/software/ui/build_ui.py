"""Build the single self-contained offline HTML demo for tiny-isp."""

import base64
import hashlib
import json
import os
import sys

# Ensure SW root is on sys.path when invoked directly as `python3 ui/build_ui.py`
_SW_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if _SW_ROOT not in sys.path:
    sys.path.insert(0, _SW_ROOT)

from general import axis, nibble
from submodules.spu_gamma_tone import gamma_tone


def _sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _file_to_data_uri(path, mime="image/png"):
    with open(path, "rb") as f:
        b64 = base64.b64encode(f.read()).decode("ascii")
    return "data:{};base64,{}".format(mime, b64)


def _read_axis_header_comments(path):
    comments = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if not s:
                continue
            if s.startswith("#"):
                comments.append(s)
            else:
                break
    return comments


def _pack_frame0_tap_from_axis(path, width, height):
    """Read frame-0 beats directly from a .axis file and pack compactly for JS."""
    beats, info = axis.read_trace(path)
    n = width * height
    frame0 = beats[:n]
    tdata_hex = "".join("{:04X}".format(b.tdata) for b in frame0)
    tuser_hex = "".join("{:X}".format(b.tuser) for b in frame0)
    tlast_str = "".join("1" if b.tlast else "0" for b in frame0)
    return {
        "file": path,
        "headers": _read_axis_header_comments(path),
        "trace_frames": info.frames,
        "frame0_beats": len(frame0),
        "total_trace_beats": len(beats),
        "tdata": tdata_hex,
        "tuser": tuser_hex,
        "tlast": tlast_str,
    }


PINS_EMBED_CLOCKS = 3000  # first N pin clocks of frame 0 embedded for the 4-bit pin waveform


def _pack_pins_from_nib(path, max_clocks=PINS_EMBED_CLOCKS):
    """Read the head of a .nib pin trace FROM DISK and pack it compactly for JS."""
    pins = nibble.read_nibble_trace(path)
    head = pins[:max_clocks]
    return {
        "nib": "".join("{:X}".format(n & 0xF) for (n, _h, _v) in head),
        "href": "".join("1" if h else "0" for (_n, h, _v) in head),
        "vsync": "".join("1" if v else "0" for (_n, _h, v) in head),
        "embedded_clocks": len(head),
        "total_clocks": len(pins),
    }


def _default_scene_description(name):
    descs = {
        "night_street": "Dark streetlamp scene with shadow detail — ideal for Night Vision (sel 2).",
        "color_ramp": "Synthetic RGB gradients, gray wedge, and patches — ideal for sRGB (sel 1).",
        "sunset_ball": "Warm sunset sky and moving foreground sphere — ideal for High-Contrast S (sel 3).",
    }
    return descs.get(name, "User-supplied video sequence.")


def _default_scene_label(name):
    labels = {
        "night_street": "Night Street",
        "color_ramp": "Color Ramp",
        "sunset_ball": "Sunset Ball",
    }
    if name in labels:
        return labels[name]
    return name.replace("_", " ").title()


def build_demo_html(out_dir, template_path=None, html_path=None, report=None):
    """Assemble window.DEMO JSON from out_dir artifacts and inject into template.html."""
    if template_path is None:
        template_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "template.html")
    if html_path is None:
        html_path = os.path.join(out_dir, "tiny_isp_demo.html")

    if report is None:
        report_path = os.path.join(out_dir, "report.json")
        with open(report_path, "r", encoding="utf-8") as f:
            report = json.load(f)

    scenes_payload = []
    for s_meta in report["scenes"]:
        name = s_meta["name"]
        sdir = os.path.join(out_dir, name)
        width = int(s_meta["width"])
        height = int(s_meta["height"])
        rec_sel = int(s_meta["recommended_curve"])

        input_sprite_path = os.path.join(sdir, "input_sprite.png")
        split_sprite_path = os.path.join(sdir, "split_gamma_sel{}_sprite.png".format(rec_sel))
        output_sprites = {}
        gamma_taps = {}
        for sel in range(4):
            spr_path = os.path.join(sdir, "output_gamma_sel{}_sprite.png".format(sel))
            output_sprites[str(sel)] = _file_to_data_uri(spr_path, "image/png")
            axis_path = os.path.join(sdir, "stage1_gamma_sel{}.axis".format(sel))
            tap = _pack_frame0_tap_from_axis(axis_path, width, height)
            tap["file"] = "{}/stage1_gamma_sel{}.axis".format(name, sel)
            gamma_taps[str(sel)] = tap

        bridge_axis_path = os.path.join(sdir, "stage0_bridge_out.axis")
        bridge_tap = _pack_frame0_tap_from_axis(bridge_axis_path, width, height)
        bridge_tap["file"] = "{}/stage0_bridge_out.axis".format(name)

        split_axis_path = os.path.join(sdir, "split_gamma_sel{}.axis".format(rec_sel))
        split_tap = _pack_frame0_tap_from_axis(split_axis_path, width, height)
        split_tap["file"] = "{}/split_gamma_sel{}.axis".format(name, rec_sel)

        # Ensure file manifest entries have sha256 if caller didn't populate
        pins_payload = None
        pins_meta = s_meta.get("pins", {}).get("RGB565")
        if pins_meta:
            pins_payload = _pack_pins_from_nib(os.path.join(out_dir, pins_meta["file"]))
            pins_payload.update({
                "file": pins_meta["file"],
                "fmt": "RGB565",
                "nibble_lsb_first": 0,
                "timing": s_meta.get("pin_timing", {}),
            })
        scenes_payload.append({
            "name": name,
            "label": _default_scene_label(name),
            "description": _default_scene_description(name),
            "width": width,
            "height": height,
            "frames": int(s_meta["frames"]),
            "trace_frames": int(s_meta["trace_frames"]),
            "split_x": int(s_meta["split_x"]),
            "recommended_curve": rec_sel,
            "source": s_meta.get("source", "synthetic"),
            "input_sprite": _file_to_data_uri(input_sprite_path, "image/png"),
            "output_sprites": output_sprites,
            "split_sprite": _file_to_data_uri(split_sprite_path, "image/png"),
            "pins": pins_payload,
            "taps": {
                "bridge": bridge_tap,
                "gamma": gamma_taps,
                "split": split_tap,
            },
        })

    curves = {}
    luts6 = {}
    for sel in range(4):
        curves[str(sel)] = gamma_tone.CURVE_NAMES[sel]
        luts6[str(sel)] = list(gamma_tone.build_lut6(sel))

    demo_obj = {
        "title": "tiny-isp Interactive AXI4-Stream & Gamma Demo",
        "chip": "tt_um_asd861_tiny_isp",
        "format": "RGB565",
        "curves": curves,
        "luts6": luts6,
        "scenes": scenes_payload,
        "report": report,
    }

    with open(template_path, "r", encoding="utf-8") as f:
        tpl = f.read()

    placeholder = "/*__DEMO_JSON__*/null"
    if placeholder not in tpl:
        raise ValueError("Placeholder {!r} not found in {}".format(placeholder, template_path))

    # Escape </ so JSON strings can never prematurely terminate the <script> tag
    demo_json = json.dumps(demo_obj, separators=(",", ":")).replace("</", "<\\/")
    html = tpl.replace(placeholder, demo_json, 1)

    with open(html_path, "w", encoding="utf-8") as f:
        f.write(html)

    size_bytes = os.path.getsize(html_path)
    return html_path, size_bytes


def main():
    out_dir = os.path.join(_SW_ROOT, "out")
    if len(sys.argv) > 1:
        out_dir = sys.argv[1]
    html_path, size_bytes = build_demo_html(out_dir)
    print("Built {} ({:.2f} MB, sha256={})".format(
        html_path, size_bytes / (1024.0 * 1024.0), _sha256_file(html_path)[:16]
    ))


if __name__ == "__main__":
    main()
