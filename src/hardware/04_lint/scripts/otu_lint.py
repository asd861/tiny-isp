"""Local OTU lint. Run python -B path/to/otu_lint.py from any directory.

Uses pyslang and yowasp-yosys. Checks the receiver, motion guard and structural top.
Only 04_lint/work/otu and 04_lint/reports/otu_lint.md are generated.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys


HERE = Path(__file__).resolve()
LINT = HERE.parents[1]
HW = LINT.parent
WORK = LINT / "work" / "otu"
REPORT = LINT / "reports" / "otu_lint.md"
CANDIDATES = ("otu_dvp_rx", "otu_motion_guard")
YOSYS = ("from yowasp_yosys import run_yosys; import sys; "
         "sys.exit(run_yosys(sys.argv[1:]))")


# GitHub ee4c63b, OTU specs section 2. The only extension is RX frame width.
# Keep the original port order. Guard observes READY and never drives it.
COMMON = [("clk", "input", 1), ("rst_n", "input", 1)]
INTERFACES = {
    "otu_dvp_rx": COMMON + [
        ("pix_in", "input", 4), ("cam_href", "input", 1),
        ("cam_vsync", "input", 1), ("cam_pclk", "input", 1),
        ("cfg_cam_if", "input", 5), ("cfg_fmt_gray8", "input", 1),
        ("m_axis_tdata", "output", 16), ("m_axis_tvalid", "output", 1),
        ("m_axis_tready", "input", 1), ("m_axis_tuser", "output", 2),
        ("m_axis_tlast", "output", 1), ("cfg_frame_w_div4", "input", 8),
    ],
    "otu_motion_guard": COMMON + [
        ("s_axis_tdata", "input", 16), ("s_axis_tvalid", "input", 1),
        ("s_axis_tready", "input", 1), ("s_axis_tuser", "input", 2),
        ("s_axis_tlast", "input", 1), ("cfg_motion_thresh", "input", 8),
        ("cfg_frame_w_div4", "input", 8), ("cfg_frame_h_div4", "input", 8),
        ("motion_hit", "output", 1),
    ],
}
INTERFACES["otu"] = INTERFACES["otu_dvp_rx"] + [
    port for port in INTERFACES["otu_motion_guard"]
    if port[0] in ("cfg_motion_thresh", "cfg_frame_h_div4", "motion_hit")
]


def files(top):
    return "otu_dvp_rx.v otu_motion_guard.v otu.v" if top == "otu" else top + ".v"


def slang(top):
    """Called in its own process so the native diagnostic stream goes to a log."""
    import pyslang
    driver = pyslang.driver.Driver()
    driver.addStandardArgs()
    driver.setTerminalColorsEnabled(False)
    args = "slang --lint-only -Weverything --top {} {}".format(top, files(top))
    print("pyslang", pyslang.__version__, args, flush=True)
    ok = (driver.parseCommandLine(args) and driver.processOptions()
          and driver.parseAllSources() and driver.runFullCompilation(True))
    errors = driver.diagEngine.numErrors
    warnings = driver.diagEngine.numWarnings
    print("errors={} warnings={}".format(errors, warnings))
    if not ok or errors or warnings:
        return 1
    # The spelling '=' is appropriate in functions and continuous assignments.
    # Inspect actual procedural AST nodes instead of grepping the whole file.
    kind = pyslang.syntax.SyntaxKind
    violations = []

    forbidden = {kind.MultiplyExpression, kind.DivideExpression, kind.ModExpression,
                 kind.PowerExpression, kind.MultiplyAssignmentExpression,
                 kind.DivideAssignmentExpression, kind.ModAssignmentExpression}

    def visit(node):
        if node.kind in forbidden:
            violations.append("Forbidden arithmetic: " + str(node).strip())
        if node.kind not in (kind.AlwaysBlock, kind.AlwaysCombBlock, kind.AlwaysFFBlock):
            return
        control = str(getattr(node.statement, "timingControl", ""))
        seq = node.kind == kind.AlwaysFFBlock or bool(re.search(r"\b(posedge|negedge)\b", control))

        def assignment(expr):
            if ((seq and expr.kind == kind.AssignmentExpression) or
                    (not seq and expr.kind == kind.NonblockingAssignmentExpression)):
                violations.append(str(expr).strip())

        node.statement.visit(assignment)

    for tree in driver.syntaxTrees:
        tree.root.visit(visit)
    for violation in violations:
        print("OTU RTL rule violation:", violation)
    return int(bool(violations))


def run(command, logfile, env):
    result = subprocess.run([sys.executable, "-B"] + command, cwd=WORK, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    log = result.stdout.decode("utf-8", errors="replace").replace("\r\n", "\n")
    (WORK / logfile).write_text(log, encoding="utf-8")
    if result.returncode:
        print(log[-1600:])
    return result.returncode == 0, log


def inspect_rtl(top, source, env):
    if not source.is_file():
        return False, "| {} | — | Missing source | — | — | FAIL |".format(top), 0
    content = source.read_bytes()
    (WORK / (top + ".v")).write_bytes(content)
    lint_ok, diag = run([str(HERE), "--slang", top], top + ".slang.log", env)
    ys = ("read_verilog {1}\nhierarchy -check -top {0}\nproc\nopt_clean\n"
          "check -assert\nselect -assert-none t:$dlatch t:$adlatch t:$dlatchsr t:$mul t:$div t:$divfloor t:$mod t:$modfloor t:$pow t:$macc t:$macc_v2\n"
          "stat\nwrite_json {0}.json\n").format(top, files(top))
    (WORK / (top + ".ys")).write_text(ys, encoding="ascii")
    yos_ok, log = run(["-c", YOSYS, "-s", top + ".ys"], top + ".yosys.log", env)
    warnings = re.findall(r"^\s*Warning:.*$", log, re.M | re.I)
    yos_ok = yos_ok and not warnings
    stats = "—"
    ff_bits = 0
    issues = []
    if yos_ok:
        design = json.loads((WORK / (top + ".json")).read_text(encoding="utf-8"))
        mod = design["modules"][top]
        ports = mod["ports"]
        cells = list(mod["cells"].values())
        divs = 0
        actual = [(name, port["direction"], len(port["bits"])) for name, port in ports.items()]
        if actual != INTERFACES[top] or mod.get("parameter_default_values"):
            issues.append("Unexpected port list or parameters for {}: {}".format(top, actual))
        if any(p.get("upto") or p.get("offset") or p.get("signed") for p in ports.values()):
            issues.append("Expected unsigned, zero-based descending ports")
        for c in cells:
            t = c["type"]
            if "dff" in t.lower():
                ff_bits += len(c["connections"]["Q"])
                if (t not in ("$adff", "$adffe") or
                        c["connections"]["CLK"] != ports["clk"]["bits"] or
                        c["connections"]["ARST"] != ports["rst_n"]["bits"] or
                        int(c["parameters"]["CLK_POLARITY"], 2) != 1 or
                        int(c["parameters"]["ARST_POLARITY"], 2) != 0):
                    issues.append("Unexpected clock or async reset in " + t)
            if t in ("$div", "$divfloor"):
                divs += 1
        if top == "otu":
            if sorted(c["type"] for c in cells) != sorted(CANDIDATES):
                issues.append("OTU must contain only one receiver and one guard")
            for cell in cells:
                kind = cell["type"]
                if kind not in CANDIDATES:
                    continue
                for pin, _, _ in INTERFACES[kind]:
                    bus = pin.replace("s_axis_", "m_axis_")
                    if cell["connections"].get(pin) != ports.get(bus, {}).get("bits"):
                        issues.append("Wrong connection: {}.{} to {}".format(kind, pin, bus))
        elif not ff_bits:
            issues.append("Expected sequential logic")
        stats = "{} FF bits, {} div, 0 latch, 0 mul".format(ff_bits, divs)
    if warnings or issues:
        print("\n".join(warnings + issues))
    (WORK / (top + ".rules.log")).write_text("\n".join(warnings + issues) or "PASS\n",
                                           encoding="utf-8")
    diag_count = re.search(r"errors=\d+ warnings=\d+", diag)
    diag_text = diag_count.group() if diag_count else "driver failure"
    ok = lint_ok and yos_ok and not issues
    line = "| {} | {} | {} | {} | {} | {} |".format(
        top, hashlib.sha256(content.replace(b"\r\n", b"\n")).hexdigest()[:12], diag_text,
        "PASS" if yos_ok else "FAIL", stats, "PASS" if ok else "FAIL")
    print(line)
    return ok, line, ff_bits


def main():
    WORK.mkdir(parents=True, exist_ok=True)
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    tool_root = env.get("OTU_TOOL_DIR")
    paths = [str(Path(tool_root) / d) for d in ("otu-dv", "synth")] if tool_root else []
    env["PYTHONPATH"] = os.pathsep.join(paths + list(filter(None, [env.get("PYTHONPATH")])))
    env.update(TEMP=str(WORK), TMP=str(WORK), TMPDIR=str(WORK),
               YOWASP_CACHE_DIR=str(WORK / "cache"), PYTHONUTF8="1")
    tops = [(top, HW / "01_rtl" / "otu" / top / (top + ".v")) for top in CANDIDATES]
    tops.append(("otu", HW / "01_rtl" / "otu" / "otu.v"))
    filelist = HW / "01_rtl" / "filelist.f"
    entries = filelist.read_text(encoding="utf-8").splitlines()
    expected = {p.relative_to(filelist.parent).as_posix() for _, p in tops}
    listed = {line.strip() for line in entries if line.strip().startswith("otu/")}
    actual = {p.relative_to(filelist.parent).as_posix() for p in (filelist.parent / "otu").rglob("*")
              if p.suffix in (".v", ".sv")}
    if listed != expected or actual != expected:
        raise ValueError("Expected exactly the OTU top, DVP receiver and motion guard")
    for _, source in tops:
        if entries.count(source.relative_to(filelist.parent).as_posix()) != 1:
            raise ValueError("Expected exactly one entry in filelist.f for " + source.name)
    rows = [inspect_rtl(top, source, env) for top, source in tops]
    passed = all(row[0] for row in rows)
    bits = sum(row[2] for row in rows)
    heading = ("| Top | SHA-256 prefix (LF) | pyslang | Yosys | RTLIL after proc + opt_clean | Result |\n"
               "|---|---|---|---|---|---|")
    report = [
        "# OTU local lint — " + ("PASS" if passed else "FAIL"),
        "Run `python -B src/hardware/04_lint/scripts/otu_lint.py` from the repository root. "
        "An absolute script path works from any directory. Requires pyslang 12.3.0 and "
        "yowasp-yosys 0.72, installed in Python or under OTU_TOOL_DIR/{otu-dv,synth}.",
        "## OTU candidate modules",
        heading + "\n" + "\n".join(row[1] for row in rows),
        ("The three rows have **{} FF bits** before mapping. Compare with the "
         "[project estimate](../../../full_info.md) of 165–185 for the entire OTU. "
         "The estimate is advisory and is separate from lint pass criteria.".format(bits))
        if all(row[0] for row in rows) else "Resolve candidate errors before comparing area.",
        "## Checks and limitations",
        "No waivers. Reject any pyslang error or warning with `--lint-only -Weverything`. "
        "Check blocking versus nonblocking assignment style in always blocks, port names, order, directions and widths (RX 13 + frame width, guard 11), "
        "positive clk and asynchronous active-low rst_n. Yosys runs read_verilog, hierarchy "
        "-check, proc, opt_clean, check -assert, explicit latch and arithmetic exclusions, "
        "stat and write_json. Yosys warnings fail the run.",
        "The top is checked for two instances only and exact pin connections. Counts refer to coarse RTLIL. "
        "The RTL syntax check rejects multiplication, division, remainder and exponentiation. "
        "Yosys rejects mul, div, divfloor, mod, modfloor, pow and macc cells across the hierarchy. "
        "Constant-coefficient shifts/adds and fixed slices implement luma and normalization. "
        "CDC, reset release, test coverage, timing and sign-off remain separate.",
        "Raw logs, input snapshots, Yosys scripts and JSON are under `04_lint/work/otu/`. "
        "Failure of either tool or any local rule makes the script exit nonzero.",
    ]
    REPORT.write_text("\n\n".join(report) + "\n", encoding="utf-8")
    return int(not passed)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--slang" and sys.argv[2] in CANDIDATES + ("otu",):
        sys.exit(slang(sys.argv[2]))
    sys.exit(main())
