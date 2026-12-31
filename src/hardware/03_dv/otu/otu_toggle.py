"""Measure RTL register transitions using the matching Yosys FF inventory."""
import argparse
import hashlib
import json
import os
import re

from run_otu_dv import GUARD, HERE, HW, LOCAL, RTL, RX, compile_tb, run

LINT = HW / "04_lint" / "work" / "otu"


def attach_monitor(work, name):
    src = RTL[name]
    if src.read_bytes() != (LINT / src.name).read_bytes():
        raise ValueError("RTL changed. Rerun otu_lint.py before collecting toggles")
    mod = json.loads((LINT / (name + ".json")).read_text(encoding="utf-8"))["modules"][name]
    ff = {bit for cell in mod["cells"].values() if "dff" in cell["type"]
          for bit in cell["connections"]["Q"]}
    # Use whole named vectors, ignoring aliases such as {1'b0, out_sof}.
    remaining = ff.copy()
    signals, labels = [], []
    for key, net in sorted(mod["netnames"].items()):
        bits = net["bits"]
        if net["hide_name"] or not set(bits) <= remaining:
            continue
        if (len(set(bits)) != len(bits) or net.get("offset") or net.get("upto")
                or not re.fullmatch(r"[a-zA-Z_]\w*", key)):
            raise ValueError("Check RTL signal layout for " + key)
        remaining.difference_update(bits)
        signals.append(key)
        labels.extend(key if len(bits) == 1 else "{}[{}]".format(key, i)
                      for i in reversed(range(len(bits))))
    if remaining or not ff or len(labels) != len(ff):
        raise ValueError("Incomplete FF inventory for " + name)
    # DUT timescale 1ns/1ps. Sample after NBA and before the testbench's #1 check.
    monitor = """
    wire [%d:0] __tg_now = {%s};
    reg [%d:0] __tg_old, __tg_rise = 0, __tg_fall = 0;
    reg __tg_active = 0;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            __tg_active = 0;
        else begin
            #0.5;
            if (^__tg_now === 1'bx) $fatal(1,"Unknown FF state during toggle sampling");
            if (__tg_active) begin
                __tg_rise = __tg_rise | (~__tg_old & __tg_now);
                __tg_fall = __tg_fall | (__tg_old & ~__tg_now);
            end
            __tg_old = __tg_now;
            __tg_active = 1;
        end
    end
    final $display("TOGGLE %s %%b %%b", __tg_rise, __tg_fall);
""" % (len(ff)-1, ", ".join(signals), len(ff)-1, name)
    text = src.read_text(encoding="utf-8")
    if text.count("endmodule") != 1:
        raise ValueError("Expected a single module in " + name)
    dest = work / (name + "_toggle.v")
    dest.write_text(text.replace("endmodule", monitor + "endmodule"), encoding="utf-8")
    return dest, labels


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=lambda x: int(x, 0), default=0x51A7)
    parser.add_argument("--rounds", type=int, default=2)
    args = parser.parse_args()
    work = HERE / "work" / "seed_{}_r{}".format(args.seed, args.rounds)
    status = json.loads((work / "status.json").read_text(encoding="utf-8"))
    if not status["pass"] or status["rtl_sha256"] != {
            n: hashlib.sha256(p.read_bytes()).hexdigest() for n, p in RTL.items()}:
        raise ValueError("Rerun run_otu_dv.py on the current RTL first")
    vvp = "vvp"
    if (LOCAL / "bin/vvp.exe").exists():
        os.environ["PATH"] = str(LOCAL / "bin") + os.pathsep + os.environ["PATH"]
        vvp = LOCAL / "bin/vvp.exe"
    monitors = {name: attach_monitor(work, name) for name in RTL}
    all_points = {(n, label, direction) for n, (_, labels) in monitors.items()
                  for label in labels for direction in ["0->1", "1->0"]}
    hit = set()
    lines = ["OTU FF toggle coverage | seed {} rounds {}".format(args.seed, args.rounds),
             "Sampled 0.5 ns after posedge. Reset and first sample after release excluded.",
             "One point per direction per Yosys register bit. No combinational nets.",
             "Bench | standalone hits | cumulative hits"]
    for top, tb, modules in [
            ("tb_otu_random", HERE/"tb_otu_random.sv", [RX, GUARD]),
            ("tb_otu_dvp_rx", HERE/RX/"tb_otu_dvp_rx.sv", [RX]),
            ("tb_otu_motion_guard", HERE/GUARD/"tb_otu_motion_guard.sv", [GUARD]),
            ("tb_otu_grid", HERE/GUARD/"tb_otu_grid.sv", [GUARD]),
            ("tb_otu_extreme", HERE/"tb_otu_extreme.sv", [RX, GUARD])]:
        exe = compile_tb(work, [monitors[n][0] for n in modules] + [tb], top, "toggle")
        cmd = [vvp, exe]
        if top == "tb_otu_random":
            cmd += ["+cycles=" + str(status["stats"]["cycles"]),
                    "+beats=" + str(status["stats"]["beats"])]
        log = run(cmd, work).decode(errors="replace")
        (work / (top + "_toggle.log")).write_text(log, encoding="utf-8")
        expected = status["tests"].get(top, "PASS max size 1020x1020 gray white-to-black beats=2080800")
        if expected not in log.splitlines():
            raise RuntimeError("Toggle run changed result\n" + log)
        local = set()
        for name in modules:
            labels = monitors[name][1]
            rows = [s.split()[2:] for s in log.splitlines() if s.startswith("TOGGLE "+name+" ")]
            if len(rows) != 1 or len(rows[0]) != 2:
                raise RuntimeError("Missing toggle masks for " + name)
            for direction, mask in zip(["0->1", "1->0"], rows[0]):
                if len(mask) != len(labels) or set(mask) - set("01"):
                    raise ValueError("Invalid mask " + mask)
                local.update((name, label, direction) for label, b in zip(labels, mask) if b == "1")
        hit |= local
        lines.append("{} | {}/{} | {}/{}".format(top, len(local),
                     sum(2*len(monitors[n][1]) for n in modules), len(hit), len(all_points)))
        print(lines[-1], flush=True)
    for name in RTL:
        lines.append("{} {}/{}".format(name, sum(x[0] == name for x in hit),
                                       len(monitors[name][1])*2))
    lines.append("TOTAL {}/{} ({:.2%})".format(len(hit), len(all_points), len(hit)/len(all_points)))
    lines += ["MISS " + " ".join(x) for x in sorted(all_points - hit)]
    (work/"toggle.txt").write_text("\n".join(lines)+"\n", encoding="utf-8")
    from otu_listing import render
    render(work, RTL, lines)
    print("\n".join(lines[9:]))


if __name__ == "__main__":
    main()
