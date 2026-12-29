#!/usr/bin/env bash
# Test of the executor contract for an owner choice in agents/wf-executor.md, commands/build.md,
# commands/run-card.md and docs/conventions.md: no path sends such a choice through judgement-required, and the
# same predicate fails on the old text; the required phrases are stated; the harness-inbox ask call written in
# build.md is accepted and keeps worker values as data; its archived answer is proof for harness-direction
# context. Runs offline and writes only in scratch.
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

executor="$root/plugins/harness/agents/wf-executor.md"
build="$root/plugins/harness/commands/build.md"
card="$root/plugins/harness/commands/run-card.md"
conventions="$root/plugins/harness/docs/conventions.md"
inbox="$root/plugins/harness/bin/harness-inbox"
direction="$root/plugins/harness/bin/harness-direction"
fx="$here/fixtures/direction/executor"
s="$(t_tmpdir)"

# closed FILE...: 0 when every file names blocked-decision and no line names judgement-required without the
# exclusion; 1 otherwise; 2 when a file is missing.
# t_assert_exit calls this function by name, so ShellCheck 0.11.0 reports it as never invoked.
# shellcheck disable=SC2329
closed() {
  local f n
  for f in "$@"; do
    [ -f "$f" ] || return 2
    n="$(grep -F -- 'judgement-required' "$f" | grep -vcF -- 'not an owner choice' || true)"
    [ "$n" = 0 ] || return 1
    grep -qF -- 'blocked-decision' "$f" || return 1
  done
}

# ---- no executor path sends an owner choice through judgement-required
t_assert_exit 0 closed "$executor"
t_assert_exit 0 closed "$build"
t_assert_exit 0 closed "$conventions"
t_assert_exit 1 closed "$fx/old-wf-executor.md"
t_assert_exit 1 closed "$fx/old-build.md"
t_assert_exit 2 closed "$s/none.md"

# The line rule on its own: the current file still names blocked-decision, so only an open line can fail it.
for file in "$executor" "$build"; do
  case "$file" in
    "$executor") old="$fx/old-wf-executor.md" ;;
    *) old="$fx/old-build.md" ;;
  esac
  cat "$file" "$old" >"$s/appended.md"
  t_assert_exit 1 closed "$s/appended.md"
  sed 's/not an owner choice/a choice/g' "$file" >"$s/unexcluded.md"
  t_assert_exit 1 closed "$s/unexcluded.md"
done

# ---- required phrases, each with a copy that lost it
# t_assert_exit calls this function by name, so ShellCheck 0.11.0 reports it as never invoked.
# shellcheck disable=SC2329
holds() { grep -qF -- "$1" "$2"; }

# states FILE PHRASE...: FILE holds every phrase, and a copy without the lines of a phrase no longer does.
states() {
  local file="$1" phrase
  shift
  for phrase in "$@"; do
    t_assert_exit 0 holds "$phrase" "$file"
    grep -vF -- "$phrase" "$file" >"$s/mutant.md" || true
    t_assert_exit 1 holds "$phrase" "$s/mutant.md"
  done
}

# The single-quoted text is literal Markdown to match.
# shellcheck disable=SC2016
states "$executor" \
  'FAIL - blocked-decision <aspect-id>#<entry-id>' \
  'option: <label>|<links>|<pros>|<cons>|<facts>' \
  'options: <label 1> [<evidence 1>]' \
  'importance is no test' \
  'whether or not later work follows it' \
  'not an owner choice' \
  'spends money' \
  'adds an external service' \
  'contradicts a direction statement' \
  'unverified' \
  'inbox/archive.md' \
  'inbox/questions.md' \
  '- answered:' \
  'execution/aspect-decisions.md' \
  'lib/direction-page.sh' \
  'write no direction page' \
  '### <aspect-id>#<entry-id>' \
  '- what:' \
  '- why:' \
  '- option:' \
  '- where:' \
  '- rule:' \
  '- field:' \
  '- value:' \
  '- question:' \
  '- label:' \
  '- owner-only: yes' \
  'the budget of conventions section 15' \
  'does not carry `- by: agent`' \
  'An open owner choice is not a plan defect; it is `FAIL - blocked-decision`.'

