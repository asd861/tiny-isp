#!/usr/bin/env bash
# Full SPU regression on a clean copy of origin/main, with new seeds every day.
#
#   ./nightly.sh            full run, about one hour
#   SEEDS=2 ./nightly.sh    short trial
#
# Settings (environment): NIGHTLY_DIR (default ~/tiny-isp-nightly), SEEDS (100), XSEEDS (5),
# REF (origin/main), FIRST_SEED (from the date), VCS_MODULE (vcs/Y-2026.03).
# Results: $NIGHTLY_DIR/history.csv and $NIGHTLY_DIR/results/<date>/.
# Needs a valid login ticket for the tool disks: run /usr/bin/kinit before leaving.
# Exit code: 0 passed, 1 failed, 2 not run.
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && git rev-parse --show-toplevel)" || exit 2
dir="${NIGHTLY_DIR:-$HOME/tiny-isp-nightly}"
seeds="${SEEDS:-100}"; xseeds="${XSEEDS:-5}"; ref="${REF:-origin/main}"
day="$(date +%F)"
# 1000 seeds are reserved per day, so no seed is used twice. Seeds 1 to 100 are the manual set.
first="${FIRST_SEED:-$(( ( $(date -u -d "$day" +%s) - $(date -u -d 2027-01-01 +%s) ) / 86400 * 1000 + 10001 ))}"

mkdir -p "$dir/results" || exit 2
exec 9> "$dir/lock"
flock -n 9 || { echo "another nightly run is active"; exit 2; }
hist="$dir/history.csv"
[[ -f "$hist" ]] || echo "date,commit,first_seed,seeds,result,lint,regress,xprop,faults" > "$hist"
commit="-"
note() { echo "$day,$commit,$first,$seeds,$1,${2:--},${3:--},${4:--},${5:--}" >> "$hist"; echo "nightly $day $commit: $1"; }

if ! /usr/bin/klist -s; then note "NOT RUN (login ticket expired)"; exit 2; fi
# shellcheck disable=SC1091
[[ "$(type -t module)" == function ]] || source /etc/profile.d/modules.sh
module load "${VCS_MODULE:-vcs/Y-2026.03}"
command -v vcs > /dev/null || { note "NOT RUN (VCS not found)"; exit 2; }

# A separate clone: edits in the working copy neither disturb the run nor are tested by accident.
copy="$dir/repo"
git -C "$repo" fetch -q origin || { note "NOT RUN (git fetch failed)"; exit 2; }
target="$(git -C "$repo" rev-parse "$ref")" || { note "NOT RUN (unknown ref $ref)"; exit 2; }
[[ -d "$copy/.git" ]] || git clone -q --no-checkout "$repo" "$copy" || { note "NOT RUN (clone failed)"; exit 2; }
git -C "$copy" fetch -q "$repo" "+$target:refs/nightly" 2> /dev/null \
  || git -C "$copy" fetch -q "$repo" "+refs/remotes/*:refs/remotes/nightly/*"
git -C "$copy" checkout -q --force --detach "$target" || { note "NOT RUN (checkout failed)"; exit 2; }
commit="$(git -C "$copy" rev-parse --short HEAD)"

cd "$copy/src/hardware/03_dv/spu/uvm" || { note "NOT RUN (no UVM folder at $ref)"; exit 2; }
out="$dir/results/$day"; mkdir -p "$out"
step() { # step <name> <run.py arguments>: log to a file, print PASS or FAIL
  local n="$1"; shift
  if ./run.py "$@" > "$out/$n.log" 2>&1; then echo PASS; else echo FAIL; fi
}
r_lint="$(step lint lint)"
r_reg="$(step regress regress --first-seed "$first" --seeds "$seeds")"
cp -r work/results_regress.md work/cov_report "$out/" 2> /dev/null
# Keep the logs of failed simulations; the next regress deletes work/runs.
grep -lrE 'UVM_(ERROR|FATAL) : +[1-9]' --include=sim.log work/runs 2> /dev/null | head -50 | xargs -r cp --parents -t "$out"
r_x="$(step xprop regress --xprop --first-seed "$first" --seeds "$xseeds")"
cp work/results_regress_xprop.md "$out/" 2> /dev/null
r_f="$(step faults faults)"

total=PASS
for r in "$r_lint" "$r_reg" "$r_x" "$r_f"; do [[ "$r" == PASS ]] || total=FAIL; done
note "$total" "$r_lint" "$r_reg" "$r_x" "$r_f"
[[ "$total" == PASS ]]
