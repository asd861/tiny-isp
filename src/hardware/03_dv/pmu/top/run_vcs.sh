#!/usr/bin/env bash
# Check that pmu.v holds only instances and wires, compile the complete PMU, the CRU and the
# testbench once in Synopsys VCS, then run the min and max sets.
# Usage: ./run_vcs.sh [extra run-time options, e.g. +VCD]
# Exit code 0 only if the glue logic check passes and both sets print TEST PASSED. All outputs go to work/.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
hw="$(cd "$here/../../.." && pwd)"          # src/hardware
pmu="$hw/01_rtl/pmu"
cru="$hw/01_rtl/cru"
csr="$cru/csr"
rtl=("$pmu/pmu.v" "$pmu/pmu_fsm/pmu_fsm.v" "$pmu/pmu_pwr_seq/pmu_pwr_seq.v" "$pmu/pmu_clk_gen/pmu_clk_gen.v"
     "$cru/cru.v" "$cru/in_mux/in_mux.v"
     "$csr/cfg_if/cfg_if.v" "$csr/cdc_bridge/cdc_bridge.v" "$csr/reglist/reglist.v")
shopt -s nullglob
common=("$hw"/01_rtl/common/*.v)               # synchronizer and clock gate
tb=("$here/pmu_tb_common.sv" "$here/tb_pmu_a.sv" "$here/tb_pmu_b.sv" "$here/tb_pmu_top.sv")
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

for f in "${rtl[@]}" "${tb[@]}"; do
  [[ -f "$f" ]] || { echo "ERROR: missing file: $f" >&2; exit 2; }
done

rm -rf "$work"
mkdir -p "$work"
cd "$work" || exit 2

status=0
echo "== glue logic check of pmu.v"
if ! /usr/bin/python3 "$here/check_no_glue.py" "$pmu/pmu.v" | tee glue.log; then
  status=1                                     # still run the simulation
fi

# Coverage counts pmu and its submodules in all environments, not the CRU or the testbench.
printf '%s\n' "+module pmu" "+module pmu_fsm" "+module pmu_pwr_seq" "+module pmu_clk_gen" > cm_hier.cfg

echo "== compile"
# The testbench comes first so compiler directives in the RTL cannot change it.
if ! "$vcs_bin" -full64 -sverilog +lint=all -timescale=1ps/1ps -debug_access+r \
     -cm "$cov" -cm_dir cov.vdb -cm_hier cm_hier.cfg \
     -top tb_pmu_top -Mdir=csrc -o simv -l compile.log \
     "${tb[@]}" "${rtl[@]}" "${common[@]}" > compile.out 2>&1; then
  grep -A 8 "^Error" compile.out
  echo "ERROR: compile failed, see $work/compile.log" >&2
  exit 1
fi

# A wrong port width is only a warning in VCS, but it breaks spec section 2.2.
if grep -nE 'PCWM|[Pp]ort connection width mismatch' compile.log; then
  echo "ERROR: port width mismatch, see $work/compile.log" >&2
  exit 1
fi
# A missing port or an undeclared wire at the top level is also only a warning.
if grep -nE '^(Warning|Lint)-\[(TFIPC|IWNF|UII)' compile.log; then
  echo "ERROR: missing port connection or implicit wire, see $work/compile.log" >&2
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
