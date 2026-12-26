#!/usr/bin/env python3
"""End-to-end tiny-isp golden-model runner, verifier, and HTML UI builder."""

import argparse
import hashlib
import http.server
import json
import os
import socketserver
import sys
import time

# Ensure SW root is on sys.path regardless of cwd
_SW_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if _SW_ROOT not in sys.path:
    sys.path.insert(0, _SW_ROOT)

from general import axis, bridge, nibble, video_io, scenes
from submodules.spu_gamma_tone import gamma_tone
from ui import build_ui


RECOMMENDED_CURVES = {
    "night_street": 2,   # Night Vision
    "color_ramp": 1,     # sRGB
    "sunset_ball": 3,    # High-Contrast S
}


def _sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _sanitize_name(raw_path):
    base = os.path.basename(os.path.normpath(raw_path))
    stem = os.path.splitext(base)[0]
    cleaned = []
    for ch in stem.lower():
        if ch.isalnum() or ch in ("_", "-"):
            cleaned.append(ch)
        else:
            cleaned.append("_")
    name = "".join(cleaned).strip("_")
    return name or "user_input"


def _frames_equal(frames_a, frames_b):
    if len(frames_a) != len(frames_b):
        return False, "frame count {} != {}".format(len(frames_a), len(frames_b))
    for i, (fa, fb) in enumerate(zip(frames_a, frames_b)):
        if fa.size != fb.size or fa.mode != fb.mode:
            return False, "frame {} size/mode {} {} != {} {}".format(
                i, fa.size, fa.mode, fb.size, fb.mode
            )
        ba = fa.tobytes()
        bb = fb.tobytes()
        if ba != bb:
            w = fa.size[0]
            for idx in range(0, len(ba), 3):
                if ba[idx:idx + 3] != bb[idx:idx + 3]:
                    px = idx // 3
                    return False, "frame {} pixel (x={}, y={}) RGB {} != {}".format(
                        i, px % w, px // w,
                        tuple(ba[idx:idx + 3]), tuple(bb[idx:idx + 3])
                    )
    return True, "pixel-exact ({} frames)".format(len(frames_a))


def _record_file(manifest, out_dir, abs_path, kind, beat_count=None):
    rel_path = os.path.relpath(abs_path, out_dir).replace("\\", "/")
    entry = {
        "path": rel_path,
        "kind": kind,
        "bytes": os.path.getsize(abs_path),
        "sha256": _sha256_file(abs_path),
    }
    if beat_count is not None:
        entry["beats"] = int(beat_count)
    manifest.append(entry)


def _add_check(checks, scene_name, check_id, label, passed, detail):
    checks.append({
        "scene": scene_name,
        "id": check_id,
        "label": label,
        "pass": bool(passed),
        "detail": detail,
    })


