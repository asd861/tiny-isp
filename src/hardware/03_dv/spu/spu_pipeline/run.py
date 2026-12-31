"""Verify all four SPU RTL blocks on one stream and export actual stage captures."""

import argparse
import csv
import json
import os
from pathlib import Path
import re
import subprocess
import sys

HERE = Path(__file__).resolve().parent
HW = HERE.parents[2]
SW = HW.parent / "software"
RTL = HW / "01_rtl"
WORK = HERE / "work"
TOP = RTL / "spu/spu_pipeline/spu_pipeline.v"
sys.path.insert(0, str(SW))
sys.path.insert(0, str(HERE.parent))

from general.video_io import load_video
from submodules.spu_pipeline.vectors import config, edge_frames, sensor_video, write_vectors
from submodules.spu_pipeline.viewer import build_viewer
from rtl_coverage import lint


def run(log, cmd, markers=(), cwd=WORK):
    log.write("$ " + subprocess.list2cmdline(cmd) + "\n")
    log.flush()
    proc = subprocess.run(cmd, input=b"", cwd=cwd, timeout=600,
                          env=dict(os.environ, TMP=str(WORK), TEMP=str(WORK), TMPDIR=str(WORK)),
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    text = proc.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
    log.write(text)
    log.flush()
    print(text, end="", flush=True)
    proc.check_returncode()
    if re.search(r"\b(?:warning|error|fatal):", text, re.I) or any(s not in text for s in markers):
        raise RuntimeError(f"Unexpected diagnostics or incomplete simulation. See {log.name}")
    return text


def pipeline_sources():
    """Use the five entries from the team file list that form this DUT."""
    modules = ("spu_in_unpack", "spu_blc_dpc", "spu_wb_gain", "spu_3a_stats", "spu_pipeline")
    expected = {f"spu/{name}/{name}.v" for name in modules}
    paths = (RTL / "filelist.f").read_text(encoding="utf-8").splitlines()
    files = [line.strip() for line in paths if line.strip() in expected]
    if len(files) != len(expected) or set(files) != expected:
        raise ValueError("Missing or duplicate pipeline RTL entry in 01_rtl/filelist.f")
    return files


def check_top():
    files = [RTL / name for name in pipeline_sources()]
    with (WORK / "lint.log").open("w", encoding="utf-8") as log:
        passed, text = lint(TOP, files)
        log.write(text)
        if not passed:
            raise RuntimeError(text)
        run(log, ["iverilog", "-g2005", "-gstrict-expr-width", "-gstrict-ca-eval",
                  "-Wall", "-Wimplicit", "-Wportbind", "-Wselect-range", "-Wtimescale",
                  "-s", TOP.stem, "-t", "null", *pipeline_sources()], cwd=RTL)
        log.write("PASS pipeline top: strict Icarus and pyslang, all connected instances\n")
    print("PASS pipeline top lint", flush=True)


def simulate(log, top, args, markers, *, cwd=WORK, **params):
    binary = str(WORK / (top + ".vvp"))
    overrides = [f"-P{top}.{k}={v}" for k, v in params.items()]
    run(log, ["iverilog", "-g2012", "-Wall", "-s", top, "-o", binary, *overrides,
              *pipeline_sources(), str(HERE / (top + ".sv"))], cwd=RTL)
    return run(log, ["vvp", binary, *args], markers, cwd=cwd)


def compare_files(left, right):
    # Hex case and LF/CRLF are not part of the transfer.
    with left.open("rb") as a, right.open("rb") as b:
        count = 0
        for line in a:
            count += 1
            if line.strip().lower() != b.readline().strip().lower():
                raise ValueError(f"Mismatch at transfer {count-1}: {left} vs {right}")
        if not count or b.readline():
            raise ValueError(f"Transfer count mismatch: {left} vs {right}")
    return count


def verify_capture(folder, cfg):
    """Check files independently of the SV checks so the viewer uses complete captures."""
    frames = cfg["frames"]
    pixels = cfg["width"] * cfg["height"] * len(frames)
    for stage in ("unpack", "blc", "wb"):
        count = compare_files(folder / (stage + ".memh"), folder / ("rtl_" + stage + ".memh"))
        if count != pixels:
            raise ValueError(f"Truncated {stage} capture")
    with (folder / "timing.csv").open(encoding="ascii", newline="") as stream:
        times = [dict((k, int(v)) for k, v in row.items()) for row in csv.DictReader(stream)]
    stats = (folder / "rtl_stats.memh").read_text(encoding="ascii").split()
    if len(times) != len(frames) or len(stats) != len(frames):
        raise ValueError("Expected one 3A result per frame")
    for i, (timing, word, row) in enumerate(zip(times, stats, frames)):
        registers = row["registers"]
        expected = "".join(f"{registers[f'0x{addr:02X}']:02x}" for addr in range(17, 23))
        expected += f"{registers['0x17']:x}"
        if (word.lower() != expected or timing["frame"] != i or
                timing["mean_y"] != row["stats"]["ae_mean"] or
                timing["next_delta"] != row["stats"]["next_ae_delta"] or
                not timing["last_source"] <= timing["last_wb"] < timing["c0"] or
                timing["c56"] - timing["c0"] != 56 or
                (i and times[i-1]["c56"] > timing["wb_input_sof"])):
            raise ValueError(f"Bad exposure or timing in {folder}, frame {i}")
    return min((b["wb_input_sof"] - a["c56"] for a, b in zip(times, times[1:])), default=None)


def replay(log, folder, mode, cases, seed, built_in=True):
    print(f"Checking {folder.name}: {mode}, seed {seed}", flush=True)
    cfg = write_vectors(folder, mode, cases, built_in=built_in)
    frames = len(cfg["frames"])
    text = simulate(log, "tb_spu_pipeline", ["+dir=" + folder.as_posix(), f"+seed={seed}"],
                    ["PASS pipeline replay:", "PASS pipeline timing:", f"PASS WB/3A SOF assertions: pairs={frames}"],
                    WIDTH=cfg["width"], HEIGHT=cfg["height"], FRAMES=frames,
                    SAMPLES=cfg["samples"], OTU=int(mode == "otu"), GRAY=int(mode == "gray8"))
    timing = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", text)}
    timing["min_wb_margin"] = verify_capture(folder, cfg)
    return timing


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, help="Optional local video or still for RGB565 replay")
    args = parser.parse_args(argv)
    root = SW / "out" / ("pipeline_input" if args.input else "pipeline")
    if args.input and (root.resolve() == args.input.resolve() or
                       root.resolve() in args.input.resolve().parents):
        parser.error("Choose input outside the pipeline output directory")
    WORK.mkdir(parents=True, exist_ok=True)
    check_top()
    summary = {}
    name = "input.log" if args.input else "sim.log"
    with (WORK / name).open("w", encoding="utf-8") as log:
        if args.input:
            images = load_video(str(args.input), 160, 120, max_frames=24)
            base = config(blc_offset=0)
        else:
            images = list(sensor_video())
            base = config()
            simulate(log, "tb_pipeline_limits", ["+waves", "+max_frame"],
                     ["PASS pipeline recovery:", "PASS 4x4 pipeline:", "PASS 1020x1020 pipeline:",
                      "PASS pipeline limits:"])
            summary["edges"] = replay(log, root / "edges", "otu", edge_frames(), 42)
            gray = config(split_demo_en=1, split_x=40, gain_r=3, gain_g=4, gain_b=6)
            summary["gray8"] = replay(log, root / "gray8", "gray8",
                                      ((images[i], gray) for i in (0, 11, 12, 23)), 2026)
        summary["rgb565"] = replay(log, root / "rgb565", "rgb565",
                                   ((image, base) for image in images), 42, not args.input)
        if not args.input:
            summary["otu"] = replay(log, root / "otu", "otu", ((image, base) for image in images), 7)
            for stage in ("unpack", "blc", "wb", "stats"):
                path = "rtl_" + stage + ".memh"
                compare_files(root / "rgb565" / path, root / "otu" / path)
            msg = "PASS direct RGB565 / OTU: all three pixel streams and frame results match"
            log.write(msg + "\n")
            print(msg, flush=True)
        page = build_viewer(root / "rgb565")
        (root / "results.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        log.write(f"PASS pipeline: {page}\n")
    print("Simulation log:", WORK / name)
    print("PASS pipeline:", page, flush=True)


if __name__ == "__main__":
    main()
