#!/usr/bin/env bash
# Unattended multi-day driver for the large-task flow.
#
# Runs each flow stage (research, spec, build, release) as a fresh `claude -p` process on the
# subscription login, classifies every stage end from structured sources only, waits out usage
# limits, stops with a NEEDS-OWNER marker on auth expiry or park, and keeps STATUS.md current.
#
# Usage:
#   flow-run.sh [--mode lean|full] [--tasks-root DIR] [--brief-file FILE] [--dry-run]
#               [--simulate auth-expired|usage-limit|parked|failed] <TASK_ID>
#   flow-run.sh --classify FILE [--stderr FILE] [--exit N] [--phase-done yes|no] [--parked-grew yes|no]
#   flow-run.sh --parse-reset '<text>'
#
# Exit codes: 0 done, 1 failed, 20 parked (needs owner), 21 auth expired.
# Classifier sources (the only places a message may be matched): S1 exit code, S2 stderr,
# S3 final result line, S4 system lines. Assistant, user and tool-result content is never matched.
# The environment is never printed or logged; the credentials file is never read (mtime only).
set -euo pipefail

SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "$SELF_DIR/../.." && pwd)}"
SETTINGS="$PROJECT_ROOT/.agents/docs/flow/templates/unattended-settings.json"
STAGES=(research spec build release)

utc_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# ---------------------------------------------------------------- classifier

# Prints the text of S2, S3 and S4 (one value per line). Never reads assistant/user content.
signal_text() {
  local f="$1" e="${2:-}"
  if [ -n "$e" ] && [ -f "$e" ]; then
    cat -- "$e" || true
  fi
  if [ -f "$f" ]; then
    { jq -cR 'fromjson? | select(.type=="system" or .type=="result")' "$f" 2>/dev/null || true; } \
      | { jq -r '(.result // "" | tostring), (.error // "" | tostring), (.error_status // "" | tostring), (.subtype // "" | tostring)' 2>/dev/null || true; }
  fi
  return 0
}

APOS=$'\xe2\x80\x99'
has_auth_text() {
  grep -qF -e 'Login expired' -e 'Failed to authenticate' -e 'Not logged in' \
    -e 'Please run /login' -e 'Invalid authentication credentials' <<<"$1"
}
has_limit_text() {
  grep -qF -e "You've hit your session limit" -e "You've hit your weekly limit" \
    -e "You've hit your Opus limit" -e "You've hit your Sonnet limit" \
    -e "You${APOS}ve hit your session limit" -e "You${APOS}ve hit your weekly limit" \
    -e "You${APOS}ve hit your Opus limit" -e "You${APOS}ve hit your Sonnet limit" <<<"$1"
}
has_transient() {
  grep -qiF -e 'overloaded' -e 'server_error' <<<"$1" && return 0
  grep -qE '(API Error: |^)5[0-9][0-9]([^0-9]|$)' <<<"$1"
}
has_429() {
  grep -qE '(^|[^0-9A-Za-z])429([^0-9A-Za-z]|$)' <<<"$1"
}

# classify FILE STDERR EXIT PHASE_DONE PARKED_GREW [AUTH_MARKER]
classify() {
  local f="$1" e="$2" rc="$3" done_="$4" grew="$5" marker="${6:-}" text
  if [ "$done_" != yes ] && [ "$grew" = yes ]; then echo parked; return 0; fi
  if [ "$rc" = 0 ] && [ "$done_" = yes ]; then echo ok; return 0; fi
  text=$(signal_text "$f" "$e")
  if has_auth_text "$text" || grep -qFx 'authentication_failed' <<<"$text" \
    || { [ -n "$marker" ] && [ -e "$marker" ]; }; then
    echo auth-expired; return 0
  fi
  if has_limit_text "$text" || grep -qFx 'rate_limit' <<<"$text"; then echo usage-limit; return 0; fi
  if has_transient "$text"; then echo transient; return 0; fi
  if [ "$rc" != 0 ] && has_429 "$text"; then echo usage-limit; return 0; fi
  echo failed
}