def _process_scene(name, frames, source_desc, rec_sel, trace_frames_arg, out_dir, manifest, checks):
    t0 = time.time()
    width, height = frames[0].size
    num_frames = len(frames)
    frame_px = width * height
    split_x = width // 2

    if trace_frames_arg == "all":
        trace_frames = num_frames
    else:
        trace_frames = min(int(trace_frames_arg), num_frames)
    trace_beats_len = trace_frames * frame_px

    sdir = os.path.join(out_dir, name)
    os.makedirs(sdir, exist_ok=True)

    # Save input GIF and lossless sprite
    input_gif = os.path.join(sdir, "input.gif")
    input_sprite = os.path.join(sdir, "input_sprite.png")
    video_io.save_gif(frames, input_gif, fps=12)
    video_io.save_sprite(frames, input_sprite)
    _record_file(manifest, out_dir, input_gif, "gif")
    _record_file(manifest, out_dir, input_sprite, "sprite")

    # Stage 0: frames -> AXI4-Stream beats (RGB565)
    in_beats, in_info = bridge.frames_to_beats(frames)
    bridge_decoded = bridge.beats_to_frames(in_beats, in_info)
    quant_ref = bridge.quantize_frames(frames)

    # Check (a) for bridge output
    errs_b = axis.check_video_stream(in_beats, width, height)
    _add_check(
        checks, name, "a_stream_bridge",
        "Stream framing: stage0_bridge_out",
        len(errs_b) == 0,
        "0 errors ({} beats)".format(len(in_beats)) if not errs_b else "; ".join(errs_b[:3]),
    )

    # Check (b) round-trip vs quantize_frames
    eq_b, detail_b = _frames_equal(bridge_decoded, quant_ref)
    _add_check(
        checks, name, "b_roundtrip_quant",
        "Bridge round-trip == quantize_frames",
        eq_b, detail_b,
    )

    # Write Stage 0 trace & memh (first trace_frames frames)
    trace_info = axis.StreamInfo(width=width, height=height, frames=trace_frames, fmt="RGB565")
    in_trace_beats = in_beats[:trace_beats_len]

    s0_axis = os.path.join(sdir, "stage0_bridge_out.axis")
    s0_memh = os.path.join(sdir, "stage0_bridge_out.memh")
    axis.write_trace(
        s0_axis, in_trace_beats, trace_info,
        comments=("scene={}".format(name), "stage=stage0_bridge_out", "source={}".format(source_desc)),
        annotate=True,
    )
    axis.write_memh(s0_memh, in_trace_beats)
    _record_file(manifest, out_dir, s0_axis, "axis", len(in_trace_beats))
    _record_file(manifest, out_dir, s0_memh, "memh", len(in_trace_beats))

    # Check (d) readback for stage0
    rb_beats, rb_info = axis.read_trace(s0_axis)
    cmp_a = axis.compare_beats(in_trace_beats, rb_beats, width, height, max_report=3)
    hdr_ok = (rb_info.width == width and rb_info.height == height and rb_info.frames == trace_frames)
    _add_check(
        checks, name, "d_readback_s0_axis",
        "Trace readback: stage0_bridge_out.axis",
        hdr_ok and not cmp_a,
        "match ({} beats, frames={})".format(len(rb_beats), rb_info.frames) if (hdr_ok and not cmp_a)
        else "hdr_ok={} {}".format(hdr_ok, "; ".join(cmp_a[:2])),
    )
    rb_memh = axis.read_memh(s0_memh)
    cmp_m = axis.compare_beats(in_trace_beats, rb_memh, width, height, max_report=3)
    _add_check(
        checks, name, "d_readback_s0_memh",
        "Memh readback: stage0_bridge_out.memh",
        not cmp_m,
        "match ({} words)".format(len(rb_memh)) if not cmp_m else "; ".join(cmp_m[:2]),
    )

    # Write cycle-level VCD for first 4 lines of frame 0 with stalls
    vcd_path = os.path.join(sdir, "frame0_bridge.vcd")
    vcd_beats = min(4 * width, len(in_beats))
    axis.write_vcd(vcd_path, in_beats, max_beats=vcd_beats, stall_prob=0.25, seed=1)
    _record_file(manifest, out_dir, vcd_path, "vcd", vcd_beats)

    # 4-bit chip-pin streams (camera-like DVP timing with a few random href stalls)
    pin_timing = nibble.PinTiming(gap_prob=0.03, seed=7)
    trace_frames_list = frames[:trace_frames]
    pins_meta = {}
    for pin_fmt in ("RGB565", "GRAY8"):
        pins = nibble.frames_to_nibbles(trace_frames_list, fmt=pin_fmt, timing=pin_timing)
        pins_path = os.path.join(sdir, "pins_in_{}.nib".format(pin_fmt.lower()))
        nibble.write_nibble_trace(
            pins_path, pins,
            comments=(
                "scene={}".format(name),
                "width={} height={} frames={} format={}".format(width, height, trace_frames, pin_fmt),
                "nibble_lsb_first=0",
                "timing: " + " ".join(
                    "{}={}".format(k, v) for k, v in sorted(pin_timing.as_dict().items())
                ),
            ),
        )
        _record_file(manifest, out_dir, pins_path, "nib", len(pins))
        if pin_fmt == "RGB565":
            expected_pin_beats = in_trace_beats  # pins carry no LEFT_RAW; in_beats has none
            check_id, label = "h_pins_rgb565", "4-bit pins (RGB565) decode == stage0 beats"
        else:
            expected_pin_beats = nibble.frames_to_gray8_beats(trace_frames_list)
            check_id, label = "h_pins_gray8", "4-bit pins (GRAY8, BT.601 Y) decode == gray8_to565(Y)"
        try:
            dec = nibble.nibbles_to_beats(nibble.read_nibble_trace(pins_path), width, height, fmt=pin_fmt)
            cmp_p = axis.compare_beats(expected_pin_beats, dec, width, height, max_report=3)
        except ValueError as exc:
            cmp_p = ["decode error: {}".format(exc)]
        active = sum(1 for (_n, h, _v) in pins if h)
        _add_check(
            checks, name, check_id, label, not cmp_p,
            "exact ({} beats from {} clocks, {} idle)".format(
                len(expected_pin_beats), len(pins), len(pins) - active
            ) if not cmp_p else "; ".join(cmp_p[:2]),
        )
        pins_meta[pin_fmt] = {
            "file": "{}/{}".format(name, os.path.basename(pins_path)),
            "clocks": len(pins),
            "active": active,
        }

    # Stage 1: spu_gamma_tone for sel 0..3
    for sel in range(4):
        out_beats = gamma_tone.process_stream(in_beats, en_gamma=1, gamma_sel=sel)
        out_frames = bridge.beats_to_frames(out_beats, in_info)

        out_gif = os.path.join(sdir, "output_gamma_sel{}.gif".format(sel))
        out_sprite = os.path.join(sdir, "output_gamma_sel{}_sprite.png".format(sel))
        video_io.save_gif(out_frames, out_gif, fps=12)
        video_io.save_sprite(out_frames, out_sprite)
        _record_file(manifest, out_dir, out_gif, "gif")
        _record_file(manifest, out_dir, out_sprite, "sprite")

        out_trace_beats = out_beats[:trace_beats_len]
        g_axis = os.path.join(sdir, "stage1_gamma_sel{}.axis".format(sel))
        g_memh = os.path.join(sdir, "stage1_gamma_sel{}.memh".format(sel))
        axis.write_trace(
            g_axis, out_trace_beats, trace_info,
            comments=(
                "scene={}".format(name),
                "stage=stage1_gamma_sel{}".format(sel),
                "gamma_sel={} ({})".format(sel, gamma_tone.CURVE_NAMES[sel]),
            ),
            annotate=True,
        )
        axis.write_memh(g_memh, out_trace_beats)
        _record_file(manifest, out_dir, g_axis, "axis", len(out_trace_beats))
        _record_file(manifest, out_dir, g_memh, "memh", len(out_trace_beats))

        # Check (a) framing
        errs_g = axis.check_video_stream(out_beats, width, height)
        _add_check(
            checks, name, "a_stream_gamma_sel{}".format(sel),
            "Stream framing: stage1_gamma_sel{}".format(sel),
            len(errs_g) == 0,
            "0 errors ({} beats)".format(len(out_beats)) if not errs_g else "; ".join(errs_g[:3]),
        )

        # Check (c) re-encode decoded gamma output == gamma beats
        reenc_beats, _ = bridge.frames_to_beats(out_frames)
        cmp_re = axis.compare_beats(out_beats, reenc_beats, width, height, max_report=3)
        _add_check(
            checks, name, "c_reencode_sel{}".format(sel),
            "Re-encode gamma sel{} == gamma beats".format(sel),
            not cmp_re,
            "exact ({} beats)".format(len(out_beats)) if not cmp_re else "; ".join(cmp_re[:2]),
        )

        # Check (d) readback axis & memh
        rb_g, rb_g_info = axis.read_trace(g_axis)
        cmp_ga = axis.compare_beats(out_trace_beats, rb_g, width, height, max_report=3)
        g_hdr_ok = (rb_g_info.width == width and rb_g_info.height == height and rb_g_info.frames == trace_frames)
        _add_check(
            checks, name, "d_readback_sel{}_axis".format(sel),
            "Trace readback: stage1_gamma_sel{}.axis".format(sel),
            g_hdr_ok and not cmp_ga,
            "match ({} beats, frames={})".format(len(rb_g), rb_g_info.frames) if (g_hdr_ok and not cmp_ga)
            else "hdr_ok={} {}".format(g_hdr_ok, "; ".join(cmp_ga[:2])),
        )
        rb_gm = axis.read_memh(g_memh)
        cmp_gm = axis.compare_beats(out_trace_beats, rb_gm, width, height, max_report=3)
        _add_check(
            checks, name, "d_readback_sel{}_memh".format(sel),
            "Memh readback: stage1_gamma_sel{}.memh".format(sel),
            not cmp_gm,
            "match ({} words)".format(len(rb_gm)) if not cmp_gm else "; ".join(cmp_gm[:2]),
        )

        # Check (e) Linear passthrough
        if sel == 0:
            cmp_lin = axis.compare_beats(in_beats, out_beats, width, height, max_report=3)
            _add_check(
                checks, name, "e_linear_passthrough",
                "Linear (sel0) output == input beats",
                not cmp_lin,
                "exact ({} beats)".format(len(out_beats)) if not cmp_lin else "; ".join(cmp_lin[:2]),
            )

        # Check (f) Frame-0 LUT output == per-pixel formula process_pixel
        mismatches_f = []
        for idx in range(frame_px):
            b_in = in_beats[idx]
            b_out = out_beats[idx]
            exp_td = b_in.tdata if (b_in.tuser & axis.TUSER_LEFT_RAW) else gamma_tone.process_pixel(b_in.tdata, sel)
            if b_out.tdata != exp_td:
                mismatches_f.append("(x={},y={}) exp={:04X} got={:04X}".format(
                    idx % width, idx // width, exp_td, b_out.tdata
                ))
                if len(mismatches_f) >= 3:
                    break
        _add_check(
            checks, name, "f_lut_vs_formula_sel{}".format(sel),
            "Frame-0 LUT16 == process_pixel (sel{})".format(sel),
            len(mismatches_f) == 0,
            "exact ({} pixels)".format(frame_px) if not mismatches_f else "; ".join(mismatches_f),
        )

    # Hardware split-screen run (IS_LEFT_RAW for x < split_x)
    split_in_beats, split_info = bridge.frames_to_beats(frames, split_x=split_x)
    split_out_beats = gamma_tone.process_stream(split_in_beats, en_gamma=1, gamma_sel=rec_sel)
    split_out_frames = bridge.beats_to_frames(split_out_beats, split_info)

    split_sprite = os.path.join(sdir, "split_gamma_sel{}_sprite.png".format(rec_sel))
    split_axis = os.path.join(sdir, "split_gamma_sel{}.axis".format(rec_sel))
    video_io.save_sprite(split_out_frames, split_sprite)
    split_trace_beats = split_out_beats[:trace_beats_len]
    axis.write_trace(
        split_axis, split_trace_beats, trace_info,
        comments=(
            "scene={}".format(name),
            "stage=split_gamma_sel{}".format(rec_sel),
            "split_x={}".format(split_x),
            "gamma_sel={} ({})".format(rec_sel, gamma_tone.CURVE_NAMES[rec_sel]),
        ),
        annotate=True,
    )
    _record_file(manifest, out_dir, split_sprite, "sprite")
    _record_file(manifest, out_dir, split_axis, "axis", len(split_trace_beats))

    # Check (a) framing for split output
    errs_sp = axis.check_video_stream(split_out_beats, width, height)
    _add_check(
        checks, name, "a_stream_split",
        "Stream framing: split_gamma_sel{}".format(rec_sel),
        len(errs_sp) == 0,
        "0 errors ({} beats)".format(len(split_out_beats)) if not errs_sp else "; ".join(errs_sp[:3]),
    )

    # Check (d) readback for split axis
    rb_sp, rb_sp_info = axis.read_trace(split_axis)
    cmp_sp = axis.compare_beats(split_trace_beats, rb_sp, width, height, max_report=3)
    sp_hdr_ok = (rb_sp_info.width == width and rb_sp_info.height == height and rb_sp_info.frames == trace_frames)
    _add_check(
        checks, name, "d_readback_split_axis",
        "Trace readback: split_gamma_sel{}.axis".format(rec_sel),
        sp_hdr_ok and not cmp_sp,
        "match ({} beats, frames={})".format(len(rb_sp), rb_sp_info.frames) if (sp_hdr_ok and not cmp_sp)
        else "hdr_ok={} {}".format(sp_hdr_ok, "; ".join(cmp_sp[:2])),
    )

    # Check (g) split left-half unchanged for x < split_x
    left_checked = 0
    left_bad = []
    for f_idx in range(num_frames):
        f_off = f_idx * frame_px
        for y in range(height):
            r_off = f_off + y * width
            for x in range(split_x):
                bi = split_in_beats[r_off + x]
                bo = split_out_beats[r_off + x]
                left_checked += 1
                if not (bi.tuser & axis.TUSER_LEFT_RAW) or bo.tdata != bi.tdata:
                    left_bad.append("(f={},y={},x={}) flag={} in={:04X} out={:04X}".format(
                        f_idx, y, x, bool(bi.tuser & axis.TUSER_LEFT_RAW), bi.tdata, bo.tdata
                    ))
                    if len(left_bad) >= 3:
                        break
            if len(left_bad) >= 3:
                break
        if len(left_bad) >= 3:
            break
    _add_check(
        checks, name, "g_split_left_raw",
        "Split-screen x<{} pixels unchanged (sel{})".format(split_x, rec_sel),
        len(left_bad) == 0,
        "exact ({} left pixels bypassed)".format(left_checked) if not left_bad else "; ".join(left_bad),
    )

    elapsed = time.time() - t0
    return {
        "name": name,
        "source": source_desc,
        "width": width,
        "height": height,
        "frames": num_frames,
        "trace_frames": trace_frames,
        "split_x": split_x,
        "recommended_curve": rec_sel,
        "total_beats": len(in_beats),
        "trace_beats": len(in_trace_beats),
        "pins": pins_meta,
        "pin_timing": pin_timing.as_dict(),
        "elapsed_s": round(elapsed, 3),
    }


