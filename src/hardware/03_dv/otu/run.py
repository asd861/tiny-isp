"""Run OTU verification from a checkout, with artifacts limited to work/."""
import argparse
import os
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
HW = HERE.parents[1]
SW = HW.parent / "software"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--seed", type=lambda s: int(s, 0), default=0x51A7)
    p.add_argument("--rounds", type=int, default=2)
    p.add_argument("--full", action="store_true")
    args = p.parse_args()
    if not 1 <= args.rounds <= 1000:
        p.error("rounds must be between 1 and 1000")
    work = HERE/"work"
    tmp = work/"tmp"
    tmp.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env.update(TMPDIR=str(tmp), TEMP=str(tmp), TMP=str(tmp), PYTHONDONTWRITEBYTECODE="1",
               PYTHONUTF8="1", COVERAGE_FILE=str(work/".coverage"))

    def run(*command, cwd=HERE):
        subprocess.run([sys.executable, "-B", *map(str, command)], cwd=cwd, env=env, check=True)

    settings = ["--seed", args.seed, "--rounds", args.rounds]
    run(HW/"04_lint/scripts/otu_lint.py")
    run("run_interfaces.py")
    run("check_stream.py")
    run("run_otu_dv.py", *settings, "--waves")
    if args.full:
        run("challenge_otu.py")
        run("otu_toggle.py", *settings)
        run("-m", "coverage", "run", "--branch",
            "--include=submodules/otu_dvp_rx/dvp_rx.py,submodules/otu_motion_guard/motion_guard.py",
            "-m", "unittest", "submodules.otu_dvp_rx.tests.test_dvp_rx",
            "submodules.otu_motion_guard.tests.test_motion_guard",
            "ui.tests.test_otu_random", cwd=SW)
        run("-m", "coverage", "report", "--show-missing", cwd=SW)
        run("-m", "coverage", "html", "-d", work/"golden_html", cwd=SW)
    print("PASS OTU regression", flush=True)


if __name__ == "__main__":
    main()
