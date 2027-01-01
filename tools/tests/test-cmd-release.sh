#!/usr/bin/env bash
# Tests for plugins/harness/commands/release.md: lint, preflight form, the close rule text and a
# behaviour run of the full five-step close sequence with the real tools on scratch light-profile tasks.
# Never reads a task directory under .tasks; HOME is a scratch directory. Banned words use bracket form.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

P="$root/plugins/harness"
F="$P/commands/release.md"
BIN="$P/bin"
work="$(t_tmpdir)"
export HOME="$work/home"
mkdir -p "$HOME"

# ---- file, lint, ladder drift check
if [ -s "$F" ]; then t_assert_eq 0 0 "command exists"; else t_assert_eq 0 1 "command missing or empty"; fi
t_assert_exit 0 bash "$root/tools/check-commands.sh" "$F"
t_assert_exit 0 bash "$BIN/harness-ladder" check --files "$F" --plugin-root "$P"

# ---- preflight variant selected by ladder.json preflight_mode
mode="$(jq -r '.preflight_mode' "$P/ladder/ladder.json")"
body="$(cat "$F")"
case "$mode" in
  inject+hook)
    if grep -qE '^!`.*bin/harness-preflight.*--stage release --plugin-root' "$F"; then t_assert_eq 0 0 "injection line form"; else t_assert_eq 0 1 "injection line form"; fi
    t_assert_contains "$body" "Step 0b" "Step 0b present"
    t_assert_contains "$body" '--stage release --task <TASK_ID> --plugin-root' "Step 0b command"
    ;;
  hook+driver | driver-only)
    t_assert_contains "$body" "Step 0" "Step 0 prose gate"
    if grep -qE '^!`.*harness-preflight' "$F"; then t_assert_eq 0 1 "injection present in a Step 0 mode"; else t_assert_eq 0 0 "no injection"; fi
    ;;
  *) t_assert_eq 0 1 "unknown preflight_mode $mode" ;;
esac
if grep -nE '^!`.*([$]ARGUMENTS|[$][0-9]|--task)' "$F" >/dev/null; then t_assert_eq 0 1 "user text in injection"; else t_assert_eq 0 0 "no user text in injection"; fi

# ---- close rule text
ORDER_RE='harness-state step[^;]*release\.close done.*harness-ladder audit[^;]*--stage release.*status=done'
if grep -qE "$ORDER_RE" "$F"; then t_assert_eq 0 0 "close sequence order on one line"; else t_assert_eq 0 1 "close sequence order"; fi
# mutants the order pattern must reject: audit first, and a bare label line that only starts with release.close
printf '%s\n' 'harness-ladder audit --task-dir D --stage release && harness-state step D release.close done --stage release && harness-state set D status=done --stage release' >"$work/mut1.txt"
printf '%s\n' 'release.close: harness-ladder audit --task-dir D --stage release; harness-state set D status=done --stage release' >"$work/mut2.txt"
if grep -qE "$ORDER_RE" "$work/mut1.txt"; then t_assert_eq 0 1 "audit-first mutant matched"; else t_assert_eq 0 0 "audit-first mutant rejected"; fi
if grep -qE "$ORDER_RE" "$work/mut2.txt"; then t_assert_eq 0 1 "label mutant matched"; else t_assert_eq 0 0 "label mutant rejected"; fi
for k in "a task without those files passes" "owner-checks" "budget" "BUD-MISSING" "harness-state step" "harness-ladder audit" "release.close" "status=done" "ablation" "at most 5" "--uat" "--unattended" "deferred" "accept everything" "release.direction-promote" "harness-direction record" "harness-direction check"; do
  t_assert_contains "$body" "$k" "command names $k"
done
lower="$(printf '%s' "$body" | tr '[:upper:]' '[:lower:]')"
t_assert_contains "$lower" "light profile lists only" "light profile sentence"
t_assert_contains "$lower" "ablation review" "ablation review sentence"

# ---- no profile wording, no interpreter, no legacy path
if grep -niE '(^|[^A-Za-z0-9_])[s]bx([^A-Za-z0-9_]|$)|python3|[.]agents/|[f]low-release' "$F" >/dev/null; then t_assert_eq 0 1 "legacy wording present"; else t_assert_eq 0 0 "no legacy wording"; fi