def _serve_directory(directory, port):
    abs_dir = os.path.abspath(directory)
    os.chdir(abs_dir)

    class QuietHandler(http.server.SimpleHTTPRequestHandler):
        def log_message(self, format, *args):
            sys.stdout.write("[http] {}\n".format(format % args))

    socketserver.TCPServer.allow_reuse_address = True
    httpd = socketserver.TCPServer(("127.0.0.1", port), QuietHandler)
    print("Serving {} at localhost:{}/tiny_isp_demo.html (Ctrl+C to stop)".format(abs_dir, port))
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped HTTP server.")
    finally:
        httpd.server_close()


def parse_args(argv):
    parser = argparse.ArgumentParser(
        description="Run tiny-isp golden pipeline, generate traces & report, and build offline HTML UI."
    )
    parser.add_argument("--scene", nargs="+", default=None, help="Synthetic scene name(s) to run")
    parser.add_argument("--all-scenes", action="store_true", help="Run all built-in synthetic scenes (default)")
    parser.add_argument("--input", nargs="+", default=None, help="User input video path(s): GIF, PNG dir, or Y4M")
    parser.add_argument("--frames", type=int, default=24, help="Number of frames per scene (default: 24)")
    parser.add_argument("--width", type=int, default=160, help="Frame width (default: 160)")
    parser.add_argument("--height", type=int, default=120, help="Frame height (default: 120)")
    parser.add_argument("--fit", choices=list(video_io.FIT_MODES), default="crop",
                        help="Aspect-ratio handling for --input videos (default: crop)")
    parser.add_argument("--trace-frames", default="2", help="Frames to save in .axis/.memh traces, or 'all' (default: 2)")
    parser.add_argument("--quick", action="store_true", help="Fast smoke test: 1 scene (night_street), 8 frames")
    parser.add_argument("--out", default="out", help="Output directory (default: out)")
    parser.add_argument("--serve", type=int, default=None, help="Serve output directory on this port after build")
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv if argv is not None else sys.argv[1:])
    t_start = time.time()
    try:
        axis.check_frame_size(args.width, args.height)
    except ValueError as exc:
        print("ERROR: {}".format(exc), file=sys.stderr)
        return 2

    if args.trace_frames != "all":
        tf_val = int(args.trace_frames)
        if tf_val < 1:
            print("ERROR: --trace-frames must be >= 1 or 'all'", file=sys.stderr)
            return 2

    out_dir = os.path.abspath(args.out)
    os.makedirs(out_dir, exist_ok=True)

    available = scenes.list_scenes()
    jobs = []  # list of (name, frames, source_desc, rec_sel)

    if args.quick:
        selected = ["night_street"]
        n_frames = 8
        for sname in selected:
            frames = scenes.make_scene(sname, width=args.width, height=args.height, frames=n_frames)
            jobs.append((sname, frames, "synthetic:{}".format(sname), RECOMMENDED_CURVES.get(sname, 1)))
    else:
        run_synth = False
        selected = []
        if args.scene:
            selected = args.scene
            run_synth = True
        elif args.all_scenes or not args.input:
            selected = available
            run_synth = True

        if run_synth:
            for sname in selected:
                if sname not in available:
                    print("ERROR: unknown scene {!r}; available: {}".format(sname, ", ".join(available)),
                          file=sys.stderr)
                    return 2
                frames = scenes.make_scene(sname, width=args.width, height=args.height, frames=args.frames)
                jobs.append((sname, frames, "synthetic:{}".format(sname), RECOMMENDED_CURVES.get(sname, 1)))

        if args.input:
            used_names = set(j[0] for j in jobs)
            for inp in args.input:
                sname = _sanitize_name(inp)
                base_name = sname
                k = 2
                while sname in used_names:
                    sname = "{}_{}".format(base_name, k)
                    k += 1
                used_names.add(sname)
                frames = video_io.load_video(inp, width=args.width, height=args.height,
                                             max_frames=args.frames, fit=args.fit)
                if not frames:
                    print("ERROR: no frames loaded from {}".format(inp), file=sys.stderr)
                    return 2
                jobs.append((sname, frames, "input:{}".format(inp), 1))

    manifest = []
    checks = []
    scenes_meta = []

    print("Running tiny-isp pipeline for {} scene(s) -> {}".format(len(jobs), out_dir))
    for name, frames, source_desc, rec_sel in jobs:
        print("  - {}: {} frames, {}x{}, rec_curve={} ({})...".format(
            name, len(frames), frames[0].size[0], frames[0].size[1],
            rec_sel, gamma_tone.CURVE_NAMES[rec_sel]
        ))
        meta = _process_scene(name, frames, source_desc, rec_sel, args.trace_frames, out_dir, manifest, checks)
        scenes_meta.append(meta)

    passed_count = sum(1 for c in checks if c["pass"])
    failed_count = len(checks) - passed_count
    all_pass = (failed_count == 0)

    report = {
        "all_pass": all_pass,
        "total_checks": len(checks),
        "passed_checks": passed_count,
        "failed_checks": failed_count,
        "trace_frames_arg": args.trace_frames,
        "width": args.width,
        "height": args.height,
        "elapsed_s": round(time.time() - t_start, 3),
        "scenes": scenes_meta,
        "checks": checks,
        "files": manifest,
    }

    report_path = os.path.join(out_dir, "report.json")
    with open(report_path, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=2)

    html_path, html_bytes = build_ui.build_demo_html(out_dir, report=report)
    total_elapsed = time.time() - t_start

    print("\n=== tiny-isp Verification Summary ===")
    for s in scenes_meta:
        s_checks = [c for c in checks if c["scene"] == s["name"]]
        s_pass = sum(1 for c in s_checks if c["pass"])
        s_status = "PASS" if s_pass == len(s_checks) else "FAIL"
        print("  [{}] {:14s}  {}/{} checks  ({:.2f}s)  {} beats/run, {} trace beats".format(
            s_status, s["name"], s_pass, len(s_checks), s["elapsed_s"],
            s["total_beats"], s["trace_beats"]
        ))
    if failed_count:
        print("\nFailed checks:")
        for c in checks:
            if not c["pass"]:
                print("  [FAIL] {} :: {} — {}".format(c["scene"], c["label"], c["detail"]))

    print("\nOverall: {} ({}/{} checks PASS) in {:.2f}s".format(
        "PASS" if all_pass else "FAIL", passed_count, len(checks), total_elapsed
    ))
    print("Report: {}".format(report_path))
    print("HTML UI: {} ({:.2f} MB)".format(html_path, html_bytes / (1024.0 * 1024.0)))

    if not all_pass:
        return 1

    if args.serve is not None:
        _serve_directory(out_dir, args.serve)
    return 0


if __name__ == "__main__":
    sys.exit(main())
