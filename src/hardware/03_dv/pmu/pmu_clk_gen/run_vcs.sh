#!/usr/bin/env bash
# Compile pmu_clk_gen, clk_gate, pmu_pwr_seq and the testbench once in Synopsys VCS, then run the
# min and max sets.
# Usage: ./run_vcs.sh [extra run-time options, e.g. +VCD]
#        CELLS=1 ./run_vcs.sh    clk_gate uses the SKY130 library cell (functional PDK model).
#                                PDK_ROOT is the folder that contains sky130A.
# Exit code 0 only if both sets print TEST PASSED. All outputs go to work/ (CELLS=1: work/cells/).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
hw="$(cd "$here/../../.." && pwd)"          # src/hardware
rtl="$hw/01_rtl/pmu/pmu_clk_gen/pmu_clk_gen.v"
gate="$hw/01_rtl/common/clk_gate.v"
seq="$hw/01_rtl/pmu/pmu_pwr_seq/pmu_pwr_seq.v"  # used by the sequencer part
shopt -s nullglob
common=("$hw"/01_rtl/common/*.v)               # shared helper cells, with clk_gate
tb="$here/tb_pmu_clk_gen.sv"
work="$here/work"
cov="line+cond+tgl+branch"

if command -v vcs >/dev/null 2>&1; then
  vcs_bin="$(command -v vcs)"
elif [[ -n "${VCS_HOME:-}" && -x "$VCS_HOME/bin/vcs" ]]; then
  vcs_bin="$VCS_HOME/bin/vcs"
  export PATH="$VCS_HOME/bin:$PATH"
else
  echo "ERROR: Synopsys VCS not found. Load the Synopsys setup so that 'vcs' is in PATH," >&2
  echo "       or set VCS_HOME to the VCS install folder. A license setting" >&2
  echo "       (SNPSLMD_LICENSE_FILE or LM_LICENSE_FILE) is also needed." >&2
  exit 2
fi

cells=()
if [[ "${CELLS:-0}" == 1 ]]; then
  pdk="${PDK_ROOT:-/mnt/designkits/sky130/dk_open/share/pdk}/sky130A/libs.ref/sky130_fd_sc_hd/verilog"
  for f in "$pdk/primitives.v" "$pdk/sky130_fd_sc_hd.v"; do
    [[ -r "$f" ]] || { echo "ERROR: cannot read $f, set PDK_ROOT" >&2; exit 2; }
  done
  # VCS rejects the primitives under `default_nettype none, so a copy without it is made in work/.
  # primitives.v comes last: its include guards hide it from a second library pass.
  cells=(+define+SKY130_CELLS +define+FUNCTIONAL "+define+UNIT_DELAY="
         -v "$pdk/sky130_fd_sc_hd.v" -v primitives.v)
  work="$here/work/cells"
fi

for f in "$rtl" "$gate" "$seq" "$tb"; do
  [[ -f "$f" ]] || { echo "ERROR: missing file: $f" >&2; exit 2; }
done

rm -rf "$work"
mkdir -p "$work"
cd "$work" || exit 2
if [[ "${CELLS:-0}" == 1 ]]; then
  sed 's/`default_nettype none/`default_nettype wire/' "$pdk/primitives.v" > primitives.v
fi

# Coverage counts pmu_clk_gen and clk_gate only (all instances), not the testbench.
printf '+module pmu_clk_gen\n+module clk_gate\n' > cm_hier.cfg

echo "== compile"
# The testbench comes first so compiler directives in the RTL cannot change it.
if ! "$vcs_bin" -full64 -sverilog +lint=all,noNS -timescale=1ns/1ps -debug_access+r \
     -cm "$cov" -cm_dir cov.vdb -cm_hier cm_hier.cfg \
     -top tb_pmu_clk_gen -Mdir=csrc -o simv -l compile.log \
     "$tb" "$rtl" "$seq" "${common[@]}" ${cells[@]+"${cells[@]}"} > compile.out 2>&1; then
  cat compile.out
  echo "ERROR: compile failed, see $work/compile.log" >&2
  exit 1
fi

# A wrong port width is only a warning in VCS, but it breaks spec section 2.2.
if grep -nE 'PCWM|[Pp]ort connection width mismatch' compile.log; then
  echo "ERROR: port width mismatch between the testbench and the RTL, see $work/compile.log" >&2
  exit 1
fi
# Make sure that the library cell is really used: VCS reads a library file only if a cell is missing.
if [[ "${CELLS:-0}" == 1 ]] && ! grep -q 'Parsing library file.*primitives.v' compile.log; then
  echo "ERROR: CELLS=1 but the design uses no SKY130 cell" >&2
  exit 1
fi
echo "   warnings: $(grep -cE '^(Warning|Lint)-\[' compile.log) (see $work/compile.log)"

echo "== run min and max"
declare -A pid
for s in min max; do
  ./simv +SET="$s" -cm "$cov" -cm_dir cov.vdb -cm_name "$s" -l "$s.log" "$@" \
    > "$s.out" 2>&1 &
  pid[$s]=$!
done

status=0
for s in min max; do
  rc=0
  wait "${pid[$s]}" || rc=$?
  if [[ $rc -eq 0 ]] && grep -q '^TEST PASSED' "$s.log" && ! grep -q '^TEST FAILED' "$s.log"; then
    echo "   $s: PASSED"
  else
    echo "   $s: FAILED (exit code $rc, log $work/$s.log)"
    grep -E '^(ERROR|TEST FAILED)|^(Error|Fatal)' "$s.log" 2>/dev/null | head -n 20
    status=1
  fi
done

if command -v urg >/dev/null 2>&1; then
  if urg -full64 -dir cov.vdb -report cov_report -format both > urg.log 2>&1; then
    echo "== coverage: $work/cov_report/dashboard.txt"
  else
    echo "== coverage report failed, see $work/urg.log (does not change the test result)"
  fi
fi

exit "$status"
