#!/usr/bin/env bash
# Offline tests for tools/e2e/a40-live.sh: the metered live night of the card loop and its built-in
# rehearsal. The nested `claude` is always a stub (the shared card-loop stub behind a thin wrapper that adds
# claude_code_version), `curl` and `wget` are stubs that log and fail, the scratch HOME and HARNESS_HOME keep
# everything away from the real home directory, so no case makes a model call or a network call and none
# starts the host's real claude. Part one: the scaffold, the rehearsal that passes, the planted classifier
# decision that fails, every DEFERRED path, the rehearsal gate with the create-only-when-absent budget file,
# the refusals and the static checks of the script text. Part two: the budget cases (lower owner numbers,
# the dollar arithmetic, the carry-over of the budget file, an exhausted file, the version check, a launch
# without a result event) and the no-network guard.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"

# The override exists only so a scratch mutant of the script can be run by the acceptance gate.
SCRIPT="${A40_LIVE_SCRIPT:-$root/tools/e2e/a40-live.sh}"
FX="$here/fixtures/cards"
VERIFY="$root/plugins/harness/bin/harness-verify"
work="$(t_tmpdir)"

unset HARNESS_MAX_USD_PER_RUN HARNESS_PROJECT_ROOT HARNESS_RUN_CLOCK_FILE HARNESS_FAKE_NOW HARNESS_SMOKE_CMD HARNESS_PUSH || true
unset HARNESS_CARDS_LANE HARNESS_NIGHT_PID NIGHT_RUN HARNESS_MERGE_INNER HARNESS_PRE_VERIFY_CMD HARNESS_MAIN_BRANCH HARNESS_BOARD_DIR || true
unset HARNESS_CARDS_RUN_DIR HARNESS_CARDS_CLAIMS HARNESS_CARDS_UNTIL_EPOCH WORKTREE TASK_DIR || true
unset HARNESS_RUN_PERMISSION_MODE CLAUDE_CODE_SUBPROCESS_ENV_SCRUB STUB_VERSION STUB_CCV || true
export HOME="$work/home"
export HARNESS_HOME="$work/hh"
mkdir -p "$HOME" "$HARNESS_HOME"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid
export HARNESS_LOCK_WARN=0 HARNESS_LOCK_POLL=0.1

# ---------------------------------------------------------------- scratch plugin root and PATH stubs

# A plugin root under the scratch directory (the repository path itself may contain .worktrees).
mkdir -p "$work/plugin"
cp -R "$FX/plugin/bin" "$work/plugin/bin"
ln -s "$root/plugins/harness/docs" "$work/plugin/docs"
ln -s "$root/plugins/harness/packs" "$work/plugin/packs"

# The thin stub claude comes from the script's own generator, so its text exists once.
mkdir -p "$work/bin"
# shellcheck source=/dev/null
( . "$SCRIPT"; a40_write_rehearsal_stub "$work/bin/claude" )
for stub in curl wget; do
  cat >"$work/bin/$stub" <<STUBEOF
#!/bin/sh
echo "\${0##*/} \$*" >>"$work/net.log"
exit 99
STUBEOF
  chmod +x "$work/bin/$stub"
done
PATH="$work/bin:$FX/bin:$PATH"
export PATH
t_assert_eq "$work/bin/claude" "$(command -v claude)" "the thin stub claude wins over any real claude"

# Per-test environment: every stub location is inside the scratch directory.
mkdir -p "$work/scen" "$work/pf"
export STUB_LOG="$work/stub.log" STUB_SCEN="$work/scen" STUB_ENVLOG="$work/env.log"
export STUB_PBIN="$root/plugins/harness/bin" STUB_PF_LOG="$work/pf.log" STUB_PF_DIR="$work/pf" STUB_NOTIFY_LOG="$work/notify.log"
export HARNESS_RUN_POLL_S=1 HARNESS_RUN_KILL_GRACE_S=2 HARNESS_RUN_RESULT_GRACE_S=1 TZ=UTC

L12='LIVE-CLAUDE-CALLS: p40=12 attempts40=2 usd40=5'
L3='LIVE-CLAUDE-CALLS: p40=3 attempts40=2 usd40=5'

# ---------------------------------------------------------------- helpers

