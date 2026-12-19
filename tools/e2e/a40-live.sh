#!/usr/bin/env bash
set -euo pipefail
# A40 live leg: a metered nested night of the card loop on a scratch fixture project, plus its built-in
# offline rehearsal. This file holds the script core: arguments, refusals, the owner line, the budget file
# and the attempt gate, then the metering wrapper, the scratch project, the nested night and its judgement.
# Usage: bash tools/e2e/a40-live.sh --task-dir <project task dir> --plugin-root <abs dir> [--rehearse]
# Options:
#   --task-dir <dir>      the project task directory that owns research/answers.md (the owner line lives there)
#   --plugin-root <dir>   absolute path of the plugin build under test; a path with a .worktrees component is refused
#   --rehearse            built-in offline mode: no model call, no network call, repository files only; it
#                         writes the rehearsal log execution/a40-rehearsal.log that live attempt 1 requires
# Run the live command from the main working tree with --plugin-root pointing at the main tree's
# plugins/harness, never at a path under .worktrees. The rehearsal command is the same line plus --rehearse.
# Exit codes: 0 pass; 1 refused or a check failed; 2 usage error; 3 DEFERRED because a tool is absent.
# A DEFERRED owner-consent stop prints one DEFERRED line on stdout and exits 1.
# Refusals print "a40-live: refused: <reason>" on stderr. Refusal order, first failure wins:
#   1. usage (2)
#   2. a secret path in --task-dir or --plugin-root, refused unread
#   3. --task-dir is an existing directory; --plugin-root is an absolute existing directory
#   4. the real path of --plugin-root has no .worktrees component
#   5. jq is on PATH, else a DEFERRED tool-absent line (3)
#   6. a line-start LIVE-CLAUDE-CALLS line in research/answers.md with p40, attempts40 and usd40, each a
#      positive number, else exactly one DEFERRED owner-consent line (1); nothing is written
#   -- from here stdout starts with the OWNER-LINE line, the only stdout line a later refusal leaves --
#   7. the attempt number is not beyond attempts40
#   8. live attempt 1 needs a last line REHEARSAL-PASS in execution/a40-rehearsal.log
#   9. an existing execution/live-budget.json still has a request left (it is never rewritten)
# Rehearsal rule: the live attempt is refused until the offline rehearsal has passed; the numbers of the
# budget file come only from the owner line (attempts_allowed = attempts40 * p40), never from a literal.
# Stdout once every refusal has passed: "ATTEMPT <n> of <attempts40>", then the report of the night.

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
WT="$(cd "$here/../.." && pwd -P)"
export WT
LC_ALL=C
export LC_ALL

A40_USAGE="usage: bash tools/e2e/a40-live.sh --task-dir <project task dir> --plugin-root <abs dir> [--rehearse]"

a40_usage() { # [message]
  if [ $# -gt 0 ]; then echo "a40-live: $1" >&2; fi
  echo "$A40_USAGE" >&2
}

a40_refuse() {
  echo "a40-live: refused: $*" >&2
  return 1
}

# Exit 0 when a path names a secret location (hard rule 1 list); decided on the text alone, nothing is read.
a40_secret_path() (
  set -f
  p="$1"
  prev=""
  last=""
  hit=1
  IFS=/
  for seg in $p; do
    case "$seg" in
      '' | . | ..) continue ;;
      .env* | id_rsa* | secrets | .keys | .ssh | .aws | .kube | .gnupg) hit=0 ;;
      gh) if [ "$prev" = ".config" ]; then hit=0; fi ;;
    esac
    prev="$seg"
    last="$seg"
  done
  lower="$(printf '%s' "$last" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    *.pem | *.key | *.jks) hit=0 ;;
  esac
  exit "$hit"
)

# The exact command for a DEFERRED line: the arguments as received, quoted when needed.
a40_command() { # <task-dir> <plugin-root> <rehearse flag>
  local c
  c="bash tools/e2e/a40-live.sh --task-dir $(printf '%q' "$1") --plugin-root $(printf '%q' "$2")"
  if [ "$3" = 1 ]; then c="$c --rehearse"; fi
  printf '%s\n' "$c"
}

# First line of the answers file that starts (after optional blanks) with the owner key; empty when none.
a40_find_owner_line() { # <answers file>
  A40_LINE=""
  if [ -f "$1" ]; then
    A40_LINE="$(grep -E -m 1 '^[[:space:]]*LIVE-CLAUDE-CALLS:' "$1" || true)"
  fi
  [ -n "$A40_LINE" ]
}

