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
from submodules.otu_dvp_rx import dvp_to_beats
from submodules.otu_motion_guard import compute_quadrant_signature, detect_motion
from submodules.spu_gamma_tone import gamma_tone
from submodules import spu_in_unpack, spu_blc_dpc, spu_wb_gain, spu_3a_stats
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


def _space_frames(pins):
    """Pad only frame boundaries in the shared active-high pin trace.

    Direct mode uses one clock per tuple. With 95 intervening idle tuples
    the next VSYNC rises at least 96 clocks after the last active nibble.
    The same trace also meets this limit on the slower camera path.
    """
    idle = None
    for n, h, v in pins:
        if v and idle is not None:
            for _ in range(95 - idle):
                yield 0, 0, 0
            idle = None
        elif h:
            idle = 0
        elif idle is not None:
            idle += 1
        yield n, h, v


def _check_otu(name, pin_fmt, pins, expected, info, out_dir, manifest, checks):
    """Check the camera receiver and motion guard on the saved pin trace."""
    gray = int(pin_fmt == "GRAY8")
    prefix = "otu_" + pin_fmt.lower()
    path = os.path.join(out_dir, name, prefix)
    # Rising PCLK edge at sample offset 3, one sample per six clk_opp cycles.
    samples = ((n, h, v, p) for n, h, v in pins for p in (0, 0, 0, 1, 1, 1))
    beats = dvp_to_beats(samples, info.width, info.height, fmt_gray8=gray)
    errors = axis.compare_beats(expected, beats, info.width, info.height, max_report=3)
    errors.extend(axis.check_video_stream(beats, info.width, info.height))
    axis.write_trace(path + ".axis", beats, info, comments=("input=" + pin_fmt,), annotate=True)
    axis.write_memh(path + ".memh", beats)
    for ext in ("axis", "memh"):
        _record_file(manifest, out_dir, path + "." + ext, ext, len(beats))
    recovered, header = axis.read_trace(path + ".axis")
    if header != info or recovered != beats or axis.read_memh(path + ".memh") != beats:
        errors.append("OTU tap readback failed")
    _add_check(checks, name, "i_rx_" + pin_fmt.lower(), "OTU DVP receiver " + pin_fmt,
               not errors, "; ".join(errors[:2]) if errors else "{} exact beats".format(len(beats)))

    motion = []
    previous = None
    ok = True
    frame_size = info.width * info.height
    for offset in range(0, len(beats), frame_size):
        frame = beats[offset:offset + frame_size]
        signature = compute_quadrant_signature(frame, info.width, info.height)
        hit = detect_motion(previous, signature)
        delta = None if previous is None else max(abs(a - b) for a, b in zip(previous, signature))
        ok = ok and len(signature) == 4 and all(0 <= v <= 255 * 16 for v in signature)
        ok = ok and hit == (delta is not None and delta >= 64)
        motion.append({"signature": signature, "max_delta": delta, "motion_hit": hit})
        previous = signature
    ok = ok and len(motion) == info.frames
    _add_check(checks, name, "j_guard_" + pin_fmt.lower(), "OTU motion guard " + pin_fmt,
               ok, "{} frames, {} hits, threshold 4 gray levels".format(
                   len(motion), sum(row["motion_hit"] for row in motion)))
    return motion


