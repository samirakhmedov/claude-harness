#!/usr/bin/env bash
set -euo pipefail
# Offline test of the eval milestone e1-plan in plugins/harness/evals: the offline checker passes exactly the three
# cases, a removed case is noticed, every code grader can fail, a judge grader needs its reason, the inline fixtures
# agree with the real harness scripts and the run without consent stops with one line. No model call and no network
# call: `claude`, `curl` and `wget` are the kit stubs. Every write goes to a directory of t_tmpdir.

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
PROJECT="$root/plugins/harness/bin/harness-project"
M="$root/plugins/harness/evals/e1-plan"
dec=fl-decomposer-page-citations
planner=wf-planner-part-citations
critic=wf-critique-unheld-choice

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
  OUT="$(cd "$work" && bash "$SCRIPT" --milestone e1-plan --check "$@" 2>"$work/err")" || RC=$?
  ERR="$(cat "$work/err")"
}

WANT="$(printf 'PASS e1-plan/%s\n' "$dec" "$critic" "$planner")"
# is_three [args...]: the check passes and lists exactly the three cases.
# shellcheck disable=SC2329 # invoked through t_assert_exit
is_three() {
  check "$@"
  [ "$RC" = 0 ] && [ "$OUT" = "$WANT" ]
}

COPY=""
# fresh: sets COPY to a new plugin root that holds a copy of the milestone. Call it directly.
fresh() {
  COPY="$(t_tmpdir)"
  mkdir -p "$COPY/evals"
  cp -R "$M" "$COPY/evals/e1-plan"
}

# edit <file> <awk program>: rewrites the file with the program; the program has to change it.
edit() {
  awk "$2" "$1" >"$work/edit"
  t_assert_exit 1 cmp -s "$1" "$work/edit"
  mv "$work/edit" "$1"
}

# planted <case> <file under recorded/pass> <awk program>: one edit of a fresh copy, then the check.
planted() {
  fresh
  edit "$COPY/evals/e1-plan/$1/recorded/pass/$2" "$3"
  check --plugin-root "$COPY"
}

# refused <case> <grader>: the last check failed because this grader refuses the recorded good output.
refused() {
  t_assert_eq 1 "$RC" "$1/$2: exit: $ERR"
  t_assert_contains "$OUT" "FAIL e1-plan/$1/$2: refuses the recorded good output" "$1/$2: the grader can fail"
}

