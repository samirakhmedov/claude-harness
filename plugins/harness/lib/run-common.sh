# shellcheck shell=bash
# Shared helpers of the unattended runners (bin/harness-run and the card loop). Sourced, never executed.
# Requires lib/portable.sh to be sourced first; lib/capabilities.sh is sourced from this file's own directory.
# Bash 3.2 compatible; no GNU-only tools.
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
#
# Launch streams: every claude launch of a stage writes its own <base>.<NNN>.stdout.jsonl (rc_launch_next names
# it, never overwriting). rc_seal compresses a finished launch file once to <base>.<NNN>.stdout.jsonl.zst and
# removes the plain copy only after the sealed copy verifies. rc_launch_files lists the launches of a stage and
# rc_stream_cat reads one, plain or sealed. The zstd tool is required for sealing and for reading .zst files;
# when it is absent rc_seal and rc_stream_cat return 3 with a DEFERRED line and keep the plain file.
#
# Stage readers: rc_stage_collect joins all launches of a stage, rc_signal_text_stage and rc_classify_stage
# classify over every launch (rc_classify_stage returns 2 and prints nothing when a launch is not readable) and
# rc_stage_cost BASE PRICE_FILE prints the stage cost with six decimals, recomputed with python3 from the
# per-model token counts: per session and model the maximum of each token field over all result events, then
# the sum over sessions, so a resumed result that repeats earlier spend counts once. Price file (JSON):
# {"schema":1,"retrieved":"<date>","unit":"usd-per-million-tokens","models":{"<model id>":{"input":"<dec>",
# "output":"<dec>","cache_read":"<dec>","cache_write":"<dec>"}}}; prices are decimal strings, cache_write prices
# every cacheCreationInputTokens token, web search requests are not priced. rc_stage_cost returns 1 for an
# unreadable launch or a stage without launches, 2 when no result carries modelUsage, 4 for bad input or a bad
# price file, and 3 both when zstd is absent (DEFERRED line on stderr from the collect step) and when a model
# has no price entry (message naming the model on stderr), so stderr is the only distinguisher. A result event
# without modelUsage is skipped silently when another result carries it, a known undercount path.
#
# Permission denials: rc_denials FILE and rc_denials_stage BASE print one record per distinct (tool, family) of
# the denials of a launch or of every launch of a stage; rc_park_denials STAGE FILE and rc_park_denials_stage
# STAGE BASE append one PARKED.md entry per record through rc_park_append (the proposed allow rule is text for
# the owner, nothing is applied) and print `parked` or `none`. A family that cannot be derived safely is the
# sentinel `unknown`. Return codes: 0 with `parked` or `none` on stdout; 1 unreadable file or no launch; 3 zstd
# absent (DEFERRED line from the collect step); 4 Python failure or bad input. `none` means "no denial found"
# and is not the class `ok`. Only structured fields are read (tool_name, tool_use_id, tool_input,
# decision_reason_type, and id, name and input of assistant tool_use blocks), never message text.
#
# Launch guard: rc_launch_guard PLUGIN_ROOT PROJECT_ROOT [PLUGIN_DIR] checks the launch preconditions before a
# claude argv is built, and rc_launch_args appends the launch flags to CMD. The guard sets the globals
# RC_SETTINGS (the --settings JSON), RC_MODE (dontAsk) and RC_DATA_DIR (from cap_data_dir). Every refusal returns 2,
# prints one stderr line of the form `launch refused: <cause>` and leaves the three globals empty; a pass returns 0.
# The only claude call the guard makes is `claude --version`. The settings value is the template
# docs/templates/unattended-settings.json plus the data directory in sandbox.filesystem.allowWrite plus, for every
# pack under packs/ whose detect command succeeds in the project root, the pack fragment (the arrays
# sandbox.excludedCommands and permissions.allow are concatenated without duplicates). sandbox.network.allowedDomains
# is exactly the concatenated hosts of the detected packs' network-hosts.json, empty before an approval; that file is
# {"schema":1,"hosts":[...]} with exact lowercase names or *.domain patterns, read from the plugin root only, and a
# malformed one is refused. rc_launch_args [KIND] appends, in this order: --settings VALUE, --add-dir DATA_DIR,
# --permission-prompts none, --permission-mode dontAsk, and refuses when no guard has passed. KIND is optional: a
# research stage word of RC_WEB_STAGES or `card` adds the allow rules WebSearch and WebFetch (bare names) to
# permissions.allow of the --settings value only; no KIND (or an unknown word) adds no web rule, and RC_SETTINGS
# itself never carries one. KIND `card` also adds sandbox.filesystem.allowRead entries for the tool files of
# CAP_CORE_TOOLS to the --settings value, so the preflight inside the sandboxed card session finds the same tools as
# the loop. An entry is one file (the path found on PATH, its symlink hops and its real path), only in a location the
# sandbox hides (HOME and the user and volume roots), never a directory, never a path with pattern characters; a tool
# with a secret-like candidate contributes no entry at all. No other KIND gets an entry, and neither RC_SETTINGS nor
# the template is changed.

# The directory of this file, used to source lib/capabilities.sh.
RC_SELF_DIR="${BASH_SOURCE[0]%/*}"
[ "$RC_SELF_DIR" != "${BASH_SOURCE[0]}" ] || RC_SELF_DIR=.
RC_SELF_DIR="$(cd "$RC_SELF_DIR" && pwd -P)"
# shellcheck source=plugins/harness/lib/capabilities.sh
# shellcheck disable=SC1091
. "$RC_SELF_DIR/capabilities.sh"

RC_APOS=$'\xe2\x80\x99'

# The one list of harness-run stage words that run research; the word `card` is accepted separately because every
# card may run its own research step. `project` is listed although harness-run cannot launch it. The web allow
# rules are the bare tool names WebSearch and WebFetch; a rule scoped to a domain is never added.
RC_WEB_STAGES="task project"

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

# rc_signal_filter: reads JSONL on stdin and prints S3 and S4 (one value per line) of its system and result events.
rc_signal_filter() {
  { jq -cR 'fromjson? | select(.type=="system" or .type=="result")' 2>/dev/null || true; } \
    | { jq -r '(.result // "" | tostring), (.error // "" | tostring), (.error_status // "" | tostring), (.subtype // "" | tostring)' 2>/dev/null || true; }
}

