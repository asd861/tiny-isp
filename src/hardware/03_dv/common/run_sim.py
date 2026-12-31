"""Run an XSim top in the shared local Vivado project, then its Python checker."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
DV = HERE.parent
RUN = HERE.parents[3] / "runs" / "vivado"
GAMMA = "tb_spu_gamma_tone"
BLOCKS = {"spu_gamma_tone": "spu", "spu_sharpen_fx": "spu",
          "opu_test_pat": "opu", "opu_stream_pack": "opu", "opu_sync_ctrl": "opu"}


def top_sources(name):
    return DV / "top" / name / "sources.f"


def find_vivado():
    install = Path(os.environ.get("XILINX_VIVADO", r"D:\Xlinx\Vivado\2022.1"))
    program = install / "bin" / ("vivado.bat" if os.name == "nt" else "vivado")
    if program.is_file():
        return str(program)
    found = shutil.which("vivado")
    if not found:
        raise SystemExit("Set XILINX_VIVADO to the Vivado 2022.1 installation directory")
    return found


def lint(name):
    """Lint and statically elaborate the same DUT source set used in simulation."""
    local = RUN.parent / "lint" / "slang-12.3" / "slang.exe"
    slang = str(local) if local.is_file() else shutil.which("slang")
    if not slang:
        raise SystemExit("Put the SystemVerilog compiler slang on PATH for --lint")
    base = DV.parent / "01_rtl"
    if top_sources(name).is_file():
        paths = [str(base / line.strip()) for line in top_sources(name).read_text().splitlines()
                 if line.strip()]
    else:
        paths = [str(base / BLOCKS[name] / name / (name + ".v"))]
    for options in (["--lint-only"], []):
        subprocess.run([slang, *options, "-Weverything", "-Werror",
                        "--top", name, *paths], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("top", nargs="?", default=GAMMA)
    parser.add_argument("--full", action="store_true", help="include module-specific exhaustive cases")
    parser.add_argument("--lint", action="store_true", help="run slang on DUT RTL before simulation")
    parser.add_argument("--coverage", action="store_true", help="collect XSim code coverage and build XCRG report")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z_][a-zA-Z_0-9]*", args.top):
        parser.error("expected an HDL top module name")
    name = args.top.removeprefix("tb_")
    known = (name in BLOCKS or top_sources(name).is_file()) and args.top.startswith("tb_")
    if (args.full or args.lint) and not known:
        parser.error("--full and --lint require a registered TB")
    if not (DV.parents[1] / "software/general/axis.py").is_file():
        raise SystemExit("Run this script in the full source tree, not the delivery mirror")
    if args.lint:
        lint(name)

    logs, temp = RUN / "logs", RUN / "tmp"
    logs.mkdir(parents=True, exist_ok=True)
    temp.mkdir(exist_ok=True)
    env = dict(os.environ, PUBLISH_TO_REPO="0", TEMP=str(temp), TMP=str(temp),
               XILINX_LOCAL_USER_DATA=str(temp))
    suite = "full" if args.full else "quick"
    options = (["--full"] if args.full else []) + (["--coverage"] if args.coverage else [])
    if known:
        checker = DV / BLOCKS.get(name, "top") / name / "compare_golden.py"
        check = [sys.executable, "-B", str(checker), *options]
        if args.top != GAMMA:
            subprocess.run([*check, "--generate"], check=True, env=env)
    command = [find_vivado(), "-mode", "batch", "-notrace", "-source",
               str(HERE / "vivado_sim.tcl"), "-tclargs", args.top, suite]
    if args.coverage:
        command.append("coverage")
    simlog = RUN / "results" / args.top / (suite + ".log")
    simlog.parent.mkdir(parents=True, exist_ok=True)
    try:
        subprocess.run(command, cwd=logs, env=env, check=True)
    finally:
        if (logs / "vivado.log").is_file():
            shutil.copyfile(logs / "vivado.log", simlog)

    # A simulator can return success even if an HDL assertion stopped the run.
    log = (logs / "vivado.log").read_text(encoding="utf-8", errors="replace")
    if known and args.top != GAMMA and f"PASS {name} cycles=" not in log:
        raise SystemExit(f"Missing XSim testbench PASS, see {simlog}")
    if args.top == GAMMA and ("PASS spu_gamma_tone cycles=" not in log or
                              "PASS 4 modes" not in log or "PASS sampled toggle" not in log):
        raise SystemExit(f"Missing XSim testbench PASS, see {logs / 'vivado.log'}")

    if args.coverage:
        db = re.search(r"Coverage database: (\w+)", log)
        if not db or "Writing code coverage database" not in log:
            raise SystemExit("XSim did not write a new code coverage database")
        xcrg = Path(command[0]).with_name("xcrg.bat" if os.name == "nt" else "xcrg")
        env["XILINX_VIVADO"] = str(xcrg.parent.parent)
        sim = RUN / "tiny_isp_sim.sim" / "sim_1" / "behav" / "xsim"
        out = RUN / "results" / args.top / (suite + "_xcrg")
        out.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run([str(xcrg), "-cc_dir", ".", "-cc_db", db.group(1),
                        "-cc_report", str(out)], cwd=sim, env=env, check=True)
        print("Coverage:", out)

    if known:
        subprocess.run(check, check=True, env=env)


if __name__ == "__main__":
    main()
