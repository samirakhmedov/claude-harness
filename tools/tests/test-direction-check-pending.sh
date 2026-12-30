#!/usr/bin/env bash
# Test of `harness-direction check --pending` and of the findings record: which rows cover a finding, the proof of an
# owner answer (written by harness-inbox), the row findings, the record file, refusals and the size of the check program.
# Acceptance ids of the card: R-1 (usage and row file), R-2 (decide-and-report), R-3 (owner answer), R-4 (answers that
# prove nothing), R-5 (unproved row), R-6 (record), R-7 (failed append), R-8 (without --pending), R-9 (this file passes
# under tools/tests/run.sh). Runs offline with no model or network call and writes only in scratch.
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
export HARNESS_FAKE_NOW=1700000000
entry="$root/plugins/harness/bin/harness-direction"
I="$root/plugins/harness/bin/harness-inbox"
core="$root/plugins/harness/aspects/core.json"
fx="$here/fixtures/direction/check-pending"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
page=docs/direction/architecture-and-stack.md
data_page=docs/direction/data.md

# ---- Baseline: the fixture tree, the filled architecture page and the page of an area with no script, on main
# fill_page: the shipped page template on stdout with every placeholder replaced by its fixture value, literally.
fill_page() {
  jq -j '.aspects[] | select(.id == "architecture-and-stack") | .page_template' "$core" |
    jq -j -R -s --slurpfile values "$fx/values.json" \
      'reduce ($values[0] | to_entries[]) as $e
         (.; split("<" + $e.key + ">") | join($e.value | if type == "string" then . else tojson end))'
}

base="$KIT_REPO"
cp -R "$here/fixtures/direction/check-structure/tree/." "$base/"
mkdir -p "$base/docs/direction"
fill_page >"$w/filled"
awk '$0 == "approval: draft" { $0 = "approval: approved" } { print }' "$w/filled" >"$base/$page"
cp "$fx/pages/data.md" "$base/$data_page"
git -C "$base" add package.json packages docs
git -C "$base" commit -q -m baseline
t_assert_contains "$(cat "$base/$page")" "approval: approved" "baseline: the page is approved"

# ---- Helpers
# new_case: sets c to a fresh copy of the baseline repository, task to a new task directory in it and record to the
# findings record of that task.
n=100
new_case() {
  n=$((n + 1))
  c="$(t_tmpdir)"
  c="$(cd "$c" && pwd -P)"
  cp -Rp "$base/." "$c/"
  task="$c/.tasks/ABC-$n-case"
  record="$task/execution/direction-findings.jsonl"
  mkdir -p "$task/execution"
}

