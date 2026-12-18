#!/usr/bin/env bash
# Offline tests for the retro replay runner (tools/e2e/retro-replay.sh). A stub claude from the fixtures is put first
# on PATH, so no model is ever reached; curl and wget are stubs that record the call and fail. Covered: static
# structure of the runner, the 5-task rehearsal under both arms, the results file read back through retro_accept,
# the request log against the budget (with a planted extra request that must fail), count refusals, budget refusals,
# missing inputs, secret paths, the cost cap, a failing request counted in the signals, and proof that nothing was
# written outside the scratch directory. Expected numbers are derived by hand from the fixture streams:
# old arm 0.3 per request, new arm 0.2 per request, five tasks per arm.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

tool_missing=0
for tool in python3 jq git shasum cmp; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

FX="$here/fixtures/retro/replay"
R="$repo_root/tools/e2e/retro-replay.sh"
work="$(t_tmpdir)"

# The gate and the run script export the real task directory; a runner call that forgot TASK_DIR= must not see it.
unset HARNESS_FAKE_NOW TASK_DIR WORKTREE || true
export HOME="$work/home"
export HARNESS_HOME="$work/hh"
mkdir -p "$HOME" "$HARNESS_HOME" "$work/tasks" "$work/out" "$work/stubs"
printf 'inert\n' >"$HOME/marker.txt"
printf 'inert\n' >"$HARNESS_HOME/marker.txt"

# snapshot <dir>: entry names plus a digest per regular file.
snapshot() {
  local f
  find "$1" | LC_ALL=C sort
  find "$1" -type f | LC_ALL=C sort | while IFS= read -r f; do
    shasum "$f"
  done
}
snap_home_before="$(snapshot "$HOME")"
snap_hh_before="$(snapshot "$HARNESS_HOME")"

# ---------------------------------------------------------------- offline proof (before any runner call)
cp "$FX/stub/claude" "$work/stubs/claude"
chmod +x "$work/stubs/claude"
for stub in curl wget; do
  cat >"$work/stubs/$stub" <<STUBEOF
#!/bin/sh
echo "\${0##*/} \$*" >>"$work/net.log"
exit 99
STUBEOF
  chmod +x "$work/stubs/$stub"
done
PATH="$work/stubs:$PATH"
export PATH
export STUB_LOG="$work/stub.log"
: >"$STUB_LOG"
use_streams() { export STUB_STREAMS="$FX/stub/$1"; }
use_streams streams
t_assert_eq "$work/stubs/claude" "$(command -v claude)" "the stub claude wins over any real claude"

# ---------------------------------------------------------------- helpers
nlines() { # <file>: line count, 0 when the file is absent
  if [ -f "$1" ]; then wc -l <"$1" | tr -d ' '; else echo 0; fi
}
newtask() { # <fixture name>: a fresh copy of a fixture task directory; prints its path
  local d
  d="$(mktemp -d "$work/tasks/t.XXXXXX")"
  cp -R "$FX/tasks/$1/." "$d/"
  printf '%s\n' "$d"
}
RC=0
RR_OUT=""
rr() { # <task dir> <args...>: runs the runner with that TASK_DIR; sets RC and RR_OUT
  local tdir="$1"
  shift
  : >"$STUB_LOG"
  RC=0
  RR_OUT="$(env TASK_DIR="$tdir" bash "$R" "$@" 2>&1)" || RC=$?
}
STD=(--proposal fixture-proposal --old-settings "$FX/settings/old.json" --new-settings "$FX/settings/new.json" --set-dir "$FX/set")
IDS5=(replay-task-a replay-task-b replay-task-c replay-task-d replay-task-e)
lineno() { # fixed-string file: first matching line number, 0 when none
  grep -nF -- "$1" "$2" | awk -F: '{print $1; exit}' | { read -r n || n=0; echo "${n:-0}"; }
}
log_within_budget() { # <log> <limit>: succeeds when the log has at most <limit> lines
  [ "$(nlines "$1")" -le "$2" ]
}

