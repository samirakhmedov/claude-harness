#!/usr/bin/env bash
# Test of the tool sequence of the card repair pass of the direction sweep, on a project whose phase
# flow_decompose is done: the phase cannot be reopened, and `harness-project decide add`, a corrected
# decomposition, `lint`, `coverage`, `access collect` and `readiness` run in that order with no refused state
# change, the added decision is kept and no finding is left. It also covers a point that the pass adds, a recorded
# decomposer output that drops the decision, two equal reports on an unchanged file and a missing decomposition.
# The recorded decomposer outputs are under fixtures/direction/sweep-repair. It proves the behaviour of the tools,
# not that a model follows the pass.
# Runs offline, writes only in scratch and makes no model call. A missing jq or git prints one DEFERRED line.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
. "$here/fixtures/direction/kit/kit.sh"

for tool in jq git; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    t_defer "direction sweep repair" "bash tools/tests/test-direction-sweep-repair.sh" "$tool"
    t_summary
  fi
done

unset HARNESS_PROJECT_MAX_CARDS HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
# Called directly: its exports must reach this shell.
kit_repo

FX="$here/fixtures/direction/sweep-repair"
GATES="$here/fixtures/direction/project-gates"
scratch="$(t_tmpdir)"
# harness-project takes the tree from the project path, so the page sits beside the .tasks directory.
proj="${KIT_REPO:?}/.tasks/ABC-001-shop"
pages="$KIT_REPO/docs/direction"
decomp="$proj/plan/decomposition.json"
mkdir -p "$proj/plan" "$proj/research" "$pages"
cp "$GATES/decomposition.json" "$decomp"
cp "$GATES/features.json" "$proj/features.json"
cp "$GATES/spec.md" "$proj/research/spec.md"
cp "$here/fixtures/direction/cite-check/pages/app.md" "$pages/"

# run <tool> <arguments...>: RC, OUT (stdout) and ERR (stderr) of one call of a harness entry point.
RC=0
OUT=""
ERR=""
run() {
  local tool="$1"
  shift
  RC=0
  OUT="$("$root/plugins/harness/bin/$tool" "$@" 2>"$scratch/stderr" </dev/null)" || RC=$?
  ERR="$(cat "$scratch/stderr")"
}
readiness() { run harness-project readiness --project-dir "$proj"; }
set_phase() { run harness-state set "$proj" "$1" --stage "$2"; }
# findings: the finding lines of $OUT, possibly none.
findings() { printf '%s\n' "$OUT" | grep -E '^(LINT|GAP|BADREF|GAP-SOURCE) ' || true; }
decisions() { jq -cS '.decisions' "$decomp"; }
# theme_count: the number of decisions with the id of the decision that was added first.
theme_count() { jq '[.decisions[] | select(.id == "theme")] | length' "$decomp"; }

# ---- state: the decomposition is done and the sweep runs
run harness-state init "$proj" --task-id ABC-001-shop --isolation in-place
t_assert_eq 0 "$RC" "state: init exit: $ERR"
set_phase phases.flow_decompose.status=in_progress decompose
t_assert_eq 0 "$RC" "state: decompose in progress exit: $ERR"
set_phase phases.flow_decompose.status=done decompose
t_assert_eq 0 "$RC" "state: decompose done exit: $ERR"
set_phase phases.flow_sweep.status=in_progress sweep
t_assert_eq 0 "$RC" "state: sweep in progress exit: $ERR"

# ---- a done decomposition is not reopened
before="$(cksum "$proj/state.json")"
for stage in decompose sweep; do
  set_phase phases.flow_decompose.status=in_progress "$stage"
  t_assert_eq 4 "$RC" "reopen: exit with stage $stage"
done
t_assert_eq "$before" "$(cksum "$proj/state.json")" "reopen: state.json changed"

# ---- the finding that starts the pass
readiness
t_assert_eq 1 "$RC" "finding: readiness exit: $ERR"
t_assert_contains "$OUT" "LINT cite store app:" "finding: the card store"