# put <path> <content>: writes a file of the case and adds it to the index.
put() {
  case "$1" in */*) mkdir -p "$c/${1%/*}" ;; esac
  printf '%s\n' "$2" >"$c/$1"
  git -C "$c" add -- "$1"
}

# web_deps <members of the dependencies object>
web_deps() { put packages/web/package.json "{\"name\": \"web\", \"dependencies\": {$1}}"; }
plant_right_pad() { web_deps '"left-pad": "1.3.0", "right-pad": "1.0.0"'; }
plant_import() {
  put packages/util/helper.js 'module.exports = 1;'
  put packages/web/uses.js "require('../util/helper.js');"
}

# page_edit <path> <awk program>: rewrites a page of the case and adds it to the index. The program ends non-zero when
# its line is not found, which ends the test, so that no case runs on an unchanged page.
page_edit() {
  awk "$2" "$c/$1" >"$w/page"
  cat "$w/page" >"$c/$1"
  git -C "$c" add -- "$1"
}

# dar: the level of the architecture page becomes decide-and-report.
dar() {
  # shellcheck disable=SC2016 # an awk program, not a shell expansion
  page_edit "$page" '$0 == "level: ask" { $0 = "level: decide-and-report"; hit = 1 } { print } END { exit !hit }'
}

# use_rows <fixture name> [sed argument...]: the row file of the task is the fixture, changed by the sed arguments.
use_rows() {
  local name="$1"
  shift
  sed -e '' "$@" "$fx/rows/$name" >"$task/execution/aspect-decisions.md"
}

# claim <fixture name> <label>: the claimed row file that names the question QID and the label.
claim() {
  local name="$1" label="$2"
  shift 2
  use_rows "$name" -e "s/@QID@/$QID/" -e "s/@LABEL@/$label/" "$@"
}

# answered <dir> <id prefix> <point> <reply> <label>...: files the question with harness-inbox, answers it, applies the
# answer to the archive of the directory and sets QID.
answered() {
  local dir="$1" prefix="$2" point="$3" reply="$4" label
  local -a options=()
  shift 4
  for label in "$@"; do
    options[${#options[@]}]=--option
    case "$label" in
      *'|'*) options[${#options[@]}]="$label" ;;
      *) options[${#options[@]}]="$label|||" ;;
    esac
  done
  QID="$("$I" ask --task-dir "$dir" --id-prefix "$prefix" \
    --text "$point: which one? Begin the answer with one option label." ${options[@]+"${options[@]}"})"
  printf '## %s\n%s\n' "$QID" "$reply" >"$dir/inbox/answers.md"
  "$I" apply --task-dir "$dir" --locks-dir "$w/locks" --board-dir "$HARNESS_BOARD_DIR" >/dev/null
  # A blocking case must not pass only because nothing was archived.
  t_assert_contains "$(cat "$dir/inbox/archive.md")" "$reply" "${dir##*/} $point: the answer is archived"
}

# run_check <args...>: sets RC, OUT, ERR (without the cache noise of git) and FOUND, the finding lines of OUT.
run_check() {
  RC=0
  "$BASH" "$entry" check "$@" </dev/null >"$w/out" 2>"$w/err" || RC=$?
  OUT="$(cat "$w/out")"
  ERR="$(grep -v '^git: error: couldn.t create cache file ' "$w/err" || true)"
  FOUND="$(grep -E '^(blocked|pending) ' "$w/out" || true)"
}
pend() { run_check --tree "$c" --task-dir "$task" --pending; }
plain() { run_check --tree "$c" --task-dir "$task"; }

# run_record <label>: record writes the rows of the task to the pages of the case and succeeds.
run_record() {
  local rc=0
  "$BASH" "$entry" record --tree "$c" --task-dir "$task" </dev/null >"$w/out" 2>"$w/err" || rc=$?
  t_assert_eq 0 "$rc" "$1: record exit (stderr: $(cat "$w/err"))"
}

# expect <label> <exit code> <finding lines, empty for none>
expect() {
  t_assert_eq "$2" "$RC" "$1: exit (stderr: $ERR)"
  t_assert_eq "$3" "$FOUND" "$1: finding lines"
}

# recorded: one "result id question" line per line of the findings record, "-" for no question.
recorded() { jq -r '[.result, .id, (.question // "-")] | join(" ")' "$record"; }

# record_state: whether the task has a findings record.
record_state() {
  if [ -e "$record" ]; then echo present; else echo absent; fi
}

X=architecture-and-stack
A="aspect=$X level=ask:"
R="aspect=$X level=decide-and-report:"
DEP="new direct dependency: right-pad (packages/web/package.json)"
ROW="execution/aspect-decisions.md: needs an owner answer and has none"
IMPORT="packages/web/uses.js:1: layer web may not import layer util: ../util/helper.js"
blocked_ask="blocked $X#dependencies $A $DEP"
pending_ask="pending $X#dependencies $A $DEP"
both_ask="$blocked_ask"$'\n'"blocked $X#dependencies $A $ROW"
blocked_dar="blocked $X#dependencies $R $DEP"
pending_dar="pending $X#dependencies $R $DEP"
data_row="blocked data#retention aspect=data level=ask: $ROW"

# ---- The unchanged baseline has no finding, so every finding below comes from its plant
new_case
pend
expect "baseline" 0 ""
t_assert_eq absent "$(record_state)" "baseline: the findings record"