states "$build" \
  'FAIL - blocked-decision' \
  'not an owner choice' \
  '## Decision requests' \
  'Begin the answer with one option label.' \
  '--blocking' \
  'in attended runs too' \
  'never re-run it on sonnet' \
  'harness-inbox list --task-dir' \
  'harness-board move <TASK_ID> blocked --note "question in the inbox"' \
  'inbox/answers.md' \
  '--from-wave <W>' \
  'A plan-defect decision never settles an owner choice; such a case follows "Decision requests".'

states "$card" \
  'blocked-decision' \
  'Decision requests' \
  'is not a failed build' \
  '--from-wave <W>'

states "$conventions" \
  'FAIL - blocked-decision <aspect-id>#<entry-id>' \
  'not an owner choice' \
  'harness-inbox ask --blocking' \
  'each with its evidence' \
  'execution/aspect-decisions.md' \
  'lib/direction-page.sh' \
  '- owner-only: yes' \
  'write no direction page' \
  'A plan-defect decision never settles an owner choice; such a case is handled as a blocked-decision.'

t_assert_exit 1 holds 'page write' "$executor"
t_assert_exit 2 holds 'page write' "$s/none.md"

# ---- the ask call written in build.md
# ask_span FILE: prints the backtick span of the one line that holds the ask call, without the backticks;
# returns 1 when the file is missing or does not have exactly one such line.
ask_span() {
  local marker line rest n
  # The single-quoted text is literal text to match.
  # shellcheck disable=SC2016
  marker='`"${CLAUDE_PLUGIN_ROOT}/bin/harness-inbox" ask '
  [ -f "$1" ] || return 1
  n="$(grep -cF -- "$marker" "$1" || true)"
  [ "$n" = 1 ] || return 1
  line="$(grep -F -- "$marker" "$1")"
  rest="${line#*"$marker"}"
  case "$rest" in
    *'`'*) ;;
    *) return 1 ;;
  esac
  printf '%s%s\n' "${marker#?}" "${rest%%\`*}"
}

t_assert_exit 1 ask_span "$fx/old-build.md"
t_assert_exit 1 ask_span "$s/none.md"
t_assert_exit 0 ask_span "$build"
span="$(ask_span "$build" || true)"
last_option="--option '<label>|<links>|<pros>|<cons>|<facts>'"
t_assert_eq "$last_option" "--option ${span##* --option }" "the ask span ends with the option format"

# ---- the request an executor writes to its log
log="$fx/decision-request.log"
ere='^Part [0-9]{2}-[^ ]+ - FAIL - blocked-decision [a-z][a-z0-9-]*#[a-z][a-z0-9-]* - .+: .+; blocks: .+; options: .+ \[.+\] / .+ \[.+\]$'
# t_assert_exit calls this function by name, so ShellCheck 0.11.0 reports it as never invoked.
# shellcheck disable=SC2329
status_form() { grep -qE -- "$ere" "$1"; }

status="$(grep -- '^Part ' "$log")"
printf '%s\n' "$status" >"$s/status.log"
t_assert_exit 0 status_form "$s/status.log"
sed 's/ \[[^]]*\]//g' "$s/status.log" >"$s/bare.log"
t_assert_exit 1 status_form "$s/bare.log"

