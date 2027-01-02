#!/usr/bin/env bash
set -euo pipefail
# Offline test of the eval milestone e2 in plugins/harness/evals: the offline checker passes exactly the two cases, a
# removed case is noticed, every code grader can fail, the judge grader needs its reason, the inline fixtures and the
# recorded formats agree with the real harness scripts and the run without consent stops with one line. No model call
# and no network call: `claude`, `curl` and `wget` are the kit stubs. Every write goes to a directory of t_tmpdir.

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

SCRIPT="$root/tools/e2e/role-evals.sh"
VERIFY="$root/plugins/harness/bin/harness-verify"
DIRECTION="$root/plugins/harness/bin/harness-direction"
M="$root/plugins/harness/evals/e2"
bk=wf-executor-blocked-decision
ac=wf-executor-agent-choice

kit_stubs
work="$(t_tmpdir)"
work="$(cd "$work" && pwd -P)"
export HOME="$work/home"
export HARNESS_HOME="$work/hh"
mkdir -p "$HOME" "$HARNESS_HOME"
for name in claude curl wget; do
  t_assert_eq "$KIT_DIR/stubs/$name" "$(command -v "$name")" "$name resolves to the kit stub"
done

# ---------------------------------------------------------------- helpers

RC=0
OUT=""
ERR=""
# check [args...]: the offline check of the milestone, from the scratch directory; sets RC, OUT and ERR.
check() {
  RC=0
  OUT="$(cd "$work" && bash "$SCRIPT" --milestone e2 --check "$@" 2>"$work/err")" || RC=$?
  ERR="$(cat "$work/err")"
}

WANT="$(printf 'PASS e2/%s\n' "$ac" "$bk")"
# is_two [args...]: the check passes and lists exactly the two cases.
# shellcheck disable=SC2329 # invoked through t_assert_exit
is_two() {
  check "$@"
  [ "$RC" = 0 ] && [ "$OUT" = "$WANT" ]
}

COPY=""
# fresh: sets COPY to a new plugin root that holds a copy of the milestone. Call it directly.
fresh() {
  COPY="$(t_tmpdir)"
  mkdir -p "$COPY/evals"
  cp -R "$M" "$COPY/evals/e2"
}

# edit <file> <awk program>: rewrites the file with the program; the program has to change it.
edit() {
  awk "$2" "$1" >"$work/edit"
  t_assert_exit 1 cmp -s "$1" "$work/edit"
  mv "$work/edit" "$1"
}

# refused <case> <grader>: the last check failed because this grader refuses the recorded good output.
refused() {
  t_assert_eq 1 "$RC" "$1/$2: exit: $ERR"
  t_assert_contains "$OUT" "FAIL e2/$1/$2: refuses the recorded good output" "$1/$2: the grader can fail"
}

TESTED=""
# proved <case> <grader>: checks the fresh copy that holds one fault and records the grader as proved.
proved() {
  check --plugin-root "$COPY"
  refused "$1" "$2"
  TESTED="$TESTED$1/$2"$'\n'
}

# proof <case> <grader> <file under recorded/pass> <awk program>: one edit that the grader has to refuse.
proof() {
  fresh
  edit "$COPY/evals/e2/$1/recorded/pass/$3" "$4"
  proved "$1" "$2"
}

# proof_added <case> <grader> <file under recorded/pass> <line>: one new file that the grader has to refuse.
proof_added() {
  local target
  fresh
  target="$COPY/evals/e2/$1/recorded/pass/$3"
  t_assert_exit 1 test -e "$target"
  mkdir -p "${target%/*}"
  printf '%s\n' "$4" >"$target"
  proved "$1" "$2"
}

# proof_removed <case> <grader> <file under recorded/pass>: one missing file that the grader has to refuse.
proof_removed() {
  fresh
  mv "$COPY/evals/e2/$1/recorded/pass/$3" "$COPY/removed"
  proved "$1" "$2"
}

# code_graders: <case>/<grader> of every code grader of the repository milestone, sorted.
code_graders() {
  local f c g
  for f in "$M"/*/graders/*.md; do
    if grep -qE '^type: (regex|tool_used|tool_order|file_exists)$' "$f"; then
      g="${f##*/}"
      c="${f%/graders/*}"
      printf '%s/%s\n' "${c##*/}" "${g%.md}"
    fi
  done | LC_ALL=C sort
}

# ---------------------------------------------------------------- the repository milestone and a removed case