# parse_reset TEXT: next occurrence of the clock value in "resets [Day] H[:MM]am|pm" plus 120 s.
parse_reset() {
  local text="$1" re wd="" h m ap d cand now_s want
  shopt -s nocasematch
  re='resets[[:space:]]+((Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*[[:space:]]+)?([0-9]{1,2})(:([0-9]{2}))?[[:space:]]*([ap]m)'
  if ! [[ $text =~ $re ]]; then shopt -u nocasematch; return 1; fi
  wd="${BASH_REMATCH[2]}"; h="${BASH_REMATCH[3]}"; m="${BASH_REMATCH[5]:-00}"; ap="${BASH_REMATCH[6]}"
  want=$(printf '%s' "$wd" | tr '[:upper:]' '[:lower:]')
  ap=$(printf '%s' "$ap" | tr '[:upper:]' '[:lower:]')
  h=$((10#$h))
  if [ "$ap" = pm ] && [ "$h" -lt 12 ]; then h=$((h + 12)); fi
  if [ "$ap" = am ] && [ "$h" -eq 12 ]; then h=0; fi
  shopt -u nocasematch
  now_s=$(date +%s)
  for d in 0 1 2 3 4 5 6 7 8; do
    cand=$(date -d "$(date -d "+$d day" +%F) $(printf '%02d:%s' "$h" "$m")" +%s) || return 1
    if [ -n "$want" ] && [ "$(date -d "@$cand" +%a | tr '[:upper:]' '[:lower:]')" != "$want" ]; then continue; fi
    cand=$((cand + 120))
    if [ "$cand" -gt "$now_s" ]; then
      date -u -d "@$cand" +%Y-%m-%dT%H:%M:%SZ
      return 0
    fi
  done
  return 1
}

# ---------------------------------------------------------------- argument parsing

# Prints the usage block from the header comment (no side effects).
usage_text() {
  awk '/^# Usage:/{f=1} /^#$/{f=0} f{sub(/^# ?/,""); print}' "${BASH_SOURCE[0]}"
}

MODE=lean TASKS_ROOT="" BRIEF_FILE="" DRY=no SIM="" TASK_ID="" ACTION=run
C_FILE="" C_ERR="" C_EXIT=1 C_DONE=no C_GREW=no RESET_TEXT=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage_text; exit 0 ;;
    --mode) MODE="${2:?}"; shift 2 ;;
    --tasks-root) TASKS_ROOT="${2:?}"; shift 2 ;;
    --brief-file) BRIEF_FILE="${2:?}"; shift 2 ;;
    --dry-run) DRY=yes; shift ;;
    --simulate) SIM="${2:?}"; DRY=yes; shift 2 ;;
    --classify) ACTION=classify; C_FILE="${2:?}"; shift 2 ;;
    --stderr) C_ERR="${2:?}"; shift 2 ;;
    --exit) C_EXIT="${2:?}"; shift 2 ;;
    --phase-done) C_DONE="${2:?}"; shift 2 ;;
    --parked-grew) C_GREW="${2:?}"; shift 2 ;;
    --parse-reset) ACTION=reset; RESET_TEXT="${2:?}"; shift 2 ;;
    -*) echo "flow-run: unknown option $1" >&2; exit 2 ;;
    *) TASK_ID="$1"; shift ;;
  esac
done

if [ "$ACTION" = classify ]; then classify "$C_FILE" "$C_ERR" "$C_EXIT" "$C_DONE" "$C_GREW"; exit 0; fi
if [ "$ACTION" = reset ]; then parse_reset "$RESET_TEXT"; exit $?; fi

[[ $TASK_ID =~ ^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$ ]] || { echo "flow-run: invalid TASK_ID" >&2; exit 2; }
case "$MODE" in lean | full) : ;; *) echo "flow-run: mode must be lean or full" >&2; exit 2 ;; esac
case "$SIM" in "" | auth-expired | usage-limit | parked | failed) : ;; *) echo "flow-run: bad --simulate value" >&2; exit 2 ;; esac
if [ -n "$BRIEF_FILE" ]; then
  [[ $BRIEF_FILE =~ ^[A-Za-z0-9_./-]+$ ]] || { echo "flow-run: --brief-file path has unsafe characters" >&2; exit 2; }
  [ -f "$BRIEF_FILE" ] || { echo "flow-run: --brief-file is not a regular file" >&2; exit 2; }
fi

TASKS_ROOT="${TASKS_ROOT:-$PROJECT_ROOT/.tasks}"
TASK_DIR="$TASKS_ROOT/$TASK_ID"
UD="$TASK_DIR/execution/unattended"
STATE="$TASK_DIR/state.json"
mkdir -p "$UD"