# Take p40, attempts40 and usd40 from the owner line; no default for any of them.
a40_parse_numbers() { # <owner line>
  local text head tok int_re usd_re
  A40_P40=""
  A40_ATTEMPTS=""
  A40_USD=""
  int_re='^[1-9][0-9]{0,5}$'
  usd_re='^[0-9]{1,6}(\.[0-9]{1,6})?$'
  text="${1#*LIVE-CLAUDE-CALLS:}"
  head="$(printf '%s' "$text" | sed 's/^[[:space:]]*//' | tr '[:upper:]' '[:lower:]')"
  case "$head" in
    none*) return 1 ;;
  esac
  set -f
  for tok in $text; do
    case "$tok" in
      p40=*) if [ -z "$A40_P40" ]; then A40_P40="${tok#p40=}"; fi ;;
      attempts40=*) if [ -z "$A40_ATTEMPTS" ]; then A40_ATTEMPTS="${tok#attempts40=}"; fi ;;
      usd40=*) if [ -z "$A40_USD" ]; then A40_USD="${tok#usd40=}"; fi ;;
    esac
  done
  set +f
  [[ "$A40_P40" =~ $int_re ]] || return 1
  [[ "$A40_ATTEMPTS" =~ $int_re ]] || return 1
  [[ "$A40_USD" =~ $usd_re ]] || return 1
  [[ "$A40_USD" =~ [1-9] ]] || return 1
  return 0
}

# Number of existing entries matching a glob pattern of one kind (f = file, d = directory).
a40_count() { # <kind> <glob>...
  local kind="$1" c=0 e
  shift
  for e in "$@"; do
    if [ "$kind" = d ] && [ -d "$e" ]; then c=$((c + 1)); fi
    if [ "$kind" = f ] && [ -f "$e" ]; then c=$((c + 1)); fi
  done
  printf '%s\n' "$c"
}

# Create the budget file only when absent (exclusive create), then refuse when no request is left.
a40_budget_file() { # <budget task dir> <attempts40> <p40>
  local bt="$1" f total json src allowed used
  f="$bt/execution/live-budget.json"
  total=$(($2 * $3))
  src="owner decision own-a40-budget, numbers read from research/answers.md"
  json="$(jq -n --argjson n "$total" --arg s "$src" '{hosts: {"claude-cli": $n}, attempts_allowed: $n, attempts_used: 0, source: $s}')"
  if (
    set -C
    printf '%s\n' "$json" >"$f"
  ) 2>/dev/null; then
    :
  fi
  if [ ! -f "$f" ]; then
    a40_refuse "cannot create $f"
    return 1
  fi
  allowed="$(jq -r '.attempts_allowed' "$f" 2>/dev/null || true)"
  used="$(jq -r '.attempts_used' "$f" 2>/dev/null || true)"
  if ! [[ "$allowed" =~ ^[0-9]+$ ]] || ! [[ "$used" =~ ^[0-9]+$ ]]; then
    a40_refuse "$f is not a readable budget file"
    return 1
  fi
  if [ "$allowed" != "$total" ]; then
    echo "a40-live: note: existing live-budget.json has attempts_allowed $allowed, owner numbers give $total" >&2
  fi
  if [ "$used" -ge "$allowed" ]; then
    a40_refuse "no request left in $f"
    return 1
  fi
  return 0
}

# Ledger of the launches: BT/execution/a40-live/launches.tsv, tab separated, no header, columns attempt,
# launch, cap given, cost, exit. The cost is "-" until a result event has ended the launch; such a row
# counts as the cap it was given. The wrapper below carries a copy of these two functions (declare -f).
a40_ledger_sum() { # <ledger> ; prints the spent USD with six decimals
  if [ ! -f "$1" ]; then printf '%.6f\n' 0; return 0; fi
  awk -F'\t' '
    BEGIN { num = "^[0-9]*[.]?[0-9]+([eE][-+]?[0-9]+)?$" }
    { v = ($4 ~ num) ? $4 : $3; if (v ~ num) s += v }
    END { printf "%.6f\n", s + 0 }
  ' "$1"
}

a40_launch_count() { # <ledger> <attempt> ; prints the rows of one attempt
  if [ ! -f "$1" ]; then echo 0; return 0; fi
  awk -F'\t' -v a="$2" '$1 == a { c++ } END { print c + 0 }' "$1"
}

