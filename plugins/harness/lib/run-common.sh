# Shared helpers of the unattended runners (bin/harness-run and the card loop). Sourced, never executed.
# Requires lib/portable.sh to be sourced first. Bash 3.2 compatible; no GNU-only tools.
#
# Globals the caller sets before using the functions that need them:
#   UD            unattended directory of the task (execution/unattended); status, log and marker files live here
#   TASK_ID       task id written into STATUS.md
#   RC_BIN_DIR    the plugin bin directory (harness-verify and harness-notify are called from here)
# Test hook: HARNESS_RUN_CLOCK_FILE names a file holding an integer epoch; rc_now reads it instead of the
# wall clock, so a test can move time while a stub process runs. Without it rc_now is h_epoch_now.
#
# Classifier sources (the only places a message may be matched): S1 exit code, S2 stderr, S3 final result
# line, S4 system lines. Assistant, user and tool-result content is never matched. The credentials file is
# never read; the login state comes from `claude auth status` and from the stage output.

RC_APOS=$'\xe2\x80\x99'

# rc_now: epoch seconds, honouring HARNESS_RUN_CLOCK_FILE.
rc_now() {
  local f="${HARNESS_RUN_CLOCK_FILE:-}" v=""
  if [ -n "$f" ] && [ -f "$f" ]; then
    v="$(cat "$f" 2>/dev/null || true)"
    case "$v" in
      '' | *[!0-9]*) ;;
      *)
        echo "$v"
        return 0
        ;;
    esac
  fi
  h_epoch_now
}

rc_utc_now() { h_iso_from_epoch "$(rc_now)"; }

rc_log() { printf '%s %s\n' "$(rc_utc_now)" "$*" >>"$UD/driver.log"; }

# ---------------------------------------------------------------- classifier

# rc_signal_text FILE [STDERR_FILE]: prints S2, S3 and S4 (one value per line). Never reads assistant or user content.
rc_signal_text() {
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

rc_has_auth_text() {
  grep -qF -e 'Login expired' -e 'Failed to authenticate' -e 'Not logged in' \
    -e 'Please run /login' -e 'Invalid authentication credentials' <<<"$1"
}
rc_has_limit_text() {
  grep -qF -e "You've hit your session limit" -e "You've hit your weekly limit" \
    -e "You've hit your Opus limit" -e "You've hit your Sonnet limit" \
    -e "You${RC_APOS}ve hit your session limit" -e "You${RC_APOS}ve hit your weekly limit" \
    -e "You${RC_APOS}ve hit your Opus limit" -e "You${RC_APOS}ve hit your Sonnet limit" <<<"$1"
}
rc_has_transient() {
  grep -qiF -e 'overloaded' -e 'server_error' <<<"$1" && return 0
  grep -qE '(API Error: |^)5[0-9][0-9]([^0-9]|$)' <<<"$1"
}
rc_has_429() {
  grep -qE '(^|[^0-9A-Za-z])429([^0-9A-Za-z]|$)' <<<"$1"
}

# rc_classify FILE STDERR EXIT PHASE_DONE PARKED_GREW [AUTH_MARKER]
# Prints one of: ok, parked, auth-expired, usage-limit, transient, failed.
# Exit 143 (the driver ended a lingering process after its final event) counts as 0 when the phase is done.
rc_classify() {
  local f="$1" e="$2" rc="$3" done_="$4" grew="$5" marker="${6:-}" text
  if [ "$done_" != yes ] && [ "$grew" = yes ]; then
    echo parked
    return 0
  fi
  if { [ "$rc" = 0 ] || [ "$rc" = 143 ]; } && [ "$done_" = yes ]; then
    echo ok
    return 0
  fi
  text=$(rc_signal_text "$f" "$e")
  if rc_has_auth_text "$text" || grep -qFx 'authentication_failed' <<<"$text" \
    || { [ -n "$marker" ] && [ -e "$marker" ]; }; then
    echo auth-expired
    return 0
  fi
  if rc_has_limit_text "$text" || grep -qFx 'rate_limit' <<<"$text"; then
    echo usage-limit
    return 0
  fi
  if rc_has_transient "$text"; then
    echo transient
    return 0
  fi
  if [ "$rc" != 0 ] && rc_has_429 "$text"; then
    echo usage-limit
    return 0
  fi
  echo failed
}

# rc_limit_line FILE STDERR: the first signal line that names a limit, or nothing.
rc_limit_line() {
  rc_signal_text "$1" "${2:-}" | grep -F -e "hit your" | head -n 1 || true
}

# rc_parse_reset TEXT [NOW]: next occurrence of the clock value of "resets [Day] H[:MM]am|pm" plus 120 s,
# as a UTC timestamp. Exit 1 when the text has no such phrase.
rc_parse_reset() {
  h_parse_clock_reset "${1-}" "${2:-$(rc_now)}"
}

# ---------------------------------------------------------------- init event and session

# rc_init_check FILE: asserts the first system/init event of a stream.
# Returns 0 when plugin harness is loaded and plugin_errors is empty, 1 when no init event is present yet,
# 2 when the plugin is not loaded, 3 when plugin_errors is not empty. A cause line goes to stdout for 2 and 3.
rc_init_check() {
  local f="$1" ev errs
  ev=$(jq -cnR 'first(inputs | fromjson? | select(type=="object" and .type=="system" and .subtype=="init"))' "$f" 2>/dev/null || true)
  [ -n "$ev" ] || return 1
  if ! printf '%s' "$ev" | jq -e '(.plugins // []) | map(if type=="object" then (.name // "") else tostring end) | any(. == "harness" or startswith("harness@"))' >/dev/null 2>&1; then
    echo "plugin harness is not loaded in the claude session (system/init lists no plugin named harness); install or load the plugin and rerun"
    return 2
  fi
  errs=$(printf '%s' "$ev" | jq -c '(.plugin_errors // []) | select(length > 0)' 2>/dev/null | head -c 300 || true)
  if [ -n "$errs" ]; then
    echo "plugin_errors is not empty in the claude session init event: $errs"
    return 3
  fi
  return 0
}

# rc_session_id FILE: session id of the first init event, empty when absent or malformed.
rc_session_id() {
  local sid
  sid=$(jq -rnR 'first(inputs | fromjson? | select(type=="object" and .type=="system" and .subtype=="init") | .session_id // empty)' "$1" 2>/dev/null || true)
  case "$sid" in
    '' | *[!A-Za-z0-9_-]*) return 0 ;;
  esac
  printf '%s\n' "$sid"
}