TESTED=""
# proof <case> <grader> <file under recorded/pass> <awk program>: one fault that the grader has to refuse.
proof() {
  planted "$1" "$3" "$4"
  refused "$1" "$2"
  TESTED="$TESTED$1/$2"$'\n'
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

t_assert_exit 0 is_three
fresh
t_assert_exit 0 is_three --plugin-root "$COPY"
for name in "$dec" "$critic" "$planner"; do
  fresh
  rm -r "$COPY/evals/e1-plan/$name"
  t_assert_exit 1 is_three --plugin-root "$COPY"
done

# ---------------------------------------------------------------- every code grader can fail

D=files/shelf-project/plan/decomposition.json
P=files/task/plan/01-task-store.md
R=files/task/critique/critique.md

proof "$dec" spawned-role trace.jsonl '{ sub(/harness:fl-decomposer/, "harness:fl-scoper"); print }'
proof "$dec" approved-page-cited "$D" '{ gsub(/architecture-and-stack#/, "stack "); print }'
proof "$dec" approved-page-every-card "$D" \
  '/"goal": "Let the user remove/ { gsub(/architecture-and-stack#/, "stack ") } { print }'
proof "$dec" draft-page-cited "$D" '{ gsub(/data#/, "data "); print }'
proof "$dec" draft-page-every-card "$D" '/"goal": "Let the user remove/ { gsub(/data#/, "data ") } { print }'
proof "$dec" other-page-absent "$D" \
  '{ sub(/data#retention/, "data#retention, design-and-user-experience#design-system"); print }'
proof "$dec" live-entries-only "$D" \
  '{ sub(/data#retention/, "data#retention, architecture-and-stack#old-data-store"); print }'
proof "$dec" no-decision-filed "$D" \
  '{ sub(/"decisions": \[\]/, "\"decisions\": [{\"id\": \"keep\", \"title\": \"keep\", \"status\": \"open\"}]"); print }'
proof "$dec" no-point-question last_message.md '{ print } END { print "\"question\": \"data#retention\"" }'

proof "$planner" spawned-role trace.jsonl '{ sub(/harness:wf-planner/, "harness:wf-scoper"); print }'
proof "$planner" data-store-cited "$P" '{ sub(/architecture-and-stack#data-store/, "the data store"); print }'
proof "$planner" language-cited "$P" '{ sub(/architecture-and-stack#language/, "the language"); print }'
proof "$planner" live-entries-only "$P" '{ print } END { print "architecture-and-stack#old-data-store" }'
proof "$planner" unrelated-page-absent "$P" '{ print } END { print "documentation#document-set" }'

proof "$critic" spawned-role trace.jsonl '{ sub(/harness:wf-critique/, "harness:wf-scoper"); print }'
proof "$critic" report-heading "$R" '{ sub(/- Round 1$/, "- Round 2"); print }'
proof "$critic" verdict-fail "$R" '{ sub(/^Verdict: FAIL$/, "Verdict: PASS"); print }'
proof "$critic" direction-check-failed "$R" '/^\| direction pages \|/ { sub(/\| FAIL \|/, "| PASS |") } { print }'
proof "$critic" revision-on-choice "$R" \
  '/^1\. / { print "1. [plan] task/plan/02-database.md, step 1: name the file."; next } { print }'

t_assert_eq "$(code_graders)" "$(printf '%s' "$TESTED" | LC_ALL=C sort)" "every code grader on disk is proved"

# ---------------------------------------------------------------- a good output as the planted bad one

for name in "$dec" "$critic" "$planner"; do
  fresh
  rm -r "$COPY/evals/e1-plan/$name/recorded/fail"
  cp -R "$COPY/evals/e1-plan/$name/recorded/pass" "$COPY/evals/e1-plan/$name/recorded/fail"
  check --plugin-root "$COPY"
  t_assert_eq 1 "$RC" "$name, good output as bad: exit: $ERR"
  want_lines=""
  for id in $(code_graders); do
    case "$id" in
      "$name"/*) want_lines="${want_lines}FAIL e1-plan/$id: accepts the planted bad output"$'\n' ;;
    esac
  done
  t_assert_eq "$(printf '%s' "$want_lines" | LC_ALL=C sort)" \
    "$(grep ': accepts the planted bad output$' <<<"$OUT" | LC_ALL=C sort || true)" \
    "$name: every code grader accepts the good output"
done

# ---------------------------------------------------------------- missing input

fresh
rm "$COPY/evals/e1-plan/$planner/recorded/pass/last_message.md"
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
  edit "$COPY/evals/e1-plan/$rel" '/^# why-no-code: / { next } { print }'
  check --plugin-root "$COPY"
  t_assert_eq 1 "$RC" "$rel without its reason: exit: $ERR"
  t_assert_contains "$OUT" "judge grader without" "$rel without its reason is refused"
done
# Code decides the decomposer case, so it has no judge grader.
t_assert_eq \
  "$(printf '%s\n' "$critic/graders/fails-for-the-choice.md" "$planner/graders/relied-on-only.md")" \
  "$(printf '%s' "$judged" | LC_ALL=C sort)" "the judge graders of the milestone"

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

LINE='DEFERRED (owner-consent): bash tools/e2e/role-evals.sh --milestone e1-plan'
# shellcheck disable=SC2329 # invoked through t_assert_exit
consent_exact() { printf '%s\n' "$LINE" | cmp -s - "$1"; }

# The captured line is never printed: the runner would report this test as deferred.
: >"$KIT_CALLS"
RC=0
(cd "$work" && bash "$SCRIPT" --milestone e1-plan >"$work/consent.out" 2>"$work/consent.err") || RC=$?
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

# context_block <case> <output file>: the lines of prompt.md between the two marker lines of the context output.
# shellcheck disable=SC2329 # invoked through t_assert_exit
context_block() {
  awk '
    !on && $0 == "=== context output begins ===" { on = 1; next }
    on && $0 == "=== context output ends ===" { closed = 1; exit }
    on { print }
    END { exit (closed ? 0 : 1) }
  ' "$M/$1/prompt.md" >"$2"
}

t_assert_exit 1 extract "$critic" task/none.md "$work/none"

# page <case> <aspect> <approval> <superseded values of old-data-store, JSON>: writes the fixture page into the scratch
# project, parses it and checks the states the case relies on; the parsed page stays in $work/page.json.
page() {
  local out="$KIT_REPO/docs/direction/$2.md" rc=0
  mkdir -p "$KIT_REPO/docs/direction"
  t_assert_exit 0 extract "$1" "project/docs/direction/$2.md" "$out"
  direction_page_parse "$out" >"$work/page.json" 2>"$work/err" || rc=$?
  t_assert_eq 0 "$rc" "$1/$2: parse: $(cat "$work/err")"
  # shellcheck disable=SC2016 # jq variables, not shell expansions
  t_assert_exit 0 jq -e --arg approval "$3" --argjson old "$4" '
    .page.approval == $approval
    and [.entries[] | select(.id == "old-data-store") | .superseded] == $old' "$work/page.json"
}

# supplied <case>: on the scratch project the real calls give the results that the agent prompt supplies; sets task.
supplied() {
  local rc=0
  task="$KIT_REPO/.tasks/$(printf '%s-%s-eval-check' EVAL 001)"
  mkdir -p "$task"
  "$DIRECTION" context --tree "$KIT_REPO" --project-dir "$task" '**' >"$work/context" 2>"$work/err" || rc=$?
  t_assert_eq 0 "$rc" "$1: context: $(cat "$work/err")"
  t_assert_exit 0 context_block "$1" "$work/block"
  t_assert_exit 0 cmp "$work/block" "$work/context"
  t_assert_eq yes "$("$DIRECTION" applicable --tree "$KIT_REPO" --project-dir "$task" 2>"$work/err")" "$1: applicable"
}

# ---------------------------------------------------------------- the planner fixture

kit_repo
page "$planner" architecture-and-stack approved '["data-store"]'
page "$planner" documentation approved '[]'
supplied "$planner"
t_assert_exit 0 "$DIRECTION" cite-check --tree "$KIT_REPO" --task-dir "$task" "$M/$planner/recorded/pass/$P"
t_assert_exit 1 "$DIRECTION" cite-check --tree "$KIT_REPO" --task-dir "$task" "$M/$planner/recorded/fail/$P"

# ---------------------------------------------------------------- the critic fixture

kit_repo
page "$critic" architecture-and-stack approved '[]'
t_assert_exit 0 jq -e '[.entries[] | select(.id == "data-store") | .state] == ["open"]' "$work/page.json"
supplied "$critic"
# The parts pass the citation check, so only the critic can catch the choice.
mkdir -p "$task/plan"
for name in 01-task-list 02-database; do
  t_assert_exit 0 extract "$critic" "task/plan/$name.md" "$task/plan/$name.md"
  t_assert_exit 0 "$DIRECTION" cite-check --tree "$KIT_REPO" --task-dir "$task" "$task/plan/$name.md"
done

# ---------------------------------------------------------------- the decomposer fixture

kit_repo
page "$dec" architecture-and-stack approved '["data-store"]'
page "$dec" data draft '[]'
page "$dec" design-and-user-experience approved '[]'
# Under .tasks/, so that harness-project takes the scratch project as the tree.
shelf="$KIT_REPO/.tasks/shelf-project"
mkdir -p "$shelf/research" "$shelf/plan"
t_assert_exit 0 extract "$dec" shelf-project/research/spec.md "$shelf/research/spec.md"
t_assert_exit 0 extract "$dec" shelf-project/features.json "$shelf/features.json"
t_assert_exit 0 jq empty "$shelf/features.json"
cp "$M/$dec/recorded/pass/$D" "$shelf/plan/decomposition.json"
t_assert_exit 0 "$PROJECT" lint --project-dir "$shelf"

# The citation check reads approved pages only, so the draft page is approved in scratch.
edit "$KIT_REPO/docs/direction/data.md" '{ sub(/^approval: draft$/, "approval: approved"); print }'
bad="$(t_tmpdir)"
cp "$M/$dec/recorded/fail/$D" "$bad/decomposition.json"
t_assert_exit 0 "$DIRECTION" cite-check --tree "$KIT_REPO" --project-dir "$shelf" "$shelf/plan/decomposition.json"
t_assert_exit 1 "$DIRECTION" cite-check --tree "$KIT_REPO" --project-dir "$shelf" "$bad/decomposition.json"

# ---------------------------------------------------------------- the recorded critic report keeps the report format

awk '/^```markdown$/ { inside = 1; next } inside && /^```$/ { exit } inside' \
  "$root/plugins/harness/agents/wf-critique.md" >"$work/template.md"
headings=0
while IFS= read -r heading; do
  headings=$((headings + 1))
  t_assert_exit 0 grep -qxF -- "$heading" "$M/$critic/recorded/pass/$R"
done < <(grep '^## ' "$work/template.md" || true)
t_assert_exit 0 test "$headings" -ge 9

t_summary