# Write the metering claude wrapper. Settings are baked in as %q assignments; the body is literal text.
# Print-mode calls (first argument -p) get --no-session-persistence and --max-budget-usd <left>, one
# budget-take request and a ledger row; every other call is passed to the real claude unchanged.
a40_write_wrapper() { # <dest> <real claude> <budget task dir> <attempt> <usd40> <verify bin> <attempt dir>
  local dest="$1" real="$2" bt="$3" n="$4" usd="$5" verify="$6" ad="$7"
  mkdir -p "${dest%/*}"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'set -euo pipefail\n'
    printf '# Generated metering wrapper for the a40 live leg; do not edit.\n'
    printf 'A40W_REAL=%q\n' "$real"
    printf 'A40W_BT=%q\n' "$bt"
    printf 'A40W_ATTEMPT=%q\n' "$n"
    printf 'A40W_USD=%q\n' "$usd"
    printf 'A40W_VERIFY=%q\n' "$verify"
    printf 'A40W_AD=%q\n' "$ad"
    printf 'A40W_COUNTER=%q\n' "$bt/execution/a40-attempt-$n-calls.txt"
    printf 'A40W_LEDGER=%q\n' "$bt/execution/a40-live/launches.tsv"
    declare -f a40_ledger_sum a40_launch_count
    cat <<'A40_WRAPPER_BODY'
LC_ALL=C
export LC_ALL

# Calls that are not print mode (version and auth probes) go to the real claude unchanged.
if [ "${1:-}" != "-p" ]; then exec "$A40W_REAL" "$@"; fi

mkdir -p "$A40W_AD/argv" "$A40W_AD/copies" "${A40W_LEDGER%/*}"

# A refused call sends nothing: one fixed neutral line on stderr, the reason goes to refusals.log.
a40w_refuse() { # <reason text>
  printf '%s\n' "$1" >>"$A40W_AD/refusals.log"
  echo "a40-live wrapper: request not sent (budget gate)" >&2
  exit 1
}

spent="$(a40_ledger_sum "$A40W_LEDGER")"
left="$(awk -v t="$A40W_USD" -v s="$spent" 'BEGIN {printf "%.4f", t - s}')"
if awk -v l="$left" 'BEGIN {exit !(l < 0.05)}'; then
  a40w_refuse "less than 0.05 USD left ($left of $A40W_USD, $spent spent)"
fi

# One request of the attempt; the gate text goes to its own log, never to the card stream.
btrc=0
btout="$("$A40W_VERIFY" budget-take "$A40W_BT" --key p40 --file "$A40W_COUNTER" 2>&1)" || btrc=$?
printf '%s\n' "$btout" >>"$A40W_AD/budget-take.log"
if [ "$btrc" != 0 ]; then
  a40w_refuse "$btout"
fi

launch=$(($(a40_launch_count "$A40W_LEDGER" "$A40W_ATTEMPT") + 1))
printf '%s\t%s\t%s\t-\t-\n' "$A40W_ATTEMPT" "$launch" "$left" >>"$A40W_LEDGER"
printf '%s\n' "$@" --no-session-persistence --max-budget-usd "$left" >"$A40W_AD/argv/$launch"

copy="$A40W_AD/copies/launch-$launch.jsonl"
set +e
"$A40W_REAL" "$@" --no-session-persistence --max-budget-usd "$left" | tee "$copy"
rc="${PIPESTATUS[0]}"
set -e

# The cost of the last result event of the copy; a launch without one keeps "-" and counts as its cap.
cost="$(jq -R -r 'fromjson? | select(type == "object" and .type == "result") | .total_cost_usd // empty' "$copy" 2>/dev/null | tail -n 1 || true)"
case "$cost" in
  '' | *[!0-9.eE+-]*) cost="-" ;;
esac
tmp="$A40W_LEDGER.tmp.$$"
awk -F'\t' -v OFS='\t' -v a="$A40W_ATTEMPT" -v l="$launch" -v c="$cost" -v e="$rc" \
  '$1 == a && $2 == l { $4 = c; $5 = e } { print }' "$A40W_LEDGER" >"$tmp"
mv "$tmp" "$A40W_LEDGER"
exit "$rc"
A40_WRAPPER_BODY
  } >"$dest"
  chmod 755 "$dest"
}

A40_CARDS="ABC-001-first ABC-002-second ABC-003-third"

# Source the script-local libraries: portable.sh first, then run-common.sh (it sources capabilities.sh itself).
a40_load_libs() {
  if [ ! -f "$WT/plugins/harness/lib/portable.sh" ] || [ ! -f "$WT/plugins/harness/lib/run-common.sh" ]; then
    a40_refuse "the script-local libraries are missing under $WT/plugins/harness/lib"
    return 1
  fi
  # shellcheck source=plugins/harness/lib/portable.sh
  # shellcheck disable=SC1091
  . "$WT/plugins/harness/lib/portable.sh"
  # shellcheck source=plugins/harness/lib/run-common.sh
  # shellcheck disable=SC1091
  . "$WT/plugins/harness/lib/run-common.sh"
}

# A tool the night needs on the nested PATH; an absent tool is a DEFERRED line and exit 3, never an install.
a40_probe_tool() { # <tool> <PATH value>
  if env PATH="$2" /bin/sh -c "command -v $1" >/dev/null 2>&1; then
    return 0
  fi
  printf 'DEFERRED (tool-absent:%s): %s\n' "$1" "$A40_CMD"
  echo "a40-live: $1 is absent on the nested PATH; nothing was run" >&2
  return 3
}

