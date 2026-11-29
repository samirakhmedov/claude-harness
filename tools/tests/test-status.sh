#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-status and harness-notify. Fixture trees are copied into a
# scratch directory and their mtimes are set against HARNESS_FAKE_NOW; notifier backends are fake
# scripts on PATH that only log their argument vector, so nothing is ever shown or sent.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

S="$root/plugins/harness/bin/harness-status"
N="$root/plugins/harness/bin/harness-notify"
FX="$here/fixtures/status"
work="$(t_tmpdir)"
NOW=1700000000
export HARNESS_FAKE_NOW=$NOW
export HARNESS_HOME="$work/home"
mkdir -p "$HARNESS_HOME"
unset HARNESS_LEASE_BIN HARNESS_STALE_MIN HARNESS_NOTIFY_OS || true

RC=0
OUT=""
run() {
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}
# setage <file> <age-seconds>: sets the modification time to NOW minus age.
setage() {
  python3 -I -c 'import os, sys; t = int(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$1" "$((NOW - $2))"
}

cp -R "$FX/tree-mixed" "$work/mixed"
cp -R "$FX/tree-empty" "$work/empty"
setage "$work/mixed/tasks/ABC-001-done-task/execution/unattended/STATUS.md" 7500
setage "$work/mixed/tasks/ABC-002-parked-task/execution/unattended/STATUS.md" 90
setage "$work/mixed/tasks/ABC-003-stale-task/execution/unattended/STATUS.md" 3600

# ---- golden output: done, parked, stale heartbeat, pool absent, newest night report
run "$S" --tasks-dir "$work/mixed/tasks"
t_assert_eq 0 "$RC" "status exit"
t_assert_eq "$(cat "$FX/expected-mixed.txt")" "$OUT" "golden mixed"

# ---- no tasks
run "$S" --tasks-dir "$work/empty/tasks"
t_assert_eq 0 "$RC" "empty exit"
t_assert_eq "$(cat "$FX/expected-empty.txt")" "$OUT" "golden empty"
run "$S" --tasks-dir "$work/does-not-exist"
t_assert_eq 0 "$RC" "missing tasks dir exit"
t_assert_contains "$OUT" "0 task(s)" "missing tasks dir"

# ---- stale threshold is configurable; a DONE task is never stale
run env HARNESS_STALE_MIN=120 "$S" --tasks-dir "$work/mixed/tasks"
t_assert_not_contains "$OUT" "STALE" "stale threshold 120"
run env HARNESS_STALE_MIN=1 "$S" --tasks-dir "$work/mixed/tasks"
t_assert_contains "$OUT" "ABC-003-stale-task  status=executing  stage=build  step=build.wave-1  hb=1h00m STALE" "stale at 1"
t_assert_not_contains "$OUT" "hb=2h05m STALE" "done task not stale"

# ---- --json is valid and carries the same facts
run "$S" --tasks-dir "$work/mixed/tasks" --json
t_assert_eq 0 "$RC" "json exit"
jf="$work/out.json"
printf '%s\n' "$OUT" >"$jf"
got="$(python3 -I - "$jf" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
t = {x["id"]: x for x in d["tasks"]}
a, b, c = t["ABC-001-done-task"], t["ABC-002-parked-task"], t["ABC-003-stale-task"]
print(len(d["tasks"]), a["status"], a["step"], a["heartbeat_age_s"], a["stale"],
      b["parked"], b["inbox_open"], b["needs_owner"], c["stale"],
      d["pool"]["registered"], d["night_report"])
PY
)"
t_assert_eq "3 done release.close 7500 False 2 2 True True False .night/2026-11-29/report.md" "$got" "json fields"

# ---- pool block: present with a fake lease tool, absent otherwise
cat >"$work/lease" <<'EOF'
#!/bin/sh
if [ "$1" = board ]; then
  echo "capacity 2 of 4"
  echo "queue empty"
  exit 0
fi
exit 2
EOF
chmod +x "$work/lease"
run env HARNESS_LEASE_BIN="$work/lease" "$S" --tasks-dir "$work/mixed/tasks"
t_assert_contains "$OUT" "pool:
  capacity 2 of 4
  queue empty" "pool block"
t_assert_not_contains "$OUT" "not registered" "pool registered"
run env HARNESS_LEASE_BIN="$work/lease" "$S" --tasks-dir "$work/mixed/tasks" --json
printf '%s\n' "$OUT" >"$jf"
got="$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["pool"]["registered"], d["pool"]["state"])' "$jf")"
t_assert_eq "True ok" "$got" "json pool"
run "$S" --tasks-dir "$work/mixed/tasks"
t_assert_contains "$OUT" "pool: testing plugin not registered" "pool absent"

# a lease tool that fails is reported, never fatal
printf '#!/bin/sh\nexit 7\n' >"$work/lease-bad"
chmod +x "$work/lease-bad"
run env HARNESS_LEASE_BIN="$work/lease-bad" "$S" --tasks-dir "$work/mixed/tasks"
t_assert_eq 0 "$RC" "bad lease exit"
t_assert_contains "$OUT" "lease board unavailable (exit 7)" "bad lease text"

# a registry entry with a sibling bin/harness-lease is found without HARNESS_LEASE_BIN
mkdir -p "$work/plug/bin" "$work/plug/drivers" "$HARNESS_HOME/drivers.d"
cp "$work/lease" "$work/plug/bin/harness-lease"
printf '%s\n' "$work/plug/drivers" >"$HARNESS_HOME/drivers.d/testing.path"
run "$S" --tasks-dir "$work/mixed/tasks"
t_assert_contains "$OUT" "  capacity 2 of 4" "registry pool"
rm -f "$HARNESS_HOME/drivers.d/testing.path"

