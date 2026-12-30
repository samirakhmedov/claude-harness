#!/usr/bin/env bash
# Test of the release step release.direction-promote on scratch projects, with the real ladder: when the step is
# listed, that a failing `record` or `check` leaves it unrecorded so the audit stops the close, and that the listing
# of page files in run-card.md names the page and its decision record. The command lines are taken from
# commands/release.md and commands/run-card.md and run as they are. It writes only in scratch.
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

unset HARNESS_MAIN_BRANCH HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
kit_repo

P="$root/plugins/harness"
L="$P/bin/harness-ladder"
S="$P/bin/harness-state"
C="$P/bin/harness-commit"
J="$P/ladder/ladder.json"
CAPS="$here/fixtures/ladder/caps-none.json"
FX="$here/fixtures/direction"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"

STEP=release.direction-promote
LIGHT_NONE=release.close
FULL_NONE=$'release.e2e\nrelease.uat\nrelease.retro\nrelease.critic\nrelease.close'
LIGHT_DIR=$'release.direction-promote\nrelease.close'
FULL_DIR=$'release.e2e\nrelease.uat\nrelease.retro\nrelease.critic\nrelease.direction-promote\nrelease.close'

# ---- Helpers. They set globals, so none of them is called in $(...), except recorded, which only prints.
run() { # run <cmd...>: sets RC and OUT (stdout and stderr merged)
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}

# one_line <file> <prefix>: sets LINE to the line of the file that starts with the prefix and asserts there is one.
one_line() {
  local n
  LINE="$(awk -v p="$2" 'index($0, p) == 1' "$1")"
  n="$(awk -v p="$2" 'index($0, p) == 1 { n++ } END { print n + 0 }' "$1")"
  t_assert_eq 1 "$n" "${1##*/}: lines starting [$2]"
}

# new_task <id>: sets TD and WT and creates a light worktree task with a real worktree of the scratch project.
new_task() {
  TD="$KIT_REPO/.tasks/$1"
  WT="$KIT_REPO/.worktrees/$1"
  git -C "$KIT_REPO" worktree add -q -b "$1" "$WT"
  mkdir -p "$TD/execution"
  bash "$S" init "$TD" --task-id "$1" --isolation worktree --branch "$1" --worktree "$WT"
  bash "$S" set "$TD" profile=light
}

run_line() { # run_line <command line>: runs it for the current task, sets RC and OUT (stdout and stderr merged)
  run env WORKTREE="$WT" TASK_DIR="$TD" PATH="$P/bin:$PATH" bash -c "$1"
}

# run_line_out <command line>: as run_line, but OUT holds stdout only, because git may warn on stderr.
run_line_out() {
  RC=0
  OUT="$(env WORKTREE="$WT" TASK_DIR="$TD" PATH="$P/bin:$PATH" bash -c "$1" 2>"$w/err")" || RC=$?
}

recorded() { # prints the ledger status of the step in the current task, or none
  jq -r --arg id "$STEP" '.steps[$id].status // "none"' "$TD/state.json"
}

steps_of() { # steps_of <profile>
  run bash "$L" steps --stage release --profile "$1" --task-dir "$TD" --capabilities "$CAPS" --plugin-root "$P"
}

audit_of() {
  run bash "$L" audit --task-dir "$TD" --stage release --capabilities "$CAPS" --plugin-root "$P"
}

record_close() {
  run bash "$S" step "$TD" release.close "done" --reason close --stage release
  t_assert_eq 0 "$RC" "record release.close: exit ($OUT)"
}

# lists <label> <light expected> <full expected>
lists() {
  steps_of light
  t_assert_eq 0 "$RC" "$1: light exit ($OUT)"
  t_assert_eq "$2" "$OUT" "$1: light list"
  steps_of full
  t_assert_eq 0 "$RC" "$1: full exit ($OUT)"
  t_assert_eq "$3" "$OUT" "$1: full list"
}

# ---- The command lines of the two command files
# shellcheck disable=SC2016 # the dollar names are the literal text of the command files
LS_PREFIX='git -C "$WORKTREE" ls-files '
one_line "$P/commands/release.md" 'harness-direction record '
RELEASE_LINE="$LINE"
one_line "$P/commands/run-card.md" 'harness-direction record '
CARD_LINE="$LINE"
one_line "$P/commands/run-card.md" 'harness-direction applicable '
APPLICABLE_LINE="$LINE"
one_line "$P/commands/run-card.md" "$LS_PREFIX"
LS_LINE="$LINE"
NAMES=(release.md run-card.md)
LINES=("$RELEASE_LINE" "$CARD_LINE")