# ---- the acceptance order: decide add, corrected output, lint, coverage, access, readiness
run harness-project decide add --project-dir "$proj" --id theme --title "Pick the theme" --blocks notes
t_assert_eq 0 "$RC" "repair: decide add exit: $ERR"
saved="$(decisions)"
cp "$FX/corrected.json" "$decomp"
run harness-project lint --project-dir "$proj"
t_assert_eq 0 "$RC" "repair: lint exit: $ERR"
t_assert_eq "lint: 0 finding(s)" "$OUT" "repair: lint output"
run harness-project coverage --project-dir "$proj"
t_assert_eq 0 "$RC" "repair: coverage exit: $ERR"
run harness-project access collect --project-dir "$proj"
t_assert_eq 0 "$RC" "repair: access collect exit: $ERR"
readiness
t_assert_eq 0 "$RC" "repair: readiness exit: $ERR"
t_assert_eq "" "$(findings)" "repair: a finding is left"
t_assert_contains "$OUT" "CARD notes NEEDS-ANSWER" "repair: the card notes"
t_assert_eq "$saved" "$(decisions)" "repair: the added decision"
t_assert_eq "done" "$(jq -r '.phases.flow_decompose.status' "$proj/state.json")" "repair: flow_decompose"

# ---- a point that the pass adds is filed, not decomposed again
cp "$FX/open-point.json" "$decomp"
run harness-project lint --project-dir "$proj"
t_assert_eq 0 "$RC" "added point: lint exit: $ERR"
readiness
t_assert_eq 1 "$RC" "added point: readiness exit: $ERR"
t_assert_contains "$OUT" "LINT open-point store app#data-store:" "added point: the finding"
run harness-inbox ask --task-dir "$proj" --id-prefix "ABC-001-shop-data-store" \
  --text "app#data-store: Which store keeps the list? Begin the answer with one option label." \
  --blocking --parked "store" \
  --option 'database||queries|a server to run|' \
  --option 'plain files||no server|no queries|'
t_assert_eq 0 "$RC" "added point: ask exit: $ERR"
qid="$OUT"
run harness-project decide add --project-dir "$proj" --id data-store \
  --title "app#data-store: which store keeps the list" --blocks store --inbox-id "$qid"
t_assert_eq 0 "$RC" "added point: decide add exit: $ERR"
readiness
t_assert_eq 0 "$RC" "added point: readiness exit after filing: $ERR"
t_assert_contains "$OUT" "CARD store NEEDS-ANSWER decision data-store" "added point: the card store"
t_assert_eq "" "$(findings)" "added point: a finding is left"
t_assert_eq 1 "$(theme_count)" "added point: the decision theme"

# ---- a recorded output that drops the added decision is caught
cp "$FX/dropped-decision.json" "$decomp"
readiness
t_assert_eq 1 "$RC" "dropped decision: readiness exit: $ERR"
t_assert_contains "$OUT" "LINT open-point store app#data-store:" "dropped decision: the finding"
t_assert_eq "[]" "$(decisions)" "dropped decision: the decisions"
t_assert_exit 1 test "$saved" = "$(decisions)"

# ---- two reports on an unchanged file give the same findings
readiness
first="$(findings)"
readiness
second="$(findings)"
t_assert_exit 0 test -n "$first"
t_assert_exit 0 test -n "$second"
t_assert_eq "$first" "$second" "identical findings: the two reports differ"

# ---- a missing decomposition is never a clean report
mv "$decomp" "$proj/plan/decomposition.moved"
readiness
t_assert_eq 2 "$RC" "missing input: readiness exit"
t_assert_not_contains "$OUT" "SUMMARY" "missing input: a summary is printed"
t_assert_not_contains "$OUT" "lint: 0 finding(s)" "missing input: a clean lint is printed"
t_assert_contains "$ERR" "decomposition.json" "missing input: the message names the file"

# ---- no model call
t_assert_eq "" "$(cat "$KIT_CALLS")"

t_summary