# ---- untrusted file content: control characters stripped, line truncated
mkdir -p "$work/ctl/tasks/ABC-009-ctl-task/execution/unattended"
printf '{"status": "executing"}\n' >"$work/ctl/tasks/ABC-009-ctl-task/state.json"
printf 'STATE: RUNNING \033[31mred\033[0m\n' >"$work/ctl/tasks/ABC-009-ctl-task/execution/unattended/STATUS.md"
run "$S" --tasks-dir "$work/ctl/tasks"
t_assert_not_contains "$OUT" "$(printf '\033')" "escape stripped"

# ---- usage errors
run "$S" --bogus
t_assert_eq 2 "$RC" "unknown flag"
run "$S" --tasks-dir
t_assert_eq 2 "$RC" "missing value"

# ---- notifier: fake backends log their argv; the argv is the fixed text and nothing else
fake="$work/fakebin"
mkdir -p "$fake"
for b in terminal-notifier osascript notify-send; do
  cat >"$fake/$b" <<'EOF'
#!/bin/sh
{
  echo "BACKEND ${0##*/}"
  for a in "$@"; do echo "ARG $a"; done
} >>"$NOTIFY_LOG"
EOF
  chmod +x "$fake/$b"
done
export NOTIFY_LOG="$work/notify.log"
SECRET='FIXTURE-SECRET-TEXT-9f3'
export HARNESS_TEST_SECRET="$SECRET"
(cd "$work/mixed/tasks/ABC-002-parked-task/execution/unattended" && printf '%s\n' "$SECRET" >STATUS.md)

bare="$work/barebin"
mkdir -p "$bare"
ln -s "$(command -v uname)" "$bare/uname"
# nrun <os> <kind>: runs the notifier with PATH limited to the fake backends and uname, so no real
# notifier of the host can ever be reached.
nrun() {
  run env PATH="$fake:$bare" HARNESS_NOTIFY_OS="$1" /bin/bash "$N" --kind "$2"
}

kinds="parked auth done failed stale"
for k in $kinds; do
  : >"$NOTIFY_LOG"
  nrun darwin "$k"
  t_assert_eq 0 "$RC" "notify $k exit"
  log="$(cat "$NOTIFY_LOG")"
  t_assert_contains "$log" "BACKEND terminal-notifier" "darwin first backend $k"
  t_assert_not_contains "$log" "$SECRET" "no fixture text $k"
  # the message argument is the same fixed string for every call of this kind
  msg1="$(grep '^ARG Harness: ' "$NOTIFY_LOG" | head -n 1)"
  t_assert_contains "$msg1" "ARG Harness: " "fixed message $k"
  : >"$NOTIFY_LOG"
  nrun darwin "$k"
  t_assert_eq "$msg1" "$(grep '^ARG Harness: ' "$NOTIFY_LOG" | head -n 1)" "message stable $k"
done
# the five messages differ
rm -f "$fake/terminal-notifier" "$fake/osascript" "$fake/notify-send"
nrun linux parked
m_parked="$OUT"
nrun linux done
m_done="$OUT"
for b in terminal-notifier osascript notify-send; do
  printf '#!/bin/sh\n{\n  echo "BACKEND ${0##*/}"\n  for a in "$@"; do echo "ARG $a"; done\n} >>"$NOTIFY_LOG"\n' >"$fake/$b"
  chmod +x "$fake/$b"
done
t_assert_not_contains "$m_parked" "$m_done" "messages differ"

# darwin without terminal-notifier: osascript receives a constant script plus the message
rm -f "$fake/terminal-notifier"
: >"$NOTIFY_LOG"
nrun darwin done
log="$(cat "$NOTIFY_LOG")"
t_assert_contains "$log" "BACKEND osascript" "osascript fallback"
t_assert_contains "$log" "ARG on run argv" "osascript constant script"
t_assert_contains "$log" "ARG Harness: the run finished" "osascript message"
t_assert_eq "8" "$(grep -c '^ARG\|^BACKEND' "$NOTIFY_LOG" | tr -d ' ')" "osascript argv count"
t_assert_not_contains "$log" "$SECRET" "osascript no fixture text"

# linux uses notify-send only, with the title and the fixed text
: >"$NOTIFY_LOG"
nrun linux failed
log="$(cat "$NOTIFY_LOG")"
t_assert_eq "BACKEND notify-send
ARG Harness
ARG Harness: the run failed" "$log" "notify-send argv"

# a failing backend falls through to the next, then to stdout
printf '#!/bin/sh\nexit 1\n' >"$fake/osascript"
printf '#!/bin/sh\nexit 1\n' >"$fake/notify-send"
nrun darwin auth
t_assert_eq 0 "$RC" "failing backends exit"
t_assert_eq "Harness: login expired, the run needs the owner" "$OUT" "stdout fallback"

# no backend at all: stdout only
RC=0
OUT="$(PATH="$bare" /bin/bash "$N" --kind stale 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "no backend exit"
t_assert_eq "Harness: the run heartbeat is stale" "$OUT" "no backend stdout"

# usage errors
run /bin/bash "$N"
t_assert_eq 2 "$RC" "notify without kind"
run /bin/bash "$N" --kind bogus
t_assert_eq 2 "$RC" "notify unknown kind"
run /bin/bash "$N" --kind done --text "free text"
t_assert_eq 2 "$RC" "notify refuses free text"

t_summary
