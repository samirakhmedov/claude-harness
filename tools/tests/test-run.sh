#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-run and lib/run-common.sh. The driver runs from a scratch copy of
# the plugin tree whose preflight is a stub; `claude`, `sleep` and the desktop notifiers are stubs from
# fixtures/run/stubs placed first on PATH, so no test makes a model call, waits for real time or shows a
# notification. Task directories are scratch trees; the real project's task directory is never read.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"
# shellcheck source=plugins/harness/lib/portable.sh
# shellcheck disable=SC1091
. "$root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/run"
STUBS="$FX/stubs"
SRTBIN="$FX/srtbin"
work="$(t_tmpdir)"
TID=ABC-001-fixture-task

unset HARNESS_MAX_USD_PER_RUN HARNESS_PROJECT_ROOT HARNESS_RUN_CLOCK_FILE HARNESS_FAKE_NOW HARNESS_RUN_RETRIES || true
unset HARNESS_RUN_STAGE_TIMEOUT_S HARNESS_RUN_STUCK_MIN HARNESS_RUN_LOCKED HARNESS_RUN_PERMISSION_MODE HARNESS_NOTIFY_OS || true
unset HARNESS_RUN_NO_GATE_SHELL HARNESS_RUN_ALLOWED_TOOLS || true
export HARNESS_HOME="$work/home"
mkdir -p "$HARNESS_HOME"
export HOME="$work/user"
mkdir -p "$HOME"

# ---- a scratch copy of the plugin tree: the real driver, library and helpers, a stub preflight, no card loop
PL="$work/plugin"
mkdir -p "$PL"
cp -R "$root/plugins/harness/bin" "$PL/bin"
cp -R "$root/plugins/harness/lib" "$PL/lib"
cp -R "$root/plugins/harness/ladder" "$PL/ladder"
rm -f "$PL/lib/run-cards.sh"
mkdir -p "$PL/docs/templates"
cp "$root/plugins/harness/docs/templates/unattended-allowlist.json" "$PL/docs/templates/unattended-allowlist.json"
cp "$root/plugins/harness/docs/templates/unattended-settings.json" "$PL/docs/templates/"
cp "$root/plugins/harness/docs/templates/cli-pins.json" "$PL/docs/templates/"
mkdir -p "$PL/packs/android"
cp "$root/plugins/harness/packs/android/pack.json" "$root/plugins/harness/packs/android/unattended-settings.json" "$root/plugins/harness/packs/android/network-hosts.json" "$PL/packs/android/"
# the plugin copy models a host before any approval, whatever the real pack list holds
printf '{"schema":1,"hosts":[]}\n' >"$PL/packs/android/network-hosts.json"
cp "$STUBS/harness-preflight" "$PL/bin/harness-preflight"
RUN="$PL/bin/harness-run"

RC=0
OUT=""
P="" TD="" UD=""
XENV=()

# mkproj <name>: a scratch project root with one planning task
mkproj() {
  P="$work/$1"
  TD="$P/.tasks/$TID"
  UD="$TD/execution/unattended"
  mkdir -p "$TD"
  printf '{"status":"planning","phases":{}}\n' >"$TD/state.json"
  XENV=()
}

# drive <args>: runs the driver in the current scratch project with the stubs on PATH
drive() {
  RC=0
  OUT="$(env HARNESS_PROJECT_ROOT="$P" PATH="$STUBS:$SRTBIN:$PATH" STUB_FIXTURES="$FX" STUB_LOG="$P/stub.log" \
    STUB_TASK_DIR="$TD" STUB_UD="$UD" STUB_PREFLIGHT_LOG="$P/preflight.log" STUB_NOTIFY_LOG="$P/notify.log" \
    HARNESS_RUN_KILL_GRACE_S=2 HARNESS_RUN_RESULT_GRACE_S=1 \
    ${XENV[@]+"${XENV[@]}"} "$RUN" --task "$TID" "$@" 2>&1)" || RC=$?
}

launches() {
  if [ -f "$P/stub.log" ]; then grep -c '^launch ' "$P/stub.log" || true; else echo 0; fi
}
status1() { head -n 1 "$UD/STATUS.md" 2>/dev/null || true; }
status_text() { cat "$UD/STATUS.md" 2>/dev/null || true; }
stublog() { cat "$P/stub.log" 2>/dev/null || true; }
dlog() { cat "$UD/driver.log" 2>/dev/null || true; }

# ---- classifier: every outcome, from fixtures
cl() { # fixture exit done grew [extra args]
  RC=0
  OUT="$("$RUN" --classify "$FX/$1" --exit "$2" --phase-done "$3" --parked-grew "$4" 2>&1)" || RC=$?
}
cl result-ok.jsonl 0 yes no
t_assert_eq ok "$OUT" "classify ok"
cl result-ok.jsonl 143 yes no
t_assert_eq ok "$OUT" "classify ok after a driver stop of a lingering process"
cl result-ok.jsonl 0 no no
t_assert_eq failed "$OUT" "exit 0 without a done phase is failed"
cl result-ok.jsonl 0 no yes
t_assert_eq parked "$OUT" "classify parked"
cl result-auth.jsonl 1 no no
t_assert_eq auth-expired "$OUT" "classify auth text"
cl result-auth-status.jsonl 1 no no
t_assert_eq auth-expired "$OUT" "classify authentication_failed"
cl result-limit.jsonl 1 no no
t_assert_eq usage-limit "$OUT" "classify limit text"
cl result-limit-typographic.jsonl 1 no no
t_assert_eq usage-limit "$OUT" "classify limit text with the typographic apostrophe"
cl result-limit-status.jsonl 1 no no
t_assert_eq usage-limit "$OUT" "classify rate_limit"
cl result-transient.jsonl 1 no no
t_assert_eq transient "$OUT" "classify transient"
cl result-429.jsonl 1 no no
t_assert_eq usage-limit "$OUT" "classify 429 with a failing exit"
cl result-429.jsonl 0 no no
t_assert_eq failed "$OUT" "429 with exit 0 is failed"
cl result-failed.jsonl 1 no no
t_assert_eq failed "$OUT" "classify failed"
cl noise-assistant.jsonl 1 no no
t_assert_eq failed "$OUT" "assistant content is never matched"
RC=0
OUT="$("$RUN" --classify "$FX/result-ok.jsonl" "$FX/result-auth.jsonl" --exit 1 --phase-done no --parked-grew no 2>&1)" || RC=$?
t_assert_contains "$OUT" "result-auth.jsonl	auth-expired" "several files print one line each"
t_assert_exit 2 "$RUN" --classify
t_assert_exit 2 "$RUN" --classify "$FX/result-ok.jsonl" --phase-done maybe

# ---- reset parsing and the simulated limit work on BSD and GNU date
RC=0
OUT="$("$RUN" --parse-reset 'You have hit your session limit - resets 3pm' 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "parse-reset exit"
case "$OUT" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) t_assert_eq ok ok "parse-reset prints a UTC timestamp" ;;
  *) t_assert_eq "a UTC timestamp" "$OUT" "parse-reset output" ;;
esac
RC=0
OUT="$("$RUN" --parse-reset 'no reset phrase here' 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "parse-reset without a phrase exits 1"

# ---- argument validation and the fail-closed start
mkproj args
drive --stages build
t_assert_eq 2 "$RC" "no cap and no allow-unbudgeted exits 2"
t_assert_contains "$OUT" "refusing to start without a spending cap" "fail-closed message"
t_assert_eq 0 "$(launches)" "fail-closed start launches nothing"
if [ -e "$UD" ]; then t_assert_eq absent present "fail-closed start creates no unattended dir"; else t_assert_eq ok ok "fail-closed start creates nothing"; fi
drive --allow-unbudgeted --max-usd abc --stages build
t_assert_eq 2 "$RC" "bad cap exits 2"
drive --allow-unbudgeted --stages task,bogus
t_assert_eq 2 "$RC" "unknown stage exits 2"
t_assert_contains "$OUT" "unknown stage: bogus" "unknown stage message"
drive --allow-unbudgeted --stages 'task;build'
t_assert_eq 2 "$RC" "unsafe stage list exits 2"
drive --allow-unbudgeted --from-wave x
t_assert_eq 2 "$RC" "bad --from-wave exits 2"
drive --allow-unbudgeted --model 'a b'
t_assert_eq 2 "$RC" "bad --model exits 2"
RC=0
OUT="$(env HARNESS_PROJECT_ROOT="$P" "$RUN" --task not-a-task-id --allow-unbudgeted 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "bad task id exits 2"
RC=0
OUT="$(env HARNESS_PROJECT_ROOT="$P" "$RUN" --allow-unbudgeted 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "missing task id exits 2"
drive --allow-unbudgeted --resume --stages build
t_assert_eq 2 "$RC" "--resume without a stored session exits 2"
RC=0
OUT="$(env HARNESS_PROJECT_ROOT="$P" HARNESS_MAX_USD_PER_RUN=0 "$RUN" --task "$TID" --stages build 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "a zero cap from the environment exits 2"
RC=0
OUT="$("$RUN" --cards 2>&1)" || RC=$?
t_assert_eq 3 "$RC" "--cards without the card loop exits 3"
t_assert_contains "$OUT" "card loop not installed" "--cards message"
RC=0
OUT="$("$RUN" --cards --max-cards 1 --max-usd 1 --dry-run 2>&1)" || RC=$?
t_assert_eq 3 "$RC" "--cards with card-loop options and no card loop exits 3, not 2"
t_assert_not_contains "$OUT" "unknown argument" "--cards options are not parsed by the driver"

# ---- --cards hands the ORIGINAL argument list to the card loop untouched (a stub card loop records its argv)
PL2="$work/plugin-cards"
cp -R "$PL" "$PL2"
cat >"$PL2/lib/run-cards.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
: >"$STUB_CARDS_ARGV"
for a in "$@"; do printf '%s\n' "$a" >>"$STUB_CARDS_ARGV"; done
exit "${STUB_CARDS_RC:-0}"
STUB
CARDS_ARGV="$work/cards-argv.txt"
RC=0
OUT="$(env STUB_CARDS_ARGV="$CARDS_ARGV" STUB_CARDS_RC=7 "$PL2/bin/harness-run" --cards --max-cards 1 --max-usd 1 --dry-run --lane a 2>&1)" || RC=$?
t_assert_eq 7 "$RC" "--cards returns the card loop exit status"
t_assert_eq "--cards
--max-cards
1
--max-usd
1
--dry-run
--lane
a" "$(cat "$CARDS_ARGV")" "--cards passes every original argument in order"
RC=0
OUT="$(env STUB_CARDS_ARGV="$CARDS_ARGV" STUB_CARDS_RC=0 "$PL2/bin/harness-run" --max-usd 2 --plugin-root "$PL2" --cards --lanes 2 --board-dir "$work/board" --until 06:00 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "--cards after driver options exits with the card loop status"
t_assert_eq "--max-usd
2
--plugin-root
$PL2
--cards
--lanes
2
--board-dir
$work/board
--until
06:00" "$(cat "$CARDS_ARGV")" "driver options before --cards are passed on unchanged"
mkproj cards-normal
RC=0
OUT="$(env HARNESS_PROJECT_ROOT="$P" PATH="$STUBS:$SRTBIN:$PATH" STUB_CARDS_ARGV="$CARDS_ARGV" "$PL2/bin/harness-run" --task "$TID" --dry-run --stages build 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "a single-task dry run is unaffected by an installed card loop"
t_assert_contains "$OUT" "PLAN task=$TID" "single-task dry run prints its plan"

# ---- metering options: all three or none
mkproj meterargs
BUD="$work/bud-args"
mkdir -p "$BUD"
drive --allow-unbudgeted --budget-key p40
t_assert_eq 2 "$RC" "key alone exits 2"
drive --allow-unbudgeted --budget-task-dir "$BUD" --budget-key p40
t_assert_eq 2 "$RC" "two of three exit 2"
drive --allow-unbudgeted --budget-task-dir "$BUD" --budget-file "$BUD/c.txt"
t_assert_eq 2 "$RC" "task dir and file without key exit 2"
drive --allow-unbudgeted --budget-task-dir "$BUD" --budget-key p99 --budget-file "$BUD/c.txt"
t_assert_eq 2 "$RC" "an unknown key exits 2"
drive --allow-unbudgeted --budget-task-dir "$work/missing-dir" --budget-key p40 --budget-file "$BUD/c.txt"
t_assert_eq 2 "$RC" "a missing budget task dir exits 2"
t_assert_eq 0 "$(launches)" "no option error launches claude"

