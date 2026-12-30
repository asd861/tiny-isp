#!/usr/bin/python3
"""Check that cru.v is only a wiring level (00_spec/cru/cru.md section 5).

Allowed: one module `cru` with parameters, ports and wires, and one instance of each submodule
whose ports are connected by name to a declared port or wire of the full width.
Everything else is an error: assign, always, initial, reg, wires with a value, expressions,
concatenations, bit selects, constants or nothing on a port, other cells, extra logic modules.
A signal must also join only submodule ports of the same name, and a cru port only the submodule
ports with its own name (section 2.2 and the connection table in section 5).

Usage: check_no_glue.py path/to/cru.v     Exit code 0 = clean, 1 = violations, 2 = no file.
"""
import re
import sys

SUBMODULES = ("cfg_if", "cdc_bridge", "reglist", "in_mux")
ID = r"[A-Za-z_]\w*"
RANGE = r"(?:\[[^\[\]]*\]\s*)?"
errors = []


def error(msg, text=""):
    errors.append(msg + (": " + " ".join(text.split())[:90] if text else ""))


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
    if m.group(1) != "cru":
        error("the module is not named cru", m.group(1))
    rest, names, params, joined = m.group(2).strip(), set(), set(), {}

    if rest.startswith("#"):
        inside, rest = take_paren(rest[1:].strip())
        for item in split_top(inside, ","):
            p = re.fullmatch(rf"\s*(?:parameter\s+)?{RANGE}({ID})\s*=\s*[\w']+\s*", item)
            params.add(p.group(1)) if p else error("parameter", item)
    rest = rest.strip()
    if rest.startswith("("):
        inside, rest = take_paren(rest)
        direction = False
        for item in split_top(inside, ","):
            p = re.fullmatch(rf"\s*((?:input|output|inout)\b)?\s*(?:wire\b)?\s*{RANGE}({ID})\s*", item)
            direction = direction or bool(p and p.group(1))
            if p and direction and p.group(2) not in ("reg", "logic"):
                names.add(p.group(2))
                joined[p.group(2)] = {p.group(2)}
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

    for mod, text in instances:
        if text.startswith("#"):
            inside, text = take_paren(text[1:].strip())
            for port, expr in connections(inside, mod):
                if expr not in params:
                    error(f"{mod}: parameter {port} is not set by a parameter of cru", expr)
        p = re.match(rf"\s*({ID})\s*(?=\()", text)
        if not p:
            error(f"{mod}: instance", text)
            continue
        inside, tail = take_paren(text[p.end():])
        if tail.strip():
            error(f"{mod}: more than one instance in a statement", tail)
        for port, expr in connections(inside, mod):
            if expr == "":
                error(f"{mod}: port {port} is not connected")
            elif expr not in names:
                error(f"{mod}: port {port} is not connected to a declared port or wire", expr)
            else:
                joined.setdefault(expr, set()).add(port)
    for sig, ports in sorted(joined.items()):
        if len(ports) != 1:
            error(f"{sig} joins ports of different names", ", ".join(sorted(ports)))
    for mod in SUBMODULES:
        n = sum(1 for i in instances if i[0] == mod)
        if n != 1:
            error(f"{mod}: {n} instances instead of 1")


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