# Write the thin stub claude of the rehearsal. It runs the shared card-loop stub and adds claude_code_version
# to the system/init line (STUB_CCV sets the value, STUB_CCV=none leaves the key out, default: the version the
# shared stub reports). The shared stub path is baked in; every other setting comes from the environment.
a40_write_rehearsal_stub() { # <dest>
  local dest="$1"
  mkdir -p "${dest%/*}"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'set -euo pipefail\n'
    printf '# Generated thin stub of the a40 rehearsal; do not edit.\n'
    printf 'A40S_SHARED=%q\n' "$WT/tools/tests/fixtures/cards/bin/claude"
    cat <<'A40_STUB_BODY'
STUB_ROOT="${HARNESS_PROJECT_ROOT:-$PWD}"
export STUB_ROOT
{
  printf 'CLAUDE_CODE_AUTO_MODE_SERVER=%s\n' "${CLAUDE_CODE_AUTO_MODE_SERVER-unset}"
  printf 'CLAUDE_CODE_AUTO_MODE_MODEL=%s\n' "${CLAUDE_CODE_AUTO_MODE_MODEL-unset}"
} >>"${STUB_ENVLOG:-/dev/null}"
case "${1:-}" in
  --version | auth) exec "$A40S_SHARED" "$@" ;;
esac
ccv="${STUB_CCV:-}"
if [ -z "$ccv" ]; then
  ccv="$("$A40S_SHARED" --version | awk '{ print $1; exit }')"
fi
set +e
"$A40S_SHARED" "$@" | jq -R -r --unbuffered --arg v "$ccv" '
  (try fromjson catch null) as $o
  | if ($o | type) == "object" and $o.type == "system" and $o.subtype == "init" and $v != "none"
    then ($o + {claude_code_version: $v} | tojson)
    else . end'
rc="${PIPESTATUS[0]}"
set -e
exit "$rc"
A40_STUB_BODY
  } >"$dest"
  chmod 755 "$dest"
}

