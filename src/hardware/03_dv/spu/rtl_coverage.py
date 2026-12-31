"""Source probes for the SPU Verilog subset. Only edit a generated simulation copy."""

from collections import defaultdict
import re

import pyslang as ps
from pyslang import syntax as syn


def lint(path, sources=None):
    """Use full elaboration and dataflow analysis, including the child instances."""
    d = ps.driver.Driver()
    d.addStandardArgs()
    d.setTerminalColorsEnabled(False)
    client = ps.TextDiagnosticClient()
    d.diagEngine.clearClients()
    d.diagEngine.addClient(client)
    files = " ".join(f'"{src.as_posix()}"' for src in (sources or [path]))
    args = f'slang -Weverything --top {path.stem} {files}'
    ok = (d.parseCommandLine(args) and d.processOptions() and d.parseAllSources()
          and d.runFullCompilation(True))
    errors, warnings = d.diagEngine.numErrors, d.diagEngine.numWarnings
    text = (f"pyslang {ps.__version__}  {args}\n{client.getString()}"
            f"pyslang: errors={errors} warnings={warnings}\n")
    return ok and not (errors or warnings), text


def ports(tree, name):
    comp = ps.ast.Compilation()
    comp.addSyntaxTree(tree)
    top, = [inst for inst in comp.getRoot().topInstances if inst.name == name]
    return [(p.name, p.type.bitWidth) for p in top.body.portList
            if p.name not in ("clk", "rst_n")]


def toggle_probe(signals):
    names = ", ".join(n for n, _ in signals)
    width = sum(w for _, w in signals)
    # old and now are four-state. A transition involving X/Z can't produce
    # 1 in either mask. Only the accumulated hit masks are two-state.
    return f"""
    wire [{width-1}:0] qa_now = {{{names}}};
    reg  [{width-1}:0] qa_old;
    bit  [{width-1}:0] qa_rise, qa_fall;
    bit  [{width-1}:0] qa_zero, qa_one;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) qa_old = 'x;
        else begin
            qa_rise = qa_rise | (~qa_old & qa_now);
            qa_fall = qa_fall | (qa_old & ~qa_now);
            qa_zero = qa_zero | ~qa_now;
            qa_one = qa_one | qa_now;
            qa_old = qa_now;
        end
    end
    final $display("QA_PORT %b %b %b %b", qa_rise, qa_fall, qa_zero, qa_one);
"""


