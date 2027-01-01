#!/usr/bin/env bash
# Test of `harness-direction merge-page` through the entry point, on the merge-page fixtures and on edited copies of
# them: the unit rule, the equality exception, blank lines and line endings, refused versions, usage and missing
# input, and a real `git rebase` that calls it as merge driver. Runs offline and writes only in scratch.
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

fx="$here/fixtures/direction/merge-page"
base="$fx/base.md"
main_add="$fx/main-add.md"
card_add="$fx/card-add.md"
expected_add="$fx/expected-add.md"
entry="$root/plugins/harness/bin/harness-direction"
io="$(t_tmpdir)"
v="$(t_tmpdir)"

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

# copies <base> <main> <card>: fresh scratch copies in WORK, and the copy of main as it was in BEFORE. A fixture is
# never the file that the merge may replace.
copies() {
  WORK="$(t_tmpdir)"
  cp "$1" "$WORK/base.md"
  cp "$2" "$WORK/main.md"
  cp "$3" "$WORK/card.md"
  cp "$2" "$WORK/before.md"
  RESULT="$WORK/main.md"
  BEFORE="$WORK/before.md"
}

# merge <base> <main> <card>: merges scratch copies; sets RC, OUT, ERR and RESULT.
merge() {
  copies "$@"
  capture "$BASH" "$entry" merge-page "$WORK/base.md" "$WORK/main.md" "$WORK/card.md"
}

# merged <label> <expected file>
merged() {
  t_assert_eq 0 "$RC" "$1: exit"
  t_assert_eq "" "$OUT" "$1: stdout"
  t_assert_eq "" "$ERR" "$1: stderr"
  t_assert_exit 0 cmp "$2" "$RESULT"
}

# refused <label> <text>
refused() {
  t_assert_eq 1 "$RC" "$1: exit"
  t_assert_eq "" "$OUT" "$1: stdout"
  t_assert_contains "$ERR" "$2" "$1: stderr"
  t_assert_exit 0 cmp "$BEFORE" "$RESULT"
}

# headings <file>: its ## and ### lines in order.
headings() { grep '^##' "$1"; }

# Variant helpers: each writes <out> from <in> and fails when its edit changed nothing.
changed() {
  if cmp -s "$1" "$2"; then
    echo "test: an edit changed nothing: ${2##*/}" >&2
    return 1
  fi
}

# replace_line <in> <out> <line> <new line>
replace_line() {
  OLD="$3" NEW="$4" awk '$0 == ENVIRON["OLD"] { print ENVIRON["NEW"]; next } { print }' "$1" >"$2"
  changed "$1" "$2"
}

# drop_line <in> <out> <line>
drop_line() {
  OLD="$3" awk '$0 != ENVIRON["OLD"]' "$1" >"$2"
  changed "$1" "$2"
}

# insert_after <in> <out> <line> <new line>...
insert_after() {
  local new
  new="$(printf '%s\n' "${@:4}")"
  AFTER="$3" NEW="$new" awk '{ print } $0 == ENVIRON["AFTER"] { print ENVIRON["NEW"] }' "$1" >"$2"
  changed "$1" "$2"
}

# drop_block <in> <out> <heading line> <pattern of the next heading>: drops the heading and what stands below it.
drop_block() {
  HEAD="$3" STOP="$4" awk '
    $0 == ENVIRON["HEAD"] { skip = 1; next }
    skip && $0 ~ ENVIRON["STOP"] { skip = 0 }
    !skip' "$1" >"$2"
  changed "$1" "$2"
}

# cut_from <in> <out> <line>: drops the line and everything after it.
cut_from() {
  HEAD="$3" awk '$0 == ENVIRON["HEAD"] { exit } { print }' "$1" >"$2"
  changed "$1" "$2"
}

# append_lines <in> <out> <line>...
append_lines() {
  { cat "$1" && printf '%s\n' "${@:3}"; } >"$2"
  changed "$1" "$2"
}

# append_entry <in> <out> <id> <field line>...: an empty line and the entry.
append_entry() {
  append_lines "$1" "$2" "" "### $3" "${@:4}"
}

# to_crlf <in> <out>
to_crlf() {
  awk '{ printf "%s\r\n", $0 }' "$1" >"$2"
  changed "$1" "$2"
}

# no_final_newline <in> <out>
no_final_newline() {
  printf '%s' "$(cat "$1")" >"$2"
  changed "$1" "$2"
}

