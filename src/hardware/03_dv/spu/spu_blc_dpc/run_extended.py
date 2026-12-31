"""Check all enabled BLC/DPC configuration pairs and the native channel domains."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

from run import HERE, RTL, SW, TOP, WORK

VECTORS = SW / "out/blc_extended"


def simulate(log, top, binary, params, args, markers):
    env = dict(os.environ, TMP=str(WORK), TEMP=str(WORK), TMPDIR=str(WORK))
    overrides = [f"-P{top}.{key}={value}" for key, value in params.items()]
    compile_cmd = ["iverilog", "-g2012", "-Wall", "-s", top, "-o", binary, *overrides,
                   str(RTL), str(HERE / (top + ".sv"))]
    for cmd in (compile_cmd, ["vvp", binary, *args]):
        log.write("$ " + subprocess.list2cmdline(cmd) + "\n")
        log.flush()
        proc = subprocess.run(cmd, input=b"", cwd=WORK, env=env, timeout=300,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        text = "\n".join(proc.stdout.decode("utf-8", "replace").splitlines())
        log.write(text + "\n")
        log.flush()
        if text:
            print(text, flush=True)
        proc.check_returncode()
        if re.search(r"\b(?:warning|fatal|error):", text, re.I):
            raise RuntimeError("Unexpected diagnostics in extended.log")
    counts = {}
    for marker in markers:
        lines = [line for line in text.splitlines() if line.startswith("PASS " + marker + ":")]
        if len(lines) != 1:
            raise RuntimeError(f"Expected one PASS for {marker}")
        fields = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", lines[0])}
        if fields:
            counts[marker] = fields
    return counts


def main():
    sys.path.insert(0, str(SW))
    from submodules.spu_blc_dpc.extended_vectors import write_channel, write_combined

    WORK.mkdir(exist_ok=True)
    summary = WORK / "extended.json"
    summary.write_text('{"passed": false}\n', encoding="utf-8")
    with (WORK / "extended.log").open("w", encoding="utf-8") as log:
        pixels, frames = write_combined(VECTORS)
        report = simulate(log, TOP, "combined.vvp", dict(PIXELS=pixels, FRAMES=frames),
                          ["+combined", "+vectors=" + VECTORS.as_posix(), "+seed=42"],
                          ("combined", "random timing", "Golden replay", "spu_blc_dpc"))
        for width in (5, 6):
            golden = VECTORS / f"channel_{width}.bin"
            write_channel(golden, width)
            counts = simulate(log, "tb_dpc_channel", f"tb_dpc_channel_{width}.vvp",
                              dict(W=width), ["+golden=" + golden.as_posix()], ("DPC channel",))
            data = counts["DPC channel"]
            if data["width"] != width or data["cases"] != 32*(1 << width)**3:
                raise RuntimeError(f"Incomplete {width}-bit DPC coverage")
            report[f"channel_{width}"] = data
        report["passed"] = True
        summary.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        log.write("PASS extended spu_blc_dpc\n")
    print("PASS extended spu_blc_dpc", summary)


if __name__ == "__main__":
    main()
