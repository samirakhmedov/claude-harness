#!/usr/bin/env bash
# Tests for the testing plugin's agent, command and hooks: lints, hook structure and targets, the SessionStart
# registration hook (idempotent), the Stop pruning hook, and the absence of platform wording.
# Hooks run against scratch HOME and HARNESS_HOME directories. Device operations only ever use a scratch driver
# root holding the loopback driver; the registry written by the SessionStart hook lives in a different home
# that never runs a device operation.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"
# shellcheck source=plugins/harness/lib/portable.sh
. "$repo_root/plugins/harness/lib/portable.sh"

PT="$repo_root/plugins/harness-testing"
HOOKS="$PT/hooks/hooks.json"
AGENT="$PT/agents/device-tester.md"
CMD="$PT/commands/pool.md"
work="$(h_realpath "$(t_tmpdir)")"

export GIT_CEILING_DIRECTORIES="$work"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset HARNESS_FAKE_NOW HARNESS_FAKE_CAPACITY HARNESS_LEASE_TTL HARNESS_MAX_DEVICES HARNESS_PROJECT_DIR || true
unset HARNESS_DRIVER_DIRS HARNESS_LOOPBACK_DEVICES HARNESS_LOOPBACK_MAX HARNESS_LOOPBACK_OFFLINE || true
unset HARNESS_LOOPBACK_BOOT_FAIL HARNESS_BOOT_TIMEOUT HARNESS_DRIVER_TIMEOUT || true

# --- lints -------------------------------------------------------------------------------------------------
t_assert_exit 0 bash "$repo_root/tools/check-agents.sh" "$AGENT"
t_assert_exit 0 bash "$repo_root/tools/check-commands.sh" "$CMD"

# --- hooks file structure ----------------------------------------------------------------------------------
t_assert_exit 0 jq -e '.hooks | has("SessionStart") and has("Stop")' "$HOOKS"
t_assert_eq "SessionStart Stop" "$(jq -r '.hooks | keys | sort | join(" ")' "$HOOKS")" "only the two verified events"
if grep -q 'SessionEnd' "$HOOKS"; then
  t_assert_eq "absent" "present" "SessionEnd must not appear in the hooks file"
else
  t_assert_eq "absent" "absent" "SessionEnd absent"
fi
if grep -q 'CLAUDE_PROJECT_DIR' "$HOOKS"; then
  t_assert_eq "absent" "present" "hook paths use the plugin root only"
else
  t_assert_eq "absent" "absent" "no project dir variable"
fi
t_assert_exit 0 jq -e '[.hooks[][].hooks[] | select(.type == "command") | .command | contains("${CLAUDE_PLUGIN_ROOT}")] | all' "$HOOKS"

# Every plugin-root target named by a hook exists.
targets="$(grep -o 'CLAUDE_PLUGIN_ROOT}/[A-Za-z0-9_./-]*' "$HOOKS" | sed 's/CLAUDE_PLUGIN_ROOT}\///' | sort -u)"
t_assert_contains "$targets" "bin/harness-lease" "the hooks call harness-lease"
for rel in $targets; do
  if [ -e "$PT/$rel" ]; then
    t_assert_eq present present "hook target $rel"
  else
    t_assert_eq present missing "hook target $rel"
  fi
done

# hook_cmd <event>: the first command of an event, with the plugin root left as the variable the shell expands.
hook_cmd() {
  jq -r --arg e "$1" '.hooks[$e][0].hooks[0].command' "$HOOKS"
}
# run_hook <event> <home> <harness-home>: runs the hook command the way the host does (a shell with the root set).
run_hook() {
  CLAUDE_PLUGIN_ROOT="$PT" HOME="$2" HARNESS_HOME="$3" bash -c "$(hook_cmd "$1")"
}

