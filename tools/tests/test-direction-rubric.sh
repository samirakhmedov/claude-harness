#!/usr/bin/env bash
# Test of the rubric docs/rubrics/direction.md: its headings and checks, its coverage block run on the recorded
# candidates, a planted candidate and kept, draft and broken pages, and the critic stage word in the agent, the
# gate fragment and the shared conventions. Runs offline and writes only in scratch.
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

plugin="$root/plugins/harness"
rubric="$plugin/docs/rubrics/direction.md"
recorded="$here/fixtures/direction/drafter/service/recorded"
page_write="$here/fixtures/direction/page-write"
planted="$here/fixtures/direction/rubric/architecture-and-stack.md"
task="$KIT_REPO/.tasks/rubric-check"
pages="$KIT_REPO/docs/direction"
cand="$task/research/direction/architecture-and-stack.md"
page="$pages/architecture-and-stack.md"
arch="$recorded/architecture-and-stack.md"
io="$(t_tmpdir)"
mkdir -p "$task/research/direction" "$pages"

covered='coverage: all 12 aspects covered'
uncovered='coverage: architecture-and-stack: no direction and no stated reason'

# reset_candidates: the recorded candidates and an empty pages directory.
reset_candidates() {
  rm -f "$task/research/direction"/*.md "$pages"/*.md
  cp "$recorded"/*.md "$task/research/direction/"
}

# run_env <env arguments...>: runs the extracted block; sets RC, OUT, ERR and LINES_OUT (the coverage lines).
run_env() {
  RC=0
  env "$@" bash "$io/block.sh" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out")"
  ERR="$(cat "$io/err")"
  LINES_OUT="$(grep '^coverage: ' "$io/out" || true)"
}

run_block() {
  run_env TASK_DIR="$task" PROJECT_DIR="$KIT_REPO" CLAUDE_PLUGIN_ROOT="$plugin"
}

# expect <label> <exit> <coverage lines>: runs the block on the current candidates and pages.
expect() {
  run_block
  t_assert_eq "$2" "$RC" "$1: exit"
  t_assert_eq "$3" "$LINES_OUT" "$1: coverage lines"
}

# ---- T1: rubric presence -----------------------------------------------------------------------------------

for heading in '# Rubric - direction stage' '## Checks' '## Coverage check' '## Falsification commands' \
  '## What a first pass would miss'; do
  t_assert_exit 0 grep -qxF -e "$heading" "$rubric"
done
for lead in 'Coverage:' 'Kept pages:' 'Options are real:' 'Facts are cited and current:' \
  'Existing code is respected:' 'Neutral options:' 'Language and secrets:'; do
  t_assert_exit 0 grep -qE -e "^[0-9]+\. $lead" "$rubric"
done
for literal in 'approved' 'not-applicable' 'research.direction' 'critique/direction.md'; do
  t_assert_exit 0 grep -qF -e "$literal" "$rubric"
done

# ---- T2: the coverage block --------------------------------------------------------------------------------

# The one bash fence under the heading "## Coverage check".
awk '/^## /{on = ($0 == "## Coverage check"); next} on && /^```bash$/{f = 1; next} f && /^```$/{exit} f' \
  "$rubric" >"$io/block.sh"
t_assert_exit 0 test -s "$io/block.sh"
sed '1d;$d' "$io/block.sh" >"$io/inner.sh"
t_assert_exit 0 bash -n "$io/block.sh"
t_assert_exit 0 bash -n "$io/inner.sh"

# ---- T3 and T4: the recorded candidates and the planted one ------------------------------------------------

reset_candidates
expect "T3 recorded candidates" 0 "$covered"

reset_candidates
cp "$planted" "$cand"
expect "T4 planted candidate" 1 "$uncovered"

# ---- T5 and T6: a kept page covers the aspect --------------------------------------------------------------

for kept in approved not-applicable; do
  reset_candidates
  cp "$planted" "$cand"
  cp "$page_write/$kept/architecture-and-stack.md" "$page"
  expect "T5 T6 kept $kept page" 0 "$covered"
done

# ---- T7: a missing candidate -------------------------------------------------------------------------------

reset_candidates
rm "$task/research/direction/data.md"
expect "T7 no candidate" 1 'coverage: data: no direction and no stated reason'

# ---- T8 and T9: a candidate without a statement ------------------------------------------------------------

reset_candidates
awk '/^## /{d = ($0 == "## Direction")} d && !/^(#|- |$)/{next} {print}' "$arch" >"$cand"
t_assert_exit 1 cmp -s "$arch" "$cand"
t_assert_exit 0 grep -qxF -e '### statement' "$cand"
expect "T8 statement without text" 1 "$uncovered"

reset_candidates
awk '{print} /^### statement$/{print "- superseded: statement-two"}' "$arch" >"$cand"
t_assert_exit 1 cmp -s "$arch" "$cand"
expect "T8 superseded statement" 1 "$uncovered"

reset_candidates
awk '{print} /^approval: draft$/{print "reason: the project holds no such part"}' "$planted" >"$cand"
t_assert_exit 1 cmp -s "$planted" "$cand"
expect "T9 frontmatter reason only" 1 "$uncovered"

# ---- T10: a draft page of the pages directory --------------------------------------------------------------

reset_candidates
rm "$cand"
cp "$arch" "$page"
expect "T10 draft page with a statement, no candidate" 0 "$covered"

reset_candidates
rm "$cand"
cp "$planted" "$page"
expect "T10 draft page without a statement, no candidate" 1 "$uncovered"

reset_candidates
cp "$planted" "$cand"
cp "$arch" "$page"
expect "T10 candidate without a statement beside a draft page" 1 "$uncovered"

# ---- T14 to T16: a candidate or page that is wrong ---------------------------------------------------------

reset_candidates
sed -e 's/^approval: draft$/approval: approved/' "$arch" >"$cand"
t_assert_exit 1 cmp -s "$arch" "$cand"
expect "T14 approved candidate" 1 'coverage: architecture-and-stack: candidate approval is not draft'

reset_candidates
sed -e 's/^aspect: architecture-and-stack$/aspect: data/' "$arch" >"$cand"
t_assert_exit 1 cmp -s "$arch" "$cand"
expect "T15 candidate of another aspect" 1 'coverage: architecture-and-stack: aspect differs from the file name'

reset_candidates
sed -e 's/^approval: draft$/approval: maybe/' "$recorded/data.md" >"$pages/data.md"
t_assert_exit 1 cmp -s "$recorded/data.md" "$pages/data.md"
expect "T16 broken page" 1 'coverage: data: page does not parse'

# ---- T11: missing input ------------------------------------------------------------------------------------

# expect_input <label> <message>: the last run checked nothing and said why.
expect_input() {
  t_assert_eq 2 "$RC" "$1: exit"
  t_assert_not_contains "$OUT" 'aspects covered' "$1: no success line"
  t_assert_contains "$ERR" "coverage-input: $2" "$1: message"
}

reset_candidates
expect "T11 control" 0 "$covered"
run_env -u TASK_DIR PROJECT_DIR="$KIT_REPO" CLAUDE_PLUGIN_ROOT="$plugin"
expect_input "T11 TASK_DIR unset" 'TASK_DIR is empty or unset'
run_env TASK_DIR="$task" PROJECT_DIR="$io/absent" CLAUDE_PLUGIN_ROOT="$plugin"
expect_input "T11 PROJECT_DIR absent" 'PROJECT_DIR is not a directory'
mkdir -p "$io/no-data"
run_env HARNESS_DIRECTION_DATA_ROOT="$io/no-data" TASK_DIR="$task" PROJECT_DIR="$KIT_REPO" \
  CLAUDE_PLUGIN_ROOT="$plugin"
expect_input "T11 empty aspect data" 'the aspect loader failed'

# ---- T12: the critic stage word ----------------------------------------------------------------------------

# line_names <file> <line selector> <literal>: 0 the selected line holds the literal, 1 it does not, 2 the selector
# does not pick exactly one line.
# t_assert_exit calls it by name, so ShellCheck sees no call.
# shellcheck disable=SC2329
line_names() {
  local picked
  [ "$(grep -c -e "$2" "$1")" = 1 ] || return 2
  picked="$(grep -e "$2" "$1")"
  case "$picked" in
    *"$3"*) return 0 ;;
  esac
  return 1
}

# file | line selector | literal, with " :: " between them.
cat >"$io/pins" <<'EOF'
agents/fl-critic.md :: ^description: :: , direction,
agents/fl-critic.md :: ^- `stage` - one of :: `direction`
commands/_fragments/critic-gate.md :: ^- `STAGE` - one of :: | direction |
commands/_fragments/critic-gate.md :: ^- `PRODUCER` :: `STAGE=direction`
commands/_fragments/critic-gate.md :: ^- `PRODUCER` :: `PRODUCER` is the step `research.direction` and
commands/_fragments/critic-gate.md :: ^- `PRODUCER` :: critique/direction.md
docs/conventions.md :: ^- `fl-critic`:  :: `direction`
EOF

rows=0
while IFS= read -r row; do
  rows=$((rows + 1))
  file="${row%% :: *}"
  rest="${row#* :: }"
  selector="${rest%% :: *}"
  literal="${rest#* :: }"
  t_assert_exit 0 line_names "$plugin/$file" "$selector" "$literal"
  sed -e "/$selector/s/direction//g" "$plugin/$file" >"$io/no-word.md"
  t_assert_exit 1 cmp -s "$plugin/$file" "$io/no-word.md"
  t_assert_exit 1 line_names "$io/no-word.md" "$selector" "$literal"
done <"$io/pins"
t_assert_eq 7 "$rows" "pin rows read"

# ---- T13: no other program was called ----------------------------------------------------------------------

t_assert_exit 0 test -f "$KIT_CALLS"
t_assert_eq "" "$(cat "$KIT_CALLS")" "no claude, curl or wget call"

t_summary