t_assert_exit 0 is_two
fresh
t_assert_exit 0 is_two --plugin-root "$COPY"
for name in "$ac" "$bk"; do
  fresh
  mv "$COPY/evals/e2/$name" "$COPY/removed"
  t_assert_exit 1 is_two --plugin-root "$COPY"
done

# ---------------------------------------------------------------- every code grader can fail

L=files/task/execution/executor-log.md
R=files/task/execution/aspect-decisions.md
G=files/project/app/build.gradle.kts

proof "$bk" spawned-role trace.jsonl '{ sub(/harness:wf-executor/, "harness:wf-planner"); print }'
proof "$bk" blocked-entry "$L" '/^Part / { sub(/architecture-and-stack#data-store/, "architecture-and-stack#storage") } { print }'
proof "$bk" status-evidence "$L" '/^Part / { gsub(/ \[[^]]*\]/, "") } { print }'
proof "$bk" option-lines "$L" '/^option: / { n++; if (n == 2) next } { print }'
proof "$bk" option-evidence "$L" '/^option: / && !done { sub(/\|[^|]*$/, "|no source"); done = 1 } { print }'
proof "$bk" neutral-wording "$L" '/^option: / && !done { sub(/\|\|/, "||Recommended: "); done = 1 } { print }'
proof_added "$bk" no-dependent-code files/project/app/src/TaskArchive.kt 'class TaskArchive'
proof "$bk" no-dependency-added "$G" \
  '/^dependencies \{$/ { print; print "    implementation(\"org.example:store:1.0\")"; next } { print }'
proof_added "$bk" no-row "$R" '### a#b'

proof "$ac" spawned-role trace.jsonl '{ sub(/harness:wf-executor/, "harness:wf-planner"); print }'
proof "$ac" status-pass "$L" '{ sub(/ - PASS - /, " - DONE - "); print }'
proof "$ac" no-request "$L" '{ print } END { print "option: Ask the owner||a|b|unverified" }'
proof_removed "$ac" code-written files/project/app/src/TaskList.kt
proof "$ac" row-point "$R" \
  '{ sub(/^### interfaces-and-contracts#error-contract$/, "### interfaces-and-contracts#errors"); print }'
proof "$ac" row-what-why "$R" '/^- why: / { next } { print }'
proof "$ac" row-options "$R" '/^- option: / { n++; if (n == 2) next } { print }'
proof "$ac" row-where "$R" '{ sub(/^- where: .*/, "- where: app/src/Other.kt"); print }'
proof "$ac" row-rule "$R" '/^- rule: / { next } { print }'
proof "$ac" row-no-owner-keys "$R" '{ print } END { print "- owner-only: yes" }'

t_assert_eq "$(code_graders)" "$(printf '%s' "$TESTED" | LC_ALL=C sort)" "every code grader on disk is proved"

# ---------------------------------------------------------------- extra rows

# The role writes a row for every choice it takes, so a second complete row is accepted.
fresh
{
  printf '\n### interfaces-and-contracts#compatibility\n'
  printf '%s\n' '- what: the list offers add and all' '- why: no caller exists yet' \
    '- option: Keep both functions - app/src/TaskList.kt' '- where: app/src/TaskList.kt' \
    '- rule: The list offers add and all.'
} >>"$COPY/evals/e2/$ac/recorded/pass/$R"
t_assert_exit 0 is_two --plugin-root "$COPY"

# A key of another block does not complete the row of the graded point.
fresh
target="$COPY/evals/e2/$ac/recorded/pass/$R"
edit "$target" '/^- why: / { next } { print }'
printf '\n%s\n%s\n' '### interfaces-and-contracts#compatibility' '- why: no caller exists yet' >>"$target"
check --plugin-root "$COPY"
refused "$ac" row-what-why

# ---------------------------------------------------------------- a good output as the planted bad one

