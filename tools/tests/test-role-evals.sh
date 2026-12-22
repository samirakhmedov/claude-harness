#!/usr/bin/env bash
set -euo pipefail
# Offline tests for tools/e2e/role-evals.sh: the DEFERRED consent stop, the rehearsal and the live run against
# a stub claude, the refusals, the USD ledger and the offline grader check. `claude` is the kit stub or a local
# stub that writes a result file; `curl` and `wget` are the kit stubs. No case makes a model call or a network
# call, starts the host's real claude, or runs `claude plugin eval`.
# Never touched: the real home directory, a real project task directory and the repository files; every write
# goes to a directory of t_tmpdir.

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
. "$here/fixtures/direction/kit/kit.sh"

SCRIPT="$root/tools/e2e/role-evals.sh"
FX="$here/fixtures/role-evals/plugin"
VERIFY="$root/plugins/harness/bin/harness-verify"

kit_stubs
work="$(t_tmpdir)"
work="$(cd "$work" && pwd -P)"
unset STUB_RC STUB_NO_RESULT
export HOME="$work/home"
export HARNESS_HOME="$work/hh"
mkdir -p "$HOME" "$HARNESS_HOME"
for name in claude curl wget; do
  t_assert_eq "$KIT_DIR/stubs/$name" "$(command -v "$name")" "$name resolves to the kit stub"
done

# Plugin roots under the scratch directory: the repository path itself may or may not hold .worktrees.
cp -R "$FX" "$work/plugin"
mkdir -p "$work/.worktrees/x"
cp -R "$FX" "$work/.worktrees/x/plugin"

# ---------------------------------------------------------------- helpers

RC=0
OUT=""
ERR=""
# run [args...]: the script with exactly these arguments, from the scratch directory; sets RC, OUT and ERR.
run() {
  RC=0
  OUT="$(cd "$work" && bash "$SCRIPT" "$@" 2>"$work/err")" || RC=$?
  ERR="$(cat "$work/err")"
}
# mkpt <name> [owner line]: a project task directory; the answers file exists only when a line is given.
mkpt() {
  local d="$work/pt/$1"
  mkdir -p "$d/research"
  if [ $# -ge 2 ]; then printf '# Owner answers\n\n%s\n' "$2" >"$d/research/answers.md"; fi
  printf '%s\n' "$d"
}
# rehearsed <task dir>: a rehearsal log that ends with the pass line
rehearsed() {
  mkdir -p "$1/execution/role-evals"
  printf 'REHEARSAL-PASS\n' >>"$1/execution/role-evals/rehearsal.log"
}
# The call record is emptied between cases; every line is kept in all-calls for the last check.
reset_calls() {
  cat "$KIT_CALLS" >>"$work/all-calls"
  : >"$KIT_CALLS"
}
calls() { awk 'END { print NR }' "$KIT_CALLS"; }
listing() { find "$1" | LC_ALL=C sort; }
line_of() { awk -v n="$2" 'NR == n' "$1" 2>/dev/null || true; }
exists() { if [ -e "$1" ]; then echo 1; else echo 0; fi; }

# ---------------------------------------------------------------- case: every DEFERRED path

# deferred_case <label> <task dir or empty> [script args...]: exit 1, one lint-clean line, nothing written or called
deferred_case() {
  local label="$1" td="$2" before="" lrc=0 lintout
  shift 2
  if [ -n "$td" ]; then before="$(listing "$td")"; fi
  run "$@"
  t_assert_eq 1 "$RC" "$label: exit: $ERR"
  t_assert_eq 1 "$(printf '%s\n' "$OUT" | awk 'END { print NR }')" "$label: stdout holds exactly one line"
  case "$OUT" in
    "DEFERRED (owner-consent): bash tools/e2e/role-evals.sh"*) t_assert_eq ok ok "$label: DEFERRED line shape" ;;
    *) t_assert_eq "DEFERRED (owner-consent): bash tools/e2e/role-evals.sh ..." "$OUT" "$label: DEFERRED line shape" ;;
  esac
  printf '%s\n' "$OUT" >"$work/deferred-$label.md"
  lintout="$("$VERIFY" deferred-lint "$work/deferred-$label.md" 2>&1)" || lrc=$?
  t_assert_eq 0 "$lrc" "$label: deferred-lint exit ($lintout)"
  t_assert_eq 0 "$(calls)" "$label: no claude call"
  t_assert_contains "$ERR" "LIVE-ROLE-EVALS" "$label: stderr names the cause"
  if [ -n "$td" ]; then t_assert_eq "$before" "$(listing "$td")" "$label: no file created under the task directory"; fi
}