# ---- dry run: default stage lists, models, metering line, and a byte-identical scratch tree
mkproj dry-light
mkdir -p "$work/pd"
tar -cf - -C "$P" . | cksum >"$work/dry.before"
drive --dry-run --allow-unbudgeted
t_assert_eq 0 "$RC" "dry run exit"
t_assert_contains "$OUT" "profile=light stages=task,build,release" "light profile default stages end with release"
t_assert_contains "$OUT" "PLAN task: model=sonnet cmd: claude -p /harness:task\\ --task\\ $TID\\ --unattended" "task command line"
t_assert_contains "$OUT" "--permission-prompts none" "permission prompts none"
t_assert_contains "$OUT" "--output-format stream-json --verbose" "stream-json verbose"
t_assert_not_contains "$OUT" "--bare" "no --bare"
t_assert_contains "$OUT" "PLAN cap: unbudgeted" "unbudgeted cap line"
t_assert_contains "$OUT" "PLAN metering: none" "no metering line"
tar -cf - -C "$P" . | cksum >"$work/dry.after"
t_assert_eq "$(cat "$work/dry.before")" "$(cat "$work/dry.after")" "dry run leaves the tree byte-identical"
if [ -e "$P/.harness" ] || [ -e "$UD" ] || [ -e "$TD/execution" ]; then t_assert_eq absent present "dry run creates no directory"; else t_assert_eq ok ok "dry run creates no directory"; fi
drive --dry-run
t_assert_eq 0 "$RC" "dry run without a cap exits 0"
t_assert_contains "$OUT" "PLAN cap: none; a real run refuses to start" "dry run reports the missing cap"
drive --dry-run --max-usd 3 --model opus --plugin-dir "$work/pd" --from-wave 4 --stages build
t_assert_contains "$OUT" "PLAN cap: max_usd=3" "cap line"
t_assert_contains "$OUT" "PLAN build: model=opus" "model override"
t_assert_contains "$OUT" "--plugin-dir" "plugin dir passed"
t_assert_contains "$OUT" "--unattended\\ --from-wave\\ 4" "from-wave in the build prompt"
drive --dry-run --allow-unbudgeted --budget-task-dir "$BUD" --budget-key p40 --budget-file "$BUD/c.txt"
t_assert_contains "$OUT" "PLAN metering: harness-verify budget-take $BUD --key p40 --file $BUD/c.txt before every claude launch" "metering line"
if [ -e "$BUD/c.txt" ]; then t_assert_eq absent present "dry run spends no budget"; else t_assert_eq ok ok "dry run spends no budget"; fi
mkproj dry-full
printf '{"profile":"full"}\n' >"$TD/flow-config.json"
drive --dry-run --allow-unbudgeted
t_assert_contains "$OUT" "profile=full stages=task,build,release" "full profile default stages end with release"
mkproj dry-failed
printf '{"status":"failed","phases":{"execution":{"status":"failed"}}}\n' >"$TD/state.json"
drive --dry-run --allow-unbudgeted
t_assert_eq 1 "$RC" "dry run of a failed task exits 1"
t_assert_contains "$OUT" "failing phase: execution" "dry run names the failing phase"

# ---- a failed task is never resumed (decision D-3)
drive --allow-unbudgeted --stages build
t_assert_eq 1 "$RC" "failed task exits 1"
t_assert_eq "STATE: FAILED" "$(status1)" "failed task status"
t_assert_contains "$(status_text)" "never resumes a failed task" "failed task cause"
t_assert_contains "$(status_text)" "failing phase: execution" "failed task names the phase"
t_assert_eq 0 "$(launches)" "failed task launches nothing"

# ---- the happy path: three stages, preflight per stage, session and usage records
mkproj happy
XENV=(STUB_SEQ="ok ok ok")
drive --max-usd 5
t_assert_eq 0 "$RC" "all stages done exit"
t_assert_eq "STATE: DONE" "$(status1)" "done status"
if [ -e "$UD/NEEDS-OWNER" ]; then t_assert_eq absent present "done has no NEEDS-OWNER"; else t_assert_eq ok ok "done has no NEEDS-OWNER"; fi
t_assert_eq 3 "$(launches)" "three launches"
t_assert_contains "$(stublog)" "args=-p /harness:task --task $TID --unattended --model" "task prompt addresses the existing task with --task"
t_assert_not_contains "$(stublog)" "/harness:task $TID" "task prompt has no bare id as first positional"
t_assert_contains "$(stublog)" "args=-p /harness:build $TID --unattended --model" "build prompt has the id as first positional"
t_assert_contains "$(stublog)" "args=-p /harness:release $TID --unattended --model" "release prompt has the id as first positional"
t_assert_contains "$(stublog)" "--model sonnet" "model from the ladder"
t_assert_contains "$(stublog)" "--permission-prompts none" "permission prompts none on launch"
t_assert_contains "$(stublog)" "--output-format stream-json --verbose" "stream-json on launch"
t_assert_not_contains "$(stublog)" "--bare" "launch without --bare"
t_assert_eq 3 "$(wc -l <"$P/preflight.log" | tr -d ' ')" "one preflight per stage"
PLR="$(cd "$PL" && pwd -P)"
for st in task build release; do
  line="$(grep '^launch ' "$P/stub.log" | grep -- "/harness:$st " | head -n 1)"
  t_assert_contains "$line" "--add-dir $PLR " "$st launch passes --add-dir with the plugin root"
done
PR="$(cd "$P" && pwd -P)"
t_assert_contains "$(cat "$P/preflight.log")" "--stage prepare --task $TID --plugin-root $PLR --cwd $PR" "task stage runs the prepare preflight"
t_assert_eq 1 "$(grep -c -- '--stage prepare .*--ensure-isolation' "$P/preflight.log")" "the driver creates the worktree before the task stage"
t_assert_eq 1 "$(grep -c -- '--ensure-isolation' "$P/preflight.log")" "and only then"
t_assert_contains "$(cat "$P/preflight.log")" "--stage build --task $TID" "build preflight"
t_assert_contains "$(cat "$P/preflight.log")" "--stage release --task $TID" "release preflight"
t_assert_eq sess-fixture-1 "$(jq -r '.session_id' "$UD/session.json")" "session id captured"
t_assert_eq 4 "$(wc -l <"$P/.harness/usage.tsv" | tr -d ' ')" "usage.tsv has a header and three lines"
t_assert_contains "$(cat "$P/.harness/usage.tsv")" "$TID	build	sess-fixture-1	0.25" "usage line"
t_assert_eq 1 "$(wc -l <"$P/stub.log.auth" | tr -d ' ')" "one login check"
# the research stage launch holds the web allow rules; the build and release launches hold neither
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") != null and index("WebFetch") != null))' "$P/stub.log.settings/1"
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") == null and index("WebFetch") == null))' "$P/stub.log.settings/2"
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") == null and index("WebFetch") == null))' "$P/stub.log.settings/3"
# the same project: the task and build values differ only in the allow list
t_assert_eq "$(jq -S 'del(.permissions.allow)' "$P/stub.log.settings/2")" "$(jq -S 'del(.permissions.allow)' "$P/stub.log.settings/1")" "the task and build launch values differ only in the allow list"
# a second run finds everything done and launches nothing
drive --max-usd 5
t_assert_eq 0 "$RC" "rerun of a done task exits 0"
t_assert_eq 3 "$(launches)" "rerun launches nothing"

# ---- parked, auth expired, and the notifier text
mkproj parked
XENV=(STUB_SEQ="parked")
drive --max-usd 5 --stages build
t_assert_eq 20 "$RC" "parked exit"
t_assert_eq "STATE: PARKED" "$(status1)" "parked status"
if [ -e "$UD/NEEDS-OWNER" ]; then t_assert_eq ok ok "parked has NEEDS-OWNER"; else t_assert_eq present absent "parked has NEEDS-OWNER"; fi
t_assert_contains "$(cat "$P/notify.log")" "Harness: a run is parked and needs the owner" "fixed parked notification"
mkproj auth
XENV=(STUB_SEQ="auth")
drive --max-usd 5 --stages build
t_assert_eq 21 "$RC" "auth expired exit"
t_assert_eq "STATE: AUTH-EXPIRED" "$(status1)" "auth status"
if [ -e "$UD/NEEDS-OWNER" ]; then t_assert_eq ok ok "auth has NEEDS-OWNER"; else t_assert_eq present absent "auth has NEEDS-OWNER"; fi
mkproj loggedout
XENV=(STUB_AUTH=out)
drive --max-usd 5 --stages build
t_assert_eq 21 "$RC" "logged-out login check exits 21"
t_assert_eq 0 "$(launches)" "logged-out check launches nothing"

# ---- transient retry, retry budget, failed, exit 0 without a done phase
mkproj transient-ok
XENV=(STUB_SEQ="transient ok")
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "transient then ok exits 0"
t_assert_eq 2 "$(launches)" "one retry launched"
t_assert_contains "$(dlog)" "class transient" "transient classified"
mkproj transient-out
XENV=(STUB_SEQ="transient" HARNESS_RUN_RETRIES=1)
drive --max-usd 5 --stages build
t_assert_eq 1 "$RC" "retry budget exhausted exits 1"
t_assert_eq 2 "$(launches)" "initial launch plus one retry"
t_assert_eq "STATE: FAILED" "$(status1)" "failed status"
t_assert_contains "$(status_text)" "retry budget exhausted after transient" "failed cause"
if [ -e "$UD/NEEDS-OWNER" ]; then t_assert_eq absent present "failed has no NEEDS-OWNER"; else t_assert_eq ok ok "failed has no NEEDS-OWNER"; fi
mkproj failed
XENV=(STUB_SEQ="failed" HARNESS_RUN_RETRIES=0)
drive --max-usd 5 --stages build
t_assert_eq 1 "$RC" "failed exit"
t_assert_eq 1 "$(launches)" "no retry with a zero retry budget"
mkproj nodone
XENV=(STUB_SEQ="ok-nodone" HARNESS_RUN_RETRIES=0)
drive --max-usd 5 --stages build
t_assert_eq 1 "$RC" "exit 0 without a done phase is a failure"

# ---- usage limit: wait, probe, relaunch; the owner maximum parks
mkproj limit
NOW_LOCAL="$(python3 -I -c 'import datetime; n = datetime.datetime.now().replace(hour=14, minute=30, second=0, microsecond=0); print(int(n.timestamp()))')"
printf '%s\n' "$NOW_LOCAL" >"$work/limit.clock"
XENV=(STUB_SEQ="limit ok" HARNESS_RUN_CLOCK_FILE="$work/limit.clock")
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "limit then ok exits 0"
t_assert_contains "$(dlog)" "waiting for usage limit until" "waited for the limit"
t_assert_contains "$(stublog)" "probe meter=" "probe after the wait"
t_assert_eq 2 "$(launches)" "stage relaunched after the wait"
mkproj limit-max
printf '{"usage_limit_max_wait_hours": 0}\n' >"$TD/flow-config.json"
XENV=(STUB_SEQ="limit ok" HARNESS_RUN_CLOCK_FILE="$work/limit.clock")
drive --max-usd 5 --stages build
t_assert_eq 20 "$RC" "a wait over the owner maximum parks"
t_assert_contains "$(status_text)" "usage limit wait exceeded the owner maximum" "max wait cause"
t_assert_eq 1 "$(launches)" "no relaunch after the refused wait"

# ---- init assertion: plugin missing, plugin errors
mkproj noplugin
XENV=(STUB_SEQ="noplugin")
drive --max-usd 5 --stages build
t_assert_eq 1 "$RC" "missing plugin fails"
t_assert_eq "STATE: FAILED" "$(status1)" "missing plugin status"
t_assert_contains "$(status_text)" "plugin harness is not loaded" "missing plugin cause"
t_assert_eq 1 "$(launches)" "missing plugin is not retried"
mkproj pluginerr
XENV=(STUB_SEQ="pluginerr")
drive --max-usd 5 --stages build
t_assert_eq 1 "$RC" "plugin errors fail"
t_assert_contains "$(status_text)" "plugin_errors is not empty" "plugin errors cause"

# ---- stuck stream, per-wave deadline, stage timeout, lingering process (fake clock)
BASE="$(python3 -I -c 'import time; print(int(time.time()))')"
mkproj stuck
printf '%s\n' "$BASE" >"$work/stuck.clock"
XENV=(STUB_SEQ="hang ok" HARNESS_RUN_CLOCK_FILE="$work/stuck.clock" STUB_CLOCK_FILE="$work/stuck.clock" STUB_CLOCK_BASE="$BASE" HARNESS_RUN_RETRIES=2)
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "stuck stream is interrupted and retried"
t_assert_contains "$(dlog)" "stream silent for 90 minutes" "watchdog message"
t_assert_eq 2 "$(launches)" "stuck launch plus retry"
mkproj wave
mkdir -p "$TD/plan"
printf '{"waves":[{"id":0,"parts":["01"],"time_budget_min":30}]}\n' >"$TD/plan/waves.json"
printf '{"status":"executing","phases":{"execution":{"status":"in_progress","waves_total":1,"waves_done":0}}}\n' >"$TD/state.json"
printf '%s\n' "$BASE" >"$work/wave.clock"
XENV=(STUB_SEQ="wave" HARNESS_RUN_CLOCK_FILE="$work/wave.clock" STUB_CLOCK_FILE="$work/wave.clock" STUB_CLOCK_BASE="$BASE")
drive --max-usd 5 --stages build
t_assert_eq 20 "$RC" "a wave over its deadline parks"
t_assert_eq "STATE: PARKED" "$(status1)" "deadline status"
t_assert_contains "$(status_text)" "wave 0 exceeded time_budget_min 30" "deadline cause"
t_assert_contains "$(cat "$UD/PARKED.md")" "wave 0 exceeded time_budget_min 30" "deadline parked entry"
mkproj slow
printf '%s\n' "$BASE" >"$work/slow.clock"
XENV=(STUB_SEQ="slow" HARNESS_RUN_CLOCK_FILE="$work/slow.clock" STUB_CLOCK_FILE="$work/slow.clock" STUB_CLOCK_BASE="$BASE" HARNESS_RUN_STAGE_TIMEOUT_S=60 HARNESS_RUN_RETRIES=0)
drive --max-usd 5 --stages build
t_assert_eq 1 "$RC" "a stage over its timeout fails"
t_assert_contains "$(dlog)" "stage timeout of 60 seconds" "timeout message"
mkproj linger
XENV=(STUB_SEQ="ok-linger")
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "a process that outlives its result event is ended and counted as ok"
t_assert_contains "$(dlog)" "kept running after its result event" "linger message"

# ---- cost cap
mkproj cap
XENV=(STUB_SEQ="ok ok ok")
drive --max-usd 0.30
t_assert_eq 1 "$RC" "cost cap stops the run"
t_assert_eq 2 "$(launches)" "two launches before the cap"
t_assert_contains "$(status_text)" "USD cap reached" "cap cause"
mkproj cap-env
XENV=(STUB_SEQ="ok ok ok" HARNESS_MAX_USD_PER_RUN=5)
drive
t_assert_eq 0 "$RC" "the environment cap satisfies the fail-closed start"
mkproj cap-allow
XENV=(STUB_SEQ="ok ok ok")
drive --allow-unbudgeted
t_assert_eq 0 "$RC" "--allow-unbudgeted starts without a cap"