# mkpt <name> [owner line]: a project task directory; the answers file exists only when a line is given.
mkpt() {
  local d="$work/pt/$1"
  mkdir -p "$d/execution"
  if [ $# -ge 2 ]; then
    mkdir -p "$d/research"
    printf '# Owner answers\n\n%s\n' "$2" >"$d/research/answers.md"
  fi
  printf '%s\n' "$d"
}
# rehearsed <pt>: a rehearsal log that ends with the pass line
rehearsed() {
  mkdir -p "$1/execution"
  printf 'REHEARSAL-PASS\n' >>"$1/execution/a40-rehearsal.log"
}
RC=0
OUT=""
ERR=""
CLEAN_STUBS=0
# run_raw <args...>: the script with exactly these arguments; sets RC, OUT, ERR and resets the stub logs.
run_raw() {
  RC=0
  : >"$STUB_LOG"
  : >"$STUB_ENVLOG"
  if [ "$CLEAN_STUBS" = 1 ]; then
    OUT="$(env -u STUB_PBIN -u STUB_PF_LOG -u STUB_PF_DIR -u STUB_NOTIFY_LOG bash "$SCRIPT" "$@" 2>"$work/err")" || RC=$?
  else
    OUT="$(bash "$SCRIPT" "$@" 2>"$work/err")" || RC=$?
  fi
  ERR="$(cat "$work/err")"
}
# run_a40 <pt> [args...]: the script on a project task directory and the scratch plugin root
run_a40() {
  local pt="$1"
  shift
  run_raw --task-dir "$pt" --plugin-root "$work/plugin" "$@"
}
launches() { grep -c '^launch ' "$STUB_LOG" 2>/dev/null || true; }
# flagged <fixed text>: launches whose FLAGS line holds the text
flagged() { grep '^FLAGS=' "$STUB_LOG" | grep -c -e "$1" || true; }
scen() { printf '%s\n' "$2" >"$STUB_SCEN/$1"; }
scen_reset() { rm -f "$STUB_SCEN"/ABC-*; }
first_line() { printf '%s\n' "${1%%$'\n'*}"; }
last_line() { printf '%s\n' "${1##*$'\n'}"; }
log_last() { if [ -f "$1" ]; then tail -n 1 "$1"; fi; }
# has_line <file> <text>: 1 when the file holds the text as one whole line, else 0
has_line() { if grep -qxF -- "$2" "$1" 2>/dev/null; then echo 1; else echo 0; fi; }
jqget() { jq -r "$1" "$2" 2>/dev/null || true; }
# line_count <file>: the number of lines, 0 for a missing file
line_count() { if [ -f "$1" ]; then awk 'END { print NR }' "$1"; else echo 0; fi; }
# count_files <path>...: how many of the paths exist as files
count_files() {
  local c=0 f
  for f in "$@"; do
    if [ -f "$f" ]; then c=$((c + 1)); fi
  done
  echo "$c"
}
# nonempty <file>: 1 when the file exists and has content, else 0
nonempty() { if [ -s "$1" ]; then echo 1; else echo 0; fi; }
# run_dir_of <report>: the run directory named by the RUN-DIR line of the report
run_dir_of() { printf '%s\n' "$1" | awk '$1 == "RUN-DIR" { sub(/^RUN-DIR /, ""); print; exit }'; }
# budget_arg <argv record>: the value after --max-budget-usd, empty when the flag is absent
budget_arg() { awk '$0 == "--max-budget-usd" { getline; print; exit }' "$1" 2>/dev/null || true; }
# num_eq <a> <b>: 1 when both are numbers within 1e-6 of each other, else 0
num_eq() { awk -v a="$1" -v b="$2" 'BEGIN { d = a - b; if (d < 0) d = -d; if (a != "" && b != "" && d < 0.000001) print 1; else print 0 }'; }

# ---------------------------------------------------------------- case: rehearsal that passes

CLEAN_STUBS=1
pt="$(mkpt rehearse "$L12")"
run_a40 "$pt" --rehearse
CLEAN_STUBS=0
t_assert_eq 0 "$RC" "rehearsal exit: $ERR"
first_out="$OUT"
t_assert_eq "RESULT PASS" "$(last_line "$OUT")" "rehearsal report ends with RESULT PASS"
t_assert_eq "REHEARSAL-PASS" "$(log_last "$pt/execution/a40-rehearsal.log")" "rehearsal log last line"
t_assert_eq 3 "$(launches)" "stub launches of the rehearsal"
t_assert_eq 3 "$(flagged '--no-session-persistence')" "every launch carries --no-session-persistence"
t_assert_eq 3 "$(flagged '--max-budget-usd')" "every launch carries --max-budget-usd"
t_assert_eq 1 "$(has_line "$STUB_ENVLOG" 'CLAUDE_CODE_AUTO_MODE_SERVER=0')" "stub env log has CLAUDE_CODE_AUTO_MODE_SERVER=0"
t_assert_eq 1 "$(has_line "$STUB_ENVLOG" 'CLAUDE_CODE_AUTO_MODE_MODEL=claude-nonexistent-model-0')" "stub env log has CLAUDE_CODE_AUTO_MODE_MODEL=claude-nonexistent-model-0"
t_assert_eq 0 "$(test -e "$pt/execution/live-budget.json" && echo 1 || echo 0)" "the rehearsal writes no live-budget.json"
t_assert_eq "OWNER-LINE: $L12" "$(first_line "$OUT")" "first stdout line is the owner line"
t_assert_eq 3 "$(printf '%s\n' "$OUT" | grep -c '^VERSION .* pinned=yes$' || true)" "one pinned VERSION line per launch"
t_assert_eq 0 "$(printf '%s\n' "$OUT" | grep -c 'pinned=no' || true)" "no unpinned VERSION line"
t_assert_contains "$OUT" "REQUESTS attempt=1 count=3 " "REQUESTS line of the report"
t_assert_contains "$OUT" "NIGHT-PASS streams" "the checker passed the streams"

# ---------------------------------------------------------------- case: planted classifier decision

scen ABC-001-first denyclass
pt="$(mkpt classifier "$L12")"
run_a40 "$pt" --rehearse
t_assert_eq 1 "$RC" "a planted classifier decision makes the script fail"
t_assert_contains "$OUT" "NIGHT-FAIL streams/classifier" "the checker names the classifier signal"
t_assert_eq "REHEARSAL-FAIL" "$(log_last "$pt/execution/a40-rehearsal.log")" "failed rehearsal log last line"
t_assert_eq "RESULT FAIL" "$(last_line "$OUT")" "failed report ends with RESULT FAIL"
scen_reset
pt="$(mkpt classifier-clean "$L12")"
run_a40 "$pt" --rehearse
t_assert_eq 0 "$RC" "a clean run in a fresh project directory passes again: $ERR"
t_assert_not_contains "$OUT" "NIGHT-FAIL" "the clean run has no checker failure"
t_assert_eq "REHEARSAL-PASS" "$(log_last "$pt/execution/a40-rehearsal.log")" "clean rehearsal log last line"

# ---------------------------------------------------------------- case: every DEFERRED path

# deferred_case <label> <pt> [extra script args]
deferred_case() {
  local label="$1" pt="$2" rc=0 lintout
  shift 2
  run_a40 "$pt" "$@"
  t_assert_eq 1 "$RC" "$label: exit"
  case "$OUT" in
    *$'\n'*) t_assert_eq "one line" "several lines" "$label: stdout holds exactly one line" ;;
    *) t_assert_eq "one line" "one line" "$label: stdout holds exactly one line" ;;
  esac
  case "$OUT" in
    "DEFERRED (owner-consent): "*) t_assert_eq 1 1 "$label: DEFERRED line shape" ;;
    *) t_assert_eq "DEFERRED (owner-consent): ..." "$OUT" "$label: DEFERRED line shape" ;;
  esac
  t_assert_contains "$OUT" "tools/e2e/a40-live.sh" "$label: the line names the script"
  printf '%s\n' "$OUT" >"$work/deferred-$label.md"
  lintout="$("$VERIFY" deferred-lint "$work/deferred-$label.md" 2>&1)" || rc=$?
  t_assert_eq 0 "$rc" "$label: deferred-lint exit ($lintout)"
  t_assert_eq 0 "$(launches)" "$label: no stub call"
  t_assert_eq 0 "$(wc -c <"$STUB_LOG" | tr -d ' ')" "$label: the stub log is empty"
  t_assert_eq 0 "$(test -e "$pt/execution/live-budget.json" && echo 1 || echo 0)" "$label: no live-budget.json"
  t_assert_contains "$ERR" "LIVE-CLAUDE-CALLS" "$label: stderr names the cause"
}
deferred_case no-answers "$(mkpt d-noanswers)"
deferred_case no-line "$(mkpt d-noline 'nothing about live calls here')"
deferred_case no-p40 "$(mkpt d-nop40 'LIVE-CLAUDE-CALLS: attempts40=2 usd40=5')"
deferred_case no-attempts "$(mkpt d-noattempts 'LIVE-CLAUDE-CALLS: p40=2 usd40=5')"
deferred_case no-usd "$(mkpt d-nousd 'LIVE-CLAUDE-CALLS: p40=2 attempts40=2')"
deferred_case word-none "$(mkpt d-none 'LIVE-CLAUDE-CALLS: none')"
deferred_case mid-line "$(mkpt d-midline '- Q-X owner: LIVE-CLAUDE-CALLS: p40=2 attempts40=3 usd40=5')"
deferred_case rehearse-form "$(mkpt d-rehearse 'LIVE-CLAUDE-CALLS: none')" --rehearse
t_assert_contains "$OUT" " --rehearse" "the rehearsal form of the DEFERRED line keeps --rehearse"
# positive pair: a well-formed owner line is not DEFERRED
pt="$(mkpt d-valid "$L3")"
run_a40 "$pt"
t_assert_not_contains "$OUT" "DEFERRED" "a well-formed owner line is not DEFERRED"
t_assert_eq "OWNER-LINE: $L3" "$(first_line "$OUT")" "a well-formed owner line is echoed"

