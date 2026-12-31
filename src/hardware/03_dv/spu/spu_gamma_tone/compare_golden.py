"""Replay XSim pin samples through the unmodified Python Golden Model."""

import argparse
import json
from pathlib import Path
import re
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]
VIVADO = ROOT / "runs" / "vivado"
XSIM = VIVADO / "tiny_isp_sim.sim" / "sim_1" / "behav" / "xsim"
SEEDS = (0x1A2B3C4D, 0xDEADBEEF, 0xC0FFEE01)
SEED_CYCLES = 4100  # reset, 4096 random cycles, accept waiting input, drain, idle
sys.path.insert(0, str(ROOT / "src" / "software"))
sys.path.append(str(ROOT / "runs" / "python-deps"))

from general.axis import Beat
from submodules.spu_gamma_tone import GammaTone, build_lut6


def check_tables():
    """Catch a stale table even if an affected input is absent from a short run."""
    tb = (HERE / "tb_spu_gamma_tone.sv").read_text(encoding="utf-8")
    tables = dict(re.findall(r"GOLD([0-3])\s*=\s*384'h([0-9A-Fa-f]{96})", tb))
    for mode in range(4):
        packed = sum(y << (6 * x) for x, y in enumerate(build_lut6(mode)))
        if int(tables.get(str(mode), "0"), 16) != packed:
            raise ValueError(f"GOLD{mode} differs from Python build_lut6")


def compare(lines, full):
    model = GammaTone()
    # Each entry represents {frame_en, frame_sel, LEFT_RAW, RGB565}.
    seen = bytearray(1 << 20)
    cycles = accepted = delivered = canceled = stalls = sof_waits = eol_stalls = 0
    frame_cfg = 0
    pending = False
    waiting = None
    extra = 1048576 if full else 0
    prefix = 4652 + extra
    random_runs = []
    for cycles, line in enumerate(lines, 1):
        try:
            control, payload, handshake, observed = line.split()
            ctl, word, hs = (int(x, 16) for x in (control, payload, handshake))
            if not (0 <= ctl < 64 and 0 <= word < 2**19 and 0 <= hs < 4):
                raise ValueError("input or handshake outside port width")
            rst_n, cfg, valid, sink = ctl >> 5, (ctl >> 2) & 7, (ctl >> 1) & 1, ctl & 1
            beat = Beat(word & 0xFFFF, (word >> 16) & 3, word >> 18) if valid else None
            if waiting and rst_n and (beat != waiting[0] or
                                     (beat.tuser & 1 and cfg != waiting[1])):
                raise ValueError("driver dropped or changed a stalled input or SOF config")
            ready, output = model.step(beat, m_ready=sink, en_gamma=cfg >> 2,
                                       gamma_sel=cfg & 3, rst_n=rst_n)
            waiting = (beat, cfg) if rst_n and valid and not ready else None
            expected_hs = (int(ready) << 1) | int(output is not None)
            if hs != expected_hs:
                raise ValueError(f"ready/valid RTL={hs:02b} Python={expected_hs:02b}")
            if output is not None:
                expected = (output.tlast << 18) | (output.tuser << 16) | output.tdata
                # An invalid output may contain Xs. A valid one must be fully known,
                # including every stalled cycle before the final output handshake.
                actual = int(observed, 16)
                if actual != expected:
                    raise ValueError(f"last/user/data RTL={actual:05X} Python={expected:05X} "
                                     f"XOR={actual ^ expected:05X}")
                if sink:
                    delivered += 1
                    pending = False
                else:
                    stalls += 1
                    eol_stalls += output.tlast
                    sof_waits += int(valid and (beat.tuser & 1))
            if not rst_n:
                canceled += int(pending)
                pending = False
                frame_cfg = 0
            elif ready and valid:
                accepted += 1
                pending = True
                if beat.tuser & 1:
                    frame_cfg = cfg
                seen[(frame_cfg << 17) | ((beat.tuser >> 1) << 16) | beat.tdata] = 1

            if cycles == prefix:
                if (accepted, delivered, canceled, pending, waiting) != (
                        4102 + extra, 4101 + extra, 1, False, None):
                    raise ValueError("bad directed/exhaustive counts or drain")
                if full and not all(seen):
                    raise ValueError("incomplete pixel/config/raw sweep before random tests")
            elif cycles > prefix:
                index, offset = divmod(cycles - prefix - 1, SEED_CYCLES)
                if index >= len(SEEDS):
                    raise ValueError("unexpected data after last seed")
                if offset == 0:
                    if rst_n:
                        raise ValueError("missing seed reset")
                    start = accepted, delivered, canceled, stalls, sof_waits, eol_stalls
                    bubbles = replace = streak = longest = 0
                elif offset <= 4096:
                    bubbles += int(rst_n and not valid)
                    replace += int(bool(valid and ready and sink and output is not None))
                    streak = streak + 1 if output is not None and not sink else 0
                    longest = max(streak, longest)
                if offset == SEED_CYCLES - 1:
                    if (pending or waiting or accepted != delivered + canceled or
                            canceled == start[2] or not bubbles or not replace or longest < 8):
                        raise ValueError("incomplete random coverage or missing drain")
                    random_runs.append(dict(seed=f"{SEEDS[index]:08X}", accepted=accepted-start[0],
                                            delivered=delivered-start[1], reset_canceled=canceled-start[2],
                                            stalls=stalls-start[3], sof_waits=sof_waits-start[4],
                                            eol_stalls=eol_stalls-start[5], bubbles=bubbles,
                                            simultaneous=replace, longest_stall=longest))
        except ValueError as err:
            raise ValueError(f"cycle {cycles}, pins [{line.strip()}], {err}") from err

    distinct = sum(seen)
    if cycles != prefix + SEED_CYCLES * len(SEEDS):
        raise ValueError(f"Incomplete or wrong run, observed {cycles} cycles")
    if not (stalls and sof_waits and eol_stalls) or (full and distinct != len(seen)):
        raise ValueError(f"Missing coverage: distinct={distinct} stalls={stalls} "
                         f"sof_waits={sof_waits} eol_stalls={eol_stalls}")
    return dict(result="PASS", cycles=cycles, accepted=accepted, delivered=delivered,
                reset_canceled=canceled, stalls=stalls, sof_waits=sof_waits,
                eol_stalls=eol_stalls, unique_pixel_config_raw=distinct,
                valid_payloads_checked=delivered + stalls, payload_width=19,
                handshake_bits_checked=cycles * 2, mismatches=0, random_runs=random_runs)