# ---- behaviour: the five-step close on a light task that has neither optional file
mk_task() { # name live_attempts: prints the task dir
  local d="$work/$1/.tasks/ABC-001-fixture-task"
  mkdir -p "$d/execution"
  jq -n --argjson n "$2" '{task_id: "ABC-001-fixture-task", status: "executing", profile: "light", isolation: "worktree",
    counters: {live_attempts: $n}, phases: {execution: {status: "done"}}, steps: {}}' >"$d/state.json"
  printf 'Verdict: PASS\n' >"$d/execution/verification.md"
  printf '%s\n' "$d"
}
RC=0
OUT=""
run() {
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}
status_of() { jq -r '.status' "$1/state.json"; }

run bash "$BIN/harness-ladder" steps --stage release --profile light --plugin-root "$P"
t_assert_eq $'release.direction-promote\nrelease.close' "$OUT" "light profile lists the steps of the close"

D="$(mk_task light 0)"
run bash "$BIN/harness-ladder" steps --stage release --profile light --task-dir "$D" --plugin-root "$P"
t_assert_eq "release.close" "$OUT" "a tree with no direction lists only release.close"
if [ ! -e "$D/execution/owner-checks.md" ] && [ ! -e "$D/execution/live-budget.json" ]; then
  t_assert_eq 0 0 "fixture has neither optional file"
else
  t_assert_eq 0 1 "fixture has an optional file"
fi
run bash "$BIN/harness-verify" owner-checks "$D"
t_assert_eq 0 "$RC" "(1) owner-checks exits 0"
t_assert_contains "$OUT" "none recorded" "(1) none recorded"
run bash "$BIN/harness-verify" budget "$D"
t_assert_eq 0 "$RC" "(2) budget exits 0"
t_assert_contains "$OUT" "no live calls" "(2) no live calls"
run bash "$BIN/harness-ladder" audit --task-dir "$D" --stage release --plugin-root "$P"
t_assert_eq 1 "$RC" "audit before the record exits 1"
t_assert_contains "$OUT" "AUDIT-MISSING release.close" "audit names release.close"
run bash "$BIN/harness-state" set "$D" phases.flow_release.status=in_progress --stage release --plugin-root "$P"
t_assert_eq 0 "$RC" "phase marked in_progress"
run bash "$BIN/harness-state" step "$D" release.close "done" --reason close --stage release --plugin-root "$P"
t_assert_eq 0 "$RC" "(3) release.close recorded"
run bash "$BIN/harness-ladder" audit --task-dir "$D" --stage release --plugin-root "$P"
t_assert_eq 0 "$RC" "(4) audit exits 0 after the record"
run bash "$BIN/harness-state" set "$D" status=done --stage build --plugin-root "$P"
t_assert_eq 4 "$RC" "(5) status=done from the build stage is refused"
t_assert_eq executing "$(status_of "$D")" "status still executing after the refusal"
run bash "$BIN/harness-state" set "$D" status=done phases.flow_release.status=done --stage release --plugin-root "$P"
t_assert_eq 0 "$RC" "(5) status=done from the release stage"
t_assert_eq "done" "$(status_of "$D")" "light task ends in done"
t_assert_eq "done" "$(jq -r '.phases.flow_release.status' "$D/state.json")" "release phase done"

# ---- the same task with two live attempts and no budget file stops at step (2)
D2="$(mk_task livecalls 2)"
run bash "$BIN/harness-verify" owner-checks "$D2"
t_assert_eq 0 "$RC" "live attempts: (1) still exits 0"
run bash "$BIN/harness-verify" budget "$D2"
t_assert_eq 1 "$RC" "live attempts: (2) exits 1"
t_assert_contains "$OUT" "BUD-MISSING" "live attempts: BUD-MISSING"
t_assert_eq executing "$(status_of "$D2")" "live attempts: status stays executing"
t_assert_eq null "$(jq -r '.steps["release.close"] // "null"' "$D2/state.json")" "live attempts: nothing recorded"

# ---- the one-line sequence stops at the failing part (chained with &&, as in the command)
D3="$(mk_task chain 2)"
RC=0
(
  PATH="$BIN:$PATH"
  harness-verify owner-checks "$D3" && harness-verify budget "$D3" && harness-state step "$D3" release.close "done" --reason close --stage release && harness-ladder audit --task-dir "$D3" --stage release && harness-state set "$D3" status=done phases.flow_release.status=done --stage release
) >/dev/null 2>&1 || RC=$?
t_assert_eq 1 "$RC" "chained sequence stops with exit 1"
t_assert_eq executing "$(status_of "$D3")" "chained sequence leaves executing"

t_summary