# ---------------------------------------------------------------- case: rehearsal gate and the budget file

# attempt 1 of a live run needs a rehearsal log whose last line is the pass line
pt="$(mkpt gate "$L3")"
run_a40 "$pt"
t_assert_eq 1 "$RC" "no rehearsal log: refused"
t_assert_eq "OWNER-LINE: $L3" "$OUT" "no rehearsal log: stdout is the owner line only"
t_assert_contains "$ERR" "rehearsal" "no rehearsal log: stderr names the cause"
t_assert_eq 0 "$(launches)" "no rehearsal log: no stub call"
t_assert_eq 0 "$(test -e "$pt/execution/live-budget.json" && echo 1 || echo 0)" "no rehearsal log: no budget file"
printf 'REHEARSAL-FAIL\n' >"$pt/execution/a40-rehearsal.log"
run_a40 "$pt"
t_assert_eq 1 "$RC" "failed rehearsal log: refused"
t_assert_eq 0 "$(launches)" "failed rehearsal log: no stub call"
t_assert_eq 0 "$(test -e "$pt/execution/live-budget.json" && echo 1 || echo 0)" "failed rehearsal log: no budget file"
: >"$pt/execution/a40-rehearsal.log"
run_a40 "$pt"
t_assert_eq 1 "$RC" "empty rehearsal log: refused"
t_assert_eq 0 "$(launches)" "empty rehearsal log: no stub call"
t_assert_eq 0 "$(test -e "$pt/execution/live-budget.json" && echo 1 || echo 0)" "empty rehearsal log: no budget file"
rm -f "$pt/execution/a40-rehearsal.log"