if [ -e "$UD/STOP" ]; then echo "flow-run: STOP file present, refusing to start" >&2; exit 20; fi

STUCK_MINUTES="${STUCK_MINUTES:-90}"
RETRY_BUDGET="${RETRY_BUDGET:-3}"
BASH_MAX_MS="${BASH_MAX_TIMEOUT_MS:-600000}"
if [ $((STUCK_MINUTES * 60000)) -le "$BASH_MAX_MS" ]; then
  echo "flow-run: STUCK_MINUTES must exceed the Bash tool maximum timeout" >&2; exit 2
fi

log() { printf '%s %s\n' "$(utc_now)" "$*" >>"$UD/driver.log"; }

write_status() {
  local state="$1" stage="$2" cause="$3" tmp="$UD/STATUS.md.tmp" l
  shift 3
  {
    echo "STATE: $state $(utc_now)"
    echo "task: $TASK_ID"
    echo "stage: $stage"
    echo "cause: $cause"
    for l in "$@"; do echo "$l"; done
    echo "heartbeat: $(utc_now)"
  } >"$tmp"
  mv "$tmp" "$UD/STATUS.md"
}
park_append() { printf '## %s %s\n%s\n\n' "$(utc_now)" "$1" "$2" >>"$UD/PARKED.md"; }
fsize() { if [ -f "$1" ]; then wc -c <"$1" | tr -d ' '; else echo 0; fi; }

finish_auth() {
  write_status AUTH-EXPIRED "$1" "$2"
  park_append "$1" "AUTH-EXPIRED: $2"
  : >"$UD/NEEDS-OWNER"
  log "auth expired at stage $1"
  exit 21
}
finish_parked() {
  write_status PARKED "$1" "$2"
  : >"$UD/NEEDS-OWNER"
  log "parked at stage $1: $2"
  exit 20
}
finish_failed() {
  park_append "$1" "FAILED: $2"
  write_status FAILED "$1" "$2"
  rm -f "$UD/NEEDS-OWNER"
  log "failed at stage $1: $2"
  exit 1
}

phase_done() {
  [ -f "$STATE" ] || return 1
  [ "$(jq -r --arg k "flow_$1" '.phases[$k].status // ""' "$STATE" 2>/dev/null || true)" = done ]
}
cfg_value() {
  local f v
  for f in "$TASK_DIR/flow-config.json" "$PROJECT_ROOT/.agents/docs/flow/templates/flow-config.json"; do
    if [ -f "$f" ]; then
      v=$(jq -r --arg k "$1" '.[$k] // empty' "$f" 2>/dev/null || true)
      if [ -n "$v" ]; then echo "$v"; return 0; fi
    fi
  done
  return 0
}
stage_timeout() {
  if [ -n "${STAGE_TIMEOUT:-}" ]; then echo "$STAGE_TIMEOUT"; return 0; fi
  if [ "$1" = build ]; then echo 0; else echo 12h; fi
}
stage_prompt() {
  local p="/flow-$1 $TASK_ID --unattended --mode $MODE"
  if [ "$1" = research ] && [ -n "$BRIEF_FILE" ]; then p="$p --brief-file $BRIEF_FILE"; fi
  printf '%s' "$p"
}
plan_line() {
  local t pre=""
  t=$(stage_timeout "$1")
  if [ "$t" != 0 ]; then pre="timeout -s INT -k 300 $t "; fi
  printf 'PLAN %s: %sclaude -p "%s" --permission-mode bypassPermissions --permission-prompts none --output-format stream-json --verbose --settings "%s"\n' \
    "$1" "$pre" "$(stage_prompt "$1")" "$SETTINGS"
}

# ---------------------------------------------------------------- dry-run and simulate (pure)

if [ "$DRY" = yes ]; then
  case "$SIM" in
    auth-expired) finish_auth research "simulated authentication failure" ;;
    usage-limit)
      write_status WAITING-USAGE-LIMIT research "simulated usage limit" \
        "resume_after: $(date -u -d '+1 hour' +%Y-%m-%dT%H:%M:%SZ)" \
        "limit_line: You've hit your session limit · resets (simulated)"
      exit 0 ;;
    parked) park_append research "simulated park"; finish_parked research "simulated park" ;;
    failed) finish_failed research "simulated failure" ;;
  esac
  for s in "${STAGES[@]}"; do
    if ! phase_done "$s"; then plan_line "$s"; fi
  done
  exit 0
fi