deferred_case no-task-dir "" --milestone e1-research
t_assert_eq "DEFERRED (owner-consent): bash tools/e2e/role-evals.sh --milestone e1-research" "$OUT" \
  "the bare call prints the command byte for byte"

# consent_case <label> <task dir>: a DEFERRED case on a task directory and the scratch plugin root
consent_case() {
  deferred_case "$1" "$2" --milestone good --task-dir "$2" --plugin-root "$work/plugin"
}
consent_case no-answers "$(mkpt d-noanswers)"
consent_case no-line "$(mkpt d-noline 'nothing about live calls here')"
consent_case mid-line "$(mkpt d-midline '- owner: LIVE-ROLE-EVALS: usd=5')"
consent_case word-none "$(mkpt d-none 'LIVE-ROLE-EVALS: none')"
consent_case zero-usd "$(mkpt d-zero 'LIVE-ROLE-EVALS: usd=0')"
td="$(mkpt d-rehearse 'LIVE-ROLE-EVALS: none')"
deferred_case rehearse-form "$td" --milestone good --task-dir "$td" --plugin-root "$work/plugin" --rehearse
t_assert_contains "$OUT" " --rehearse" "the rehearsal form of the DEFERRED line keeps --rehearse"
td="$(mkpt d-worktree 'nothing about live calls here')"
deferred_case worktree-root "$td" --milestone good --task-dir "$td" --plugin-root "$work/.worktrees/x/plugin"

# ---------------------------------------------------------------- the live stub

mkdir -p "$work/bin"
cat >"$work/bin/claude" <<'STUBEOF'
#!/bin/sh
printf '%s\n' "$*" >>"${KIT_CALLS:?}"
out=""
prev=""
for a in "$@"; do
  if [ "$prev" = --output-dir ]; then out="$a"; fi
  prev="$a"
done
# The ledger as it stands during the call: two directory levels above the run directory.
if [ -n "$out" ] && [ -f "$out/../../budget.tsv" ]; then
  cp "$out/../../budget.tsv" "${STUB_LEDGER:?}"
fi
if [ "${STUB_NO_RESULT:-0}" != 1 ] && [ -n "$out" ]; then
  mkdir -p "$out"
  printf '{"schemaVersion":1,"costUsd":1.5,"partial":false}\n' >"$out/aggregate-result.json"
fi
exit "${STUB_RC:-0}"
STUBEOF
chmod +x "$work/bin/claude"
PATH="$work/bin:$PATH"
export PATH
export STUB_LEDGER="$work/ledger-at-call"
t_assert_eq "$work/bin/claude" "$(command -v claude)" "the live stub claude wins over the kit stub"

# taken_before_call <label>: the last ledger row the stub saw has neither a cost nor an exit code yet
taken_before_call() {
  local row
  row="$(tail -n 1 "$STUB_LEDGER" 2>/dev/null || true)"
  t_assert_eq "$(printf '\t-\t-')" "${row: -4}" "$1: the row is written before the call, without a cost: [$row]"
  rm -f "$STUB_LEDGER"
}

# ---------------------------------------------------------------- case: consent, rehearsal, live run

line='LIVE-ROLE-EVALS: usd=5'
td="$(mkpt happy "$line")"
ledger="$td/execution/role-evals/budget.tsv"
reset_calls
run --milestone good --task-dir "$td" --plugin-root "$work/plugin" --rehearse
t_assert_eq 0 "$RC" "rehearsal exit: $ERR"
t_assert_eq "REHEARSAL-PASS" "$(tail -n 1 "$td/execution/role-evals/rehearsal.log")" "rehearsal log last line"
t_assert_eq 0 "$(exists "$ledger")" "the rehearsal writes no row in the real ledger"
t_assert_eq 0 "$(calls)" "the rehearsal does not call the claude on PATH"

run --milestone good --task-dir "$td" --plugin-root "$work/plugin"
t_assert_eq 0 "$RC" "live run exit: $ERR"
t_assert_eq "OWNER-LINE: $line" "${OUT%%$'\n'*}" "first stdout line is the owner line"
t_assert_eq 1 "$(calls)" "one claude call"
call="$(line_of "$KIT_CALLS" 1)"
t_assert_contains "$call" "plugin eval $work/plugin " "the call is plugin eval on the plugin root"
t_assert_contains "$call" " --no-publish " "the call keeps the report local"
t_assert_contains "$call" " --max-cost-usd 5.0000 " "the whole budget is the cap of the first run"
t_assert_contains "$call" " --output-dir $td/execution/role-evals/good/run-1 " "the output goes to the task directory"
t_assert_contains "$call" " --eval-dir evals/good " "the milestone selects the eval directory"
t_assert_eq "$(printf 'good\t1\t5.0000\t1.5\t0')" "$(cat "$ledger")" "the ledger row holds the cost"
taken_before_call "first live run"

