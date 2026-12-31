#!/usr/bin/python3
"""Check that pmu.v is only a wiring level (00_spec/pmu/pmu.md section 5).

Allowed: one module `pmu` with parameters, ports and wires, and the instances of the submodules
whose ports are connected by name to a declared port or wire of the full width.
Everything else is an error: assign, always, initial, reg, wires with a value, expressions,
concatenations, bit selects, constants or nothing on a port, other cells, extra logic modules.
The complete netlist must be the one of pmu.md sections 2.1, 2.2 and 5: NETS lists for every
signal all pins that it joins, so a swapped, missing or extra connection is an error. This also
finds what a simulation cannot see, for example the raw reset pin on a submodule.

Adapted from 03_dv/cru/top/check_no_glue.py.
Usage: check_no_glue.py path/to/pmu.v     Exit code 0 = clean, 1 = violations, 2 = no file.
"""
import re
import sys

TOP = "pmu"
# "f" = pmu_fsm, "k" = pmu_clk_gen; the two pmu_pwr_seq have the instance names of the spec.
INSTANCES = {"pmu_fsm": ["f"], "pmu_pwr_seq": ["u_seq_otu", "u_seq_isp"], "pmu_clk_gen": ["k"]}
SUBMODULES = tuple(INSTANCES)
SAME_F = """cfg_ov_mode cfg_force_sleep cfg_force_stream cfg_auto_wake_en cfg_wake_irq_en cfg_dvfs_auto_en
    cfg_watch_period_cfg cfg_force_opp_sel frame_start motion_hit stats_done vdd_ready cap_energy_ok
    wake_irq cur_state cur_vid vdd_ready_sync cap_ok_sync""".split()
SAME_K = "clk rst_n cfg_cam_xclk_en cfg_cam_xclk_sel clk_otu clk_isp cam_xclk".split()
# Each net: a pmu port ("pmu.x") if it is one, and all submodule pins.
NETS = [{f"pmu.{n}", f"f.{n}"} for n in SAME_F] + [{f"pmu.{n}", f"k.{n}"} for n in SAME_K] + [
    {"pmu.clk_opp", "k.clk_opp", "f.clk", "u_seq_otu.clk", "u_seq_isp.clk"},
    {"pmu.rst_sync_n", "k.rst_sync_n", "f.rst_n", "u_seq_otu.rst_n", "u_seq_isp.rst_n"},
    {"pmu.soft_rst_pulse", "f.soft_rst_pulse", "u_seq_otu.soft_rst_pulse", "u_seq_isp.soft_rst_pulse"},
    {"f.cur_opp", "k.cur_opp"},
    {"f.otu_req", "u_seq_otu.req", "k.otu_req"},
    {"f.isp_req", "u_seq_isp.req"},
    {"u_seq_otu.clk_en", "k.otu_clk_en"},
    {"u_seq_isp.clk_en", "k.isp_clk_en"},
    {"u_seq_otu.on", "f.otu_on"},
    {"u_seq_otu.off", "f.otu_off"},
    {"pmu.sys_active", "u_seq_isp.on", "f.isp_on"},
    {"u_seq_isp.off", "f.isp_off"},
    {"pmu.otu_pwr_en", "u_seq_otu.pwr_en"}, {"pmu.isp_pwr_en", "u_seq_isp.pwr_en"},
    {"pmu.otu_rst_n", "u_seq_otu.dom_rst_n"}, {"pmu.isp_rst_n", "u_seq_isp.dom_rst_n"},
    {"pmu.otu_iso_en", "u_seq_otu.iso_en"}, {"pmu.isp_iso_en", "u_seq_isp.iso_en"},
]
PARAMS = {"f": {"WATCH_SCALE_W", "VDD_SETTLE_W", "QUIET_FRAMES"},
          "u_seq_otu": {"PWR_WAIT"}, "u_seq_isp": {"PWR_WAIT"}, "k": set()}
DEFAULTS = {"WATCH_SCALE_W": "20", "VDD_SETTLE_W": "8", "QUIET_FRAMES": "16", "PWR_WAIT": "15"}
ID = r"[A-Za-z_]\w*"
RANGE = r"(?:\[[^\[\]]*\]\s*)?"
errors = []


def error(msg, text=""):
    errors.append(msg + (": " + " ".join(text.split())[:200] if text else ""))


def split_top(text, sep):
    """Split at sep outside of all brackets."""
    parts, depth, cur = [], 0, ""
    for ch in text:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == sep and depth == 0:
            parts.append(cur)
            cur = ""
        else:
            cur += ch
    return parts + [cur]


def take_paren(text):
    """text starts with '(': return (inside, rest)."""
    depth = 0
    for i, ch in enumerate(text):
        depth += (ch == "(") - (ch == ")")
        if depth == 0:
            return text[1:i], text[i + 1:]
    error("brackets do not match", text)
    return text[1:], ""


def connections(text, inst):
    """Named connections `.port(expression)`; returns [(port, expression)]."""
    out = []
    for item in split_top(text, ","):
        m = re.fullmatch(rf"\s*\.\s*({ID})\s*\((.*)\)\s*", item, re.S)
        if m:
            out.append((m.group(1), m.group(2).strip()))
        else:
            error(f"{inst}: connection is not of the form .port(signal)", item)
    return out


