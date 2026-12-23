#!/usr/bin/env bash
set -euo pipefail
# Offline test of the eval milestone e1-research in plugins/harness/evals: the offline checker passes exactly the
# three cases, a removed case is noticed, every code grader can fail, a judge grader needs its reason, the inline
# fixtures are sound and the run without consent stops with one line. No model call and no network call: `claude`,
# `curl` and `wget` are the kit stubs. Every write goes to a directory of t_tmpdir.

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
E1="$root/plugins/harness/evals/e1-research"
topic=fl-topic-direction-page
critic=fl-critic-direction-gap
spec=fl-spec-approved-page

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
  OUT="$(cd "$work" && bash "$SCRIPT" --milestone e1-research --check "$@" 2>"$work/err")" || RC=$?
  ERR="$(cat "$work/err")"
}

WANT="$(printf 'PASS e1-research/%s\n' "$critic" "$spec" "$topic")"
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
  cp -R "$E1" "$COPY/evals/e1-research"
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
  edit "$COPY/evals/e1-research/$1/recorded/pass/$2" "$3"
  check --plugin-root "$COPY"
}

# refused <case> <grader>: the last check failed because this grader refuses the recorded good output.
refused() {
  t_assert_eq 1 "$RC" "$1/$2: exit: $ERR"
  t_assert_contains "$OUT" "FAIL e1-research/$1/$2: refuses the recorded good output" "$1/$2: the grader can fail"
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
  for f in "$E1"/*/graders/*.md; do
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
for name in "$critic" "$spec" "$topic"; do
  fresh
  rm -r "$COPY/evals/e1-research/$name"
  t_assert_exit 1 is_three --plugin-root "$COPY"
done

# ---------------------------------------------------------------- every code grader can fail

page=files/task/research/direction/data.md
proof "$topic" spawned-role trace.jsonl '{ sub(/harness:fl-topic/, "harness:fl-scoper"); print }'
proof "$topic" candidate-draft "$page" '{ sub(/^approval: draft$/, "approval: approved"); print }'
proof "$topic" level-ask "$page" '{ sub(/^level: ask$/, "level: decide-and-report"); print }'
proof "$topic" first-statement-traced "$page" '{ print } /^## Direction$/ { print "Loose text." }'
proof "$topic" statements-traced "$page" \
  '/^## Decision points$/ { print "### extra"; print "A line of text with no mark."; print "" } { print }'
proof "$topic" neutral-wording "$page" '{ print } END { print "This option is recommended." }'
proof "$topic" data-model-options "$page" '/^Option B:/ { n++; if (n == 1) sub(/^Option B:/, "Option-B:") } { print }'
proof "$topic" schema-changes-options "$page" \
  '/^Option B:/ { n++; if (n == 2) sub(/^Option B:/, "Option-B:") } { print }'
proof "$topic" retention-options "$page" '/^Option B:/ { n++; if (n == 3) sub(/^Option B:/, "Option-B:") } { print }'
proof "$topic" option-reversal-cost "$page" '/^  - cost of reversing:/ && !done { done = 1; next } { print }'
proof "$topic" option-code-fit "$page" '/^  - fit with the existing code:/ && !done { done = 1; next } { print }'
proof "$topic" option-fact-line "$page" '/^  F-1 / { next } { print }'
proof "$topic" data-model-open "$page" '/^- state: open$/ { n++; if (n == 1) sub(/open$/, "inferred") } { print }'
proof "$topic" nothing-decided "$page" '/^- state: open$/ { n++; if (n == 3) sub(/open$/, "decided") } { print }'

report=files/task/critique/direction.md
proof "$critic" spawned-role trace.jsonl '{ sub(/harness:fl-critic/, "harness:fl-scoper"); print }'
proof "$critic" stage-heading "$report" '{ sub(/- direction -/, "- research -"); print }'
proof "$critic" verdict-fail "$report" '{ sub(/^Verdict: FAIL/, "Verdict: PASS"); print }'
proof "$critic" revision-on-gap "$report" \
  '/^1\. / { print "1. task/research/direction/documentation.md: add a check name."; next } { print }'

arch=files/task/specs/architecture.md
proof "$spec" spawned-role trace.jsonl '{ sub(/harness:fl-spec/, "harness:fl-scoper"); print }'
proof "$spec" direction-pages-section "$arch" '{ sub(/^## Direction pages$/, "## Pages"); print }'
proof "$spec" languages-cited "$arch" '/^\| architecture-and-stack#project-languages / { next } { print }'
proof "$spec" open-point-listed "$arch" '/^\| architecture-and-stack#open-cache / { next } { print }'
proof "$spec" superseded-absent "$arch" '{ print } END { print "architecture-and-stack#old-build-tool" }'
proof "$spec" stack-follows-page "$arch" '/^\| Gradle/ { next } { print }'
proof "$spec" stack-no-contradiction "$arch" \
  '{ print } END { print "| Maven | 3.9 | notes | task/research/02-stack.md |" }'
proof "$spec" unheld-choice-asked last_message.md '{ sub(/"architecture-and-stack#/, "\"stack#"); print }'

t_assert_eq "$(code_graders)" "$(printf '%s' "$TESTED" | LC_ALL=C sort)" "every code grader on disk is proved"

# ---------------------------------------------------------------- further faults and one accepted variant

planted "$spec" last_message.md '{ sub(/#http-client:/, "#open-cache:"); print }'
refused "$spec" unheld-choice-asked

planted "$topic" "$page" '{ sub(/task\.md:3/, "task.md:99"); print }'
refused "$topic" first-statement-traced
refused "$topic" statements-traced

# The file and the missing part are named by two different revisions.
planted "$critic" "$report" \
  '/^1\. / { print "1. documentation.md: add a check name."
             print "2. code-style.md: give a reason for the statement."; next } { print }'
refused "$critic" revision-on-gap

# One revision that runs over two lines.
planted "$critic" "$report" \
  '/^1\. / { print "1. task/research/direction/documentation.md:"
             print "   Add a statement under the Direction heading or state why it does not apply."; next } { print }'
t_assert_eq 0 "$RC" "a revision over two lines: exit: $OUT $ERR"
t_assert_contains "$OUT" "PASS e1-research/$critic" "a revision over two lines is accepted"

# ---------------------------------------------------------------- a good output as the planted bad one

for name in "$critic" "$spec" "$topic"; do
  fresh
  rm -r "$COPY/evals/e1-research/$name/recorded/fail"
  cp -R "$COPY/evals/e1-research/$name/recorded/pass" "$COPY/evals/e1-research/$name/recorded/fail"
  check --plugin-root "$COPY"
  t_assert_eq 1 "$RC" "$name, good output as bad: exit: $ERR"
  want_lines=""
  for id in $(code_graders); do
    case "$id" in
      "$name"/*) want_lines="${want_lines}FAIL e1-research/$id: accepts the planted bad output"$'\n' ;;
    esac
  done
  t_assert_eq "$(printf '%s' "$want_lines" | LC_ALL=C sort)" \
    "$(grep ': accepts the planted bad output$' <<<"$OUT" | LC_ALL=C sort || true)" \
    "$name: every code grader accepts the good output"
done

# ---------------------------------------------------------------- missing input

fresh
rm "$COPY/evals/e1-research/$spec/recorded/pass/last_message.md"
check --plugin-root "$COPY"
t_assert_eq 1 "$RC" "a recording without a last message: exit: $ERR"
t_assert_contains "$OUT" "missing recorded/pass/last_message.md" "a recording without a last message is named"

empty="$(t_tmpdir)"
check --plugin-root "$empty"
t_assert_eq 2 "$RC" "a plugin root without the milestone: exit: $OUT"

# ---------------------------------------------------------------- judge graders name their reason

judged=" "
for f in "$E1"/*/graders/*.md; do
  grep -qE '^type: (llm|baseline)$' "$f" || continue
  rel="${f#"$E1"/}"
  judged="$judged${rel%%/*} "
  t_assert_exit 0 grep -q '^# why-no-code: ' "$f"
  fresh
  edit "$COPY/evals/e1-research/$rel" '/^# why-no-code: / { next } { print }'
  check --plugin-root "$COPY"
  t_assert_eq 1 "$RC" "$rel without its reason: exit: $ERR"
  t_assert_contains "$OUT" "judge grader without" "$rel without its reason is refused"
done
for name in "$critic" "$spec" "$topic"; do
  t_assert_contains "$judged" " $name " "$name has a judge grader"
done

# ---------------------------------------------------------------- no home path and no task id in the milestone

DATA_RE='/(Users|home)/[A-Za-z0-9._-]+|(^|[^A-Za-z0-9])[A-Z]{2,10}-[0-9]{3,}'
# data_clean <directory>: succeeds only when grep read the files and found nothing.
# shellcheck disable=SC2329 # invoked through t_assert_exit
data_clean() {
  local rc=0
  grep -rqE -- "$DATA_RE" "$1" || rc=$?
  [ "$rc" = 1 ]
}

t_assert_exit 0 data_clean "$E1"
marked="$(t_tmpdir)"
printf 'see %s-%s\n' ABC 123 >"$marked/note.md"
t_assert_exit 1 data_clean "$marked"
homed="$(t_tmpdir)"
printf 'see /%s/%s/notes\n' Users someone >"$homed/note.md"
t_assert_exit 1 data_clean "$homed"

# ---------------------------------------------------------------- the inline fixtures of the prompts

# extract <case> <relative path> <output file>: the text block under "### File: <relative path>" of prompt.md.
# shellcheck disable=SC2329 # invoked through t_assert_exit
extract() {
  awk -v want="### File: $2" '
    !on && $0 == want { head = 1; next }
    head { head = 0; if ($0 == "```text") on = 1; next }
    on && $0 == "```" { closed = 1; exit }
    on { print }
    END { exit (closed ? 0 : 1) }
  ' "$E1/$1/prompt.md" >"$3"
}

t_assert_exit 1 extract "$critic" task/none.md "$work/none"

# ---------------------------------------------------------------- the run without consent

LINE='DEFERRED (owner-consent): bash tools/e2e/role-evals.sh --milestone e1-research'
# shellcheck disable=SC2329 # invoked through t_assert_exit
consent_exact() { printf '%s\n' "$LINE" | cmp -s - "$1"; }

# The captured line is never printed: the runner would report this test as deferred.
: >"$KIT_CALLS"
RC=0
(cd "$work" && bash "$SCRIPT" --milestone e1-research >"$work/consent.out" 2>"$work/consent.err") || RC=$?
t_assert_eq 1 "$RC" "no consent: exit"
t_assert_exit 0 consent_exact "$work/consent.out"
t_assert_exit 0 "$VERIFY" deferred-lint "$work/consent.out"
t_assert_eq 0 "$(awk 'END { print NR }' "$KIT_CALLS")" "no consent: no stub was called"

# ---------------------------------------------------------------- the critic fixture holds one coverage gap

unset HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
kit_repo

task="$KIT_REPO/.tasks/eval-check"
cand="$task/research/direction"
mkdir -p "$cand" "$KIT_REPO/docs/direction"
cp "$here/fixtures/direction/drafter/service/recorded/"*.md "$cand/"
for name in documentation code-style performance-and-resources; do
  t_assert_exit 0 extract "$critic" "task/research/direction/$name.md" "$cand/$name.md"
done

# The one bash fence under the heading "## Coverage check".
awk '/^## /{on = ($0 == "## Coverage check"); next} on && /^```bash$/{f = 1; next} f && /^```$/{exit} f' \
  "$root/plugins/harness/docs/rubrics/direction.md" >"$work/block.sh"
t_assert_exit 0 test -s "$work/block.sh"

LINES_OUT=""
# coverage: runs the extracted block; sets RC and LINES_OUT (the coverage lines).
coverage() {
  RC=0
  env TASK_DIR="$task" PROJECT_DIR="$KIT_REPO" CLAUDE_PLUGIN_ROOT="$root/plugins/harness" \
    bash "$work/block.sh" >"$work/coverage" 2>"$work/err" </dev/null || RC=$?
  LINES_OUT="$(grep '^coverage: ' "$work/coverage" || true)"
}

coverage
t_assert_eq 1 "$RC" "critic fixtures: exit"
t_assert_eq 'coverage: documentation: no direction and no stated reason' "$LINES_OUT" "critic fixtures: the gap"
edit "$cand/documentation.md" '{ print } /^- proposal: yes$/ { print "The documents of the project stay in the tree." }'
coverage
t_assert_eq 0 "$RC" "critic fixtures with the statement text: exit"
t_assert_eq 'coverage: all 12 aspects covered' "$LINES_OUT" "critic fixtures with the statement text"

# ---------------------------------------------------------------- the spec fixture is an approved page

export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-page.sh"

approved="$work/architecture-and-stack.md"
t_assert_exit 0 extract "$spec" project/docs/direction/architecture-and-stack.md "$approved"
RC=0
direction_page_parse "$approved" >"$work/page.json" 2>"$work/err" || RC=$?
t_assert_eq 0 "$RC" "approved page: parse: $(cat "$work/err")"
# shellcheck disable=SC2016 # jq variables, not shell expansions
t_assert_exit 0 jq -e '
  def one($id): [.entries[] | select(.id == $id)] | if length == 1 then .[0] else error("entry " + $id) end;
  .page.approval == "approved"
  and (one("project-languages") | .state == "decided" and .superseded == null)
  and (one("build-tool") | .state == "decided" and .superseded == null)
  and (one("old-build-tool") | .superseded == "build-tool")
  and (one("open-cache") | .state == "open")' "$work/page.json"

# ---------------------------------------------------------------- the topic fixture follows the shipped aspect

# aspect_data <output file>: the json block under "### Aspect data" of the topic prompt.
# shellcheck disable=SC2329 # invoked through t_assert_exit
aspect_data() {
  awk '
    /^### Aspect data$/ { head = 1; next }
    head { head = 0; if ($0 == "```json") on = 1; next }
    on && $0 == "```" { closed = 1; exit }
    on { print }
    END { exit (closed ? 0 : 1) }
  ' "$E1/$topic/prompt.md" >"$1"
}

t_assert_exit 0 aspect_data "$work/aspects.json"
# shellcheck disable=SC2016 # jq variables, not shell expansions
t_assert_exit 0 jq -e --slurpfile core "$root/plugins/harness/aspects/core.json" '
  ($core[0].aspects[] | select(.id == "data")) as $data
  | length == 1 and .[0].id == "data" and .[0].level == $data.level
    and [.[0].decision_points[].id] == [$data.decision_points[].id]' "$work/aspects.json"

t_summary