reset_calls
run --milestone good --task-dir "$td" --plugin-root "$work/plugin"
t_assert_eq 0 "$RC" "second live run exit: $ERR"
t_assert_contains "$(line_of "$KIT_CALLS" 1)" " --max-cost-usd 3.5000 " "the second run gets what is left"
t_assert_eq "$(printf 'good\t2\t3.5000\t1.5\t0')" "$(line_of "$ledger" 2)" "row of the second run"
taken_before_call "second live run"

# ---------------------------------------------------------------- case: refusals with consent

# refused_case <label> <exit> <stderr text> [script args...]: the refusal, and no claude call
refused_case() {
  local label="$1" want="$2" text="$3"
  shift 3
  reset_calls
  run "$@"
  t_assert_eq "$want" "$RC" "$label: exit: $ERR"
  t_assert_contains "$ERR" "$text" "$label: stderr message"
  t_assert_eq 0 "$(calls)" "$label: no claude call"
}
# refused_run <label> <stderr text> <task dir> [plugin root] [milestone]
refused_run() {
  refused_case "$1" 1 "$2" --milestone "${5:-good}" --task-dir "$3" --plugin-root "${4:-$work/plugin}"
}

td="$(mkpt r-norehearsal "$line")"
refused_run no-rehearsal "no rehearsal pass line" "$td"

td="$(mkpt r-failed "$line")"
rehearsed "$td"
printf 'REHEARSAL-FAIL\n' >>"$td/execution/role-evals/rehearsal.log"
refused_run failed-rehearsal "no rehearsal pass line" "$td"

td="$(mkpt r-spent "$line")"
rehearsed "$td"
printf 'good\t1\t5\t5\t0\n' >"$td/execution/role-evals/budget.tsv"
refused_run spent-budget "less than 0.05 USD left" "$td"
t_assert_eq "$(printf 'good\t1\t5\t5\t0')" "$(cat "$td/execution/role-evals/budget.tsv")" "a refusal adds no row"

td="$(mkpt r-nocost "$line")"
rehearsed "$td"
printf 'good\t1\t5\t-\t-\n' >"$td/execution/role-evals/budget.tsv"
refused_run row-without-cost "less than 0.05 USD left" "$td"

td="$(mkpt r-worktree "$line")"
rehearsed "$td"
refused_run worktree-root "resolves under a .worktrees directory" "$td" "$work/.worktrees/x/plugin"

td="$(mkpt r-relative "$line")"
rehearsed "$td"
refused_run relative-root "is not an absolute path" "$td" plugin

# Refused on the text of the path alone, so the directory does not have to exist.
refused_run secret-task-dir "--task-dir names a secret path" "$work/pt/.ssh/task"

td="$(mkpt r-lax "$line")"
rehearsed "$td"
refused_run failing-checker "the offline check of milestone lax-grader failed" "$td" "" lax-grader

refused_case no-arguments 2 "--milestone is required"

# Another spelling of .worktrees: the same directory on a case-insensitive file system, an absent one
# otherwise, so only the exit code and the missing call are asserted.
td="$(mkpt r-worktree-case "$line")"
rehearsed "$td"
reset_calls
run --milestone good --task-dir "$td" --plugin-root "$work/.WORKTREES/x/plugin"
t_assert_eq 1 "$RC" "worktree-root-case: exit: $ERR"
t_assert_eq 0 "$(calls)" "worktree-root-case: no claude call"

# ---------------------------------------------------------------- case: damaged ledgers

# damaged <label> <ledger text with backslash escapes> <reason>: refused, no call, the ledger bytes unchanged
damaged() {
  local td led same=0
  td="$(mkpt "$1" "$line")"
  rehearsed "$td"
  led="$td/execution/role-evals/budget.tsv"
  printf '%b' "$2" >"$led"
  cp "$led" "$work/$1.before"
  refused_run "$1" "role-evals: refused: damaged ledger $led: $3" "$td"
  cmp -s "$work/$1.before" "$led" || same=$?
  t_assert_eq 0 "$same" "$1: the ledger bytes are unchanged"
}

bad_number="a row has a cap that is not a non-negative number, or a cost that is neither a non-negative number nor -"
damaged l-no-newline 'good\t1\t5.0000\t4.0\t0' "no final newline"
damaged l-spaces 'good 1 5.0000 5.0 0\n' "a row does not have exactly five tab-separated fields"
damaged l-comma-cap 'good\t1\t4,0\t1.0\t0\n' "$bad_number"
damaged l-comma-cost 'good\t1\t5.0000\t4,0\t0\n' "$bad_number"