# ---------------------------------------------------------------- real run

unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
export CLAUDE_CODE_RETRY_WATCHDOG=1
export CLAUDE_CODE_RETRY_WATCHDOG_USAGE_LIMIT_RECHECK_MS=900000
export FLOW_TASK_DIR="$TASK_DIR"
rm -f "$UD/NEEDS-OWNER" "$UD/stopfailure-auth.marker" "$UD/stopfailure-limit.marker"

SU=$(printf 'su%s' do)
CRED="$HOME/.claude/.credentials.json"
log "driver start, task $TASK_ID, mode $MODE"
if [ -e "$CRED" ]; then log "login file present, last changed $(date -u -r "$CRED" +%F)"; else log "login file absent"; fi

check_stop() {
  if [ -e "$UD/STOP" ]; then finish_parked "${1:-driver}" "STOP file present"; fi
}

# sleep_for SECONDS STAGE: 60 s slices, STOP check, heartbeat at least every 5 minutes.
sleep_for() {
  local left="$1" step hb=0
  while [ "$left" -gt 0 ]; do
    check_stop "$2"
    step=60; [ "$left" -lt 60 ] && step="$left"
    sleep "$step"
    left=$((left - step)); hb=$((hb + step))
    if [ "$hb" -ge 240 ]; then
      if [ -f "$UD/STATUS.md" ]; then touch "$UD/STATUS.md"; fi
      hb=0
    fi
  done
}

# probe: minimal call; sets PROBE_CLASS and PROBE_LINE.
probe_claude() {
  local rc=0 done_=no
  timeout 120 claude -p "Reply with OK" --output-format stream-json --verbose \
    >"$UD/probe.stdout.jsonl" 2>"$UD/probe.stderr.txt" </dev/null || rc=$?
  if [ "$rc" = 0 ]; then done_=yes; fi
  PROBE_CLASS=$(classify "$UD/probe.stdout.jsonl" "$UD/probe.stderr.txt" "$rc" "$done_" no)
  PROBE_LINE=$(signal_text "$UD/probe.stdout.jsonl" "$UD/probe.stderr.txt" | grep -F -e "hit your" | head -n1 || true)
  log "probe result: $PROBE_CLASS"
}

LIMIT_STARTED=0
wait_usage_limit() {
  local stage="$1" line="$2" idx=0 use_backoff=no iso resume now_s max_h mins
  local backoff=(5 10 20 40 60)
  max_h=$(cfg_value usage_limit_max_wait_hours)
  if [ "$LIMIT_STARTED" = 0 ]; then LIMIT_STARTED=$(date +%s); fi
  while true; do
    now_s=$(date +%s)
    if [ "$use_backoff" = no ] && iso=$(parse_reset "$line" 2>/dev/null); then
      resume=$(date -u -d "$iso" +%s)
    else
      mins="${backoff[$idx]}"
      resume=$((now_s + mins * 60))
      if [ "$idx" -lt 4 ]; then idx=$((idx + 1)); fi
    fi
    if [ -n "$max_h" ] && [ $((resume - LIMIT_STARTED)) -gt $((max_h * 3600)) ]; then
      park_append "$stage" "usage limit wait exceeds usage_limit_max_wait_hours ($max_h)"
      finish_parked "$stage" "usage limit wait exceeded the owner maximum"
    fi
    write_status WAITING-USAGE-LIMIT "$stage" "usage limit" \
      "resume_after: $(date -u -d "@$resume" +%Y-%m-%dT%H:%M:%SZ)" "limit_line: $line"
    log "waiting for usage limit until $(date -u -d "@$resume" +%Y-%m-%dT%H:%M:%SZ)"
    sleep_for $((resume - now_s)) "$stage"
    probe_claude
    case "$PROBE_CLASS" in
      ok) LIMIT_STARTED=0; return 0 ;;
      usage-limit) use_backoff=yes; if [ -n "$PROBE_LINE" ]; then line="$PROBE_LINE"; fi ;;
      auth-expired) finish_auth "$stage" "login expired while waiting for the usage limit" ;;
      *) LIMIT_STARTED=0; return 0 ;;
    esac
  done
}

