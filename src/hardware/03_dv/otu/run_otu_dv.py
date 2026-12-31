"""Compile and replay the SAME vectors on original and instrumented RTL."""
import argparse
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
HW = HERE.parents[1]
TOOLS = os.environ.get("OTU_TOOL_DIR")
LOCAL = Path(TOOLS) / "ucrt64" if TOOLS else HERE / "work" / "no-bundled-compiler"
if TOOLS:
    sys.path.insert(0, str(Path(TOOLS) / "otu-dv"))
from generate_otu import generate
from otu_coverage import instrument, report
from otu_listing import render

RX = "otu_dvp_rx"
GUARD = "otu_motion_guard"
RTL = {name: HW/"01_rtl"/"otu"/name/(name + ".v") for name in (RX, GUARD)}


def run(cmd, cwd):
    p = subprocess.run([str(x) for x in cmd], cwd=str(cwd),
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if p.returncode or p.stderr.strip():
        raise RuntimeError('{}\n{}\n{}'.format(cmd, p.stdout.decode(errors="replace"),
                                               p.stderr.decode(errors="replace")))
    return p.stdout


def compile_tb(work, files, top, variant):
    output = top + "_" + variant
    sources = [Path(os.path.relpath(f, work)).as_posix() for f in files]
    if (LOCAL/"lib"/"ivl"/"ivl.exe").exists():
        # Bundled Windows Icarus 13: use the same two driver phases directly.
        rel = Path(os.path.relpath(LOCAL/"lib"/"ivl", work)).as_posix()
        mods = "system vhdl_sys vhdl_textio v2005_math va_math v2009".split()
        lines = ["root:"+top, "basedir:"+rel] + ["module:"+rel+"/"+m+".vpi" for m in mods]
        lines += ["generation:2012", "generation:xtypes", "generation:icarus-misc",
                  "warnings:nidRpsta", "out:"+output+".vvp", "iwidth:32", "widthcap:65536"]
        (work/(output+".conf")).write_text("\n".join(lines)+"\n",encoding="ascii")
        (work/(output+".sv")).write_bytes(run([LOCAL/"lib/ivl/ivlpp.exe","-L"]+sources,work))
        run([LOCAL/"lib/ivl/ivl.exe","-C"+output+".conf","-C"+rel+"/vvp.conf","--",output+".sv"],work)
    else:
        run(["iverilog","-g2012","-Wall","-s",top,"-o",output+".vvp"]+sources,work)
    return output+".vvp"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--seed", type=lambda x:int(x,0), default=0x51A7)
    p.add_argument("--rounds",type=int,default=2)
    p.add_argument("--waves",action="store_true")
    args = p.parse_args()
    if args.rounds < 1:
        p.error("rounds must be positive")
    work = HERE/"work"/("seed_{}_r{}".format(args.seed,args.rounds))
    work.mkdir(parents=True, exist_ok=True)
    if (LOCAL/"bin/vvp.exe").exists():
        os.environ["PATH"] = str(LOCAL/"bin") + os.pathsep + os.environ["PATH"]
    status = work/"status.json"
    status.write_text('{"pass":false,"state":"incomplete"}',encoding="utf-8")
    stats = generate(work/"random.memh",args.seed,args.rounds)
    (work/"stimulus.json").write_text(json.dumps(stats,indent=2),encoding="utf-8")
    print("Stimulus", stats,flush=True)
    instrumented = {name: work/(name + "_cov.v") for name in RTL}
    design = {name:instrument(src,instrumented[name]) for name,src in RTL.items()}
    runs = {}
    results = {}
    for top, tb, modules in [
            ("tb_otu_dvp_rx",HERE/RX/"tb_otu_dvp_rx.sv",[RX]),
            ("tb_otu_motion_guard",HERE/GUARD/"tb_otu_motion_guard.sv",[GUARD]),
            ("tb_otu_grid",HERE/GUARD/"tb_otu_grid.sv",[GUARD]),
            ("tb_otu_random",HERE/"tb_otu_random.sv",[RX,GUARD])]:
        for variant, units in [("plain",RTL),("probed",instrumented)]:
            exe = compile_tb(work, [units[name] for name in modules]+[tb], top, variant)
            cmd = [LOCAL/"bin/vvp.exe" if (LOCAL/"bin/vvp.exe").exists() else "vvp",exe]
            if top == "tb_otu_random":
                cmd += ["+cycles="+str(stats["cycles"]),"+beats="+str(stats["beats"])]
                if args.waves and variant=="plain":
                    cmd.append("+waves")
            log = run(cmd, work).decode(errors="replace")
            (work/(top+"_"+variant+".log")).write_text(log,encoding="utf-8")
            passed = [s for s in log.splitlines() if s.startswith("PASS")]
            if len(passed)!=1:
                raise RuntimeError(log)
            if variant == "plain":
                results[top]=passed[0]
            else:
                if results[top]!=passed[0]:
                    raise RuntimeError("Source probe changed result for "+top)
                runs[top]=log
            print(variant,passed[0],flush=True)
    report(work,design,runs)
    result = {"pass":True,"stats":stats,"tests":results,
              "rtl_sha256":{n:hashlib.sha256(f.read_bytes()).hexdigest() for n,f in RTL.items()}}
    status.write_text(json.dumps(result,indent=2),encoding="utf-8")
    render(work, RTL)
    print("Output",work)


if __name__ == "__main__":
    main()