rule='- rule: Gradle builds the project.'
buck='- rule: Buck builds the project.'
bazel='- rule: Bazel builds the project.'
value='- value: ["Kotlin"]'
found_value='- value: ["Jetpack Compose"]'
sentence='The application stays one process.'
title='# Architecture and stack'
check='- check: none exists yet'
page_id=architecture-and-stack

# The base page with another build rule on each side.
replace_line "$base" "$v/buck.md" "$rule" "$buck"
replace_line "$base" "$v/bazel.md" "$rule" "$bazel"
: >"$v/empty.md"

# 1: both sides add an entry at one place
merge "$base" "$main_add" "$card_add"
merged "1: both add" "$expected_add"

# 2: both insert an open point at the end of ## Decision points
insert_after "$base" "$v/2-main.md" "$found_value" "" "### main-point" "- state: open"
insert_after "$base" "$v/2-card.md" "$found_value" "" "### card-point" "- state: open"
insert_after "$v/2-main.md" "$v/2-expected.md" "- state: open" "" "### card-point" "- state: open"
merge "$base" "$v/2-main.md" "$v/2-card.md"
merged "2: both add a point" "$v/2-expected.md"
t_assert_eq "## Direction
### one-process
## Decision points
### build-tool
### found-frameworks
### main-point
### card-point
## Rules
### layer-direction" "$(headings "$RESULT")" "2: order of the headings"

# 3: two rules for one entry
merge "$base" "$v/buck.md" "$v/bazel.md"
refused "3: two rules" "$page_id#build-tool"
t_assert_not_contains "$ERR" Buck "3: main's rule is not printed"
t_assert_not_contains "$ERR" Bazel "3: the card's rule is not printed"

# 4: equal choice, but the card removes by, which main does not
replace_line "$base" "$v/4-main.md" "- by: owner" "- by: agent"
drop_line "$base" "$v/4-card.md" "- by: owner"
merge "$base" "$v/4-main.md" "$v/4-card.md"
refused "4: the card removes by" "$page_id#build-tool"

# 5: the same list in another order
replace_line "$base" "$v/5-main.md" "$value" '- value: ["Kotlin", "Java"]'
replace_line "$base" "$v/5-card.md" "$value" '- value: ["Java", "Kotlin"]'
merge "$base" "$v/5-main.md" "$v/5-card.md"
merged "5: lists without order" "$v/5-main.md"

# 6: equal rule, different value
replace_line "$base" "$v/6-card.md" "$value" '- value: ["Kotlin", "Shell"]'
merge "$base" "$v/5-main.md" "$v/6-card.md"
refused "6: two values" "$page_id#build-tool"

# 7: equal rule, one side marks the entry superseded
replace_line "$base" "$v/7-card.md" "- by: owner" "- superseded: found-frameworks"
merge "$base" "$v/4-main.md" "$v/7-card.md"
refused "7: superseded mark" "$page_id#build-tool"

# 8: a fact entry, which has no rule, changed on both sides
replace_line "$base" "$v/8-main.md" "$found_value" '- value: ["Jetpack Compose", "Ktor"]'
replace_line "$base" "$v/8-card.md" "$found_value" '- value: ["Jetpack Compose", "Room"]'
merge "$base" "$v/8-main.md" "$v/8-card.md"
refused "8: two facts" "$page_id#found-frameworks"

# 9: a direction statement changed on both sides
replace_line "$base" "$v/9-main.md" "$sentence" "The application stays one process on the device."
replace_line "$base" "$v/9-card.md" "$sentence" "The application stays one process on the server."
merge "$base" "$v/9-main.md" "$v/9-card.md"
refused "9: two statements" "$page_id#one-process"

# 10: a frontmatter key changed by the card, the rule by main
replace_line "$base" "$v/10-card.md" "level: ask" "level: decide-and-report"
replace_line "$v/10-card.md" "$v/10-expected.md" "$rule" "$buck"
merge "$base" "$v/buck.md" "$v/10-card.md"
merged "10: the card's key and main's rule" "$v/10-expected.md"

# 11: a frontmatter key changed by main, an entry added by the card
replace_line "$base" "$v/11-main.md" "specialist: none" "specialist: a-one"
replace_line "$card_add" "$v/11-expected.md" "specialist: none" "specialist: a-one"
merge "$base" "$v/11-main.md" "$card_add"
merged "11: main's key and the card's entry" "$v/11-expected.md"

