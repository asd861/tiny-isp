"""Source probes for these OTU RTL modules, inserted into temporary copies only.

Counts each procedural expression statement, both outcomes of every if and ?:,
and explicitly implemented case items. No fabricated denominators for continuous
assignments, implicit defaults, logic cones, loops, assertions, MC/DC or toggles.
"""
import json
from collections import defaultdict
from pathlib import Path

import pyslang


def instrument(source, dest):
    data = source.read_bytes()
    tree = pyslang.syntax.SyntaxTree.fromFile(str(source))
    if len(tree.diagnostics):
        raise RuntimeError("Cannot instrument {}".format(source))
    edits = []
    points = []
    headers = []

    def point(node, kind, outcome):
        rng = node.sourceRange
        points.append(dict(line=tree.sourceManager.getLineNumber(rng.start),
                           code=data[rng.start.offset:rng.end.offset].decode().strip(),
                           category=kind, outcome=outcome))
        return len(points) - 1

    def insert(pos, text):
        edits.append((pos, text.encode("ascii")))

    def visit(node):
        kind = node.kind.name
        if kind == "ModuleDeclaration":
            headers.append(node.header.sourceRange.end.offset)
        elif kind == "ExpressionStatement":
            idx = point(node, "statement", "execute")
            insert(node.sourceRange.start.offset, "begin __cov_bits[{}]=1'b1; ".format(idx))
            insert(node.sourceRange.end.offset, " end")
        elif kind == "ConditionalPredicate":
            tag = "if" if node.parent.kind.name == "ConditionalStatement" else "ternary"
            idx = point(node, tag, "false")
            point(node, tag, "true")
            insert(node.sourceRange.start.offset, "__cov_pred({0}, (|(".format(idx))
            insert(node.sourceRange.end.offset, ")))")
        elif kind == "StandardCaseItem":
            # Wrap the case body; statement probes go inside this block.
            idx = point(node, "case", "selected")
            insert(node.clause.sourceRange.start.offset, "begin __cov_bits[{}]=1'b1; ".format(idx))
            insert(node.clause.sourceRange.end.offset, " end")

    tree.root.visit(visit)
    if len(headers) != 1 or not points:
        raise ValueError("One design module with executable statements expected per file")
    insert(headers[0], """
    reg [%d:0] __cov_bits;
    function automatic __cov_pred(input integer n, input value);
        begin
            if (value === 1'b0) __cov_bits[n]=1'b1;
            if (value === 1'b1) __cov_bits[n+1]=1'b1;
            __cov_pred=value;
        end
    endfunction
    final $display("COVERAGE %s %%b",__cov_bits);
""" % (len(points)-1, source.stem))
    # Preserve parent-before-child order when probes begin on the same byte.
    for offset, text in sorted(reversed(edits), key=lambda pair: -pair[0]):
        data = data[:offset]+text+data[offset:]
    dest.write_bytes(data)
    return points


def report(work, design, runs):
    result = {}
    text = ["OTU RTL | executed probes / instrumented probes"]
    for name, points in design.items():
        probes = defaultdict(set)
        for run, log in runs.items():
            for line in log.splitlines():
                if not line.startswith("COVERAGE " + name + " "):
                    continue
                bitmap = line.split()[-1]
                if len(bitmap) != len(points):
                    raise RuntimeError("Wrong map length")
                for i, bit in enumerate(reversed(bitmap)):
                    if bit == "1":
                        probes[i].add(run)
        if not probes:
            raise RuntimeError("No executed probes for " + name)
        for i, item in enumerate(points):
            item["hit_by"] = sorted(probes[i])
        summary = {}
        for key in ("statement", "if", "ternary", "case"):
            selected = [p for p in points if p["category"] == key]
            if selected:
                hit = sum(bool(p["hit_by"]) for p in selected)
                summary[key] = [hit, len(selected)]
                text.append("{} {} {}/{} ({:.2f}%)".format(
                    name, key, hit, len(selected), 100.0*hit/len(selected)))
        for p in points:
            if not p["hit_by"]:
                text.append("  MISS L{} {} {} {}".format(p["line"], p["category"],p["outcome"],p["code"]))
        result[name] = dict(summary=summary, points=points)
    (work/"coverage.json").write_text(json.dumps(result,indent=2), encoding="utf-8")
    (work/"coverage.txt").write_text("\n".join(text)+"\n",encoding="utf-8")
    print("\n".join(text))
