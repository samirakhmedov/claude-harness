#!/usr/bin/env bash
# Test of `harness-direction record` on the record fixtures, in scratch: the rows of a task and the proven answers of
# the owner as page entries and decision records, the skip rules, a rerun after another task replaced a record, the
# refusals, secrets, the page shape, the pages directory, usage errors and the row lines of the handoff template. Every
# refused call leaves the tree as it was.
# Acceptance ids of the card: A-1 (this file passes under tools/tests/run.sh), A-2 (an agent choice reaches a card
# worktree, not the main checkout), A-3 (an `ask` row needs a proof), A-4 (one project answer gives the same files on
# two branches), A-5 (a second run changes nothing). Every archive is written by harness-inbox. Runs offline, writes
# only in scratch and uses the shipped aspect data.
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

export HARNESS_FAKE_NOW=1700000000
entry="$root/plugins/harness/bin/harness-direction"
I="$root/plugins/harness/bin/harness-inbox"
io="$(t_tmpdir)"
work="$(t_tmpdir)"
fx="$here/fixtures/direction/record"
applicable="$here/fixtures/direction/applicable"

S=architecture-and-stack
C=code-style
store="$S#data-store"
build="$S#build-system"
import="$C#import-order"
naming="$C#naming-and-layout"
needs="needs an owner answer and has none"

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

# snapshot <dir>: every path below the directory and the checksum of every file.
snapshot() {
  find "$1" | LC_ALL=C sort
  find "$1" -type f -exec cksum {} + | LC_ALL=C sort
}

# unprinted <label> <string>: neither stream of the last run holds the string, which a failure does not echo.
unprinted() {
  local found=no
  case "$OUT$ERR" in *"$2"*) found=yes ;; esac
  t_assert_eq no "$found" "$1: a planted string is printed"
}

