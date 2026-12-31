"""Shared pre-simulation stimuli, post-simulation bit comparison and XCRG summaries."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[4]
RUN = ROOT / "runs" / "vivado"
SIM = RUN / "vectors"
sys.path[:0] = [str(ROOT / "src/software"), str(ROOT / "runs/python-deps")]


def coverage(folder, names):
    """Only report the requested RTL pages, not the testbench or glbl."""
    result = {}
    for page in folder.glob("mod[0-9]*.html"):
        html = page.read_text(encoding="utf-8", errors="replace")
        for name in names:
            if f"Module Summary of {name} " not in html:
                continue
            row = dict(page=page.name)
            for kind in ("Statement", "Condition"):
                marker = f"{kind} Coverage Summary for Module : {name}"
                if marker not in html:
                    continue
                table = html.split(marker, 1)[1].split("</table>", 1)[0]
                values = [int(i) for i in re.findall(r"<td [^>]*>\s*(\d+)\s*</td>", table)]
                if kind == "Statement":
                    row["lines"] = values.pop(0)
                if len(values) >= 3:
                    total, hits, misses = values[:3]
                    if total != hits + misses:
                        raise ValueError(f"Unexpected XCRG table in {page}")
                    row[kind.lower()] = [hits, total]
            result[name] = row
    for name in names:
        if "statement" not in result.get(name, {}):
            raise ValueError(f"Missing XCRG DUT report for {name} in {folder}")
    return result


def run(name, vectors, dut_modules=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--generate", action="store_true")
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--coverage", action="store_true")
    args = parser.parse_args()
    folder = RUN / "results" / ("tb_" + name)
    suite = "full" if args.full else "quick"
    inputs = SIM / (name + "_in.txt")
    outputs = SIM / (name + "_out.txt")
    manifest = folder / (suite + "_stimuli.json")
    folder.mkdir(parents=True, exist_ok=True)
    SIM.mkdir(parents=True, exist_ok=True)
    if args.generate:
        stats = {}
        digest = hashlib.sha256()
        count = 0
        with inputs.open("wb") as f:
            for stim, expected, mask in vectors(args.full, stats):
                if min(stim, expected, mask) < 0 or max(stim, expected, mask) >= 1 << 128 or not mask:
                    raise ValueError(f"Invalid vector at {count}")
                line = f"{stim:x} {expected:x} {mask:x}\n".encode("ascii")
                digest.update(line)
                f.write(line)
                count += 1
        if count == 0:
            raise ValueError("Empty stimulus")
        meta = dict(name=name, suite=suite, cycles=count, sha256=digest.hexdigest(), stats=stats)
        manifest.write_text(json.dumps(meta, indent=2), encoding="utf-8")
        print("Stimuli", meta, flush=True)
        return
    meta = json.loads(manifest.read_text(encoding="utf-8"))
    compared = 0
    rise = fall = old = old_mask = union = 0
    digest = hashlib.sha256()
    with inputs.open("rb") as src, outputs.open("rb") as rtl:
        for n, line in enumerate(src):
            digest.update(line)
            stim, exp, mask = (int(v, 16) for v in line.split())
            val = rtl.readline().strip()
            try:
                actual = int(val, 16)
            except ValueError:
                raise ValueError(f"{name} missing or X/Z at cycle {n}: {val!r}") from None
            diff = (actual ^ exp) & mask
            if diff:
                raise ValueError(f"{name} cycle={n} input={stim:x} got={actual:x} "
                                 f"expected={exp:x} mask={mask:x} xor={diff:x}")
            stable_mask = mask & old_mask
            rise |= actual & ~old & stable_mask
            fall |= old & ~actual & stable_mask
            union |= mask
            old, old_mask = actual, mask
            compared += mask.bit_count()
        if rtl.readline() or n + 1 != meta["cycles"] or digest.hexdigest() != meta["sha256"]:
            raise ValueError("Extra cycles, wrong input file, or changed stimulus")
    meta.update(compared_bits=compared, mismatches=0, sampled_toggle=[
        (rise & fall).bit_count(), union.bit_count()], missing_toggle_mask=hex(union ^ (rise & fall)))
    if args.coverage:
        meta["coverage"] = coverage(folder / (suite + "_xcrg"), dut_modules or [name])
    (folder / (suite + ".json")).write_text(json.dumps(meta, indent=2), encoding="utf-8")
    print("PASS", meta)