# rc_signal_text FILE [STDERR_FILE]: prints S2, S3 and S4 (one value per line). Never reads assistant or user content.
rc_signal_text() {
  local f="$1" e="${2:-}"
  if [ -n "$e" ] && [ -f "$e" ]; then
    cat -- "$e" || true
  fi
  if [ -f "$f" ]; then
    rc_signal_filter <"$f"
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

# rc_classify_text TEXT EXIT PHASE_DONE PARKED_GREW [AUTH_MARKER]
# Prints one of: ok, parked, auth-expired, usage-limit, transient, failed, deciding from the signal TEXT.
# Exit 143 (the driver ended a lingering process after its final event) counts as 0 when the phase is done.
rc_classify_text() {
  local text="$1" rc="$2" done_="$3" grew="$4" marker="${5:-}"
  if [ "$done_" != yes ] && [ "$grew" = yes ]; then
    echo parked
    return 0
  fi
  if { [ "$rc" = 0 ] || [ "$rc" = 143 ]; } && [ "$done_" = yes ]; then
    echo ok
    return 0
  fi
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

# rc_classify FILE STDERR EXIT PHASE_DONE PARKED_GREW [AUTH_MARKER]
# Prints one of: ok, parked, auth-expired, usage-limit, transient, failed (see rc_classify_text).
rc_classify() {
  local f="$1" e="$2" rc="$3" done_="$4" grew="$5" marker="${6:-}" text
  text=$(rc_signal_text "$f" "$e")
  rc_classify_text "$text" "$rc" "$done_" "$grew" "$marker"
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

# rc_cut_work FILE: true when the stream shows work that was still running when a turn ended: a
# system/task_updated with patch.status killed or stopped, a result with subagent_stats.killed.system above 0, or a
# non-empty tasks list in the last system/background_tasks_changed. Any read or parse error gives false.
rc_cut_work() {
  jq -e -nR '
    reduce (inputs | fromjson? | select(type=="object")) as $e ({cut: false, live: 0};
      if $e.type == "system" and $e.subtype == "task_updated"
        and ($e.patch.status == "killed" or $e.patch.status == "stopped") then .cut = true
      elif $e.type == "result" and (($e.subagent_stats.killed.system // 0) > 0) then .cut = true
      elif $e.type == "system" and $e.subtype == "background_tasks_changed" then .live = (($e.tasks // []) | length)
      else . end)
    | .cut or .live > 0
  ' "$1" >/dev/null 2>&1
}

# rc_turn_state FILE: the state of the last turn of a stream. `final`: the last turn-level event is a result and
# no background task is listed. `held`: it is a result and the last system/background_tasks_changed list is not
# empty. `open`: anything else, also when the file cannot be read. A later assistant, user, system/init or
# system/task_started event opens the turn again.
rc_turn_state() {
  local st
  st="$(jq -rnR '
    reduce (inputs | fromjson? | select(type=="object")) as $e ({closed: false, live: 0};
      if $e.type == "result" then .closed = true
      elif $e.type == "assistant" or $e.type == "user"
        or ($e.type == "system" and ($e.subtype == "init" or $e.subtype == "task_started")) then .closed = false
      elif $e.type == "system" and $e.subtype == "background_tasks_changed" then .live = (($e.tasks // []) | length)
      else . end)
    | if (.closed | not) then "open" elif .live > 0 then "held" else "final" end
  ' "$1" 2>/dev/null)" || st=open
  printf '%s\n' "${st:-open}"
}

# rc_preflight_refusal FILE: the message of a refused session preflight. Returns 0 and prints the message only when
# the last result event ran no turn (num_turns 0) and its text is the failure of an injected command that names
# harness-preflight; else returns 1. The message is the first non-empty line after the first [stderr] marker, or
# without that marker the first line naming harness-preflight, with any carriage return removed.
rc_preflight_refusal() {
  local msg
  msg="$(jq -rnR '
    last(inputs | fromjson? | select(type=="object" and .type=="result"))
    | select(.num_turns == 0)
    | .result // "" | tostring
    | select(startswith("Shell command failed for pattern") and contains("harness-preflight:"))
    | gsub("\r"; "")
    | split("[stderr]")
    | if length > 1 then (.[1:] | join("[stderr]") | split("\n") | map(select(test("[^[:space:]]"))))
      else (.[0] | split("\n") | map(select(contains("harness-preflight:")))) end
    | .[0] // empty
  ' "$1" 2>/dev/null || true)"
  [ -n "$msg" ] || return 1
  printf '%s\n' "$msg"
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

# ---------------------------------------------------------------- launch streams

# rc_launch_next BASE: creates the empty file BASE.NNN.stdout.jsonl for the next free NNN (highest existing
# NNN, plain or sealed, plus one; 001 when none) and prints its path. The file is created with noclobber, so
# an existing file is never overwritten; a lost race retries with the next number, three times at most.
# Returns 1 with a message on stderr beyond 999 or when the file cannot be created (no directory is created).
rc_launch_next() {
  local base="$1" p rest n max=0 tries=0 f
  for p in "$base".[0-9][0-9][0-9].stdout.jsonl "$base".[0-9][0-9][0-9].stdout.jsonl.zst; do
    [ -e "$p" ] || continue
    rest="${p#"$base".}"
    n=$((10#${rest%%.*}))
    if [ "$n" -gt "$max" ]; then max=$n; fi
  done
  n=$((max + 1))
  while [ "$tries" -lt 3 ]; do
    if [ "$n" -gt 999 ]; then
      echo "rc_launch_next: no free launch number under $base" >&2
      return 1
    fi
    f="$(printf '%s.%03d.stdout.jsonl' "$base" "$n")"
    if (
      set -C
      : >"$f"
    ) 2>/dev/null; then
      printf '%s\n' "$f"
      return 0
    fi
    [ -e "$f" ] || break
    n=$((n + 1))
    tries=$((tries + 1))
  done
  echo "rc_launch_next: cannot create a launch file under $base" >&2
  return 1
}

# rc_launch_files BASE: the launch files of a stage, one path per line in launch order: the legacy
# BASE.stdout.jsonl first when present, then each NNN ascending as the plain file, else the sealed one.
# When both copies of one NNN exist the plain file is listed and a warning goes to stderr.
rc_launch_files() {
  local base="$1" p rest nums="" n plain
  if [ -e "$base.stdout.jsonl" ]; then printf '%s\n' "$base.stdout.jsonl"; fi
  for p in "$base".[0-9][0-9][0-9].stdout.jsonl "$base".[0-9][0-9][0-9].stdout.jsonl.zst; do
    [ -e "$p" ] || continue
    rest="${p#"$base".}"
    nums="$nums${rest%%.*}"$'\n'
  done
  [ -n "$nums" ] || return 0
  for n in $(printf '%s' "$nums" | sort -u); do
    plain="$base.$n.stdout.jsonl"
    if [ -e "$plain" ]; then
      if [ -e "$plain.zst" ]; then
        echo "warning: both plain and sealed copy exist, reading the plain file: $plain" >&2
      fi
      printf '%s\n' "$plain"
    elif [ -e "$plain.zst" ]; then
      printf '%s\n' "$plain.zst"
    fi
  done
  return 0
}

# rc_stream_cat FILE: writes the bytes of a launch file, plain or sealed (detected by the .zst extension).
# Returns 1 when the file cannot be read or decompressed, 3 with a DEFERRED line on stderr when a sealed
# file needs zstd and the tool is absent.
rc_stream_cat() {
  local f="$1"
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    echo "rc_stream_cat: cannot read $f" >&2
    return 1
  fi
  case "$f" in
    *.zst)
      if ! command -v zstd >/dev/null 2>&1; then
        echo "DEFERRED (tool-absent:zstd): zstd -dc -- $f" >&2
        return 3
      fi
      if ! zstd -dc -- "$f" 2>/dev/null; then
        echo "rc_stream_cat: cannot decompress $f" >&2
        return 1
      fi
      ;;
    *)
      cat -- "$f" || return 1
      ;;
  esac
  return 0
}

# rc_seal FILE: compresses a finished launch file once and removes the plain copy only after the sealed
# copy verifies. FILE must be named <base>.NNN.stdout.jsonl. Prints SEALED <FILE>.zst and returns 0 on
# success. Returns 1 (plain file kept) for a refused name, an existing sealed copy or a failed compress or
# verify step; the sealed copy created by this call is removed again. Returns 3 with the DEFERRED line on
# stdout when zstd is absent (plain file kept). Before the zstd probe only shell builtins run, so the
# absent-tool case works with a PATH that holds no command.
rc_seal() {
  local f="$1" z
  case "$f" in
    *.[0-9][0-9][0-9].stdout.jsonl) ;;
    *)
      printf 'rc_seal: not a launch file name (<base>.NNN.stdout.jsonl): %s\n' "$f" >&2
      return 1
      ;;
  esac
  if [ ! -f "$f" ]; then
    printf 'rc_seal: no such file: %s\n' "$f" >&2
    return 1
  fi
  if ! command -v zstd >/dev/null 2>&1; then
    printf 'DEFERRED (tool-absent:zstd): zstd -q -o %s.zst %s\n' "$f" "$f"
    return 3
  fi
  z="$f.zst"
  if [ -e "$z" ]; then
    printf 'rc_seal: the sealed copy already exists, nothing done: %s\n' "$z" >&2
    return 1
  fi
  if ! zstd -q -o "$z" "$f"; then
    rm -f -- "$z"
    printf 'rc_seal: compression failed, plain file kept: %s\n' "$f" >&2
    return 1
  fi
  if ! zstd -tq "$z"; then
    rm -f -- "$z"
    printf 'rc_seal: the sealed copy did not verify, plain file kept: %s\n' "$f" >&2
    return 1
  fi
  if ! rm -f -- "$f"; then
    printf 'rc_seal: cannot remove the plain file after sealing: %s\n' "$f" >&2
    return 1
  fi
  printf 'SEALED %s\n' "$z"
  return 0
}

# ---------------------------------------------------------------- stage readers and stage cost

# rc_stage_collect BASE DEST: writes the bytes of every launch of the stage into the file DEST, in launch
# order, with one newline after each launch so a last line without a newline never merges with the first line
# of the next launch (both readers ignore the blank lines this adds). Returns 1 or 3 (the code of the failing
# rc_stream_cat) after naming the failing launch on stderr, and 1 when the stage has no launch file. DEST is a
# temp file of the caller, so a partly read corrupt archive is never used.
rc_stage_collect() {
  local base="$1" dest="$2" files p n=0 rc
  files="$(rc_launch_files "$base")" || return 1
  : >"$dest"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    n=$((n + 1))
    rc=0
    rc_stream_cat "$p" >>"$dest" || rc=$?
    if [ "$rc" != 0 ]; then
      echo "rc_stage_collect: launch not readable: $p" >&2
      return "$rc"
    fi
    printf '\n' >>"$dest"
  done <<<"$files"
  if [ "$n" = 0 ]; then
    echo "rc_stage_collect: no launch files under $base" >&2
    return 1
  fi
  return 0
}

# rc_signal_text_stage BASE [STDERR_FILE]: the signal text (see rc_signal_text) of every launch of the stage.
# When a launch cannot be read nothing is printed on stdout and the collect code (1 or 3) is returned.
rc_signal_text_stage() {
  local base="$1" e="${2:-}" tmp rc=0
  tmp="$(mktemp "${TMPDIR:-/tmp}/rc-stage.XXXXXX")" || return 1
  rc_stage_collect "$base" "$tmp" || rc=$?
  if [ "$rc" = 0 ]; then
    rc_signal_text "$tmp" "$e" || rc=$?
  fi
  rm -f -- "$tmp"
  return "$rc"
}

# rc_classify_stage BASE STDERR EXIT PHASE_DONE PARKED_GREW [AUTH_MARKER]
# Like rc_classify, but reads the signal text of every launch of the stage. When a launch cannot be read
# nothing is printed on stdout, a message goes to stderr and 2 is returned (fail closed, no guessed class).
rc_classify_stage() {
  local base="$1" e="$2" rc="$3" done_="$4" grew="$5" marker="${6:-}" text out_rc=0
  text="$(rc_signal_text_stage "$base" "$e")" || out_rc=$?
  if [ "$out_rc" != 0 ]; then
    echo "rc_classify_stage: a launch of $base is not readable, no class guessed" >&2
    return 2
  fi
  rc_classify_text "$text" "$rc" "$done_" "$grew" "$marker"
}

# The cost recompute: stdin is the concatenated stream of a stage, argument 1 the price file. Per session the
# maximum of every token field of each model over all result events is kept (a resumed result repeats earlier
# spend), the sessions are added and the tokens are priced per million with exact decimals.
# Exit codes: 2 no result event carried modelUsage, 3 a model has no price entry, 4 bad input or price file.
IFS= read -r -d '' RC_COST_PY <<'PY' || true
import json
import sys
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP, getcontext

getcontext().prec = 60
FIELDS = (
    ("inputTokens", "input"),
    ("outputTokens", "output"),
    ("cacheReadInputTokens", "cache_read"),
    ("cacheCreationInputTokens", "cache_write"),
)


def die(code, msg):
    sys.stderr.write("rc_stage_cost: " + msg + "\n")
    sys.exit(code)


usage = {}
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        ev = json.loads(line)
    except ValueError:
        continue
    if not isinstance(ev, dict) or ev.get("type") != "result":
        continue
    mu = ev.get("modelUsage")
    if not isinstance(mu, dict):
        continue
    sid = ev.get("session_id")
    if not isinstance(sid, str) or not sid:
        die(4, "a result event with modelUsage has no session_id")
    sess = usage.setdefault(sid, {})
    for model, tokens in mu.items():
        if not isinstance(tokens, dict):
            die(4, "modelUsage of " + model + " is not an object")
        slot = sess.setdefault(model, {})
        for key, _name in FIELDS:
            v = tokens.get(key, 0)
            if isinstance(v, bool) or not isinstance(v, int) or v < 0:
                die(4, "token field " + key + " of " + model + " is not a non-negative integer")
            if v > slot.get(key, 0):
                slot[key] = v
            else:
                slot.setdefault(key, 0)

if not usage:
    die(2, "no result event carried modelUsage")

try:
    with open(sys.argv[1], "r") as fh:
        table = json.load(fh)
except (OSError, ValueError, IndexError) as exc:
    die(4, "cannot read the price file: " + str(exc))
if not isinstance(table, dict) or type(table.get("schema")) is not int or table.get("schema") != 1:
    die(4, "the price file must be an object with schema 1")
models = table.get("models")
if not isinstance(models, dict):
    die(4, "the price file has no models object")

total = Decimal(0)
for sid in sorted(usage):
    for model in sorted(usage[sid]):
        entry = models.get(model)
        if entry is None:
            die(3, "no price entry for model " + model)
        if not isinstance(entry, dict):
            die(4, "the price entry of " + model + " is not an object")
        for key, name in FIELDS:
            raw = entry.get(name)
            if not isinstance(raw, str):
                die(4, "price " + name + " of " + model + " is not a decimal string")
            try:
                price = Decimal(raw)
            except InvalidOperation:
                die(4, "price " + name + " of " + model + " is not a decimal string")
            if not price.is_finite() or price < 0:
                die(4, "price " + name + " of " + model + " is not a non-negative decimal")
            total += Decimal(usage[sid][model][key]) * price

cost = (total / Decimal(1000000)).quantize(Decimal("0.000001"), rounding=ROUND_HALF_UP)
print(format(cost, "f"))
PY

# rc_stage_cost BASE PRICE_FILE: the cost of the whole stage in USD with six decimals, recomputed from the
# per-model token counts of every launch at the prices of PRICE_FILE (see RC_COST_PY). Returns the collect
# code (1 or 3) or the Python code (2, 3, 4) unchanged; nothing is printed on stdout unless the cost is valid.
rc_stage_cost() {
  local base="$1" prices="$2" tmp out rc=0
  tmp="$(mktemp "${TMPDIR:-/tmp}/rc-stage.XXXXXX")" || return 1
  rc_stage_collect "$base" "$tmp" || rc=$?
  if [ "$rc" = 0 ]; then
    out="$(python3 -I -c "$RC_COST_PY" "$prices" <"$tmp")" || rc=$?
    if [ "$rc" = 0 ]; then
      printf '%s\n' "$out"
    fi
  fi
  rm -f -- "$tmp"
  return "$rc"
}

# ---------------------------------------------------------------- permission denials

# The denial reader: stdin is the plain stream of one launch or of a whole stage, argv is unused. Output: one
# line per distinct (tool, family), sorted: tool TAB family TAB reasons TAB rule. Only structured fields are read.
# No part of a command is run; the command is only split into words to derive the program (family).
# Exit code 4: the stream is not valid UTF-8.
IFS= read -r -d '' RC_DENIALS_PY <<'PY' || true
import json
import re
import shlex
import sys

REASON_TYPES = ("rule", "mode", "classifier", "asyncAgent")
TOOL_RE = re.compile(r"[A-Za-z][A-Za-z0-9_.-]*")
ASSIGN = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")
SUBCMD = re.compile(r"[a-z][a-z0-9-]*")
PUNCT = "();<>|&\n"
REJECT = re.compile(r"[\\`#]|\$\(|<\(|>\(|=\(|'[();<>|&\n]+'|\"[();<>|&\n]+\"")
RESERVED = ("!", "{", "}", "if", "then", "elif", "else", "fi", "do", "done", "while", "until", "time", "esac")
NOLIST = ("for", "select", "case")
SUBCOMMAND_PROGRAMS = ("git",)
VALUE_OPTS = ("-c", "-C", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--config-env", "--super-prefix")
UNSAFE_CHARS = ",()*=/:@"
NO_RULE = "none: the command is not in the stream"


def safe_family(fam):
    if not fam or len(fam) > 120:
        return "unknown"
    for ch in fam:
        if ch in UNSAFE_CHARS or ord(ch) < 32 or ord(ch) == 127:
            return "unknown"
    return fam


def git_family(rest):
    k = 0
    while k < len(rest):
        w = rest[k]
        k += 1
        if w.startswith("-"):
            if w in VALUE_OPTS:
                k += 1
            continue
        if SUBCMD.fullmatch(w):
            return "git " + w
    return "git"


def command_family(words):
    j = 0
    while j < len(words) and (ASSIGN.match(words[j]) or words[j] in RESERVED):
        j += 1
    if j >= len(words):
        return None
    prog = words[j]
    if prog in NOLIST:
        return None
    if prog in SUBCOMMAND_PROGRAMS:
        return safe_family(git_family(words[j + 1:]))
    return safe_family(prog)


def add_family(fams, fam):
    if fam is not None and fam not in fams:
        fams.append(fam)


def bash_families(cmd):
    if not isinstance(cmd, str):
        return None
    cmd = cmd.replace("\\\n", "")
    if REJECT.search(cmd):
        return None
    lex = shlex.shlex(cmd, posix=True, punctuation_chars="();<>|&\n")
    lex.whitespace = " \t\r"
    lex.whitespace_split = True
    try:
        tokens = list(lex)
    except ValueError:
        return None
    tokens.append(";")
    fams = []
    words = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        i += 1
        if all(c in PUNCT for c in tok):
            if "<<" in tok:
                add_family(fams, command_family(words))
                add_family(fams, "unknown")
                return fams
            if "<" in tok or ">" in tok:
                i += 1
                continue
            add_family(fams, command_family(words))
            words = []
            continue
        words.append(tok)
    return fams


def first_str(*vals):
    for v in vals:
        if isinstance(v, str) and v:
            return v
    return None


try:
    sys.stdin.reconfigure(encoding="utf-8", errors="strict")
    sys.stdout.reconfigure(encoding="utf-8", errors="strict")
    data = sys.stdin.read()
except UnicodeDecodeError:
    sys.stderr.write("rc_denials: the stream is not valid UTF-8\n")
    sys.exit(4)

uses = {}
denials = {}
counter = [0]


def denial_for(tid):
    if isinstance(tid, str) and tid:
        key = tid
    else:
        counter[0] += 1
        key = ("noid", counter[0])
    if key not in denials:
        denials[key] = {"rtool": None, "stool": None, "rinput": None, "reasons": set()}
    return key, denials[key]


for line in data.split("\n"):
    if not line.strip():
        continue
    try:
        ev = json.loads(line)
    except ValueError:
        continue
    if not isinstance(ev, dict):
        continue
    kind = ev.get("type")
    if kind == "assistant":
        msg = ev.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        if isinstance(content, list):
            for item in content:
                if isinstance(item, dict) and item.get("type") == "tool_use" and isinstance(item.get("id"), str):
                    uses[item["id"]] = (item.get("name"), item.get("input"))
    elif kind == "system" and ev.get("subtype") == "permission_denied":
        _key, d = denial_for(ev.get("tool_use_id"))
        if d["stool"] is None:
            d["stool"] = first_str(ev.get("tool_name"))
        rt = ev.get("decision_reason_type")
        if isinstance(rt, str) and rt in REASON_TYPES:
            d["reasons"].add(rt)
    elif kind == "result":
        pd = ev.get("permission_denials")
        if isinstance(pd, list):
            for ent in pd:
                if not isinstance(ent, dict):
                    continue
                _key, d = denial_for(ent.get("tool_use_id"))
                if d["rtool"] is None:
                    d["rtool"] = first_str(ent.get("tool_name"))
                if d["rinput"] is None and isinstance(ent.get("tool_input"), dict):
                    d["rinput"] = ent.get("tool_input")

groups = {}
for key, d in denials.items():
    use = uses.get(key) if isinstance(key, str) else None
    use_name = use[0] if use else None
    use_input = use[1] if use else None
    tool = first_str(d["rtool"], d["stool"], use_name)
    if tool is None or not TOOL_RE.fullmatch(tool):
        tool = "unknown"
    if isinstance(d["rinput"], dict):
        inp = d["rinput"]
    elif isinstance(use_input, dict):
        inp = use_input
    else:
        inp = None
    if tool == "unknown":
        fams = ["unknown"]
    elif tool != "Bash":
        fams = [tool]
    else:
        cmd = inp.get("command") if isinstance(inp, dict) else None
        fams = bash_families(cmd)
        if not fams:
            fams = ["unknown"]
    for family in fams:
        if family == "unknown":
            rule = NO_RULE
        elif tool == "Bash":
            rule = "Bash(%s:*)" % family
        else:
            rule = tool
        slot = groups.setdefault((tool, family), [set(), rule])
        slot[0].update(d["reasons"])

for tool, family in sorted(groups):
    reasons, rule = groups[(tool, family)]
    sys.stdout.write("\t".join((tool, family, ",".join(sorted(reasons)) or "unknown", rule)) + "\n")
PY

# rc_denials FILE: reads the plain stream FILE and prints one line per distinct (tool, family):
# tool TAB family TAB decision_reason_type values joined with commas (unknown when no system line names one)
# TAB proposed allow rule. Prints nothing when the stream has no denial. Returns 1 when FILE is not a readable
# regular file and 4 when the Python reader fails. No part of any command is executed.
rc_denials() {
  local f="$1" out="" rc=0
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    printf 'rc_denials: cannot read %s\n' "$f" >&2
    return 1
  fi
  out="$(python3 -I -c "$RC_DENIALS_PY" <"$f")" || rc=4
  if [ "$rc" = 0 ] && [ -n "$out" ]; then
    printf '%s\n' "$out"
  fi
  return "$rc"
}

# rc_denials_stage BASE: like rc_denials over every launch of the stage (rc_stage_collect). Returns the collect
# code (1 or 3) or 4 for a Python failure; nothing is printed on stdout unless the read succeeded.
rc_denials_stage() {
  local base="$1" tmp rc=0
  tmp="$(mktemp "${TMPDIR:-/tmp}/rc-stage.XXXXXX")" || return 1
  rc_stage_collect "$base" "$tmp" || rc=$?
  if [ "$rc" = 0 ]; then
    rc_denials "$tmp" || rc=$?
  fi
  rm -f -- "$tmp"
  return "$rc"
}

# rc_park_denial_records STAGE RECORDS (private): appends one PARKED.md entry per record line and prints
# `parked` when at least one entry was appended, else `none`.
rc_park_denial_records() {
  local stage="$1" records="$2" tool family reasons rule n=0
  while IFS=$'\t' read -r tool family reasons rule; do
    [ -n "$tool" ] || continue
    rc_park_append "$stage" "$(printf 'PERMISSION-DENIED: tool=%s family=%s decision_reason_type=%s\nproposed allow rule: %s' "$tool" "$family" "$reasons" "$rule")"
    n=$((n + 1))
  done <<<"$records"
  if [ "$n" -gt 0 ]; then
    echo parked
  else
    echo none
  fi
}

# rc_park_denials STAGE FILE: parks every distinct (tool, family) denial of the launch FILE through
# rc_park_append and prints `parked` or `none`; returns 0. When FILE cannot be read nothing is printed or
# appended and the reader code (1 or 4) is returned (fail closed, no guessed class).
rc_park_denials() {
  local stage="$1" file="$2" records rc=0
  records="$(rc_denials "$file")" || rc=$?
  if [ "$rc" != 0 ]; then
    return "$rc"
  fi
  rc_park_denial_records "$stage" "$records"
  return 0
}

# rc_park_denials_stage STAGE BASE: like rc_park_denials over every launch of the stage. When a launch cannot
# be read nothing is printed or appended, a message goes to stderr and the code (1, 3 or 4) is returned.
rc_park_denials_stage() {
  local stage="$1" base="$2" records rc=0
  records="$(rc_denials_stage "$base")" || rc=$?
  if [ "$rc" != 0 ]; then
    echo "rc_park_denials_stage: a launch of $base is not readable, nothing parked" >&2
    return "$rc"
  fi
  rc_park_denial_records "$stage" "$records"
  return 0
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
  # shellcheck disable=SC2034 # consumed by the script that sources this file
  RC_DENIED="$(jq -r '.deny | join(",")' "$tpl")"
  if [ -n "${HARNESS_RUN_ALLOWED_TOOLS:-}" ]; then
    # shellcheck disable=SC2034 # consumed by the script that sources this file
    case "$HARNESS_RUN_ALLOWED_TOOLS" in
      *$'\n'* | ,* | *, | *,,*) RC_ALLOWLIST_ERR="HARNESS_RUN_ALLOWED_TOOLS must be a comma separated list of rules without empty entries"; return 1 ;;
    esac
    RC_ALLOWED="$HARNESS_RUN_ALLOWED_TOOLS"
    return 0
  fi
  if [ "${HARNESS_RUN_NO_GATE_SHELL:-}" = 1 ]; then g=false; fi
  # shellcheck disable=SC2034 # consumed by the script that sources this file
  RC_ALLOWED="$(jq -r --argjson g "$g" '(.core + (if $g then .gates else [] end)) | join(",")' "$tpl")"
}

# rc_add_dir_args ROOT: appends --add-dir ROOT to the CMD array, so the nested session may read the plugin's
# documents and tools (which live outside the project) without an approval prompt.
rc_add_dir_args() {
  CMD[${#CMD[@]}]=--add-dir
  CMD[${#CMD[@]}]="$1"
}

# ---------------------------------------------------------------- launch guard

# rc__guard_refuse MSG: prints `launch refused: MSG` to stderr and returns 2.
rc__guard_refuse() {
  printf 'launch refused: %s\n' "$1" >&2
  return 2
}

# rc__guard_scrub: P-3, refuses when CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is set, even to the empty string.
# The variable is never unset here.
rc__guard_scrub() {
  if [ -n "${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB+x}" ]; then
    rc__guard_refuse "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is set and is not removed; unset it before launching"
    return $?
  fi
  return 0
}

# rc__guard_mode: HARNESS_RUN_PERMISSION_MODE unset or empty means dontAsk; only dontAsk is accepted. Sets RC_MODE.
rc__guard_mode() {
  local m="${HARNESS_RUN_PERMISSION_MODE-}"
  [ -n "$m" ] || m=dontAsk
  if [ "$m" != dontAsk ]; then
    rc__guard_refuse "HARNESS_RUN_PERMISSION_MODE=$m is not allowed (only dontAsk)"
    return $?
  fi
  # shellcheck disable=SC2034 # consumed by the script that sources this file
  RC_MODE="$m"
  return 0
}

# rc__guard_srt: P-2, the srt sandbox runtime must be on PATH.
rc__guard_srt() {
  if ! h_have srt; then
    rc__guard_refuse "srt is not on PATH (install the sandbox runtime package @anthropic-ai/sandbox-runtime)"
    return $?
  fi
  return 0
}

# rc__guard_version PLUGIN_ROOT: P-1, the output of claude --version must be pinned in docs/templates/cli-pins.json.
rc__guard_version() {
  local plugin_root="$1" out line rc=0 list
  list="$plugin_root/docs/templates/cli-pins.json"
  if ! h_have claude; then
    rc__guard_refuse "claude is not on PATH, its version cannot be checked against $list"
    return $?
  fi
  out="$(h_timeout 5 claude --version 2>&1 </dev/null || true)"
  line="${out%%$'\n'*}"
  if [ -z "$line" ]; then
    rc__guard_refuse "claude --version printed an empty version line, it cannot be checked against $list"
    return $?
  fi
  cap_cli_pinned "$plugin_root" "$line" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) rc__guard_refuse "claude version [$line] is not pinned in $list" ;;
    *) rc__guard_refuse "the pin list $list is missing or unusable" ;;
  esac
  return $?
}

# rc__guard_plugin_dir PROJECT_ROOT PLUGIN_DIR: NFR-8, a --plugin-dir under PROJECT_ROOT/.worktrees (also through
# a symlink) is refused. An empty PLUGIN_DIR is skipped.
rc__guard_plugin_dir() {
  local project_root="$1" plugin_dir="${2:-}" real proj
  [ -n "$plugin_dir" ] || return 0
  if [ ! -d "$plugin_dir" ]; then
    rc__guard_refuse "plugin dir is not a directory: $plugin_dir"
    return $?
  fi
  real="$(h_realpath "$plugin_dir")"
  proj="$(h_realpath "$project_root")"
  case "$real" in
    "$proj/.worktrees" | "$proj/.worktrees/"*)
      rc__guard_refuse "plugin dir $plugin_dir (real path $real) is under $proj/.worktrees/"
      return $?
      ;;
  esac
  return 0
}

# rc__guard_data_dir: the data directory comes from cap_data_dir (see lib/capabilities.sh). It is neither created
# nor canonicalised; a value that is not an absolute path is refused. Sets RC_DATA_DIR.
rc__guard_data_dir() {
  local d rc=0
  d="$(cap_data_dir)" || rc=$?
  if [ "$rc" != 0 ] || [ -z "$d" ]; then
    rc__guard_refuse "the data directory cannot be resolved (cap_data_dir failed)"
    return $?
  fi
  case "$d" in
    /*) ;;
    *)
      rc__guard_refuse "the data directory is not an absolute path: $d"
      return $?
      ;;
  esac
  # shellcheck disable=SC2034 # consumed by the script that sources this file
  RC_DATA_DIR="$d"
  return 0
}

# rc__guard_hosts_file FILE: validates a pack host list ({"schema":1,"hosts":[...]}) and prints its hosts as a
# compact JSON array. Each host is an exact lowercase name or a *.domain pattern with at least two labels; a
# scheme, port, path, whitespace, comma, uppercase letter or a bare * is refused, naming FILE.
rc__guard_hosts_file() {
  local f="$1"
  if ! jq -e '
    def dnslabel: "[a-z0-9]([a-z0-9-]*[a-z0-9])?";
    (.schema == 1)
    and ((.hosts | type) == "array")
    and (.hosts | map(type == "string"
        and (test("\\s") | not)
        and test("^(\\*\\.)?" + dnslabel + "(\\." + dnslabel + ")+$")) | all)
  ' "$f" >/dev/null 2>&1; then
    rc__guard_refuse "the host list $f is malformed (need schema 1 and hosts as exact lowercase names or *.domain patterns)"
    return $?
  fi
  jq -c '.hosts' "$f"
}

# rc__guard_pack_detected PACK_DIR PROJECT_ROOT: returns 0 when the pack ships pack.json and
# unattended-settings.json and its detect command succeeds in PROJECT_ROOT. An empty detect is not detected.
rc__guard_pack_detected() {
  local pack="$1" project_root="$2" detect
  [ -f "$pack/pack.json" ] && [ -f "$pack/unattended-settings.json" ] || return 1
  detect="$(jq -r '.detect // empty' "$pack/pack.json" 2>/dev/null || true)"
  [ -n "$detect" ] || return 1
  ( cd "$project_root" && h_timeout 10 bash -c "$detect" </dev/null >/dev/null 2>&1 )
}

# rc__guard_detected_packs PLUGIN_ROOT PROJECT_ROOT: prints the directory of every detected pack, in glob order.
rc__guard_detected_packs() {
  local plugin_root="$1" project_root="$2" p
  for p in "$plugin_root"/packs/*/; do
    [ -d "$p" ] || continue
    p="${p%/}"
    if rc__guard_pack_detected "$p" "$project_root"; then
      printf '%s\n' "$p"
    fi
  done
}

# rc__guard_approved_hosts PLUGIN_ROOT PROJECT_ROOT: prints the approved hosts of the detected packs as one compact
# JSON array, in pack order and file order, without deduplication. A missing host list means no hosts.
rc__guard_approved_hosts() {
  local plugin_root="$1" project_root="$2" p h hosts="[]"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    [ -f "$p/network-hosts.json" ] || continue
    h="$(rc__guard_hosts_file "$p/network-hosts.json")" || return 2
    hosts="$(jq -cn --argjson a "$hosts" --argjson b "$h" '$a + $b')"
  done <<<"$(rc__guard_detected_packs "$plugin_root" "$project_root")"
  printf '%s\n' "$hosts"
}

# rc__guard_build_settings PLUGIN_ROOT PROJECT_ROOT: builds the --settings value into RC_SETTINGS from the template
# (unchanged except for the data dir in sandbox.filesystem.allowWrite), the fragment of every detected pack
# (explicit array merge, first-seen order) and allowedDomains set to the approved hosts of the detected packs.
rc__guard_build_settings() {
  local plugin_root="$1" project_root="$2" tpl s p hosts
  tpl="$plugin_root/docs/templates/unattended-settings.json"
  if [ ! -f "$tpl" ] || ! jq -e 'type == "object"' "$tpl" >/dev/null 2>&1; then
    rc__guard_refuse "the settings template $tpl is missing or not valid JSON"
    return $?
  fi
  if ! jq -e '.sandbox.network.strictAllowlist == true' "$tpl" >/dev/null 2>&1; then
    rc__guard_refuse "the settings template $tpl does not set sandbox.network.strictAllowlist to true"
    return $?
  fi
  if ! jq -e '.sandbox.network.allowedDomains == []' "$tpl" >/dev/null 2>&1; then
    rc__guard_refuse "the settings template $tpl ships a sandbox.network.allowedDomains that is not an empty array"
    return $?
  fi
  s="$(jq -c --arg d "$RC_DATA_DIR" '
    .sandbox.filesystem.allowWrite = ((.sandbox.filesystem.allowWrite // []) | if (map(. == $d) | any) then . else . + [$d] end)
  ' "$tpl")" || {
    rc__guard_refuse "the settings template $tpl cannot take the data directory in sandbox.filesystem.allowWrite"
    return $?
  }
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if ! jq -e 'type == "object"' "$p/unattended-settings.json" >/dev/null 2>&1; then
      rc__guard_refuse "the pack settings fragment $p/unattended-settings.json is not valid JSON"
      return $?
    fi
    s="$(jq -c --slurpfile f "$p/unattended-settings.json" '
      def uniq: reduce .[] as $x ([]; if (map(. == $x) | any) then . else . + [$x] end);
      (if ($f[0].sandbox.excludedCommands // null) != null
        then .sandbox.excludedCommands = (((.sandbox.excludedCommands // []) + $f[0].sandbox.excludedCommands) | uniq)
        else . end)
      | (if ($f[0].permissions.allow // null) != null
        then .permissions.allow = (((.permissions.allow // []) + $f[0].permissions.allow) | uniq)
        else . end)
    ' <<<"$s")" || {
      rc__guard_refuse "the pack settings fragment $p/unattended-settings.json cannot be merged (arrays expected)"
      return $?
    }
  done <<<"$(rc__guard_detected_packs "$plugin_root" "$project_root")"
  hosts="$(rc__guard_approved_hosts "$plugin_root" "$project_root")" || return 2
  s="$(jq -c --argjson h "$hosts" '.sandbox.network.allowedDomains = $h' <<<"$s")"
  # shellcheck disable=SC2034 # consumed by the script that sources this file
  RC_SETTINGS="$s"
  return 0
}

# rc__guard_check_settings PLUGIN_ROOT PROJECT_ROOT: P-5 and the network answer on the built RC_SETTINGS.
# sandbox.autoAllowBashIfSandboxed must be true, strictAllowlist must be true, and allowedDomains must equal the
# approved hosts re-read from the detected packs (empty before any approval).
rc__guard_check_settings() {
  local plugin_root="$1" project_root="$2" approved
  if ! printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.autoAllowBashIfSandboxed == true' >/dev/null 2>&1; then
    rc__guard_refuse "sandbox.autoAllowBashIfSandboxed is not true in the settings; without it every Bash call prompts and the unattended run stalls"
    return $?
  fi
  if ! printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.network.strictAllowlist == true' >/dev/null 2>&1; then
    rc__guard_refuse "sandbox.network.strictAllowlist is not true in the settings"
    return $?
  fi
  approved="$(rc__guard_approved_hosts "$plugin_root" "$project_root")" || return 2
  if ! printf '%s' "$RC_SETTINGS" | jq -e --argjson a "$approved" '.sandbox.network.allowedDomains == $a' >/dev/null 2>&1; then
    rc__guard_refuse "sandbox.network.allowedDomains differs from the approved host list"
    return $?
  fi
  return 0
}

# rc__guard_all PLUGIN_ROOT PROJECT_ROOT PLUGIN_DIR: the checks in order; the first refusal returns 2.
rc__guard_all() {
  local plugin_root="$1" project_root="$2" plugin_dir="$3"
  rc__guard_scrub || return $?
  rc__guard_mode || return $?
  rc__guard_srt || return $?
  rc__guard_version "$plugin_root" || return $?
  rc__guard_plugin_dir "$project_root" "$plugin_dir" || return $?
  rc__guard_data_dir || return $?
  rc__guard_build_settings "$plugin_root" "$project_root" || return $?
  rc__guard_check_settings "$plugin_root" "$project_root" || return $?
  return 0
}

# rc_launch_guard PLUGIN_ROOT PROJECT_ROOT [PLUGIN_DIR]: runs the launch checks in order (scrub variable, mode,
# srt, pinned claude version, plugin dir, data dir, settings build, settings checks) and returns 0, or 2 on the
# first refusal. On a refusal RC_SETTINGS, RC_MODE and RC_DATA_DIR are empty.
rc_launch_guard() {
  local plugin_root="${1:?rc_launch_guard: plugin root required}" project_root="${2:?rc_launch_guard: project root required}" plugin_dir="${3:-}" rc=0
  # shellcheck disable=SC2034 # consumed by the script that sources this file
  RC_SETTINGS="" RC_MODE="" RC_DATA_DIR=""
  rc__guard_all "$plugin_root" "$project_root" "$plugin_dir" || rc=$?
  if [ "$rc" != 0 ]; then
    # shellcheck disable=SC2034 # consumed by the script that sources this file
    RC_SETTINGS="" RC_MODE="" RC_DATA_DIR=""
    return "$rc"
  fi
  return 0
}

# rc__web_launch KIND: returns 0 when KIND is `card` or a whole word of RC_WEB_STAGES, 1 for an empty or unknown word.
rc__web_launch() {
  local kind="${1:-}"
  [ -n "$kind" ] || return 1
  [ "$kind" != card ] || return 0
  case " $RC_WEB_STAGES " in
    *" $kind "*) return 0 ;;
  esac
  return 1
}

# rc__card_secret_path PATH: returns 0 when PATH, compared without regard to case, is a secret-like file name or
# lies in a directory of secrets.
rc__card_secret_path() {
  local low
  # a path that cannot be lowered counts as secret
  low="$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')" || return 0
  case "${low##*/}" in
    .env* | *.pem | *.key | *.jks | id_rsa*) return 0 ;;
  esac
  case "$low/" in
    */secrets/* | */.keys/* | */.ssh/* | */.aws/* | */.kube/* | */.gnupg/* | */.config/gh/*) return 0 ;;
  esac
  return 1
}

# rc__card_tool_candidates NAME: prints, one per line, the `command -v` path of the tool, every hop of its symlink
# chain (at most 16, a relative target taken from the directory of its link) and its real path. Returns 1 when the
# tool is not a file on PATH or a path cannot be resolved or holds a newline.
rc__card_tool_candidates() {
  local p target dir real n=0
  p="$(command -v "$1" 2>/dev/null || true)"
  case "$p" in
    *$'\n'*) return 1 ;;
    /*) ;;
    *) return 1 ;;
  esac
  real="$(h_realpath "$p" 2>/dev/null)" || return 1
  case "$real" in
    *$'\n'*) return 1 ;;
  esac
  printf '%s\n' "$p"
  while [ -L "$p" ] && [ "$n" -lt 16 ]; do
    target="$(readlink "$p")" || return 1
    case "$target" in
      *$'\n'*) return 1 ;;
      /*) p="$target" ;;
      *)
        target="${p%/*}/$target"
        dir="${target%/*}"
        dir="$(cd -P -- "${dir:-/}" >/dev/null 2>&1 && pwd -P)" || return 1
        p="${dir%/}/${target##*/}"
        ;;
    esac
    printf '%s\n' "$p"
    n=$((n + 1))
  done
  printf '%s\n' "$real"
}

# rc__card_read_paths: prints, one per line, the tool files a card launch lists under allowRead (see the header);
# the same path can appear more than once. A candidate is printed when it is a regular file or a link to one, holds no
# pattern character and lies under HOME (ignored when HOME is empty or /) or one of the other hidden roots. A tool
# with one secret-like candidate prints nothing. Always returns 0.
rc__card_read_paths() {
  local name list c secret home="${HOME:-}" home_real=""
  [ "$home" != / ] || home=""
  if [ -n "$home" ]; then
    home="${home%/}"
    home_real="$(h_realpath "$home" 2>/dev/null || true)"
    [ "$home_real" != / ] || home_real=""
  fi
  for name in $CAP_CORE_TOOLS; do
    list="$(rc__card_tool_candidates "$name")" || continue
    secret=no
    while IFS= read -r c; do
      if rc__card_secret_path "$c"; then secret=yes; fi
    done <<<"$list"
    [ "$secret" = no ] || continue
    while IFS= read -r c; do
      case "$c" in
        *'*'* | *'?'* | *'['* | *']'*) continue ;;
        /Users/* | /home/* | /root/* | /Volumes/* | /mnt/* | /media/* | /run/media/* | /srv/*) ;;
        *)
          if { [ -z "$home" ] || [ "${c#"$home"/}" = "$c" ]; } && { [ -z "$home_real" ] || [ "${c#"$home_real"/}" = "$c" ]; }; then
            continue
          fi
          ;;
      esac
      if [ -f "$c" ]; then printf '%s\n' "$c"; fi
    done <<<"$list"
  done
  return 0
}

# rc_launch_args [KIND]: appends the launch flags to CMD after a passing rc_launch_guard: --settings with the built
# value, --add-dir with the data directory, --permission-prompts none and --permission-mode with the guarded mode.
# With a KIND that rc__web_launch accepts (a research stage word or `card`) the --settings value also carries the
# allow rules WebSearch and WebFetch; without a KIND the value equals RC_SETTINGS, which is never changed. With the
# KIND `card` the value also carries the tool read entries of rc__card_read_paths in sandbox.filesystem.allowRead.
rc_launch_args() {
  local kind="${1:-}" settings reads=""
  if [ -z "${RC_SETTINGS:-}" ]; then
    rc__guard_refuse "rc_launch_guard has not passed"
    return $?
  fi
  settings="$RC_SETTINGS"
  if rc__web_launch "$kind"; then
    settings="$(printf '%s' "$RC_SETTINGS" | jq -c '
      def uniq: reduce .[] as $x ([]; if (map(. == $x) | any) then . else . + [$x] end);
      .permissions.allow = (((.permissions.allow // []) + ["WebSearch", "WebFetch"]) | uniq)
    ')" || {
      rc__guard_refuse "the settings value cannot take the web allow rules"
      return $?
    }
  fi
  if [ "$kind" = card ]; then reads="$(rc__card_read_paths)"; fi
  if [ -n "$reads" ]; then
    settings="$(printf '%s' "$settings" | jq -c --arg p "$reads" '
      def uniq: reduce .[] as $x ([]; if (map(. == $x) | any) then . else . + [$x] end);
      .sandbox.filesystem.allowRead = (((.sandbox.filesystem.allowRead // []) + ($p | split("\n"))) | uniq)
    ')" || {
      rc__guard_refuse "the settings value cannot take the tool read entries"
      return $?
    }
  fi
  CMD[${#CMD[@]}]=--settings
  CMD[${#CMD[@]}]="$settings"
  rc_add_dir_args "$RC_DATA_DIR"
  CMD[${#CMD[@]}]=--permission-prompts
  CMD[${#CMD[@]}]=none
  CMD[${#CMD[@]}]=--permission-mode
  CMD[${#CMD[@]}]="$RC_MODE"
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
  rc_notify "done"
  exit 0
}