# rc_session_write STAGE SESSION_ID: records the session in $UD/session.json (atomic).
rc_session_write() {
  local tmp="$UD/session.json.tmp"
  jq -n --arg s "$2" --arg st "$1" --arg t "${TASK_ID:-}" --arg at "$(rc_utc_now)" \
    '{session_id: $s, stage: $st, task: $t, at: $at}' >"$tmp"
  mv "$tmp" "$UD/session.json"
}

# rc_has_result FILE: true once the stream carries a result event.
rc_has_result() {
  grep -qE '"type" *: *"result"' "$1" 2>/dev/null
}

# ---------------------------------------------------------------- cost accounting

# rc_result_cost FILE: total_cost_usd of the last result event, empty when absent or not a number.
rc_result_cost() {
  local c
  c=$(jq -rnR 'last(inputs | fromjson? | select(type=="object" and .type=="result") | .total_cost_usd // empty)' "$1" 2>/dev/null || true)
  if [[ $c =~ ^[0-9]+(\.[0-9]+)?$ ]]; then printf '%s\n' "$c"; fi
}

# rc_usd_valid N: true for a positive decimal number.
rc_usd_valid() {
  [[ ${1-} =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
  awk -v a="$1" 'BEGIN { exit !(a > 0) }'
}
rc_usd_add() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.6f", a + b }'; }
rc_usd_ge() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a >= b) }'; }

# rc_usage_append FILE TASK STAGE SESSION COST: one tab-separated line; the file gets a header when created.
rc_usage_append() {
  local f="$1" d
  d="${f%/*}"
  mkdir -p "$d"
  if [ ! -s "$f" ]; then printf 'time\ttask\tstage\tsession_id\ttotal_cost_usd\n' >"$f"; fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$(rc_utc_now)" "$2" "$3" "${4:--}" "$5" >>"$f"
}

# ---------------------------------------------------------------- live-budget metering

# rc_meter_take DIR KEY FILE: runs harness-verify budget-take immediately before a claude launch.
# Returns 0 when the attempt was recorded; 1 when it was refused or the check itself failed (fail closed).
# The first line of the tool output goes to stdout.
rc_meter_take() {
  local out rc=0
  out=$("$RC_BIN_DIR/harness-verify" budget-take "$1" --key "$2" --file "$3" 2>&1) || rc=$?
  printf '%s\n' "$out" | head -n 1
  [ "$rc" = 0 ]
}

# ---------------------------------------------------------------- permission allowlist

