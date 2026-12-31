"""Run the four supplemental SPU suites and keep the actual counters together."""
from pathlib import Path
import os
import subprocess
import sys

HERE = Path(__file__).resolve().parent
WORK = HERE / "work"
SUITES = (
    ("spu_pipeline", "run_extended.py", (), "PASS extended pipeline"),
    ("spu_in_unpack", "run.py", ("--extended",), "PASS extended unpack:"),
    ("spu_blc_dpc", "run_extended.py", (), "PASS extended spu_blc_dpc"),
    ("spu_3a_stats", "run.py", ("--sweep",), "PASS stats ratios:"),
)


def main():
    WORK.mkdir(exist_ok=True)
    failures = []
    results = WORK / "extended.log"
    with results.open("w", encoding="utf-8") as log:
        for module, script, options, marker in SUITES:
            folder = HERE / module
            tmp = str(folder / "work")
            Path(tmp).mkdir(exist_ok=True)
            print("Running", module, script, *options, flush=True)
            cmd = [sys.executable, "-B", str(folder / script), *options]
            log.write("$ " + subprocess.list2cmdline(cmd) + "\n")
            log.flush()
            proc = subprocess.run(cmd, cwd=folder, input=b"", stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, timeout=900,
                                  env=dict(os.environ, TEMP=tmp, TMP=tmp, TMPDIR=tmp, PYTHONUTF8="1"))
            text = proc.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
            log.write(text)
            log.flush()
            if proc.returncode or marker not in text:
                failures.append(module)
                print(text[-2000:], flush=True)
            else:
                for line in text.splitlines():
                    if line.startswith(("PASS ", "EXPECTED ")) and not line.startswith(
                            ("PASS Golden replay", "PASS random timing")):
                        print(line, flush=True)
        end = "FAILED " + ", ".join(failures) if failures else "PASS extended SPU: 4/4 suites"
        log.write(end + "\n")
    print(end, results, flush=True)
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())