def _process_scene(name, frames, source_desc, rec_sel, trace_frames_arg, out_dir, manifest, checks,
                   wb_gain, blc_cfg):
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

    # Both sides of the comparison start with the same RGB565 quantization.
    in_beats, in_info = bridge.frames_to_beats(frames)
    bridge_decoded = bridge.beats_to_frames(in_beats, in_info)
    input_gif = os.path.join(sdir, "input.gif")
    input_sprite = os.path.join(sdir, "input_sprite.png")
    video_io.save_gif(bridge_decoded, input_gif, fps=12)
    video_io.save_sprite(bridge_decoded, input_sprite)
    _record_file(manifest, out_dir, input_gif, "gif")
    _record_file(manifest, out_dir, input_sprite, "sprite")

    # Stage 0: frames -> AXI4-Stream beats (RGB565)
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

    def save_stage(stage, key, label, beats, config, module=None):
        trace = beats[:trace_beats_len]
        stem = os.path.join(sdir, stage)
        axis.write_trace(stem + ".axis", trace, trace_info,
                         comments=("stage=spu_" + (module or stage.split("_", 1)[1]), config))
        axis.write_memh(stem + ".memh", trace)
        for ext in ("axis", "memh"):
            _record_file(manifest, out_dir, stem + "." + ext, ext, len(trace))
        errors = axis.check_video_stream(beats, width, height)
        aligned = len(beats) == len(in_beats) and all(
            a.tuser == b.tuser and a.tlast == b.tlast for a, b in zip(in_beats, beats))
        _add_check(checks, name, key + "_framing", label + " preserves SOF, EOL and LEFT_RAW",
                   aligned and not errors, "; ".join(errors[:2]) or "{} pixels".format(len(beats)))
        readback, header = axis.read_trace(stem + ".axis")
        _add_check(checks, name, key + "_readback", label + " trace and MEMH round-trip",
                   header == trace_info and readback == trace and axis.read_memh(stem + ".memh") == trace,
                   "{} pixels, {}".format(len(trace), config))

    # Exercise the direct input with the saved pin clocks. The bridge remains
    # an independent RGB565 reference and preserves the existing Tap 0 files.
    pin_timing = nibble.PinTiming(gap_prob=0.03, seed=7)
    trace_frames_list = frames[:trace_frames]
    pins_meta = {}
    otu_meta = {}
    for pin_fmt in ("RGB565", "GRAY8"):
        pins = nibble.frames_to_nibbles(trace_frames_list, fmt=pin_fmt, timing=pin_timing)
        pins_path = os.path.join(sdir, "pins_in_{}.nib".format(pin_fmt.lower()))
        nibble.write_nibble_trace(
            pins_path, _space_frames(pins),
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
        gray = int(pin_fmt == "GRAY8")
        pins = nibble.read_nibble_trace(pins_path)
        dec = spu_in_unpack.process_stream(pins, width, height, fmt_gray8=gray)
        expected_pin_beats = nibble.frames_to_gray8_beats(trace_frames_list) if gray else in_trace_beats
        cmp_p = axis.compare_beats(expected_pin_beats, dec, width, height, max_report=3)
        active = sum(1 for (_n, h, _v) in pins if h)
        _add_check(
            checks, name, "h_pins_" + pin_fmt.lower(), "spu_in_unpack " + pin_fmt + " pin replay", not cmp_p,
            "exact ({} beats from {} clocks, {} idle)".format(
                len(expected_pin_beats), len(pins), len(pins) - active
            ) if not cmp_p else "; ".join(cmp_p[:2]),
        )
        otu_meta[pin_fmt] = _check_otu(
            name, pin_fmt, pins, expected_pin_beats, trace_info, out_dir, manifest, checks,
        )
        pins_meta[pin_fmt] = {
            "file": "{}/{}".format(name, os.path.basename(pins_path)),
            "clocks": len(pins),
            "active": active,
        }
        del pins
        # The trace limit controls disk usage only. Keep the rest of the video
        # on the same direct path, building at most one more frame of pins at a time.
        for frame in frames[trace_frames:]:
            clocks = nibble.frames_to_nibbles([frame], fmt=pin_fmt, timing=pin_timing)
            dec.extend(spu_in_unpack.process_stream(clocks, width, height, fmt_gray8=gray))
        save_stage("stage0_in_unpack_" + pin_fmt.lower(), "unpack_" + pin_fmt.lower(),
                   "Unpack " + pin_fmt, dec, "ov_mode=0 input_format=" + pin_fmt +
                   " nibble_lsb_first=0 split_demo_en=0", module="in_unpack")
        if gray:
            gray_gif = os.path.join(sdir, "stage0_in_unpack_gray8.gif")
            video_io.save_gif(bridge.beats_to_frames(dec, in_info), gray_gif, fps=12)
            _record_file(manifest, out_dir, gray_gif, "gif")
        else:
            _add_check(checks, name, "unpack_full", "Direct RGB565 matches bridge on every frame",
                       dec == in_beats, "{} pixels".format(len(dec)))
            in_beats = dec
        del dec

    # Stages 1 and 2. Keep the existing bridge and gamma trace names for DV.
    blc_desc = ("en_blc={en_blc} en_dpc={en_dpc} blc_offset={blc_offset} "
                "dpc_thresh={dpc_thresh}").format(**blc_cfg)

    def stage1(beats):
        if blc_cfg["en_blc"] or blc_cfg["en_dpc"]:
            return spu_blc_dpc.process_stream(beats, width, **blc_cfg)
        return beats

    blc_beats = stage1(in_beats)
    save_stage("stage1_blc_dpc", "blc_dpc", "BLC/DPC", blc_beats, blc_desc)
    wb_cfg = dict(gain_r=wb_gain[0], gain_g=wb_gain[1], gain_b=wb_gain[2])
    wb_beats = spu_wb_gain.process_stream(blc_beats, **wb_cfg)
    wb_desc = "gain_r={} gain_g={} gain_b={}".format(*wb_gain)
    save_stage("stage2_wb_gain", "wb", "WB", wb_beats, wb_desc)

    # Hardware Stage 3. Linear exposes the combined output of the enabled stages.
    for sel in range(4):
        out_beats = gamma_tone.process_stream(wb_beats, en_gamma=1, gamma_sel=sel)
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
                blc_desc,
                wb_desc,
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
            cmp_lin = axis.compare_beats(wb_beats, out_beats, width, height, max_report=3)
            _add_check(
                checks, name, "e_linear_passthrough",
                "Linear (sel0) output == WB beats",
                not cmp_lin,
                "exact ({} beats)".format(len(out_beats)) if not cmp_lin else "; ".join(cmp_lin[:2]),
            )

        # Check (f) Frame-0 LUT output == per-pixel formula process_pixel
        mismatches_f = []
        for idx in range(frame_px):
            b_in = wb_beats[idx]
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

    # On the OTU path the input is already packed. SPLIT_X counts pairs of
    # columns, while split_x in the viewer counts individual pixels.
    split_in_beats = spu_in_unpack.process_stream(None, width, height, ov_mode=1, otu_beats=in_beats,
                                                split_demo_en=1, split_x=split_x // 2)
    split_ok = all(b.tdata == src.tdata and b.tlast == src.tlast and
                   b.tuser == (src.tuser | (axis.TUSER_LEFT_RAW if i % width < split_x else 0))
                   for i, (b, src) in enumerate(zip(split_in_beats, in_beats)))
    _add_check(checks, name, "unpack_otu", "OTU route and split tags",
               len(split_in_beats) == len(in_beats) and split_ok,
               "SPLIT_X={} boundary={} px".format(split_x // 2, split_x))
    split_blc = stage1(split_in_beats)
    split_wb = spu_wb_gain.process_stream(split_blc, **wb_cfg)

    # The 3A tap observes every post-WB frame independently of gamma and trace length.
    # Keep feedback off so the selected WB gains stay fixed during playback.
    stats_cfg = dict(ae_target_lo=96, ae_target_hi=160, prev_ae_delta=0, auto_ae_en=0)
    stats_data = {
        "width": width, "height": height, "split_x": split_x, "config": stats_cfg,
        "frames": spu_3a_stats.analyze_stream(wb_beats, width, height, **stats_cfg),
        "split_frames": spu_3a_stats.analyze_stream(split_wb, width, height, **stats_cfg),
    }
    stats_path = os.path.join(sdir, "stage2_3a_stats.json")
    with open(stats_path, "w", encoding="utf-8") as f:
        json.dump(stats_data, f, indent=2)
    _record_file(manifest, out_dir, stats_path, "json")
    for key, active_width in (("frames", width), ("split_frames", width - split_x)):
        expected_n = (active_width // 2) * (height // 2)
        counts = [row["accumulators"]["n"] for row in stats_data[key]]
        _add_check(checks, name, "stats_samples_" + key, "3A sample count for " + key,
                   counts == [expected_n] * num_frames,
                   "expected {} per frame across {} frames, observed {}".format(
                       expected_n, num_frames, sorted(set(counts))))
    # Only the first processed column can see a different (raw) left neighbor.
    def split_matches(i, src, corrected, out):
        x = i % width
        if x < split_x:
            return corrected == src and out == src
        if x == split_x and blc_cfg["en_dpc"] and blc_cfg["en_blc"] and blc_cfg["blc_offset"]:
            return (corrected[1:] == src[1:] and out[1:] == src[1:] and
                    out.tdata == spu_wb_gain.process_pixel(corrected.tdata, **wb_cfg))
        return corrected == blc_beats[i] and out == wb_beats[i]

    split_ok = len(split_in_beats) == len(split_blc) == len(split_wb) and all(
        split_matches(i, *triple) for i, triple in enumerate(zip(split_in_beats, split_blc, split_wb)))
    _add_check(checks, name, "wb_split", "Split bypass and processed neighbors",
               split_ok, "split_x={} across {} frames".format(split_x, num_frames))
    split_out_beats = gamma_tone.process_stream(split_wb, en_gamma=1, gamma_sel=rec_sel)
    split_out_frames = bridge.beats_to_frames(split_out_beats, in_info)

    split_sprite = os.path.join(sdir, "split_gamma_sel{}_sprite.png".format(rec_sel))
    split_axis = os.path.join(sdir, "split_gamma_sel{}.axis".format(rec_sel))
    video_io.save_sprite(split_out_frames, split_sprite)
    split_trace_beats = split_out_beats[:trace_beats_len]
    axis.write_trace(
        split_axis, split_trace_beats, trace_info,
        comments=(
            "scene={}".format(name),
            "stage=split_gamma_sel{}".format(rec_sel),
            blc_desc,
            wb_desc,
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
        "blc_dpc": blc_cfg,
        "wb_gain": list(wb_gain),
        "stats_file": os.path.relpath(stats_path, out_dir).replace("\\", "/"),
        "total_beats": len(in_beats),
        "trace_beats": len(in_trace_beats),
        "pins": pins_meta,
        "otu": otu_meta,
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
    parser.add_argument("--en-blc", type=int, choices=(0, 1), default=0,
                        help="Enable Stage 1 black-level subtraction (demo default: off)")
    parser.add_argument("--en-dpc", type=int, choices=(0, 1), default=0,
                        help="Enable Stage 1 horizontal spike repair (demo default: off)")
    parser.add_argument("--blc-offset", type=int, choices=range(32), metavar="0..31", default=0)
    parser.add_argument("--dpc-thresh", type=int, choices=range(32), metavar="0..31", default=6)
    parser.add_argument("--wb-gain", type=int, nargs=3, metavar=("R", "G", "B"),
                        default=(4, 4, 4), choices=range(16),
                        help="Q2.2 RGB gain codes 0..15 applied before gamma (default: 4 4 4)")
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
    blc_cfg = dict(en_blc=args.en_blc, en_dpc=args.en_dpc,
                   blc_offset=args.blc_offset, dpc_thresh=args.dpc_thresh)

    print("Running tiny-isp pipeline for {} scene(s) -> {}".format(len(jobs), out_dir))
    for name, frames, source_desc, rec_sel in jobs:
        if args.en_blc or args.en_dpc or tuple(args.wb_gain) != (4, 4, 4):
            rec_sel = gamma_tone.GAMMA_LINEAR
        print("  - {}: {} frames, {}x{}, rec_curve={} ({})...".format(
            name, len(frames), frames[0].size[0], frames[0].size[1],
            rec_sel, gamma_tone.CURVE_NAMES[rec_sel]
        ))
        meta = _process_scene(name, frames, source_desc, rec_sel, args.trace_frames, out_dir,
                              manifest, checks, wb_gain=args.wb_gain, blc_cfg=blc_cfg)
        scenes_meta.append(meta)

    passed_count = sum(1 for c in checks if c["pass"])
    failed_count = len(checks) - passed_count
    all_pass = (failed_count == 0)

    report = {
        "output_dir": os.path.normpath(args.out).replace(os.sep, "/"),
        "fit": args.fit,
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
