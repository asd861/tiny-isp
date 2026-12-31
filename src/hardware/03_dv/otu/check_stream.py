"""Check the OTU streaming boundary with a two-sample Yosys SAT query."""
import os
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[1] / "01_rtl" / "otu"


def main():
    work = HERE / "work" / "stream_check"
    work.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env["YOWASP_CACHE_DIR"] = str(work / "cache")
    if "OTU_TOOL_DIR" in env:
        env["PYTHONPATH"] = os.pathsep.join(filter(None, [
            str(Path(env["OTU_TOOL_DIR"]) / "synth"), env.get("PYTHONPATH")]))
    src = [RTL/"otu_dvp_rx/otu_dvp_rx.v", RTL/"otu_motion_guard/otu_motion_guard.v",
           RTL/"otu.v", HERE/"otu_stream_check.v"]
    for p in src:
        (work/p.name).write_bytes(p.read_bytes())
    commands = "read_verilog " + " ".join(p.name for p in src) + """
hierarchy -check -top otu_stream_check
proc
flatten
opt_clean -purge
async2sync
opt_clean
check -assert
sat -verify -seq 2 -set-init-def -set-def-inputs -set rst_n 1 -prove-skip 1 -prove bad 0 -show-inputs -show-outputs
"""
    (work/"stream.ys").write_text(commands, encoding="ascii")
    result = subprocess.run([sys.executable, "-B", "-c",
                             "from yowasp_yosys import run_yosys; import sys; "
                             "sys.exit(run_yosys(sys.argv[1:]))", "-s", "stream.ys"],
                            cwd=work, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (work/"stream.log").write_bytes(result.stdout)
    if result.returncode or b"no model found: SUCCESS" not in result.stdout:
        raise RuntimeError(result.stdout[-2000:].decode(errors="replace"))
    print("PASS OTU two-sample SAT: stall stability and reserved bit")


if __name__ == "__main__":
    main()