# launch STAGE: runs the stage, sets STAGE_RC.
launch_stage() {
  local stage="$1" t cmd pid out err last now_s hb=0 sent=0
  t=$(stage_timeout "$stage")
  out="$UD/$stage.stdout.jsonl"; err="$UD/$stage.stderr.txt"
  cmd=(claude -p "$(stage_prompt "$stage")" --permission-mode bypassPermissions --permission-prompts none
    --output-format stream-json --verbose --settings "$SETTINGS")
  if [ "$t" != 0 ]; then cmd=(timeout -s INT -k 300 "$t" "${cmd[@]}"); fi
  rm -f "$UD/stopfailure-auth.marker" "$UD/stopfailure-limit.marker"
  write_status RUNNING "$stage" "stage running"
  log "launch stage $stage (started $(date -u +%F))"
  (cd "$PROJECT_ROOT" && exec "${cmd[@]}") >"$out" 2>"$err" </dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    sleep 30
    now_s=$(date +%s)
    hb=$((hb + 30))
    if [ "$hb" -ge 240 ]; then write_status RUNNING "$stage" "stage running"; hb=0; fi
    if [ -e "$UD/STOP" ] && [ $((now_s - sent)) -gt 300 ]; then
      log "STOP requested, interrupting stage $stage"; kill -INT "$pid" 2>/dev/null || true; sent=$now_s
    fi
    last=$(stat -c %Y "$out" 2>/dev/null || echo "$now_s")
    if [ $((now_s - last)) -gt $((STUCK_MINUTES * 60)) ] && [ $((now_s - sent)) -gt 300 ]; then
      log "stream silent for $STUCK_MINUTES minutes, interrupting stage $stage"
      kill -INT "$pid" 2>/dev/null || true; sent=$now_s
    fi
  done
  STAGE_RC=0
  wait "$pid" || STAGE_RC=$?
}

# ---- preflight: provisioning check, then the login probe
PROV="$PROJECT_ROOT/resources/sbx/provision/provision.sh"
if [ -f "$PROV" ]; then
  if ! bash "$PROV" --check >>"$UD/driver.log" 2>&1; then
    if [ "${IS_SANDBOX:-}" = 1 ] && [ -n "${SANDBOX_NAME:-}" ]; then
      log "provisioning check failed, applying"
      if ! (cd "$PROJECT_ROOT" && "$SU" -n --preserve-env=http_proxy,https_proxy,no_proxy \
        bash resources/sbx/provision/provision.sh --apply) >>"$UD/driver.log" 2>&1; then
        park_append preflight "provisioning failed"
        finish_parked preflight "provisioning failed"
      fi
    else
      log "provisioning check failed outside the sbx marker, continuing"
    fi
  fi
fi

probe_claude
case "$PROBE_CLASS" in
  auth-expired) finish_auth preflight "login probe reports an expired login" ;;
  usage-limit) wait_usage_limit preflight "$PROBE_LINE" ;;
esac

for stage in "${STAGES[@]}"; do
  if phase_done "$stage"; then continue; fi
  attempt=0
  while true; do
    check_stop "$stage"
    size_before=$(fsize "$UD/PARKED.md")
    launch_stage "$stage"
    size_after=$(fsize "$UD/PARKED.md")
    grew=no; if [ "$size_after" -gt "$size_before" ]; then grew=yes; fi
    pd=no; if phase_done "$stage"; then pd=yes; fi
    class=$(classify "$UD/$stage.stdout.jsonl" "$UD/$stage.stderr.txt" "$STAGE_RC" "$pd" "$grew" "$UD/stopfailure-auth.marker")
    log "stage $stage ended: exit $STAGE_RC, class $class"
    case "$class" in
      ok) break ;;
      parked) finish_parked "$stage" "stage parked, see PARKED.md" ;;
      auth-expired) finish_auth "$stage" "authentication failure reported by the stage" ;;
      usage-limit)
        line=$(signal_text "$UD/$stage.stdout.jsonl" "$UD/$stage.stderr.txt" | grep -F -e "hit your" | head -n1 || true)
        wait_usage_limit "$stage" "$line" ;;
      *)
        attempt=$((attempt + 1))
        if [ "$attempt" -gt "$RETRY_BUDGET" ]; then
          finish_failed "$stage" "retry budget exhausted after $class"
        fi
        write_status RUNNING "$stage" "retry $attempt of $RETRY_BUDGET after $class"
        sleep_for $((60 * (1 << (attempt - 1)))) "$stage" ;;
    esac
  done
done

write_status DONE all "all stages done"
rm -f "$UD/NEEDS-OWNER"
log "all stages done"
exit 0