# ---------------------------------------------------------------- case: failed runs and row numbering

# live <task dir>: a live run of the good milestone on the scratch plugin root, with an empty call record
live() {
  reset_calls
  run --milestone good --task-dir "$1" --plugin-root "$work/plugin"
}

td="$(mkpt f-exit "$line")"
rehearsed "$td"
export STUB_RC=2
live "$td"
unset STUB_RC
t_assert_eq 1 "$RC" "a failing eval run makes the script exit 1: $ERR"
t_assert_contains "$ERR" "claude plugin eval exited 2" "the exit code of claude is named"
t_assert_eq 1 "$(calls)" "the failing run was called once"
t_assert_eq "$(printf 'good\t1\t5.0000\t1.5\t2')" "$(cat "$td/execution/role-evals/budget.tsv")" "row of the failing run"

td="$(mkpt f-noresult "$line")"
rehearsed "$td"
export STUB_NO_RESULT=1
live "$td"
unset STUB_NO_RESULT
t_assert_eq 1 "$RC" "a run without a result file makes the script exit 1: $ERR"
t_assert_contains "$ERR" "no aggregate-result.json" "the missing result file is named"
t_assert_eq 1 "$(calls)" "the run without a result was called once"
t_assert_eq "$(printf 'good\t1\t5.0000\t-\t0')" "$(cat "$td/execution/role-evals/budget.tsv")" "the cost stays -"
refused_run after-no-result "less than 0.05 USD left" "$td"

td="$(mkpt f-reuse "$line")"
rehearsed "$td"
ledger="$td/execution/role-evals/budget.tsv"
printf 'good\t1\t5.0000\t4.0\t0\n' >"$ledger"
live "$td"
t_assert_eq 0 "$RC" "run on a ledger with a row and no run directory: $ERR"
t_assert_eq "$(printf 'good\t1\t5.0000\t4.0\t0')" "$(line_of "$ledger" 1)" "the earlier row is unchanged"
t_assert_eq "$(printf 'good\t2\t1.0000\t1.5\t0')" "$(line_of "$ledger" 2)" "the new row has run 2"

# ---------------------------------------------------------------- case: offline check of the fixtures

reset_calls

# check <milestone> <plugin root>
check() { run --check --milestone "$1" --plugin-root "$2"; }

check good "$FX"
t_assert_eq 0 "$RC" "good passes on the repository fixture: $OUT $ERR"
t_assert_eq "PASS good/writer-note" "$OUT" "one PASS line per case"
check good "$work/.worktrees/x/plugin"
t_assert_eq 0 "$RC" "good passes under a .worktrees plugin root: $OUT $ERR"
check no-bad-output "$FX"
t_assert_eq 1 "$RC" "a case without a planted bad output fails"
t_assert_contains "$OUT" "FAIL no-bad-output/writer-note: missing recorded/fail/last_message.md"
check lax-grader "$FX"
t_assert_eq 1 "$RC" "a grader that accepts the bad output fails"
t_assert_contains "$OUT" "FAIL lax-grader/writer-note/says-done: accepts the planted bad output"
check judge-no-reason "$FX"
t_assert_eq 1 "$RC" "a judge grader without a reason fails"
t_assert_contains "$OUT" 'FAIL judge-no-reason/writer-note/tone: judge grader without a "# why-no-code:" reason'
check absent "$FX"
t_assert_eq 2 "$RC" "an absent milestone is a missing input: $ERR"

# ---------------------------------------------------------------- case: one planted fault per scratch copy

# scratch <name>: a plugin root with its own copy of the good milestone; prints the case directory
scratch() {
  local d="$work/chk/$1"
  mkdir -p "$d/evals"
  cp -R "$FX/evals/good" "$d/evals/good"
  printf '%s\n' "$d/evals/good/writer-note"
}
# fault <name> <text>: the check of that scratch copy exits 1 and says the text
fault() {
  check good "$work/chk/$1"
  t_assert_eq 1 "$RC" "$1: exit: $OUT $ERR"
  t_assert_contains "$OUT" "$2" "$1: reason"
}
# front <file> <frontmatter line>...: replaces the file with a frontmatter block and no body
front() {
  local f="$1"
  shift
  {
    printf '%s\n' '---'
    printf '%s\n' "$@"
    printf '%s\n' '---'
  } >"$f"
}

c="$(scratch no-trace)"
rm "$c/recorded/fail/trace.jsonl"
fault no-trace "missing recorded/fail/trace.jsonl"

