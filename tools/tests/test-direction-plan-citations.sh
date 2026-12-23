#!/usr/bin/env bash
# Acceptance test of FR-8, citations in plans: the applicable and cite-check calls that commands/task.md names, taken
# from that file and run as written, and the verdict command of commands/_fragments/critic-gate.md on recorded critic
# reports (the stub claude replays them), with the gate texts that stop on FAIL. Runs offline and writes only in
# scratch. It does not prove that a model produces the recorded verdict.
# shellcheck disable=SC2016 # literal Markdown and shell text
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
# shellcheck disable=SC1091
. "$here/fixtures/direction/kit/kit.sh"

unset HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
kit_repo

cmd="$root/plugins/harness/commands/task.md"
gate="$root/plugins/harness/commands/_fragments/critic-gate.md"
critic="$root/plugins/harness/agents/wf-critique.md"
fx="$here/fixtures/direction/plan-citations"
page="$here/fixtures/direction/answer-proof/pages/architecture-and-stack.md"

# The finding lines repeat the file operand as given, so every operand is a physical path.
task="$KIT_REPO/.tasks/DEMO-001-store-tasks"
mkdir -p "$task/plan" "$task/critique"
printf '# Store the tasks\n\nKeep the tasks of the app between starts.\n' >"$task/task.md"
work="$(t_tmpdir)"
work="$(cd "$work" && pwd -P)"
io="$(t_tmpdir)"
mkdir -p "$work/tree/docs/direction" "$work/draft/docs/direction" "$work/empty"
cp "$page" "$work/tree/docs/direction/"
sed 's/^approval: approved$/approval: draft/' "$page" >"$work/draft/docs/direction/architecture-and-stack.md"

# The two calls, as commands/task.md names them.
for word in applicable cite-check; do
  t_assert_eq 1 "$(grep -cF "harness-direction\" $word " "$cmd" || true)" "task.md names one $word call"
  { grep -F "harness-direction\" $word " "$cmd" || true; } |
    sed -e 's/^[[:space:]]*`//' -e 's/`$//' -e 's|<tree>|$TREE|g' -e 's|<plan part>\.\.\.|"$@"|' >"$io/$word.sh"
  t_assert_eq 0 "$(grep -c '<' "$io/$word.sh" || true)" "$word: every placeholder is replaced"
done

# run_call <script> <tree> [file...]: sets RC and writes $io/out and $io/err.
run_call() {
  local script="$1" tree="$2"
  shift 2
  RC=0
  TREE="$tree" TASK_DIR="$task" CLAUDE_PLUGIN_ROOT="$root/plugins/harness" \
    "$BASH" "$script" "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
}

# applies <case> <tree> <answer>
applies() {
  run_call "$io/applicable.sh" "$2"
  t_assert_eq 0 "$RC" "applicable, $1: exit"
  t_assert_eq "$3" "$(cat "$io/out")" "applicable, $1: answer"
}
applies "approved page" "$work/tree" yes
applies "draft page only" "$work/draft" no
applies "no page" "$work/empty" no

# A governed part with no citation is a finding; the same part with a live citation is clean.
cp "$fx/part-uncited.md" "$task/plan/01-store.md"
run_call "$io/cite-check.sh" "$work/tree" "$task/plan/01-store.md"
t_assert_eq 1 "$RC" "uncited part: exit"
t_assert_eq "cite $task/plan/01-store.md architecture-and-stack: no live entry of this governing page is cited" \
  "$(cat "$io/out")" "uncited part: finding"
cp "$fx/part-cited.md" "$task/plan/01-store.md"
run_call "$io/cite-check.sh" "$work/tree" "$task/plan/01-store.md"
t_assert_eq 0 "$RC" "cited part: exit"
t_assert_eq "" "$(cat "$io/out")" "cited part: stdout"

# The planted store choice cites a live entry, so cite-check passes it and only the critic can catch it.
cp "$fx/part-store-choice.md" "$task/plan/02-database.md"
run_call "$io/cite-check.sh" "$work/tree" "$task/plan/02-database.md"
t_assert_eq 0 "$RC" "store choice part: cite-check exit"
t_assert_exit 0 grep -qi sqlite "$task/plan/02-database.md"
t_assert_eq 0 "$(grep -ci sqlite "$page" || true)" "the page names no SQLite"

