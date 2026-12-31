"""Run WB module verification with Icarus and fresh Python Golden vectors."""

import os
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
HW = HERE.parents[2]
SW = HW.parent / "software"
RTL = HW / "01_rtl/spu/spu_wb_gain/spu_wb_gain.v"
WORK = HERE / "work"
VECTORS = SW / "out/wb_rtl"
TOP = "tb_spu_wb_gain"


def main():
    sys.path.insert(0, str(SW))
    from submodules.spu_wb_gain.vectors import write_vectors

    WORK.mkdir(exist_ok=True)
    env = dict(os.environ, TMP=str(WORK), TEMP=str(WORK), TMPDIR=str(WORK))
    with (WORK / "sim.log").open("w", encoding="utf-8") as log:
        def run(command):
            proc = subprocess.run(command, cwd=WORK, env=env, input=b"",
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            text = proc.stdout.decode("utf-8", errors="replace").replace("\r\n", "\n")
            log.write(text)
            print(text, end="", flush=True)
            proc.check_returncode()
            return text

        pixels, frames = write_vectors(VECTORS)
        print("Comparing {} pixels from {} Golden frames".format(pixels, frames), flush=True)
        run(["iverilog", "-g2005", "-Wall", "-s", "spu_wb_gain", "-t", "null", str(RTL)])
        run(["iverilog", "-g2012", "-Wall", "-s", TOP, "-o", "sim.vvp",
             "-P{}.PIXELS={}".format(TOP, pixels), "-P{}.FRAMES={}".format(TOP, frames),
             str(RTL), str(HERE / (TOP + ".sv"))])
        result = run(["vvp", "sim.vvp", "+vectors=" + VECTORS.as_posix(), "+waves", "+max_frame"])
        checks = ("PASS spu_wb_gain:", "PASS Golden replay:", "PASS 1020x1020")
        if not all(marker in result for marker in checks):
            raise RuntimeError("Simulation ended without completing the WB checks")
    print("Log:", WORK / "sim.log")
    print("Waveform:", WORK / "wb_limits.vcd")


if __name__ == "__main__":
    main()
