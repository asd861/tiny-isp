#!/usr/bin/env python3
"""Compile and run the SPU UVM environment with Synopsys VCS.

  ./run.py list                          tests and their testpoints
  ./run.py compile [--xprop]             build once into work/build*
  ./run.py run <test> [--seed 1]         one simulation
  ./run.py smoke                         short set, seed 1
  ./run.py regress [--seeds 3]           all tests x seeds, merged coverage and result table
  ./run.py cov                           merge coverage of the finished runs again
  ./run.py faults                        force known faults, every run must fail
  ./run.py lint                          VCS +lint=all, messages about this folder only
  ./run.py alt                           smoke set with Verilator (see README)

run, smoke and regress compile when there is no build or a source file is newer. Exit code 0
only if every simulation passed. All output goes to work/, which git ignores.
"""
import argparse
import glob
import json
import multiprocessing.pool
import os
import re
import shutil
import subprocess
import sys
import time

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
HW = os.path.normpath(os.path.join(HERE, "../../.."))
RTL = os.path.join(HW, "01_rtl")
WORK = os.path.join(HERE, "work")
METRICS = "line+cond+fsm+tgl+branch+assert"
MAX_JOBS = 8
TIMEOUT = 1800

SMOKE = ["smoke", "reset_state", "spec_examples", "direct_format", "otu_input", "stats_timing", "spec_timing"]
# +SPU_FAULT number: (test, text that must be in the log), see tb/spu_fault.sv
FAULTS = {1: ("default_config", "first wrong stage L_SHP"), 2: ("default_config", "first wrong stage L_WB"),
          3: ("default_config", "first wrong stage L_SHP"), 4: ("latency", "EOL is not exactly"),
          5: ("latency", "SOF is not exactly"), 6: ("backpressure", "changed while waiting"),
          7: ("smoke", "WATCHDOG"), 8: ("latency", "without frame_done 56 clocks"),
          9: ("ae_loop", "[STATS]"), 10: ("direct_format", "otu_axis_tready in direct mode"),
          11: ("default_config", "first wrong stage L_GAM"), 12: ("ae_loop", "first wrong stage L_WB"),
          13: ("latency", "contains X"), 14: ("protocol_error", "[EXTRA]"),
          15: ("reset_vsync", "WATCHDOG"),
          16: ("frame_gap", "first wrong stage L_WB")}
SEED1_ONLY = {"frame_size_max", "stats_max"}     # two million pixels, the data hardly depends on the seed

TB_FILES = ["tb/spu_types_pkg.sv", "tb/spu_if.sv", "tb/spu_uvm_pkg.sv", "tb/spu_axis_probe.sv",
            "sva/spu_axis_sva.sv", "sva/spu_stats_sva.sv", "sva/spu_top_sva.sv",
            "sva/spu_ready_sva.sv",
            "tb/spu_bind.sv", "tb/spu_fault.sv", "tb/tb_top.sv"]
INCDIRS = ["env", "seq", "tests"]


def tests():
    """Test name and testpoint, read from the test library."""
    text = open(os.path.join(HERE, "tests/spu_tests.svh")).read()
    found = re.findall(r"^`SPU_TEST\(spu_(\w+)_test,.*?// (.*)$", text, re.M)
    text += open(os.path.join(HERE, "tests/spu_table_test.svh")).read()
    found += [(n, tp) for tp, n in re.findall(
        r"^// ---- (TP_\d+).*?\n(?:.*\n)*?class spu_(\w+)_test extends", text, re.M)]
    return dict(found)


def rtl_files():
    out = []
    for line in open(os.path.join(RTL, "filelist.f")):
        line = line.split("//")[0].strip()
        if line.startswith("spu/"):
            out.append(os.path.join(RTL, line))
    return out


def sources():
    files = [os.path.join(HERE, f) for f in TB_FILES] + rtl_files()
    for d in INCDIRS:
        files += glob.glob(os.path.join(HERE, d, "*.svh"))
    return files + [os.path.join(HERE, "tb/cm_hier.cfg")]


def build_dir(xprop):
    return os.path.join(WORK, "build_xprop" if xprop else "build")


def need(tool):
    if shutil.which(tool) is None:
        sys.exit("ERROR: %s is not in PATH. Run 'ml vcs/Y-2026.03' in the same shell first." % tool)


