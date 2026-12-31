"""Drive the hardware and all four existing Golden models from the same samples."""

from contextlib import ExitStack
import json
from pathlib import Path
from random import Random

from PIL import Image
from general import axis, bridge, nibble, scenes
from submodules import spu_in_unpack, spu_blc_dpc, spu_wb_gain, spu_3a_stats
from submodules.spu_3a_stats.rtl_vectors import pack_reference


def config(**updates):
    fields = dict(split_demo_en=0, split_x=0, en_blc=1, en_dpc=1,
                  blc_offset=3, dpc_thresh=6, en_wb=1, gain_r=4, gain_g=4,
                  gain_b=4, auto_ae_en=1, ae_target_lo=96, ae_target_hi=160)
    if updates.keys() - fields.keys():
        raise ValueError("Unexpected pipeline configuration")
    fields.update(updates)
    return fields


def sensor_video():
    """Repeatable low/high light scene with a 24-level pedestal and fixed bad pixels."""
    rng = Random(186)
    faults = [(12, 0, (255, 255, 255))]
    for y in range(1, 120):
        for half in (0, 80):
            faults.append((half + rng.randrange(2, 78), y, (rng.choice((0, 255)),) * 3))
    frames = scenes.make_scene("sunset_ball", width=160, height=120, frames=24)
    for index, image in enumerate(frames):
        levels = [24 + min(231, c // 2 if index < 12 else c * 2) for c in range(256)]
        frame = image.point(levels * 3)
        for x, y, color in faults:
            frame.putpixel((x, y), color)
        yield frame


def edge_frames():
    """Back-to-back register changes and both signed AE clamps on 4x4 input."""
    for color, count in [("black", 9), ("white", 18)]:
        # Keep white saturated even at -8, or the loop settles before the clamp.
        gain = 15 if color == "white" else 4
        for _ in range(count):
            yield Image.new("RGB", (4, 4), color), config(
                blc_offset=0, gain_r=gain, gain_g=gain, gain_b=gain)
    img = Image.new("RGB", (4, 4))
    img.putdata([(0, 0, 0), (255, 255, 255), (64, 128, 8), (255, 0, 0)] * 4)
    for cfg in (config(split_demo_en=1, split_x=255),
                config(split_demo_en=1, split_x=2, auto_ae_en=0),
                config(en_blc=0, en_dpc=0, en_wb=0, auto_ae_en=0),
                config(split_demo_en=1, split_x=1, en_blc=0, dpc_thresh=0),
                config(blc_offset=31, en_dpc=0, gain_r=15, gain_g=15, gain_b=15),
                config(blc_offset=0, dpc_thresh=31, auto_ae_en=0, gain_r=0, gain_g=15, gain_b=1),
                config(en_blc=0, en_dpc=0, gain_r=15, gain_g=0, gain_b=14, ae_target_hi=255),
                config(en_wb=0, ae_target_lo=0, ae_target_hi=0),
                config(ae_target_lo=255, ae_target_hi=255)):
        yield img, cfg


def _source(frame, mode, index):
    """The first sample of each pin frame is VSYNC, then its first nibble."""
    if mode == "otu":
        # Deliberately set stale LEFT_RAW on OTU input. Stage 0 owns this bit.
        beats, _ = bridge.frames_to_beats([frame], split_x=frame.width)
        return beats
    low = int(mode == "gray8")
    timing = nibble.PinTiming(vsync_width=1, v_back=0, h_blank=0,
                              href_pol=low, vsync_pol=low, gap_prob=0.025, seed=index+7)
    pins = nibble.frames_to_nibbles([frame], fmt=mode.upper(), nibble_lsb_first=low,
                                     timing=timing)
    first = next(i for i, sample in enumerate(pins) if sample[1] ^ low)
    del pins[1:first]  # the testbench schedules exactly 96 blank clocks
    return pins


def reference(source, mode, width, height, cfg, prev):
    """Advance one whole frame. Only the preceding result is available to WB."""
    if mode not in ("rgb565", "gray8", "otu"):
        raise ValueError("Expected rgb565, gray8 or otu")
    low = int(mode == "gray8")
    otu = int(mode == "otu")
    unpack = spu_in_unpack.process_stream(
        None if otu else source, width, height, low, low,
        cfg["split_demo_en"], cfg["split_x"], ov_mode=otu,
        otu_beats=source if otu else None, href_pol=low, vsync_pol=low)
    if len(unpack) != width * height:
        raise ValueError("Expected one complete frame")
    blc = spu_blc_dpc.process_stream(unpack, width, cfg["en_blc"], cfg["en_dpc"],
                                     cfg["blc_offset"], cfg["dpc_thresh"])
    wb = spu_wb_gain.process_stream(blc, cfg["en_wb"], cfg["gain_r"], cfg["gain_g"],
                                     cfg["gain_b"], prev, cfg["auto_ae_en"])
    row = spu_3a_stats.analyze_frame(wb, width, height, cfg["ae_target_lo"],
                                     cfg["ae_target_hi"], prev, cfg["auto_ae_en"])
    return unpack, blc, wb, row


def _pack(cfg, row):
    header = 0
    for key, bits in (("split_demo_en", 1), ("split_x", 8), ("en_blc", 1),
                      ("en_dpc", 1), ("blc_offset", 5), ("dpc_thresh", 5),
                      ("en_wb", 1), ("gain_r", 4), ("gain_g", 4), ("gain_b", 4)):
        if not 0 <= cfg[key] < (1 << bits):
            raise ValueError(f"Invalid {key}")
        header = (header << bits) | cfg[key]
    return (header << 235) | pack_reference(cfg, row)


def _write_beats(stream, beats):
    stream.writelines(f"{(b.tlast << 18) | (b.tuser << 16) | b.tdata:05X}\n" for b in beats)


def write_vectors(directory, mode, cases, built_in=True):
    """The pin stream excludes the inter-frame clocks inserted by the bench."""
    root = Path(directory)
    root.mkdir(parents=True, exist_ok=True)
    rows = []
    total = prev = 0
    with ExitStack() as stack:
        streams = {k: stack.enter_context((root / (k + ".memh")).open(
            "w", encoding="ascii", newline="\n"))
            for k in ("source", "unpack", "blc", "wb", "frames")}
        for index, (frame, cfg) in enumerate(cases):
            if not rows:
                width, height = frame.size
            elif frame.size != (width, height):
                raise ValueError("Frame dimensions changed during a simulation")
            source = _source(frame, mode, index)
            unpack, blc, wb, row = reference(source, mode, width, height, cfg, prev)
            if mode == "otu":
                _write_beats(streams["source"], source)
            else:
                streams["source"].writelines(f"{(p << 2) | (h << 1) | v:02X}\n"
                                              for p, h, v in source)
            for key, data in (("unpack", unpack), ("blc", blc), ("wb", wb)):
                _write_beats(streams[key], data)
            streams["frames"].write(f"{_pack(cfg, row):068X}\n")
            rows.append(dict(row, frame=index, config=cfg, source_words=len(source)))
            total += len(source)
            prev = row["stats"]["next_ae_delta"]
    if not rows:
        raise ValueError("No frames for simulation")
    result = dict(width=width, height=height, mode=mode, built_in=built_in,
                  samples=total, frames=rows)
    (root / "config.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    return result