def read_coverage(folder, cycles):
    """Use only the XCRG 2022.1 DUT page, never the top/TB percentage."""
    pages = [(p, p.read_text(encoding="utf-8", errors="replace"))
             for p in folder.glob("mod[0-9]*.html")]
    [(page, html)] = [(p, h) for p, h in pages if "Module Summary of spu_gamma_tone " in h]
    stmt, cond = html.split("Statement Coverage Summary for Module : spu_gamma_tone")[1].split(
        "Condition Coverage Summary for Module : spu_gamma_tone")
    cond = cond.split("Statement Coverage Summary for Instance")[0]

    def totals(section):
        table = section.split("</table>", 1)[0]
        return [int(v) for v in re.findall(r"<td [^>]*>\s*(\d+)\s*</td>", table)]

    lines, statements, covered, missed = totals(stmt)[:4]
    conditions, checked, missing = totals(cond)[:3]
    if missed or missing or statements != covered or conditions != checked:
        raise ValueError(f"Incomplete XCRG statement/condition coverage in {page}")

    # In this RTL seven arithmetic ifs have explicit TRUE and FALSE rows.
    # Compute the other four ifs from their evaluation and body counts. The
    # report counts each statement, so only use single-statement control rows.
    counts = {}
    for row in re.findall(r"<tr [^>]*>(.*?)</tr>", stmt, re.S):
        cells = re.findall(r"<td [^>]*>(.*?)</td>", row, re.S)
        if len(cells) == 4 and cells[0].isdigit() and cells[2].strip().isdigit():
            counts[int(cells[0])] = int(cells[2])
    paths = {}
    for row in re.findall(r"<tr [^>]*>(.*?)</tr>", cond, re.S):
        cells = re.findall(r"<td [^>]*>(.*?)</td>", row, re.S)
        if len(cells) != 3:
            continue
        if cells[0].strip():
            line = int(cells[0])
        side = re.search(r"__(TRUE|FALSE)", cells[1]).group(1)
        paths.setdefault(line, {})[side] = int(cells[2])
    if len(paths) != conditions or any(len(sides) != 2 for sides in paths.values()):
        raise ValueError("Unexpected XCRG condition rows")

    rtl = ROOT / "src/hardware/01_rtl/spu/spu_gamma_tone/spu_gamma_tone.v"
    code = [s.partition("//")[0].strip() for s in rtl.read_text(encoding="utf-8").splitlines()]

    def locate(prefix):
        [number] = [n for n, source in enumerate(code, 1) if source.startswith(prefix)]
        return number

    for name in ("if (!rst_n)", "if (take_in && sof)", "if (s_axis_tready)", "if (take_in)"):
        n = locate(name)
        paths[n] = {"TRUE": counts[n + 1], "FALSE": counts[n] - counts[n + 1]}
    if counts[locate("if (!rst_n)")] != cycles:
        raise ValueError("XCRG and the pin trace are from different runs")
    if set(paths) != {n for n, s in enumerate(code, 1) if re.search(r"\bif\s*\(", s)}:
        raise ValueError("Update branch mapping for changed RTL")
    arms = {name: counts[locate(name + ":")] for name in ("LINEAR", "default")}
    for name in ("SRGB", "NIGHT", "SCURVE"):
        arms[name] = sum(paths[locate(name + ":") + 1].values())
    if sum(arms.values()) != counts[locate("case (sel)")]:
        raise ValueError("Inconsistent case arm counts")
    hits = list(arms.values()) + [n for pair in paths.values() for n in pair.values()]
    if min(hits) <= 0:
        raise ValueError(f"Missing procedural branch outcomes: {paths} {arms}")

    log = (VIVADO / "logs/vivado.log").read_text(encoding="utf-8", errors="replace")
    rise, fall = re.search(r"PASS sampled toggle rise=(\w+) fall=(\w+)", log).groups()
    if (int(rise, 16), int(fall, 16)) != ((1 << 92) - 1,) * 2:
        raise ValueError("Missing sampled toggle directions")
    return dict(xcrg_page=page.name, xcrg_lines=lines, xcrg_statements=statements,
                covered_statements=covered, xcrg_conditions=conditions, covered_conditions=checked,
                derived_if_hits=paths, derived_case_hits=arms, procedural_outcomes=len(hits),
                sampled_rise_mask=rise, sampled_fall_mask=fall)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true", help="require all 2^20 combinations")
    parser.add_argument("--coverage", action="store_true", help="check matching XCRG and probe results")
    args = parser.parse_args()
    check_tables()
    with (XSIM / "gamma_cycles.txt").open(encoding="ascii") as trace:
        result = compare(trace, args.full)
    out = VIVADO / "results" / "tb_spu_gamma_tone"
    out.mkdir(parents=True, exist_ok=True)
    report = out / ("full.json" if args.full else "quick.json")
    if args.coverage:
        result["coverage"] = read_coverage(out / (report.stem + "_xcrg"), result["cycles"])
        log = (VIVADO / "logs/vivado.log").read_text(encoding="utf-8", errors="replace")
        for row in result["random_runs"]:
            marker = ("PASS random seed={seed} in={accepted} out={delivered} "
                      "canceled={reset_canceled} bubbles={bubbles} simultaneous={simultaneous} "
                      "longest_stall={longest_stall}").format(**row)
            if marker.lower() not in log.lower():
                raise ValueError("Random phase differs from XSim log: " + marker)
    report.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print("PASS GammaTone.step vs XSim: {cycles} cycles, {delivered} delivered, "
          "{reset_canceled} reset-canceled, {mismatches} mismatches".format(**result))
    if args.coverage:
        print("DUT statements {covered_statements}/{xcrg_statements}, conditions "
              "{covered_conditions}/{xcrg_conditions}, derived procedural outcomes "
              "{procedural_outcomes}, sampled toggles 92/92 both ways".format(**result["coverage"]))
    print(f"Report: {report}")


if __name__ == "__main__":
    main()