# ---- Case 1: ladder data and applicability, before any page is committed
new_task ABC-001-no-page
lists "no page" "$LIGHT_NONE" "$FULL_NONE"

new_task ABC-002-draft
mkdir -p "$WT/docs/direction"
cp "$FX/applicable/pages/draft.md" "$WT/docs/direction/a.md"
lists "draft page" "$LIGHT_NONE" "$FULL_NONE"

new_task ABC-003-approved
mkdir -p "$WT/docs/direction"
cp "$FX/applicable/pages/approved.md" "$WT/docs/direction/a.md"
lists "approved page" "$LIGHT_DIR" "$FULL_DIR"

# shellcheck disable=SC2016 # $a, $b and $id belong to jq
t_assert_exit 0 jq -e --arg id "$STEP" \
  '([.steps[] | select(.id == $id)][0].applies_when) as $a
   | ([.steps[] | select(.id == "build.direction-check")][0].applies_when) as $b
   | $a != null and $a == $b' "$J"

refusal="REFUSED $STEP: never-skip step"
run bash "$L" skip-check "$STEP" --plugin-root "$P"
t_assert_eq 4 "$RC" "skip-check: exit ($OUT)"
t_assert_contains "$OUT" "$refusal" "skip-check: message"
before="$(cat "$TD/state.json")"
run bash "$S" step "$TD" "$STEP" skipped --reason x --stage release
t_assert_eq 4 "$RC" "record as skipped: exit ($OUT)"
t_assert_eq "$before" "$(cat "$TD/state.json")" "record as skipped: state.json is unchanged"

# ---- The record pages go on main; every later task has them
mkdir -p "$KIT_REPO/docs/direction"
cp -R "$FX/record/pages/." "$KIT_REPO/docs/direction/"
git -C "$KIT_REPO" add -- docs
git -C "$KIT_REPO" commit -q -m pages

# ---- Case 2: an ask row with no owner answer stops the step and the close
for i in 0 1; do
  name="${NAMES[$i]}"
  new_task "ABC-01$i-ask"
  cp "$FX/record/rows/ask-unclaimed.md" "$TD/execution/aspect-decisions.md"
  run_line "${LINES[$i]}"
  t_assert_eq 1 "$RC" "$name, unproved ask row: exit ($OUT)"
  t_assert_contains "$OUT" "needs an owner answer and has none" "$name, unproved ask row: message"
  t_assert_eq none "$(recorded)" "$name, unproved ask row: no ledger record"
  changed="$(git -C "$WT" status --porcelain -- docs)"
  t_assert_eq "" "$changed" "$name, unproved ask row: pages are unchanged"
  audit_of
  t_assert_eq 1 "$RC" "$name, unproved ask row: audit exit ($OUT)"
  t_assert_contains "$OUT" "AUDIT-MISSING release.direction-promote" "$name, unproved ask row: audit"
  record_close
  audit_of
  t_assert_eq 1 "$RC" "$name, close recorded: audit exit ($OUT)"
  t_assert_contains "$OUT" "AUDIT-MISSING release.direction-promote" "$name, close recorded: audit"
done

# Control: the same rows pass a line without `record`, so case 2 catches a command line that lost it.
for i in 0 1; do
  name="${NAMES[$i]}"
  new_task "ABC-02$i-no-record"
  cp "$FX/record/rows/ask-unclaimed.md" "$TD/execution/aspect-decisions.md"
  mutant="$(printf '%s\n' "${LINES[$i]}" | sed 's/^harness-direction record [^&]*&& //')"
  t_assert_exit 1 test "$mutant" = "${LINES[$i]}"
  run_line "$mutant"
  t_assert_eq 0 "$RC" "$name without record: exit ($OUT)"
  t_assert_eq "done" "$(recorded)" "$name without record: ledger record"
done