# 12: a frontmatter key added by the card stands before the closing ---
insert_after "$base" "$v/12-card.md" "approval: approved" "reason: a planted reason"
insert_after "$main_add" "$v/12-expected.md" "drafted_by: fl-topic" "reason: a planted reason"
merge "$base" "$main_add" "$v/12-card.md"
merged "12: the card adds a key" "$v/12-expected.md"

# 13: one frontmatter key changed differently
replace_line "$base" "$v/13-card.md" "specialist: none" "specialist: b-two"
merge "$base" "$v/11-main.md" "$v/13-card.md"
refused "13: two specialists" "$page_id: frontmatter key specialist"

# 14: the title, changed on one side and then on both
replace_line "$base" "$v/14-card.md" "$title" "# Architecture, stack and build"
merge "$base" "$base" "$v/14-card.md"
merged "14: the card's title" "$v/14-card.md"
replace_line "$base" "$v/14-main.md" "$title" "# Architecture and the stack"
merge "$base" "$v/14-main.md" "$v/14-card.md"
refused "14: two titles" "$page_id: title"

# 15: two entries, one changed on each side
replace_line "$v/bazel.md" "$v/15-expected.md" "$found_value" '- value: ["Jetpack Compose", "Ktor"]'
merge "$base" "$v/8-main.md" "$v/bazel.md"
merged "15: two entries" "$v/15-expected.md"

# 16: the same rule change on both sides
append_entry "$v/bazel.md" "$v/16-main.md" main-rule "$check"
merge "$base" "$v/16-main.md" "$v/bazel.md"
merged "16: one change on both sides" "$v/16-main.md"
t_assert_eq 1 "$(grep -cFx -- "$bazel" "$RESULT" || true)" "16: the new rule occurs once"

# 17: the card deletes an unchanged entry
drop_block "$base" "$v/17-card.md" "### found-frameworks" "^##"
drop_block "$v/buck.md" "$v/17-expected.md" "### found-frameworks" "^##"
merge "$base" "$v/buck.md" "$v/17-card.md"
merged "17: a deletion" "$v/17-expected.md"
t_assert_eq 0 "$(grep -cFx -- "### found-frameworks" "$RESULT" || true)" "17: the entry is gone"

# 18: deletion against change
merge "$base" "$v/8-main.md" "$v/17-card.md"
refused "18: delete against change" "$page_id#found-frameworks"

# 19: an empty base with different entries
merge "$v/empty.md" "$main_add" "$card_add"
merged "19: add/add" "$expected_add"

# 20: an empty base with one page on both sides
merge "$v/empty.md" "$main_add" "$main_add"
merged "20: add/add of one page" "$main_add"

# 21: an empty base with one id and two texts
append_entry "$base" "$v/21-card.md" card-rule "- check: a-check"
merge "$v/empty.md" "$card_add" "$v/21-card.md"
refused "21: add/add of one id" "$page_id#card-rule"

# 22: main changes the last entry and the card appends after it
replace_line "$base" "$v/22-main.md" "$check" "- check: a-check"
append_entry "$v/22-main.md" "$v/22-expected.md" card-rule "$check"
merge "$base" "$v/22-main.md" "$card_add"
merged "22: append after a changed entry" "$v/22-expected.md"

# 23: the card holds no change
append_lines "$v/buck.md" "$v/23-main.md" "" ""
merge "$base" "$v/23-main.md" "$base"
merged "23: card equals base" "$v/23-main.md"

# 24: main holds no change
merge "$base" "$base" "$card_add"
merged "24: main equals base" "$card_add"

# 25: the card adds a section
cut_from "$base" "$v/cut.md" "## Rules"
replace_line "$v/cut.md" "$v/25-main.md" "$rule" "$buck"
merge "$v/cut.md" "$v/25-main.md" "$base"
merged "25: a section of the card" "$v/buck.md"

# 26: both sides add the same section
append_lines "$v/cut.md" "$v/26-main.md" "## Rules" "" "### main-rule" "$check"
append_lines "$v/cut.md" "$v/26-card.md" "## Rules" "" "### card-rule" "$check"
append_entry "$v/26-main.md" "$v/26-expected.md" card-rule "$check"
merge "$v/cut.md" "$v/26-main.md" "$v/26-card.md"
merged "26: a section of both" "$v/26-expected.md"
t_assert_eq 1 "$(grep -cFx -- "## Rules" "$RESULT" || true)" "26: one ## Rules line"
t_assert_eq "### main-rule
### card-rule" "$(grep -E -- '^### (main|card)-rule$' "$RESULT")" "26: main-rule first"

