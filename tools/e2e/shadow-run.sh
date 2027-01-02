#!/usr/bin/env bash
set -euo pipefail
# Shadow run: proves the two plugins work end to end next to the untouched legacy tree.
# Usage: TASK_DIR=<task dir> bash tools/e2e/shadow-run.sh [--live | --live-resume]
#   (no flag)  offline section only. It never starts claude for a model turn (check-plugins.sh runs the
#              local `claude plugin validate`, which is not a model call). Rewrites offline.md, parity.md
#              and report.md; never touches live.md.
#   --live     offline section, then the live section ONCE: three model checks (V9 smoke, V11-live abort,
#              driver run of the light profile) in a scratch project, every claude launch metered through
#              `harness-verify budget-take` (the driver meters its own launches). Refused with exit 1 when
#              live.md already exists (the owner deletes it deliberately to repeat), when the owner line
#              LIVE-CLAUDE-CALLS is missing or says none, or when the offline section did not pass.
#   --live-resume  offline section, then ONE resume of the driver run in the scratch project preserved by an earlier
#              live run: `harness-run --stages build,release` on the same task. Refused with exit 2 and no call
#              unless live.md holds the live checks of that earlier run, the preserved project exists, its task is
#              not done and live.md has no LIVE-RESUME-USED marker. The marker line is written FIRST; the result
#              lines are APPENDED to live.md (earlier lines are never edited); the launches are metered like the
#              normal live run (p40 budget key, usd40 cap for this resume).
# Output directory: $TASK_DIR/execution/shadow (offline.md, live.md, report.md, parity.md, calls.txt and
# scratch directories). report.md is assembled by EVERY run from offline.md plus live.md when it exists.
# Preconditions (nothing is written when one fails, exit 1): $TASK_DIR/research/answers.md carries a line
# starting with OWNER-CLAUDEMD-REVIEWED. Exit codes: 0 done, 1 refused or a live precondition failed, 2 usage.
# Safety: scratch HOME and project live under the shadow directory; device operations use a scratch driver
# root (loopback driver plus the stub-backed drivers) and never the real adb, emulators or simulators.

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
WT="$(cd "$here/../.." && pwd -P)"
P="$WT/plugins/harness"
PT="$WT/plugins/harness-testing"
FXD="$WT/tools/tests/fixtures/drivers"

LIVE_FLAG=0
case "${1:-}" in
  "") ;;
  --live) LIVE_FLAG=1 ;;
  --live-resume) LIVE_FLAG=2 ;;
  *)
    echo "usage: TASK_DIR=<task dir> bash tools/e2e/shadow-run.sh [--live | --live-resume]" >&2
    exit 2
    ;;
esac
if [ $# -gt 1 ]; then
  echo "usage: TASK_DIR=<task dir> bash tools/e2e/shadow-run.sh [--live | --live-resume]" >&2
  exit 2
fi

TD="${TASK_DIR:-}"
if [ -z "$TD" ] || [ ! -d "$TD" ]; then
  echo "shadow-run: TASK_DIR must name the task directory" >&2
  exit 2
fi
TD="$(cd "$TD" && pwd -P)"
PROJ_ROOT="${PROJECT_ROOT:-${TD%/.tasks/*}}"
ANSWERS="$TD/research/answers.md"
SH="$TD/execution/shadow"
OFFLINE="$SH/offline.md"
LIVE="$SH/live.md"
REPORT="$SH/report.md"
PARITY="$SH/parity.md"
CALLS="$SH/calls.txt"
LIVE_CMD="bash tools/e2e/shadow-run.sh --live"
RESUME_CMD="bash tools/e2e/shadow-run.sh --live-resume"

# ---- owner preconditions: checked first, nothing is written when one fails
if [ ! -f "$ANSWERS" ] || ! grep -q '^OWNER-CLAUDEMD-REVIEWED' "$ANSWERS"; then
  echo "FAIL - blocked-owner-claudemd-review: $ANSWERS has no OWNER-CLAUDEMD-REVIEWED line" >&2
  exit 1
fi
OWNER_LINE="$(grep '^LIVE-CLAUDE-CALLS:' "$ANSWERS" | head -n 1 || true)"
P40=""
USD40=""
case "$OWNER_LINE" in
  *p40=*)
    P40="$(printf '%s\n' "$OWNER_LINE" | sed -n 's/.*p40=\([0-9][0-9]*\).*/\1/p')"
    USD40="$(printf '%s\n' "$OWNER_LINE" | sed -n 's/.*usd40=\([0-9][0-9]*\(\.[0-9][0-9]*\)\{0,1\}\).*/\1/p')"
    ;;
esac
if [ -n "$P40" ] && [ "$P40" -gt 0 ] && [ -n "$USD40" ]; then OWNER_LIVE=1; else OWNER_LIVE=0; fi

if [ "$LIVE_FLAG" = 1 ]; then
  if [ -e "$LIVE" ]; then
    echo "live.md exists: a live run is never repeated automatically" >&2
    exit 1
  fi
  if [ "$OWNER_LIVE" = 0 ]; then
    for id in V9 V11-live driver-run-light; do
      echo "DEFERRED (owner-consent): $LIVE_CMD # $id"
    done
    echo "shadow-run: the LIVE-CLAUDE-CALLS line with p40 and usd40 is missing or says none; no live call is allowed" >&2
    exit 1
  fi
fi

# ---- --live-resume refusals (exit 2, nothing written, no call)
RLP=""
if [ "$LIVE_FLAG" = 2 ]; then
  resume_refuse() {
    echo "shadow-run: --live-resume refused: $*" >&2
    exit 2
  }
  if [ ! -f "$LIVE" ]; then resume_refuse "live.md is absent: the resume continues the checks of an earlier live run"; fi
  if ! grep -q '^PASS V9' "$LIVE" || ! grep -q '^PASS V11-live' "$LIVE" || ! grep -q 'driver-run-light' "$LIVE"; then
    resume_refuse "live.md lacks the live checks V9, V11-live and driver-run-light of the earlier run"
  fi
  if grep -q '^LIVE-RESUME-USED' "$LIVE"; then resume_refuse "live.md has a LIVE-RESUME-USED marker: the resume is never repeated"; fi
  if [ "$OWNER_LIVE" = 0 ]; then resume_refuse "the LIVE-CLAUDE-CALLS line with p40 and usd40 is missing or says none"; fi
  RLP="$(sed -n 's/.*scratch project \(\/[^ ]*\)$/\1/p' "$LIVE" | tail -n 1)"
  if [ -z "$RLP" ] || [ ! -d "${RLP%/*}" ]; then resume_refuse "no preserved scratch project is named in live.md"; fi
  RLK="$(cd "${RLP%/*}" && pwd -P)"
  case "$RLK" in
    "$SH"/live.??????) ;;
    *) resume_refuse "the preserved project is not a scratch directory of this task" ;;
  esac
  RLP="$RLK/${RLP##*/}"
  if [ ! -f "$RLP/.tasks/ABC-001-fixture-task/state.json" ]; then resume_refuse "the preserved project has no task ABC-001-fixture-task"; fi
  if [ "$(jq -r '.status // ""' "$RLP/.tasks/ABC-001-fixture-task/state.json" 2>/dev/null || true)" = "done" ]; then
    resume_refuse "the task in the preserved project is already done"
  fi
fi

mkdir -p "$SH"
# shellcheck source=plugins/harness/lib/portable.sh
# shellcheck disable=SC1091
. "$P/lib/portable.sh"
# shellcheck source=plugins/harness/lib/run-common.sh
# shellcheck disable=SC1091
. "$P/lib/run-common.sh"

