#!/usr/bin/env bash
# Test of the tool sequence of the direction sweep: the draft pages block, the three page answers are written with
# `harness-direction page write`, an open point that two cards cite is filed with `harness-inbox ask` and
# `harness-project decide add`, and a new point under an approved page is written and filed for the waiting card.
# Runs offline, writes only in scratch and makes no model call. It does not repeat the refusals of page write or
# the gates of readiness. A missing jq or git prints one DEFERRED line.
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
    t_defer "direction sweep" "bash tools/tests/test-direction-sweep.sh" "$tool"
    t_summary
  fi
done

unset HARNESS_PROJECT_MAX_CARDS HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
# Called directly: its exports must reach this shell.
kit_repo

FX="$here/fixtures/direction/sweep"
GATES="$here/fixtures/direction/project-gates"
scratch="$(t_tmpdir)"
proj="${KIT_REPO:?}/.tasks/ABC-001-shop"
pages="$KIT_REPO/docs/direction"
mkdir -p "$proj/plan" "$proj/research" "$pages"
cp "$FX/decomposition.json" "$proj/plan/decomposition.json"
cp "$GATES/features.json" "$proj/features.json"
cp "$GATES/spec.md" "$proj/research/spec.md"
cp "$FX/pages/architecture-and-stack.md" "$FX/pages/data.md" "$FX/pages/documentation.md" "$pages/"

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
write_page() { run harness-direction page write --tree "$KIT_REPO" --project-dir "$proj" "$@"; }
drafts() { run harness-direction applicable --tree "$KIT_REPO" --project-dir "$proj" --drafts; }
cite_open() {
  run harness-direction cite-check --tree "$KIT_REPO" --project-dir "$proj" --open-points \
    "$proj/plan/decomposition.json"
}
readiness() { run harness-project readiness --project-dir "$proj"; }

# has_line <line>: yes or no for a whole line of $OUT.
has_line() {
  if printf '%s\n' "$OUT" | grep -F -x -- "$1" >/dev/null; then echo yes; else echo no; fi
}
# page_line <page file> <line>: yes or no for a whole line of the page.
page_line() {
  if grep -F -x -- "$2" "$pages/$1" >/dev/null; then echo yes; else echo no; fi
}
# snapshot: every file of the pages directory with its checksum.
snapshot() { find "$pages" -type f -exec cksum {} + | LC_ALL=C sort; }
# question_count <point>: the number of inbox question lines that start with the point's id.
question_count() { grep -c "^Question: $1: " "$proj/inbox/questions.md" || true; }
# title_of <decision id>: the title of the decision in the decomposition.
title_of() { jq -r --arg id "$1" '.decisions[] | select(.id == $id) | .title' "$proj/plan/decomposition.json"; }

# ---- drafts block
drafts
t_assert_eq 0 "$RC" "drafts block: applicable exit"
t_assert_eq $'architecture-and-stack\ndata\ndocumentation' "$OUT" "drafts block: the draft pages"
readiness
t_assert_eq 1 "$RC" "drafts block: readiness exit"
for id in architecture-and-stack data documentation; do
  t_assert_eq yes "$(has_line "LINT draft-page $id")" "drafts block: readiness names $id"
done

# ---- not applying needs a reason
mkdir "$scratch/noreason"
grep -v '^reason:' "$FX/answered/documentation.md" >"$scratch/noreason/documentation.md"
before="$(snapshot)"
write_page "$scratch/noreason/documentation.md"
t_assert_eq 1 "$RC" "reason required: page write exit"
t_assert_contains "$ERR" "page-format" "reason required: the finding"
t_assert_eq "$before" "$(snapshot)" "reason required: the pages changed"

# ---- three answers in one call: change, approve, not applying
write_page "$FX/answered/architecture-and-stack.md" "$FX/answered/data.md" "$FX/answered/documentation.md"
t_assert_eq 0 "$RC" "three answers: page write exit"
drafts
t_assert_eq 0 "$RC" "three answers: applicable exit"
t_assert_eq "" "$OUT" "three answers: no draft is left"
t_assert_eq yes "$(page_line architecture-and-stack.md "approval: approved")" "change: approval"
t_assert_eq yes "$(page_line architecture-and-stack.md "The application stays one process.")" "change: the owner's words"
t_assert_eq no "$(page_line architecture-and-stack.md "The application runs as two processes.")" \
  "change: the drafted statement is gone"
t_assert_eq yes "$(page_line data.md "approval: approved")" "approve: approval"
t_assert_eq "$(grep -v '^approval:' "$FX/pages/data.md")" "$(grep -v '^approval:' "$pages/data.md")" \
  "approve: only the approval line differs"
t_assert_eq yes "$(page_line documentation.md "approval: not-applicable")" "not applying: approval"
t_assert_eq yes "$(page_line documentation.md "reason: the project ships no document")" "not applying: reason"

# ---- refusals after approval
before="$(snapshot)"
write_page "$FX/pages/data.md"
t_assert_eq 1 "$RC" "draft over approved: exit"
t_assert_contains "$ERR" "a draft does not replace" "draft over approved: the refusal"
mkdir "$scratch/unknown"
awk '$0 == "aspect: data" { print "aspect: accessibility"; next } { print }' "$FX/answered/data.md" \
  >"$scratch/unknown/accessibility.md"