# 27: the card adds a section that stands before one of main
drop_block "$base" "$v/27-base.md" "## Decision points" "^## "
replace_line "$v/27-base.md" "$v/27-main.md" "$title" "# Architecture and the stack"
replace_line "$base" "$v/27-expected.md" "$title" "# Architecture and the stack"
merge "$v/27-base.md" "$v/27-main.md" "$base"
merged "27: the rank of the sections" "$v/27-expected.md"
t_assert_eq "## Direction
## Decision points
## Rules" "$(grep '^## ' "$RESULT")" "27: order of the sections"

# 28: the card removes a section in which main adds an entry
merge "$base" "$main_add" "$v/cut.md"
refused "28: a removed section" "$page_id: section rules"

# 29: a card that does not parse
replace_line "$base" "$v/broken.md" "$value" "- value: ["
merge "$base" "$main_add" "$v/broken.md"
refused "29: broken card" "card version"

# 30: a base that does not parse
merge "$v/broken.md" "$main_add" "$card_add"
refused "30: broken base" "base version"

# 31: a repeated entry id
append_entry "$base" "$v/31-main.md" layer-direction "$check"
merge "$base" "$v/31-main.md" "$card_add"
refused "31: repeated id" "main version"
t_assert_contains "$ERR" page-duplicate-id "31: the rule is named"

# 32: an empty main
merge "$base" "$v/empty.md" "$card_add"
refused "32: empty main" "main version"

# 33: two valid changes that give an invalid page
insert_after "$base" "$v/33-base.md" "approval: approved" "reason: a planted reason"
replace_line "$v/33-base.md" "$v/33-main.md" "approval: approved" "approval: not-applicable"
merge "$v/33-base.md" "$v/33-main.md" "$base"
refused "33: invalid result" "merged version"

# 34: a secret in a version is refused and not printed
secret="$(kit_secret)"
append_lines "$card_add" "$v/34-card.md" "$secret"
merge "$base" "$main_add" "$v/34-card.md"
refused "34: a secret" "card version"
printed=no
case "$OUT$ERR" in *"$secret"*) printed=yes ;; esac
t_assert_eq no "$printed" "34: the secret is printed"

# 35: a CRLF main keeps CRLF
to_crlf "$main_add" "$v/35-main.md"
to_crlf "$expected_add" "$v/35-expected.md"
merge "$base" "$v/35-main.md" "$card_add"
merged "35: CRLF" "$v/35-expected.md"

# 36: a main without its final newline
no_final_newline "$main_add" "$v/36-main.md"
merge "$base" "$v/36-main.md" "$card_add"
merged "36: no final newline" "$expected_add"

# 37: a missing input
copies "$base" "$main_add" "$card_add"
absent="$WORK/absent.md"
capture "$BASH" "$entry" merge-page "$absent" "$WORK/main.md" "$WORK/card.md"
t_assert_eq 2 "$RC" "37: missing base: exit"
t_assert_eq "" "$OUT" "37: missing base: stdout"
t_assert_exit 0 cmp "$BEFORE" "$RESULT"
capture "$BASH" "$entry" merge-page "$WORK/base.md" "$absent" "$WORK/card.md"
t_assert_eq 2 "$RC" "37: missing main: exit"
t_assert_eq "" "$OUT" "37: missing main: stdout"
t_assert_exit 1 test -e "$absent"
capture "$BASH" "$entry" merge-page "$WORK/base.md" "$WORK/main.md" "$absent"
t_assert_eq 2 "$RC" "37: missing card: exit"
t_assert_eq "" "$OUT" "37: missing card: stdout"
t_assert_exit 0 cmp "$BEFORE" "$RESULT"

# 38: a wrong number of operands
copies "$base" "$main_add" "$card_add"
usage_text="harness-direction: merge-page: expected"
capture "$BASH" "$entry" merge-page
t_assert_eq 2 "$RC" "38: no operand: exit"
t_assert_eq "" "$OUT" "38: no operand: stdout"
t_assert_contains "$ERR" "$usage_text" "38: no operand: stderr"
capture "$BASH" "$entry" merge-page "$WORK/base.md" "$WORK/main.md"
t_assert_eq 2 "$RC" "38: two operands: exit"
t_assert_eq "" "$OUT" "38: two operands: stdout"
t_assert_contains "$ERR" "$usage_text" "38: two operands: stderr"
capture "$BASH" "$entry" merge-page "$WORK/base.md" "$WORK/main.md" "$WORK/card.md" "$WORK/card.md"
t_assert_eq 2 "$RC" "38: four operands: exit"
t_assert_eq "" "$OUT" "38: four operands: stdout"
t_assert_contains "$ERR" "$usage_text" "38: four operands: stderr"
t_assert_exit 0 cmp "$BEFORE" "$RESULT"