# ---- decide-and-report: blocked without a row, pending with one, blocked without --pending
new_case
dar
plant_right_pad
pend
expect "case 1" 1 "$blocked_dar"
t_assert_eq "blocked $X#dependencies -" "$(recorded)" "case 1: record"

use_rows dependencies.md
pend
expect "case 2" 0 "$pending_dar"
t_assert_eq "blocked $X#dependencies -"$'\n'"pending $X#dependencies -" "$(recorded)" "case 2: record"
t_assert_eq false "$(tail -n 1 "$record" | jq 'has("question")')" "case 2: the pending line has no question key"

plain
expect "case 3" 1 "$blocked_dar"

# ---- ask: a worker row covers nothing, an archived owner answer does
new_case
plant_right_pad
use_rows dependencies.md
pend
expect "case 4" 1 "$both_ask"
t_assert_eq "blocked $X#dependencies -"$'\n'"blocked $X#dependencies -" "$(recorded)" "case 4: record"

new_case
plant_right_pad
answered "$task" card "$X#dependencies" 'Allow right-pad.' 'Allow' \
  'Allow right-pad||||value: dependencies ["left-pad","right-pad"]'
claim dependencies-claimed.md 'Allow right-pad'
pend
expect "case 5" 0 "$pending_ask"
t_assert_eq "pending $X#dependencies $QID" "$(recorded)" "case 5: record"

plain
expect "case 6" 1 "$blocked_ask"

run_record "case 7"
t_assert_contains "$(cat "$c/$page")" '"right-pad"' "case 7: record wrote the value to the page"
plain
expect "case 7 without --pending" 0 ""
pend
expect "case 7 with --pending" 0 ""

# ---- Claimed answers that prove nothing
new_case
plant_right_pad
QID=card-Q1
claim dependencies-claimed.md 'Allow right-pad'
pend
expect "case 8, no archive block" 1 "$both_ask"

new_case
plant_right_pad
answered "$task" card "$X#runtime" 'Allow right-pad.' 'Allow' 'Allow right-pad'
claim dependencies-claimed.md 'Allow right-pad'
pend
expect "case 9, a question for another entry" 1 "$both_ask"

new_case
plant_right_pad
answered "$task" card "$X#dependencies" 'Reject.' 'Allow right-pad' 'Reject'
claim dependencies-claimed.md 'Allow right-pad'
pend
expect "case 10, another label" 1 "$both_ask"

new_case
plant_right_pad
answered "$task" card "$X#dependencies" 'Allow right-pad.' 'Allow' 'Allow right-pad'
claim dependencies-claimed.md 'Allow'
pend
expect "case 11, a longer label starts with the claimed one" 1 "$both_ask"

# ---- An area with no script
new_case
use_rows retention.md
pend
expect "case 12" 1 "$data_row"

new_case
answered "$task" card data#retention 'Keep one year.' 'Keep one year' 'Keep forever'
claim retention-claimed.md 'Keep one year'
pend
expect "case 13" 0 ""
t_assert_eq absent "$(record_state)" "case 13: the findings record"

new_case
use_rows retention.md -e 's/^### data#retention$/### data#data-model/' -e 's/^- rule: .*/- rule: One record per item./'
pend
expect "case 14, the page holds the value" 0 ""

# ---- Choices that stay with the owner in a decide-and-report aspect
new_case
dar
plant_right_pad
use_rows dependencies.md
printf -- '- owner-only: yes\n' >>"$task/execution/aspect-decisions.md"
pend
expect "case 15, owner-only" 1 "$blocked_dar"$'\n'"blocked $X#dependencies $R $ROW"

new_case
dar
plant_right_pad
use_rows dependencies.md -e 's/#dependencies$/#statement/'
pend
expect "case 16, a direction statement" 1 "$blocked_dar"$'\n'"blocked $X#statement $R $ROW"