# one real rehearsal writes the log through the script; the live run then proceeds
run_a40 "$pt" --rehearse
t_assert_eq 0 "$RC" "gate rehearsal exit: $ERR"
t_assert_eq "REHEARSAL-PASS" "$(log_last "$pt/execution/a40-rehearsal.log")" "the script wrote the pass line"
run_a40 "$pt"
t_assert_eq 0 "$RC" "live attempt 1 after the rehearsal: $ERR"
t_assert_eq "RESULT PASS" "$(last_line "$OUT")" "live attempt 1 report ends with RESULT PASS"
t_assert_eq 3 "$(launches)" "live attempt 1 launches"
t_assert_eq 3 "$(flagged '--no-session-persistence')" "live attempt: every launch carries --no-session-persistence"
bf="$pt/execution/live-budget.json"
t_assert_eq 6 "$(jqget '.attempts_allowed' "$bf")" "attempts_allowed is attempts40 times p40"
t_assert_eq 1 "$(jqget '.hosts | length' "$bf")" "one host counter"
t_assert_eq 6 "$(jqget '.attempts_used + (.hosts | add)' "$bf")" "the host counter started at 6 and the take lowered it"
t_assert_eq 3 "$(jqget '.attempts_used' "$bf")" "three requests were taken"
rc=0
"$VERIFY" budget "$pt" >"$work/budget.out" 2>&1 || rc=$?
t_assert_eq 0 "$rc" "harness-verify budget after attempt 1: $(cat "$work/budget.out")"

# a second invocation never recreates the file: a planted key survives, the owner numbers stay
src1="$(jqget '.source' "$bf")"
jq '. + {marker: "planted"}' "$bf" >"$work/budget.tmp"
cat "$work/budget.tmp" >"$bf"
run_a40 "$pt"
t_assert_eq 0 "$RC" "live attempt 2: $ERR"
t_assert_contains "$OUT" "ATTEMPT 2 of 2" "the second invocation is attempt 2"
t_assert_eq "planted" "$(jqget '.marker' "$bf")" "the budget file was not recreated"
t_assert_eq 6 "$(jqget '.attempts_allowed' "$bf")" "attempts_allowed is unchanged"
t_assert_eq "$src1" "$(jqget '.source' "$bf")" "source is unchanged"
t_assert_eq 6 "$(jqget '.attempts_used + (.hosts | add)' "$bf")" "the counters only moved through budget-take"
rc=0
"$VERIFY" budget "$pt" >"$work/budget.out" 2>&1 || rc=$?
t_assert_eq 0 "$rc" "harness-verify budget after attempt 2: $(cat "$work/budget.out")"