def compile_(xprop=False):
    need("vcs")
    out = build_dir(xprop)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    cmd = ["vcs", "-full64", "-sverilog", "-ntb_opts", "uvm-1.2", "-timescale=1ns/1ps",
           "-debug_access+r", "-assert", "svaext", "+lint=TFIPC-L,PCWM,PCWM-L",
           "-cm", METRICS, "-cm_dir", "simv.vdb", "-cm_hier", os.path.join(HERE, "tb/cm_hier.cfg"),
           "-cm_line", "contassign",
           "-top", "tb_top", "-Mdir=csrc", "-o", "simv", "-l", "compile.log"]
    if xprop:
        cmd += ["-xprop=tmerge"]
    cmd += ["+incdir+" + os.path.join(HERE, d) for d in INCDIRS]
    cmd += [os.path.join(HERE, f) for f in TB_FILES] + rtl_files()
    print("== compile %s" % os.path.relpath(out, HERE))
    with open(os.path.join(out, "compile.out"), "w") as f:
        rc = subprocess.call(cmd, cwd=out, stdout=f, stderr=subprocess.STDOUT)
    log = open(os.path.join(out, "compile.log"), errors="replace").read()
    warnings = re.findall(r"^(?:Warning|Lint)-\[(\S+?)\]", log, re.M)
    print("   exit code %d, %d warnings %s" % (rc, len(warnings), sorted(set(warnings)) or ""))
    if rc or not os.path.exists(os.path.join(out, "simv")):
        print(re.sub(r"\n{2,}", "\n", "\n".join(re.findall(r"^Error-\[(?:.*\n){1,7}", log, re.M)[:8])))
        sys.exit("ERROR: compile failed, see %s/compile.log" % out)
    if any(re.match(r"PCWM|TFIPC|IWNF|UII", w) for w in warnings):
        sys.exit("ERROR: port connection problem, see %s/compile.log" % out)


def lint():
    """Lint and compile warnings that point into this folder, minus the waivers in sva/lint.waive."""
    need("vcs")
    out = os.path.join(WORK, "lint")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    cmd = ["vcs", "-full64", "-sverilog", "-ntb_opts", "uvm-1.2", "-timescale=1ns/1ps", "-assert", "svaext",
           "+lint=all", "-top", "tb_top", "-Mdir=csrc", "-o", "simv", "-l", "lint.log"]
    cmd += ["+incdir+" + os.path.join(HERE, d) for d in INCDIRS]
    cmd += [os.path.join(HERE, f) for f in TB_FILES] + rtl_files()
    with open(os.path.join(out, "lint.out"), "w") as f:
        if subprocess.call(cmd, cwd=out, stdout=f, stderr=subprocess.STDOUT):
            sys.exit("ERROR: compile failed, see work/lint/lint.log")
    log = open(os.path.join(out, "lint.log"), errors="replace").read()
    waived = {}
    path = os.path.join(HERE, "sva/lint.waive")
    for line in open(path) if os.path.exists(path) else []:
        if line.strip() and not line.startswith("#"):
            waived[line.split(None, 1)[0]] = 0
    left = []
    for block in re.findall(r"^(?:Warning|Lint)-\[.*\n(?:.+\n)*", log, re.M):
        if HERE not in block.replace("\n", ""):
            continue
        name = re.match(r"\w+-\[([^\]]+)\]", block).group(1)
        if name in waived:
            waived[name] += 1
        else:
            left.append(block)
    with open(os.path.join(out, "open.txt"), "w") as f:
        f.write("\n".join(left))
    print("== lint: %d open, waived %s (work/lint/open.txt)" % (len(left), waived))
    return 1 if left else 0


def ensure_build(xprop):
    simv = os.path.join(build_dir(xprop), "simv")
    if not os.path.exists(simv) or os.path.getmtime(simv) < max(os.path.getmtime(f) for f in sources()):
        compile_(xprop)


def verdict(log, rc):
    """PASSED only with the final line of the base test, exit code 0 and zero UVM errors."""
    if rc != 0:
        return "FAILED", "exit code %s" % rc
    if not re.search(r"^SPU_RESULT PASSED", log, re.M):
        return "FAILED", "no SPU_RESULT PASSED line"
    for sev in ("UVM_ERROR", "UVM_FATAL"):
        m = re.search(r"^%s\s*:\s*(\d+)" % sev, log, re.M)
        if not m or int(m.group(1)):
            return "FAILED", "%s count" % sev
    if re.search(r"^(Error-\[|Fatal)|Offending", log, re.M):
        return "FAILED", "simulator error"
    m = re.search(r"compared unp (\d+) .*? shp (\d+) words, (\d+) statistics", log)
    if not m or int(m.group(1)) == 0 or int(m.group(2)) == 0:
        return "FAILED", "nothing compared"
    return "PASSED", "%s words, %s statistics" % (m.group(2), m.group(3))


