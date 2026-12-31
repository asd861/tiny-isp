"""Compile the BLC/DPC RTL and replay freshly generated Golden vectors."""

import os
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
HW = HERE.parents[2]
SW = HW.parent / "software"
RTL = HW / "01_rtl/spu/spu_blc_dpc/spu_blc_dpc.v"
WORK = HERE / "work"
VECTORS = SW / "out/blc_rtl"
TOP = "tb_spu_blc_dpc"


def main():
    sys.path.insert(0, str(SW))
    from submodules.spu_blc_dpc.vectors import write_rtl_vectors

    WORK.mkdir(exist_ok=True)
    env = dict(os.environ, TMP=str(WORK), TEMP=str(WORK), TMPDIR=str(WORK))
    with (WORK / "sim.log").open("w", encoding="utf-8") as log:
        def run(command):
            # The Windows Icarus build requires a valid stdin handle.
            proc = subprocess.run(command, cwd=WORK, env=env, input=b"",
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            text = proc.stdout.decode("utf-8", errors="replace").replace("\r\n", "\n")
            log.write(text)
            print(text, end="", flush=True)
            proc.check_returncode()
            return text

        pixels, frames = write_rtl_vectors(VECTORS)
        if not pixels or not frames:
            raise RuntimeError("Empty Golden vectors")
        print(f"Comparing {pixels} pixels from {frames} Golden frames", flush=True)
        run(["iverilog", "-g2005", "-Wall", "-s", "spu_blc_dpc", "-t", "null", str(RTL)])
        run(["iverilog", "-g2012", "-Wall", "-s", TOP, "-o", "sim.vvp",
             f"-P{TOP}.PIXELS={pixels}", f"-P{TOP}.FRAMES={frames}",
             str(RTL), str(HERE / (TOP + ".sv"))])
        result = run(["vvp", "sim.vvp", "+vectors=" + VECTORS.as_posix(), "+waves", "+max_frame"])
        for marker in ("PASS Golden replay:", "PASS 1020x1020", "PASS spu_blc_dpc:"):
            if marker not in result:
                raise RuntimeError(f"Simulation incomplete, missing {marker}")

    print("Log:", WORK / "sim.log")
    print("Waveform:", WORK / "blc_limits.vcd")


if __name__ == "__main__":
    main()