# ---------------------------------------------------------------- case: refusals

# secret, worktree and usage refusals leave stdout empty and call no stub
pt="$(mkpt refuse "$L3")"
rehearsed "$pt"
mkdir -p "$work/.worktrees/x/plugin"
run_raw --task-dir "$pt" --plugin-root "$work/.worktrees/x/plugin"
t_assert_eq 1 "$RC" "a plugin root under .worktrees: exit"
t_assert_contains "$ERR" ".worktrees" "a plugin root under .worktrees: message"
t_assert_eq "" "$OUT" "a plugin root under .worktrees: stdout is empty"
t_assert_eq 0 "$(launches)" "a plugin root under .worktrees: no stub call"
run_raw --task-dir "$pt" --plugin-root "plugin"
t_assert_eq 1 "$RC" "a relative plugin root: exit"
t_assert_contains "$ERR" "absolute" "a relative plugin root: message"
t_assert_eq "" "$OUT" "a relative plugin root: stdout is empty"
t_assert_eq 0 "$(launches)" "a relative plugin root: no stub call"
run_raw --task-dir "$work/pt/.ssh/refuse" --plugin-root "$work/plugin"
t_assert_eq 1 "$RC" "a .ssh task directory: exit"
t_assert_contains "$ERR" "secret path" "a .ssh task directory is refused on the path text, unread"
t_assert_eq "" "$OUT" "a .ssh task directory: stdout is empty"
t_assert_eq 0 "$(launches)" "a .ssh task directory: no stub call"
run_raw
t_assert_eq 2 "$RC" "no arguments: usage exit"
t_assert_eq "" "$OUT" "no arguments: stdout is empty"
t_assert_eq 0 "$(launches)" "no arguments: no stub call"
# positive pair: the same task directory with a good plugin root gets past every refusal above
run_a40 "$pt"
t_assert_eq "OWNER-LINE: $L3" "$(first_line "$OUT")" "valid arguments reach the owner line"

# refusals after the owner line leave exactly the owner line on stdout
pt="$(mkpt attempts-beyond 'LIVE-CLAUDE-CALLS: p40=2 attempts40=1 usd40=5')"
rehearsed "$pt"
printf 'x\n' >"$pt/execution/a40-attempt-1-calls.txt"
run_a40 "$pt"
t_assert_eq 1 "$RC" "attempt beyond attempts40: exit"
t_assert_eq "OWNER-LINE: LIVE-CLAUDE-CALLS: p40=2 attempts40=1 usd40=5" "$OUT" "attempt refusal: stdout is the owner line only"
t_assert_contains "$ERR" "beyond" "attempt refusal: message"
t_assert_eq 0 "$(launches)" "attempt refusal: no stub call"
pt="$(mkpt no-rehearsal "$L3")"
run_a40 "$pt"
t_assert_eq 1 "$RC" "rehearsal-log refusal: exit"
t_assert_eq "OWNER-LINE: $L3" "$OUT" "rehearsal-log refusal: stdout is the owner line only"
pt="$(mkpt exhausted "$L3")"
rehearsed "$pt"
jq -n '{hosts: {"claude-cli": 0}, attempts_allowed: 2, attempts_used: 2, source: "planted exhausted file"}' >"$pt/execution/live-budget.json"
run_a40 "$pt"
t_assert_eq 1 "$RC" "exhausted budget file: exit"
t_assert_eq "OWNER-LINE: $L3" "$OUT" "exhausted budget file: stdout is the owner line only"
t_assert_contains "$ERR" "no request left" "exhausted budget file: message"
t_assert_eq 0 "$(launches)" "exhausted budget file: no stub call"
t_assert_eq "planted exhausted file" "$(jqget '.source' "$pt/execution/live-budget.json")" "exhausted budget file is left untouched"

# ---------------------------------------------------------------- case: lower owner numbers