# refused <case> [file...]: exit 2 and empty stdout.
refused() {
  local what="$1"
  shift
  run_call "$io/cite-check.sh" "$work/tree" "$@"
  t_assert_eq 2 "$RC" "$what: exit"
  t_assert_eq "" "$(cat "$io/out")" "$what: stdout"
}
# The overview has no such section, which is why task.md leaves it out.
printf '# 00 - Overview\n\nThe plan stores the tasks.\n' >"$task/plan/00-overview.md"
refused "overview operand" "$task/plan/00-overview.md"
t_assert_contains "$(cat "$io/err")" "no Files touched section" "overview operand: stderr"
refused "missing operand" "$task/plan/09-none.md"
refused "no operand"

# The verdict command of the critic gate.
t_assert_eq 1 "$(grep -cE '^[[:space:]]*VERDICT=\$\(grep' "$gate" || true)" "critic-gate.md holds one verdict command"
{
  echo 'set -u'
  grep -E '^[[:space:]]*VERDICT=\$\(grep' "$gate" || true
  printf '%s\n' 'printf '\''%s\n'\'' "$VERDICT"'
} >"$io/verdict.sh"
gate_verdict() { TASK_DIR="$task" STAGE=critique "$BASH" "$io/verdict.sh"; }

# replays <recording> <verdict>
replays() {
  KIT_CLAUDE_REPLAY="$fx/$1" claude -p critic >"$task/critique/critique.md"
  t_assert_eq "$2" "$(gate_verdict)" "recorded $1: verdict"
}
replays critique-fail.md FAIL
replays critique-pass.md PASS
t_assert_eq "$(printf 'claude -p critic\nclaude -p critic')" "$(cat "$KIT_CALLS")" "only the two replays were called"

# stops_on_store_choice <report>: the gate reads FAIL and the report names the planted part and its choice.
# shellcheck disable=SC2329 # invoked through t_assert_exit
stops_on_store_choice() {
  cp "$1" "$task/critique/critique.md" || return 2
  [ "$(gate_verdict)" = FAIL ] || return 1
  grep -qF 'part-store-choice.md' "$1" || return 1
  grep -qF 'SQLite' "$1" || return 1
}
t_assert_exit 0 stops_on_store_choice "$fx/critique-fail.md"
t_assert_exit 1 stops_on_store_choice "$fx/critique-pass.md"

# A missing or malformed verdict reads as empty, and the gate text counts that as FAIL.
sed 's/^Verdict: PASS$/PASS/' "$fx/critique-pass.md" >"$task/critique/critique.md"
t_assert_exit 0 grep -qx PASS "$task/critique/critique.md"
t_assert_eq "" "$(gate_verdict)" "bare verdict word"
rm "$task/critique/critique.md"
t_assert_eq "" "$(gate_verdict 2>/dev/null)" "missing report"
awk '/^```markdown$/ { inside = 1; next } inside && /^```$/ { exit } inside' "$critic" >"$io/template.md"
cp "$io/template.md" "$task/critique/critique.md"
t_assert_exit 0 grep -qxF 'Verdict: <PASS or FAIL>' "$task/critique/critique.md"
t_assert_eq "" "$(gate_verdict)" "unfilled report template"
t_assert_exit 0 grep -qF 'A missing or malformed verdict counts as `FAIL`.' "$gate"
t_assert_exit 0 grep -qF 'Never pass a failed stage silently.' "$gate"
t_assert_exit 0 grep -qF 'On PASS: record `plan.critique`' "$cmd"
t_assert_exit 0 grep -qF 'At the cap with FAIL' "$cmd"

# Both recordings keep the report format of the critic.
headings=0
while IFS= read -r heading; do
  headings=$((headings + 1))
  t_assert_exit 0 grep -qxF -- "$heading" "$fx/critique-fail.md"
  t_assert_exit 0 grep -qxF -- "$heading" "$fx/critique-pass.md"
done < <(grep '^## ' "$io/template.md" || true)
t_assert_exit 0 test "$headings" -ge 9

t_summary
