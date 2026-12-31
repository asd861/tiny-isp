"""Run SPU lint, reproducible timing tests and RTL coverage. See QUALITY.md."""

import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from rtl_coverage import Coverage, lint

HERE = Path(__file__).resolve().parent
HW = HERE.parents[1]
SW = HW.parent / "software"
sys.path.insert(0, str(SW))
STATS = "spu_3a_stats"
MODULES = ("spu_in_unpack", "spu_blc_dpc", "spu_wb_gain", STATS)
STATS_VECTORS = SW / "out/quality" / STATS
REPORT = HERE / "work"
STRICT = ["-g2005", "-gstrict-expr-width", "-gstrict-ca-eval", "-Wall",
          "-Wimplicit", "-Wportbind", "-Wselect-range", "-Wtimescale"]
MARKERS = {"protocol": ("PASS unpack protocol",),
           "stats_limits": ("PASS stats limits", "PASS stats overflow")}


def run(work, command, log):
    env = dict(os.environ, TMP=str(work), TEMP=str(work), TMPDIR=str(work))
    proc = subprocess.run(command, input=b"", cwd=work, env=env, timeout=300,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    output = proc.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
    log.write("$ " + subprocess.list2cmdline(command) + "\n" + output)
    log.flush()
    if proc.returncode or re.search(r"\b(?:warning|error|fatal):", output, re.I):
        raise RuntimeError(f"Command failed or emitted diagnostics. See {log.name}\n{output[-800:]}")
    return output


def cases(module):
    """Yield label, bench, parameters, plusargs and expected randomized transfers."""
    directory = SW / "out/quality" / module
    top = "tb_" + module
    if module == STATS:
        yield "stats_limits", "tb_stats_limits", {}, ["+overflow"], 0
        yield "snoop", top, {}, [], 2 * 160 * 120
        return
    if module == "spu_in_unpack":
        from submodules.spu_in_unpack.rtl_vectors import write_rtl_vectors

        yield "protocol", "tb_unpack_protocol", {}, [], 0
        paths = {"video_rgb565", "video_gray8", "video_otu"}
        directed = {"rgb565_lsb", "gray8_lsb", "otu_zero", "gray_all_lsb",
                    "rgb_4x1020", "rgb_1020x4"}
        for case in write_rtl_vectors(directory):
            timed = case.name in paths
            if timed or case.name in directed:
                params = {k.upper(): v for k, v in vars(case).items() if k != "name"}
                args = ["+prefix=" + (directory / case.name).as_posix()]
                if timed:
                    args.append("+random_ready")
                yield case.name, top, params, args, case.pixels if timed else 0
                paths.discard(case.name)
                directed.discard(case.name)
            if not paths and not directed:
                return
        raise RuntimeError(f"Missing cases: {paths | directed}")
    if module == "spu_blc_dpc":
        from submodules.spu_blc_dpc.vectors import write_rtl_vectors as generate
    else:
        from submodules.spu_wb_gain.vectors import write_vectors as generate
    pixels, frames = generate(directory)
    yield "golden", top, {"PIXELS": pixels, "FRAMES": frames}, [
        "+vectors=" + directory.as_posix()], pixels


def stats_inputs(seeds):
    """Prepare one trace and register reference per seed from this run's WB output."""
    from submodules.spu_3a_stats.timing_vectors import write_inputs
    from submodules.spu_3a_stats.rtl_vectors import write_snoop_expected

    source = STATS_VECTORS.parent / "spu_wb_gain/expected.memh"
    rows = write_inputs(STATS_VECTORS, source, seeds)
    write_snoop_expected(STATS_VECTORS, seeds)
    return {row["seed"]: row for row in rows}


def simulate(module, work, rtl, copy, cov, seeds, log):
    snoop = stats_inputs(seeds) if module == STATS else {}
    rows = []
    for label, top, params, args, pixels in cases(module):
        checks = {}
        for design in (rtl, copy):
            binary = "original.vvp" if design == rtl else "covered.vvp"
            overrides = [f"-P{top}.{k}={v}" for k, v in params.items()]
            run(work, ["iverilog", "-g2012", "-Wall", "-s", top, "-o", binary,
                       *overrides, str(design), str(HERE / module / (top + ".sv"))], log)
            for seed in (seeds if pixels else [None]):
                opts = args + ([f"+seed={seed}"] if seed else [])
                if label == "snoop":
                    opts.append("+prefix=" + (STATS_VECTORS / f"snoop_{seed}").as_posix())
                text = run(work, ["vvp", binary, *opts], log)
                summary = [s for s in text.splitlines() if s.startswith("PASS ")]
                for marker in MARKERS.get(label, ("PASS Golden replay:",)):
                    if not any(s.startswith(marker) for s in summary):
                        raise RuntimeError(f"Incomplete {label} simulation, missing {marker}")
                if design == copy:
                    if summary != checks[seed]:
                        raise RuntimeError(f"Probe changed the result of {label}, seed {seed}")
                    cov.merge(text)
                    continue
                checks[seed] = summary
                if not seed:
                    continue
                line, = [s for s in summary if s.startswith("PASS random timing:")]
                stats = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", line)}
                if (stats["seed"] != seed or stats["accepted"] != pixels or
                        stats["max_stall"] < 2 or
                        not all(stats[k] for k in ("stalls", "gaps", "sof_stalls", "eol_stalls"))):
                    raise RuntimeError(f"Missing timing coverage or incorrect counts: {line}")
                if label == "snoop":
                    ref = snoop[seed]
                    if (stats["accepted"] != ref["accepted"] or
                            stats["frames"] != ref["frame_pulses"] or
                            stats["stalls"] != ref["stalls"] or stats["gaps"] != ref["idle"]):
                        raise RuntimeError(f"3A trace counts disagree with the Golden replay: {line}")
                elif stats["delivered"] != pixels:
                    raise RuntimeError(f"Incorrect delivery count: {line}")
                rows.append({"case": label, **stats})
                print(module, label, line, flush=True)
    return rows


def check_module(module, seeds):
    work = HERE / module / "work/quality"
    work.mkdir(parents=True, exist_ok=True)
    rtl = HW / "01_rtl/spu" / module / (module + ".v")
    copy = work / "instrumented.sv"
    with (work / "lint.log").open("w", encoding="utf-8") as log:
        passed, text = lint(rtl)
        log.write(text)
        run(work, ["iverilog", *STRICT, "-s", module, "-t", "null", str(rtl)], log)
        if not passed:
            raise RuntimeError(f"Lint failed. See {log.name}\n{text}")
        log.write("PASS strict Icarus checks and pyslang analysis\n")
    cov = Coverage(rtl, copy)
    with (work / "timing.log").open("w", encoding="utf-8") as log:
        timing = simulate(module, work, rtl, copy, cov, seeds, log)
    coverage, points = cov.results()
    report = dict(module=module, rtl_sha256=hashlib.sha256(rtl.read_bytes()).hexdigest(),
                  timing=timing, coverage=coverage, points=points,
                  instance_misses=cov.instance_misses())
    (work / "coverage.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return report


def fraction(stat):
    n, d = stat["hit"], stat["total"]
    return f"{n}/{d} ({100*n/d:.1f}%)" if d else "—"


def markdown(results, seeds, failures):
    lines = ["# SPU 模块检查结果", "", f"{datetime.now():%Y-%m-%d %H:%M:%S} · 种子 " +
             "、".join(map(str, seeds)) + " · [方法与范围](../QUALITY.md)", "",
             "每组激励在原始 RTL 和加了探针的仿真副本上各跑一遍。两者均须通过自检，PASS 行一致后才合并覆盖率。随机像素数按原始回放的握手次数统计，3A 统计白平衡输出端的握手。", "",
             "| 模块 | Lint | 随机像素 | 过程行 | if 分支 | 三目分支 | 端口翻转方向 | 见过两种电平的位 |",
             "| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: |"]
    for r in results:
        name = r["module"]
        count = sum(row["accepted"] for row in r["timing"])
        items = [fraction(r["coverage"][k]) for k in ("line", "if", "?:", "toggle", "both_levels")]
        lines.append(f"| [{name}](../{name}/work/quality/coverage.json) | "
                     f"[通过](../{name}/work/quality/lint.log) | {count:,} | " +
                     " | ".join(items) + " |")
    for name, reason in failures.items():
        lines.append(f"| {name} | {reason} | — | — | — | — | — | — |")
    lines.extend(["", "端口翻转只在连续两个非复位上升沿间统计。输入模式、极性、位序和帧尺寸在工作期间固定。不同仿真中出现过高低电平的位单列统计，不计为跨复位翻转。"])
    for r in results:
        name = r["module"]
        lines.extend(["", f"## [{name}](../{name}/work/quality/timing.log)", ""])
        if name == STATS:
            lines.extend(["3A 只观察 WB 到 Gamma 的握手。每帧核对累加器、第 56 拍完成脉冲及 52 位统计结果。", "",
                          "| 种子 | 观察像素 | 交付帧 | 空拍含帧间隔 | 等待拍 | 最长等待 | 帧首等待 | 行尾等待 | 预期 |",
                          "| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |"])
            for row in r["timing"]:
                seed = row["seed"]
                stem = f"../../../../software/out/quality/{name}/snoop_{seed}"
                lines.append(f"| [{seed}]({stem}.memh) | {row['accepted']} | {row['frames']} | "
                             f"{row['gaps']} | {row['stalls']} | {row['max_stall']} | "
                             f"{row['sof_stalls']} | {row['eol_stalls']} | [Golden]({stem}_expected.json) |")
        else:
            lines.extend(["| 用例 | 种子 | 收发各 | 输入空拍 | 输出阻塞 | 最长连续阻塞 | 帧首阻塞 | 行尾阻塞 |",
                          "| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"])
            for row in r["timing"]:
                lines.append("| " + " | ".join(str(row[k]) for k in (
                    "case", "seed", "delivered", "gaps", "stalls", "max_stall",
                    "sof_stalls", "eol_stalls")) + " |")
        for kind, stat in r["coverage"].items():
            if stat["missed"]:
                lines.extend(["", f"**{kind} 未覆盖**", "", "、".join(
                    f"`{m}`" for m in stat["missed"])])
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seeds", nargs="+", type=int, default=[7, 42, 2026])
    seeds = parser.parse_args().seeds
    if len(set(seeds)) != len(seeds) or any(not 1 <= s <= 0xffffffff for s in seeds):
        parser.error("Use distinct seeds from 1 to 4294967295")
    REPORT.mkdir(exist_ok=True)
    results, failures = [], {}
    for name in MODULES:
        if name == STATS and "spu_wb_gain" in failures:
            # Never reuse a stale WB file if this run could not validate it.
            failures[name] = "白平衡验证失败，本次未运行"
            print("BLOCKED", name, "requires a passing WB replay", file=sys.stderr)
            continue
        try:
            results.append(check_module(name, seeds))
        except Exception as error:
            failures[name] = "检查未通过"
            print("FAILED", name, error, file=sys.stderr)
    summary = REPORT / "quality.md"
    summary.write_text(markdown(results, seeds, failures), encoding="utf-8")
    print("Report:", summary)
    print(f"{len(results)}/{len(MODULES)} implemented modules passed")
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())