# Two requests per attempt, one attempt: the third card's request is refused with no stub call, and a second
# invocation is refused before anything is started.
pt="$(mkpt lower 'LIVE-CLAUDE-CALLS: p40=2 attempts40=1 usd40=1')"
rehearsed "$pt"
run_a40 "$pt"
ad="$pt/execution/a40-live/attempt-1"
counter="$pt/execution/a40-attempt-1-calls.txt"
t_assert_eq 2 "$(launches)" "lower numbers: exactly 2 stub launches (the third request is refused)"
t_assert_eq 2 "$(line_count "$counter")" "lower numbers: the counter file has 2 lines"
t_assert_eq 2 "$(line_count "$pt/execution/a40-live/launches.tsv")" "lower numbers: the ledger has one row per stub launch"
t_assert_eq 1 "$(nonempty "$ad/refusals.log")" "lower numbers: refusals.log is not empty"
rd="$(run_dir_of "$OUT")"
t_assert_eq 1 "$(test -d "$rd" && echo 1 || echo 0)" "lower numbers: the report names the run directory"
t_assert_contains "$(cat "$rd/card-ABC-003-third.stderr.txt" 2>/dev/null || true)" "request not sent" "lower numbers: the refused card's stderr file holds the neutral line"
t_assert_contains "$OUT" "REQUESTS attempt=1 count=2 p40=2 " "lower numbers: the REQUESTS line shows 2 requests"
t_assert_eq 2 "$(flagged '--max-budget-usd')" "lower numbers: both launches carry --max-budget-usd"
before="$(count_files "$pt"/execution/a40-attempt-*-calls.txt)"
run_a40 "$pt"
t_assert_eq 1 "$RC" "lower numbers: a second invocation is refused"
t_assert_contains "$ERR" "attempt 2 is beyond attempts40=1" "lower numbers: the refusal names the attempt limit"
t_assert_eq "OWNER-LINE: LIVE-CLAUDE-CALLS: p40=2 attempts40=1 usd40=1" "$OUT" "lower numbers: the refused invocation prints the owner line only"
t_assert_eq 0 "$(launches)" "lower numbers: the second invocation makes no stub request"
t_assert_eq "$before" "$(count_files "$pt"/execution/a40-attempt-*-calls.txt)" "lower numbers: no new counter file"
t_assert_eq 2 "$(line_count "$counter")" "lower numbers: the counter file is unchanged"

# ---------------------------------------------------------------- case: dollar arithmetic

# 0.30 USD per launch against 0.62: the first launch gets 0.62, the second 0.32, then 0.02 is left (below 0.05)
# and the third request is refused by the dollar gate, although p40=3 would have allowed it.
scen ABC-001-first "merge cost=0.30"
scen ABC-002-second "merge cost=0.30"
pt="$(mkpt usd 'LIVE-CLAUDE-CALLS: p40=3 attempts40=1 usd40=0.62')"
rehearsed "$pt"
run_a40 "$pt"
ad="$pt/execution/a40-live/attempt-1"
counter="$pt/execution/a40-attempt-1-calls.txt"
t_assert_eq 1 "$(num_eq "$(budget_arg "$ad/argv/1")" 0.62)" "usd: argv record 1 has --max-budget-usd 0.62 (got [$(budget_arg "$ad/argv/1")])"
t_assert_eq 1 "$(num_eq "$(budget_arg "$ad/argv/2")" 0.32)" "usd: argv record 2 has --max-budget-usd 0.32 (got [$(budget_arg "$ad/argv/2")])"
t_assert_eq 2 "$(launches)" "usd: exactly 2 stub launches"
t_assert_eq 2 "$(line_count "$counter")" "usd: the counter file a40-attempt-1-calls.txt has 2 lines (the dollar gate refused, not budget-take)"
t_assert_eq 2 "$(line_count "$pt/execution/a40-live/launches.tsv")" "usd: the ledger has exactly 2 rows"
t_assert_eq 1 "$(nonempty "$ad/refusals.log")" "usd: refusals.log is not empty"
rd="$(run_dir_of "$OUT")"
t_assert_contains "$(cat "$rd/card-ABC-003-third.stderr.txt" 2>/dev/null || true)" "request not sent" "usd: the refused card's stderr file holds the neutral line"
t_assert_eq 1 "$(test -f "$rd/report.md" && echo 1 || echo 0)" "usd: the loop wrote its night report"
t_assert_not_contains "$(cat "$rd/report.md" 2>/dev/null || true)" "USD cap reached" "usd: the loop's own cap did not stop the card first"
t_assert_contains "$(cat "$ad/refusals.log" 2>/dev/null || true)" "less than 0.05 USD left" "usd: the refusal reason is the dollar gate"
scen_reset

# ---------------------------------------------------------------- case: carry-over across two invocations