# ---- results
LINES=()
TABLE=()
emit() { # PASS|FAIL <id> <detail>
  LINES[${#LINES[@]}]="$1 $2: $3"
  echo "$1 $2: $3"
}
defer() { # <class> <command> <id>
  LINES[${#LINES[@]}]="DEFERRED ($1): $2 # $3"
  echo "DEFERRED ($1): $2 # $3"
}
C_OK=1
C_WHY=""
c_begin() {
  C_OK=1
  C_WHY=""
}
c_fail() {
  C_OK=0
  C_WHY="${C_WHY}${C_WHY:+; }$*"
}
c_eq() { # label want got
  [ "$2" = "$3" ] || c_fail "$1: want $2 got $3"
  return 0
}
c_has() { # label haystack needle
  case "$2" in
    *"$3"*) ;;
    *) c_fail "$1: [$3] not in output [$(printf '%s' "$2" | head -c 160 | tr '\n' ' ')]" ;;
  esac
  return 0
}
c_end() { # id pass-detail
  if [ "$C_OK" = 1 ]; then emit PASS "$1" "$2"; else emit FAIL "$1" "$C_WHY"; fi
}

# ---- scratch environment (offline section)
W=""
# shellcheck disable=SC2329 # invoked through trap
cleanup_offline() {
  case "$W" in
    "$SH"/off.??????*) [ ! -L "$W" ] && rm -rf "$W" ;;
  esac
  return 0
}
trap cleanup_offline EXIT

H_HOME=""
H_PATH=""
H_DATA=""
# hx <env assignments...> <command...>: a clean environment with the scratch HOME and data directory.
hx() {
  env -i TMPDIR="${TMPDIR:-/tmp}" HOME="$H_HOME" PATH="$H_PATH" HARNESS_HOME="$H_DATA" LC_ALL=C "$@"
}
PROJ=""
px() { # the same, run from the scratch project
  (cd "$PROJ" && hx "$@")
}
RC=0
OUT=""
rn() {
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}
fx() { # a fixture command that must succeed
  rn "$@"
  if [ "$RC" != 0 ]; then c_fail "fixture step failed (rc $RC): ${*:1:6}: $(printf '%s' "$OUT" | head -c 160 | tr '\n' ' ')"; fi
  return 0
}

setup_offline() {
  W="$(mktemp -d "$SH/off.XXXXXX")"
  W="$(cd "$W" && pwd -P)"
  mkdir -p "$W/home" "$W/data-main" "$W/data-empty" "$W/proj"
  H_HOME="$W/home"
  H_PATH="$P/bin:$PT/bin:$PATH"
  H_DATA="$W/data-main"
  PROJ="$W/proj"
  git -C "$PROJ" init -q
  git -C "$PROJ" -c user.name=shadow -c user.email=shadow@example.invalid commit -q --allow-empty -m init
  mkdir -p "$PROJ/.tasks" "$PROJ/.worktrees"
}

# ---- fixtures built through the real tools
fx_task() { # id profile
  local id="$1" d="$PROJ/.tasks/$1"
  mkdir -p "$d" "$PROJ/.worktrees/$id"
  fx px harness-state init "$d" --task-id "$id" --isolation worktree --branch "$id" --worktree ".worktrees/$id"
  fx px harness-state set "$d" profile="$2"
}
fx_steps() { # task-dir stage profile [skip-id ...]
  local d="$1" st="$2" prof="$3" sid skip s
  shift 3
  for sid in $(px harness-ladder steps --stage "$st" --profile "$prof" --task-dir "$d"); do
    skip=0
    for s in "$@"; do
      if [ "$s" = "$sid" ]; then skip=1; fi
    done
    [ "$skip" = 0 ] || continue
    fx px harness-state step "$d" "$sid" "done" --reason fixture --stage "$st"
  done
}
fx_planned() { # task-dir: phases, plan files and status planned (the state a finished plan stage leaves)
  local d="$1"
  fx px harness-state set "$d" phases.research.status=in_progress --stage research
  fx px harness-state set "$d" phases.research.status=done --stage research
  fx px harness-state set "$d" phases.planning.status=in_progress --stage plan
  fx px harness-state set "$d" phases.planning.status=done --stage plan
  fx px harness-state set "$d" phases.critique.status=in_progress --stage plan
  fx px harness-state set "$d" phases.critique.status=pass --stage plan
  fx px harness-state set "$d" status=planned --stage plan
  mkdir -p "$d/plan"
  printf '# plan\n' >"$d/plan/index.md"
  printf '{}\n' >"$d/plan/waves.json"
}
pf() { # stage task-id: preflight in the scratch project
  rn px harness-preflight --stage "$1" --task "$2" --plugin-root "$P" --cwd "$PROJ"
}

# ---- offline checks
chk_doctor() {
  c_begin
  rn px harness-doctor write --plugin-root "$P" --project-root "$PROJ"
  c_eq "doctor write" 0 "$RC"
  rn px harness-doctor --require
  c_eq "doctor --require" 0 "$RC"
  rn px harness-doctor --json
  c_eq "doctor --json" 0 "$RC"
  c_end doctor-write-require "capability file written to the scratch data dir and valid (exit 0)"
}

chk_v11_offline() {
  c_begin
  local st now stale
  now="$(date +%s)"
  stale=$((now + 172800))
  for st in build release; do
    rn px harness-preflight --stage "$st" --plugin-root "$P" --cwd "$PROJ"
    c_eq "$st with a valid file" 0 "$RC"
    rn env -i TMPDIR="${TMPDIR:-/tmp}" HOME="$H_HOME" PATH="$H_PATH" HARNESS_HOME="$W/data-empty" LC_ALL=C harness-preflight --stage "$st" --plugin-root "$P" --cwd "$PROJ"
    c_eq "$st absent file" 10 "$RC"
    c_has "$st absent file" "$OUT" "/harness:setup"
    rn px HARNESS_FAKE_NOW="$stale" harness-preflight --stage "$st" --plugin-root "$P" --cwd "$PROJ"
    c_eq "$st stale file" 10 "$RC"
    c_has "$st stale file" "$OUT" "/harness:setup"
    rn px HARNESS_FAKE_HOSTNAME=another-host harness-preflight --stage "$st" --plugin-root "$P" --cwd "$PROJ"
    c_eq "$st wrong-host file" 10 "$RC"
    c_has "$st wrong-host file" "$OUT" "/harness:setup"
  done
  c_end V11-offline "build and release preflight exit 10 naming /harness:setup for an absent, a stale and a wrong-host capability file, exit 0 for a valid one"
}

chk_hook_offline() {
  c_begin
  local cmd args prompt rc_want
  for cmd in "harness:task|add a login page" "harness:build|ABC-001-fixture-task" "harness:release|ABC-001-fixture-task" "harness:setup|"; do
    args="${cmd#*|}"
    cmd="${cmd%%|*}"
    prompt="/$cmd${args:+ $args}"
    rc_want=2
    if [ "$cmd" = "harness:setup" ]; then rc_want=0; fi
    RC=0
    OUT="$(jq -n --arg n "$cmd" --arg a "$args" --arg p "$prompt" \
      '{session_id: "shadow", hook_event_name: "UserPromptExpansion", expansion_type: "slash_command", command_name: $n, command_args: $a, command_source: "plugin", prompt: $p}' \
      | (cd "$PROJ" && env -i TMPDIR="${TMPDIR:-/tmp}" HOME="$H_HOME" PATH="$H_PATH" HARNESS_HOME="$W/data-empty" LC_ALL=C harness-preflight --hook --plugin-root "$P" --cwd "$PROJ") 2>&1)" || RC=$?
    c_eq "hook $cmd without a capability file" "$rc_want" "$RC"
  done
  c_end V11-hook-offline "the UserPromptExpansion hook blocks harness:task, harness:build and harness:release (exit 2) and lets harness:setup through (exit 0) when no capability file exists"
}

chk_ledger_build() {
  c_begin
  local id=ABC-001-fixture-task d
  d="$PROJ/.tasks/$id"
  fx_task "$id" light
  fx_steps "$d" prepare light
  fx_steps "$d" research light
  fx_steps "$d" plan light plan.critique
  fx_planned "$d"
  pf build "$id"
  c_eq "build without plan.critique" 12 "$RC"
  c_has "build without plan.critique" "$OUT" "AUDIT-MISSING plan.critique"
  fx px harness-state step "$d" plan.critique "done" --reason fixture --stage plan
  pf build "$id"
  c_eq "build with plan.critique" 0 "$RC"
  c_end ledger-audit-build-preflight-12 "build preflight exits 12 with AUDIT-MISSING plan.critique, exits 0 once the record exists"
}

chk_ledger_cumulative() {
  c_begin
  local id=ABC-002-full-cumulative d
  d="$PROJ/.tasks/$id"
  fx_task "$id" full
  fx_steps "$d" prepare full
  fx_steps "$d" research full research.topic.stack
  fx_steps "$d" spec full
  fx_steps "$d" plan full
  fx_planned "$d"
  rn px harness-ladder audit --task-dir "$d" --stage plan
  c_eq "plan stage audit alone" 0 "$RC"
  pf build "$id"
  c_eq "build with a research record missing" 12 "$RC"
  c_has "build with a research record missing" "$OUT" "AUDIT-MISSING research.topic.stack"
  fx px harness-state step "$d" research.topic.stack "done" --reason fixture --stage research
  pf build "$id"
  c_eq "build with the research record present" 0 "$RC"
  c_has "build with the research record present" "$OUT" "LADDER_PROFILE=full"
  c_end ledger-audit-cumulative-12 "full profile with a complete plan stage: build preflight exits 12 with AUDIT-MISSING research.topic.stack (the audit reaches back to research), exits 0 once recorded; build.snapshots needs no record under worktree isolation"
}

chk_d9() {
  c_begin
  local id=ABC-003-full-spec-window d
  d="$PROJ/.tasks/$id"
  fx_task "$id" full
  fx_steps "$d" prepare full
  fx_steps "$d" research full
  fx_steps "$d" spec full spec.agile spec.critic
  # the plan work runs inside the spec window: planner and critique are recorded with --stage plan before agile-map and the spec critic
  fx_steps "$d" plan full
  fx_planned "$d"
  rn px harness-ladder audit --task-dir "$d" --stage plan
  c_eq "plan audit inside the spec window" 0 "$RC"
  rn px harness-ladder audit --task-dir "$d" --stage spec
  c_eq "spec audit before agile and critic" 1 "$RC"
  c_has "spec audit before agile and critic" "$OUT" "AUDIT-MISSING spec.agile"
  pf build "$id"
  c_eq "build before the spec window closes" 12 "$RC"
  fx px harness-state step "$d" spec.agile "done" --reason fixture --stage spec
  fx px harness-state step "$d" spec.critic "done" --reason fixture --stage spec
  rn px harness-ladder audit --task-dir "$d" --through spec
  c_eq "cumulative audit through spec" 0 "$RC"
  pf build "$id"
  c_eq "build after the spec window closes" 0 "$RC"
  c_end D9-plan-in-spec-window "full profile: plan.planner and plan.critique recorded before spec.agile and spec.critic; the plan audit passes while the spec audit names spec.agile, and the cumulative audit passes once both are recorded"
}

chk_close_line() {
  c_begin
  local f="$P/commands/release.md"
  if grep -qE 'harness-state step[^;]*release\.close done.*harness-ladder audit[^;]*--stage release.*status=done' "$f"; then
    :
  else
    c_fail "commands/release.md has no close line in the order step, audit, status"
  fi
  c_end D8-close-line "commands/release.md spells the close order: record release.close, then harness-ladder audit --stage release, then status=done"
}

chk_light_closes() {
  c_begin
  local id=ABC-004-light-closes d st
  d="$PROJ/.tasks/$id"
  fx_task "$id" light
  for st in prepare research plan; do fx_steps "$d" "$st" light; done
  fx_planned "$d"
  pf build "$id"
  c_eq "build preflight of the light fixture" 0 "$RC"
  fx_steps "$d" build light
  fx px harness-state set "$d" status=executing --stage build
  fx px harness-state set "$d" phases.execution.status=in_progress --stage build
  fx px harness-state set "$d" phases.execution.status=done --stage build
  fx px harness-state set "$d" phases.verification.status=in_progress --stage build
  fx px harness-state set "$d" phases.verification.status=pass --stage build
  mkdir -p "$d/execution" "$d/verification"
  printf 'Verdict: PASS\n' >"$d/execution/verification.md"
  printf 'Verdict: PASS\n' >"$d/verification/verification.md"
  if [ -e "$d/execution/owner-checks.md" ] || [ -e "$d/execution/live-budget.json" ]; then c_fail "the fixture must have neither owner-checks.md nor live-budget.json"; fi
  pf release "$id"
  c_eq "release preflight" 0 "$RC"
  # the real close order of /harness:release, through the same tools the command uses
  rn px harness-verify owner-checks "$d"
  c_eq "owner-checks on a file-less task" 0 "$RC"
  rn px harness-verify budget "$d"
  c_eq "budget on a file-less task" 0 "$RC"
  rn px harness-ladder audit --task-dir "$d" --stage release
  c_eq "audit before the release.close record" 1 "$RC"
  c_has "audit before the release.close record" "$OUT" "AUDIT-MISSING release.close"
  fx px harness-state set "$d" phases.flow_release.status=in_progress --stage release
  # shellcheck disable=SC1010 # the structure test matches this line as written
  fx px harness-state step "$d" release.close done --reason close --stage release
  rn px harness-ladder audit --task-dir "$d" --stage release
  c_eq "audit after the release.close record" 0 "$RC"
  rn px harness-state set "$d" status=done --stage build
  c_eq "status=done from the build stage" 4 "$RC"
  rn px harness-state set "$d" status=done phases.flow_release.status=done --stage release
  c_eq "status=done from the release stage" 0 "$RC"
  c_eq "final top-level status" "done" "$(px harness-state get "$d" status 2>/dev/null || true)"
  if [ "$C_OK" = 1 ]; then
    emit PASS light-profile-closes "light task with neither owner-checks.md nor live-budget.json closes: owner-checks 0, budget 0, audit 1 before and 0 after the release.close record, status=done refused from build (4) and accepted from release, final status done"
  else
    emit FAIL light-profile-closes "$C_WHY"
  fi
}

chk_session_warn() {
  c_begin
  local id=ABC-005-session-model d line
  d="$PROJ/.tasks/$id"
  fx_task "$id" light
  fx_steps "$d" prepare light
  fx_steps "$d" research light
  fx_steps "$d" plan light
  fx_planned "$d"
  rn px harness-preflight --stage build --task "$id" --plugin-root "$P" --cwd "$PROJ" --session-model claude-opus-5-5
  c_eq "preflight with a mismatching session model" 0 "$RC"
  line="$(printf '%s\n' "$OUT" | grep '^WARN' | head -n 1 || true)"
  if [ -z "$line" ]; then c_fail "no WARN line for a mismatching session model"; fi
  c_end session-model-warn "preflight never fails on a session model mismatch and prints: ${line:-none}"
}

chk_ladder() {
  rn px harness-ladder check --plugin-root "$P"
  if [ "$RC" = 0 ]; then
    emit PASS ladder-check "harness-ladder check: $(printf '%s' "$OUT" | tail -n 1)"
  else
    emit FAIL ladder-check "exit $RC: $(printf '%s' "$OUT" | head -n 3 | tr '\n' ' ')"
  fi
  rn px harness-ladder check --strict --plugin-root "$P"
  if [ "$RC" = 0 ]; then
    emit PASS ladder-check-strict "harness-ladder check --strict: $(printf '%s' "$OUT" | tail -n 1)"
  else
    emit FAIL ladder-check-strict "exit $RC, $(printf '%s\n' "$OUT" | grep -c '^DRIFT-') finding(s): $(printf '%s' "$OUT" | head -n 10 | tr '\n' ' ')"
  fi
}

chk_plugins() {
  rn bash "$WT/tools/check-plugins.sh"
  if [ "$RC" = 0 ]; then
    emit PASS plugins-validate "tools/check-plugins.sh exit 0: $(printf '%s' "$OUT" | tail -n 1)"
  else
    emit FAIL plugins-validate "exit $RC: $(printf '%s' "$OUT" | tail -n 3 | tr '\n' ' ')"
  fi
}

chk_core_alone() {
  c_begin
  H_DATA="$W/data-core"
  mkdir -p "$H_DATA"
  rn px harness-doctor write --plugin-root "$P" --project-root "$PROJ"
  c_eq "doctor write without the testing plugin" 0 "$RC"
  rn px harness-doctor --json
  c_eq "drivers map without the testing plugin" "{}" "$(printf '%s' "$OUT" | jq -c '.drivers' 2>/dev/null || echo bad)"
  # the free-space hook is pinned: this check is about the missing plugin, not about the host disk
  rn px HARNESS_FAKE_FREE_BYTES=100000000000 harness-doctor check
  c_eq "doctor check without the testing plugin" 0 "$RC"
  rn px harness-preflight --stage build --plugin-root "$P" --cwd "$PROJ"
  c_eq "preflight without the testing plugin" 0 "$RC"
  H_DATA="$W/data-main"
  c_end core-without-testing-plugin "empty driver registry: harness-doctor --json shows drivers as {}, check exits 0, preflight exits 0"
}

DRV_JSON=""
chk_core_with_testing() {
  c_begin
  local fxp="$FXD/android-stubs:$FXD/ios-stubs:$FXD/web-stubs" n a x
  H_DATA="$W/data-testing"
  mkdir -p "$H_DATA" "$W/tp/drivers"
  for n in loopback android ios web; do ln -s "$PT/drivers/$n" "$W/tp/drivers/$n"; done
  chmod +x "$FXD/android-stubs/adb" "$FXD/android-stubs/emulator" "$FXD/ios-stubs/xcrun" "$FXD/web-stubs/web-runner"
  # safety net: the stubs must win over any real tool, otherwise nothing runs
  a="$(PATH="$fxp:$H_PATH" command -v adb || true)"
  x="$(PATH="$fxp:$H_PATH" command -v xcrun || true)"
  if [ "$a" != "$FXD/android-stubs/adb" ] || [ "$x" != "$FXD/ios-stubs/xcrun" ]; then
    c_fail "the stub adb or xcrun is not first on PATH; refusing to run any driver detect"
  else
    rn px harness-lease register --plugin-root "$W/tp"
    c_eq "harness-lease register" 0 "$RC"
    rn env -i TMPDIR="${TMPDIR:-/tmp}" HOME="$H_HOME" PATH="$fxp:$H_PATH" HARNESS_HOME="$H_DATA" LC_ALL=C HARNESS_ANDROID_ASSUME_SERVER=1 HARNESS_WEB_RUNNER="$FXD/web-stubs/web-runner" \
      harness-doctor write --plugin-root "$P" --project-root "$PROJ"
    c_eq "doctor write with the testing plugin" 0 "$RC"
    DRV_JSON="$(env -i TMPDIR="${TMPDIR:-/tmp}" HOME="$H_HOME" PATH="$H_PATH" HARNESS_HOME="$H_DATA" LC_ALL=C harness-doctor --json 2>/dev/null | jq -c '.drivers' 2>/dev/null || echo '{}')"
    c_eq "loopback usable" true "$(printf '%s' "$DRV_JSON" | jq -r '.loopback.usable' 2>/dev/null || echo bad)"
    for n in android ios web; do
      c_eq "driver $n recorded" true "$(printf '%s' "$DRV_JSON" | jq -r --arg n "$n" 'has($n)' 2>/dev/null || echo bad)"
    done
    TABLE=()
    TABLE[0]="| driver | usable | reason (stub-backed run, not the real host) |"
    TABLE[1]="|---|---|---|"
    for n in loopback android ios web; do
      TABLE[${#TABLE[@]}]="| $n | $(printf '%s' "$DRV_JSON" | jq -r --arg n "$n" '.[$n].usable // "absent"') | $(printf '%s' "$DRV_JSON" | jq -r --arg n "$n" '(.[$n].reason // "") | .[0:90]' | tr '|' '/') |"
    done
  fi
  H_DATA="$W/data-main"
  c_end core-with-testing-plugin "scratch driver root registered (loopback plus stub-backed android, ios, web): doctor records loopback usable and android, ios, web as $(printf '%s' "$DRV_JSON" | jq -r '[to_entries[] | select(.key != "loopback") | "\(.key)=\(.value.usable)"] | join(" ")' 2>/dev/null || echo unknown) on stub backends"
  defer owner-consent "HARNESS_DRIVER_DIRS=plugins/harness-testing/drivers bash plugins/harness-testing/bin/harness-lease drivers" real-driver-probes
}

chk_pool() {
  c_begin
  local dev=""
  mkdir -p "$W/pool-root" "$W/data-pool"
  ln -s "$PT/drivers/loopback" "$W/pool-root/loopback"
  H_DATA="$W/data-pool"
  rn px HARNESS_DRIVER_DIRS="$W/pool-root" harness-lease acquire ABC-001-fixture-task --kind loopback --timeout 5
  c_eq "acquire on the loopback driver" 0 "$RC"
  dev="$(env -i TMPDIR="${TMPDIR:-/tmp}" HOME="$H_HOME" PATH="$H_PATH" HARNESS_HOME="$H_DATA" LC_ALL=C HARNESS_DRIVER_DIRS="$W/pool-root" harness-lease status ABC-001-fixture-task 2>/dev/null | awk '{print $3}' | head -n 1 || true)"
  if [ -z "$dev" ]; then c_fail "no leased device id after acquire"; fi
  rn px HARNESS_DRIVER_DIRS="$W/pool-root" harness-lease shot ABC-001-fixture-task --kind loopback --device "${dev:-loop-1}" "$W/pool-shot.png"
  c_eq "shot on the loopback driver" 0 "$RC"
  if [ ! -s "$W/pool-shot.png" ]; then c_fail "the screenshot file is empty"; fi
  rn px HARNESS_DRIVER_DIRS="$W/pool-root" harness-lease release ABC-001-fixture-task
  c_eq "release" 0 "$RC"
  rn px HARNESS_DRIVER_DIRS="$W/pool-root" harness-lease status ABC-001-fixture-task
  c_eq "status after release (no lease)" 4 "$RC"
  H_DATA="$W/data-main"
  c_end pool-smoke-loopback "acquire, shot and release on the loopback driver through a loopback-only scratch driver root (device ${dev:-none})"
}

# A host that refuses a loopback listener fails the driver suite on this one check; anything else stays a FAIL.
serve_refused() { # <suite exit status> <loopback_ephemeral value> <suite output>
  [ "$1" = 1 ] && [ "$2" = false ] || return 1
  [ "$(printf '%s\n' "$3" | grep -c '^not ok' || true)" = 1 ] || return 1
  printf '%s\n' "$3" | grep -x 'not ok [0-9][0-9]* - C6 serve prints one http:// or file:// URL' >/dev/null || return 1
  printf '%s\n' "$3" | grep -x '# fail 1' >/dev/null
}

chk_conformance() {
  local n res dcmd lo
  for n in loopback android ios web; do
    c_begin
    dcmd=""
    case "$n" in
      loopback) rn px harness-driver-check "$PT/drivers/loopback" --expect-usable ;;
      android)
        dcmd="HARNESS_ANDROID_ASSUME_SERVER=1 bash plugins/harness-testing/bin/harness-driver-check plugins/harness-testing/drivers/android --stubs tools/tests/fixtures/drivers/android-stubs --expect-usable"
        rn px HARNESS_ANDROID_ASSUME_SERVER=1 harness-driver-check "$PT/drivers/android" --stubs "$FXD/android-stubs" --expect-usable
        ;;
      ios)
        dcmd="HARNESS_FAKE_UNAME_S=Darwin bash plugins/harness-testing/bin/harness-driver-check plugins/harness-testing/drivers/ios --stubs tools/tests/fixtures/drivers/ios-stubs --expect-usable"
        rn px HARNESS_FAKE_UNAME_S=Darwin harness-driver-check "$PT/drivers/ios" --stubs "$FXD/ios-stubs" --expect-usable
        ;;
      web) rn px HARNESS_WEB_RUNNER="$FXD/web-stubs/web-runner" harness-driver-check "$PT/drivers/web" --stubs "$FXD/web-stubs" --expect-usable ;;
    esac
    if [ -n "$dcmd" ] && [ "$RC" != 0 ]; then
      lo="$(px harness-doctor --json 2>/dev/null | jq -r '.capabilities.loopback_ephemeral' 2>/dev/null || true)"
      if serve_refused "$RC" "$lo" "$OUT"; then
        defer owner-consent "$dcmd" "conformance-$n"
        continue
      fi
    fi
    c_eq "conformance $n" 0 "$RC"
    c_has "conformance $n" "$OUT" "# fail 0"
    res="$(printf '%s\n' "$OUT" | grep '^# pass' | head -n 1 || true)"
    c_end "conformance-$n" "harness-driver-check --expect-usable on ${n} (${res:-no summary}); stub backends, no hardware"
  done
  defer hardware "bash plugins/harness-testing/bin/harness-driver-check plugins/harness-testing/drivers/android --expect-usable" conformance-android-real
}