# Rehearsal set-up from repository files only: the thin stub, a copy of the fixture plugin root and defaults
# for the stub variables the caller left unset. Sets A40_RBIN (stub directory) and A40_RPLUGIN (plugin copy).
a40_prepare_rehearsal() { # <budget task dir>
  local bt="$1" fx="$WT/tools/tests/fixtures/cards"
  A40_RBIN="$bt/rehearsal-bin"
  A40_RPLUGIN="$bt/rehearsal-plugin"
  case "$A40_RPLUGIN/" in
    */.worktrees/*)
      a40_refuse "the rehearsal plugin copy would live under a .worktrees directory: $A40_RPLUGIN"
      return 1
      ;;
  esac
  mkdir -p "$A40_RBIN" "$A40_RPLUGIN" "$bt/rehearsal-scen" "$bt/rehearsal-pf" || return 1
  a40_write_rehearsal_stub "$A40_RBIN/claude" || return 1
  cp -R "$fx/plugin/bin" "$A40_RPLUGIN/bin" || return 1
  ln -s "$WT/plugins/harness/docs" "$A40_RPLUGIN/docs" || return 1
  ln -s "$WT/plugins/harness/packs" "$A40_RPLUGIN/packs" || return 1
  : "${STUB_LOG:=$bt/stub.log}"
  : "${STUB_SCEN:=$bt/rehearsal-scen}"
  : "${STUB_ENVLOG:=$bt/stub-env.log}"
  : "${STUB_PF_LOG:=$bt/pf.log}"
  : "${STUB_PF_DIR:=$bt/rehearsal-pf}"
  : "${STUB_NOTIFY_LOG:=$bt/notify.log}"
  : "${STUB_PBIN:=$WT/plugins/harness/bin}"
  : "${HARNESS_RUN_POLL_S:=1}"
  : "${HARNESS_RUN_KILL_GRACE_S:=2}"
  : "${HARNESS_RUN_RESULT_GRACE_S:=1}"
  : "${GIT_AUTHOR_NAME:=a40-live}"
  : "${GIT_AUTHOR_EMAIL:=a40-live@example.invalid}"
  : "${GIT_COMMITTER_NAME:=$GIT_AUTHOR_NAME}"
  : "${GIT_COMMITTER_EMAIL:=$GIT_AUTHOR_EMAIL}"
  export STUB_LOG STUB_SCEN STUB_ENVLOG STUB_PF_LOG STUB_PF_DIR STUB_NOTIFY_LOG STUB_PBIN
  export HARNESS_RUN_POLL_S HARNESS_RUN_KILL_GRACE_S HARNESS_RUN_RESULT_GRACE_S
  export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
}

# The environment of the nested night as an env command prefix in A40_NENV. The caller's HOME and every
# HARNESS_RUN_* variable are kept; the ambient loop and task variables are removed; the scrub variable is
# never set (removed when the caller has it).
a40_nested_env() { # <attempt dir> <nested PATH> <project>
  A40_NENV=(env
    -u WORKTREE -u TASK_DIR -u NIGHT_RUN -u HARNESS_NIGHT_PID -u HARNESS_BOARD_DIR
    -u HARNESS_CARDS_RUN_DIR -u HARNESS_CARDS_LANE -u HARNESS_CARDS_CLAIMS -u HARNESS_CARDS_UNTIL_EPOCH
    -u HARNESS_MAX_USD_PER_RUN -u HARNESS_PUSH -u HARNESS_PRE_VERIFY_CMD -u HARNESS_MAIN_BRANCH
    -u HARNESS_MERGE_INNER -u HARNESS_RUN_CLOCK_FILE -u HARNESS_FAKE_NOW -u CLAUDE_CODE_SUBPROCESS_ENV_SCRUB
    CLAUDE_CODE_AUTO_MODE_SERVER=0
    CLAUDE_CODE_AUTO_MODE_MODEL=claude-nonexistent-model-0
    "HARNESS_PROJECT_ROOT=$3"
    "HARNESS_HOME=$1/home"
    "HARNESS_DRIVER_DIRS=$1/empty-drivers"
    HARNESS_NOTIFY_OS=linux
    "HARNESS_SMOKE_CMD=test -f shared.txt"
    "HARNESS_CARD_TIMEOUT_S=${HARNESS_CARD_TIMEOUT_S:-1800}"
    "PATH=$2")
}

# The scratch project: a git repository like the card-loop tests build (branch main, one commit, the five
# exclude lines), an initialised board with the three cards, and the capability file of the scratch data
# directory. A failing step is a refusal before any request.
a40_prepare_project() { # <attempt dir> <plugin root for doctor write>
  local ad="$1" proot="$2" p="$1/project" pbin="$WT/plugins/harness/bin" id
  mkdir -p "$p" "$ad/home" "$ad/empty-drivers" "$ad/cards" || return 1
  git -C "$p" init -q || return 1
  git -C "$p" symbolic-ref HEAD refs/heads/main || return 1
  printf 'base\n' >"$p/shared.txt"
  git -C "$p" add shared.txt || return 1
  GIT_AUTHOR_NAME="${GIT_AUTHOR_NAME:-a40-live}" GIT_AUTHOR_EMAIL="${GIT_AUTHOR_EMAIL:-a40-live@example.invalid}" \
    GIT_COMMITTER_NAME="${GIT_COMMITTER_NAME:-a40-live}" GIT_COMMITTER_EMAIL="${GIT_COMMITTER_EMAIL:-a40-live@example.invalid}" \
    git -C "$p" commit -q -m "initial" || return 1
  printf '.tasks/\n.worktrees/\n.night/\nboard/\n.harness/\n' >>"$p/.git/info/exclude"
  "${A40_NENV[@]}" bash "$pbin/harness-board" init >/dev/null || { a40_refuse "harness-board init failed"; return 1; }
  for id in $A40_CARDS; do
    printf '# %s\n\nCreate one small text file named note-%s.txt that holds one line of text, then finish.\n' "$id" "$id" >"$ad/cards/$id.md"
    "${A40_NENV[@]}" bash "$pbin/harness-board" add shell "$id" "Card $id" --body-file "$ad/cards/$id.md" >/dev/null ||
      { a40_refuse "harness-board add failed for $id"; return 1; }
  done
  if ! (cd "$pbin" && "${A40_NENV[@]}" bash "$pbin/harness-doctor" write --plugin-root "$proot" --project-root "$p") >"$ad/doctor.out" 2>&1; then
    a40_refuse "harness-doctor write failed in the scratch data directory: $(head -c 300 "$ad/doctor.out" | tr '\n' ' ')"
    return 1
  fi
  return 0
}

a40_say() { # <line> ; one line of the report
  printf '%s\n' "$*" >>"$A40_RPT"
}

# PASS, FAIL or DEFERRED for one check-night run; a no-result warning is a failure (fail closed).
a40_verdict() { # <exit code> <output>
  case "$1" in
    0)
      case "$2" in
        *NIGHT-WARN*) echo FAIL ;;
        *) echo PASS ;;
      esac
      ;;
    3) echo DEFERRED ;;
    *) echo FAIL ;;
  esac
}

# The stream base names (without .NNN.stdout.jsonl[.zst]) of a run directory, one per line.
a40_stream_bases() { # <run dir>
  local f
  for f in "$1"/card-*.[0-9][0-9][0-9].stdout.jsonl "$1"/card-*.[0-9][0-9][0-9].stdout.jsonl.zst; do
    [ -e "$f" ] || continue
    printf '%s\n' "${f%.[0-9][0-9][0-9].stdout.jsonl*}"
  done | sort -u
}

# claude_code_version of the first system/init line of a launch file (plain or sealed); empty when absent.
a40_stream_version() { # <launch file>
  rc_stream_cat "$1" 2>/dev/null | jq -Rnr 'first(inputs | fromjson? | select(type == "object" and .type == "system" and .subtype == "init") | .claude_code_version // empty)' 2>/dev/null || true
}

# "<sum of numeric costs> <rows without a numeric cost>" over every row of the ledger.
a40_ledger_stats() { # <ledger>
  if [ ! -f "$1" ]; then printf '%.6f 0\n' 0; return 0; fi
  awk -F'\t' '
    BEGIN { num = "^[0-9]*[.]?[0-9]+([eE][-+]?[0-9]+)?$" }
    { if ($4 ~ num) s += $4; else u++ }
    END { printf "%.6f %d\n", s + 0, u + 0 }
  ' "$1"
}

# Judge the night: the checker streams and argv, the version of every launch against the pin list, the request
# limits and the budget gate. Writes the pinned report to <attempt dir>/report.txt and returns 0 (all pass),
# 1 (a check failed) or 3 (a checker is DEFERRED and nothing failed).
a40_judge() { # <attempt dir> <night exit> <plugin root of the pin list>
  local ad="$1" nrc="$2" proot="$3" project="$1/project" n="$A40_ATTEMPT"
  local cn="$WT/tools/tests/fixtures/night/check-night"
  local ledger="$A40_BT/execution/a40-live/launches.tsv" counter="$A40_BT/execution/a40-attempt-$A40_ATTEMPT-calls.txt"
  local bad=0 def=0 cnt=0 d rd="" target out rc verdict b f ver pinned vfail=0 vcount=0
  local count kfiles rows stats cost unk spent req_ok id status
  A40_RPT="$ad/report.txt"
  : >"$A40_RPT"

  a40_say "NIGHT-EXIT $nrc"
  if [ "$nrc" != 0 ]; then bad=1; fi
  for d in "$project"/.night/*/; do
    if [ -d "$d" ]; then
      cnt=$((cnt + 1))
      rd="${d%/}"
    fi
  done
  case "$cnt" in
    0) a40_say "RUN-DIR none" ;;
    1) a40_say "RUN-DIR $rd" ;;
    *) a40_say "RUN-DIR several ($cnt)" ;;
  esac

  target="$project/.night"
  if [ "$cnt" = 1 ]; then target="$rd"; fi
  rc=0
  out="$(bash "$cn" streams "$target" 2>&1)" || rc=$?
  verdict="$(a40_verdict "$rc" "$out")"
  case "$verdict" in FAIL) bad=1 ;; DEFERRED) def=1 ;; esac
  a40_say "CHECK streams: $verdict"
  a40_say "$out"

  rc=0
  out="$(bash "$cn" argv "$ad"/argv/* 2>&1)" || rc=$?
  verdict="$(a40_verdict "$rc" "$out")"
  case "$verdict" in FAIL) bad=1 ;; DEFERRED) def=1 ;; esac
  a40_say "CHECK argv: $verdict"
  a40_say "$out"

  if [ "$cnt" = 1 ]; then
    while IFS= read -r b; do
      [ -n "$b" ] || continue
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        vcount=$((vcount + 1))
        ver="$(a40_stream_version "$f")"
        pinned=no
        if [ -n "$ver" ] && cap_cli_pinned "$proot" "$ver (Claude Code)" >/dev/null 2>&1; then pinned=yes; fi
        if [ "$pinned" != yes ]; then vfail=1; fi
        a40_say "VERSION ${f##*/}: ${ver:-missing} pinned=$pinned"
      done <<EOF