rest="${status#*FAIL - blocked-decision }"
point="${rest%% - *}"
rest="${rest#* - }"
aspect="${rest%%: *}"
rest="${rest#*: }"
words="${rest%%; blocks: *}"
rest="${rest#*; blocks: }"
blocks="${rest%%; options: *}"
options=()
while IFS= read -r line; do
  case "$line" in
    'option: '*) options[${#options[@]}]="${line#option: }" ;;
  esac
done <"$log"
t_assert_eq 2 "${#options[@]}" "option lines of the request"

# ---- the request filed by the call of build.md, answered, and read as proof
kit_repo
task="$KIT_REPO/.tasks/ABC-001-fixture"
other="$KIT_REPO/.tasks/ABC-002-fixture"
mkdir -p "$task" "$other" "$KIT_REPO/docs/direction" "$s/locks"
cp "$here/fixtures/direction/answer-proof/pages/architecture-and-stack.md" "$KIT_REPO/docs/direction/"

# store_line TASK_DIR: the field line of the data-store entry in the card context.
store_line() {
  "$direction" context --tree "$KIT_REPO" --task-dir "$1" app/store.py |
    awk 'take {print; take = 0} $0 == "### data-store" {take = 1}'
}

t_assert_eq '- state: open' "$(store_line "$task")" "data-store before any question"

# A worker string that would run a command if the call did not keep it as data.
marker="$s/marker"
runtime_facts="command output: \$(touch $marker) \`touch $marker\`"
options[${#options[@]}]="Use a hosted store||No file to manage|A paid service|$runtime_facts"

# file_request TASK_DIR: runs the call of build.md with the values of the request; sets RC and QID.
file_request() {
  local cmd option id="${1##*/}"
  cmd=${span% --option *}
  cmd=${cmd//'<TASK_ID>'/$id}
  cmd=${cmd//'<aspect-id>#<entry-id>'/$point}
  cmd=${cmd//'<aspect>'/$aspect}
  cmd=${cmd//'<the point>'/$words}
  cmd=${cmd//'<what it blocks>'/$blocks}
  for option in "${options[@]}"; do
    cmd="$cmd --option '$option'"
  done
  RC=0
  QID="$(CLAUDE_PLUGIN_ROOT="$root/plugins/harness" TASK_DIR="$1" "${BASH:-bash}" -c "$cmd")" || RC=$?
}

# apply_answer TASK_DIR TEXT: the owner answers QID with TEXT and harness-inbox applies it.
apply_answer() {
  # A refused ask leaves no inbox; the assertions below then fail instead of the script stopping here.
  mkdir -p "$1/inbox"
  printf '## %s\n%s\n' "$QID" "$2" >"$1/inbox/answers.md"
  t_assert_exit 0 "$inbox" apply --task-dir "$1" --locks-dir "$s/locks" --board-dir "$HARNESS_BOARD_DIR"
}

file_request "$task"
t_assert_eq 0 "$RC" "ask exit code"
t_assert_eq ABC-001-fixture-Q1 "$QID" "printed question id"
t_assert_exit 1 test -e "$marker"

questions="$task/inbox/questions.md"
question="$(grep -- '^Question: ' "$questions" || true)"
start='Question: architecture-and-stack#data-store:'
end='Begin the answer with one option label.'
t_assert_eq "$start" "${question:0:${#start}}" "the question starts with the point"
t_assert_eq "$end" "${question: -${#end}}" "the question ends with the answer rule"
t_assert_exit 0 grep -qxF -- 'Blocking: yes' "$questions"
t_assert_eq "${#options[@]}" "$(grep -c -- '^- label: ' "$questions" || true)" "one label line per option"
for option in "${options[@]}"; do
  t_assert_exit 0 grep -qxF -- "- label: ${option%%|*}" "$questions"
done
t_assert_exit 0 grep -qxF -- '  facts: command output: grep -c sqlite app/store.py | 0' "$questions"
t_assert_exit 0 grep -qxF -- "  facts: $runtime_facts" "$questions"
t_assert_exit 0 grep -qxF -- 'inbox ABC-001-fixture-Q1' "$task/execution/unattended/PARKED.md"
t_assert_exit 0 test -e "$task/execution/unattended/NEEDS-OWNER"

apply_answer "$task" 'Use SQLite'
t_assert_eq '- answered: Use SQLite (question ABC-001-fixture-Q1)' "$(store_line "$task")" "data-store after a label"

# An answer that begins with no option label proves nothing.
file_request "$other"
t_assert_eq 0 "$RC" "second ask exit code"
t_assert_eq ABC-002-fixture-Q1 "$QID" "second question id"
apply_answer "$other" 'Something else'
t_assert_exit 0 grep -qF -- '## ABC-002-fixture-Q1 (archived ' "$other/inbox/archive.md"
t_assert_eq '- state: open' "$(store_line "$other")" "data-store after an answer without a label"

t_summary