# --- SessionStart registers the plugin's driver root, idempotently ------------------------------------------
home1="$work/home1"
hh1="$work/hh1"
mkdir -p "$home1" "$hh1"
rc=0
run_hook SessionStart "$home1" "$hh1" || rc=$?
t_assert_eq 0 "$rc" "SessionStart hook exit"
reg="$hh1/drivers.d/harness-testing.path"
if [ -f "$reg" ]; then t_assert_eq present present "registry file written"; else t_assert_eq present missing "registry file written"; fi
t_assert_eq "$PT/drivers" "$(head -n 1 "$reg")" "the registry holds the plugin drivers directory"
t_assert_eq 1 "$(find "$hh1/drivers.d" -type f | wc -l | tr -d ' ')" "exactly one tiny file is written"
before="$(cat "$reg")"
m1="$(h_mtime "$reg")"
sleep 1.2
run_hook SessionStart "$home1" "$hh1"
t_assert_eq "$before" "$(cat "$reg")" "second run leaves the content unchanged"
t_assert_eq "$m1" "$(h_mtime "$reg")" "second run does not rewrite the file"
t_assert_eq 1 "$(find "$hh1" -type f | wc -l | tr -d ' ')" "second run adds no file"
out="$(CLAUDE_PLUGIN_ROOT="$PT" HARNESS_HOME="$hh1" bash "$PT/bin/harness-lease" register --plugin-root "$PT")"
t_assert_contains "$out" "already registered" "register reports the idempotent case"
# A missing script never blocks: the guard exits 0.
rc=0
CLAUDE_PLUGIN_ROOT="$work/no-such-root" HARNESS_HOME="$hh1" bash -c "$(hook_cmd SessionStart)" || rc=$?
t_assert_eq 0 "$rc" "a missing script does not block"
rc=0
CLAUDE_PLUGIN_ROOT="$work/no-such-root" HARNESS_HOME="$hh1" bash -c "$(hook_cmd Stop)" || rc=$?
t_assert_eq 0 "$rc" "a missing script does not block the Stop hook"

# --- Stop prunes an expired lease --------------------------------------------------------------------------
# A scratch driver root with only the loopback driver, and a pool home that has no registry file.
roots="$work/roots"
mkdir -p "$roots"
ln -s "$PT/drivers/loopback" "$roots/loopback"
home2="$work/home2"
hh2="$work/hh2"
mkdir -p "$home2" "$hh2"
export HARNESS_DRIVER_DIRS="$roots"
export HARNESS_LOOPBACK_DEVICES=1
export HARNESS_LOOPBACK_MAX=2
t0="$(date +%s)"
rc=0
HARNESS_HOME="$hh2" HARNESS_FAKE_NOW="$t0" bash "$PT/bin/harness-lease" acquire TA --kind loopback --timeout 5 >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "fixture lease acquired"
rc=0
HARNESS_HOME="$hh2" bash "$PT/bin/harness-lease" status TA >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "the fixture lease exists before the Stop hook"
# A Stop hook run after the lease expired (the clock is a test hook) drops it.
rc=0
HARNESS_FAKE_NOW=$((t0 + 5000)) run_hook Stop "$home2" "$hh2" || rc=$?
t_assert_eq 0 "$rc" "Stop hook exit"
rc=0
HARNESS_HOME="$hh2" bash "$PT/bin/harness-lease" status TA >/dev/null 2>&1 || rc=$?
t_assert_eq 4 "$rc" "the expired lease is gone after the Stop hook"
# A live lease survives a Stop hook run.
HARNESS_HOME="$hh2" HARNESS_FAKE_NOW="$t0" bash "$PT/bin/harness-lease" acquire TB --kind loopback --timeout 5 >/dev/null 2>&1
HARNESS_FAKE_NOW=$((t0 + 10)) run_hook Stop "$home2" "$hh2"
rc=0
HARNESS_HOME="$hh2" bash "$PT/bin/harness-lease" status TB >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "a live lease survives the Stop hook"
HARNESS_HOME="$hh2" bash "$PT/bin/harness-lease" release TB >/dev/null 2>&1

# --- platform-neutral wording ------------------------------------------------------------------------------
if grep -nEi '\b(adb|simctl|xcrun|playwright|emulator)\b' "$AGENT" "$CMD" >/dev/null; then
  t_assert_eq clean found "agent and command name no platform tool"
else
  t_assert_eq clean clean "agent and command name no platform tool"
fi
for v in WORKS WORKS_WITH_DEVIATION BROKEN DEFERRED STUCK; do
  t_assert_contains "$(cat "$AGENT")" "$v" "verdict $v in the agent"
done
t_assert_contains "$(cat "$AGENT")" "model: haiku" "the tester runs on the cheap model"
t_assert_contains "$(cat "$CMD")" "harness-driver-check" "the pool command offers the conformance suite"
for v in WORKS WORKS_WITH_DEVIATION BROKEN DEFERRED STUCK; do
  t_assert_contains "$(cat "$PT/docs/device-scenario.md")" "$v" "verdict $v in the scenario template"
done

t_summary