# rc_load_allowlist TEMPLATE: reads the unattended allowlist template and sets RC_ALLOWED and RC_DENIED, the
# comma joined values of claude --allowedTools and --disallowedTools.
#   HARNESS_RUN_NO_GATE_SHELL=1   leaves the "gates" tier out of the allowed list
#   HARNESS_RUN_ALLOWED_TOOLS     a comma separated replacement for the whole allowed list (the deny list of the
#                                 template still applies)
# Returns 1 with a cause in RC_ALLOWLIST_ERR when the template is missing or malformed, or the override is unusable.
rc_load_allowlist() {
  local tpl="$1" g=true
  RC_ALLOWED="" RC_DENIED="" RC_ALLOWLIST_ERR=""
  [ -f "$tpl" ] || { RC_ALLOWLIST_ERR="the allowlist template is missing: $tpl"; return 1; }
  if ! jq -e '.schema == 1
    and (.core | type == "array" and length > 0)
    and (.gates | type == "array")
    and (.deny | type == "array" and length > 0)
    and ([.core[], .gates[], .deny[]] | all(type == "string" and length > 0 and (test("[\\n,]") | not)))' "$tpl" >/dev/null 2>&1; then
    RC_ALLOWLIST_ERR="the allowlist template is malformed (needs schema 1 and non-empty core and deny lists of rule strings without commas): $tpl"
    return 1
  fi
  RC_DENIED="$(jq -r '.deny | join(",")' "$tpl")"
  if [ -n "${HARNESS_RUN_ALLOWED_TOOLS:-}" ]; then
    case "$HARNESS_RUN_ALLOWED_TOOLS" in
      *$'\n'* | ,* | *, | *,,*) RC_ALLOWLIST_ERR="HARNESS_RUN_ALLOWED_TOOLS must be a comma separated list of rules without empty entries"; return 1 ;;
    esac
    RC_ALLOWED="$HARNESS_RUN_ALLOWED_TOOLS"
    return 0
  fi
  if [ "${HARNESS_RUN_NO_GATE_SHELL:-}" = 1 ]; then g=false; fi
  RC_ALLOWED="$(jq -r --argjson g "$g" '(.core + (if $g then .gates else [] end)) | join(",")' "$tpl")"
}

# rc_add_dir_args ROOT: appends --add-dir ROOT to the CMD array, so the nested session may read the plugin's
# documents and tools (which live outside the project) without an approval prompt.
rc_add_dir_args() {
  CMD[${#CMD[@]}]=--add-dir
  CMD[${#CMD[@]}]="$1"
}

# ---------------------------------------------------------------- status, markers and exits

# rc_status_write STATE STAGE CAUSE [extra lines...]: STATUS.md, first line "STATE: <state>".
rc_status_write() {
  local state="$1" stage="$2" cause="$3" tmp="$UD/STATUS.md.tmp" l
  shift 3
  {
    echo "STATE: $state"
    rc_utc_now
    echo "task: $TASK_ID"
    echo "stage: $stage"
    echo "cause: $cause"
    for l in "$@"; do echo "$l"; done
    echo "heartbeat: $(rc_utc_now)"
  } >"$tmp"
  mv "$tmp" "$UD/STATUS.md"
}

rc_park_append() { printf '## %s %s\n%s\n\n' "$(rc_utc_now)" "$1" "$2" >>"$UD/PARKED.md"; }

# rc_fsize FILE: size in bytes, 0 when absent.
rc_fsize() {
  if [ -f "$1" ]; then wc -c <"$1" | tr -d ' '; else echo 0; fi
}

# rc_notify KIND: fixed-text desktop notification; never fails.
rc_notify() {
  if [ -x "${RC_BIN_DIR:-}/harness-notify" ]; then
    "$RC_BIN_DIR/harness-notify" --kind "$1" >/dev/null 2>&1 || true
  fi
  return 0
}

# The rc_finish_* functions end the process with the exit code of the table in conventions section 17.
rc_finish_auth() {
  rc_status_write AUTH-EXPIRED "$1" "$2"
  rc_park_append "$1" "AUTH-EXPIRED: $2"
  : >"$UD/NEEDS-OWNER"
  rc_log "auth expired at stage $1"
  rc_notify auth
  exit 21
}
rc_finish_parked() {
  rc_status_write PARKED "$1" "$2"
  : >"$UD/NEEDS-OWNER"
  rc_log "parked at stage $1: $2"
  rc_notify parked
  exit 20
}
rc_finish_failed() {
  rc_park_append "$1" "FAILED: $2"
  rc_status_write FAILED "$1" "$2"
  rm -f "$UD/NEEDS-OWNER"
  rc_log "failed at stage $1: $2"
  rc_notify failed
  exit 1
}
rc_finish_done() {
  rc_status_write DONE all "all stages done"
  rm -f "$UD/NEEDS-OWNER"
  rc_log "all stages done"
  rc_notify done
  exit 0
}