# 39: text of the card before the first rule, a rule change on main
insert_after "$base" "$v/39-card.md" "## Rules" "The card states this about the rules."
replace_line "$v/39-card.md" "$v/39-expected.md" "$rule" "$buck"
merge "$base" "$v/buck.md" "$v/39-card.md"
merged "39: section text and a rule" "$v/39-expected.md"

# 40: two texts before the first rule
insert_after "$base" "$v/40-main.md" "## Rules" "Main states this about the rules."
merge "$base" "$v/40-main.md" "$v/39-card.md"
refused "40: two section texts" "$page_id: section rules"

# 41 to 47 and 53: state, rule and value are equal, main changes the entry too, and the card holds a change that
# main lacks.
by='- by: owner'
level='- level: decide-and-report'
main_record='- record: main-record'
card_record='- record: card-record'
question='Which tool builds the project?'
insert_after "$base" "$v/record-main.md" "$by" "$main_record"

insert_after "$base" "$v/41-card.md" "$by" "$level"
merge "$base" "$v/record-main.md" "$v/41-card.md"
refused "41: the card adds level" "$page_id#build-tool"

insert_after "$base" "$v/42-card.md" "$by" "- check: a-check"
merge "$base" "$v/record-main.md" "$v/42-card.md"
refused "42: the card adds check" "$page_id#build-tool"

replace_line "$base" "$v/43-card.md" "$by" "- by: agent"
merge "$base" "$v/record-main.md" "$v/43-card.md"
refused "43: the card changes by" "$page_id#build-tool"

insert_after "$base" "$v/44-card.md" "$value" "The card adds this sentence."
merge "$base" "$v/record-main.md" "$v/44-card.md"
refused "44: the card adds prose" "$page_id#build-tool"

insert_after "$base" "$v/question.md" "$value" "$question"
insert_after "$v/question.md" "$v/45-main.md" "$by" "$main_record"
replace_line "$v/question.md" "$v/45-card.md" "$question" "Which tool builds and tests the project?"
merge "$v/question.md" "$v/45-main.md" "$v/45-card.md"
refused "45: the card changes a question line" "$page_id#build-tool"

replace_line "$v/question.md" "$v/46-main.md" "$by" "- by: agent"
drop_line "$v/question.md" "$v/46-cut.md" "$question"
insert_after "$v/46-cut.md" "$v/46-card.md" "## Rules" "$question"
merge "$v/question.md" "$v/46-main.md" "$v/46-card.md"
refused "46: the card moves a paragraph out of the entry" "$page_id#build-tool"

new_point=("- state: decided" "- rule: A new rule." "$by")
append_entry "$base" "$v/47-main.md" new-point "${new_point[@]}" "$check"
append_lines "$v/47-main.md" "$v/47-card.md" "A sentence of the card."
merge "$v/empty.md" "$v/47-main.md" "$v/47-card.md"
refused "47: add/add with prose main lacks" "$page_id#new-point"

# 48 to 52: main holds the whole change of the card, apart from the link to its record.
insert_after "$base" "$v/48-card.md" "$by" "$card_record"
merge "$base" "$v/4-main.md" "$v/48-card.md"
merged "48: the card's record link" "$v/4-main.md"

merge "$base" "$v/record-main.md" "$v/48-card.md"
merged "49: two record stems" "$v/record-main.md"

source_line='- source: brief.md:4'
insert_after "$base" "$v/direction.md" "$source_line" "- rule: The application stays one process."
for side in main card; do
  replace_line "$v/direction.md" "$v/50-$side-source.md" "$source_line" "- source: $side-stem"
  insert_after "$v/50-$side-source.md" "$v/50-$side.md" "- source: $side-stem" "- record: $side-stem"
done
merge "$v/direction.md" "$v/50-main.md" "$v/50-card.md"
merged "50: a direction record and source" "$v/50-main.md"