# ---------------------------------------------------------------- static structure of the runner
t_assert_exit 0 bash -n "$R"
t_assert_exit 0 bash "$repo_root/tools/check-portability.sh" "$R"
t_assert_exit 0 bash "$repo_root/tools/check-portability.sh" "$here/test-retro-replay.sh"
t_assert_eq 1 "$(grep -c 'h_timeout 600 claude ' "$R" || true)" "exactly one direct claude call"
t_assert_eq 1 "$(grep -c -- '--key p46' "$R" || true)" "the replay budget key p46 is used"
t_assert_eq 0 "$(grep -c -- '--key p4[0]' "$R" || true)" "no other budget key"
t_assert_eq 0 "$(grep -c -- 'harness-ru[n]' "$R" || true)" "the driver is not used"
t_assert_eq 0 "$(grep -c -- '--[b]are' "$R" || true)" "no bare flag"
t_assert_eq 0 "$(grep -c -- 'dangerously-skip-perm[i]ssions' "$R" || true)" "no permission-skipping flag"
take="$(awk '/budget-take/ && $0 !~ /^[ \t]*#/ {print NR; exit}' "$R")"
call="$(lineno 'h_timeout 600 claude ' "$R")"
if [ "${take:-0}" -gt 0 ] && [ "$call" -gt "${take:-0}" ]; then
  t_assert_eq 0 0 "budget-take precedes the claude call"
else
  t_assert_eq ordered "take=${take:-0} call=$call" "budget-take precedes the claude call"
fi
t_assert_exit 0 grep -q 'capcheck' "$R"
t_assert_exit 0 grep -q 'write' "$R"

# ---------------------------------------------------------------- rehearsal: both arms, five tasks
td="$(newtask ok)"
cp "$td/execution/live-budget.json" "$work/budget-ok.json"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 0 "$RC" "rehearsal exits 0: $RR_OUT"
t_assert_eq 10 "$(nlines "$STUB_LOG")" "the stub saw ten requests"
t_assert_eq 5 "$(grep -c '^request arm=old task=replay-task-[a-e] variant=old$' "$STUB_LOG" || true)" "five old-arm requests"
t_assert_eq 5 "$(grep -c '^request arm=new task=replay-task-[a-e] variant=new$' "$STUB_LOG" || true)" "five new-arm requests"
rp="$td/execution/replay"
t_assert_eq 10 "$(nlines "$rp/requests.log")" "ten lines in the request log"
t_assert_eq 10 "$(nlines "$rp/calls.txt")" "ten lines in the counter file"
t_assert_exit 0 jq -e '.attempts_used == 10 and .hosts["api.example.test"] == 0' "$td/execution/live-budget.json"
t_assert_eq 10 "$(find "$rp/streams" -name '*.jsonl' -type f | wc -l | tr -d ' ')" "ten kept streams"
t_assert_eq 0 "$(find "$rp" -maxdepth 1 -name 'work.*' | wc -l | tr -d ' ')" "no scratch directory left"
t_assert_contains "$RR_OUT" "PASS retro-replay" "the runner reports PASS"
res="$rp/results"
t_assert_eq 1 "$(find "$res" -type f | wc -l | tr -d ' ')" "the results directory holds exactly one file"

# ---------------------------------------------------------------- results read by the accept module
rf="$res/fixture-proposal.json"
t_assert_exit 0 jq -e '.schema == 1 and .proposal == "fixture-proposal"' "$rf"
t_assert_exit 0 jq -e '.saving.measured == true' "$rf"
t_assert_exit 0 jq -e '.arms.old.total_cost_usd == "1.5" and .arms.new.total_cost_usd == "1.0"' "$rf"
t_assert_exit 0 jq -e '.signals.verifier_first_pass_rate | .direction == "higher" and .old == "1" and .new == "1"' "$rf"
t_assert_exit 0 jq -e '.signals.deferred_count | .direction == "lower" and .old == "0" and .new == "0"' "$rf"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/retro-common.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/retro-accept.sh"
outd="$(mktemp -d "$work/out/a.XXXXXX")"
acc_rc=0
acc="$(retro_accept "$res" "$outd" fixture-proposal 2>"$work/acc.err")" || acc_rc=$?
t_assert_eq 0 "$acc_rc" "retro_accept returns 0: $(cat "$work/acc.err")"
# hand-derived: rate 1 -> 1 (10 >= 9), deferred 0 -> 0 (0 <= 0), cost 1.5 + 1.0 <= 50
t_assert_eq "fixture-proposal	accepted	inside-margin" "$acc" "verdict line"
t_assert_eq '{"fixture-proposal":"accepted"}' "$(jq -c . "$outd/replay-verdicts.json")" "verdict file"