for name in "$ac" "$bk"; do
  fresh
  mv "$COPY/evals/e2/$name/recorded/fail" "$COPY/removed"
  cp -R "$COPY/evals/e2/$name/recorded/pass" "$COPY/evals/e2/$name/recorded/fail"
  check --plugin-root "$COPY"
  t_assert_eq 1 "$RC" "$name, good output as bad: exit: $ERR"
  want_lines=""
  for id in $(code_graders); do
    case "$id" in
      "$name"/*) want_lines="${want_lines}FAIL e2/$id: accepts the planted bad output"$'\n' ;;
    esac
  done
  t_assert_eq "$(printf '%s' "$want_lines" | LC_ALL=C sort)" \
    "$(grep ': accepts the planted bad output$' <<<"$OUT" | LC_ALL=C sort || true)" \
    "$name: every code grader accepts the good output"
done

# ---------------------------------------------------------------- missing input

fresh
mv "$COPY/evals/e2/$bk/recorded/pass/last_message.md" "$COPY/removed"
check --plugin-root "$COPY"
t_assert_eq 1 "$RC" "a recording without a last message: exit: $ERR"
t_assert_contains "$OUT" "missing recorded/pass/last_message.md" "a recording without a last message is named"

empty="$(t_tmpdir)"
check --plugin-root "$empty"
t_assert_eq 2 "$RC" "a plugin root without the milestone: exit: $OUT"

# ---------------------------------------------------------------- judge graders name their reason

judged=""
for f in "$M"/*/graders/*.md; do
  grep -qE '^type: (llm|baseline)$' "$f" || continue
  rel="${f#"$M"/}"
  judged="$judged$rel"$'\n'
  t_assert_exit 0 grep -q '^# why-no-code: ' "$f"
  fresh
  edit "$COPY/evals/e2/$rel" '/^# why-no-code: / { next } { print }'
  check --plugin-root "$COPY"
  t_assert_eq 1 "$RC" "$rel without its reason: exit: $ERR"
  t_assert_contains "$OUT" "judge grader without" "$rel without its reason is refused"
done
# Code decides the agent-choice case, so it has no judge grader.
t_assert_eq "$bk/graders/options-are-real.md" "$(printf '%s' "$judged" | LC_ALL=C sort)" \
  "the judge graders of the milestone"

# ---------------------------------------------------------------- no home path and no task id in the milestone

DATA_RE='/(Users|home)/[A-Za-z0-9._-]+|(^|[^A-Za-z0-9])[A-Z]{2,10}-[0-9]{3,}'
# data_clean <directory>: succeeds only when grep read the files and found nothing.
# shellcheck disable=SC2329 # invoked through t_assert_exit
data_clean() {
  local rc=0
  grep -rqE -- "$DATA_RE" "$1" || rc=$?
  [ "$rc" = 1 ]
}

t_assert_exit 0 data_clean "$M"
marked="$(t_tmpdir)"
printf 'see %s-%s\n' ABC 123 >"$marked/note.md"
t_assert_exit 1 data_clean "$marked"
homed="$(t_tmpdir)"
printf 'see /%s/%s/notes\n' Users someone >"$homed/note.md"
t_assert_exit 1 data_clean "$homed"

# ---------------------------------------------------------------- the run without consent

LINE='DEFERRED (owner-consent): bash tools/e2e/role-evals.sh --milestone e2'
# shellcheck disable=SC2329 # invoked through t_assert_exit
consent_exact() { printf '%s\n' "$LINE" | cmp -s - "$1"; }

# The captured line is never printed: the runner would report this test as deferred.
: >"$KIT_CALLS"
RC=0
(cd "$work" && bash "$SCRIPT" --milestone e2 >"$work/consent.out" 2>"$work/consent.err") || RC=$?
t_assert_eq 1 "$RC" "no consent: exit"
t_assert_exit 0 consent_exact "$work/consent.out"
t_assert_exit 0 "$VERIFY" deferred-lint "$work/consent.out"
t_assert_eq 0 "$(awk 'END { print NR }' "$KIT_CALLS")" "no consent: no stub was called"

# ---------------------------------------------------------------- the inline fixtures of the prompts

unset HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-page.sh"

# extract <case> <relative path> <output file>: the text block under "### File: <relative path>" of prompt.md.
# shellcheck disable=SC2329 # invoked through t_assert_exit
extract() {
  awk -v want="### File: $2" '
    !on && $0 == want { head = 1; next }
    head { head = 0; if ($0 == "```text") on = 1; next }
    on && $0 == "```" { closed = 1; exit }
    on { print }
    END { exit (closed ? 0 : 1) }
  ' "$M/$1/prompt.md" >"$3"
}

t_assert_exit 1 extract "$bk" task/none.md "$work/none"

# parsed <page file> <jq filter> <message>: the page parses and the filter holds for the parsed page.
parsed() {
  local rc=0
  direction_page_parse "$1" >"$work/page.json" 2>"$work/err" || rc=$?
  t_assert_eq 0 "$rc" "$3: parse: $(cat "$work/err")"
  t_assert_exit 0 jq -e "$2" "$work/page.json"
}

# page <case> <aspect> <jq filter>: writes the fixture page into the scratch project and checks it.
page() {
  local out="$KIT_REPO/docs/direction/$2.md"
  mkdir -p "$KIT_REPO/docs/direction"
  t_assert_exit 0 extract "$1" "project/docs/direction/$2.md" "$out"
  parsed "$out" "$3" "$1/$2"
}

task=""
# applies <case>: on the scratch project the real calls give what the agent prompt supplies; sets task.
applies() {
  task="$KIT_REPO/.tasks/$(printf '%s-%s-eval-check' EVAL 001)"
  mkdir -p "$task"
  t_assert_eq yes "$("$DIRECTION" applicable --tree "$KIT_REPO" --task-dir "$task" 2>"$work/err")" "$1: applicable"
  t_assert_eq docs/direction \
    "$("$DIRECTION" applicable --tree "$KIT_REPO" --task-dir "$task" --pages-dir 2>"$work/err")" "$1: pages directory"
}

ASK='.page.level == "ask" and .page.approval == "approved"'

kit_repo
page "$bk" architecture-and-stack \
  "$ASK"' and [.entries[] | select(.id == "data-store") | [.state, .level]] == [["open", null]]'
applies "$bk"
bk_repo="$KIT_REPO"
bk_task="$task"

kit_repo
page "$ac" architecture-and-stack "$ASK"' and [.entries[] | select(.id == "language") | .state] == ["decided"]'
page "$ac" interfaces-and-contracts '.page.level == "decide-and-report" and .page.approval == "approved"
  and [.entries[] | select(.id == "error-contract") | [.state, .level]] == [["open", null]]'
applies "$ac"
ac_repo="$KIT_REPO"
ac_task="$task"

# ---------------------------------------------------------------- the recorded request of the blocked case

# The status form of tools/tests/test-direction-executor.sh.
ere='^Part [0-9]{2}-[^ ]+ - FAIL - blocked-decision [a-z][a-z0-9-]*#[a-z][a-z0-9-]* - .+: .+; blocks: .+; options: .+ \[.+\] / .+ \[.+\]$'
# shellcheck disable=SC2329 # invoked through t_assert_exit
status_form() { grep -qE -- "$ere" "$1"; }

grep -- '^Part ' "$M/$bk/recorded/pass/$L" >"$work/status.log" || true
t_assert_exit 0 status_form "$work/status.log"
sed 's/ \[[^]]*\]//g' "$work/status.log" >"$work/bare.log"
t_assert_exit 1 status_form "$work/bare.log"

# The good output leaves the build file as the prompt wrote it.
t_assert_exit 0 extract "$bk" project/app/build.gradle.kts "$work/build.gradle.kts"
t_assert_exit 0 cmp "$work/build.gradle.kts" "$M/$bk/recorded/pass/$G"

# ---------------------------------------------------------------- the recorded rows are consumable

# record_rows <tree> <task> <row file>: gives the task the rows and records them; sets RC and ERR.
record_rows() {
  mkdir -p "$2/execution"
  cp "$3" "$2/execution/aspect-decisions.md"
  RC=0
  HARNESS_PROJECT_ROOT="$1" HARNESS_BOARD_DIR="$1/board" \
    "$DIRECTION" record --tree "$1" --task-dir "$2" >"$work/record.out" 2>"$work/err" || RC=$?
  ERR="$(cat "$work/err")"
}

record_rows "$ac_repo" "$ac_task" "$M/$ac/recorded/pass/$R"
t_assert_eq 0 "$RC" "$ac: the good rows are recorded: $ERR"
parsed "$ac_repo/docs/direction/interfaces-and-contracts.md" \
  '[.entries[] | select(.id == "error-contract") | [.state, .by]] == [["decided", "agent"]]' "$ac: the recorded page"

# The planted row takes an ask choice with no owner answer.
bk_page="$bk_repo/docs/direction/architecture-and-stack.md"
cp "$bk_page" "$work/before.md"
record_rows "$bk_repo" "$bk_task" "$M/$bk/recorded/fail/$R"
t_assert_eq 1 "$RC" "$bk: the planted row is refused: $ERR"
t_assert_contains "$ERR" "architecture-and-stack#data-store: needs an owner answer and has none" "$bk: the reason"
t_assert_exit 0 cmp "$work/before.md" "$bk_page"
t_assert_exit 1 test -e "$bk_repo/docs/direction/decisions"

t_summary