$(rc_launch_files "$b" 2>/dev/null)
EOF
    done <<EOF
$(a40_stream_bases "$rd")
EOF
  fi

  count=0
  if [ -f "$counter" ]; then count="$(awk 'END { print NR }' "$counter")"; fi
  kfiles="$(a40_count f "$A40_BT"/execution/a40-attempt-*-calls.txt)"
  rows="$(a40_launch_count "$ledger" "$n")"
  stats="$(a40_ledger_stats "$ledger")"
  cost="${stats% *}"
  unk="${stats#* }"
  spent="$(a40_ledger_sum "$ledger")"
  a40_say "REQUESTS attempt=$n count=$count p40=$A40_P40 attempts=$kfiles/$A40_ATTEMPTS cost=$cost usd40=$A40_USD unknown-cost-launches=$unk"

  if [ "$vcount" -ge 1 ] && [ "$vfail" = 0 ]; then
    a40_say "CHECK version: PASS"
  else
    bad=1
    a40_say "CHECK version: FAIL"
  fi

  req_ok=1
  if [ "$rows" -lt 1 ] || [ "$count" -lt 1 ] || [ "$count" -gt "$A40_P40" ] || [ "$kfiles" -gt "$A40_ATTEMPTS" ] || [ "$unk" -gt 0 ]; then req_ok=0; fi
  if ! awk -v a="$spent" -v b="$A40_USD" 'BEGIN { exit !(a <= b) }'; then req_ok=0; fi
  if [ "$req_ok" = 1 ]; then
    a40_say "CHECK requests: PASS"
  else
    bad=1
    a40_say "CHECK requests: FAIL"
  fi

  rc=0
  out="$(bash "$WT/plugins/harness/bin/harness-verify" budget "$A40_BT" 2>&1)" || rc=$?
  if [ "$rc" = 0 ]; then
    a40_say "CHECK budget: PASS"
  else
    bad=1
    a40_say "CHECK budget: FAIL"
  fi
  a40_say "$out"

  for id in $A40_CARDS; do
    status="$("${A40_NENV[@]}" bash "$WT/plugins/harness/bin/harness-board" show "$id" 2>/dev/null | awk -F': *' '/^status:/ { print $2; exit }' || true)"
    a40_say "CARD $id: ${status:-unknown}"
  done

  if [ "$bad" != 0 ]; then
    a40_say "RESULT FAIL"
    return 1
  fi
  if [ "$def" != 0 ]; then
    a40_say "RESULT DEFERRED"
    return 3
  fi
  a40_say "RESULT PASS"
  return 0
}