# ---------------------------------------------------------------- request log versus budget
limit="$(jq '[.hosts[]] | add' "$work/budget-ok.json")"
t_assert_eq 10 "$limit" "the budget at start allows ten requests"
t_assert_exit 0 log_within_budget "$rp/requests.log" "$limit"
t_assert_eq "$(nlines "$rp/requests.log")" "$(nlines "$rp/calls.txt")" "request log and counter agree"
cp "$rp/requests.log" "$work/log-plant"
printf 'request arm=new task=replay-task-a\n' >>"$work/log-plant"
t_assert_exit 1 log_within_budget "$work/log-plant" "$limit"

# ---------------------------------------------------------------- count refusals
refuse_count() { # <label> <ids...>
  local label="$1" t
  shift
  t="$(newtask ok)"
  rr "$t" "${STD[@]}" "$@"
  t_assert_eq 2 "$RC" "$label: exit 2"
  t_assert_eq 0 "$(nlines "$STUB_LOG")" "$label: no request"
  t_assert_exit 0 cmp -s "$t/execution/live-budget.json" "$work/budget-ok.json"
  t_assert_exit 0 test ! -e "$t/execution/replay"
}
t="$(newtask ok)"
rr "$t" "${STD[@]}"
t_assert_eq 2 "$RC" "zero ids: exit 2"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "zero ids: no request"
t_assert_exit 0 cmp -s "$t/execution/live-budget.json" "$work/budget-ok.json"
t_assert_exit 0 test ! -e "$t/execution/replay"
refuse_count "four ids" replay-task-a replay-task-b replay-task-c replay-task-d
refuse_count "six ids" replay-task-a replay-task-b replay-task-c replay-task-d replay-task-e replay-task-f
refuse_count "duplicated ids" replay-task-a replay-task-a replay-task-b replay-task-c replay-task-d
t="$(newtask ok)"
rr "$t" "${STD[@]}" --bogus "${IDS5[@]}"
t_assert_eq 2 "$RC" "unknown option: exit 2"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "unknown option: no request"
rr "$t" --old-settings "$FX/settings/old.json" --new-settings "$FX/settings/new.json" --set-dir "$FX/set" "${IDS5[@]}"
t_assert_eq 2 "$RC" "missing proposal: exit 2"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "missing proposal: no request"

# ---------------------------------------------------------------- budget refusal
td="$(newtask host-short)"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 1 "$RC" "host counter short: exit 1"
t_assert_contains "$RR_OUT" "BUD-REFUSED" "host counter short: refusal text"
t_assert_eq 4 "$(nlines "$STUB_LOG")" "host counter short: four requests only"
t_assert_eq 4 "$(nlines "$td/execution/replay/requests.log")" "host counter short: four logged requests"
t_assert_exit 0 jq -e '.attempts_used == 12 and .hosts["api.example.test"] == 0' "$td/execution/live-budget.json"
t_assert_exit 0 test ! -e "$td/execution/replay/results/fixture-proposal.json"
td="$(newtask attempts-exhausted)"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 1 "$RC" "attempts exhausted: exit 1"
t_assert_contains "$RR_OUT" "BUD-REFUSED" "attempts exhausted: refusal text"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "attempts exhausted: no request"
t_assert_eq 0 "$(nlines "$td/execution/replay/requests.log")" "attempts exhausted: empty request log"
t_assert_exit 0 cmp -s "$td/execution/live-budget.json" "$FX/tasks/attempts-exhausted/execution/live-budget.json"

# ---------------------------------------------------------------- missing inputs
td="$(newtask no-budget)"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 1 "$RC" "no budget file: exit 1"
t_assert_contains "$RR_OUT" "BUD-MISSING" "no budget file: text"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "no budget file: no request"
t_assert_exit 0 test ! -e "$td/execution"
td="$(newtask no-answers)"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 1 "$RC" "no answers file: exit 1"
t_assert_contains "$RR_OUT" "p46" "no answers file: text"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "no answers file: no request"
t_assert_exit 0 cmp -s "$td/execution/live-budget.json" "$FX/tasks/no-answers/execution/live-budget.json"
td="$(newtask no-cap)"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 1 "$RC" "no p46 cap: exit 1"
t_assert_contains "$RR_OUT" "p46" "no p46 cap: text"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "no p46 cap: no request"
t_assert_exit 0 cmp -s "$td/execution/live-budget.json" "$FX/tasks/no-cap/execution/live-budget.json"
td="$(newtask ok)"
mkdir -p "$td/execution/replay/results"
printf '{}\n' >"$td/execution/replay/results/fixture-proposal.json"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 1 "$RC" "results already present: exit 1"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "results already present: no request"