chk_parity() {
  local args=() rows
  if [ ! -d "$PROJ_ROOT/.agents/commands" ] || [ ! -d "$WT/.agents/commands" ]; then args=(--no-legacy); fi
  RC=0
  bash "$WT/tools/check-parity.sh" ${args[@]+"${args[@]}"} >"$PARITY.new" 2>&1 || RC=$?
  mv "$PARITY.new" "$PARITY"
  rows="$(grep -c -e '^[a-z][a-z0-9.-]* -> [a-z][a-z0-9.-]* -> ' "$PARITY" || true)"
  if [ "$RC" = 0 ] && [ -s "$PARITY" ]; then
    emit PASS parity "tools/check-parity.sh ${args[*]:-} exit 0, $rows legacy-to-ladder rows (parity.md)"
  else
    emit FAIL parity "tools/check-parity.sh exit $RC: $(tail -n 3 "$PARITY" | tr '\n' ' ')"
  fi
}

offline_section() {
  setup_offline
  chk_doctor
  chk_v11_offline
  chk_hook_offline
  chk_ledger_build
  chk_ledger_cumulative
  chk_d9
  chk_close_line
  chk_light_closes
  chk_session_warn
  chk_ladder
  chk_plugins
  chk_core_alone
  chk_core_with_testing
  chk_pool
  chk_conformance
  chk_parity
  {
    echo "# Offline results"
    echo
    local i=0
    while [ "$i" -lt "${#LINES[@]}" ]; do
      printf '%s\n' "${LINES[$i]}"
      i=$((i + 1))
    done
    echo
    echo "# Driver availability (stub-backed run)"
    echo
    i=0
    while [ "$i" -lt "${#TABLE[@]}" ]; do
      printf '%s\n' "${TABLE[$i]}"
      i=$((i + 1))
    done
  } >"$OFFLINE.new"
  mv "$OFFLINE.new" "$OFFLINE"
}