def simulate(job):
    test, seed, xprop, simv, extra = job
    name = "%s_s%d%s" % (test, seed, "_xprop" if xprop else "")
    fault = [x.split("=")[1] for x in extra if x.startswith("+SPU_FAULT=")]
    out = os.path.join(WORK, "faults", fault[0]) if fault else os.path.join(WORK, "runs", name)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    start = time.time()
    with open(os.path.join(out, "gen.log"), "w") as f:
        rc = subprocess.call(["/usr/bin/python3", "-B", os.path.join(HERE, "gen/gen.py"), test,
                              str(seed), out], stdout=f, stderr=subprocess.STDOUT)
    if rc:
        return dict(test=test, seed=seed, xprop=xprop, result="FAILED", note="gen.py, see gen.log",
                    seconds=round(time.time() - start, 1))
    cmd = [simv, "+UVM_TESTNAME=spu_%s_test" % test, "+SPU_RUN_DIR=" + out,
           "+ntb_random_seed=%d" % seed, "+UVM_NO_RELNOTES", "-no_save", "-l", "sim.log"] + list(extra)
    cmd += ["-cm", METRICS, "-cm_dir", "cov.vdb", "-cm_name", name, "-assert", "nopostproc"]
    with open(os.path.join(out, "sim.out"), "w") as f:
        try:
            rc = subprocess.call(cmd, cwd=out, stdout=f, stderr=subprocess.STDOUT, timeout=TIMEOUT)
        except subprocess.TimeoutExpired:
            rc = "timeout"
    path = os.path.join(out, "sim.log")
    log = open(path, errors="replace").read() if os.path.exists(path) else ""
    result, note = verdict(log, rc)
    if result == "PASSED" and os.path.exists(os.path.join(out, "px.bin")):
        os.remove(os.path.join(out, "px.bin"))      # gen.py writes the same file again
    return dict(test=test, seed=seed, xprop=xprop, result=result, note=note,
                warnings=len(re.findall(r"^UVM_WARNING [^:]|^Warning-\[", log, re.M)),
                seconds=round(time.time() - start, 1))


def run_all(jobs, workers):
    results = []
    with multiprocessing.pool.ThreadPool(min(workers, MAX_JOBS)) as pool:
        for r in pool.imap_unordered(simulate, jobs):
            results.append(r)
            print("   %-6s %-20s seed %-3d%s %6.1f s  %s" % (
                r["result"], r["test"], r["seed"], " xprop" if r["xprop"] else "", r["seconds"], r["note"]))
            sys.stdout.flush()
    return sorted(results, key=lambda r: (r["test"], r["xprop"], r["seed"]))


def faults(simv):
    """Every forced fault must turn a passing test into a failing one, with the right message."""
    lines, ok = ["| Fault | Test | Expected message | Result |", "|---|---|---|---|"], True
    for n, (test, text) in sorted(FAULTS.items()):
        r = simulate((test, 1, False, simv, ["+SPU_FAULT=%d" % n]))
        log = os.path.join(WORK, "faults", str(n), "sim.log")
        caught = r["result"] == "FAILED" and text in open(log, errors="replace").read()
        ok &= caught
        lines.append("| %d | %s | %s | %s |" % (n, test, text, "detected" if caught else "MISSED"))
        print("   " + lines[-1])
    with open(os.path.join(WORK, "results_faults.md"), "w") as f:
        f.write("# Forced faults (tb/spu_fault.sv)\n\n" + "\n".join(lines) + "\n")
    return 0 if ok else 1


def coverage():
    need("urg")
    runs = sorted(d for d in glob.glob(os.path.join(WORK, "runs", "*", "cov.vdb")) if "_xprop" not in d)
    if not runs:
        sys.exit("ERROR: no coverage data in work/runs")
    rep = os.path.join(WORK, "cov_report")
    shutil.rmtree(rep, ignore_errors=True)
    cmd = ["urg", "-full64", "-dir", os.path.join(build_dir(False), "simv.vdb")] + runs
    for el in sorted(glob.glob(os.path.join(HERE, "sva", "*.el"))):
        cmd += ["-elfile", el]
    cmd += ["-dbname", os.path.join(WORK, "merged.vdb"), "-report", rep, "-format", "both"]
    with open(os.path.join(WORK, "urg.log"), "w") as f:
        rc = subprocess.call(cmd, cwd=WORK, stdout=f, stderr=subprocess.STDOUT)
    if rc:
        sys.exit("ERROR: urg failed, see work/urg.log")
    dash = open(os.path.join(rep, "dashboard.txt")).read()
    print("== merged coverage of %d runs, work/cov_report/dashboard.txt" % len(runs))
    print("\n".join(dash.splitlines()[:40]))