# ---------------------------------------------------------------- secret paths and unsafe names
td="$(newtask ok)"
rr "$td" --proposal fixture-proposal --old-settings "$FX/settings/old.json" --new-settings "$FX/settings/new.json" --set-dir "$FX/set" --out "$work/secrets/out" "${IDS5[@]}"
t_assert_eq 2 "$RC" "secret out path: exit 2"
t_assert_contains "$RR_OUT" "refusing a secret path" "secret out path: message"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "secret out path: no request"
t_assert_exit 0 test ! -e "$work/secrets"
rr "$td" --proposal fixture-proposal --old-settings "$FX/settings/old.json" --new-settings "$FX/settings/new.json" --set-dir "$work/.keys/set" "${IDS5[@]}"
t_assert_eq 2 "$RC" "secret set dir: exit 2"
t_assert_contains "$RR_OUT" "refusing a secret path" "secret set dir: message"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "secret set dir: no request"
rr "$td" --proposal fixture-proposal --old-settings "$work/id_rsa.json" --new-settings "$FX/settings/new.json" --set-dir "$FX/set" "${IDS5[@]}"
t_assert_eq 2 "$RC" "secret old settings: exit 2"
t_assert_contains "$RR_OUT" "refusing a secret path" "secret old settings: message"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "secret old settings: no request"
rr "$td" --proposal Bad_Id --old-settings "$FX/settings/old.json" --new-settings "$FX/settings/new.json" --set-dir "$FX/set" "${IDS5[@]}"
t_assert_eq 2 "$RC" "invalid proposal id: exit 2"
t_assert_eq 0 "$(nlines "$STUB_LOG")" "invalid proposal id: no request"
t_assert_exit 0 cmp -s "$td/execution/live-budget.json" "$work/budget-ok.json"

# ---------------------------------------------------------------- cost cap
# Every request costs 9. Old arm: spent 9, 18, 27, 36, 45 after five requests. The sixth is allowed (45 + 5 is not
# above 50) and brings spent to 54; the seventh is stopped (54 + 5 is above 50). Six requests, six budget takes.
use_streams streams-heavy
td="$(newtask ok)"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 1 "$RC" "cost cap: exit 1"
t_assert_contains "$RR_OUT" "cost cap" "cost cap: message"
t_assert_eq 6 "$(nlines "$STUB_LOG")" "cost cap: six requests"
t_assert_exit 0 jq -e '.attempts_used == 6' "$td/execution/live-budget.json"
t_assert_exit 0 test ! -e "$td/execution/replay/results/fixture-proposal.json"

# ---------------------------------------------------------------- a failing request is counted in the signals
use_streams streams-error
td="$(newtask ok)"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 0 "$RC" "failing request: exit 0: $RR_OUT"
ef="$td/execution/replay/results/fixture-proposal.json"
t_assert_exit 0 jq -e '.signals.verifier_first_pass_rate | .old == "1" and .new == "0.8"' "$ef"
t_assert_exit 0 jq -e '.signals.deferred_count | .old == "0" and .new == "1"' "$ef"
outd="$(mktemp -d "$work/out/a.XXXXXX")"
acc="$(retro_accept "$td/execution/replay/results" "$outd" fixture-proposal 2>/dev/null)" || true
# hand-derived: 0.8 * 10 = 8 < 9 (higher signal outside the margin), 1 * 10 = 10 > 0 (lower signal outside)
case "$acc" in
  "fixture-proposal	unverified	signal-outside-margin:"*) t_assert_eq 0 0 "failing request leaves the proposal unverified" ;;
  *) t_assert_eq "fixture-proposal<TAB>unverified<TAB>signal-outside-margin:*" "$acc" "failing request leaves the proposal unverified" ;;
esac
use_streams streams-noresult
td="$(newtask ok)"
rr "$td" "${STD[@]}" "${IDS5[@]}"
t_assert_eq 1 "$RC" "no result event: exit 1"
t_assert_eq 1 "$(nlines "$STUB_LOG")" "no result event: stopped after the first request"
t_assert_exit 0 test ! -e "$td/execution/replay/results/fixture-proposal.json"
use_streams streams

# ---------------------------------------------------------------- environment safety and offline proof
t_assert_eq "$snap_home_before" "$(snapshot "$HOME")" "nothing written under HOME"
t_assert_eq "$snap_hh_before" "$(snapshot "$HARNESS_HOME")" "nothing written under HARNESS_HOME"
t_assert_eq 0 "$(nlines "$work/net.log")" "no network client was called"

t_summary