insert_after "$base" "$v/51-main.md" "$by" "$level" "$main_record"
merge "$base" "$v/51-main.md" "$v/41-card.md"
merged "51: a change main also holds" "$v/51-main.md"
replace_line "$v/45-card.md" "$v/51-question-main.md" "$by" "- by: agent"
merge "$v/question.md" "$v/51-question-main.md" "$v/45-card.md"
merged "51: a change main also holds" "$v/51-question-main.md"

append_entry "$base" "$v/52-main.md" new-point "${new_point[@]}" "$main_record" "$check"
append_entry "$base" "$v/52-card.md" new-point "${new_point[@]}" "$card_record" "$check"
merge "$v/empty.md" "$v/52-main.md" "$v/52-card.md"
merged "52: add/add with two records" "$v/52-main.md"

insert_after "$v/direction.md" "$v/53-main.md" "$source_line" "$main_record"
replace_line "$v/direction.md" "$v/53-card.md" "$source_line" "- source: brief.md:5"
merge "$v/direction.md" "$v/53-main.md" "$v/53-card.md"
refused "53: a card source that is not its record link" "$page_id#one-process"

# Rebase cases. The attributes file is outside the repository and both settings live only on the command line.
page="docs/direction/$page_id.md"
attrs="$(t_tmpdir)/merge-attributes"
printf '%s\n' 'docs/direction/*.md merge=harness-page' >"$attrs"

# rebase_repo <main page> <card page>: a fresh scratch project with the base page on main, the card page committed on
# the branch card and then the main page on main; card is checked out.
rebase_repo() {
  kit_repo
  mkdir -p "$KIT_REPO/docs/direction"
  cp "$base" "$KIT_REPO/$page"
  git -C "$KIT_REPO" add "$page"
  git -C "$KIT_REPO" commit -q -m "base page"
  git -C "$KIT_REPO" checkout -q -b card
  cp "$2" "$KIT_REPO/$page"
  git -C "$KIT_REPO" commit -q -m "card page" -- "$page"
  git -C "$KIT_REPO" checkout -q main
  cp "$1" "$KIT_REPO/$page"
  git -C "$KIT_REPO" commit -q -m "main page" -- "$page"
  git -C "$KIT_REPO" checkout -q card
}

rebase_with_driver() {
  capture git -C "$KIT_REPO" -c core.attributesFile="$attrs" \
    -c "merge.harness-page.driver='$root/plugins/harness/bin/harness-direction' merge-page %O %A %B" rebase main
}

config_sums() { cksum "$KIT_REPO/.git/config" "$GIT_CONFIG_GLOBAL"; }

# R1: the driver merges two added entries
rebase_repo "$main_add" "$card_add"
sums_before="$(config_sums)"
rebase_with_driver
t_assert_eq 0 "$RC" "R1: exit"
git -C "$KIT_REPO" show "HEAD:$page" >"$v/r1.md"
t_assert_exit 0 cmp "$expected_add" "$v/r1.md"
t_assert_eq "$sums_before" "$(config_sums)" "R1: repository and global configuration are unchanged"
t_assert_exit 1 test -e "$KIT_REPO/.git/info/attributes"
tracked="$(git -C "$KIT_REPO" ls-files)"
t_assert_not_contains "$tracked" .gitattributes "R1: no tracked attributes file"
t_assert_eq "" "$(find "$KIT_REPO" -name .gitattributes)" "R1: no attributes file in the tree"
attribute="$(git -C "$KIT_REPO" check-attr merge -- docs/direction/architecture-and-stack.md)"
t_assert_eq unspecified "${attribute##* }" "R1: no merge attribute without the options"

# R2: the same rebase without the two options conflicts, so R1 succeeded because of the driver
rebase_repo "$main_add" "$card_add"
capture git -C "$KIT_REPO" rebase main
t_assert_eq 1 "$RC" "R2: exit"
t_assert_contains "$OUT$ERR" CONFLICT "R2: git reports a conflict"
t_assert_exit 0 git -C "$KIT_REPO" rebase --abort

# R3: a conflict of the driver stops the rebase and names the entry
rebase_repo "$v/buck.md" "$v/bazel.md"
tip="$(git -C "$KIT_REPO" rev-parse HEAD)"
rebase_with_driver
t_assert_eq 1 "$RC" "R3: exit"
t_assert_contains "$OUT$ERR" "merge-page: $page_id#build-tool" "R3: the entry is named"
t_assert_exit 0 git -C "$KIT_REPO" rebase --abort
t_assert_eq "$tip" "$(git -C "$KIT_REPO" rev-parse HEAD)" "R3: the card tip is restored"

t_summary