def report(results, name):
    tp = tests()
    table = {}
    for r in results:
        table.setdefault((r["test"], r["xprop"]), []).append(r)
    good = sum(r["result"] == "PASSED" for r in results)
    lines = ["# Results: %s" % name, "", "%d of %d simulations passed (%.1f %%)" % (
        good, len(results), 100.0 * good / max(1, len(results))), "",
        "| Test | Testpoint | Passed | Failed seeds | Longest run (s) |", "|---|---|---|---|---|"]
    for (t, x), rs in sorted(table.items()):
        bad = [str(r["seed"]) for r in rs if r["result"] != "PASSED"]
        lines.append("| `spu_%s_test`%s | %s | %d/%d | %s | %.1f |" % (
            t, " (xprop)" if x else "", tp[t], len(rs) - len(bad), len(rs), ", ".join(bad) or "-",
            max(r["seconds"] for r in rs)))
    with open(os.path.join(WORK, "results_%s.md" % name), "w") as f:
        f.write("\n".join(lines) + "\n")
    with open(os.path.join(WORK, "results_%s.json" % name), "w") as f:
        json.dump(results, f, indent=1)
    print("== %s: %d of %d passed, table in work/results_%s.md" % (name, good, len(results), name))
    return good == len(results) and len(results) > 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["list", "compile", "run", "smoke", "regress", "cov", "faults", "lint", "alt"])
    ap.add_argument("test", nargs="?")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--first-seed", type=int, default=1)
    ap.add_argument("--seeds", type=int, default=3)
    ap.add_argument("--jobs", type=int, default=MAX_JOBS, help="at most %d" % MAX_JOBS)
    ap.add_argument("--only", nargs="+", help="tests for regress")
    ap.add_argument("--skip", nargs="+", default=[], help="tests left out of regress")
    ap.add_argument("--xprop", action="store_true")
    ap.add_argument("--arg", action="append", default=[], help="extra simv argument")
    a = ap.parse_args()
    known = tests()
    names = [n[4:-5] if n.startswith("spu_") and n.endswith("_test") else n
             for n in ([a.test] if a.test else []) + (a.only or []) + a.skip]
    for n in names:
        if n not in known:
            sys.exit("ERROR: unknown test %s, see ./run.py list" % n)

    if a.command == "list":
        for n, tp in sorted(known.items(), key=lambda x: x[1]):
            print("%-28s %s" % ("spu_%s_test" % n, tp))
        return 0
    if a.command == "compile":
        compile_(a.xprop)
        return 0
    if a.command == "cov":
        coverage()
        return 0
    if a.command == "lint":
        return lint()
    if a.command == "alt":
        import alt_sim
        return alt_sim.main(sys.modules[__name__], SMOKE)
    ensure_build(a.xprop)
    simv = os.path.join(build_dir(a.xprop), "simv")
    if a.command == "faults":
        return faults(simv)
    if a.command == "run":
        if not a.test:
            sys.exit("ERROR: which test?")
        jobs, name = [(names[0], a.seed, a.xprop, simv, a.arg)], "run"
    elif a.command == "smoke":
        jobs, name = [(t, a.seed, a.xprop, simv, a.arg) for t in SMOKE], "smoke"
    else:
        skip = [n[4:-5] if n.startswith("spu_") else n for n in a.skip]
        only = [n for n in names if n not in skip] if a.only else sorted(known)
        shutil.rmtree(os.path.join(WORK, "runs"), ignore_errors=True) if not a.xprop else None
        jobs = [(t, s, a.xprop, simv, a.arg) for t in only if t not in skip
                for s in range(a.first_seed, a.first_seed + a.seeds) if s == 1 or t not in SEED1_ONLY]
        jobs.sort(key=lambda j: j[0] not in SEED1_ONLY)     # longest first
        name = "regress_xprop" if a.xprop else "regress"
    print("== %d simulations" % len(jobs))
    ok = report(run_all(jobs, a.jobs), name)
    if a.command == "regress" and not a.xprop:
        coverage()
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