# ---- report: offline.md plus live.md (verbatim) when it exists
assemble_report() {
  local tmp="$REPORT.new" n=0 used="n/a" allowed="n/a" cost verdict reason fails superseded has_fail live_ok
  if [ -f "$CALLS" ]; then n="$(wc -l <"$CALLS" | tr -d ' ')"; fi
  if [ -f "$TD/execution/live-budget.json" ]; then
    used="$(jq -r '.attempts_used' "$TD/execution/live-budget.json" 2>/dev/null || echo n/a)"
    allowed="$(jq -r '.attempts_allowed' "$TD/execution/live-budget.json" 2>/dev/null || echo n/a)"
  fi
  cost="0"
  if [ -f "$LIVE" ]; then
    cost="$(grep -o 'cost_usd=[0-9][0-9.]*' "$LIVE" | sed 's/cost_usd=//' | awk '{s += $1} END {printf "%.4f", s + 0}')"
  fi
  {
    echo "# Shadow run report"
    echo
    echo "Offline results (offline.md):"
    echo
    grep -E '^(PASS|FAIL|DEFERRED) ' "$OFFLINE" || true
    echo
    if [ -f "$LIVE" ]; then
      echo "Live results (live.md, verbatim):"
      echo
      cat "$LIVE"
    else
      echo "Live results: not run (live.md absent):"
      echo
      echo "DEFERRED (owner-consent): $LIVE_CMD # V9"
      echo "DEFERRED (owner-consent): $LIVE_CMD # V11-live"
      echo "DEFERRED (owner-consent): $LIVE_CMD # driver-run-light"
    fi
    echo
    echo "Cost spent: $cost USD (usd40 cap: ${USD40:-none})"
    echo "Calls used: $n of the p40 cap ${P40:-none} (calls.txt lines); attempts_used $used of attempts_allowed $allowed"
    echo
    echo "Driver availability (stub-backed, not the real host):"
    echo
    grep -E '^\|' "$OFFLINE" || true
    echo
  } >"$tmp"
  # a resume that closes the task supersedes the interrupted driver line of the earlier run
  superseded=0
  if [ -f "$LIVE" ] && grep -q '^PASS driver-run-light-resume-build' "$LIVE" && grep -q '^PASS driver-run-light-resume-release' "$LIVE"; then superseded=1; fi
  if [ "$superseded" = 1 ]; then
    fails="$(grep '^FAIL ' "$tmp" | grep -v '^FAIL driver-run-light:' | cut -d: -f1 | tr '\n' ',' || true)"
  else
    fails="$(grep '^FAIL ' "$tmp" | cut -d: -f1 | tr '\n' ',' || true)"
  fi
  has_fail=0
  if [ -n "$fails" ]; then has_fail=1; fi
  live_ok=0
  if [ -f "$LIVE" ] && grep -q '^PASS V9' "$LIVE" && grep -q '^PASS V11-live' "$LIVE" && { grep -q '^PASS driver-run-light:' "$LIVE" || [ "$superseded" = 1 ]; }; then live_ok=1; fi
  if [ "$has_fail" = 1 ]; then
    verdict=no
    reason="failing line(s): ${fails%,}"
  elif [ "$live_ok" = 1 ]; then
    verdict=yes
    reason="every offline line and every live line is PASS"
    if [ "$superseded" = 1 ]; then reason="$reason; the interrupted driver-run-light line of the earlier run is superseded by the PASS resume lines (build, release)"; fi
  else
    verdict="owner decision"
    reason="the live lines are not all PASS or are deferred"
  fi
  echo "Verdict reason: $reason" >>"$tmp"
  echo "READY FOR CUTOVER: $verdict" >>"$tmp"
  mv "$tmp" "$REPORT"
}