new_case
dar
plant_right_pad
use_rows dependencies.md -e 's/#dependencies$/#padding/' -e 's/^- value: .*/- value: ["right-pad"]/'
pend
expect "case 17, a new entry id" 0 "$pending_dar"

new_case
dar
plant_right_pad
QID=card-Q1
claim dependencies-claimed.md 'Allow right-pad'
pend
expect "case 18, a claim with no archive" 0 "$pending_dar"
t_assert_eq "pending $X#dependencies -" "$(recorded)" "case 18: record"

# ---- What a row covers
new_case
dar
web_deps '"left-pad": "1.3.0", "right-pad": "1.0.0", "pad-end": "1.0.0"'
use_rows dependencies.md
pend
expect "case 19, one of two new members" 1 \
  "blocked $X#dependencies $R new direct dependency: pad-end (packages/web/package.json)"$'\n'"$pending_dar"

new_case
dar
# shellcheck disable=SC2016 # an awk program, not a shell expansion
page_edit "$page" '/^### / { at = $0 }
  at == "### dependencies" && $0 == "- state: inferred" { $0 = "- state: fact"; hit = 1 }
  { print }
  END { exit !hit }'
plant_right_pad
use_rows dependencies.md
pend
expect "case 20, a recorded fact" 0 \
  "$pending_dar"$'\n'"pending $X#dependencies $R recorded fact differs: dependencies not on the page: right-pad"

new_case
plant_import
pend
expect "case 21, an import" 1 "blocked $X#layers $A $IMPORT"

new_case
plant_import
dar
use_rows layers.md
pend
expect "case 22, a layers row" 0 "pending $X#layers $R $IMPORT"

# ---- The archive of the project
# project_case: a new case whose task is a card of a project that holds the owner answer for data#retention.
project_case() {
  new_case
  mkdir -p "$HARNESS_BOARD_DIR/cards" "$c/.tasks/ABC-900-shop"
  printf -- '---\nid: %s\nproject: ABC-900-shop\n---\n' "${task##*/}" >"$HARNESS_BOARD_DIR/cards/${task##*/}.md"
  answered "$c/.tasks/ABC-900-shop" ABC-900-shop data#retention 'Keep one year.' 'Keep one year' 'Keep forever'
  claim retention-claimed.md 'Keep one year'
}

project_case
pend
expect "case 23, a project answer" 0 ""

run_record "case 24"
t_assert_contains "$(cat "$c/$data_page")" "- rule: Keep one year" "case 24: record wrote the answer to the page"
pend
expect "case 24, the answer is written" 0 ""

project_case
# shellcheck disable=SC2016 # an awk program, not a shell expansion
page_edit "$data_page" '/^### / { at = $0 }
  at == "### retention" && $0 == "- state: open" { print "- state: decided"; $0 = "- rule: Keep forever."; hit = 1 }
  { print }
  END { exit !hit }'
pend
expect "case 25, the point is no longer open" 1 "$data_row"

# ---- The findings record
new_case
plant_right_pad
plain
expect "case 26, the failing run" 1 "$blocked_ask"
cp "$record" "$w/record"
web_deps '"left-pad": "1.3.0"'
plain
expect "case 26, the clean run" 0 ""
same=no
if cmp -s "$record" "$w/record"; then same=yes; fi
t_assert_eq yes "$same" "case 26: the clean run leaves the record as it was"
found=no
if jq -e --arg task "${task##*/}" --arg id "$X#dependencies" \
  '.date == "2023-11-14" and .task == $task and .id == $id and .result == "blocked"' "$record" >/dev/null; then
  found=yes
fi
t_assert_eq yes "$found" "case 26: the line holds date, task, id and blocked"
plant_right_pad
plain
t_assert_eq "$(cat "$w/record")" "$(head -n 1 "$record")" "case 26: the first line is unchanged"
t_assert_eq 2 "$(grep -c '' "$record")" "case 26: the second failing run appends one line"