# ask <dir> <id prefix> <question text> [<label>...]: sets QID.
ask() {
  local dir="$1" prefix="$2" text="$3" label
  local -a options=()
  shift 3
  for label in "$@"; do
    options[${#options[@]}]=--option
    case "$label" in
      *'|'*) options[${#options[@]}]="$label" ;;
      *) options[${#options[@]}]="$label|||" ;;
    esac
  done
  QID="$("$I" ask --task-dir "$dir" --id-prefix "$prefix" --text "$text" ${options[@]+"${options[@]}"})"
}

# answer <dir> <text>: the owner answer of QID, which apply_inbox then moves to the archive.
answer() { printf '## %s\n%s\n' "$QID" "$2" >"$1/inbox/answers.md"; }

apply_inbox() { "$I" apply --task-dir "$1" --locks-dir "$work/locks" --board-dir "$HARNESS_BOARD_DIR" >/dev/null; }

# answered <dir> <point> <reply> <label>...: files the question of a card, answers it and applies the answer.
answered() {
  local dir="$1" point="$2" reply="$3"
  shift 3
  ask "$dir" card "$point: which one? Begin the answer with one option label." "$@"
  answer "$dir" "$reply"
  apply_inbox "$dir"
}

# new_case: sets TREE, a scratch tree with the fixture pages, and TASK, a new task directory of the scratch project.
count=100
new_case() {
  count=$((count + 1))
  TREE="$(t_tmpdir)"
  mkdir -p "$TREE/docs/direction"
  cp -R "$fx/pages/." "$TREE/docs/direction/"
  TASK="$KIT_REPO/.tasks/ABC-$count-case"
  mkdir -p "$TASK/execution"
}

# use_rows <fixture name>: the row file of TASK is a copy of the fixture.
use_rows() { cp "$fx/rows/$1" "$TASK/execution/aspect-decisions.md"; }

# add_row <point> [<key: text>...]: appends one block, the required lines and the given ones, to the row file of TASK.
add_row() {
  local point="$1" file="$TASK/execution/aspect-decisions.md" line
  shift
  [ -s "$file" ] || printf '# Aspect decisions\n\n' >"$file"
  {
    printf '### %s\n' "$point"
    printf -- '- %s\n' 'what: A planted choice' 'why: A planted reason' 'option: Planted - unverified' \
      'where: app/main.py'
    for line in "$@"; do
      printf -- '- %s\n' "$line"
    done
    printf '\n'
  } >>"$file"
}

# run_record <tree> <task dir>
run_record() { capture "$BASH" "$entry" record --tree "$1" --task-dir "$2"; }

# expect_ok <label>: exit 0 and nothing printed.
expect_ok() {
  t_assert_eq 0 "$RC" "$1: exit"
  t_assert_eq "" "$OUT" "$1: stdout"
  t_assert_eq "" "$ERR" "$1: stderr"
}

# expect_unchanged <label> <tree> <task dir>: a run that succeeds silently and leaves the tree as it was.
expect_unchanged() {
  local before
  before="$(snapshot "$2")"
  run_record "$2" "$3"
  expect_ok "$1"
  t_assert_eq "$before" "$(snapshot "$2")" "$1: the tree changed"
}

# expect_refused <label> <exit> <needle> <tree> <task dir>: the run ends with that code, names the needle on stderr
# and leaves the tree as it was.
expect_refused() {
  local before
  before="$(snapshot "$4")"
  run_record "$4" "$5"
  t_assert_eq "$2" "$RC" "$1: exit"
  t_assert_eq "" "$OUT" "$1: stdout"
  t_assert_contains "$ERR" "$3" "$1: stderr"
  t_assert_eq "$before" "$(snapshot "$4")" "$1: the tree changed"
}

# entry_block <page> <entry id>: the lines from the whole line "### <entry id>" to the next heading.
entry_block() {
  awk -v head="### $2" '$0 == head { on = 1; print; next } on && /^##/ { exit } on { print }' "$1"
}

# has_line and no_line <label> <text> <line>: the text holds, or does not hold, the whole line.
line_found() {
  if grep -qxF -- "$2" <<<"$1"; then echo yes; else echo no; fi
}
has_line() { t_assert_eq yes "$(line_found "$2" "$3")" "$1: missing line [$3]"; }
no_line() { t_assert_eq no "$(line_found "$2" "$3")" "$1: unexpected line [$3]"; }

# lint_ok <tree> <aspect>: the page of the aspect in the default pages directory has no finding.
# shellcheck disable=SC2329 # invoked through t_assert_exit
lint_ok() {
  (
    export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
    # shellcheck source=/dev/null
    . "$root/plugins/harness/lib/portable.sh"
    # shellcheck source=/dev/null
    . "$root/plugins/harness/lib/direction-page.sh"
    direction_page_lint "$1" "$1/docs/direction/$2.md" "$1/docs/direction"
  )
}

# ---- The fixture pages are clean before any run
new_case
t_assert_exit 0 lint_ok "$TREE" "$S"
t_assert_exit 0 lint_ok "$TREE" "$C"

# ---- An agent choice in a card worktree (A-2, A-5)
mkdir -p "$KIT_REPO/docs/direction"
cp -R "$fx/pages/." "$KIT_REPO/docs/direction/"
git -C "$KIT_REPO" add docs/direction
git -C "$KIT_REPO" commit -q -m pages
card="$(t_tmpdir)/card"
git -C "$KIT_REPO" worktree add -q -b card "$card"
new_case
task_id="${TASK##*/}"
use_rows agent.md
main_before="$(snapshot "$KIT_REPO/docs")"
run_record "$card" "$TASK"
expect_ok "agent choice"
block="$(entry_block "$card/docs/direction/$C.md" import-order)"
has_line "agent choice" "$block" '- state: decided'
has_line "agent choice" "$block" '- rule: Imports are sorted by name.'
has_line "agent choice" "$block" '- by: agent'
has_line "agent choice" "$block" "- record: $C-$task_id-import-order"
record="$card/docs/direction/decisions/$C-$task_id-import-order.md"
t_assert_exit 0 grep -qxF -- '- taken by: agent' "$record"
t_assert_exit 0 grep -qxF -- '- what: Sort imports by name' "$record"
t_assert_exit 0 grep -qxF -- '- why: A sorted list is easy to scan' "$record"
t_assert_exit 0 grep -qxF -- '- where: app/main.py' "$record"
t_assert_exit 0 grep -qxF -- \
  '- options: Sort by name - app/main.py; Keep the order of use - unverified' "$record"
t_assert_eq "$main_before" "$(snapshot "$KIT_REPO/docs")" "agent choice: the main checkout pages changed"
status="$(git -C "$KIT_REPO" status --porcelain -- docs)"
t_assert_eq "" "$status" "agent choice: the main checkout changed"
t_assert_exit 0 lint_ok "$card" "$C"
expect_unchanged "agent choice, second run" "$card" "$TASK"

# ---- An `ask` row without a proof (A-3)
new_case
use_rows ask-claimed.md
expect_refused "claimed answer without an archive" 1 "$store: $needs" "$TREE" "$TASK"
new_case
use_rows ask-unclaimed.md
expect_refused "ask row without a claim" 1 "$store: $needs" "$TREE" "$TASK"
new_case
use_rows ask-unclaimed.md
printf '\n' >>"$TASK/execution/aspect-decisions.md"
sed -n '/^### /,$p' "$fx/rows/agent.md" >>"$TASK/execution/aspect-decisions.md"
expect_refused "one refused row beside a good one" 1 "$store: $needs" "$TREE" "$TASK"
t_assert_exit 1 grep -qxF -- '### import-order' "$TREE/docs/direction/$C.md"

# ---- A proven answer for an `ask` row (A-3, A-5)
new_case
use_rows ask-claimed.md
ask "$TASK" card "$store: which store? Begin the answer with one option label." \
  'Use SQLite||||value: dependencies ["org.xerial:sqlite-jdbc"]' 'Use plain files'
answer "$TASK" 'Use SQLite. Keep it small.'
apply_inbox "$TASK"
run_record "$TREE" "$TASK"
expect_ok "proven answer"
block="$(entry_block "$TREE/docs/direction/$S.md" data-store)"
has_line "proven answer" "$block" '- state: decided'
has_line "proven answer" "$block" '- rule: Use SQLite'
no_line "proven answer" "$block" '- rule: SQLite holds the data.'
has_line "proven answer" "$block" '- by: owner'
no_line "proven answer" "$block" '- by: agent'
has_line "proven answer" "$block" "- record: $S-card-Q1"
has_line "proven answer" "$block" '- field: dependencies'
has_line "proven answer" "$block" '- value: ["org.xerial:sqlite-jdbc"]'
record="$TREE/docs/direction/decisions/$S-card-Q1.md"
t_assert_exit 0 grep -qxF -- '- taken by: owner' "$record"
t_assert_exit 0 grep -qxF -- '- where: card-Q1' "$record"
t_assert_exit 0 lint_ok "$TREE" "$S"
expect_unchanged "proven answer, second run" "$TREE" "$TASK"

# ---- An own answer with no row (A-3, A-5)
new_case
answered "$TASK" "$S#cache" 'Use Redis.' 'Use Redis' 'Use no cache'
run_record "$TREE" "$TASK"
expect_ok "own answer"
page="$TREE/docs/direction/$S.md"
block="$(entry_block "$page" cache)"
has_line "own answer" "$block" '- state: decided'
has_line "own answer" "$block" '- rule: Use Redis'
has_line "own answer" "$block" '- by: owner'
no_line "own answer" "$block" '- by: agent'
has_line "own answer" "$block" "- record: $S-card-Q1"
record="$TREE/docs/direction/decisions/$S-card-Q1.md"
t_assert_exit 0 grep -qxF -- '- taken by: owner' "$record"
t_assert_exit 0 lint_ok "$TREE" "$S"
expect_unchanged "own answer, second run" "$TREE" "$TASK"

# The same record after the entry was changed by hand and the record replaced: nothing is written again.
sed -e 's/^- rule: Use Redis$/- rule: Something newer./' \
  -e "s/^- record: $S-card-Q1\$/- record: $S-later/" "$page" >"$io/page"
cp "$io/page" "$page"
t_assert_exit 0 grep -qxF -- '- rule: Something newer.' "$page"
t_assert_exit 0 grep -qxF -- "- record: $S-later" "$page"
printf -- '- superseded by: x\n' >>"$record"
expect_unchanged "answer recorded and replaced since" "$TREE" "$TASK"

new_case
answered "$TASK" "$S#cache" 'Maybe later.' 'Use Redis' 'Use no cache'
expect_unchanged "answer without an option label" "$TREE" "$TASK"
add_row "$S#cache" 'rule: Redis holds the cache.' 'question: card-Q1' 'label: Use Redis'
expect_refused "row that claims an answer without a label" 1 "$S#cache: $needs" "$TREE" "$TASK"

# ---- One project answer on two branches (A-4, A-5)
project="$KIT_REPO/.tasks/ABC-900-shop"
mkdir -p "$project" "$HARNESS_BOARD_DIR/cards"
ask "$project" ABC-900-shop "$store: which store? Begin the answer with one option label." \
  'Use SQLite||||value: dependencies ["org.xerial:sqlite-jdbc"]' 'Use plain files'
project_qid="$QID"
answer "$project" 'Use SQLite.'
apply_inbox "$project"
branches="$(t_tmpdir)"
git -C "$KIT_REPO" worktree add -q -b one "$branches/one"
git -C "$KIT_REPO" worktree add -q -b two "$branches/two"
# project_task <task id> <why> <where>: a card of the project with the claimed row of its own.
project_task() {
  mkdir -p "$KIT_REPO/.tasks/$1/execution"
  printf -- '---\nid: %s\nproject: ABC-900-shop\n---\n' "$1" >"$HARNESS_BOARD_DIR/cards/$1.md"
  sed -e "s/^- question: .*/- question: $project_qid/" -e "s|^- why: .*|- why: $2|" \
    -e "s|^- where: .*|- where: $3|" "$fx/rows/ask-claimed.md" >"$KIT_REPO/.tasks/$1/execution/aspect-decisions.md"
}
project_task ABC-001-add-cart 'The cart needs a store' app/cart.py
project_task ABC-002-add-list 'The list needs a store' app/list.py
run_record "$branches/one" "$KIT_REPO/.tasks/ABC-001-add-cart"
expect_ok "project answer, first branch"
run_record "$branches/two" "$KIT_REPO/.tasks/ABC-002-add-list"
expect_ok "project answer, second branch"
record="docs/direction/decisions/$S-$project_qid.md"
t_assert_exit 0 cmp "$branches/one/$record" "$branches/two/$record"
t_assert_exit 0 cmp "$branches/one/docs/direction/$S.md" "$branches/two/docs/direction/$S.md"
t_assert_exit 0 grep -qxF -- '- taken by: owner' "$branches/one/$record"
block="$(entry_block "$branches/one/docs/direction/$S.md" data-store)"
has_line "project answer" "$block" '- rule: Use SQLite'
has_line "project answer" "$block" '- by: owner'
has_line "project answer" "$block" "- record: $S-$project_qid"
expect_unchanged "first branch, second run" "$branches/one" "$KIT_REPO/.tasks/ABC-001-add-cart"
expect_unchanged "second branch, second run" "$branches/two" "$KIT_REPO/.tasks/ABC-002-add-list"

# ---- Skip and replace
new_case
add_row "$S#runtime" 'rule: Java 17 runs the service.'
expect_unchanged "row whose value the entry holds" "$TREE" "$TASK"

# The answer confirms the value of an entry that an agent took.
new_case
answered "$TASK" "$naming" 'Snake case for functions.' 'Snake case for functions.' 'Camel case'
run_record "$TREE" "$TASK"
expect_ok "owner confirms an agent entry"
page="$TREE/docs/direction/$C.md"
block="$(entry_block "$page" naming-and-layout)"
has_line "owner confirms" "$block" '- by: owner'
has_line "owner confirms" "$block" "- record: $C-card-Q1"
no_line "owner confirms" "$block" '- by: agent'
block="$(entry_block "$page" naming-and-layout-before-card-q1)"
has_line "owner confirms, copy" "$block" '- superseded: naming-and-layout'
has_line "owner confirms, copy" "$block" '- by: agent'
t_assert_exit 0 grep -qxF -- '- taken by: owner' "$TREE/docs/direction/decisions/$C-card-Q1.md"
t_assert_exit 0 lint_ok "$TREE" "$C"
expect_unchanged "owner confirms, second run" "$TREE" "$TASK"

# An answer replaces an owner entry that has a record without a final newline.
new_case
decisions="$TREE/docs/direction/decisions"
old="$decisions/$S-build-system.md"
printf '%s' "$(cat "$old")" >"$io/old"
cp "$io/old" "$old"
t_assert_eq 0 "$(tail -c 1 "$old" | wc -l | tr -d '[:space:]')" "replaced entry: the old record ends in a newline"
answered "$TASK" "$build" 'Use Maven.' 'Use Maven' 'Use Gradle'
run_record "$TREE" "$TASK"
expect_ok "answer replaces an owner entry"
block="$(entry_block "$TREE/docs/direction/$S.md" build-system-before-card-q1)"
has_line "replaced entry" "$block" '- superseded: build-system'
has_line "replaced entry" "$block" '- rule: Gradle builds the project.'
t_assert_eq "$(printf '%s\n' --- "supersedes: $S-build-system" ---)" "$(head -n 3 "$decisions/$S-card-Q1.md")" \
  "replaced entry: head of the new record"
t_assert_exit 0 grep -qxF -- "- superseded by: $S-card-Q1" "$old"
t_assert_exit 0 lint_ok "$TREE" "$S"
expect_unchanged "replaced entry, second run" "$TREE" "$TASK"

# An agent row replaces an agent entry, and a later row of the same task revises it in place.
new_case
task_id="${TASK##*/}"
page="$TREE/docs/direction/$C.md"
decisions="$TREE/docs/direction/decisions"
record="$decisions/$C-$task_id-naming-and-layout.md"
old="$decisions/$C-ABC-900-old-naming-and-layout.md"
add_row "$naming" 'rule: Camel case for functions.'
run_record "$TREE" "$TASK"
expect_ok "agent row with a new rule"
block="$(entry_block "$page" naming-and-layout)"
has_line "agent replaces" "$block" '- rule: Camel case for functions.'
has_line "agent replaces" "$block" '- by: agent'
t_assert_eq 1 "$(grep -c '^### naming-and-layout-before-' "$page")" "agent replaces: superseded copies"
t_assert_exit 0 grep -qxF -- "supersedes: $C-ABC-900-old-naming-and-layout" "$record"
t_assert_exit 0 grep -qxF -- "- superseded by: $C-$task_id-naming-and-layout" "$old"
add_row "$naming" 'rule: Kebab case for functions.'
run_record "$TREE" "$TASK"
expect_ok "revision of the own record"
block="$(entry_block "$page" naming-and-layout)"
has_line "revision" "$block" '- rule: Kebab case for functions.'
no_line "revision" "$block" '- rule: Camel case for functions.'
t_assert_eq 1 "$(grep -c '^### naming-and-layout-before-' "$page")" "revision: superseded copies"
t_assert_eq "$(printf '%s\n' --- "supersedes: $C-ABC-900-old-naming-and-layout" ---)" "$(head -n 3 "$record")" \
  "revision: head of the record"
t_assert_eq 1 "$(grep -c '^- superseded by:' "$old")" "revision: marks on the old record"
t_assert_exit 0 lint_ok "$TREE" "$C"
expect_unchanged "revision, second run" "$TREE" "$TASK"

# ---- A rerun after another task replaced the record of this one
# two_tasks: a new case with two task directories on one tree: sets TREE, first and second.
two_tasks() {
  new_case
  first="$TASK"
  count=$((count + 1))
  second="$KIT_REPO/.tasks/ABC-$count-case"
  mkdir -p "$second/execution"
}

# record_rule <label> <task dir> <point> <rule>: appends the row of the task and records it.
record_rule() {
  TASK="$2"
  add_row "$3" "rule: $4"
  run_record "$TREE" "$TASK"
  expect_ok "$1"
}

# rerun_kept <label> <point> <key of the first record> <key of the newer record> <newer rule>: the newer record marks
# the first one, and a run of the first task leaves the tree as it is with the newer rule live.
rerun_kept() {
  local label="$1" aspect="${2%%#*}" ident="${2#*#}" block
  t_assert_exit 0 grep -qxF -- "- superseded by: $aspect-$4" "$TREE/docs/direction/decisions/$aspect-$3.md"
  expect_unchanged "$label" "$TREE" "$first"
  block="$(entry_block "$TREE/docs/direction/$aspect.md" "$ident")"
  has_line "$label" "$block" "- rule: $5"
  has_line "$label" "$block" "- record: $aspect-$4"
}

# The first task created the entry. A changed row of its replaced record is then refused.
two_tasks
record_rule "created entry, first task" "$first" "$import" 'Imports are sorted by name.'
record_rule "created entry, second task" "$second" "$import" 'Imports are grouped by origin.'
rerun_kept "rerun after a created entry was replaced" "$import" "${first##*/}-import-order" \
  "${second##*/}-import-order" 'Imports are grouped by origin.'
TASK="$first"
add_row "$import" 'rule: Imports keep the order of use.'
expect_refused "changed row of a replaced record" 1 \
  "$import: the record of this task was replaced and the row states another value" "$TREE" "$first"

two_tasks
record_rule "open entry, first task" "$first" "$C#formatting" 'Indent with two spaces.'
record_rule "open entry, second task" "$second" "$C#formatting" 'Indent with four spaces.'
rerun_kept "rerun after a filled open entry was replaced" "$C#formatting" "${first##*/}-formatting" \
  "${second##*/}-formatting" 'Indent with four spaces.'

two_tasks
record_rule "existing entry, first task" "$first" "$naming" 'Camel case for functions.'
t_assert_eq 1 "$(grep -c '^### naming-and-layout-before-' "$TREE/docs/direction/$C.md")" \
  "existing entry, first task: superseded copies"
record_rule "existing entry, second task" "$second" "$naming" 'Kebab case for functions.'
rerun_kept "rerun after a replacing entry was replaced" "$naming" "${first##*/}-naming-and-layout" \
  "${second##*/}-naming-and-layout" 'Kebab case for functions.'

# The newer record is an answer of the owner.
two_tasks
record_rule "answer replaces, first task" "$first" "$import" 'Imports are sorted by name.'
answered "$second" "$import" 'Group by origin.' 'Group by origin' 'Sort by name'
run_record "$TREE" "$second"
expect_ok "answer replaces, second task"
rerun_kept "rerun after an owner answer replaced the entry" "$import" "${first##*/}-import-order" card-Q1 \
  'Group by origin'

# The row of the first task relies on a project answer, which proves nothing once the point is decided.
new_case
second="$TASK"
project_task ABC-004-add-order 'The order needs a store' app/order.py
first="$KIT_REPO/.tasks/ABC-004-add-order"
run_record "$TREE" "$first"
expect_ok "project answer replaced, first task"
block="$(entry_block "$TREE/docs/direction/$S.md" data-store)"
has_line "project answer replaced, first task" "$block" '- rule: Use SQLite'
has_line "project answer replaced, first task" "$block" "- record: $S-$project_qid"
answered "$second" "$store" 'Use plain files.' \
  'Use SQLite||||value: dependencies ["org.xerial:sqlite-jdbc"]' \
  'Use plain files||||value: dependencies []'
add_row "$store" 'rule: Use plain files' 'field: dependencies' 'value: []' 'question: card-Q1' 'label: Use plain files'
run_record "$TREE" "$second"
expect_ok "project answer replaced, second task"
rerun_kept "rerun after a project answer was replaced" "$store" "$project_qid" card-Q1 'Use plain files'

# The row of the first task names a question that proved nothing, so its record is the task's own.
two_tasks
TASK="$first"
add_row "$import" 'rule: Imports are sorted by name.' 'question: card-Q1' 'label: Sort by name'
run_record "$TREE" "$first"
expect_ok "unproven claim replaced, first task"
record_rule "unproven claim replaced, second task" "$second" "$import" 'Imports are grouped by origin.'
rerun_kept "rerun after the record of an unproven claim was replaced" "$import" "${first##*/}-import-order" \
  "${second##*/}-import-order" 'Imports are grouped by origin.'

# A project answer proves nothing on a point that an agent had already decided, so the record is the task's own.
new_case
second="$TASK"
first="$KIT_REPO/.tasks/ABC-005-add-view"
mkdir -p "$first/execution"
printf -- '---\nid: ABC-005-add-view\nproject: ABC-900-shop\n---\n' >"$HARNESS_BOARD_DIR/cards/ABC-005-add-view.md"
ask "$project" ABC-900-shop "$naming: which one? Begin the answer with one option label." 'Camel case' 'Kebab case'
answer "$project" 'Camel case.'
apply_inbox "$project"
TASK="$first"
add_row "$naming" 'rule: Camel case for functions.' "question: $QID" 'label: Camel case'
run_record "$TREE" "$first"
expect_ok "project claim on a decided point, first task"
block="$(entry_block "$TREE/docs/direction/$C.md" naming-and-layout)"
has_line "project claim on a decided point, first task" "$block" '- by: agent'
has_line "project claim on a decided point, first task" "$block" "- record: $C-${first##*/}-naming-and-layout"
record_rule "project claim on a decided point, second task" "$second" "$naming" 'Kebab case for functions.'
rerun_kept "rerun after the record of an unproven project claim was replaced" "$naming" \
  "${first##*/}-naming-and-layout" "${second##*/}-naming-and-layout" 'Kebab case for functions.'

# ---- Refusals
new_case
add_row "$import" 'rule: Imports are sorted by name.' 'owner-only: yes'
expect_refused "owner-only choice" 1 "$import: $needs" "$TREE" "$TASK"
new_case
add_row "$C#plain-names" 'rule: Names are short words.'
expect_refused "direction statement" 1 "$C#plain-names: $needs" "$TREE" "$TASK"
new_case
add_row "$C#line-length" 'rule: At most 120 characters.'
expect_refused "agent row over an owner entry" 1 "$C#line-length: $needs" "$TREE" "$TASK"
new_case
add_row "$C#strict-point" 'rule: Strict is on.'
expect_refused "entry level ask" 1 "$C#strict-point: $needs" "$TREE" "$TASK"
new_case
answered "$TASK" "$C#formatting" 'Two spaces.' 'Two spaces' 'Four spaces'
add_row "$C#formatting" 'rule: Indent with four spaces.'
expect_refused "row that ignores the own answer" 1 "$C#formatting: $needs" "$TREE" "$TASK"
new_case
add_row "$S#old-language" 'rule: Java and Kotlin.'
expect_refused "superseded id" 1 "$S#old-language: every entry with this id is superseded" "$TREE" "$TASK"

new_case
add_row "data#retention" 'rule: Keep data for a year.'
expect_refused "aspect without a page" 2 "data#retention: no page for the aspect" "$TREE" "$TASK"
new_case
add_row "$import" 'rule: Imports are sorted by name.'
printf 'a line without a key\n' >>"$TASK/execution/aspect-decisions.md"
expect_refused "malformed row line" 2 "a line of a block is not" "$TREE" "$TASK"
new_case
add_row "$import" 'field: dependencies' 'value: {"name": "junit"}'
expect_refused "wrong value shape" 2 "value is not JSON of the shape of its field" "$TREE" "$TASK"
new_case
add_row "$import" 'rule: Imports are sorted by name.' 'field: dependencies'
expect_refused "field without value" 2 "field and value stand only together" "$TREE" "$TASK"
new_case
add_row "$import" 'rule: Imports are sorted by name.' 'why: A second reason'
expect_refused "repeated why" 2 "repeated key: why" "$TREE" "$TASK"

# ---- A skip does not hide an owner answer or an unproven row
# recorded_gradle: a new case in which the answer "Use Gradle." is recorded on the build system, with no row file.
recorded_gradle() {
  local block
  new_case
  answered "$TASK" "$build" 'Use Gradle.' 'Use Gradle' 'Use Maven'
  run_record "$TREE" "$TASK"
  expect_ok "recorded answer"
  block="$(entry_block "$TREE/docs/direction/$S.md" build-system)"
  has_line "recorded answer" "$block" '- rule: Use Gradle'
  has_line "recorded answer" "$block" "- record: $S-card-Q1"
}
# The rows below state no field, so a skip rule that is too wide would pass them.
recorded_gradle
add_row "$build" 'rule: Use Gradle' 'question: card-Q1' 'label: Use Maven'
expect_refused "claim of another label" 1 "$build: $needs" "$TREE" "$TASK"
recorded_gradle
add_row "$build" 'rule: Bazel builds.'
expect_refused "row with a new rule and no claim" 1 "$build: $needs" "$TREE" "$TASK"
recorded_gradle
answered "$TASK" "$build" 'Use Maven.' 'Use Gradle' 'Use Maven'
t_assert_exit 0 grep -q '^## card-Q2 (archived' "$TASK/inbox/archive.md"
add_row "$build" 'rule: Use Gradle' 'question: card-Q1' 'label: Use Gradle'
expect_refused "claim of an answer that a later one replaced" 1 "$build: $needs" "$TREE" "$TASK"
new_case
answered "$TASK" "$build" 'Use Maven.' 'Use Gradle' 'Use Maven'
add_row "$build" 'rule: Gradle builds the project.'
expect_refused "old rule against a new answer" 1 "$build: $needs" "$TREE" "$TASK"

# ---- A claim without a proof on a decide-and-report point
new_case
task_id="${TASK##*/}"
use_rows agent.md
printf -- '- question: card-Q1\n- label: Sort by name\n' >>"$TASK/execution/aspect-decisions.md"
run_record "$TREE" "$TASK"
expect_ok "unproven claim, decide-and-report"
block="$(entry_block "$TREE/docs/direction/$C.md" import-order)"
has_line "unproven claim" "$block" '- by: agent'
has_line "unproven claim" "$block" "- record: $C-$task_id-import-order"
t_assert_exit 0 test -f "$TREE/docs/direction/decisions/$C-$task_id-import-order.md"
t_assert_exit 1 test -e "$TREE/docs/direction/decisions/$C-card-Q1.md"

# ---- Secrets
planted="$(kit_secret)"
new_case
sed "s/^- why: .*/- why: The token is $planted/" "$fx/rows/agent.md" >"$TASK/execution/aspect-decisions.md"
expect_refused "secret in a row" 1 "a secret or a secret path" "$TREE" "$TASK"
unprinted "secret in a row" "$planted"
new_case
answered "$TASK" "$store" "Use SQLite. The token is $planted" 'Use SQLite' 'Use plain files'
expect_refused "secret in an answer" 1 "$store: the record text holds a secret" "$TREE" "$TASK"
unprinted "secret in an answer" "$planted"

# ---- Page shape
limited="$(t_tmpdir)"
mkdir "$limited/aspects"
lines="$(wc -l <"$fx/pages/$C.md" | tr -d '[:space:]')"
jq --argjson n "$lines" '(.aspects[] | select(.id == "code-style") | .page_size_limit) = $n' \
  "$root/plugins/harness/aspects/core.json" >"$limited/aspects/core.json"
new_case
use_rows agent.md
export HARNESS_DIRECTION_DATA_ROOT="$limited"
expect_refused "page above the size limit" 1 page-size "$TREE" "$TASK"
unset HARNESS_DIRECTION_DATA_ROOT

new_case
use_rows agent.md
page="$TREE/docs/direction/$C.md"
awk '{printf "%s\r\n", $0}' "$fx/pages/$C.md" >"$page"
run_record "$TREE" "$TASK"
expect_ok "CRLF page"
t_assert_exit 0 grep -qF '### import-order' "$page"
t_assert_eq "" "$(awk '!/\r$/' "$page")" "CRLF page: a line lost its CR"

new_case
use_rows agent.md
page="$TREE/docs/direction/$C.md"
run_record "$TREE" "$TASK"
expect_ok "LF page"
t_assert_exit 0 grep -qxF -- '### import-order' "$page"
sed '/^### formatting$/,$d' "$fx/pages/$C.md" >"$io/expected"
sed '/^### formatting$/,$d' "$page" >"$io/actual"
t_assert_exit 0 cmp "$io/expected" "$io/actual"

# ---- The pages directory
mkdir -p "$KIT_REPO/.tasks/ABC-003-add-tax/execution" "$KIT_REPO/.tasks/ABC-901-store"
printf -- '---\nid: ABC-003-add-tax\nproject: ABC-901-store\n---\n' >"$HARNESS_BOARD_DIR/cards/ABC-003-add-tax.md"
cp "$applicable/project/flow-config.json" "$KIT_REPO/.tasks/ABC-901-store/flow-config.json"
new_case
TASK="$KIT_REPO/.tasks/ABC-003-add-tax"
use_rows agent.md
mkdir -p "$TREE/design/pages"
cp -R "$fx/pages/." "$TREE/design/pages/"
default_before="$(snapshot "$TREE/docs")"
run_record "$TREE" "$TASK"
expect_ok "configured pages directory"
t_assert_exit 0 grep -qxF -- '### import-order' "$TREE/design/pages/$C.md"
t_assert_exit 0 test -f "$TREE/design/pages/decisions/$C-ABC-003-add-tax-import-order.md"
t_assert_eq "$default_before" "$(snapshot "$TREE/docs")" "configured pages directory: docs/direction changed"

# linked_case <label> <tree> <link target>
linked_case() {
  local before
  before="$(snapshot "$3")"
  expect_refused "$1" 2 "outside the tree" "$2" "$TASK"
  t_assert_eq "$before" "$(snapshot "$3")" "$1: the link target changed"
}
new_case
use_rows agent.md
outside="$(t_tmpdir)"
cp -R "$fx/pages/." "$outside/"
tree="$(t_tmpdir)"
mkdir "$tree/docs"
ln -s "$outside" "$tree/docs/direction"
linked_case "linked pages directory" "$tree" "$outside"

outside="$(t_tmpdir)"
cp -R "$fx/pages/decisions/." "$outside/"
tree="$(t_tmpdir)"
mkdir -p "$tree/docs/direction"
cp "$fx/pages/$S.md" "$fx/pages/$C.md" "$tree/docs/direction/"
ln -s "$outside" "$tree/docs/direction/decisions"
linked_case "linked decisions directory" "$tree" "$outside"

# ---- Missing input and usage
new_case
expect_unchanged "no row file and no archive" "$TREE" "$TASK"

new_case
use_rows agent.md
# record_from <dir> <arguments...>: the call starts in that directory, so a default tree would show in its snapshot.
# shellcheck disable=SC2329 # invoked through capture
record_from() {
  local dir="$1"
  shift
  (cd "$dir" && "$BASH" "$entry" record "$@")
}
# usage_case <label> <needle> <arguments...>
usage_case() {
  local label="$1" needle="$2" before
  shift 2
  before="$(snapshot "$TREE")"
  capture record_from "$TREE" "$@"
  t_assert_eq 2 "$RC" "$label: exit"
  t_assert_eq "" "$OUT" "$label: stdout"
  t_assert_contains "$ERR" "$needle" "$label: stderr"
  t_assert_eq "$before" "$(snapshot "$TREE")" "$label: the tree changed"
}
usage_case "no --tree" "--tree is required" --task-dir "$TASK"
usage_case "no --task-dir" "--task-dir is required" --tree "$TREE"
usage_case "task directory does not exist" "not a directory" --tree "$TREE" \
  --task-dir "$KIT_REPO/.tasks/ABC-999-absent"
usage_case "extra operand" "unexpected operand" --tree "$TREE" --task-dir "$TASK" extra

# ---- The handoff template and the stubs
template="$root/plugins/harness/docs/templates/handoff.md"
for line in '## Aspect decisions' '### <aspect-id>#<entry-id>' '- what: <the choice>' '- why: <reason>' \
  '- option: <label> - <source>' '- where: <files>' '- rule: <rule text>' '- field: <census field>' \
  '- value: <one line of JSON>' '- question: <question id>' '- label: <option label>' '- owner-only: yes'; do
  t_assert_exit 0 grep -qxF -- "$line" "$template"
done

t_assert_eq 0 "$(wc -c <"$KIT_CALLS" | tr -d '[:space:]')" "no stub was called"

t_summary