# ---- --resume uses the stored session id, only for its stage
mkproj resume
mkdir -p "$UD"
printf '{"session_id":"sess-abc","stage":"build"}\n' >"$UD/session.json"
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build --resume
t_assert_eq 0 "$RC" "resume run exit"
t_assert_contains "$(stublog)" "--resume sess-abc" "stored session id passed"
t_assert_eq sess-fixture-1 "$(jq -r '.session_id' "$UD/session.json")" "session record refreshed"

# ---- STOP file
mkproj stop-pre
mkdir -p "$UD"
: >"$UD/STOP"
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
t_assert_eq 20 "$RC" "a STOP file refuses the start"
t_assert_eq 0 "$(launches)" "STOP before the start launches nothing"
mkproj stop-mid
XENV=(STUB_SEQ="stop")
drive --max-usd 5 --stages build
t_assert_eq 20 "$RC" "a STOP file written during a stage parks"
t_assert_eq "STATE: PARKED" "$(status1)" "stop status"
t_assert_contains "$(status_text)" "STOP file present" "stop cause"

# ---- stage process group: no process of the stage group outlives any stop cause
# poll_file <path>: bounded poll, 50 x 0.2 s, succeeds once the file is non-empty.
poll_file() {
  local n=0
  while [ "$n" -lt 50 ]; do
    if [ -s "$1" ]; then return 0; fi
    /bin/sleep 0.2
    n=$((n + 1))
  done
  return 1
}
# group_live <pgid>: prints the pids of live (not zombie) members of the group. A failed listing returns 1.
group_live() {
  local rows
  rows="$(h_proc list)" || return 1
  printf '%s\n' "$rows" | awk -v g="$1" '$3 == g && $4 !~ /^Z/ { print $1 }'
}
# poll_group_gone <pgid>: bounded poll, 25 x 0.2 s, succeeds once no live member is left.
# A failed listing fails at once: it is never read as an empty group.
poll_group_gone() {
  local n=0 live
  while [ "$n" -lt 25 ]; do
    live="$(group_live "$1")" || return 1
    if [ -z "$live" ]; then return 0; fi
    /bin/sleep 0.2
    n=$((n + 1))
  done
  return 1
}
# pid_live <pid>: succeeds while the pid is a live (not zombie) process. A failed listing is a failed
# assertion and counts as live, so the cleanup still kills.
pid_live() {
  local rows
  if ! rows="$(h_proc list)"; then
    t__fail "pid_live: process listing failed"
    return 0
  fi
  printf '%s\n' "$rows" | awk -v p="$1" '$1 == p && $4 !~ /^Z/ { f = 1 } END { exit !f }'
}
# reap_pid <pid>: TERM, bounded wait, KILL; does nothing for an empty argument; always by pid.
reap_pid() {
  local n=0
  if [ -z "${1:-}" ]; then return 0; fi
  kill "$1" 2>/dev/null || true
  while [ "$n" -lt 10 ]; do
    if ! pid_live "$1"; then return 0; fi
    /bin/sleep 0.2
    n=$((n + 1))
  done
  kill -KILL "$1" 2>/dev/null || true
  return 0
}
# own_pgid: prints the process group of this test runner; prints nothing when the listing fails.
own_pgid() {
  local rows
  rows="$(h_proc list)" || return 0
  printf '%s\n' "$rows" | awk -v p="$$" '$1 == p { print $3 }'
}
# reap_group <pid> <pgid> [<child>]: the only group-wide kill of this file. It is sent only when the group
# id is numeric, equals the stage pid and differs from the group of this test runner, which must have been
# read; in every other case (a failed listing included) the processes are killed by pid.
reap_group() {
  local own
  own="$(own_pgid)"
  case "${2:-}" in
    '' | *[!0-9]*) ;;
    *)
      if [ "$2" = "${1:-}" ] && [ -n "$own" ] && [ "$2" != "$own" ]; then
        kill -KILL -- "-$2" 2>/dev/null || true
        return 0
      fi
      ;;
  esac
  reap_pid "${1:-}"
  reap_pid "${3:-}"
}
# load_pids <launch-number>: the pids the stub recorded for that launch (empty when a file is missing).
S_PID="" S_PGID="" S_CHILD="" S_DET=""
load_pids() {
  local f="$P/stub.log.pids/$1"
  S_PID="" S_PGID="" S_CHILD="" S_DET=""
  poll_file "$f.ready" || true
  if [ -f "$f.leader" ]; then
    S_PID="$(sed -n 's/^pid=\([0-9]*\) .*/\1/p' "$f.leader" | head -n 1)"
    S_PGID="$(sed -n 's/.* pgid=\([0-9]*\).*/\1/p' "$f.leader" | head -n 1)"
  fi
  if [ -f "$f.child" ]; then S_CHILD="$(tr -d ' \n' <"$f.child")"; fi
  if [ -f "$f.detached" ]; then S_DET="$(tr -d ' \n' <"$f.detached")"; fi
}
is_num() {
  case "${1:-}" in
    '' | *[!0-9]*) return 1 ;;
  esac
  return 0
}
# assert_group_stopped <label>: the stage led its own group and nothing of that group is alive.
assert_group_stopped() {
  local own gone=ok
  own="$(own_pgid)"
  if ! is_num "$own"; then t__fail "$1: the runner group could not be read"; fi
  if is_num "$S_PID" && is_num "$S_PGID"; then t_assert_eq ok ok "$1: the stub recorded a numeric pid and group"; else t_assert_eq numeric "pid=$S_PID pgid=$S_PGID" "$1: the stub recorded a numeric pid and group"; fi
  t_assert_eq "$S_PID" "$S_PGID" "$1: the stage leads its own group"
  if [ "$S_PGID" != "$own" ]; then t_assert_eq ok ok "$1: the stage group differs from the runner group"; else t_assert_eq different same "$1: the stage group differs from the runner group"; fi
  if is_num "$S_PGID" && poll_group_gone "$S_PGID"; then
    t_assert_eq ok ok "$1: no process of the stage group is alive"
  else
    gone=alive
    reap_group "$S_PID" "$S_PGID" "$S_CHILD"
    t_assert_eq ok "$gone" "$1: no process of the stage group is alive"
  fi
  if [ -n "$S_CHILD" ] && pid_live "$S_CHILD"; then
    reap_pid "$S_CHILD"
    t_assert_eq gone alive "$1: the in-group child is gone"
  else
    t_assert_eq ok ok "$1: the in-group child is gone"
  fi
  t_assert_not_contains "$(dlog)" "SURVIVOR " "$1: no survivor is reported for a clean group stop"
}
# assert_pids_reaped <label>: no process the stub recorded is alive.
assert_pids_reaped() {
  local who p
  for who in S_PID S_CHILD S_DET; do
    eval "p=\${$who}"
    if [ -z "$p" ]; then continue; fi
    if pid_live "$p"; then
      reap_pid "$p"
      t_assert_eq gone alive "$1: recorded process $who is not alive"
    else
      t_assert_eq ok ok "$1: recorded process $who is not alive"
    fi
  done
}

mkproj pg-stop
XENV=(STUB_SEQ="stop+child")
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 20 "$RC" "group stop on a STOP file: exit"
t_assert_eq "STATE: PARKED" "$(status1)" "group stop on a STOP file: status"
t_assert_contains "$(dlog)" "STOP requested, stopping stage build" "group stop on a STOP file: log verb"
assert_group_stopped "STOP file"
assert_pids_reaped "STOP file"

mkproj pg-stuck
printf '%s\n' "$BASE" >"$work/pg-stuck.clock"
XENV=(STUB_SEQ="hang+child ok" HARNESS_RUN_CLOCK_FILE="$work/pg-stuck.clock" STUB_CLOCK_FILE="$work/pg-stuck.clock" STUB_CLOCK_BASE="$BASE" HARNESS_RUN_RETRIES=2)
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 0 "$RC" "group stop on a stuck stream: exit"
t_assert_eq 2 "$(launches)" "group stop on a stuck stream: launch plus retry"
t_assert_contains "$(dlog)" "stream silent for 90 minutes" "group stop on a stuck stream: watchdog message"
assert_group_stopped "stuck stream"
assert_pids_reaped "stuck stream"

mkproj pg-wave
mkdir -p "$TD/plan"
printf '{"waves":[{"id":0,"parts":["01"],"time_budget_min":30}]}\n' >"$TD/plan/waves.json"
printf '{"status":"executing","phases":{"execution":{"status":"in_progress","waves_total":1,"waves_done":0}}}\n' >"$TD/state.json"
printf '%s\n' "$BASE" >"$work/pg-wave.clock"
XENV=(STUB_SEQ="wave+child" HARNESS_RUN_CLOCK_FILE="$work/pg-wave.clock" STUB_CLOCK_FILE="$work/pg-wave.clock" STUB_CLOCK_BASE="$BASE")
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 20 "$RC" "group stop on a wave deadline: exit"
t_assert_contains "$(status_text)" "wave 0 exceeded time_budget_min 30" "group stop on a wave deadline: cause"
assert_group_stopped "wave deadline"
assert_pids_reaped "wave deadline"

mkproj pg-slow
printf '%s\n' "$BASE" >"$work/pg-slow.clock"
XENV=(STUB_SEQ="slow+child" HARNESS_RUN_CLOCK_FILE="$work/pg-slow.clock" STUB_CLOCK_FILE="$work/pg-slow.clock" STUB_CLOCK_BASE="$BASE" HARNESS_RUN_STAGE_TIMEOUT_S=60 HARNESS_RUN_RETRIES=0)
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 1 "$RC" "group stop on a stage timeout: exit"
t_assert_contains "$(dlog)" "stage timeout of 60 seconds" "group stop on a stage timeout: message"
assert_group_stopped "stage timeout"
assert_pids_reaped "stage timeout"

mkproj pg-linger
XENV=(STUB_SEQ="ok-linger+child")
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 0 "$RC" "group stop on a lingering result: exit"
t_assert_contains "$(dlog)" "kept running after its result event" "group stop on a lingering result: message"
assert_group_stopped "result linger"
assert_pids_reaped "result linger"

mkproj pg-init
XENV=(STUB_SEQ="noplugin+child")
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 1 "$RC" "group stop on an init failure: exit"
t_assert_contains "$(status_text)" "plugin harness is not loaded" "group stop on an init failure: cause"
assert_group_stopped "init failure"
assert_pids_reaped "init failure"

# a grandchild that left the group with a new session is reported, never killed by the driver
mkproj pg-detach
XENV=(STUB_SEQ="stop+child+detach")
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 20 "$RC" "detached survivor: exit"
det_alive=no
if is_num "$S_DET" && pid_live "$S_DET"; then det_alive=yes; fi
t_assert_eq yes "$det_alive" "detached survivor: the new-session process outlived the group stop"
if is_num "$S_PGID" && poll_group_gone "$S_PGID"; then
  t_assert_eq ok ok "detached survivor: the stage group is gone"
else
  reap_group "$S_PID" "$S_PGID" "$S_CHILD"
  t_assert_eq ok alive "detached survivor: the stage group is gone"
fi
t_assert_contains "$(dlog)" "SURVIVOR build: pid=$S_DET " "detached survivor: reported in the driver log"
t_assert_eq 1 "$(dlog | grep -c 'SURVIVOR build: ' || true)" "detached survivor: exactly one survivor line"
t_assert_not_contains "$(dlog)" "SURVIVOR build: pid=$S_CHILD " "detached survivor: the in-group child is not reported"
reap_pid "$S_DET"
if is_num "$S_DET" && pid_live "$S_DET"; then t_assert_eq gone alive "detached survivor: the reaped process is gone"; else t_assert_eq ok ok "detached survivor: the reaped process is gone"; fi
assert_pids_reaped "detached survivor"

# a stage that ignores TERM is killed after the grace
mkproj pg-trapterm
XENV=(STUB_SEQ="stop+child+trapterm")
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 20 "$RC" "TERM-ignoring stage: exit"
assert_group_stopped "TERM-ignoring stage"
assert_pids_reaped "TERM-ignoring stage"

# ---- preflight refusal
mkproj pf
XENV=(STUB_SEQ="ok" STUB_PREFLIGHT_RC=12)
drive --max-usd 5 --stages build
t_assert_eq 1 "$RC" "a refused preflight fails"
t_assert_contains "$(status_text)" "preflight refused stage build (exit 12)" "preflight cause"
t_assert_eq 0 "$(launches)" "a refused preflight launches nothing"

# ---- one driver per task
mkproj lock
mkdir -p "$TD/execution/locks"
"$PL/bin/harness-lock" driver --scope "dir:$TD/execution/locks" -- /bin/sleep 4 2>/dev/null &
holder=$!
LOCKWAIT=0
while [ ! -d "$TD/execution/locks/driver.lock" ] && [ "$LOCKWAIT" -lt 100 ]; do
  /bin/sleep 0.1
  LOCKWAIT=$((LOCKWAIT + 1))
done
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
t_assert_eq 1 "$RC" "a second driver for the same task exits 1"
t_assert_contains "$OUT" "another driver is already running" "lock message"
t_assert_eq 0 "$(launches)" "the second driver launches nothing"
wait "$holder" || true

# ---- simulations
mkproj sim
drive --simulate usage-limit
t_assert_eq 0 "$RC" "simulated usage limit exit"
t_assert_eq "STATE: WAITING-USAGE-LIMIT" "$(status1)" "simulated limit status"
t_assert_contains "$(status_text)" "resume_after: 20" "simulated limit carries resume_after"
t_assert_eq 0 "$(launches)" "simulation launches nothing"
drive --simulate parked
t_assert_eq 20 "$RC" "simulated park"
drive --simulate auth-expired
t_assert_eq 21 "$RC" "simulated auth expiry"
drive --simulate failed
t_assert_eq 1 "$RC" "simulated failure"
drive --simulate bogus
t_assert_eq 2 "$RC" "bad simulation value"