class Coverage:
    """Track procedural source lines, both arms of if and ?: and port directions."""

    def __init__(self, rtl, destination):
        self.name = rtl.stem
        self.source = rtl.read_bytes()
        tree = syn.SyntaxTree.fromText(self.source.decode("utf-8"))
        if tree.diagnostics:
            raise ValueError(f"Cannot instrument invalid syntax in {rtl}")
        self.signals = ports(tree, self.name)
        self.points = {}
        self.hits = defaultdict(int)
        self.instances = defaultdict(int)
        self.rise = self.fall = self.zero = self.one = 0
        self.edits = defaultdict(list)
        tree.root.visit(self._module)
        if self.name not in self.points:
            raise ValueError("Missing DUT")
        # slang's source ranges are byte offsets, exclusive at the right.
        result = self.source
        for pos in sorted(self.edits, reverse=True):
            result = result[:pos] + "".join(self.edits[pos]).encode() + result[pos:]
        destination.write_bytes(result)

    def _module(self, module):
        if not isinstance(module, syn.ModuleDeclarationSyntax):
            return
        name = module.header.name.valueText
        points = self.points[name] = []

        def visit(n):
            if isinstance(n, syn.ExpressionStatementSyntax):
                pos = n.sourceRange.start.offset
                line = 1 + self.source.count(b"\n", 0, pos)
                self.edits[pos].append(f"begin qa_hits[{len(points)}] = 1'b1; ")
                self.edits[n.sourceRange.end.offset].append(" end")
                points.append(("line", line, ""))
            elif isinstance(n, (syn.ConditionalStatementSyntax, syn.ConditionalExpressionSyntax)):
                pred = n.predicate.sourceRange
                pos = pred.start.offset
                line = 1 + self.source.count(b"\n", 0, n.sourceRange.start.offset)
                column = pos - self.source.rfind(b"\n", 0, pos)
                kind = "if" if isinstance(n, syn.ConditionalStatementSyntax) else "?:"
                expr = f"{column} {str(n.predicate).strip()}"
                # Reduction OR preserves Verilog truth and X. A multi-bit
                # predicate must never be truncated to its least significant bit.
                self.edits[pos].append(f"qa_decide({len(points)}, (|(")
                self.edits[pred.end.offset].append(")))")
                points.extend([(kind, line, expr + " = 0"), (kind, line, expr + " = 1"),
                               ("line" if kind == "if" else "eval", line, "")])
            elif isinstance(n, syn.StatementSyntax) and n.kind not in (
                    syn.SyntaxKind.TimingControlStatement, syn.SyntaxKind.SequentialBlockStatement):
                raise ValueError(f"Unsupported statement for code coverage: {n.kind}")

        module.visit(visit)
        if not points:
            raise ValueError(f"No executable probes for {name}")
        code = f"""
    bit [{len(points)-1}:0] qa_hits;
    function automatic qa_decide(input integer idx, input logic val);
        begin
            qa_hits[idx+2] = 1'b1;
            if (val === 1'b0) qa_hits[idx] = 1'b1;
            if (val === 1'b1) qa_hits[idx+1] = 1'b1;
            qa_decide = val;
        end
    endfunction
    final $display("QA_HITS {name} %m %b", qa_hits);
"""
        if name == self.name:
            code += toggle_probe(self.signals)
        self.edits[module.header.sourceRange.end.offset].append(code)

    def merge(self, output):
        seen = set()
        for module, instance, bits in re.findall(r"^QA_HITS (\S+) (\S+) ([01]+)$", output, re.M):
            if len(bits) != len(self.points[module]):
                raise ValueError("Invalid coverage bitmap")
            seen.add(module)
            self.hits[module] |= int(bits, 2)
            self.instances[(module, instance)] |= int(bits, 2)
        if seen != self.points.keys():
            raise RuntimeError(f"No final coverage data for {self.points.keys() - seen}")
        (rise, fall, zero, one), = re.findall(
            r"^QA_PORT ([01]+) ([01]+) ([01]+) ([01]+)$", output, re.M)
        if {len(v) for v in (rise, fall, zero, one)} != {sum(w for _, w in self.signals)}:
            raise ValueError("Invalid port coverage")
        self.rise |= int(rise, 2)
        self.fall |= int(fall, 2)
        self.zero |= int(zero, 2)
        self.one |= int(one, 2)

    def results(self):
        # Merge instances by source point. Also expose instance-specific holes.
        categories = {key: {} for key in ("line", "if", "?:", "toggle", "both_levels")}
        for name, probes in self.points.items():
            for idx, (kind, line, detail) in enumerate(probes):
                if kind == "eval":
                    continue
                label = f"{name} L{line} {detail}".strip()
                categories[kind][label] = categories[kind].get(label, False) or bool(
                    self.hits[name] & (1 << idx))
        shift = 0
        for name, width in reversed(self.signals):
            for i in range(width):
                pin = name if width == 1 else f"{name}[{i}]"
                categories["both_levels"][pin] = bool((self.zero & self.one) & (1 << shift))
                for direction, bits in (("0->1", self.rise), ("1->0", self.fall)):
                    categories["toggle"][f"{pin} {direction}"] = bool(bits & (1 << shift))
                shift += 1
        stats = {k: {"hit": sum(v.values()), "total": len(v),
                     "missed": [label for label, hit in v.items() if not hit]}
                 for k, v in categories.items()}
        return stats, categories

    def instance_misses(self):
        return {instance: [f"{kind} L{line} {expr}".strip()
                           for idx, (kind, line, expr) in enumerate(self.points[module])
                           if kind != "eval" and not (hits & (1 << idx))]
                for (module, instance), hits in self.instances.items()}
