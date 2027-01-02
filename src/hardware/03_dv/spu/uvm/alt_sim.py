"""Smoke set on a second simulator, Verilator 5.054 or newer: ./run.py alt

Needs in the environment: verilator and z3 in PATH, a C++20 compiler (GCC 10 or newer), and
UVM_HOME pointing to a uvm-core checkout (the folder that holds src/uvm_pkg.sv).
Verilator has two-state data, so the X checks mean nothing here. VCS stays the reference.
"""
import os
import shutil
import subprocess


def main(run, smoke):
    uvm = os.path.join(os.environ.get("UVM_HOME", ""), "src")
    missing = [t for t in ("verilator", "z3", "g++") if shutil.which(t) is None]
    if not os.path.exists(os.path.join(uvm, "uvm_pkg.sv")):
        missing.append("UVM_HOME")
    if missing:
        print("ERROR: missing for the second simulator: " + ", ".join(missing))
        return 2
    out = os.path.join(run.WORK, "alt")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    cmd = ["verilator", "--binary", "-j", "8", "--timing", "--assert", "--timescale", "1ns/1ps",
           "-Wno-fatal", "-Wno-lint", "-Wno-style", "+define+UVM_NO_DPI", "--top-module", "tb_top",
           "-Mdir", os.path.join(out, "obj"), "-I" + uvm]
    cmd += ["-I" + os.path.join(run.HERE, d) for d in run.INCDIRS]
    cmd += [os.path.join(uvm, "uvm_pkg.sv")] + [os.path.join(run.HERE, f) for f in run.TB_FILES]
    cmd += run.rtl_files()
    print("== compile with " + subprocess.check_output(["verilator", "--version"]).decode().strip())
    with open(os.path.join(out, "compile.log"), "w") as f:
        if subprocess.call(cmd, cwd=out, stdout=f, stderr=subprocess.STDOUT):
            print("ERROR: compile failed, see work/alt/compile.log")
            return 1
    good = 0
    for t in smoke:
        d = os.path.join(out, t)
        os.makedirs(d)
        subprocess.check_call(["/usr/bin/python3", "-B", os.path.join(run.HERE, "gen/gen.py"), t, "1", d],
                              stdout=subprocess.DEVNULL)
        with open(os.path.join(d, "sim.log"), "w") as f:
            rc = subprocess.call([os.path.join(out, "obj/Vtb_top"), "+UVM_TESTNAME=spu_%s_test" % t,
                                  "+SPU_RUN_DIR=" + d, "+verilator+seed+1"], cwd=d, stdout=f,
                                 stderr=subprocess.STDOUT, timeout=600)
        res, note = run.verdict(open(os.path.join(d, "sim.log"), errors="replace").read(), rc)
        good += res == "PASSED"
        print("   %-6s %-16s %s" % (res, t, note))
    print("== second simulator: %d of %d passed" % (good, len(smoke)))
    return 0 if good == len(smoke) else 1