# ---- Case 3: a recorded agent choice reaches the page, and the listing names it
for i in 0 1; do
  name="${NAMES[$i]}"
  id="ABC-03$i-agent"
  new_task "$id"
  cp "$FX/record/rows/agent.md" "$TD/execution/aspect-decisions.md"
  run_line "${LINES[$i]}"
  t_assert_eq 0 "$RC" "$name, agent row: exit ($OUT)"
  t_assert_eq "done" "$(recorded)" "$name, agent row: ledger record"
  block="$(awk '$0 == "### import-order" { on = 1; print; next } /^###/ { on = 0 } on' "$WT/docs/direction/code-style.md")"
  t_assert_contains "$block" "- by: agent" "$name, agent row: entry names the agent"
  t_assert_contains "$block" "- record: code-style-$id-import-order" "$name, agent row: entry names its record"
  t_assert_exit 0 test -s "$WT/docs/direction/decisions/code-style-$id-import-order.md"
  changed="$(git -C "$KIT_REPO" status --porcelain)"
  t_assert_eq "" "$changed" "$name, agent row: main checkout is unchanged"
  audit_of
  t_assert_eq 1 "$RC" "$name, agent row, close unrecorded: audit exit ($OUT)"
  t_assert_contains "$OUT" "AUDIT-MISSING release.close" "$name, agent row, close unrecorded: audit"
  t_assert_not_contains "$OUT" "$STEP" "$name, agent row, close unrecorded: audit"
  record_close
  audit_of
  t_assert_eq 0 "$RC" "$name, agent row, close recorded: audit exit ($OUT)"

  [ "$name" = run-card.md ] || continue
  run_line_out "$APPLICABLE_LINE"
  t_assert_eq 0 "$RC" "pages directory: exit ($(cat "$w/err"))"
  t_assert_eq docs/direction "$OUT" "pages directory: value"
  pages="$OUT"
  ph='<pages dir>'
  cmd="${LS_LINE//"$ph"/$pages}"
  t_assert_exit 1 test "$cmd" = "$LS_LINE"
  run_line_out "$cmd"
  t_assert_eq 0 "$RC" "listing: exit ($(cat "$w/err"))"
  listed="$(printf '%s\n' "$OUT" | LC_ALL=C sort)"
  expected="docs/direction/code-style.md"$'\n'"docs/direction/decisions/code-style-$id-import-order.md"
  t_assert_eq "$expected" "$listed" "listing: the page and its record"

  paths=()
  while IFS= read -r path; do
    paths+=("$path")
  done <<<"$listed"
  run bash "$C" "$TD" --message "Record the decisions" -- ${paths[@]+"${paths[@]}"}
  t_assert_eq 0 "$RC" "commit of the listed files: exit ($OUT)"
  committed="$(git -C "$WT" show --name-only --format= HEAD | LC_ALL=C sort)"
  t_assert_eq "$expected" "$committed" "commit of the listed files: names"
  run_line_out "$cmd"
  t_assert_eq 0 "$RC" "listing after the commit: exit ($(cat "$w/err"))"
  t_assert_eq "" "$OUT" "listing after the commit: nothing left"
done

# ---- Case 4: `record` succeeds and `check` fails on a planted page finding
planted() { # planted <id>: a new task with the agent row and a page that the check blocks
  new_task "$1"
  cp "$FX/record/rows/agent.md" "$TD/execution/aspect-decisions.md"
  cp "$FX/page-lint/planted/no-mark/architecture-and-stack.md" "$WT/docs/direction/architecture-and-stack.md"
}

for i in 0 1; do
  name="${NAMES[$i]}"
  id="ABC-04$i-page"
  planted "$id"
  run_line "${LINES[$i]}"
  t_assert_eq 1 "$RC" "$name, page finding: exit ($OUT)"
  t_assert_contains "$OUT" "blocked page-statement-mark" "$name, page finding: message"
  t_assert_exit 0 test -s "$WT/docs/direction/decisions/code-style-$id-import-order.md"
  t_assert_eq none "$(recorded)" "$name, page finding: no ledger record"
  audit_of
  t_assert_eq 1 "$RC" "$name, page finding: audit exit ($OUT)"
  t_assert_contains "$OUT" "AUDIT-MISSING release.direction-promote" "$name, page finding: audit"

  # Control: the same tree passes a line without `check`, so the case above catches a command line that lost it.
  planted "ABC-05$i-no-check"
  mutant="$(printf '%s\n' "${LINES[$i]}" | sed 's/ && harness-direction check [^&]*//')"
  t_assert_exit 1 test "$mutant" = "${LINES[$i]}"
  run_line "$mutant"
  t_assert_eq 0 "$RC" "$name without check: exit ($OUT)"
  t_assert_eq "done" "$(recorded)" "$name without check: ledger record"
done

# ---- Case 5: a task directory that does not exist
new_task ABC-060-worktree
TD="$KIT_REPO/.tasks/ABC-099-missing"
for i in 0 1; do
  name="${NAMES[$i]}"
  run_line "${LINES[$i]}"
  t_assert_exit 0 test "$RC" -ne 0
  t_assert_exit 1 test -e "$TD"
done

t_summary