# The attempt itself: tool probes, the dollar gate, the wrapper, the scratch project, the nested night and the
# judgement. Errexit is off while this runs under a40_run_attempt, so every step checks its own status.
a40_attempt() {
  local ad n="$A40_ATTEMPT" nested_path real="" left spent ledger project proot nrc=0 jrc=0
  a40_load_libs || return 1
  ad="$A40_BT/execution/a40-live/attempt-$n"
  nested_path="$ad/wrapper:$PATH"
  if [ "$A40_REHEARSE" = 1 ]; then nested_path="$nested_path:$WT/tools/tests/fixtures/cards/bin"; fi
  a40_probe_tool srt "$nested_path" || return $?
  if [ "$A40_REHEARSE" != 1 ]; then
    a40_probe_tool claude "$PATH" || return $?
    real="$(command -v claude)"
  fi

  ledger="$A40_BT/execution/a40-live/launches.tsv"
  spent="$(a40_ledger_sum "$ledger")"
  left="$(awk -v t="$A40_USD" -v s="$spent" 'BEGIN { printf "%.4f", t - s }')"
  if awk -v l="$left" 'BEGIN { exit !(l < 0.05) }'; then
    a40_refuse "less than 0.05 USD left ($left of $A40_USD, $spent spent)"
    return 1
  fi

  if [ -e "$ad" ]; then mv "$ad" "$ad.prev.$(date +%s)" || return 1; fi
  mkdir -p "$ad/argv" "$ad/copies" || return 1
  project="$ad/project"
  if [ "$A40_REHEARSE" = 1 ]; then
    a40_prepare_rehearsal "$A40_BT" || return 1
    real="$A40_RBIN/claude"
    proot="$A40_RPLUGIN"
  else
    proot="$A40_PLUGIN_ROOT"
  fi
  a40_write_wrapper "$ad/wrapper/claude" "$real" "$A40_BT" "$n" "$A40_USD" "$WT/plugins/harness/bin/harness-verify" "$ad" || return 1
  a40_nested_env "$ad" "$nested_path" "$project"
  a40_prepare_project "$ad" "$proot" || return 1

  (cd "$project" && "${A40_NENV[@]}" bash "$WT/plugins/harness/bin/harness-run" --cards --lanes 1 --max-cards 3 --max-usd "$left" \
    --model sonnet --plugin-root "$proot" --plugin-dir "$proot") >"$ad/night.out" 2>&1 </dev/null || nrc=$?

  a40_judge "$ad" "$nrc" "$proot" || jrc=$?
  cat "$A40_RPT"
  if [ "$A40_REHEARSE" = 1 ]; then cat "$A40_RPT" >>"$A40_PT/execution/a40-rehearsal.log"; fi
  return "$jrc"
}

# Run the attempt and, in rehearsal mode, end the rehearsal log with the pass or fail line. The attempt
# directory is never deleted: the streams are the only record.
a40_run_attempt() {
  local rc=0 log
  a40_attempt || rc=$?
  if [ "$A40_REHEARSE" = 1 ]; then
    log="$A40_PT/execution/a40-rehearsal.log"
    mkdir -p "${log%/*}"
    if [ "$rc" = 0 ]; then
      printf '%s\n' "REHEARSAL-PASS" >>"$log"
    else
      printf '%s\n' "REHEARSAL-FAIL" >>"$log"
    fi
  fi
  return "$rc"
}