pt="$(mkpt carry 'LIVE-CLAUDE-CALLS: p40=3 attempts40=2 usd40=5')"
rehearsed "$pt"
bf="$pt/execution/live-budget.json"
run_a40 "$pt"
t_assert_eq 0 "$RC" "carry-over: attempt 1 exit: $ERR"
used1="$(jqget '.attempts_used' "$bf")"
allowed1="$(jqget '.attempts_allowed' "$bf")"
source1="$(jqget '.source' "$bf")"
fixed1="$(jq -S -c 'del(.attempts_used, .hosts)' "$bf")"
n1="$(line_count "$pt/execution/a40-attempt-1-calls.txt")"
t_assert_eq "$n1" "$used1" "carry-over: attempts_used after attempt 1 equals its requests"
run_a40 "$pt"
t_assert_eq 0 "$RC" "carry-over: attempt 2 exit: $ERR"
t_assert_contains "$OUT" "ATTEMPT 2 of 2" "carry-over: the second invocation is attempt 2"
n2="$(line_count "$pt/execution/a40-attempt-2-calls.txt")"
used2="$(jqget '.attempts_used' "$bf")"
t_assert_eq $((n1 + n2)) "$used2" "carry-over: attempts_used after attempt 2 equals the requests of both attempts"
t_assert_eq $((allowed1 - used2)) "$(jqget '.hosts | add' "$bf")" "carry-over: the host counter equals attempts_allowed minus attempts_used"
t_assert_eq "$allowed1" "$(jqget '.attempts_allowed' "$bf")" "carry-over: attempts_allowed is unchanged"
t_assert_eq "$source1" "$(jqget '.source' "$bf")" "carry-over: source is unchanged"
t_assert_eq "$fixed1" "$(jq -S -c 'del(.attempts_used, .hosts)' "$bf")" "carry-over: the content fields were never reset"
t_assert_eq 1 "$(test -f "$pt/execution/a40-attempt-1-calls.txt" && test -f "$pt/execution/a40-attempt-2-calls.txt" && echo 1 || echo 0)" "carry-over: both counter files exist"
t_assert_eq 1 "$([ "$n1" -le 3 ] && [ "$n2" -le 3 ] && [ "$n1" -ge 1 ] && [ "$n2" -ge 1 ] && echo 1 || echo 0)" "carry-over: each counter file has between 1 and 3 lines ($n1, $n2)"
t_assert_eq "$((n1 + n2))" "$(line_count "$pt/execution/a40-live/launches.tsv")" "carry-over: the ledger keeps the rows of both attempts"

# ---------------------------------------------------------------- case: planted exhausted budget file

pt="$(mkpt spent "$L3")"
rehearsed "$pt"
bf="$pt/execution/live-budget.json"
jq -n '{hosts: {"claude-cli": 0}, attempts_allowed: 6, attempts_used: 6, source: "planted exhausted file"}' >"$bf"
cp "$bf" "$work/spent-before.json"
rc=0
"$VERIFY" budget "$pt" >"$work/budget.out" 2>&1 || rc=$?
t_assert_eq 0 "$rc" "exhausted file: the planted file is valid for harness-verify budget: $(cat "$work/budget.out")"
run_a40 "$pt"
t_assert_eq 1 "$RC" "exhausted file: the script exits non-zero"
t_assert_eq 0 "$(launches)" "exhausted file: zero stub calls"
t_assert_eq 1 "$(cmp -s "$bf" "$work/spent-before.json" && echo 1 || echo 0)" "exhausted file: the file is byte-identical afterwards"
t_assert_eq 0 "$(test -e "$pt/execution/a40-attempt-1-calls.txt" && echo 1 || echo 0)" "exhausted file: no counter file was created"

# ---------------------------------------------------------------- case: version check

# An unpinned claude_code_version fails the script, a missing key fails it too, the default passes again.
export STUB_CCV=2.1.337
pt="$(mkpt ver-unpinned "$L3")"
rehearsed "$pt"
run_a40 "$pt"
unset STUB_CCV
t_assert_eq 1 "$RC" "version: an unpinned version makes the script exit non-zero"
t_assert_contains "$OUT" "pinned=no" "version: the report marks the launch pinned=no"
t_assert_contains "$OUT" "CHECK version: FAIL" "version: the version check fails"
t_assert_eq "RESULT FAIL" "$(last_line "$OUT")" "version: the report ends with RESULT FAIL"
export STUB_CCV=none
pt="$(mkpt ver-missing "$L3")"
rehearsed "$pt"
run_a40 "$pt"
unset STUB_CCV
t_assert_eq 1 "$RC" "version: a missing claude_code_version makes the script exit non-zero"
t_assert_contains "$OUT" "missing pinned=no" "version: the report names the missing key"
t_assert_contains "$OUT" "CHECK version: FAIL" "version: the check fails for the missing key"
pt="$(mkpt ver-default "$L3")"
rehearsed "$pt"
run_a40 "$pt"
t_assert_eq 0 "$RC" "version: the default value passes again: $ERR"
t_assert_contains "$OUT" "CHECK version: PASS" "version: the positive control passes the version check"
t_assert_not_contains "$OUT" "pinned=no" "version: the positive control has no unpinned launch"