# snapshot: every path of the case directory and the checksum of every file.
snapshot() {
  (cd "$c" && find . -print | LC_ALL=C sort && find . -type f -exec cksum {} + | LC_ALL=C sort)
}

new_case
plant_right_pad
mkdir -p "$w/project"
before="$(snapshot)"
run_check --tree "$c"
expect "case 27, no directory option" 1 "$blocked_ask"
run_check --tree "$c" --project-dir "$w/project"
expect "case 27, --project-dir" 1 "$blocked_ask"
t_assert_eq "$before" "$(snapshot)" "case 27: nothing is written"
t_assert_eq "" "$(find "$c" "$w/project" -name direction-findings.jsonl)" "case 27: no findings record"

new_case
plant_right_pad
mkdir -p "$record"
plain
expect "case 28, the record path is a directory" 2 "$blocked_ask"
t_assert_contains "$ERR" "cannot append to the findings record" "case 28: stderr"

# ---- Refusals and usage
new_case
run_check --tree "$c" --pending
expect "case 29" 2 ""
t_assert_contains "$ERR" "--pending needs --task-dir" "case 29: stderr"

new_case
plant_right_pad
printf '# Aspect decisions\n\n### not a point\n' >"$task/execution/aspect-decisions.md"
pend
expect "case 30, a malformed row file" 2 ""
t_assert_eq "" "$OUT" "case 30: stdout"
t_assert_eq absent "$(record_state)" "case 30: the findings record"

secret="$(kit_secret)"
new_case
use_rows retention.md
printf -- '- option: %s\n' "$secret" >>"$task/execution/aspect-decisions.md"
pend
expect "case 31, a secret in the row file" 1 ""
t_assert_eq "" "$OUT" "case 31: stdout"
t_assert_contains "$ERR" "a secret or a secret path" "case 31: stderr"
# The failure message must not echo the string.
printed=no
case "$OUT$ERR" in *"$secret"*) printed=yes ;; esac
t_assert_eq no "$printed" "case 31: the secret is printed"
t_assert_eq absent "$(record_state)" "case 31: the findings record"

new_case
plant_right_pad
pend
expect "case 32, no row file with --pending" 1 "$blocked_ask"
with_pending="$OUT"
plain
expect "case 32, no row file without --pending" 1 "$blocked_ask"
t_assert_eq "$with_pending" "$OUT" "case 32: both runs print the same"

# ---- Findings that a row moves or causes
new_case
dar
plant_right_pad
# shellcheck disable=SC2016 # an awk program, not a shell expansion
page_edit "$page" '$0 == "### dependencies" { skip = 1; cut = 1 }
  $0 == "### modules" { skip = 0 }
  skip { next }
  { print }
  $0 == "- source: brief.md:1" { print "- field: dependencies"; print "- value: [\"left-pad\"]"; added = 1 }
  END { exit !(cut && added) }'
use_rows dependencies.md -e 's/#dependencies$/#padding/' -e 's/^- value: .*/- value: ["right-pad"]/'
pend
expect "case 33, a direction statement holds the field" 1 "blocked $X#statement $R $DEP"$'\n'"blocked $X#padding $R $ROW"

new_case
dar
plant_right_pad
use_rows dependencies.md -e 's/^- value: .*/- value: ["right-pad"]/'
pend
expect "case 34, the row causes a finding" 1 \
  "$pending_dar"$'\n'"blocked $X#dependencies $R new direct dependency: left-pad (packages/web/package.json)"

new_case
plant_import
dar
narrow='[{"name":"web","paths":["packages/web/index.js"],"imports":[]},'
narrow+='{"name":"util","paths":["packages/util/**"],"imports":[]}]'
answered "$task" card "$X#layers" 'Narrow the layer.' "Narrow the layer||||value: layers $narrow" 'Keep the layer'
use_rows layers.md -e "s|^- value: .*|- value: $narrow|"
{
  printf -- '- question: %s\n- label: Narrow the layer\n\n' "$QID"
  sed -e '1,2d' -e 's/#layers$/#more-layers/' \
    -e 's|^- value: .*|- value: [{"name":"web","paths":["packages/web/**"],"imports":[]}]|' "$fx/rows/layers.md"
} >>"$task/execution/aspect-decisions.md"
pend
expect "case 35, the finding returns with all rows applied" 1 "blocked $X#layers $R $IMPORT"