# ---- permission allowlist: every stage launch carries --allowedTools and --disallowedTools from the template
# rule_list <flag> <log line>: the value that follows a flag in a stub log line (the stub joins its arguments
# with spaces and rules contain spaces, so the value runs up to the next " --" option)
rule_list() { printf '%s\n' "$2" | sed -e "s/.*$1 //" -e 's/ --.*//'; }
has_rule() { # <comma list> <rule>
  case ",$1," in *",$2,"*) return 0 ;; esac
  return 1
}
# gates tier contract (R-HOT-1 and the H1 gates-tier decision): no allowed rule grants execution through a prefix
EXEC_RE='^Bash\((bash|sh|zsh|dash|env|xargs|eval|python[0-9.]*|node|npx)([ :*)]|$)'
exec_hits() { grep -E "$EXEC_RE" || true; }
mkproj perms
XENV=(STUB_SEQ="ok ok ok")
drive --max-usd 5
t_assert_eq 0 "$RC" "allowlist run exit"
t_assert_eq 3 "$(launches)" "allowlist run launches three stages"
for st in task build release; do
  line="$(grep '^launch ' "$P/stub.log" | grep -- "/harness:$st " | head -n 1)"
  al="$(rule_list --allowedTools "$line")"
  dn="$(rule_list --disallowedTools "$line")"
  t_assert_contains "$line" "--allowedTools " "$st launch passes --allowedTools"
  t_assert_contains "$line" "--disallowedTools " "$st launch passes --disallowedTools"
  for r in Read Edit Write Glob Grep 'Bash(harness-state:*)' 'Bash(harness-verify:*)' 'Bash(harness-ladder:*)' 'Bash(jq:*)' 'Bash(git status:*)'; do
    if has_rule "$al" "$r"; then t_assert_eq ok ok "$st allows $r"; else t_assert_eq "$r" "missing" "$st allows $r"; fi
  done
  t_assert_eq "" "$(printf '%s\n' "$al" | tr ',' '\n' | exec_hits)" "$st allows no exec-prefix rule"
  t_assert_not_contains "$al" 'Bash(bash:*)' "$st allows no bash prefix"
  t_assert_not_contains "$al" 'Bash(env:*)' "$st allows no env prefix"
  for r in 'Bash(git push:*)' 'Bash(git reset:*)' 'Bash(git clean:*)' 'Bash(git branch -D:*)' 'Bash(git commit:*)' 'Bash(git merge:*)' 'Bash(git rebase:*)' 'Bash(rm -rf:*)' 'Bash(curl:*)' 'Bash(wget:*)' 'Bash(ssh:*)' 'Bash(scp:*)'; do
    if has_rule "$dn" "$r"; then t_assert_eq ok ok "$st denies $r"; else t_assert_eq "$r" "missing" "$st denies $r"; fi
  done
done
# no allowed rule may open a prefix the deny list closes
for bad in 'git push' 'git reset' 'git clean' 'git commit' 'git merge' 'git rebase' 'curl' 'wget' 'ssh' 'scp' 'rm -rf'; do
  if has_rule "$al" "Bash($bad:*)"; then t_assert_eq "no allowed $bad" "allowed" "no allowed $bad rule"; else t_assert_eq ok ok "no allowed $bad rule"; fi
done
t_assert_not_contains "$al" "Bash(*" "no catch-all Bash rule"
# the dry run prints both lists
mkproj perms-dry
drive --dry-run --allow-unbudgeted
t_assert_contains "$OUT" "PLAN allowed: Read,Edit,Write,Glob,Grep,Bash(harness-state:*)" "dry run prints the allowed list"
t_assert_not_contains "$OUT" 'Bash(bash:*)' "dry run does not allow the bash prefix"
t_assert_not_contains "$OUT" 'Bash(env:*)' "dry run does not allow the env prefix"
t_assert_contains "$OUT" "PLAN denied: Bash(git push:*),Bash(git reset:*)" "dry run prints the denied list"
t_assert_contains "$OUT" "--allowedTools" "dry run command carries --allowedTools"
t_assert_contains "$OUT" "PLAN add-dir: $PLR" "dry run prints the add-dir plugin root"
t_assert_contains "$OUT" "--add-dir $PLR" "dry run command carries --add-dir"
# HARNESS_RUN_NO_GATE_SHELL=1 drops the gates tier
mkproj perms-dry-nogate
XENV=(HARNESS_RUN_NO_GATE_SHELL=1)
drive --dry-run --allow-unbudgeted
t_assert_not_contains "$OUT" "Bash(bash:*)" "NO_GATE_SHELL leaves no Bash(bash:*) rule"
t_assert_not_contains "$OUT" "Bash(env:*)" "NO_GATE_SHELL leaves no Bash(env:*) rule"
t_assert_contains "$OUT" "Bash(harness-state:*)" "NO_GATE_SHELL keeps the core tier"
mkproj perms-nogate
XENV=(STUB_SEQ="ok" HARNESS_RUN_NO_GATE_SHELL=1)
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "NO_GATE_SHELL run exit"
line="$(grep '^launch ' "$P/stub.log" | head -n 1)"
if has_rule "$(rule_list --allowedTools "$line")" 'Bash(bash:*)'; then t_assert_eq absent present "launch with NO_GATE_SHELL allows no bash prefix"; else t_assert_eq ok ok "launch with NO_GATE_SHELL allows no bash prefix"; fi
t_assert_contains "$(rule_list --disallowedTools "$line")" "Bash(git push:*)" "NO_GATE_SHELL keeps the deny list"
# HARNESS_RUN_ALLOWED_TOOLS replaces the allowed list entirely, the deny list stays
mkproj perms-override
XENV=(STUB_SEQ="ok" HARNESS_RUN_ALLOWED_TOOLS="Read,Bash(harness-state:*)")
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "override run exit"
line="$(grep '^launch ' "$P/stub.log" | head -n 1)"
t_assert_eq "Read,Bash(harness-state:*)" "$(rule_list --allowedTools "$line")" "the override replaces the allowed list"
t_assert_contains "$(rule_list --disallowedTools "$line")" "Bash(git commit:*)" "the override keeps the deny list"
mkproj perms-dry-badov
XENV=(HARNESS_RUN_ALLOWED_TOOLS="Read,,Edit")
drive --dry-run --allow-unbudgeted
t_assert_eq 2 "$RC" "an override with an empty entry exits 2"
# the real template: no exec-prefix rule in any allowed tier, gates tier is an empty array
TPL="$root/plugins/harness/docs/templates/unattended-allowlist.json"
t_assert_eq "" "$(jq -r '.core[], .gates[]' "$TPL" | exec_hits)" "the template allows no exec-prefix rule"
t_assert_eq true "$(jq '.gates == []' "$TPL")" "the gates tier is an empty array"
# the scan turns red for each exec form pushed into the gates tier
NEG="$work/neg-allowlist.json"
for r in 'Bash(bash:*)' 'Bash(bash -c:*)' 'Bash(env:*)'; do
  jq --arg r "$r" '.gates += [$r]' "$TPL" >"$NEG"
  t_assert_eq "$r" "$(jq -r '.core[], .gates[]' "$NEG" | exec_hits)" "the scan reports $r pushed into gates"
done
# mechanism: a non-empty gates tier is allowed unless HARNESS_RUN_NO_GATE_SHELL is set
PL5="$work/plugin-gates-fixture"
cp -R "$PL" "$PL5"
jq '.gates = ["Bash(harness-fixture:*)"]' "$TPL" >"$PL5/docs/templates/unattended-allowlist.json"
RUN="$PL5/bin/harness-run"
mkproj perms-gates-mech
drive --dry-run --allow-unbudgeted
t_assert_contains "$OUT" 'Bash(harness-fixture:*)' "a populated gates tier reaches the allowed list"
mkproj perms-gates-mech-off
XENV=(HARNESS_RUN_NO_GATE_SHELL=1)
drive --dry-run --allow-unbudgeted
t_assert_not_contains "$OUT" 'Bash(harness-fixture:*)' "NO_GATE_SHELL drops a populated gates tier"
t_assert_contains "$OUT" 'Bash(harness-state:*)' "NO_GATE_SHELL keeps the core tier with a populated gates tier"
RUN="$PL/bin/harness-run"
# a missing or malformed template: exit 2, nothing launched
PL3="$work/plugin-badtpl"
cp -R "$PL" "$PL3"
TPL3="$PL3/docs/templates/unattended-allowlist.json"
printf '{"schema": 1, "core": [' >"$TPL3"
mkproj perms-bad
XENV=(STUB_SEQ="ok")
RC=0
OUT="$(env HARNESS_PROJECT_ROOT="$P" PATH="$STUBS:$PATH" STUB_FIXTURES="$FX" STUB_LOG="$P/stub.log" STUB_TASK_DIR="$TD" STUB_UD="$UD" \
  STUB_PREFLIGHT_LOG="$P/preflight.log" STUB_NOTIFY_LOG="$P/notify.log" STUB_SEQ=ok "$PL3/bin/harness-run" --task "$TID" --max-usd 5 --stages build 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "a malformed template exits 2"
t_assert_contains "$OUT" "allowlist template is malformed" "malformed template message"
t_assert_eq 0 "$(launches)" "a malformed template launches nothing"
printf '{"schema": 2, "core": ["Read"], "gates": [], "deny": ["Bash(curl:*)"]}\n' >"$TPL3"
RC=0
OUT="$(env HARNESS_PROJECT_ROOT="$P" PATH="$STUBS:$PATH" "$PL3/bin/harness-run" --task "$TID" --dry-run 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "a template with another schema exits 2"
rm -f "$TPL3"
RC=0
OUT="$(env HARNESS_PROJECT_ROOT="$P" PATH="$STUBS:$PATH" "$PL3/bin/harness-run" --task "$TID" --dry-run 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "a missing template exits 2"
t_assert_contains "$OUT" "allowlist template is missing" "missing template message"
t_assert_eq 0 "$(launches)" "a missing template launches nothing"