# ---------------------------------------------------------------- case: a launch without a result event

# The loop stops the hung card group; the ledger keeps the provisional row with cost "-", which counts as its cap.
scen ABC-001-first "hang child"
pt="$(mkpt hang "$L3")"
rehearsed "$pt"
export HARNESS_CARD_TIMEOUT_S=3
run_a40 "$pt"
unset HARNESS_CARD_TIMEOUT_S
scen_reset
ad="$pt/execution/a40-live/attempt-1"
pids="$ad/project/pids"
t_assert_eq 1 "$RC" "hang: a launch without a result event makes the script exit non-zero"
t_assert_eq 1 "$(launches)" "hang: the later launches are refused (the first row counts as its whole cap)"
t_assert_eq "-" "$(awk -F'\t' 'NR == 1 { print $4 }' "$pt/execution/a40-live/launches.tsv" 2>/dev/null || true)" "hang: the ledger row of the stopped launch has cost -"
t_assert_contains "$OUT" "unknown-cost-launches=1" "hang: the REQUESTS line counts one launch without a cost"
t_assert_eq "RESULT FAIL" "$(last_line "$OUT")" "hang: the report ends with RESULT FAIL"
lpid=""
cpid=""
if [ -s "$pids/ABC-001-first.leader" ] && [ -s "$pids/ABC-001-first.child" ]; then
  lpid="$(sed -n 's/^pid=\([0-9][0-9]*\) .*/\1/p' "$pids/ABC-001-first.leader")"
  cpid="$(tr -d ' \n' <"$pids/ABC-001-first.child")"
fi
if [ -n "$lpid" ] && [ -n "$cpid" ]; then
  i=0
  while [ "$i" -lt 20 ] && { kill -0 "$lpid" 2>/dev/null || kill -0 "$cpid" 2>/dev/null; }; do
    /bin/sleep 0.5
    i=$((i + 1))
  done
  t_assert_eq 0 "$(kill -0 "$lpid" 2>/dev/null && echo 1 || echo 0)" "hang: the stub leader process ended with the group stop"
  t_assert_eq 0 "$(kill -0 "$cpid" 2>/dev/null && echo 1 || echo 0)" "hang: the in-group child process ended with the group stop"
  # only processes this test started, taken from its own pid files
  kill "$lpid" "$cpid" 2>/dev/null || true
else
  t_assert_eq "pid files" "no pid files" "hang: the stub pid files exist in the scratch project"
fi

# ---------------------------------------------------------------- case: sealed streams (zstd)

if command -v zstd >/dev/null 2>&1; then
  rd="$(run_dir_of "$first_out")"
  t_assert_eq 1 "$([ "$(count_files "$rd"/*.zst)" -ge 1 ] && echo 1 || echo 0)" "zstd: a sealed .zst stream sits in the run directory of the rehearsal"
  t_assert_contains "$first_out" "CHECK streams: PASS" "zstd: the report still says CHECK streams: PASS"
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-a40-live.sh"
fi

# ---------------------------------------------------------------- case: static checks of the script text

if grep -q 'python3' "$SCRIPT"; then t_assert_eq "no python3" "python3 found" "the script embeds no python"; else t_assert_eq 1 1 "the script embeds no python"; fi
if grep -q "<<'PY'" "$SCRIPT"; then t_assert_eq "no PY block" "PY block found" "the script has no embedded PY block"; else t_assert_eq 1 1 "the script has no embedded PY block"; fi
if grep -nE 'attempts_allowed.{0,3}[0-9]|usd40=[0-9]' "$SCRIPT" >"$work/fixed.out"; then
  t_assert_eq "no fixed budget number" "$(cat "$work/fixed.out")" "the script holds no fixed budget number"
else
  t_assert_eq 1 1 "the script holds no fixed budget number"
fi

# ---------------------------------------------------------------- no network call was made

t_assert_eq 0 "$(if [ -s "$work/net.log" ]; then echo 1; else echo 0; fi)" "no curl or wget call was made (net.log is absent or empty)"

t_summary