# ---- A row whose record a newer task replaced is not pending
new_case
dar
plant_right_pad
use_rows dependencies.md
run_record "replaced record, first task"
first="$task"
task="$c/.tasks/ABC-900-other"
mkdir -p "$task/execution"
use_rows dependencies.md -e 's/^- value: .*/- value: ["left-pad"]/'
run_record "replaced record, second task"
task="$first"
pend
expect "replaced record, build" 1 "$blocked_dar"
run_record "replaced record, rerun"
plain
expect "replaced record, close" 1 "$blocked_dar"

# ---- An owner answer without a row gives the same lines at build and at close
new_case
# shellcheck disable=SC2016 # an awk program, not a shell expansion
page_edit "$page" '/^### / { at = $0 }
  at == "### modules" && /^- state:/ { $0 = "- state: open"; hit = 1 }
  { print }
  END { exit !hit }'
put packages/api/package.json '{"name": "api"}'
answered "$task" card "$X#modules" 'Keep the modules.' 'Keep the modules||||value: modules ["web"]' 'Add a module'
pend
t_assert_eq 1 "$RC" "rowless answer, build: exit (stderr: $ERR)"
t_assert_contains "$FOUND" "new module: api" "rowless answer, build: the finding"
built="$FOUND"
run_record "rowless answer"
plain
expect "rowless answer, close" 1 "$built"

# ---- An owner answer covers a point only with the value that the chosen option states
UNNAMED="$ROW: the chosen option names no value"
OTHER="$ROW: the row states another value than the chosen option"
HELD="$ROW: the page holds another value than the chosen option"
needs="needs an owner answer and has none"

# record_refused <label> <needle>: record exits 1, names the needle on stderr and leaves every file as it was.
record_refused() {
  local rc=0 before
  before="$(snapshot)"
  "$BASH" "$entry" record --tree "$c" --task-dir "$task" </dev/null >"$w/out" 2>"$w/err" || rc=$?
  t_assert_eq 1 "$rc" "$1: record exit (stderr: $(cat "$w/err"))"
  t_assert_contains "$(cat "$w/err")" "$2" "$1: record stderr"
  t_assert_eq "$before" "$(snapshot)" "$1: record changed a file"
}

other=('Allow right-pad||||value: dependencies ["left-pad","right-pad"]' 'Reject||||value: dependencies ["left-pad"]')

new_case
plant_right_pad
answered "$task" card "$X#dependencies" 'Reject.' "${other[@]}"
claim dependencies-claimed.md Reject
pend
expect "tie other value, build" 1 "$blocked_ask"$'\n'"blocked $X#dependencies $A $OTHER"
plain
expect "tie other value, close" 1 "$blocked_ask"$'\n'"blocked $X#dependencies $A $OTHER"
record_refused "tie other value" \
  "$X#dependencies: $needs: the row states another value than the chosen option"

new_case
answered "$task" card "$X#dependencies" 'Reject.' "${other[@]}"
claim dependencies-claimed.md Reject -e 's/^- value: .*/- value: ["left-pad"]/'
pend
expect "tie chosen value, build" 0 ""
run_record "tie chosen value"
plain
expect "tie chosen value, close" 0 ""

new_case
plant_right_pad
answered "$task" card "$X#dependencies" 'Allow right-pad.' 'Allow' 'Allow right-pad'
claim dependencies-claimed.md 'Allow right-pad'
pend
expect "tie old archive, build" 1 "$blocked_ask"$'\n'"blocked $X#dependencies $A $UNNAMED"
plain
expect "tie old archive, close" 1 "$blocked_ask"$'\n'"blocked $X#dependencies $A $UNNAMED"
record_refused "tie old archive" "names no value"

