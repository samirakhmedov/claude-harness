#!/usr/bin/env bash
# Test of the proof rule of an owner answer in lib/direction-context.sh: the blocks that prove a point and those
# that do not, the longest label and its boundary, task before project, the last block of one archive, the open
# state a project block needs, refused input, no side effect, and the module entry: context prints nothing for a
# tree without pages and cite-check refuses a file without a Files touched section. Every archive is written by
# harness-inbox. Runs offline and writes only in scratch.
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
export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-page.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-context.sh"

I="$root/plugins/harness/bin/harness-inbox"
io="$(t_tmpdir)"
work="$(t_tmpdir)"
A=architecture-and-stack
file="$A.md"
pages="$work/pages"
mkdir "$pages"
cp "$here/fixtures/direction/answer-proof/pages/$file" "$pages/$file"

point="$A#data-store"
Q="$point: which store?"
L='Use SQLite'
LONG='Use SQLite with WAL'
M='Use plain files'

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

# fresh: sets D to a new empty directory in the scratch root.
count=0
fresh() {
  count=$((count + 1))
  D="$work/d$count"
  mkdir "$D"
}

# ask <dir> <card|project> <question text> [<label>...]: sets QID.
ask() {
  local dir="$1" prefix="$2" text="$3" label
  local -a options=()
  shift 3
  for label in "$@"; do
    options[${#options[@]}]=--option
    options[${#options[@]}]="$label|||"
  done
  QID="$("$I" ask --task-dir "$dir" --id-prefix "$prefix" --text "$text" ${options[@]+"${options[@]}"})"
}

# answer <dir> <text>: the owner answer of QID, which apply_inbox or archive_inbox then moves to the archive.
answer() { printf '## %s\n%s\n' "$QID" "$2" >"$1/inbox/answers.md"; }

apply_inbox() { "$I" apply --task-dir "$1" --locks-dir "$work/locks" --board-dir "$HARNESS_BOARD_DIR" >/dev/null; }

archive_inbox() { "$I" archive --task-dir "$1" --locks-dir "$work/locks" >/dev/null; }

# block <card|project> <question text> <answer> [<label>...]: a new directory D whose archive holds this one block.
block() {
  local prefix="$1" text="$2" reply="$3"
  shift 3
  fresh
  ask "$D" "$prefix" "$text" "$@"
  answer "$D" "$reply"
  apply_inbox "$D"
}

proof() { capture direction_context_proof "$@"; }

# proved <case> <label> <question id> <direction_context_proof arguments...>
proved() {
  local what="$1" label="$2" qid="$3"
  shift 3
  proof "$@"
  t_assert_eq 0 "$RC" "$what: exit"
  t_assert_eq "" "$ERR" "$what: stderr"
  t_assert_eq "$label|$qid" "$(jq -r '.label + "|" + .question' "$io/out")" "$what: label and question id"
}

# unproved <case> <direction_context_proof arguments...>
unproved() {
  local what="$1"
  shift
  proof "$@"
  t_assert_eq 1 "$RC" "$what: exit"
  t_assert_eq "" "$OUT" "$what: stdout"
  t_assert_eq "" "$ERR" "$what: stderr"
}

# refused <case> <direction_context_proof arguments...>
refused() {
  local what="$1" prefixed=no
  shift
  proof "$@"
  t_assert_eq 2 "$RC" "$what: exit"
  t_assert_eq "" "$OUT" "$what: stdout"
  t_assert_eq 1 "$(grep -c '' "$io/err")" "$what: stderr lines"
  case "$ERR" in 'harness-direction: context: '*) prefixed=yes ;; esac
  t_assert_eq yes "$prefixed" "$what: stderr prefix"
  t_assert_not_contains "$OUT$ERR" PASS "$what: no PASS"
}

capture direction_page_parse "$pages/$file"
t_assert_eq 0 "$RC" "fixture page: exit"
t_assert_eq "" "$ERR" "fixture page: stderr"

# Proof.
block card "$Q" "$L" "$L" "$M"
eq="$D"
proved "answer equals the label" "$L" card-Q1 "$eq" "" "$pages" "$point"
t_assert_eq '{"label":"Use SQLite","question":"card-Q1"}' "$(jq -cS . "$io/out")" "the JSON object"
t_assert_eq 1 "$(grep -c '' "$io/out")" "one JSON line"

for reply in "$L. It is small." "$L, for now." "$L"$'\n'"and back it up."; do
  block card "$Q" "$reply" "$L" "$M"
  proved "label then more text [$reply]" "$L" card-Q1 "$D" "" "$pages" "$point"
done

fresh
ask "$D" card "$Q" "$L" "$M"
answer "$D" "$L"
archive_inbox "$D"
proved "block written by archive" "$L" card-Q1 "$D" "" "$pages" "$point"

accented='Use a café index'
block card "$Q" "$accented" "$accented" "$M"
proved "non-ASCII label" "$accented" card-Q1 "$D" "" "$pages" "$point"
proved "non-ASCII claim" "$accented" card-Q1 "$D" "" "$pages" "$point" "$accented"
unproved "claim in another letter case" "$D" "" "$pages" "$point" 'use a café index'

# No block.
fresh
unproved "no inbox directory" "$D" "" "$pages" "$point"

fresh
ask "$D" card "$Q" "$L"
answer "$D" "$L"
unproved "answered but not applied" "$D" "" "$pages" "$point"
apply_inbox "$D"
proved "the same answer once applied" "$L" card-Q1 "$D" "" "$pages" "$point"

fresh
ask "$D" card "$Q" "$L"
mkdir "$D/research"
printf -- '- %s (2023-11-14): %s\n' "$QID" "$L" >"$D/research/answers.md"
unproved "a row only in research/answers.md" "$D" "" "$pages" "$point" "$L"
answer "$D" "$L"
apply_inbox "$D"
proved "the same row with an archive block" "$L" card-Q1 "$D" "" "$pages" "$point" "$L"

# Another id. The control of the first three is the proof of the same directory above.
unproved "another entry" "$eq" "" "$pages" "$A#queue"
unproved "another aspect" "$eq" "" "$pages" "testing#data-store"
unproved "asked data-store, queried data-store-backup" "$eq" "" "$pages" "$point-backup"

block card "$point-backup: which store?" "$L" "$L"
unproved "asked data-store-backup, queried data-store" "$D" "" "$pages" "$point"
proved "control: data-store-backup queried" "$L" card-Q1 "$D" "" "$pages" "$point-backup"

for text in "Which store for $point: any?" "$point which store?"; do
  block card "$text" "$L" "$L"
  unproved "question [$text]" "$D" "" "$pages" "$point"
done

# No label. The control is the first proof: the same question with an answer that is the label.
for reply in 'Something else.' "Take $L" 'use sqlite'; do
  block card "$Q" "$reply" "$L" "$M"
  unproved "answer [$reply]" "$D" "" "$pages" "$point"
done

block card "$Q" "$L"
unproved "question without options" "$D" "" "$pages" "$point"

# Boundary.
for next in x 3 é; do
  block card "$Q" "$L$next" "$L"
  unproved "label followed by [$next]" "$D" "" "$pages" "$point"
  block card "$Q" "$L $next" "$L"
  proved "control: a space before [$next]" "$L" card-Q1 "$D" "" "$pages" "$point"
done

# Nested labels.
block card "$Q" "$LONG. Later." "$L" "$LONG"
nested="$D"
proved "long answer, short option first" "$LONG" card-Q1 "$nested" "" "$pages" "$point"
unproved "claim of the short label" "$nested" "" "$pages" "$point" "$L"
proved "claim of the long label" "$LONG" card-Q1 "$nested" "" "$pages" "$point" "$LONG"
block card "$Q" "$LONG. Later." "$LONG" "$L"
proved "long answer, long option first" "$LONG" card-Q1 "$D" "" "$pages" "$point"
block card "$Q" "${LONG}x" "$L" "$LONG"
unproved "long label followed by a letter" "$D" "" "$pages" "$point"
unproved "no fallback to the short label" "$D" "" "$pages" "$point" "$L"
block card "$Q" "$LONG x" "$L" "$LONG"
proved "control: a space after the long label" "$LONG" card-Q1 "$D" "" "$pages" "$point"
block card "$Q" "$L, without a log." "$L" "$LONG"
proved "only the short label matches" "$L" card-Q1 "$D" "" "$pages" "$point"

# Precedence.
block card "$Q" "$M" "$L" "$M"
task="$D"
block project "$Q" "$L" "$L" "$M"
proj="$D"
proved "task block over project block" "$M" card-Q1 "$task" "$proj" "$pages" "$point"
proved "project block alone, point open" "$L" project-Q1 "" "$proj" "$pages" "$point"

block card "$Q" 'Something else.' "$L" "$M"
unproved "task block without a label over a project block with one" "$D" "$proj" "$pages" "$point"

fresh
proved "task directory without an archive" "$L" project-Q1 "$D" "$proj" "$pages" "$point"
block card "$A#queue: which queue?" "$L" "$L"
proved "task archive without a naming block" "$L" project-Q1 "$D" "$proj" "$pages" "$point"

# Last block: by position in the file, not by id.
fresh
last="$D"
ask "$last" card "$Q" "$L" "$M"
first_id="$QID"
ask "$last" card "$Q" "$L" "$M"
second_id="$QID"
QID="$second_id"
answer "$last" "$M"
apply_inbox "$last"
proved "the second question applied first" "$M" card-Q2 "$last" "" "$pages" "$point"
QID="$first_id"
answer "$last" "$L"
apply_inbox "$last"
order="$(grep -oE '^## card-Q[0-9]+' "$last/inbox/archive.md" | tr '\n' ' ')"
t_assert_eq '## card-Q2 ## card-Q1 ' "$order" "block order differs from id order"
proved "the later position wins" "$L" card-Q1 "$last" "" "$pages" "$point"

fresh
later="$D"
ask "$later" card "$Q" "$L" "$M"
first_id="$QID"
ask "$later" card "$Q" "$L" "$M"
second_id="$QID"
QID="$first_id"
answer "$later" "$L"
apply_inbox "$later"
proved "one block with a label" "$L" card-Q1 "$later" "" "$pages" "$point"
QID="$second_id"
answer "$later" 'Something else.'
apply_inbox "$later"
unproved "a later block without a label" "$later" "" "$pages" "$point"

# Project rule. The control page holds as open every entry that the fixture page does not.
open_pages="$work/open-pages"
mkdir "$open_pages"
{
  printf '%s\n' '---' "aspect: $A" 'level: ask' 'approval: approved' 'specialist: none' 'governs: []'
  printf '%s\n' 'drafted_by: fl-topic' '---' '# Architecture and stack' '' '## Decision points'
  for id in build-tool found-frameworks approved-libraries old-cache queue; do
    printf '\n### %s\n- state: open\n' "$id"
  done
} >"$open_pages/$file"
capture direction_page_parse "$open_pages/$file"
t_assert_eq 0 "$RC" "control page: exit"

# queue is not an entry of the fixture page.
for id in build-tool found-frameworks approved-libraries old-cache queue; do
  block project "$A#$id: which one?" "$L" "$L"
  unproved "project block, $id not held as open" "" "$D" "$pages" "$A#$id"
  proved "control: $id open" "$L" project-Q1 "" "$D" "$open_pages" "$A#$id"
done

fresh
unproved "page absent" "" "$proj" "$D" "$point"
unproved "pages directory absent" "" "$proj" "$work/no-pages" "$point"

twice="$work/twice-pages"
mkdir "$twice"
cp "$pages/$file" "$twice/$file"
printf '\n### data-store\n- state: decided\n' >>"$twice/$file"
unproved "one of two entries with the id is decided" "" "$proj" "$twice" "$point"

block card "$A#build-tool: which tool?" "$L" "$L"
built="$D"
proved "task block on a decided point" "$L" card-Q1 "$built" "" "$pages" "$A#build-tool"
unproved "one directory as task and project, decided point" "$built" "$built" "$pages" "$A#build-tool"
unproved "one directory in two spellings, decided point" "$built/." "$built" "$pages" "$A#build-tool"
proved "one directory as task and project, open point" "$L" card-Q1 "$eq" "$eq" "$pages" "$point"

# Refused input.
refused "both directories empty" "" "" "$pages" "$point"
refused "task directory does not exist" "$work/absent" "" "$pages" "$point"
refused "project directory does not exist" "$eq" "$work/absent" "$pages" "$point"
refused "a file as the task directory" "$pages/$file" "" "$pages" "$point"
refused "empty pages directory" "$eq" "" "" "$point"
for bad in "$A" "Architecture-and-stack#data-store" "$A#Data-store" "../$A#data-store" "$A#../data-store" \
  "$point#more"; do
  refused "point [$bad]" "$eq" "" "$pages" "$bad"
done
refused "three arguments" "$eq" "" "$pages"
refused "six arguments" "$eq" "" "$pages" "$point" "$L" extra

fresh
linked="$D"
mkdir "$linked/inbox"
ln -s "$eq/inbox/archive.md" "$linked/inbox/archive.md"
refused "archive is a symlink" "$linked" "" "$pages" "$point"

link_pages="$work/link-pages"
mkdir "$link_pages"
ln -s "$pages/$file" "$link_pages/$file"
refused "project block with a symlinked page" "" "$proj" "$link_pages" "$point"

headless="$work/headless-pages"
mkdir "$headless"
printf '# Architecture and stack\n\n## Decision points\n\n### data-store\n- state: open\n' >"$headless/$file"
refused "project block with a page without frontmatter" "" "$proj" "$headless" "$point"

# Side effects: proved, unproved and refused calls leave the scratch directories as they were.
snapshot() {
  find "$work" "$KIT_REPO" | LC_ALL=C sort
  find "$work" "$KIT_REPO" -type f -exec cksum {} + | LC_ALL=C sort
}
before="$(snapshot)"
proved "snapshot: task proof" "$L" card-Q1 "$eq" "" "$pages" "$point"
proved "snapshot: project proof" "$L" project-Q1 "" "$proj" "$pages" "$point"
unproved "snapshot: unproved" "$eq" "" "$pages" "$A#queue"
refused "snapshot: refused" "" "$proj" "$headless" "$point"
t_assert_eq "$before" "$(snapshot)" "the calls write nothing"

# Module entry. The scratch repository has no pages.
capture "$root/plugins/harness/bin/harness-direction" context --tree "$KIT_REPO" --project-dir "$proj" base.txt
t_assert_eq 0 "$RC" "entry context: exit"
t_assert_eq "" "$OUT" "entry context: stdout"
t_assert_eq "" "$ERR" "entry context: stderr"
capture "$root/plugins/harness/bin/harness-direction" cite-check --tree "$KIT_REPO" --project-dir "$proj" "$KIT_REPO/base.txt"
t_assert_eq 2 "$RC" "entry cite-check: exit"
t_assert_eq "" "$OUT" "entry cite-check: stdout"
t_assert_contains "$ERR" "harness-direction: context: no Files touched section" "entry cite-check: stderr"
t_assert_eq "$before" "$(snapshot)" "the module entry writes nothing"

t_summary
