"""Exercise the 3A RTL with directed, post-WB replay and closed-loop benches."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

HERE = Path(__file__).resolve().parent
HW = HERE.parents[2]
SW = HW.parent / "software"
RTL = HW / "01_rtl/spu/spu_3a_stats/spu_3a_stats.v"
WB = HW / "01_rtl/spu/spu_wb_gain/spu_wb_gain.v"
WORK = HERE / "work"
VECTORS = SW / "out/stats_rtl"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sweep", action="store_true",
                        help="Only run the full RGB565 sample and clipping-count sweeps")
    sweep = parser.parse_args().sweep
    sys.path.insert(0, str(SW))
    from submodules.spu_3a_stats import feedback_vectors, rtl_vectors

    WORK.mkdir(exist_ok=True)
    env = dict(os.environ, TMP=str(WORK), TEMP=str(WORK), TMPDIR=str(WORK))
    with (WORK / ("sweep.log" if sweep else "sim.log")).open("w", encoding="utf-8") as log:
        def run(command, markers=()):
            log.write("$ " + subprocess.list2cmdline(command) + "\n")
            proc = subprocess.run(command, cwd=WORK, env=env, input=b"", timeout=300,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            text = proc.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
            log.write(text)
            log.flush()
            print(text, end="", flush=True)
            proc.check_returncode()
            if re.search(r"\b(?:warning|error|fatal):", text, re.I):
                raise RuntimeError(f"Diagnostics in {log.name}")
            for marker in markers:
                if marker not in text:
                    raise RuntimeError(f"Incomplete simulation, missing {marker}")

        def simulate(top, args, markers, extra=()):
            binary = top + ("_sweep.vvp" if sweep else ".vvp")
            run(["iverilog", "-g2012", "-Wall", "-s", top, "-o", binary,
                 *extra, str(RTL), str(HERE / (top + ".sv"))])
            run(["vvp", binary, *args], markers)

        run(["iverilog", "-g2005", "-gstrict-expr-width", "-Wall", "-s",
             "spu_3a_stats", "-t", "null", str(RTL)])
        if sweep:
            from submodules.spu_3a_stats.sweep_vectors import write_sweep
            folder = VECTORS / "sweep"
            pixels, frames = write_sweep(folder, seed=42)
            simulate("tb_spu_3a_stats", ["+prefix=" + (folder / "replay").as_posix(),
                     f"+pixels={pixels}", f"+frames={frames}", "+seed=42"],
                     ["PASS stats increments:", "PASS stats holds:", "PASS stats ratios:",
                      "PASS Golden replay:", "PASS random timing:"],
                     ["-DSTATS_SWEEP", "-I", str(HERE)])
            print("Log:", log.name)
            return
        simulate("tb_stats_limits", ["+waves", "+max_frame", "+overflow"],
                 ["PASS stats timing:", "PASS stats reset:", "PASS stats boundaries:",
                  "PASS stats overflow:", "PASS 1020x1020", "PASS stats limits:"])
        seed = 42
        pixels, frames = rtl_vectors.write_rtl_vectors(VECTORS, seed)
        simulate("tb_spu_3a_stats", ["+prefix=" + (VECTORS / "replay").as_posix(),
                 f"+pixels={pixels}", f"+frames={frames}", f"+seed={seed}", "+comparator"],
                 ["PASS Golden replay:", "PASS random timing:", "PASS isolated comparator:"])
        feedback = VECTORS / "feedback"
        pixels, frames = feedback_vectors.write_vectors(feedback)
        simulate("tb_wb_stats", ["+vectors=" + feedback.as_posix(), f"+seed={seed}"],
                 ["PASS WB+3A feedback:"], [f"-Ptb_wb_stats.PIXELS={pixels}",
                                            f"-Ptb_wb_stats.FRAMES={frames}", str(WB)])
        wave = WORK / "stats_limits.vcd"
        if not wave.is_file() or not wave.stat().st_size:
            raise RuntimeError("Missing directed-test waveform")
        print("Log:", WORK / "sim.log")
        print("Waveform:", wave)


if __name__ == "__main__":
    main()