# ---- live section ----------------------------------------------------------------------------------------

LK=""
LP=""
LH=""
LIVE_STOP=0
live_line() { # one result line, appended at once so a paid result is never lost
  printf '%s\n' "$*" >>"$LIVE"
  echo "$*"
}
live_defer() { # <id> <class> <why>
  live_line "DEFERRED ($2): $LIVE_CMD # $1"
  live_line "NOTE $1: $3"
}

# stream helpers over a stream-json file
s_init() { jq -cnR 'first(inputs | fromjson? | select(type == "object" and .type == "system" and .subtype == "init"))' "$1" 2>/dev/null || true; }
s_result() { jq -cnR '[inputs | fromjson? | select(type == "object" and .type == "result")] | last // empty' "$1" 2>/dev/null || true; }
s_tool_uses() { jq -nR '[inputs | fromjson? | select(type == "object" and .type == "assistant") | (.message.content // [])[]? | select(.type == "tool_use")] | length' "$1" 2>/dev/null || echo 0; }
s_cost() { jq -nR '[inputs | fromjson? | select(type == "object" and .type == "result") | .total_cost_usd // 0] | (last // 0)' "$1" 2>/dev/null || echo 0; }

BUDGET_MSG=""
# metered_claude <id> <prompt> <max-usd>: budget-take first (it increments before the call and refuses over
# the cap), then one claude call in the scratch project. Returns 3 on a budget refusal (no call made).
metered_claude() {
  local id="$1" prompt="$2" cap="$3" out="$LK/streams/$1.jsonl" rc=0
  BUDGET_MSG=""
  if ! BUDGET_MSG="$("$P/bin/harness-verify" budget-take "$TD" --key p40 --file "$CALLS" 2>&1)"; then
    return 3
  fi
  mkdir -p "$LK/streams"
  # h_timeout is a shell function: the environment is exported inside the subshell, not through env.
  # The caller's ambient WORKTREE and TASK_DIR are unset there so the nested session never sees them.
  (cd "$LP" && unset WORKTREE TASK_DIR && export HARNESS_HOME="$LH" HARNESS_DRIVER_DIRS="$LK/empty-drivers" HARNESS_NOTIFY_OS=linux \
    && h_timeout 600 claude --plugin-dir "$P" -p "$prompt" --model haiku --max-budget-usd "$cap" --output-format stream-json --verbose --include-hook-events) >"$out" 2>"$out.err" </dev/null || rc=$?
  return 0
}