def check(src):
    src = re.sub(r"/\*.*?\*/|//[^\n]*", " ", src, flags=re.S)
    src = re.sub(r"\(\*.*?\*\)", " ", src, flags=re.S)
    for line in re.findall(r"`[^\n]*", src):
        if not re.match(r"`(default_nettype|timescale|resetall)\b", line):
            error("compiler directive or macro", line)
    src = re.sub(r"`[^\n]*", " ", src)

    if len(re.findall(r"\bmodule\b", src)) != 1:
        error("the file must contain exactly one module")
    m = re.fullmatch(rf"\s*module\s+({ID})\s*(.*?)\bendmodule\b(?:\s*:\s*{ID})?\s*", src, re.S)
    if not m:
        error("no module found, or text outside of the module")
        return
    if m.group(1) != TOP:
        error(f"the module is not named {TOP}", m.group(1))
    rest, names, params, joined, defaults = m.group(2).strip(), set(), set(), {}, {}

    if rest.startswith("#"):
        inside, rest = take_paren(rest[1:].strip())
        for item in split_top(inside, ","):
            p = re.fullmatch(rf"\s*(?:parameter\s+)?(?:integer\s+)?{RANGE}({ID})\s*=\s*([\w']+)\s*", item)
            if p:
                params.add(p.group(1))
                defaults[p.group(1)] = p.group(2)
            else:
                error("parameter", item)
    rest = rest.strip()
    if rest.startswith("("):
        inside, rest = take_paren(rest)
        direction = False
        for item in split_top(inside, ","):
            p = re.fullmatch(rf"\s*((?:input|output|inout)\b)?\s*(?:wire\b)?\s*{RANGE}({ID})\s*", item)
            direction = direction or bool(p and p.group(1))
            if p and direction and p.group(2) not in ("reg", "logic"):
                names.add(p.group(2))
                joined[p.group(2)] = {f"{TOP}.{p.group(2)}"}
            else:
                error("port is not a plain wire port", item)

    body = split_top(rest.strip().lstrip(";"), ";")
    if body[-1].strip():
        error("text without ';' at the end", body[-1])
    instances = []
    for st in (s.strip() for s in body[:-1]):
        if not st:
            continue
        p = re.fullmatch(rf"(?:(?:input|output|inout)\s*(?:wire\b)?|wire)\s*{RANGE}({ID}(?:\s*,\s*{ID})*)", st)
        if p:
            names.update(re.split(r"\s*,\s*", p.group(1)))
            continue
        p = re.fullmatch(rf"(?:localparam|parameter)\s*{RANGE}({ID})\s*=\s*[\w']+", st)
        if p:
            params.add(p.group(1))
            continue
        p = re.match(rf"({ID})\b\s*", st)
        if p and p.group(1) in SUBMODULES:
            instances.append((p.group(1), st[p.end():]))
        else:
            error("not a wire declaration or an instance of a submodule", st)

    seen = []
    for mod, text in instances:
        overrides = []
        if text.startswith("#"):
            inside, text = take_paren(text[1:].strip())
            overrides = connections(inside, mod)
        p = re.match(rf"\s*({ID})\s*(?=\()", text)
        if not p:
            error(f"{mod}: instance", text)
            continue
        inst = p.group(1) if len(INSTANCES[mod]) > 1 else INSTANCES[mod][0]
        seen.append((mod, inst))
        for port, expr in overrides:
            if expr != port or expr not in params:
                error(f"{inst}: parameter {port} is not set by the parameter {port} of {TOP}", expr)
        if {port for port, _ in overrides} != PARAMS.get(inst, set()):
            error(f"{inst}: parameters set", ", ".join(port for port, _ in overrides) or "none")
        inside, tail = take_paren(text[p.end():])
        if tail.strip():
            error(f"{mod}: more than one instance in a statement", tail)
        for port, expr in connections(inside, mod):
            if expr == "":
                error(f"{mod}: port {port} is not connected")
            elif expr not in names:
                error(f"{mod}: port {port} is not connected to a declared port or wire", expr)
            else:
                joined.setdefault(expr, set()).add(f"{inst}.{port}")
    if sorted(seen) != sorted((mod, i) for mod in INSTANCES for i in INSTANCES[mod]):
        error("instances", ", ".join(f"{mod} {i}" for mod, i in seen))
    if defaults != DEFAULTS:
        error("parameters or default values differ from pmu.md section 2.1", str(defaults))
    found = list(joined.values())
    for pins in NETS:
        if pins not in found:
            near = max(found, key=lambda q: len(q & pins), default=set())
            error("missing net {" + " ".join(sorted(pins)) + "}, closest: {" + " ".join(sorted(near)) + "}")
    for sig, pins in sorted(joined.items()):
        if pins not in NETS:
            error(f"net {sig} is not in the spec", "{" + " ".join(sorted(pins)) + "}")
    for sig in sorted(names - set(joined)):
        error("wire without a connection", sig)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    try:
        with open(sys.argv[1]) as f:
            check(f.read())
    except OSError as e:
        print(f"ERROR {e}")
        sys.exit(2)
    for e in errors:
        print("ERROR glue logic check:", e)
    print("GLUE CHECK", "FAILED" if errors else "PASSED")
    sys.exit(1 if errors else 0)