new_case
dar
plant_right_pad
answered "$task" card "$X#dependencies" 'Reject.' "${other[@]}"
claim dependencies-claimed.md Reject
pend
expect "tie dar other value, build" 1 "$blocked_dar"$'\n'"blocked $X#dependencies $R $OTHER"
record_refused "tie dar other value" \
  "$X#dependencies: $needs: the row states another value than the chosen option"

new_case
plant_right_pad
answered "$task" card "$X#dependencies" 'Allow right-pad.' 'Allow right-pad||||value: dependencies {"name": "right-pad"}'
claim dependencies-claimed.md 'Allow right-pad'
pend
expect "tie malformed value, build" 1 "$blocked_ask"$'\n'"blocked $X#dependencies $A $UNNAMED"

# padding_entry <state> [awk statements]: adds the entry padding, whose value of dependencies is right-pad.
padding_entry() {
  # shellcheck disable=SC2016 # an awk program, not a shell expansion
  page_edit "$page" '$0 == "### modules" { print "### padding"; print "- state: '"$1"'"; '"${2:-}"' print "- field: dependencies"; print "- value: [\"right-pad\"]"; print ""; hit = 1 } { print } END { exit !hit }'
}
kept=('Allow right-pad||||value: dependencies ["right-pad"]' 'Reject||||value: dependencies []')
nofield=(-e 's/#dependencies$/#padding/' -e 's/^- field: .*/- rule: Allow right-pad./' -e '/^- value: /d')
kept_needle="$X#padding: $needs: the page holds another value than the chosen option"

new_case
plant_right_pad
padding_entry open
answered "$task" card "$X#padding" 'Reject.' "${kept[@]}"
claim dependencies-claimed.md Reject "${nofield[@]}"
pend
expect "tie kept value row, build" 1 "$blocked_ask"$'\n'"blocked $X#padding $A $HELD"
plain
expect "tie kept value row, close" 1 "$blocked_ask"$'\n'"blocked $X#padding $A $HELD"
record_refused "tie kept value row" "$kept_needle"

new_case
plant_right_pad
padding_entry open
answered "$task" card "$X#padding" 'Reject.' "${kept[@]}"
pend
expect "tie kept value no row, build" 1 "$blocked_ask"$'\n'"blocked $X#padding $A $HELD"
plain
expect "tie kept value no row, close" 1 "$blocked_ask"$'\n'"blocked $X#padding $A $HELD"
record_refused "tie kept value no row" "$kept_needle"

# agent_padding: a decide-and-report page whose entry padding an agent decided.
agent_padding() {
  dar
  plant_right_pad
  padding_entry decided 'print "- rule: Pad."; print "- by: agent"; print "- record: architecture-and-stack-ABC-1-x-padding";'
}

new_case
agent_padding
answered "$task" card "$X#padding" 'Reject.' "${kept[@]}"
claim dependencies-claimed.md Reject "${nofield[@]}"
pend
expect "tie kept value agent entry, build" 1 "blocked $X#padding $R $HELD"
plain
expect "tie kept value agent entry, close" 1 "blocked $X#padding $R $HELD"
record_refused "tie kept value agent entry" "$kept_needle"

new_case
agent_padding
answered "$task" card "$X#padding" 'Reject.' "${kept[@]}"
claim dependencies-claimed.md Reject -e 's/#dependencies$/#padding/' -e 's/^- value: .*/- value: []/'
run_record "tie kept value control"
block="$(awk '$0 == "### padding" { on = 1; print; next } on && /^##/ { exit } on { print }' "$c/$page")"
t_assert_contains "$block" "- value: []" "tie kept value control: the value of padding"
plain
expect "tie kept value control, close" 1 "$blocked_dar"