is_login_failure() { # stream-file
  local txt
  txt="$(jq -rnR 'last(inputs | fromjson? | select(type == "object" and .type == "result") | (.result // ""))' "$1" 2>/dev/null || true)
$(cat "$1.err" 2>/dev/null || true)"
  printf '%s' "$txt" | grep -qiE 'not logged in|please run /login|invalid api key|authentication_error|oauth token|Invalid bearer|credit balance'
}

live_v9() {
  local out="$LK/streams/V9.jsonl" ev errs res rc=0 cost
  metered_claude V9 "/harness:doctor --json" 0.30 || rc=$?
  if [ "$rc" = 3 ]; then
    live_defer V9 owner-consent "budget-take refused, no call made: $BUDGET_MSG"
    LIVE_STOP=1
    return 0
  fi
  if is_login_failure "$out"; then
    live_defer V9 "login:claude" "the first live call reports a missing or expired login; every live line is deferred"
    LIVE_STOP=1
    return 0
  fi
  ev="$(s_init "$out")"
  res="$(s_result "$out")"
  cost="$(s_cost "$out")"
  if [ -z "$ev" ]; then
    live_line "FAIL V9: unverified, the stream has no system/init event (claude exit see $out.err: $(head -c 160 "$out.err" 2>/dev/null | tr '\n' ' ')) cost_usd=$cost"
    return 0
  fi
  errs="$(printf '%s' "$ev" | jq -c '(.plugin_errors // []) | select(length > 0)' 2>/dev/null | head -c 300 || true)"
  if ! printf '%s' "$ev" | jq -e '(.plugins // []) | map(if type == "object" then (.name // "") else tostring end) | any(. == "harness" or startswith("harness@"))' >/dev/null 2>&1; then
    live_line "FAIL V9: plugin harness is not listed in the system/init event (cost_usd=$cost)"
  elif [ -n "$errs" ]; then
    live_line "FAIL V9: plugin_errors is not empty: $errs cost_usd=$cost"
  else
    live_line "PASS V9: plugin harness loaded through --plugin-dir, plugin_errors empty, session $(printf '%s' "$ev" | jq -r '.session_id // "unknown"') cost_usd=$cost"
  fi
}