write_page "$scratch/unknown/accessibility.md"
t_assert_eq 1 "$RC" "unknown aspect: exit"
t_assert_contains "$ERR" "page-aspect" "unknown aspect: the finding"
t_assert_exit 1 test -e "$pages/accessibility.md"
write_page "$scratch/no-such-page/data.md"
t_assert_eq 2 "$RC" "missing candidate: exit"
t_assert_eq "$before" "$(snapshot)" "refusals after approval: the pages changed"

# ---- open points
run harness-direction context --tree "$KIT_REPO" --project-dir "$proj" '**'
t_assert_eq 0 "$RC" "open points: context exit"
t_assert_contains "$OUT" "### retention" "open points: context holds the entry"
t_assert_contains "$OUT" "- state: open" "open points: context holds the state"
cite_open
t_assert_eq 1 "$RC" "open points: cite-check exit"
t_assert_contains "$OUT" "open-point store data#retention:" "open points: the card store"
t_assert_contains "$OUT" "open-point report data#retention:" "open points: the card report"

# ---- an unfiled point is not ready for readiness
readiness
t_assert_eq 1 "$RC" "unfiled point: readiness exit"
t_assert_contains "$OUT" "LINT open-point store data#retention:" "unfiled point: the card store"
t_assert_contains "$OUT" "LINT open-point report data#retention:" "unfiled point: the card report"

# ---- a decision without a card is refused
before="$(cksum "$proj/plan/decomposition.json")"
run harness-project decide add --project-dir "$proj" --id data-retention --title "data#retention: x" --blocks ""
t_assert_eq 2 "$RC" "input missing: decide add exit"
t_assert_eq "$before" "$(cksum "$proj/plan/decomposition.json")" "input missing: the decomposition changed"

# ---- filing the point that two cards cite
run harness-inbox ask --task-dir "$proj" --id-prefix "ABC-001-shop-data-retention" \
  --text "data#retention: How long is a stored list kept? Begin the answer with one option label." \
  --blocking --parked "store, report" \
  --option 'keep forever||no deletion code|the store grows|' \
  --option 'one year||a bounded store|old lists are deleted|'
t_assert_eq 0 "$RC" "filing: ask exit"
qid="$OUT"
run harness-project decide add --project-dir "$proj" --id data-retention \
  --title "data#retention: how long a stored list is kept" --blocks store,report --inbox-id "$qid"
t_assert_eq 0 "$RC" "filing: decide add exit"
t_assert_eq 1 "$(question_count "data#retention")" "filing: one question starts with the point id"
title="$(title_of data-retention)"
t_assert_eq "data#retention:" "${title%% *}" "filing: the decision title starts with the point id"
readiness
t_assert_eq 0 "$RC" "filed point: readiness exit"
for line in "CARD store NEEDS-ANSWER decision data-retention" "CARD report NEEDS-ANSWER decision data-retention" \
  "CARD notes READY"; do
  t_assert_eq yes "$(has_line "$line")" "filed point: readiness holds $line"
done

# ---- a new point under an approved page
write_page "$FX/new-point/data.md"
t_assert_eq 0 "$RC" "new point: page write exit"
drafts
t_assert_eq 0 "$RC" "new point: applicable exit"
t_assert_eq "" "$OUT" "new point: no draft"
t_assert_eq yes "$(page_line data.md "approval: approved")" "new point: the page stays approved"
state="$(awk '/^##/ { inside = ($0 == "### export-format") } inside && /^- state:/ { print }' "$pages/data.md")"
t_assert_eq "- state: open" "$state" "new point: the entry is open"
cite_open
t_assert_eq 0 "$RC" "new point: cite-check exit"
t_assert_not_contains "$OUT" "data#export-format" "new point: a point that no card cites is not named"

# ---- the new point filed for the waiting card
run harness-inbox ask --task-dir "$proj" --id-prefix "ABC-001-shop-data-export" \
  --text "data#export-format: Which export format is used? Begin the answer with one option label." \
  --blocking --parked "report" \
  --option 'CSV||opens in a spreadsheet|no nesting|' \
  --option 'JSON||keeps nesting|no spreadsheet view|'
t_assert_eq 0 "$RC" "new point filing: ask exit"
qid="$OUT"
run harness-project decide add --project-dir "$proj" --id data-export \
  --title "data#export-format: which export format is used" --blocks report --inbox-id "$qid"
t_assert_eq 0 "$RC" "new point filing: decide add exit"
t_assert_eq 1 "$(question_count "data#export-format")" "new point filing: one question starts with the point id"
title="$(title_of data-export)"
t_assert_eq "data#export-format:" "${title%% *}" "new point filing: the decision title starts with the point id"
readiness
t_assert_eq 0 "$RC" "new point filing: readiness exit"
t_assert_eq yes "$(has_line "CARD report NEEDS-ANSWER decision data-export, decision data-retention")" \
  "new point filing: the waiting card"

# ---- no model call
t_assert_eq "" "$(cat "$KIT_CALLS")"

t_summary