a40_main() {
  local task_dir="" plugin_root="" rehearse=0 pt pr real_pr bt k n log
  while [ $# -gt 0 ]; do
    case "$1" in
      --task-dir | --plugin-root)
        if [ $# -lt 2 ] || [ -z "$2" ]; then a40_usage "missing value for $1"; return 2; fi
        case "$2" in
          --*) a40_usage "missing value for $1"; return 2 ;;
        esac
        if [ "$1" = --task-dir ]; then task_dir="$2"; else plugin_root="$2"; fi
        shift 2
        ;;
      --rehearse) rehearse=1; shift ;;
      *) a40_usage "unknown option: $1"; return 2 ;;
    esac
  done
  if [ -z "$task_dir" ] || [ -z "$plugin_root" ]; then a40_usage "--task-dir and --plugin-root are required"; return 2; fi

  # 2. secret paths, refused before anything is read
  if a40_secret_path "$task_dir"; then a40_refuse "--task-dir names a secret path"; return 1; fi
  if a40_secret_path "$plugin_root"; then a40_refuse "--plugin-root names a secret path"; return 1; fi

  # 3. directories
  if [ ! -d "$task_dir" ]; then a40_refuse "--task-dir is not an existing directory: $task_dir"; return 1; fi
  case "$plugin_root" in
    /*) ;;
    *) a40_refuse "--plugin-root is not an absolute path: $plugin_root"; return 1 ;;
  esac
  if [ ! -d "$plugin_root" ]; then a40_refuse "--plugin-root is not an existing directory: $plugin_root"; return 1; fi
  pt="$(cd "$task_dir" && pwd -P)"
  real_pr="$(cd "$plugin_root" && pwd -P)"
  if a40_secret_path "$pt" || a40_secret_path "$real_pr"; then a40_refuse "a resolved path names a secret path"; return 1; fi

  # 4. the plugin build must not live under a worktree
  case "$real_pr/" in
    */.worktrees/*) a40_refuse "--plugin-root resolves under a .worktrees directory: $real_pr"; return 1 ;;
  esac
  pr="$real_pr"

  # 5. tools
  if ! command -v jq >/dev/null 2>&1; then
    printf 'DEFERRED (tool-absent:jq): %s\n' "$(a40_command "$task_dir" "$plugin_root" "$rehearse")"
    echo "a40-live: jq is absent; nothing was run" >&2
    return 3
  fi

  # 6. the owner line
  if ! a40_find_owner_line "$pt/research/answers.md"; then
    printf 'DEFERRED (owner-consent): %s\n' "$(a40_command "$task_dir" "$plugin_root" "$rehearse")"
    echo "a40-live: refused: $pt/research/answers.md has no line starting with LIVE-CLAUDE-CALLS:; no request is allowed" >&2
    return 1
  fi
  if ! a40_parse_numbers "$A40_LINE"; then
    printf 'DEFERRED (owner-consent): %s\n' "$(a40_command "$task_dir" "$plugin_root" "$rehearse")"
    echo "a40-live: refused: the LIVE-CLAUDE-CALLS line says none or lacks a positive p40, attempts40 or usd40; no request is allowed" >&2
    return 1
  fi
  printf 'OWNER-LINE: %s\n' "$A40_LINE"

  # 7. attempt number; the budget task dir is the project dir (live) or a fresh rehearsal dir
  if [ "$rehearse" = 1 ]; then
    k=$(($(a40_count d "$pt"/execution/a40-live/rehearsal-*) + 1))
    bt="$pt/execution/a40-live/rehearsal-$k"
  else
    bt="$pt"
  fi
  n=$(($(a40_count f "$bt"/execution/a40-attempt-*-calls.txt) + 1))
  if [ "$n" -gt "$A40_ATTEMPTS" ]; then
    a40_refuse "attempt $n is beyond attempts40=$A40_ATTEMPTS"
    return 1
  fi

  # 8. the rehearsal gate (live attempt 1) or the rehearsal scratch directory
  if [ "$rehearse" = 1 ]; then
    mkdir -p "$pt/execution/a40-live"
    if ! mkdir "$bt"; then a40_refuse "cannot create $bt"; return 1; fi
    mkdir -p "$bt/research" "$bt/execution"
    printf '%s\n' "$A40_LINE" >"$bt/research/answers.md"
  elif [ "$n" = 1 ]; then
    log="$pt/execution/a40-rehearsal.log"
    if [ ! -f "$log" ] || [ "$(tail -n 1 "$log")" != "REHEARSAL-PASS" ]; then
      a40_refuse "no rehearsal pass line in $log"
      return 1
    fi
  fi

  # 9. the budget file
  mkdir -p "$bt/execution"
  a40_budget_file "$bt" "$A40_ATTEMPTS" "$A40_P40" || return 1

  printf 'ATTEMPT %s of %s\n' "$n" "$A40_ATTEMPTS"
  export A40_PT="$pt" A40_BT="$bt" A40_PLUGIN_ROOT="$pr" A40_REHEARSE="$rehearse" A40_ATTEMPT="$n"
  A40_CMD="$(a40_command "$task_dir" "$plugin_root" "$rehearse")"
  export A40_CMD
  a40_run_attempt
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then a40_main "$@"; fi
