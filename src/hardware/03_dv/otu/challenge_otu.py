"""Optional full-size test and scoreboard fault injection on generated copies."""
import os
import subprocess
from run_otu_dv import HERE, LOCAL, RX, GUARD, RTL, compile_tb, run

work = HERE / "work" / "challenge"
work.mkdir(parents=True, exist_ok=True)
if (LOCAL/"bin/vvp.exe").exists():
    os.environ["PATH"] = str(LOCAL/"bin") + os.pathsep + os.environ["PATH"]
vvp = str(LOCAL/"bin/vvp.exe") if (LOCAL/"bin/vvp.exe").exists() else "vvp"


def challenge():
    from generate_otu import generate
    stats = generate(work/"random.memh",0xBEEF,1)
    outcome = []
    for label, module, orig, replacement in [
            ("baseline", RX, None, None),
            ("force_sof_low", RX, "out_sof       <= first_pixel;", "out_sof       <= 1'b0;"),
            ("force_eol_low", RX, "m_axis_tlast  <= last_col;", "m_axis_tlast  <= 1'b0;"),
            ("ignore_vsync", RX, "if (sync_active)", "if (1'b0)"),
            ("ignore_ready", RX, "if (m_axis_tready)", "if (1'b1)"),
            ("drop_eof_pixel", GUARD, "prev_br <= right_q;", "prev_br <= grid_q4(sum_right, count_log);"),
            ("wrong_six_taps", GUARD, "folded != 9'd1", "folded != 9'd2"),
            ("lose_upper_half", GUARD, "top_right <= right_q;", "top_right <= left_q;"),
            ("suppress_hit", GUARD, "motion_hit <= prev_valid && changed;", "motion_hit <= 1'b0;")]:
        files = RTL.copy()
        if orig:
            original = files[module].read_text(encoding='utf-8')
            if original.count(orig)!=1:
                raise ValueError("Review mutation for "+label)
            files[module] = work/(label+".v")
            files[module].write_text(original.replace(orig,replacement),encoding="utf-8")
        exe=compile_tb(work,[files[RX],files[GUARD],HERE/"tb_otu_random.sv"],"tb_otu_random",label)
        proc = subprocess.run([vvp,exe,"+cycles="+str(stats["cycles"]),"+beats="+str(stats["beats"])],
                              cwd=str(work),stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
        log=proc.stdout.decode(errors="replace")
        (work/(label+".log")).write_text(log,encoding='utf-8')
        if not orig:
            if proc.returncode or "PASS OTU" not in log:
                raise RuntimeError(log)
        elif not (proc.returncode and "FATAL" in log and "cycle=" in log):
            raise RuntimeError("Did not catch "+label+" "+log)
        outcome.append(label+" "+log.splitlines()[0])
        print(outcome[-1],flush=True)
    (work/"challenge.log").write_text("\n".join(outcome)+"\n",encoding="utf-8")


if __name__ == "__main__":
    challenge()
    exe=compile_tb(work,[RTL[RX],RTL[GUARD],HERE/"tb_otu_extreme.sv"],"tb_otu_extreme","plain")
    log=run([vvp,exe],work).decode(errors='replace')
    if "PASS max size" not in log:
        raise RuntimeError(log)
    (work/"extreme.log").write_text(log,encoding='utf-8')
    print(log)
