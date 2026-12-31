"""Build Stage 0 with Icarus, run directed checks and compare every Golden word."""

import argparse
import os
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
HW = HERE.parents[2]
SW = HW.parent / "software"
WORK = HERE / "work"
VECTORS = SW / "out/unpack_rtl"
RTL = HW / "01_rtl/spu/spu_in_unpack/spu_in_unpack.v"
BLC = HW / "01_rtl/spu/spu_blc_dpc/spu_blc_dpc.v"
TOP = "tb_spu_in_unpack"


def main():
    sys.path.insert(0, str(SW))
    from submodules.spu_in_unpack.rtl_vectors import write_rtl_vectors, write_extended_vectors

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--extended", action="store_true")
    extended = parser.parse_args().extended
    vectors = SW / "out/unpack_extended" if extended else VECTORS

    WORK.mkdir(exist_ok=True)
    env = dict(os.environ, TMP=str(WORK), TEMP=str(WORK), TMPDIR=str(WORK))
    with (WORK / ("extended.log" if extended else "sim.log")).open("w", encoding="utf-8") as log:
        def report(text):
            log.write(text)
            log.flush()
            print(text, end="", flush=True)

        def run(command):
            # Icarus on Windows needs a valid stdin handle.
            proc = subprocess.run(command, input=b"", cwd=WORK, env=env, timeout=600,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            text = proc.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
            report(text)
            proc.check_returncode()
            if "WARNING:" in text.upper() or "ERROR:" in text.upper():
                raise RuntimeError(f"Unexpected diagnostics in {log.name}")
            return text

        def bench(top, marker, args=(), params=None, extra=()):
            overrides = [f"-P{top}.{key}={value}" for key, value in (params or {}).items()]
            binary = top + ("_extended.vvp" if extended else ".vvp")
            run(["iverilog", "-g2012", "-Wall", "-s", top, "-o", binary,
                 *overrides, str(RTL), *extra, str(HERE / (top + ".sv"))])
            result = run(["vvp", binary, *args])
            if extended and params.get("SWEEP_SPLIT") and "PASS OTU sweep:" not in result:
                raise RuntimeError("Missing OTU coverage")
            if marker not in result or "ERROR:" in result or "WARNING:" in result:
                raise RuntimeError(f"Incomplete or invalid simulation of {top}")

        run(["iverilog", "-g2005", "-Wall", "-s", "spu_in_unpack", "-t", "null", str(RTL)])
        if not extended:
            bench("tb_unpack_protocol", "PASS unpack protocol")
        cases = frames = pixels = 0
        crossed = set()
        generate = write_extended_vectors if extended else write_rtl_vectors
        for case in generate(vectors):
            report(case.name + "  ")
            args = ["+prefix=" + (vectors / case.name).as_posix()]
            if case.name == "rgb565_msb":
                args.append("+waves")
            if case.name == "otu_table":
                args.append("+otu_table")
            if case.name == "video_otu":
                args.append("+random_ready")
            params = {key.upper(): value for key, value in vars(case).items() if key != "name"}
            if extended:
                params["SWEEP_SPLIT"] = case.otu
                args.extend(["+random_ready", "+seed=42"])
            bench(TOP, f"PASS Golden replay: {case.width}x{case.height} "
                  f"words={case.pixels} samples={case.samples} ", args, params)
            cases += 1
            if not case.otu:
                crossed.add((case.gray, case.lsb, case.hpol, case.vpol))
            frames += case.pixels // (case.width * case.height)
            pixels += case.pixels
        if not cases:
            raise RuntimeError("No Golden replays")
        if extended:
            if len(crossed) != 16 or cases != 17 or frames != 272 or pixels != 1050624:
                raise RuntimeError("Incomplete direct/OTU cross")
            report(f"PASS extended unpack: pin_modes={len(crossed)} frames={frames} pixels={pixels}\n")
            return
        bench("tb_unpack_blc", "PASS unpack + blc", ["+vectors=" + VECTORS.as_posix()],
              extra=[str(BLC)])
        report(f"PASS spu_in_unpack: {cases} replays, {frames} frames, {pixels} Golden pixels\n")

    print("Log:", WORK / "sim.log")
    print("Waveform:", WORK / "unpack_limits.vcd")


if __name__ == "__main__":
    main()