new_case
plant_right_pad
padding_entry open
answered "$task" card "$X#padding" 'Reject.' 'Allow right-pad' 'Reject'
pend
expect "tie kept value old archive, build" 1 "$blocked_ask"$'\n'"blocked $X#padding $A $UNNAMED"
plain
expect "tie kept value old archive, close" 1 "$blocked_ask"$'\n'"blocked $X#padding $A $UNNAMED"
record_refused "tie kept value old archive" "names no value"

# ---- An unproven row does not widen a list whose value the owner decided
new_case
dar
# shellcheck disable=SC2016 # an awk program, not a shell expansion
page_edit "$page" '/^### / { at = $0 }
  at == "### dependencies" && /^- state:/ { $0 = "- state: decided"; hit = 1 }
  { print }
  END { exit !hit }'
plant_right_pad
use_rows dependencies.md -e 's/#dependencies$/#padding/' -e 's/^- value: .*/- value: ["right-pad"]/'
pend
expect "owner list entry, build" 1 "$blocked_dar"$'\n'"blocked $X#padding $R $ROW"
plain
expect "owner list entry, close" 1 "$blocked_dar"
record_refused "owner list entry" "$X#padding: $needs"

new_case
dar
plant_right_pad
answered "$task" card "$X#dependencies" 'Reject.' "${other[@]}"
claim dependencies-claimed.md Reject -e 's/^- value: .*/- value: ["left-pad"]/'
{
  printf '\n'
  sed -e '1,2d' -e 's/#dependencies$/#padding/' -e 's/^- value: .*/- value: ["right-pad"]/' "$fx/rows/dependencies.md"
} >>"$task/execution/aspect-decisions.md"
pend
expect "owner list proven, build" 1 "$blocked_dar"$'\n'"blocked $X#padding $R $ROW"
record_refused "owner list proven" "$X#padding: $needs"

new_case
dar
plant_import
# shellcheck disable=SC2016 # an awk program, not a shell expansion
page_edit "$page" '/^### / { at = $0 }
  at == "### layers" && /^- state:/ { $0 = "- state: decided"; hit = 1 }
  { print }
  END { exit !hit }'
use_rows layers.md -e 's/#layers$/#more-layers/' \
  -e 's|^- value: .*|- value: [{"name":"web","paths":["packages/web/**","packages/util/**"],"imports":[]}]|'
pend
expect "owner list layers, build" 1 "blocked $X#layers $R $IMPORT"$'\n'"blocked $X#more-layers $R $ROW"
record_refused "owner list layers" "$X#more-layers: $needs"

# ---- The check program is one argument of python3, which Linux limits to 131072 bytes
mkdir -p "$w/bin"
cat >"$w/bin/python3" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
previous=""
for a in "$@"; do
  if [ "$previous" = -c ]; then printf '%s' "$a" | wc -c >>"$ARG_SIZES"; fi
  previous="$a"
done
exec "$REAL_PYTHON" "$@"
EOF
chmod +x "$w/bin/python3"
REAL_PYTHON="$(command -v python3)"
ARG_SIZES="$w/sizes"
export REAL_PYTHON ARG_SIZES
: >"$ARG_SIZES"
new_case
dar
plant_right_pad
use_rows dependencies.md
old_path="$PATH"
PATH="$w/bin:$PATH"
pend
PATH="$old_path"
expect "argument size: the measured run" 0 "$pending_dar"
largest="$(sort -n "$ARG_SIZES" | tail -n 1 | tr -d ' ')"
size=unmeasured
if [ "${largest:-0}" -gt 90000 ]; then size=measured; fi
t_assert_eq measured "$size" "argument size: the check program was measured (${largest:-0} bytes)"
size=over
if [ "${largest:-0}" -lt 131072 ]; then size=under; fi
t_assert_eq under "$size" "argument size: below the Linux limit (${largest:-0} bytes)"

# ---- No model and no network call
for name in claude curl wget; do
  t_assert_eq "$KIT_DIR/stubs/$name" "$(command -v "$name" || true)" "$name resolves to the kit stub"
done
t_assert_eq "" "$(cat "$KIT_CALLS")" "KIT_CALLS is empty"

t_summary