# ---- launch template, mode and preconditions
# The stub records every launch argument on its own line in $P/stub.log.argv/<n> and the value after --settings in
# $P/stub.log.settings/<n>. Assertions compare whole tokens, never substrings: the settings value itself holds
# autoAllowBashIfSandboxed, which a substring test for the mode auto would match.
argv_file() { printf '%s\n' "$P/stub.log.argv/$1"; }
settings_file() { printf '%s\n' "$P/stub.log.settings/$1"; }
ARGV=()
# argv_load <n>: the tokens of launch <n> in ARGV; fails when the launch left no argument file
argv_load() {
  local f l
  ARGV=()
  f="$(argv_file "$1")"
  [ -f "$f" ] || return 1
  while IFS= read -r l; do
    ARGV[${#ARGV[@]}]="$l"
  done <"$f"
  return 0
}
# argv_pair <n> <flag> <value>: succeeds when <value> is the token right after any occurrence of <flag>
# shellcheck disable=SC2329 # invoked through t_assert_exit
argv_pair() {
  local i=0
  argv_load "$1" || return 1
  while [ "$i" -lt $((${#ARGV[@]} - 1)) ]; do
    if [ "${ARGV[$i]}" = "$2" ] && [ "${ARGV[$((i + 1))]}" = "$3" ]; then return 0; fi
    i=$((i + 1))
  done
  return 1
}
# argv_has <n> <token>: succeeds when a token equals <token> exactly
argv_has() {
  local t
  argv_load "$1" || return 1
  for t in ${ARGV[@]+"${ARGV[@]}"}; do
    if [ "$t" = "$2" ]; then return 0; fi
  done
  return 1
}
# argv_after <n> <flag>: prints the token after the first occurrence of <flag>
argv_after() {
  local i=0
  argv_load "$1" || return 1
  while [ "$i" -lt $((${#ARGV[@]} - 1)) ]; do
    if [ "${ARGV[$i]}" = "$2" ]; then
      printf '%s\n' "${ARGV[$((i + 1))]}"
      return 0
    fi
    i=$((i + 1))
  done
  return 1
}
# argv_has_yn <n> <token>: prints yes or no, so a negative result can go through t_assert_eq
argv_has_yn() { if argv_has "$@"; then echo yes; else echo no; fi; }
# mkgrad <name>: a scratch project that the android pack detects (a gradlew file)
mkgrad() {
  mkproj "$1"
  : >"$P/gradlew"
}
# check_launch_argv <n>: the mode, prompt, settings and data-dir tokens of launch <n>, and no other mode token
check_launch_argv() {
  local m
  t_assert_exit 0 argv_pair "$1" --permission-mode dontAsk
  t_assert_exit 0 argv_pair "$1" --permission-prompts none
  t_assert_exit 0 argv_has "$1" --settings
  t_assert_exit 0 argv_pair "$1" --add-dir "$HARNESS_HOME"
  for m in auto acceptEdits plan bypassPermissions manual; do
    t_assert_exit 1 argv_has "$1" "$m"
  done
  t_assert_eq "$(cat "$(settings_file "$1")")" "$(argv_after "$1" --settings)" "launch $1: the --settings token is the recorded settings value"
}

# approval fixture: a plugin copy whose android pack approves two hosts
PLA="$work/plugin-approved"
cp -R "$PL" "$PLA"
printf '{"schema":1,"hosts":["fixture.example","*.fixture.test"]}\n' >"$PLA/packs/android/network-hosts.json"

# before any approval: strict allowlist, empty domain list, no broad web rule
mkgrad launch-before
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "launch before approval exits 0"
t_assert_eq 1 "$(launches)" "launch before approval starts one launch"
check_launch_argv 1
BEFORE_SETTINGS="$(settings_file 1)"
t_assert_exit 0 jq -e '.sandbox.autoAllowBashIfSandboxed == true' "$BEFORE_SETTINGS"
t_assert_exit 0 jq -e '.sandbox.enabled == true' "$BEFORE_SETTINGS"
t_assert_exit 0 jq -e '.sandbox.failIfUnavailable == true' "$BEFORE_SETTINGS"
t_assert_exit 0 jq -e '.sandbox.allowUnsandboxedCommands == false' "$BEFORE_SETTINGS"
t_assert_exit 0 jq -e '.sandbox.network.strictAllowlist == true' "$BEFORE_SETTINGS"
t_assert_exit 0 jq -e '(.sandbox.network.allowedDomains | length) == 0' "$BEFORE_SETTINGS"
t_assert_exit 0 jq -e '((.permissions.allow // []) | index("WebFetch(domain:*)")) == null' "$BEFORE_SETTINGS"
t_assert_eq no "$(argv_has_yn 1 --plugin-dir)" "a run without --plugin-dir passes no --plugin-dir"
t_assert_exit 0 jq -e '((.permissions.allow // []) | index("WebSearch")) == null' "$BEFORE_SETTINGS"
t_assert_exit 0 jq -e '((.permissions.allow // []) | index("WebFetch")) == null' "$BEFORE_SETTINGS"

# after approval: the approved hosts of the detected pack, strict allowlist still on
RUN="$PLA/bin/harness-run"
mkgrad launch-after
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
RUN="$PL/bin/harness-run"
t_assert_eq 0 "$RC" "launch after approval exits 0"
t_assert_eq 1 "$(launches)" "launch after approval starts one launch"
check_launch_argv 1
AFTER_SETTINGS="$(settings_file 1)"
# shellcheck disable=SC2016 # jq variables, not shell expansions
t_assert_exit 0 jq -e --argjson h '["fixture.example","*.fixture.test"]' '.sandbox.network.allowedDomains == $h' "$AFTER_SETTINGS"
t_assert_exit 0 jq -e '.sandbox.network.strictAllowlist == true' "$AFTER_SETTINGS"
# negative control: the emptiness check of the before-approval case fails when the approved list is planted
t_assert_exit 1 jq -e '(.sandbox.network.allowedDomains | length) == 0' "$AFTER_SETTINGS"
t_assert_exit 0 jq -e '((.permissions.allow // []) | index("WebSearch")) == null' "$AFTER_SETTINGS"
t_assert_exit 0 jq -e '((.permissions.allow // []) | index("WebFetch")) == null' "$AFTER_SETTINGS"
# a project the pack does not detect keeps an empty list even under the approving plugin copy
RUN="$PLA/bin/harness-run"
mkproj launch-undetected
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
RUN="$PL/bin/harness-run"
t_assert_eq 0 "$RC" "launch without a detected pack exits 0"
t_assert_exit 0 jq -e '(.sandbox.network.allowedDomains | length) == 0' "$(settings_file 1)"

# a research stage alone: the launch holds the web allow rules, and the sandbox guard values stay the same
mkgrad launch-task
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages task
t_assert_eq 0 "$RC" "a research stage launch exits 0"
t_assert_eq 1 "$(launches)" "a research stage starts one launch"
check_launch_argv 1
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") != null and index("WebFetch") != null))' "$(settings_file 1)"
t_assert_exit 0 jq -e '.sandbox.network.strictAllowlist == true and .sandbox.enabled == true' "$(settings_file 1)"

# the permission mode: dontAsk, empty and unset all launch with dontAsk
for mv in dontAsk ""; do
  mkgrad "launch-mode-${mv:-empty}"
  XENV=(HARNESS_RUN_PERMISSION_MODE="$mv")
  drive --dry-run --allow-unbudgeted --stages build
  t_assert_eq 0 "$RC" "mode [${mv:-empty}] dry run exits 0"
  t_assert_contains "$OUT" "--permission-mode dontAsk" "mode [${mv:-empty}] plans --permission-mode dontAsk"
done
mkgrad launch-mode-unset
drive --dry-run --allow-unbudgeted --stages build
t_assert_eq 0 "$RC" "an unset mode dry run exits 0"
t_assert_contains "$OUT" "--permission-mode dontAsk" "an unset mode plans --permission-mode dontAsk"

# refused <label> <needle>...: exit 2, nothing launched, the guard's own refusal line and every needle
refused() {
  local label="$1" n
  shift
  t_assert_eq 2 "$RC" "$label: exit 2"
  t_assert_eq 0 "$(launches)" "$label: nothing launched"
  t_assert_contains "$OUT" "launch refused:" "$label: refusal line"
  for n in "$@"; do
    t_assert_contains "$OUT" "$n" "$label: names $n"
  done
}
# P-1: the claude version must be pinned
mkgrad refuse-version
XENV=(STUB_SEQ="ok" STUB_CLAUDE_VERSION=9.9.9)
drive --max-usd 5 --stages build
refused "unpinned claude version" 9.9.9 cli-pins.json
t_assert_not_contains "$OUT" "unknown argument" "the version refusal is the guard's own wording"
mkgrad refuse-version-dry
XENV=(STUB_CLAUDE_VERSION=9.9.9)
drive --dry-run --allow-unbudgeted
refused "unpinned claude version on a dry run" 9.9.9 cli-pins.json
t_assert_not_contains "$OUT" "PLAN build:" "a refused dry run prints no plan line"
# P-2: srt must be on PATH
mkdir -p "$work/nosrt"
IFS=: read -r -a nosrt_dirs <<<"$PATH"
for d in "${nosrt_dirs[@]}"; do
  if [ -d "$d" ]; then ln -s "$d"/* "$work/nosrt"/ 2>/dev/null || true; fi
done
rm -f "$work/nosrt/srt"
hash -r
s="$(PATH="$work/nosrt" command -v srt 2>/dev/null || true)"
hash -r
if [ -n "$s" ]; then
  echo "DEFERRED (tool-present-in-path:srt): bash tools/tests/test-run.sh  # absent-srt case"
else
  mkgrad refuse-srt
  XENV=(STUB_SEQ="ok" PATH="$STUBS:$work/nosrt")
  drive --max-usd 5 --stages build
  hash -r
  refused "absent srt" @anthropic-ai/sandbox-runtime
fi
# P-3: CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is refused, set or empty
mkgrad refuse-scrub-one
XENV=(STUB_SEQ="ok" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1)
drive --max-usd 5 --stages build
refused "scrub variable set" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB
mkgrad refuse-scrub-empty
XENV=(STUB_SEQ="ok" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=)
drive --max-usd 5 --stages build
refused "scrub variable empty" CLAUDE_CODE_SUBPROCESS_ENV_SCRUB
# P-4: every mode other than dontAsk is refused
for mv in auto acceptEdits plan bypassPermissions manual; do
  mkgrad "refuse-mode-$mv"
  XENV=(STUB_SEQ="ok" HARNESS_RUN_PERMISSION_MODE="$mv")
  drive --max-usd 5 --stages build
  refused "mode $mv" "HARNESS_RUN_PERMISSION_MODE=$mv"
done
# P-5: autoAllowBashIfSandboxed must be true in the template
PLB="$work/plugin-auto-false"
cp -R "$PL" "$PLB"
jq '.sandbox.autoAllowBashIfSandboxed = false' "$PL/docs/templates/unattended-settings.json" >"$PLB/docs/templates/unattended-settings.json"
RUN="$PLB/bin/harness-run"
mkgrad refuse-auto-false
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
RUN="$PL/bin/harness-run"
refused "autoAllowBashIfSandboxed false" autoAllowBashIfSandboxed
PLC="$work/plugin-auto-missing"
cp -R "$PL" "$PLC"
jq 'del(.sandbox.autoAllowBashIfSandboxed)' "$PL/docs/templates/unattended-settings.json" >"$PLC/docs/templates/unattended-settings.json"
RUN="$PLC/bin/harness-run"
mkgrad refuse-auto-missing
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
RUN="$PL/bin/harness-run"
refused "autoAllowBashIfSandboxed missing" autoAllowBashIfSandboxed

# NFR-8: a plugin dir under the project's .worktrees is refused, also through a symlink; one outside is passed on
mkgrad refuse-worktree-dir
mkdir -p "$P/.worktrees/pd"
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build --plugin-dir "$P/.worktrees/pd"
refused "plugin dir under .worktrees" .worktrees
ln -s "$P/.worktrees/pd" "$work/pd-link"
drive --max-usd 5 --stages build --plugin-dir "$work/pd-link"
refused "plugin dir symlinked into .worktrees" .worktrees
mkgrad launch-plugin-dir
mkdir -p "$work/pd-ok"
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build --plugin-dir "$work/pd-ok"
t_assert_eq 0 "$RC" "a plugin dir outside the project launches"
t_assert_exit 0 argv_pair 1 --plugin-dir "$work/pd-ok"

# a recorded permission denial parks the stage with the denied tool and a proposed rule
mkgrad denial
XENV=(STUB_SEQ="denied")
drive --max-usd 5 --stages build
t_assert_eq 20 "$RC" "a permission denial parks: exit 20"
t_assert_eq "STATE: PARKED" "$(status1)" "a permission denial parks: status"
if [ -e "$UD/NEEDS-OWNER" ]; then t_assert_eq ok ok "a permission denial leaves NEEDS-OWNER"; else t_assert_eq present absent "a permission denial leaves NEEDS-OWNER"; fi
t_assert_contains "$(cat "$UD/PARKED.md" 2>/dev/null || true)" "PERMISSION-DENIED: tool=Bash" "the parked entry names the denied tool"
t_assert_contains "$(cat "$UD/PARKED.md" 2>/dev/null || true)" "proposed allow rule:" "the parked entry proposes an allow rule"
t_assert_eq 1 "$(grep -c 'PERMISSION-DENIED:' "$UD/PARKED.md" 2>/dev/null || true)" "one denial writes exactly one entry"
t_assert_eq 1 "$(launches)" "a permission denial is not retried"
t_assert_contains "$(dlog)" "denials: parked" "the driver log records the parked denial"
t_assert_exit 0 jq -e '.sandbox.network.strictAllowlist == true and (.sandbox.network.allowedDomains | length) == 0' "$(settings_file 1)"
# control: a run without a denial writes no denial entry
mkgrad no-denial
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "a run without a denial exits 0"
t_assert_not_contains "$(cat "$UD/PARKED.md" 2>/dev/null || true)" "PERMISSION-DENIED" "a run without a denial parks nothing"

# the driver keeps no second mode validator
t_assert_eq 0 "$(grep -c 'bad HARNESS_RUN_PERMISSION_MODE' "$root/plugins/harness/bin/harness-run" || true)" "the driver has no second mode validator"

# ---- live-budget metering: every launch is metered first
mkbudget() { # <dir> <cap>
  mkdir -p "$1/research" "$1/execution"
  printf '# Answers\n\nLIVE-CLAUDE-CALLS: p01=%s p40=%s p44=%s\n' "$2" "$2" "$2" >"$1/research/answers.md"
  printf '{"hosts":{"fixture.example":5},"attempts_allowed":5,"attempts_used":0,"source":"research/answers.md LIVE-CLAUDE-CALLS"}\n' >"$1/execution/live-budget.json"
}
mkproj meter-cap
BUD1="$work/bud-cap1"
mkbudget "$BUD1" 1
XENV=(STUB_SEQ="transient transient" STUB_METER_FILE="$BUD1/execution/p40-calls.txt")
drive --max-usd 5 --stages build --budget-task-dir "$BUD1" --budget-key p40 --budget-file "$BUD1/execution/p40-calls.txt"
t_assert_eq 1 "$RC" "the retry beyond the cap is refused: exit 1"
t_assert_eq 1 "$(launches)" "claude launched exactly once"
t_assert_eq "STATE: FAILED" "$(status1)" "refused retry status"
t_assert_contains "$(status_text)" "live budget exhausted" "refused retry cause"
t_assert_contains "$(stublog)" "meter=1" "the counter was incremented before the stub ran"
t_assert_eq 1 "$(wc -l <"$BUD1/execution/p40-calls.txt" | tr -d ' ')" "one counter line"
mkproj meter-two
BUD2="$work/bud-cap3"
mkbudget "$BUD2" 3
XENV=(STUB_SEQ="transient ok" STUB_METER_FILE="$BUD2/execution/p40-calls.txt")
drive --max-usd 5 --stages build --budget-task-dir "$BUD2" --budget-key p40 --budget-file "$BUD2/execution/p40-calls.txt"
t_assert_eq 0 "$RC" "metered run with room exits 0"
t_assert_eq 2 "$(launches)" "two metered launches"
t_assert_contains "$(stublog)" "launch n=1 scenario=transient meter=1" "first launch metered first"
t_assert_contains "$(stublog)" "launch n=2 scenario=ok meter=2" "retry metered first"
t_assert_eq 2 "$(jq -r '.attempts_used' "$BUD2/execution/live-budget.json")" "attempts_used incremented"
mkproj meter-missing
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build --budget-task-dir "$work" --budget-key p40 --budget-file "$work/none-counter.txt"
t_assert_eq 1 "$RC" "a missing budget file refuses the launch (fail closed)"
t_assert_eq 0 "$(launches)" "no launch without a budget file"

# ---- per-launch sealed streams: every launch of a stage keeps its own <stage>.<NNN>.stdout.jsonl.zst
have_zstd=no
if command -v zstd >/dev/null 2>&1; then have_zstd=yes; fi

# sealed_ok <file>: the sealed file passes the zstd integrity test and decompresses to something non-empty.
sealed_ok() {
  local s
  t_assert_exit 0 zstd -tq "$1"
  s="$(zstd -dc -- "$1" 2>/dev/null || true)"
  if [ -n "$s" ]; then t_assert_eq ok ok "sealed stream is readable: ${1##*/}"; else t_assert_eq nonempty empty "sealed stream is readable: ${1##*/}"; fi
}

# count_zst: the number of sealed build streams of the current project
count_zst() {
  local n=0 z
  for z in "$UD"/build.*.stdout.jsonl.zst; do
    if [ -e "$z" ]; then n=$((n + 1)); fi
  done
  printf '%s\n' "$n"
}

# count_plain: the number of plain (unsealed) build streams of the current project, legacy name included
count_plain() {
  local n=0 z
  for z in "$UD"/build.*.stdout.jsonl "$UD/build.stdout.jsonl"; do
    if [ -e "$z" ]; then n=$((n + 1)); fi
  done
  printf '%s\n' "$n"
}

# first_launch_sealed <label>: the first launch of the current project is sealed and left no plain file
first_launch_sealed() {
  if [ -f "$UD/build.001.stdout.jsonl.zst" ]; then
    sealed_ok "$UD/build.001.stdout.jsonl.zst"
  else
    t_assert_eq present absent "$1: build.001.stdout.jsonl.zst exists"
  fi
  t_assert_eq 0 "$(count_plain)" "$1: no plain stream file remains"
}

if [ "$have_zstd" = yes ]; then
  # one launch: the sealed file holds exactly the bytes the stub streamed
  mkproj seal-one
  XENV=(STUB_SEQ="ok")
  drive --max-usd 5 --stages build
  t_assert_eq 0 "$RC" "one launch exits 0"
  first_launch_sealed "one launch"
  cat "$FX/init-ok.jsonl" "$FX/result-ok.jsonl" >"$work/seal-one.want"
  if zstd -dc -- "$UD/build.001.stdout.jsonl.zst" >"$work/seal-one.got" 2>/dev/null && cmp -s "$work/seal-one.got" "$work/seal-one.want"; then
    t_assert_eq ok ok "sealed stream holds the launch bytes"
  else
    t_assert_eq same differ "sealed stream holds the launch bytes"
  fi

  # a launch and a resume: two sealed files, the first one untouched
  mkproj seal-resume
  XENV=(STUB_SEQ="parked")
  drive --max-usd 5 --stages build
  t_assert_eq 20 "$RC" "first launch parks"
  if [ -f "$UD/build.001.stdout.jsonl.zst" ]; then cp "$UD/build.001.stdout.jsonl.zst" "$work/first.zst"; fi
  XENV=(STUB_SEQ="ok")
  drive --max-usd 5 --stages build --resume
  t_assert_eq 0 "$RC" "resume after the parked launch exits 0"
  if [ -f "$UD/build.001.stdout.jsonl.zst" ]; then sealed_ok "$UD/build.001.stdout.jsonl.zst"; else t_assert_eq present absent "build.001.stdout.jsonl.zst exists"; fi
  if [ -f "$UD/build.002.stdout.jsonl.zst" ]; then sealed_ok "$UD/build.002.stdout.jsonl.zst"; else t_assert_eq present absent "build.002.stdout.jsonl.zst exists"; fi
  t_assert_eq 0 "$(count_plain)" "no plain stream file remains after the resume"
  if cmp -s "$work/first.zst" "$UD/build.001.stdout.jsonl.zst"; then t_assert_eq ok ok "first sealed stream unchanged by the resume"; else t_assert_eq same differ "first sealed stream unchanged by the resume"; fi
  t_assert_contains "$(stublog)" "--resume sess-fixture-1" "the stored session id is passed on resume"
  n=0; for z in "$UD"/build.*.stdout.jsonl.zst; do if [ -e "$z" ]; then n=$((n + 1)); fi; done; t_assert_eq 2 "$n" "launch and resume leave two sealed streams"

  # the sealed streams do not depend on the transcripts under HOME, and nothing is written under HOME
  mkproj seal-home
  mkdir -p "$HOME/.claude/projects/scratch"
  printf '{"type":"user","message":"scratch"}\n' >"$HOME/.claude/projects/scratch/s.jsonl"
  XENV=(STUB_SEQ="ok")
  drive --max-usd 5 --stages build
  t_assert_eq 0 "$RC" "run with a scratch transcript directory exits 0"
  found="$(find "$HOME" -name '*.stdout.jsonl*' 2>/dev/null || true)"
  t_assert_eq "" "$found" "no stream file is written under HOME"
  case "$HOME" in
    "$work"/*) rm -r -- "$HOME/.claude/projects" ;;
    *) t_assert_eq scratch "$HOME" "HOME is the scratch home" ;;
  esac
  n=0
  for z in "$UD"/*.stdout.jsonl.zst; do
    if [ -e "$z" ]; then
      n=$((n + 1))
      sealed_ok "$z"
    fi
  done
  if [ "$n" -ge 1 ]; then t_assert_eq ok ok "a sealed stream exists after the transcripts are gone"; else t_assert_eq atleast1 "$n" "a sealed stream exists after the transcripts are gone"; fi
  if [ -d "$HOME/.claude/projects" ]; then t_assert_eq gone present "the scratch transcript directory is deleted"; else t_assert_eq ok ok "the scratch transcript directory is deleted"; fi

  # every exit path leaves its launch sealed
  mkproj seal-parked
  XENV=(STUB_SEQ="parked")
  drive --max-usd 5 --stages build
  t_assert_eq 20 "$RC" "parked path exits 20"
  first_launch_sealed "parked path"
  mkproj seal-fail
  XENV=(STUB_SEQ="failed" HARNESS_RUN_RETRIES=0)
  drive --max-usd 5 --stages build
  t_assert_eq 1 "$RC" "retry-exhaustion path exits 1"
  first_launch_sealed "retry-exhaustion path"
  mkproj seal-stop
  XENV=(STUB_SEQ="stop")
  drive --max-usd 5 --stages build
  t_assert_eq 20 "$RC" "STOP path exits 20"
  first_launch_sealed "STOP path"
  mkproj seal-init
  XENV=(STUB_SEQ="noplugin")
  drive --max-usd 5 --stages build
  t_assert_eq 1 "$RC" "init failure path exits 1"
  first_launch_sealed "init failure path"
  mkproj seal-wave
  mkdir -p "$TD/plan"
  printf '{"waves":[{"id":0,"parts":["01"],"time_budget_min":30}]}\n' >"$TD/plan/waves.json"
  printf '{"status":"executing","phases":{"execution":{"status":"in_progress","waves_total":1,"waves_done":0}}}\n' >"$TD/state.json"
  printf '%s\n' "$BASE" >"$work/seal-wave.clock"
  XENV=(STUB_SEQ="wave" HARNESS_RUN_CLOCK_FILE="$work/seal-wave.clock" STUB_CLOCK_FILE="$work/seal-wave.clock" STUB_CLOCK_BASE="$BASE")
  drive --max-usd 5 --stages build
  t_assert_eq 20 "$RC" "wave deadline path exits 20"
  first_launch_sealed "wave deadline path"

  # classification reads only the launch's own file: the second launch is not judged by the first one's limit text
  mkproj seal-limit
  printf '%s\n' "$NOW_LOCAL" >"$work/seal-limit.clock"
  XENV=(STUB_SEQ="limit ok" HARNESS_RUN_CLOCK_FILE="$work/seal-limit.clock")
  drive --max-usd 5 --stages build
  t_assert_eq 0 "$RC" "limit then ok exits 0 with per-launch streams"
  t_assert_eq 2 "$(launches)" "two launches around the limit wait"
  n=0
  for z in "$UD"/build.*.stdout.jsonl.zst; do
    if [ -e "$z" ]; then
      n=$((n + 1))
      sealed_ok "$z"
    fi
  done
  t_assert_eq 2 "$n" "limit and relaunch leave two sealed streams"
  t_assert_contains "$(dlog)" "class usage-limit" "first launch classified usage-limit"
  t_assert_contains "$(dlog)" "class ok" "second launch classified ok"
  last_end="$(dlog | grep -F 'stage build ended' | tail -n 1 || true)"
  case "$last_end" in
    *"class ok" | *"class ok, reason "*) t_assert_eq ok ok "the last launch ends with class ok" ;;
    *) t_assert_eq "...class ok" "$last_end" "the last launch ends with class ok" ;;
  esac

  # numbering continues after a sealed file
  mkproj seal-next
  mkdir -p "$UD"
  : >"$UD/build.001.stdout.jsonl.zst"
  XENV=(STUB_SEQ="ok")
  drive --max-usd 5 --stages build
  t_assert_eq 0 "$RC" "run after a sealed file exits 0"
  if [ -f "$UD/build.002.stdout.jsonl.zst" ]; then sealed_ok "$UD/build.002.stdout.jsonl.zst"; else t_assert_eq present absent "build.002.stdout.jsonl.zst exists"; fi
  if [ ! -s "$UD/build.001.stdout.jsonl.zst" ]; then t_assert_eq ok ok "placeholder untouched"; else t_assert_eq empty nonempty "placeholder untouched"; fi
  t_assert_eq 0 "$(count_plain)" "no plain stream file appeared next to the placeholder"
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-run.sh  # sealed stream cases"
fi

# without zstd the run still succeeds, the plain launch file stays and driver.log carries the DEFERRED line
mkdir -p "$work/nozstd"
IFS=: read -r -a path_dirs <<<"$PATH"
for d in "${path_dirs[@]}"; do
  if [ -d "$d" ]; then ln -s "$d"/* "$work/nozstd"/ 2>/dev/null || true; fi
done
rm -f "$work/nozstd/zstd" "$work/nozstd/zstdcat" "$work/nozstd/zstdmt" "$work/nozstd/unzstd"
hash -r
z="$(PATH="$work/nozstd" command -v zstd 2>/dev/null || true)"
hash -r
if [ -n "$z" ]; then
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-run.sh  # absent-zstd case"
else
  mkproj seal-nozstd
  XENV=(STUB_SEQ="ok" PATH="$STUBS:$SRTBIN:$work/nozstd")
  drive --max-usd 5 --stages build
  hash -r
  t_assert_eq 0 "$RC" "a run without zstd is not failed by the storage tool"
  if [ -s "$UD/build.001.stdout.jsonl" ]; then t_assert_eq ok ok "the plain launch file stays without zstd"; else t_assert_eq nonempty missing "the plain launch file stays without zstd"; fi
  t_assert_eq 0 "$(count_zst)" "no sealed stream without zstd"
  t_assert_contains "$(dlog)" "DEFERRED (tool-absent:zstd): zstd -q -o " "driver.log carries the DEFERRED line"
  t_assert_contains "$(dlog)" "build.001.stdout.jsonl.zst" "the DEFERRED line names the sealed target"
fi

# ---- A40 night checker: every clause turns it red
# The checker is run on the static fixtures and on scratch trees built here. Each clause has a negative that
# turns it red and a positive that passes, so the checker is proven able to fail before any launcher night uses it.
NIGHT="$here/fixtures/night"
CHK="$NIGHT/check-night"
N_RC=0
N_OUT=""
night() {
  N_RC=0
  N_OUT="$(bash "$CHK" "$@" 2>&1)" || N_RC=$?
}
# night_red <signal> <checker args...>: the checker exits 1 and names the signal
night_red() {
  night "${@:2}"
  t_assert_eq 1 "$N_RC" "$1: exit 1"
  t_assert_contains "$N_OUT" "NIGHT-FAIL $1" "$1: named finding"
}
# night_green <checker args...>: the checker exits 0 and prints NIGHT-PASS
night_green() {
  night "$@"
  t_assert_eq 0 "$N_RC" "checker passes: $*"
  t_assert_contains "$N_OUT" "NIGHT-PASS" "checker prints NIGHT-PASS"
}
# night_only <signal>: the last run did not report this signal
night_only() {
  t_assert_not_contains "$N_OUT" "NIGHT-FAIL $1" "no $1 finding"
}
if [ -x "$CHK" ]; then t_assert_eq ok ok "the night checker is executable"; else t_assert_eq executable missing "the night checker is executable"; fi

# A40-1: zero permission prompts. Streams
night_green streams "$NIGHT/streams/clean.jsonl"
night_red streams/system-denied streams "$NIGHT/streams/system-denied.jsonl"
night_red streams/result-denied streams "$NIGHT/streams/result-only-denial.jsonl"
night_only streams/system-denied
# A40-1: zero permission prompts. Launch argv
night_green argv "$NIGHT/argv/good"
night_red argv/mode argv "$NIGHT/argv/bad-mode"
night_red argv/prompts argv "$NIGHT/argv/bad-prompts"
night_red argv/prompts argv "$NIGHT/argv/missing-prompts"
night argv
t_assert_eq 1 "$N_RC" "argv without a file is a finding, not a usage error"
t_assert_contains "$N_OUT" "argv/none" "argv without a file names argv/none"
night streams
t_assert_eq 1 "$N_RC" "streams without a path is a finding, not a usage error"
t_assert_contains "$N_OUT" "streams/none" "streams without a path names streams/none"

# A40-2: no classifier decision and no unchecked verdict in any stream.
# The refusal of the four launcher modes auto, acceptEdits, plan and bypassPermissions before a launch is
# covered by the existing loops "for mv in auto acceptEdits plan bypassPermissions manual" at
# tools/tests/test-run.sh:1028 and "for m in auto acceptEdits plan bypassPermissions manual default" at
# tools/tests/test-cards.sh:1079; check_launch_argv (tools/tests/test-run.sh:892-904) asserts only that no
# refused mode token is in a launch's argv. No duplicate test is added here.
night_red streams/classifier streams "$NIGHT/streams/classifier.jsonl"
night_red streams/classifier streams "$NIGHT/streams/classifier-key-only.jsonl"
night_only streams/system-denied
night_only streams/result-denied
night_red streams/unchecked streams "$NIGHT/streams/unchecked.jsonl"
night_green streams "$NIGHT/streams/unchecked-null.jsonl"

# stream-shape findings that need no zstd
night_red streams/bad-line streams "$NIGHT/streams/malformed.jsonl"
night streams "$NIGHT/streams/no-result.jsonl"
t_assert_eq 0 "$N_RC" "a stream without a result event still passes"
t_assert_contains "$N_OUT" "NIGHT-WARN" "a stream without a result event prints a warning"

# A40-3: no process of a stopped stage stays alive. One real planted process in its own session; the polls are
# bounded by NIGHT_POLL_TRIES and the planted process is always reaped by pid, never by a group kill.
npd="$work/night-procs"
mkdir -p "$npd"
: >"$npd/empty.log"
export NIGHT_POLL_TRIES=3
python3 -I -c 'import os, sys; os.setsid(); open(sys.argv[1], "w").write(str(os.getpid())); os.execv("/bin/sleep", ["/bin/sleep", "60"])' "$npd/live.pid" &
npid_bg=$!
nlive=""
if poll_file "$npd/live.pid"; then
  nlive="$(cat "$npd/live.pid")"
  printf 'pid=%s pgid=%s\n' "$nlive" "$nlive" >"$npd/a.leader"
  night_red procs/group-alive procs build "$npd/a" "$npd/empty.log"
else
  t_assert_eq present missing "the planted live process wrote its pid"
fi
{
  reap_pid "$nlive"
  reap_pid "$npid_bg"
  wait "$npid_bg" || true
} 2>/dev/null
if [ -n "$nlive" ]; then
  night_green procs build "$npd/a" "$npd/empty.log"
fi
ngone="${nlive:-999999}"

# a detached process must be reported by a SURVIVOR line
printf 'pid=%s pgid=%s\n' "$ngone" "$ngone" >"$npd/b.leader"
printf '%s\n' "$ngone" >"$npd/b.detached"
night_red procs/unreported procs build "$npd/b" "$npd/empty.log"
printf 'SURVIVOR build: pid=%s ppid=1 pgid=%s\n' "$ngone" "$ngone" >"$npd/b.log"
night_green procs build "$npd/b" "$npd/b.log"

# a leader file that is not numeric is a finding
printf 'pid=%s pgid=notanumber\n' "$ngone" >"$npd/c.leader"
night_red procs/pids procs build "$npd/c" "$npd/empty.log"

# a SURVIVOR line with no recorded detached process is unexpected
printf 'pid=%s pgid=%s\n' "$ngone" "$ngone" >"$npd/d.leader"
printf 'SURVIVOR build: pid=4242 ppid=1 pgid=4242 \n' >"$npd/d.log"
night_red procs/unexpected procs build "$npd/d" "$npd/d.log"

# a live child outside the dead leader's group turns the checker red until it is gone
/bin/sleep 5 &
nkid=$!
printf 'pid=%s pgid=%s\n' "$ngone" "$ngone" >"$npd/e.leader"
printf '%s\n' "$nkid" >"$npd/e.child"
night_red procs/child-alive procs build "$npd/e" "$npd/empty.log"
{
  reap_pid "$nkid"
  wait "$nkid" || true
} 2>/dev/null
night_green procs build "$npd/e" "$npd/empty.log"

# planted listing tools: a refused ps, a platform with no other way to list, and a ps that answers only once
mkdir -p "$work/night-refused" "$work/night-noway" "$work/night-once"
printf '#!/bin/sh\nexit 126\n' >"$work/night-refused/ps"
printf '#!/bin/sh\necho Unknown\n' >"$work/night-noway/uname"
cat >"$work/night-once/ps" <<'STUB_EOF'
#!/bin/sh
if [ -e "$0.called" ]; then exit 1; fi
: >"$0.called"
printf '%s\n' '2000000001 1 2000000000 S'
STUB_EOF
chmod +x "$work/night-refused/ps" "$work/night-noway/uname" "$work/night-once/ps"

# a refused ps alone is no finding: the checker still lists the processes
N_RC=0
N_OUT="$(env PATH="$work/night-refused:$PATH" "$BASH" "$CHK" procs build "$npd/e" "$npd/empty.log" 2>&1)" || N_RC=$?
t_assert_eq 0 "$N_RC" "refused ps: the checker passes"
t_assert_contains "$N_OUT" "NIGHT-PASS procs" "refused ps: NIGHT-PASS"

# with no way to list, a gone group cannot be told from a live one
N_RC=0
N_OUT="$(env PATH="$work/night-noway:$work/night-refused:$PATH" "$BASH" "$CHK" procs build "$npd/e" "$npd/empty.log" 2>&1)" || N_RC=$?
t_assert_eq 1 "$N_RC" "no way to list: exit 1"
t_assert_contains "$N_OUT" "NIGHT-FAIL procs/unlisted" "no way to list: named finding"
t_assert_not_contains "$N_OUT" "NIGHT-PASS" "no way to list: no pass"

# the first poll sees a live member, the next listing fails: the member must not read as gone
printf 'pid=2000000000 pgid=2000000000\n' >"$npd/f.leader"
N_RC=0
N_OUT="$(env PATH="$work/night-once:$work/night-noway:$PATH" "$BASH" "$CHK" procs build "$npd/f" "$npd/empty.log" 2>&1)" || N_RC=$?
t_assert_eq 1 "$N_RC" "later poll fails: exit 1"
t_assert_contains "$N_OUT" "NIGHT-FAIL procs/unlisted" "later poll fails: named finding"
t_assert_not_contains "$N_OUT" "NIGHT-PASS" "later poll fails: no pass"
if [ -e "$work/night-once/ps.called" ]; then t_assert_eq ok ok "later poll fails: the first poll was answered"; else t_assert_eq answered unanswered "later poll fails: the first poll was answered"; fi
unset NIGHT_POLL_TRIES

# A40-4: the kept streams stay unchanged and are readable
nke="$work/night-kept-empty"
mkdir -p "$nke"
night_red kept/none kept snapshot "$nke" "$work/night-kept-empty.snap"
night_red streams/none streams "$nke"
if [ "$have_zstd" = yes ]; then
  nkd="$work/night-kept"
  mkdir -p "$nkd"
  zstd -q -o "$nkd/build.001.stdout.jsonl.zst" "$NIGHT/streams/clean.jsonl"
  zstd -q -o "$nkd/build.002.stdout.jsonl.zst" "$NIGHT/streams/clean.jsonl"
  night_green streams "$nkd"
  t_assert_exit 0 zstd -q -t "$nkd/build.001.stdout.jsonl.zst"
  t_assert_exit 0 zstd -q -t "$nkd/build.002.stdout.jsonl.zst"
  night_green kept snapshot "$nkd" "$work/night-kept.snap"
  night_green kept verify "$nkd" "$work/night-kept.snap"
  rm -f "$nkd/build.002.stdout.jsonl.zst"
  night_red kept/missing kept verify "$nkd" "$work/night-kept.snap"
  zstd -q -o "$nkd/build.002.stdout.jsonl.zst" "$NIGHT/streams/system-denied.jsonl"
  night_red kept/changed kept verify "$nkd" "$work/night-kept.snap"
  # a plain stream replaced by its sealed twin is the same stream
  nkt="$work/night-kept-twin"
  mkdir -p "$nkt"
  cp "$NIGHT/streams/clean.jsonl" "$nkt/build.001.stdout.jsonl"
  night_green kept snapshot "$nkt" "$work/night-kept-twin.snap"
  zstd -q -o "$nkt/build.001.stdout.jsonl.zst" "$nkt/build.001.stdout.jsonl"
  rm -f "$nkt/build.001.stdout.jsonl"
  night_green kept verify "$nkt" "$work/night-kept-twin.snap"
  # a truncated sealed stream cannot be read
  nku="$work/night-kept-cut"
  mkdir -p "$nku"
  head -c 10 "$nkd/build.001.stdout.jsonl.zst" >"$nku/build.001.stdout.jsonl.zst"
  night_red streams/unreadable streams "$nku"
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-run.sh  # night checker sealed streams"
fi

# without zstd the checker defers when a sealed stream must be read
hash -r
nz="$(PATH="$work/nozstd" command -v zstd 2>/dev/null || true)"
hash -r
if [ -d "$work/nozstd" ] && [ -z "$nz" ]; then
  nkz="$work/night-nozstd"
  mkdir -p "$nkz"
  printf 'sealed\n' >"$nkz/build.001.stdout.jsonl.zst"
  N_RC=0
  N_OUT="$(env PATH="$work/nozstd" "$BASH" "$CHK" streams "$nkz" 2>&1)" || N_RC=$?
  hash -r
  t_assert_eq 3 "$N_RC" "the checker defers without zstd"
  t_assert_contains "$N_OUT" "DEFERRED (tool-absent:zstd)" "the checker prints the DEFERRED line without zstd"
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-run.sh  # night checker absent-zstd case"
fi

# ---- A40 night: stage driver (clean night, resume, transcripts deleted, nothing removed)
# The launch guard refuses when CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is set, even empty; this file does not unset it.
unset CLAUDE_CODE_SUBPROCESS_ENV_SCRUB || true
NT="$HOME/.claude/projects/-scratch-night"
mkdir -p "$NT"

# night_flags: every launch of the current project carries the dontAsk mode, no permission prompts and the settings template
night_flags() {
  local nf n
  nf=0
  for n in "$P"/stub.log.argv/*; do
    if [ -e "$n" ]; then nf=$((nf + 1)); fi
  done
  t_assert_eq "$(launches)" "$nf" "one argv record per launch"
  n=1
  while [ "$n" -le "$nf" ]; do
    t_assert_exit 0 argv_pair "$n" --permission-mode dontAsk
    t_assert_exit 0 argv_pair "$n" --permission-prompts none
    t_assert_exit 0 argv_has "$n" --settings
    n=$((n + 1))
  done
}

# a clean night: three stages, no denial anywhere, every launch carries the flags
mkproj night-clean
XENV=(STUB_SEQ="ok+transcript ok+transcript ok+transcript" STUB_TRANSCRIPT_DIR="$NT")
drive --max-usd 5
t_assert_eq 0 "$RC" "night: three stages exit 0"
t_assert_eq "STATE: DONE" "$(status1)" "night: done status"
t_assert_eq 3 "$(launches)" "night: three launches"
night_green streams "$UD"
night_green argv "$P"/stub.log.argv/*
night_flags

# a stage launched and resumed: two sealed streams, kept unchanged by the resume
mkproj night-resume
XENV=(STUB_SEQ="parked" STUB_TRANSCRIPT_DIR="$NT")
drive --max-usd 5 --stages build
t_assert_eq 20 "$RC" "night: the first launch of the stage parks"
night kept snapshot "$UD" "$work/night-stage.snap"
t_assert_eq 0 "$N_RC" "night: the first launcher step is snapshotted"
XENV=(STUB_SEQ="ok+transcript" STUB_TRANSCRIPT_DIR="$NT")
drive --max-usd 5 --stages build --resume
t_assert_eq 0 "$RC" "night: the resume exits 0"
t_assert_eq 2 "$(launches)" "night: launch and resume are two launches"
night_green kept verify "$UD" "$work/night-stage.snap"
night_green streams "$UD"
night_green argv "$P"/stub.log.argv/*
night_flags
if [ "$have_zstd" = yes ]; then
  for z in "$UD/build.001.stdout.jsonl.zst" "$UD/build.002.stdout.jsonl.zst"; do
    if [ -f "$z" ]; then t_assert_exit 0 zstd -tq "$z"; else t_assert_eq present absent "night: ${z##*/} exists"; fi
  done
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-run.sh  # night resume sealed streams"
fi

# the transcripts under the scratch home are deleted: the kept streams are still readable and unchanged
case "$HOME" in
  "$work"/*) rm -r -- "$HOME/.claude/projects" ;;
  *) t_assert_eq scratch-home "$HOME" "HOME is the scratch home" ;;
esac
if [ -d "$HOME/.claude/projects" ]; then t_assert_eq gone present "night: the scratch transcript directory is deleted"; else t_assert_eq ok ok "night: the scratch transcript directory is deleted"; fi
night_green streams "$UD"
night_green kept verify "$UD" "$work/night-stage.snap"
if [ "$have_zstd" = yes ]; then
  for z in "$UD/build.001.stdout.jsonl.zst" "$UD/build.002.stdout.jsonl.zst"; do
    t_assert_contains "$(zstd -dc -- "$z" 2>/dev/null || true)" '"type":"result"' "night: ${z##*/} is readable after the transcripts are gone"
  done
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-run.sh  # night resume sealed streams"
fi

# planted denials on the stage stream: one project each; the flags were right, only the stream is bad
# night_plant <project> <scenario>: one build launch of the scenario with no retry
night_plant() {
  mkproj "$1"
  mkdir -p "$NT"
  XENV=(STUB_SEQ="$2" STUB_TRANSCRIPT_DIR="$NT" HARNESS_RUN_RETRIES=0)
  drive --max-usd 5 --stages build
}
night_plant night-denysys ok+denysys
NIGHT_PLANT_RC=$RC
t_assert_eq 1 "$(launches)" "night: the system denial project launches once"
night_red streams/system-denied streams "$UD"
night_green argv "$P"/stub.log.argv/*
night_flags
night_plant night-denied denied
NIGHT_DENIED_RC=$RC
night_red streams/result-denied streams "$UD"
night_only streams/system-denied
night_green argv "$P"/stub.log.argv/*
night_flags
night_plant night-denyclass ok+denyclass
NIGHT_CLASS_RC=$RC
night_red streams/classifier streams "$UD"
night_green argv "$P"/stub.log.argv/*
night_flags
night_plant night-denyunchecked ok+denyunchecked
NIGHT_UNCHECKED_RC=$RC
night_red streams/unchecked streams "$UD"
night_green argv "$P"/stub.log.argv/*
night_flags
NIGHT_RCS="denysys=$NIGHT_PLANT_RC denied=$NIGHT_DENIED_RC denyclass=$NIGHT_CLASS_RC denyunchecked=$NIGHT_UNCHECKED_RC"
# Measured on the shipped driver: the stage driver parks only a result-level denial (exit 20); a system-only denial, a
# classifier line and an unchecked verdict leave the phase done, so the launch exits 0 and only the stream checker is red.
t_assert_eq "denysys=0 denied=20 denyclass=0 denyunchecked=0" "$NIGHT_RCS" "night: exit codes of the planted launches on the shipped driver"

# The refusal of auto, acceptEdits, plan, bypassPermissions and manual before a launch is asserted by the existing
# loop "for mv in auto acceptEdits plan bypassPermissions manual" at tools/tests/test-run.sh:1028 (the P-4 loop) and, for the
# card loop, in tools/tests/test-cards.sh; check_launch_argv only asserts that no refused mode token is in one
# launch's argv. No duplicate test is added here.
XENV=()

# ---- A40 night: stage stops through the checker
# Every stop cause of a stage (STOP file, wave deadline, stage timeout, stuck kill) is proven by the checker to leave no
# live process of the stage group; the detached grandchild of the STOP leg is reported, never killed by the driver.
# Window ends run on the fake clock, as the pg-wave and pg-slow cases above. Leftovers are reaped by pid.
: >"$work/empty.log"
# sprocs <launch-number> <label>: the checker proves the stage group of that launch is gone and its survivors are reported
sprocs() {
  night procs build "$P/stub.log.pids/$1" "$UD/driver.log"
  t_assert_eq 0 "$N_RC" "$2: the checker proves the stage stop"
  t_assert_contains "$N_OUT" "NIGHT-PASS procs" "$2: the checker prints NIGHT-PASS procs"
}

# a STOP file with a grandchild in the group and a grandchild in a new session
mkproj night-stop
XENV=(STUB_SEQ="stop+child+detach")
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 20 "$RC" "night stop: a STOP file parks the stage"
t_assert_contains "$(status_text)" "STOP file present" "night stop: the cause is the STOP file"
sprocs 1 "night stop"
t_assert_contains "$(dlog)" "SURVIVOR build: pid=$S_DET " "night stop: the detached grandchild is reported"
night_green argv "$P"/stub.log.argv/*
# a missing survivors report on a real detached process is caught
cp "$P/stub.log.pids/1.leader" "$work/night-stop-copy.leader"
cp "$P/stub.log.pids/1.detached" "$work/night-stop-copy.detached"
night_red procs/unreported procs build "$work/night-stop-copy" "$work/empty.log"
reap_pid "$S_DET"
if is_num "$S_DET" && pid_live "$S_DET"; then t_assert_eq gone alive "night stop: the detached grandchild is reaped"; else t_assert_eq ok ok "night stop: the detached grandchild is reaped"; fi
assert_pids_reaped "night stop"

# the window ends: the wave deadline and the stage timeout, both through the fake clock
mkproj night-wave
mkdir -p "$TD/plan"
printf '{"waves":[{"id":0,"parts":["01"],"time_budget_min":30}]}\n' >"$TD/plan/waves.json"
printf '{"status":"executing","phases":{"execution":{"status":"in_progress","waves_total":1,"waves_done":0}}}\n' >"$TD/state.json"
printf '%s\n' "$BASE" >"$work/night-wave.clock"
XENV=(STUB_SEQ="wave+child" HARNESS_RUN_CLOCK_FILE="$work/night-wave.clock" STUB_CLOCK_FILE="$work/night-wave.clock" STUB_CLOCK_BASE="$BASE")
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 20 "$RC" "night wave: the deadline parks the stage"
t_assert_contains "$(status_text)" "wave 0 exceeded time_budget_min 30" "night wave: the cause is the wave deadline"
sprocs 1 "night wave"
t_assert_not_contains "$(dlog)" "SURVIVOR " "night wave: no survivor without a detached process"
night_green argv "$P"/stub.log.argv/*
assert_pids_reaped "night wave"

mkproj night-slow
printf '%s\n' "$BASE" >"$work/night-slow.clock"
XENV=(STUB_SEQ="slow+child" HARNESS_RUN_CLOCK_FILE="$work/night-slow.clock" STUB_CLOCK_FILE="$work/night-slow.clock" STUB_CLOCK_BASE="$BASE" HARNESS_RUN_STAGE_TIMEOUT_S=60 HARNESS_RUN_RETRIES=0)
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 1 "$RC" "night slow: the stage timeout fails the stage"
t_assert_contains "$(dlog)" "stage timeout of 60 seconds" "night slow: the cause is the stage timeout"
sprocs 1 "night slow"
t_assert_not_contains "$(dlog)" "SURVIVOR " "night slow: no survivor without a detached process"
night_green argv "$P"/stub.log.argv/*
assert_pids_reaped "night slow"

# the stuck kill: the first launch is silent, killed and retried
mkproj night-stuck
printf '%s\n' "$BASE" >"$work/night-stuck.clock"
XENV=(STUB_SEQ="hang+child ok" HARNESS_RUN_CLOCK_FILE="$work/night-stuck.clock" STUB_CLOCK_FILE="$work/night-stuck.clock" STUB_CLOCK_BASE="$BASE" HARNESS_RUN_RETRIES=2)
drive --max-usd 5 --stages build
load_pids 1
t_assert_eq 0 "$RC" "night stuck: the retry after the stuck kill succeeds"
t_assert_contains "$(dlog)" "stream silent for 90 minutes" "night stuck: the cause is the silent stream"
sprocs 1 "night stuck"
t_assert_not_contains "$(dlog)" "SURVIVOR " "night stuck: no survivor without a detached process"
night_green argv "$P"/stub.log.argv/*
assert_pids_reaped "night stuck"
XENV=()

# ---- A40 night: doctor rows and no stream removed
# The doctor runs from the scratch plugin copy with a pinned environment (as test-doctor.sh does): a fake HOME, a scratch
# data directory, a fake docker so no host daemon is probed, the run stub as claude and a healthy free-space hook.
mkdir -p "$work/night-doc-bin" "$work/night-doc-home" "$work/night-doc-root" "$work/night-doc-data"
ln -s "$STUBS/claude" "$work/night-doc-bin/claude"
# shellcheck disable=SC2016 # fixture text is meant literal
printf '#!/usr/bin/env bash\n%s\n' 'case "${1:-}" in --version) echo "Docker version 27.0.1, build fake" ;; info) exit 1 ;; *) exit 0 ;; esac' >"$work/night-doc-bin/docker"
chmod 755 "$work/night-doc-bin/docker"
ND_ROOT="$work/night-doc-root"
ND_RC=0
ND_OUT=""
# ndoc <env assignments...>: one doctor check run in the pinned environment; sets ND_RC and ND_OUT
ndoc() {
  ND_RC=0
  ND_OUT="$(env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_HOME -u HARNESS_PROFILE -u CLAUDE_PLUGIN_DATA \
    -u HARNESS_DRIVER_DIRS -u HARNESS_FAKE_NOW -u HARNESS_FAKE_HOSTNAME -u HARNESS_FAKE_UNAME_S \
    -u HARNESS_MIN_CLAUDE -u HARNESS_FAKE_FREE_BYTES -u XDG_STATE_HOME -u HARNESS_PROJECT_ROOT \
    -u CODEX_HOME -u HARNESS_FAKE_CODEX_WARN_BYTES HOME="$work/night-doc-home" PATH="$work/night-doc-bin:$PATH" \
    HARNESS_FAKE_FREE_BYTES=100000000000 HARNESS_PROJECT_ROOT="$ND_ROOT" "$@" \
    "$BASH" "$PL/bin/harness-doctor" check --data-dir "$work/night-doc-data" 2>&1)" || ND_RC=$?
}

# the first run proves the doctor starts from the scratch plugin copy; it is also the exit-code baseline
ndoc
ND_BASE_RC=$ND_RC
t_assert_contains "$ND_OUT" "OK profile:" "night doctor: the check runs from the plugin copy"
t_assert_not_contains "$ND_OUT" "disk-free:" "night doctor: a healthy disk has no disk-free row"
t_assert_not_contains "$ND_OUT" "codex-logs:" "night doctor: no codex-logs row without a Codex log hot spot"

# A40-5: low disk space, both thresholds, both sides
for fb in 50000000001 50000000000; do
  ndoc HARNESS_FAKE_FREE_BYTES=$fb
  t_assert_not_contains "$ND_OUT" "disk-free:" "night disk: $fb bytes free has no disk-free row"
done
for fb in 49999999999 20000000000; do
  ndoc HARNESS_FAKE_FREE_BYTES=$fb
  t_assert_contains "$ND_OUT" "WARN disk-free:" "night disk: $fb bytes free warns"
  t_assert_not_contains "$ND_OUT" "FAIL disk-free:" "night disk: $fb bytes free does not fail"
done
for fb in 19999999999 0; do
  ndoc HARNESS_FAKE_FREE_BYTES=$fb
  t_assert_eq 1 "$ND_RC" "night disk: $fb bytes free exits 1"
  t_assert_contains "$ND_OUT" "FAIL disk-free:" "night disk: $fb bytes free fails"
  t_assert_contains "$ND_OUT" "critical" "night disk: $fb bytes free is critical"
done

# A40-7: an unlisted CLI version is reported and changes no exit code
ndoc
t_assert_contains "$ND_OUT" "OK cli-pins: claude 2.1.354" "night cli: the default listed version is pinned"
ndoc STUB_CLAUDE_VERSION=2.1.346
t_assert_contains "$ND_OUT" "OK cli-pins: claude 2.1.346" "night cli: the listed version is pinned"
ndoc STUB_CLAUDE_VERSION=2.1.200
t_assert_contains "$ND_OUT" "WARN cli-pins: claude 2.1.200" "night cli: an unlisted version warns"
t_assert_contains "$ND_OUT" "is not in the pinned list" "night cli: the warning names the pin list"
t_assert_eq "$ND_BASE_RC" "$ND_RC" "night cli: an unlisted version does not change the exit code"

# A40-6: a Codex log hot spot, real bytes under a scratch CODEX_HOME and a lowered threshold
ndc_bin="$work/night-doc-codex-bin"
ndc_home="$work/night-doc-codex-home"
mkdir -p "$ndc_bin" "$ndc_home/sessions"
printf '#!/usr/bin/env bash\n%s\n' 'echo "0.9.9 (Codex)"' >"$ndc_bin/codex"
chmod 755 "$ndc_bin/codex"
for nf in a b c; do
  dd if=/dev/zero of="$ndc_home/sessions/log-$nf.bin" bs=1k count=128 2>/dev/null
done
ndc_total=$(($(du -sk "$ndc_home" | cut -f1) * 1024))
ndc_path="$ndc_bin:$work/night-doc-bin:$PATH"
if [ "$ndc_total" -ge 307200 ]; then t_assert_eq ok ok "night codex: the scratch Codex home holds real bytes"; else t_assert_eq 307200 "$ndc_total" "night codex: the scratch Codex home holds real bytes"; fi
ndoc PATH="$ndc_path" CODEX_HOME="$ndc_home"
t_assert_not_contains "$ND_OUT" "codex-logs:" "night codex: the default threshold gives no row"
ndoc PATH="$ndc_path" CODEX_HOME="$ndc_home" HARNESS_FAKE_CODEX_WARN_BYTES="$ndc_total"
t_assert_contains "$ND_OUT" "WARN codex-logs:" "night codex: a threshold at the size warns"
t_assert_contains "$ND_OUT" "holds $ndc_total bytes allocated" "night codex: the row names the allocated bytes"
t_assert_not_contains "$ND_OUT" "FAIL codex-logs" "night codex: the row is never a failure"
t_assert_eq "$ND_BASE_RC" "$ND_RC" "night codex: the row does not change the exit code"
ndoc PATH="$ndc_path" CODEX_HOME="$ndc_home" HARNESS_FAKE_CODEX_WARN_BYTES=$((ndc_total + 1))
t_assert_not_contains "$ND_OUT" "codex-logs:" "night codex: a threshold above the size gives no row"
# codex absent: a PATH without any codex directory
mkdir -p "$work/nocodex"
IFS=: read -r -a ndc_dirs <<<"$PATH"
for d in "${ndc_dirs[@]}"; do
  if [ -d "$d" ]; then ln -s "$d"/* "$work/nocodex"/ 2>/dev/null || true; fi
done
rm -f "$work/nocodex/codex"
hash -r
ndc_found="$(PATH="$work/nocodex" command -v codex 2>/dev/null || true)"
hash -r
if [ -z "$ndc_found" ]; then
  ndoc PATH="$work/night-doc-bin:$work/nocodex" CODEX_HOME="$ndc_home"
  t_assert_not_contains "$ND_OUT" "codex-logs:" "night codex: no codex-logs row without codex"
  t_assert_contains "$ND_OUT" "DEFERRED (tool-absent:codex): harness-doctor check" "night codex: the absent tool is DEFERRED"
  t_assert_not_contains "$ND_OUT" "OK cli-pins: codex" "night codex: no OK row for an absent codex"
else
  echo "DEFERRED (tool-absent:codex): bash tools/tests/test-run.sh  # absent-codex doctor case"
fi

# a doctor step removes no stream of the night
mkproj night-doc-streams
XENV=(STUB_SEQ="ok")
drive --max-usd 5 --stages build
t_assert_eq 0 "$RC" "night doctor streams: the stage finishes"
night kept snapshot "$UD" "$work/night-doc.snap"
t_assert_eq 0 "$N_RC" "night doctor streams: the streams are snapshotted"
ndoc HARNESS_PROJECT_ROOT="$P"
t_assert_contains "$ND_OUT" "OK stream-logs:" "night doctor streams: the stream-logs row sees the project"
night_green kept verify "$UD" "$work/night-doc.snap"
night_green streams "$UD"
XENV=()

# ---- the source tree must not carry the retired constructs
if grep -nE -- '--bare' "$root/plugins/harness/bin/harness-run" "$root/plugins/harness/lib/run-common.sh"; then t_assert_eq clean found "no --bare in the driver"; else t_assert_eq ok ok "no --bare in the driver"; fi

t_summary