c="$(scratch inline-flag)"
front "$c/graders/says-done.md" 'type: regex' "pattern: '(?i)done'"
fault inline-flag "unsupported regex"

c="$(scratch grader-key)"
front "$c/graders/says-done.md" 'type: regex' "pattern: '^DONE'" 'reason: x'
fault grader-key "unknown frontmatter key: reason"

c="$(scratch link)"
ln -s prompt.md "$c/link.md"
fault link "symbolic link: link.md"

c="$(scratch judge-only)"
for g in "$c"/graders/*.md; do
  case "$g" in
    */tone.md) ;;
    *) rm "$g" ;;
  esac
done
fault judge-only "no computed grader"

c="$(scratch broken-trace)"
printf '{broken\n' >>"$c/recorded/pass/trace.jsonl"
check good "$work/chk/broken-trace"
t_assert_eq 1 "$RC" "broken-trace: exit: $OUT $ERR"

c="$(scratch no-prompt)"
rm "$c/prompt.md"
fault no-prompt "no prompt.md"

c="$(scratch extra-bullets)"
printf '%s\n' '- a' '- b' '- c' >>"$c/recorded/fail/last_message.md"
fault extra-bullets "two-bullets: accepts the planted bad output"

c="$(scratch poor-pass)"
printf 'nothing here\n' >"$c/recorded/pass/last_message.md"
fault poor-pass "refuses the recorded good output"

c="$(scratch secret-name)"
# The name is split so that no source line spells the directory.
mkdir "$c/sec""rets"
fault secret-name "secret file name"

c="$(scratch prompt-key)"
front "$c/prompt.md" 'max_turns: 10' 'bogus: 1'
printf '\nRead brief.md and write note.md.\n' >>"$c/prompt.md"
fault prompt-key "unknown frontmatter key: bogus"

c="$(scratch empty-body)"
front "$c/prompt.md" 'max_turns: 10'
fault empty-body "empty prompt.md body"

c="$(scratch yaml-graders)"
printf 'schema_version: "1.1"\nname: writer-note\ngraders: []\n' >"$c/case.yaml"
fault yaml-graders "graders key in case.yaml"

c="$(scratch yaml-graders-flow)"
printf '{schema_version: "1.1", name: writer-note, graders: []}\n' >"$c/case.yaml"
fault yaml-graders-flow "graders key in case.yaml"

c="$(scratch yaml-graders-indented)"
printf '  schema_version: "1.1"\n  name: writer-note\n  graders: []\n' >"$c/case.yaml"
fault yaml-graders-indented "graders key in case.yaml"

c="$(scratch case-name)"
mv "$c" "${c%/*}/writer"
fault case-name "bad case name"

c="$(scratch open-repeat)"
front "$c/graders/says-done.md" 'type: regex' "pattern: 'DONE{,3}'"
fault open-repeat "unsupported regex"

c="$(scratch mock-target)"
front "$c/graders/says-done.md" 'type: regex' "pattern: 'DONE'" 'target: mock_calls'
fault mock-target "unsupported target: mock_calls"

# The positive pair of the faults: "$" without flag m matches before the final newline of the message.
c="$(scratch end-anchor)"
front "$c/graders/says-done.md" 'type: regex' "pattern: 'note\.md\$'"
check good "$work/chk/end-anchor"
t_assert_eq 0 "$RC" "end-anchor: a changed scratch copy still passes: $OUT $ERR"

# ---------------------------------------------------------------- case: python3 is absent

mkdir -p "$work/nopy"
for name in bash cat grep awk sed tr mkdir dirname head tail; do
  ln -s "$(command -v "$name")" "$work/nopy/$name"
done
RC=0
OUT="$(env PATH="$work/nopy" bash "$SCRIPT" --check --milestone good --plugin-root "$FX" 2>"$work/err")" || RC=$?
ERR="$(cat "$work/err")"
t_assert_eq 3 "$RC" "without python3 the check is DEFERRED: $OUT $ERR"
case "$OUT" in
  "DEFERRED (tool-absent:python3): bash tools/e2e/role-evals.sh --check"*) t_assert_eq ok ok "DEFERRED tool-absent line" ;;
  *) t_assert_eq "DEFERRED (tool-absent:python3): bash tools/e2e/role-evals.sh --check ..." "$OUT" "DEFERRED tool-absent line" ;;
esac

# ---------------------------------------------------------------- no call from the checks, no network

t_assert_eq 0 "$(calls)" "no --check case calls claude, curl or wget"
reset_calls
t_assert_eq 0 "$(grep -cE '^(curl|wget)' "$work/all-calls" || true)" "no curl or wget call in the whole test"

t_summary