live_v11() {
  local out="$LK/streams/V11-live.jsonl" mode rc=0 uses res turns cost hint hooks
  mode="$(jq -r '.preflight_mode' "$P/ladder/ladder.json")"
  if [ "$mode" = driver-only ]; then
    live_line "PASS V11-live: n/a (driver-only)"
    return 0
  fi
  if [ -e "$LH/host-capabilities.json" ]; then
    live_line "FAIL V11-live: the scratch data directory unexpectedly holds a capability file; the abort check needs none"
    return 0
  fi
  metered_claude V11-live "/harness:build ABC-001-fixture-task" 0.30 || rc=$?
  if [ "$rc" = 3 ]; then
    live_defer V11-live owner-consent "budget-take refused, no call made: $BUDGET_MSG"
    LIVE_STOP=1
    return 0
  fi
  uses="$(s_tool_uses "$out")"
  res="$(s_result "$out")"
  turns="$(printf '%s' "$res" | jq -r '.num_turns // "unknown"' 2>/dev/null || echo unknown)"
  cost="$(s_cost "$out")"
  hint="$(jq -rnR '[inputs | fromjson? | select(type == "object" and .subtype != "init") | .. | strings | select(contains("/harness:setup"))] | length' "$out" 2>/dev/null || echo 0)"
  hooks="$(jq -rnR '[inputs | fromjson? | select(type == "object" and (.type == "system") and ((.subtype // "") | startswith("hook"))) | "\(.subtype):\(.hook_event // .hook_name // "?"):\(.exit_code // "-")"] | unique | join(" ")' "$out" 2>/dev/null || true)"
  if [ -z "$res" ]; then
    live_line "FAIL V11-live: unverified, the stream has no result event (stderr: $(head -c 160 "$out.err" 2>/dev/null | tr '\n' ' ')) cost_usd=$cost"
  elif [ "$uses" != 0 ]; then
    live_line "FAIL V11-live: the command was NOT aborted: $uses tool_use event(s) followed (num_turns $turns) cost_usd=$cost"
  elif [ "$hint" = 0 ]; then
    live_line "FAIL V11-live: no tool_use event followed (num_turns $turns) but no message names /harness:setup cost_usd=$cost"
  else
    live_line "PASS V11-live: /harness:build aborted without a capability file: no tool_use event, num_turns $turns, the preflight error names /harness:setup ($hint place(s)) cost_usd=$cost"
  fi
  live_line "NOTE V11-live: hook events seen: ${hooks:-none}"
  live_line "NOTE V11-live: only /harness:build was run live (one metered call); /harness:task and /harness:release abort through the same preflight and hook, proven offline by V11-hook-offline"
  if grep -q 'command_name' "$out" 2>/dev/null; then
    live_line "NOTE UserPromptExpansion-payload: $(grep -m 1 'command_name' "$out" | head -c 700)"
  else
    live_line "NOTE UserPromptExpansion-payload: not observable, the stream carries hook events but not the hook's stdin"
  fi
}

# shellcheck disable=SC2016 # the shim body is literal text
LIVE_SHIM_BODY='#!/usr/bin/env bash
set -euo pipefail
# claude wrapper of the shadow run: adds a dollar cap to every print-mode call, changes nothing else.
real="${SHIM_REAL_CLAUDE:?}"
if [ "${1:-}" != "-p" ]; then exec "$real" "$@"; fi
spent=0
if [ -f "${SHIM_USAGE_FILE:-}" ]; then
  spent="$(awk -F"\t" '"'"'NR > 1 && $5 ~ /^[0-9.]+$/ {s += $5} END {printf "%.6f", s + 0}'"'"' "$SHIM_USAGE_FILE")"
fi
left="$(awk -v t="${SHIM_TOTAL_USD:?}" -v s="$spent" '"'"'BEGIN {printf "%.4f", t - s}'"'"')"
if awk -v l="$left" '"'"'BEGIN {exit !(l < 0.05)}'"'"'; then
  echo "shadow-run claude wrapper: the dollar cap is spent ($spent of $SHIM_TOTAL_USD)" >&2
  exit 1
fi
exec "$real" "$@" --max-budget-usd "$left"
'

live_driver() {
  local id=ABC-001-fixture-task d rc=0 spent_direct remaining shim real out ud status exec_status closed stages_ok sid cost usd_file lines
  d="$LP/.tasks/$id"
  ud="$d/execution/unattended"
  spent_direct="$(grep -o 'cost_usd=[0-9][0-9.]*' "$LIVE" | sed 's/cost_usd=//' | awk '{s += $1} END {printf "%.4f", s + 0}')"
  remaining="$(awk -v t="$USD40" -v s="$spent_direct" 'BEGIN {printf "%.2f", t - s}')"
  if awk -v r="$remaining" 'BEGIN {exit !(r < 0.2)}'; then
    live_defer driver-run-light owner-consent "only $remaining USD of the usd40 cap is left after the two direct calls; the driver run is not started"
    return 0
  fi
  shim="$LK/shim"
  mkdir -p "$shim"
  printf '%s' "$LIVE_SHIM_BODY" >"$shim/claude"
  chmod +x "$shim/claude"
  real="$(command -v claude)"
  # scratch task: allocated and isolated by the real preflight, brief written as task.md
  rn env HARNESS_HOME="$LH" HARNESS_DRIVER_DIRS="$LK/empty-drivers" PATH="$shim:$PATH" bash "$P/bin/harness-doctor" write --plugin-root "$P" --project-root "$LP"
  if [ "$RC" != 0 ]; then
    live_line "FAIL driver-run-light: unverified, harness-doctor write failed in the scratch data dir (exit $RC)"
    return 0
  fi
  rn env HARNESS_HOME="$LH" HARNESS_DRIVER_DIRS="$LK/empty-drivers" PATH="$shim:$PATH" bash "$P/bin/harness-preflight" --stage prepare --task "$id" --ensure-isolation --plugin-root "$P" --cwd "$LP"
  if [ "$RC" != 0 ]; then
    live_line "FAIL driver-run-light: unverified, scratch task preparation failed (exit $RC): $(printf '%s' "$OUT" | head -c 200 | tr '\n' ' ')"
    return 0
  fi
  printf '# %s\n\nadd a hello script\n' "$id" >"$d/task.md"
  out="$LK/streams/driver.out"
  mkdir -p "$LK/streams"
  # the driver and every claude it starts run without the caller's ambient WORKTREE and TASK_DIR
  (cd "$LP" && env -u WORKTREE -u TASK_DIR HARNESS_HOME="$LH" HARNESS_DRIVER_DIRS="$LK/empty-drivers" HARNESS_NOTIFY_OS=linux HARNESS_RUN_STAGE_TIMEOUT_S=1800 \
    PATH="$shim:$PATH" SHIM_REAL_CLAUDE="$real" SHIM_USAGE_FILE="$LP/.harness/usage.tsv" SHIM_TOTAL_USD="$remaining" \
    bash "$P/bin/harness-run" --task "$id" --stages task,build,release --max-usd "$remaining" --model sonnet --plugin-dir "$P" \
    --budget-task-dir "$TD" --budget-key p40 --budget-file "$CALLS") >"$out" 2>&1 </dev/null || rc=$?
  usd_file="$LP/.harness/usage.tsv"
  cost="0"
  if [ -f "$usd_file" ]; then cost="$(awk -F'\t' 'NR > 1 && $5 ~ /^[0-9.]+$/ {s += $5} END {printf "%.4f", s + 0}' "$usd_file")"; fi
  sid="$(jq -r '.session_id // "unknown"' "$ud/session.json" 2>/dev/null || echo unknown)"
  status="$(bash "$P/bin/harness-state" get "$d" status 2>/dev/null || echo unknown)"
  exec_status="$(bash "$P/bin/harness-state" get "$d" phases.execution.status 2>/dev/null || echo unknown)"
  closed="$(bash "$P/bin/harness-state" get "$d" steps.release.close 2>/dev/null | jq -r '.status // "absent"' 2>/dev/null || echo absent)"
  lines="$(grep -E 'stage (task|build|release) ended' "$ud/driver.log" 2>/dev/null | sed 's/^[^ ]* //' | tr '\n' ';' || true)"
  stages_ok=0
  if [ "$(grep -cE 'stage (task|build|release) ended: .*class ok' "$ud/driver.log" 2>/dev/null || echo 0)" = 3 ]; then stages_ok=1; fi
  if [ "$rc" = 0 ] && [ "$status" = "done" ] && [ "$exec_status" = "done" ] && [ "$closed" = "done" ] && [ "$stages_ok" = 1 ]; then
    live_line "PASS driver-run-light: harness-run --stages task,build,release exit 0; task reached planned, build left execution done with status executing, release closed the task (status done, release.close done); driver log: ${lines}; last session $sid; cost_usd=$cost"
  else
    live_line "FAIL driver-run-light: harness-run exit $rc, status $status, phases.execution $exec_status, release.close $closed; driver log: ${lines:-none}; STATUS: $(head -c 300 "$ud/STATUS.md" 2>/dev/null | tr '\n' ' '); last session $sid; cost_usd=$cost"
  fi
  live_line "NOTE driver-run-light: the stage states between stages are read from the driver log (a stage ends ok only when its stage_done check held: planned after task, execution done after build, status done after release); scratch project $LP"
}

live_section() {
  local blockers
  # the offline section of THIS run must have passed; ladder-check-strict is advisory (it needs edits in other parts' docs)
  blockers="$(printf '%s\n' ${LINES[@]+"${LINES[@]}"} | grep '^FAIL ' | grep -vc '^FAIL ladder-check-strict')"
  if [ "$blockers" != 0 ]; then
    for id in V9 V11-live driver-run-light; do
      echo "DEFERRED (owner-consent): $LIVE_CMD # $id"
    done
    echo "shadow-run: the offline section has $blockers failing check(s); the live section is refused" >&2
    return 1
  fi
  if ! h_have claude; then
    for id in V9 V11-live driver-run-light; do
      live_line "DEFERRED (tool-absent:claude): $LIVE_CMD # $id"
    done
    return 0
  fi
  LK="$(mktemp -d "$SH/live.XXXXXX")"
  LK="$(cd "$LK" && pwd -P)"
  LP="$LK/project"
  LH="$LK/harness-home"
  mkdir -p "$LP" "$LH" "$LK/empty-drivers" "$LK/streams"
  git -C "$LP" init -q
  git -C "$LP" -c user.name=shadow -c user.email=shadow@example.invalid commit -q --allow-empty -m init
  : >"$LIVE"
  live_v9
  if [ "$LIVE_STOP" = 0 ]; then live_v11; fi
  if [ "$LIVE_STOP" = 0 ]; then live_driver; fi
  if [ "$LIVE_STOP" = 1 ]; then
    for id in V9 V11-live driver-run-light; do
      grep -q "# $id\$" "$LIVE" || live_line "DEFERRED (owner-consent): $LIVE_CMD # $id"
    done
  fi
  return 0
}

# ---- resume of the driver run (--live-resume) -------------------------------------------------------------

# shellcheck disable=SC2329 # kept as the one-file count; its former callers use s_denials_stage
s_denials() { jq -nR '[inputs | fromjson? | select(type == "object" and .type == "result") | ((.permission_denials // []) | length)] | (last // 0)' "$1" 2>/dev/null || echo 0; }

# s_denials_stage BASE: the number of distinct permission denials (by tool_use_id) over the result events of every
# launch of a stage, plain or sealed (.zst), read through rc_stage_collect. Prints 0 when the stage has no launch
# file and "unreadable" when a launch cannot be read; always returns 0. rc_stage_collect names the failing launch
# on stderr itself.
s_denials_stage() {
  local base="$1" files tmp rc=0
  files="$(rc_launch_files "$base" 2>/dev/null || true)"
  if [ -z "$files" ]; then
    echo 0
    return 0
  fi
  if ! tmp="$(mktemp "${TMPDIR:-/tmp}/rc-stage.XXXXXX")"; then
    echo unreadable
    return 0
  fi
  rc_stage_collect "$base" "$tmp" || rc=$?
  if [ "$rc" != 0 ]; then
    rm -f -- "$tmp"
    echo unreadable
    return 0
  fi
  jq -nR '[inputs | fromjson? | select(type == "object" and .type == "result") | ((.permission_denials // []) | if type == "array" then .[] else empty end)] | unique_by(.tool_use_id // tojson) | length' "$tmp" 2>/dev/null || echo 0
  rm -f -- "$tmp"
  return 0
}

resume_section() {
  local id=ABC-001-fixture-task blockers d ud n=0 used allowed shim real out rc=0 prior prior_n log_n total remaining
  local new_log newtsv b_ok r_ok b_log r_log b_exec b_steps r_status r_close b_cost r_cost b_den r_den sid
  blockers="$(printf '%s\n' ${LINES[@]+"${LINES[@]}"} | grep '^FAIL ' | grep -vc '^FAIL ladder-check-strict')"
  if [ "$blockers" != 0 ]; then
    echo "shadow-run: the offline section has $blockers failing check(s); the resume is refused" >&2
    return 1
  fi
  if ! h_have claude; then
    echo "DEFERRED (tool-absent:claude): $RESUME_CMD # driver-run-light-resume"
    return 1
  fi
  LP="$RLP"
  LK="${LP%/*}"
  LH="$LK/harness-home"
  mkdir -p "$LH" "$LK/empty-drivers" "$LK/streams"
  d="$LP/.tasks/$id"
  ud="$d/execution/unattended"
  # the marker comes first: from here on the resume counts as used, whatever happens next
  live_line "LIVE-RESUME-USED: $(date -u +%Y-%m-%dT%H:%M:%SZ) harness-run --stages build,release resumes the driver-run-light stages build and release in the preserved scratch project"
  if [ -f "$CALLS" ]; then n="$(wc -l <"$CALLS" | tr -d ' ')"; fi
  used="$(jq -r '.attempts_used // 0' "$TD/execution/live-budget.json" 2>/dev/null || echo 0)"
  allowed="$(jq -r '.attempts_allowed // 0' "$TD/execution/live-budget.json" 2>/dev/null || echo 0)"
  if [ "$((P40 - n))" -lt 1 ] || [ "$((allowed - used))" -lt 1 ]; then
    live_line "DEFERRED (owner-consent): $RESUME_CMD # driver-run-light-resume-build"
    live_line "DEFERRED (owner-consent): $RESUME_CMD # driver-run-light-resume-release"
    live_line "NOTE driver-run-light-resume: the live budget is exhausted (calls.txt $n of p40=$P40, attempts_used $used of $allowed); no call was made"
    return 1
  fi
  shim="$LK/shim"
  mkdir -p "$shim"
  printf '%s' "$LIVE_SHIM_BODY" >"$shim/claude"
  chmod +x "$shim/claude"
  real="$(command -v claude)"
  rn env -u WORKTREE -u TASK_DIR HARNESS_HOME="$LH" HARNESS_DRIVER_DIRS="$LK/empty-drivers" PATH="$shim:$PATH" bash "$P/bin/harness-doctor" write --plugin-root "$P" --project-root "$LP"
  if [ "$RC" != 0 ]; then
    live_line "FAIL driver-run-light-resume-build: unverified, harness-doctor write failed in the scratch data dir (exit $RC)"
    live_line "FAIL driver-run-light-resume-release: not started, the build stage was not launched"
    return 1
  fi
  prior="0"
  prior_n=0
  if [ -f "$LP/.harness/usage.tsv" ]; then
    prior="$(awk -F'\t' 'NR > 1 && $5 ~ /^[0-9.]+$/ {s += $5} END {printf "%.6f", s + 0}' "$LP/.harness/usage.tsv")"
    prior_n="$(wc -l <"$LP/.harness/usage.tsv" | tr -d ' ')"
  fi
  log_n=0
  if [ -f "$ud/driver.log" ]; then log_n="$(wc -l <"$ud/driver.log" | tr -d ' ')"; fi
  # the wrapper tracks the dollars of the whole usage file: the cap of this resume is added to what was spent before
  total="$(awk -v p="$prior" -v u="$USD40" 'BEGIN {printf "%.4f", p + u}')"
  remaining="$USD40"
  out="$LK/streams/driver-resume.out"
  mkdir -p "$LK/streams"
  (cd "$LP" && env -u WORKTREE -u TASK_DIR HARNESS_HOME="$LH" HARNESS_DRIVER_DIRS="$LK/empty-drivers" HARNESS_NOTIFY_OS=linux HARNESS_RUN_STAGE_TIMEOUT_S=1800 \
    PATH="$shim:$PATH" SHIM_REAL_CLAUDE="$real" SHIM_USAGE_FILE="$LP/.harness/usage.tsv" SHIM_TOTAL_USD="$total" \
    bash "$P/bin/harness-run" --task "$id" --stages build,release --max-usd "$remaining" --model sonnet --plugin-dir "$P" \
    --budget-task-dir "$TD" --budget-key p40 --budget-file "$CALLS") >"$out" 2>&1 </dev/null || rc=$?
  new_log="$(tail -n +"$((log_n + 1))" "$ud/driver.log" 2>/dev/null || true)"
  newtsv="$(tail -n +"$((prior_n + 1))" "$LP/.harness/usage.tsv" 2>/dev/null || true)"
  b_log="$(printf '%s\n' "$new_log" | grep -E 'stage build ended' | sed 's/^[^ ]* //' | tr '\n' ';' || true)"
  r_log="$(printf '%s\n' "$new_log" | grep -E 'stage release ended' | sed 's/^[^ ]* //' | tr '\n' ';' || true)"
  b_cost="$(printf '%s\n' "$newtsv" | awk -F'\t' '$3 == "build" && $5 ~ /^[0-9.]+$/ {s += $5} END {printf "%.4f", s + 0}')"
  r_cost="$(printf '%s\n' "$newtsv" | awk -F'\t' '$3 == "release" && $5 ~ /^[0-9.]+$/ {s += $5} END {printf "%.4f", s + 0}')"
  b_den="$(s_denials_stage "$ud/build")"
  r_den="$(s_denials_stage "$ud/release")"
  b_exec="$(jq -r '.phases.execution.status // "unknown"' "$d/state.json" 2>/dev/null || echo unknown)"
  b_steps="$(jq -r '[(.steps // {}) | to_entries[] | select(.key | startswith("build.")) | "\(.key)=\(.value.status)"] | join(",")' "$d/state.json" 2>/dev/null || echo unknown)"
  r_status="$(jq -r '.status // "unknown"' "$d/state.json" 2>/dev/null || echo unknown)"
  r_close="$(jq -r '.steps["release.close"].status // "absent"' "$d/state.json" 2>/dev/null || echo absent)"
  sid="$(jq -r '.session_id // "unknown"' "$ud/session.json" 2>/dev/null || echo unknown)"
  b_ok=0
  if printf '%s' "$b_log" | grep -q 'class ok' && [ "$b_exec" = "done" ] && [ "$(jq -r '.steps["build.executors"].status // "absent"' "$d/state.json" 2>/dev/null || echo absent)" = "done" ]; then b_ok=1; fi
  r_ok=0
  if printf '%s' "$r_log" | grep -q 'class ok' && [ "$r_status" = "done" ] && [ "$r_close" = "done" ]; then r_ok=1; fi
  if [ "$b_ok" = 1 ]; then
    live_line "PASS driver-run-light-resume-build: the resume of the build stage ended class ok with phases.execution done and build.executors recorded; steps: ${b_steps:-none}; driver log: ${b_log}; permission denials in the stage result: $b_den; cost_usd=$b_cost"
  else
    live_line "FAIL driver-run-light-resume-build: the resume of the build stage did not end ok (harness-run exit $rc); phases.execution $b_exec; steps: ${b_steps:-none}; driver log: ${b_log:-none}; STATUS: $(head -c 300 "$ud/STATUS.md" 2>/dev/null | tr '\n' ' '); permission denials in the stage result: $b_den; cost_usd=$b_cost"
  fi
  if [ "$r_ok" = 1 ]; then
    live_line "PASS driver-run-light-resume-release: the resume of the release stage ended class ok and closed the task (top-level status done, release.close done); driver log: ${r_log}; permission denials in the stage result: $r_den; cost_usd=$r_cost"
  elif [ -z "$r_log" ]; then
    live_line "FAIL driver-run-light-resume-release: the release stage was not launched (build ended without class ok); top-level status $r_status, release.close $r_close"
  else
    live_line "FAIL driver-run-light-resume-release: the release stage did not close the task (harness-run exit $rc); top-level status $r_status, release.close $r_close; driver log: ${r_log}; permission denials in the stage result: $r_den; cost_usd=$r_cost"
  fi
  live_line "NOTE driver-run-light-resume: harness-run --task $id --stages build,release exit $rc; last session $sid; the stage states between stages are read from the driver log; scratch project $LP"
  if [ "$b_ok" = 1 ] && [ "$r_ok" = 1 ]; then return 0; fi
  return 1
}

# ---- main
offline_section
RUN_RC=0
if [ "$LIVE_FLAG" = 1 ]; then
  live_section || RUN_RC=$?
elif [ "$LIVE_FLAG" = 2 ]; then
  resume_section || RUN_RC=$?
fi
assemble_report
echo "report: $REPORT ($(grep -c '' "$REPORT") lines); $(grep 'READY FOR CUTOVER' "$REPORT")"
exit "$RUN_RC"
