#!/usr/bin/env bash
set -euo pipefail
# The card loop of the unattended driver (`harness-run --cards`): takes the next ready card from the board,
# runs it unattended with `claude -p "/harness:run-card <ID> --unattended"`, checks that it merged under the
# merge lock, smoke-tests main while the lock is still held, and reverts exactly that merge when the smoke run
# is red (only while HEAD is still that merge). Lanes, a time window, caps and a report. harness-run executes
# this file; it can also be sourced (the functions are then available and nothing runs).
#
# Usage (through harness-run, which passes its original arguments):
#   harness-run --cards [--until HH:MM] [--lane NAME] [--lanes N] [--max-cards N] [--max-usd N]
#                       [--allow-unbudgeted] [--dry-run] [--plugin-root R] [--plugin-dir DIR] [--model M]
#                       [--board-dir DIR]
#
# Run directory: <project root>/.night/<date>/ with report.md, cards.txt (every card taken), done.txt
# (cards merged with a green or skipped smoke run), spent.tsv, STOP (the owner creates it to stop all lanes), STOPPED
# (a lane wrote it for a stop that concerns every lane), smoke-<card>.log and one stream file per card
# launch, card-<id>.<NNN>.stdout.jsonl, sealed to card-<id>.<NNN>.stdout.jsonl.zst after the card is processed.
# Rollback of a whole night: the tag night-start-YYYYMMDD, created in the project repository at the start
# of a real run (never by a dry run), points at main before the first merge. A clean run leaves no record ref of main
# (see Git of a card).
# Direction: before the RUN end line the direction sections of an approved direction are appended to report.md
# (`harness-direction report`), together with the direction-diffs.diff that a direction review left in the run
# directory; a failing call adds a `NOTE direction:` line and keeps its stderr in direction.err there.
#
# Recovery, before anything else: a card whose state.json says done with a merge (merge.to, merge.main) that the
# recorded main branch contains and has not reverted is finished from that record, with no preflight and no session.
# Under the merge lock (waited for up to HARNESS_MERGE_LOCK_TIMEOUT) the smoke run happens only while HEAD is still
# that merge; a main branch that moved past it, with HARNESS_SMOKE_CMD set, reports `SMOKE <id>: skipped (the main
# branch moved past the recorded merge)`. A red smoke run is handled as after a session. Otherwise the card becomes
# done, with `DONE <id>: already merged <from>..<to>; finished from the recorded state with no session`; nothing is
# pushed. Without the lock the card is left as it is, with a NOTE line. The check of the record of main (see Git of a
# card) runs before and after a recovery smoke run too, and a start with a record that differs from main starts no
# lane and launches nothing.
#
# Per card: preflight (stage prepare, or stage build when the recorded state is `planned`) BEFORE the launch;
# a refusal means no launch, the card becomes `blocked`, the cause goes to report.md and the failed-card
# counter is untouched. The card session gets the plugin dir of the loop (--plugin-dir, or the plugin root) and its
# data directory (HARNESS_HOME). A session whose own preflight is refused (no turn ran) blocks the card with that
# message and is not counted as a failed card.
# Continuation: a launch that exits 0 with the card unfinished (not done, not merged, not parked, not blocked) while
# its stream shows work that was still running (rc_cut_work) is continued in the same session with --resume and the
# same prompt and flags, at most HARNESS_RUN_RESUME_MAX times per card, unless a STOP or STOPPED file exists or the
# USD cap is reached. Each continuation reports `RESUME <id>: the session ended its turn with work still running;
# continuing the same session (<n> of <max>)`, writes its own launch stream and gets a fresh card timeout; it
# ignores the --until window. The cost of the card is counted once, the largest total_cost_usd of its launches. A
# card whose work is still cut after the last continuation fails with `FAILED <id>: work was still running when the
# session ended, after <n> continuation(s), exit <rc>`.
# Owner gate: an unfinished card whose PARKED.md grew, or that the session itself moved to `blocked`, is parked: it
# is `blocked` and not counted as a failed card. A new `inbox <id>` or `PERMISSION-DENIED:` line in PARKED.md keeps
# `BLOCKED <id>: a blocking question went to the inbox; the run continues`; any other park reports
# `BLOCKED <id>: parked at an owner gate; the run continues`.
# After the launch: classifier of lib/run-common.sh; a merge recorded in state.json
# (merge.to) is smoke-tested under the merge lock (the card ran harness-merge with NIGHT_RUN=1, which kept
# the lock for this runner) and reverted with `git revert -m 1` of exactly that merge commit when red.
# When HEAD is no longer that merge, or the revert fails, nothing is reverted: the board note says so and adds
# what the check of the record of main reports (the commits main holds beyond the merge, by id and subject).
# After a green smoke run and an ok card, the worktree that state.json records is removed with git worktree remove
# (no force flag) when it lies under <project root>/.worktrees; refusals and keeps are `WORKTREE <id>:` lines in report.md and never change the card outcome.
# After the worktree removal the same step prunes the card's execution/scratch with `harness-state prune --scratch <task dir> --apply` (all sizes) and reports a `SCRATCH <id>:` line; a red or skipped smoke run keeps the scratch.
# A card that failed is moved to `blocked` with the cause, so it is not retried by the next run on its own.
# Result linger: the grace of HARNESS_RUN_RESULT_GRACE_S runs only while the stream is final (the last turn-level
# event is a result and no background task is listed); a silent stream after a closed turn that still lists a task
# is stopped by the stuck timer and counts as linger too. An unfinished, not parked card stopped for linger is
# `blocked` with its own report line, is not counted as a failed card and is not launched again.
# Stops: window over (--until), no ready cards while no other lane has a card in flight (an idle lane waits
# HARNESS_RUN_WAIT_S between picks as long as a running card may still make others ready; the in-flight set is
# read before the pick, so the pick that ends a lane began after the set was seen empty), USD cap
# (--max-usd or HARNESS_MAX_USD_PER_RUN, summed over every lane), usage limit, authentication expiry,
# 2 consecutive failed cards per lane, smoke red, max cards, a STOP file. Fail closed: a real run needs a cap
# or --allow-unbudgeted.
# Every card launch carries the output of the shared launch check of lib/run-common.sh: --settings with the
# built settings value (every card launch also carries the two web allow rules WebSearch and WebFetch in it),
# --add-dir with the data directory, --permission-prompts none (nobody can approve a
# prompt) and --permission-mode dontAsk. HARNESS_RUN_PERMISSION_MODE unset or empty means dontAsk; any other
# value is refused with exit 2. The launch check (pinned claude version, srt on PATH, the scrub variable, the
# template auto-allow, a plugin dir outside .worktrees) runs before the first launch and again before every
# launch; a refusal starts no card. A permission denial recorded in a card stream parks the card: one
# PARKED.md entry per distinct tool and family, the card is blocked and the run continues.
# Every card runs as leader of its own session and process group (h_exec_session), so $! is the group id; a
# stop (STOP file, init failure, result linger, stuck, card timeout) sends TERM to the group, waits
# HARNESS_RUN_KILL_GRACE_S seconds, then KILL (h_stop_group); a process still alive afterwards, including one
# that left the group with a new session, becomes a `SURVIVOR <card>: pid=<pid> ppid=<ppid> pgid=<pgid>` line
# in report.md and is never killed; a card that ends by itself is not swept.
# Git of a card: the session is sandboxed and cannot write .git/worktrees or the main checkout. The preflight before the
# launch creates the worktree (--ensure-isolation), and `harness-card-git serve` runs next to the card and answers its
# commit and merge requests outside the sandbox (channel card-<id>.<NNN>.git, log card-<id>.<NNN>.git.log). Before the
# first launch and before every card `harness-card-git check` refuses a project in which a card could edit what git
# runs (exit 2 before the first launch, a stop of every lane later). HARNESS_PRE_VERIFY_CMD is refused for the same
# reason: it would run project files outside the sandbox before the merge; use HARNESS_SMOKE_CMD.
# Record of main (git projects with a main branch; the ref that cg_record_ref of lib/card-git.sh names): where the loop
# left main. It is created at the start of a run (or of a lane), moved only by a recorded merge or the revert of one,
# and removed by a run that ends with main where it says. Main is compared with it after every session, after every
# smoke run, after a refused push and at the end of the run; harness-merge compares it before a merge and a push. On a
# difference the card is parked (blocked, not failed), the commits are reported by id and subject as `STRAY <main>:`
# lines, every lane stops, nothing is reverted or pushed and the loop never moves main back. After checking the commits
# the owner accepts them with the `git update-ref` command of the report.
# Exit codes: 0 finished (window, no ready cards, max cards, STOP), 1 stopped on failure (failed cards,
# smoke red, USD cap, lane busy, unexplained commits on main found by a lane or by the check at the end of the run,
# the merge lock not obtained for a check), 2 usage, 20 usage limit, 21 authentication expired.
#
# Environment: HARNESS_PROJECT_ROOT, HARNESS_SMOKE_CMD (run in the project root after every merge; unset
# means the smoke run is skipped and the report says so), HARNESS_SMOKE_TIMEOUT_S (1800), HARNESS_PUSH=1 (push
# main after a green smoke run; never otherwise), HARNESS_CARD_TIMEOUT_S (21600, 0 = none), HARNESS_RUN_POLL_S,
# HARNESS_RUN_STUCK_MIN, HARNESS_RUN_KILL_GRACE_S, HARNESS_RUN_RESULT_GRACE_S, HARNESS_RUN_PERMISSION_MODE
# (dontAsk; any other value is refused), HARNESS_RUN_WAIT_S (30), HARNESS_RUN_CLOCK_FILE (test clock),
# HARNESS_MAX_USD_PER_RUN, HARNESS_RUN_RESUME_MAX (2; continuations of one card, 0 = none),
# HARNESS_MERGE_LOCK_TIMEOUT (the wait for the merge lock, of a card merge and of a recovery; when the owner sets
# none and HARNESS_SMOKE_CMD is set, the loop sets (lanes - 1) x HARNESS_SMOKE_TIMEOUT_S + 1800; else 1800).

CARDS_SELF="${BASH_SOURCE[0]}"
CARDS_HERE="${CARDS_SELF%/*}"
[ "$CARDS_HERE" != "$CARDS_SELF" ] || CARDS_HERE=.
CARDS_HERE="$(cd "$CARDS_HERE" && pwd -P)"
CARDS_FILE="$CARDS_HERE/${CARDS_SELF##*/}"
SELF_ROOT="$(cd "$CARDS_HERE/.." && pwd -P)"
# shellcheck source=plugins/harness/lib/portable.sh
# shellcheck disable=SC1091
. "$SELF_ROOT/lib/portable.sh"
# shellcheck source=plugins/harness/lib/lock.sh
# shellcheck disable=SC1091
. "$SELF_ROOT/lib/lock.sh"
# shellcheck source=plugins/harness/lib/run-common.sh
# shellcheck disable=SC1091
. "$SELF_ROOT/lib/run-common.sh"
# shellcheck source=plugins/harness/lib/card-git.sh
# shellcheck disable=SC1091
. "$SELF_ROOT/lib/card-git.sh"

cards_die() {
  echo "harness-run --cards: $*" >&2
  exit 2
}

cards_usage() {
  awk '/^# Usage/{f=1} /^#$/{f=0} f{sub(/^# ?/,""); print}' "$CARDS_FILE"
}

# cards_fmt EPOCH FORMAT: local time of an epoch (strftime format).
cards_fmt() {
  python3 -I -c 'import sys, time; print(time.strftime(sys.argv[2], time.localtime(int(sys.argv[1]))))' "$1" "$2"
}

# cards_sod EPOCH: local seconds since midnight.
cards_sod() {
  python3 -I -c 'import sys, time; t = time.localtime(int(sys.argv[1])); print(t.tm_hour * 3600 + t.tm_min * 60 + t.tm_sec)' "$1"
}

CARD_ID_RE='^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$'
# the record of main: RECORD_MAIN and MERGE_LOCK stay empty outside its scope (cards_record_scope)
RECORD_MAIN="" RECORD_DETAIL="" RECORD_READY=no MERGE_LOCK="" CARDS_LOCK_TOOK=no

# ---------------------------------------------------------------- options

OPT_UNTIL="" OPT_LANE="" OPT_LANES=1 OPT_MAX_CARDS="" OPT_MAX_USD="" OPT_UNBUDGETED=no OPT_DRY=no
OPT_PLUGIN_ROOT="" OPT_PLUGIN_DIR="" OPT_MODEL=sonnet OPT_BOARD_DIR="" BOARD_ABS=""
CARD_OUT=""

cards_parse() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --cards) shift ;;
      -h | --help) cards_usage; exit 0 ;;
      --until) [ $# -ge 2 ] || cards_die "--until needs HH:MM"; OPT_UNTIL="$2"; shift 2 ;;
      --lane) [ $# -ge 2 ] || cards_die "--lane needs a name"; OPT_LANE="$2"; shift 2 ;;
      --lanes) [ $# -ge 2 ] || cards_die "--lanes needs a number"; OPT_LANES="$2"; shift 2 ;;
      --max-cards) [ $# -ge 2 ] || cards_die "--max-cards needs a number"; OPT_MAX_CARDS="$2"; shift 2 ;;
      --max-usd) [ $# -ge 2 ] || cards_die "--max-usd needs a value"; OPT_MAX_USD="$2"; shift 2 ;;
      --allow-unbudgeted) OPT_UNBUDGETED=yes; shift ;;
      --dry-run) OPT_DRY=yes; shift ;;
      --plugin-root) [ $# -ge 2 ] || cards_die "--plugin-root needs a value"; OPT_PLUGIN_ROOT="$2"; shift 2 ;;
      --plugin-dir) [ $# -ge 2 ] || cards_die "--plugin-dir needs a value"; OPT_PLUGIN_DIR="$2"; shift 2 ;;
      --model) [ $# -ge 2 ] || cards_die "--model needs a value"; OPT_MODEL="$2"; shift 2 ;;
      --board-dir) [ $# -ge 2 ] || cards_die "--board-dir needs a value"; OPT_BOARD_DIR="$2"; shift 2 ;;
      *) cards_die "unknown argument: $1" ;;
    esac
  done
  if [ -n "$OPT_UNTIL" ]; then
    [[ $OPT_UNTIL =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || cards_die "--until must be HH:MM (24 hour clock)"
  fi
  if [ -n "$OPT_LANE" ]; then
    [[ $OPT_LANE =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || cards_die "--lane has unsafe characters"
  fi
  [[ $OPT_LANES =~ ^[1-8]$ ]] || cards_die "--lanes must be a number from 1 to 8"
  if [ -n "$OPT_MAX_CARDS" ]; then
    [[ $OPT_MAX_CARDS =~ ^[1-9][0-9]*$ ]] || cards_die "--max-cards must be a positive whole number"
  fi
  [[ $OPT_MODEL =~ ^[A-Za-z0-9._:-]+$ ]] || cards_die "--model has unsafe characters"
  if [ -n "$OPT_PLUGIN_DIR" ]; then
    [ -d "$OPT_PLUGIN_DIR" ] || cards_die "--plugin-dir is not a directory"
  fi
  MAX_USD="${OPT_MAX_USD:-${HARNESS_MAX_USD_PER_RUN:-}}"
  if [ -n "$MAX_USD" ]; then
    rc_usd_valid "$MAX_USD" || cards_die "the USD cap must be a positive number"
  elif [ "$OPT_UNBUDGETED" != yes ] && [ "$OPT_DRY" != yes ]; then
    cards_die "refusing to start without a spending cap: pass --max-usd N or set HARNESS_MAX_USD_PER_RUN, or pass --allow-unbudgeted"
  fi
  PLUGIN_ROOT="$SELF_ROOT"
  if [ -n "$OPT_PLUGIN_ROOT" ]; then
    [ -d "$OPT_PLUGIN_ROOT/bin" ] || cards_die "--plugin-root has no bin directory"
    PLUGIN_ROOT="$(cd "$OPT_PLUGIN_ROOT" && pwd -P)"
  fi
  CARD_PLUGIN_DIR="${OPT_PLUGIN_DIR:-$PLUGIN_ROOT}"
  PBIN="$SELF_ROOT/bin"
  PF_BIN="$PLUGIN_ROOT/bin"
  # shellcheck disable=SC2034 # read by the sourced run-common.sh
  RC_BIN_DIR="$PBIN"
  POLL_S="${HARNESS_RUN_POLL_S:-5}"
  STUCK_MINUTES="${HARNESS_RUN_STUCK_MIN:-90}"
  KILL_GRACE="${HARNESS_RUN_KILL_GRACE_S:-60}"
  RESULT_GRACE="${HARNESS_RUN_RESULT_GRACE_S:-20}"
  CARD_TIMEOUT="${HARNESS_CARD_TIMEOUT_S:-21600}"
  SMOKE_TIMEOUT="${HARNESS_SMOKE_TIMEOUT_S:-1800}"
  WAIT_S="${HARNESS_RUN_WAIT_S:-30}"
  RESUME_MAX="${HARNESS_RUN_RESUME_MAX:-2}"
  local v
  for v in "$POLL_S" "$STUCK_MINUTES" "$KILL_GRACE" "$RESULT_GRACE" "$CARD_TIMEOUT" "$SMOKE_TIMEOUT" "$WAIT_S" "$RESUME_MAX"; do
    case "$v" in '' | *[!0-9]*) cards_die "a HARNESS_* timing or count setting is not a whole number" ;; esac
  done
  [ "$POLL_S" -gt 0 ] || cards_die "HARNESS_RUN_POLL_S must be positive"
  [ "$WAIT_S" -gt 0 ] || cards_die "HARNESS_RUN_WAIT_S must be positive"
  # the merge of a card waits while each other lane holds the lock for its smoke run; 1800 s cover the rest of that
  # hold. An owner's value is kept.
  if [ -n "${HARNESS_SMOKE_CMD:-}" ] && [ -z "${HARNESS_MERGE_LOCK_TIMEOUT:-}" ]; then
    export HARNESS_MERGE_LOCK_TIMEOUT=$(((OPT_LANES - 1) * 10#$SMOKE_TIMEOUT + 1800))
  fi
  # unset or empty means dontAsk; any other value is refused (the guard prints `launch refused: ...`), also in the dry run
  rc__guard_mode || exit 2
  PERM_MODE="$RC_MODE"
  BOARD=("$PBIN/harness-board")
  BOARD_ABS=""
  if [ -n "$OPT_BOARD_DIR" ]; then
    BOARD[${#BOARD[@]}]=--board-dir
    BOARD[${#BOARD[@]}]="$OPT_BOARD_DIR"
    BOARD_ABS="$(cd "$OPT_BOARD_DIR" 2>/dev/null && pwd -P)" || cards_die "--board-dir is not a directory"
  fi
}

# ---------------------------------------------------------------- board helpers

board_status() {
  "${BOARD[@]}" show "$1" 2>/dev/null | awk -F': *' '/^status:/ { print $2; exit }' || true
}

# list_candidates: ready cards, one per line. The board's own choice first (it may be an invalid id, the
# caller checks), then the other ready cards in id order, so lanes never need the same card.
list_candidates() {
  local first rc=0 listing line lane id st deps d ok dst shown ctype
  first="$("${BOARD[@]}" next ${OPT_LANE:+"$OPT_LANE"} 2>/dev/null)" || rc=$?
  if [ "$rc" = 0 ] && [ -n "$first" ]; then
    # the board never returns a decision card here; a decision id is dropped all the same
    ctype="$("${BOARD[@]}" show "$first" 2>/dev/null | awk -F': *' '/^type:/ { print $2; exit }' || true)"
    if [ "$ctype" = decision ]; then first=""; else printf '%s\n' "$first"; fi
  fi
  [ "$rc" = 0 ] || [ "$rc" = 3 ] || return 0
  listing="$("${BOARD[@]}" list 2>/dev/null)" || return 0
  while IFS= read -r line; do
    IFS=' ' read -r lane id st _ <<<"$line"
    [ -n "$st" ] || continue
    [ "$lane" != _modules ] || continue
    if [ -n "$OPT_LANE" ] && [ "$lane" != "$OPT_LANE" ]; then continue; fi
    case "$st" in new | planning | critique | implementation | testing) ;; *) continue ;; esac
    [[ $id =~ $CARD_ID_RE ]] || continue
    [ "$id" != "$first" ] || continue
    shown="$("${BOARD[@]}" show "$id" 2>/dev/null || true)"
    ctype="$(printf '%s\n' "$shown" | awk -F': *' '/^type:/ { print $2; exit }' || true)"
    [ "$ctype" != decision ] || continue
    deps="$(printf '%s\n' "$shown" | awk -F': *' '/^deps:/ { print $2; exit }' || true)"
    ok=yes
    for d in $(printf '%s' "$deps" | tr ',' ' '); do
      dst="$(printf '%s\n' "$listing" | awk -v d="$d" '$2 == d { print $3; exit }')"
      # shellcheck disable=SC1010 # done is a value, not the keyword
      [ "$dst" = done ] || ok=no
    done
    if [ "$ok" = yes ]; then printf '%s\n' "$id"; fi
  done <<EOF
$listing
EOF
}

# board_finish ID: steps a merged card forward to done, one status at a time (the board allows no skips).
board_finish() {
  local id="$1" st nxt n=0
  while [ "$n" -lt 6 ]; do
    n=$((n + 1))
    st="$(board_status "$id")"
    # shellcheck disable=SC1010 # done is a value, not the keyword
    case "$st" in
      new) nxt=planning ;;
      planning) nxt=critique ;;
      critique) nxt=implementation ;;
      implementation) nxt=testing ;;
      testing) nxt=done ;;
      *) return 0 ;;
    esac
    if ! "${BOARD[@]}" move "$id" "$nxt" --note "night run: merged, smoke green" >/dev/null 2>&1; then
      report "NOTE $id: the board refused the move $st -> $nxt; the card stays $st"
      return 0
    fi
  done
}

board_block() { # ID NOTE
  "${BOARD[@]}" move "$1" blocked --note "$2" >/dev/null 2>&1 || report "NOTE $1: the board refused to block the card"
}

# ---------------------------------------------------------------- run directory, report, accounting

report() {
  printf '%s\n' "$*" >>"$REPORT"
  rc_log "$*"
}

spent_total() {
  if [ -s "$RUN_DIR/spent.tsv" ]; then awk -F'\t' '{ s += $2 } END { printf "%.6f", s }' "$RUN_DIR/spent.tsv"; else printf '0'; fi
}

state_get() { "$PBIN/harness-state" get "$ROOT/.tasks/$1" "$2" 2>/dev/null || true; }

# set_window: HH:MM today (local time), or tomorrow when that moment already passed at the start.
set_window() {
  UNTIL_EPOCH=""
  [ -n "$OPT_UNTIL" ] || return 0
  local now sod target hh mm
  now="$(rc_now)"
  sod="$(cards_sod "$now")"
  hh="${OPT_UNTIL%%:*}"
  mm="${OPT_UNTIL##*:}"
  target=$((now - sod + 10#$hh * 3600 + 10#$mm * 60))
  if [ "$target" -le "$now" ]; then target=$((target + 86400)); fi
  UNTIL_EPOCH="$target"
}

resolve_root() {
  ROOT="$("$PBIN/harness-root" --cwd "$PWD")" || cards_die "no usable project root"
}

# ---------------------------------------------------------------- dry run: prints, creates nothing

cards_dry_run() {
  local day id st stage ensure n=0 limit shown
  day="$(cards_fmt "$(rc_now)" %Y-%m-%d)"
  echo "PLAN card-loop root=$ROOT lanes=$OPT_LANES lane=${OPT_LANE:-any} model=$OPT_MODEL"
  if [ -n "$OPT_UNTIL" ]; then echo "PLAN window: until $OPT_UNTIL local time"; else echo "PLAN window: none"; fi
  echo "PLAN max cards: ${OPT_MAX_CARDS:-unlimited}"
  if [ -n "$MAX_USD" ]; then
    echo "PLAN cap: max_usd=$MAX_USD (summed over every lane)"
  elif [ "$OPT_UNBUDGETED" = yes ]; then
    echo "PLAN cap: unbudgeted (--allow-unbudgeted)"
  else
    echo "PLAN cap: none; a real run refuses to start without --max-usd, HARNESS_MAX_USD_PER_RUN or --allow-unbudgeted"
  fi
  echo "PLAN run dir: $ROOT/.night/$day (not created by a dry run)"
  echo "PLAN rollback tag: night-start-$(printf '%s' "$day" | tr -d -) (created at the start of a real run when absent)"
  echo "PLAN smoke: ${HARNESS_SMOKE_CMD:-none (the report will say the smoke run was skipped)}"
  if [ "${HARNESS_PUSH:-}" = 1 ]; then echo "PLAN push: main is pushed after a green smoke run"; else echo "PLAN push: never (set HARNESS_PUSH=1 to allow it)"; fi
  echo "PLAN permission mode: $PERM_MODE (every launch carries --permission-prompts none --permission-mode $PERM_MODE)"
  echo "PLAN launch check: the launch check and the --settings and --add-dir values are produced at launch time and are not run now"
  echo "PLAN stops: window over, no ready cards and none in flight (idle lanes wait ${WAIT_S}s between picks), USD cap, usage limit, authentication expiry, 2 consecutive failed cards per lane, smoke red, max cards, STOP file"
  limit="${OPT_MAX_CARDS:-5}"
  shown=0
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    if [ "$shown" -ge "$limit" ]; then break; fi
    if ! [[ $id =~ $CARD_ID_RE ]]; then
      echo "PLAN card $id: rejected (not a task id); nothing would run for it"
      continue
    fi
    shown=$((shown + 1))
    st="$(state_get "$id" status)"
    stage=prepare
    ensure=" --ensure-isolation"
    if [ "$st" = planned ]; then stage=build; ensure=""; fi
    echo "PLAN card $id: preflight (not run now): $PF_BIN/harness-preflight --stage $stage --task $id --plugin-root $PLUGIN_ROOT$ensure"
    echo "PLAN card $id: launch (not run now): claude -p \"/harness:run-card $id --unattended\" --plugin-dir $CARD_PLUGIN_DIR --model $OPT_MODEL --settings <built at launch> --add-dir <data dir> --permission-prompts none --permission-mode $PERM_MODE"
  done <<EOF
$(list_candidates)
EOF
  if [ "$shown" -eq 0 ]; then echo "PLAN no ready card on the board"; fi
  n=$shown
  echo "PLAN cards listed: $n"
}

# ---------------------------------------------------------------- picking and claiming

claim() { # ID
  mkdir "$CLAIMS/$1" 2>/dev/null || return 1
  printf '%s\n' "$1" >>"$RUN_DIR/cards.txt"
  # marked in flight under the pick lock, so an idle lane never sees the card neither ready nor in flight
  : >"$INFLIGHT/$1"
}

# In-flight markers: one empty file per card a lane is working on. An idle lane keeps waiting while any
# exists, because a running card may still make its dependants ready.
inflight_clear() { # ID
  rm -f "$INFLIGHT/$1"
}
inflight_any() {
  local f
  for f in "$INFLIGHT"/*; do
    if [ -e "$f" ]; then return 0; fi
  done
  return 1
}

reject_once() { # ID
  if [ -f "$RUN_DIR/rejected.txt" ] && grep -qxF -- "$1" "$RUN_DIR/rejected.txt"; then return 0; fi
  printf '%s\n' "$1" >>"$RUN_DIR/rejected.txt"
  report "REJECTED card '$1': not a valid task id, nothing was run for it (fix the card id on the board)"
}

# pick_card: prints the claimed card id; exit 3 when there is none. Runs under the pick lock.
pick_card() {
  local id
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    if ! [[ $id =~ $CARD_ID_RE ]]; then
      reject_once "$id"
      continue
    fi
    if claim "$id"; then
      printf '%s\n' "$id"
      return 0
    fi
  done <<EOF
$(list_candidates)
EOF
  return 3
}

# ---------------------------------------------------------------- the record of main

# Every function here does nothing and returns 0 while RECORD_MAIN is empty. The loop runs with errexit off, so each
# status is checked where it matters.

# cards_record_scope: sets RECORD_MAIN and MERGE_LOCK in a git project with a main branch.
cards_record_scope() {
  local main common
  RECORD_MAIN="" MERGE_LOCK=""
  git_repo || return 0
  main="$(cg_main_branch "$ROOT")" || return 0
  common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)" \
    || cards_die "the git directory of the project cannot be resolved"
  RECORD_MAIN="$main"
  MERGE_LOCK="$common/harness/locks/merge.lock"
}

# cards_merge_lock: takes the merge lock unless this process holds it already; returns the status of h_lock_acquire.
cards_merge_lock() {
  local rc=0
  CARDS_LOCK_TOOK=no
  [ -n "$RECORD_MAIN" ] || return 0
  [ "$(h_lock_holder "$MERGE_LOCK")" != "$$" ] || return 0
  mkdir -p "${MERGE_LOCK%/*}" || return 1
  h_lock_acquire "$MERGE_LOCK" "${HARNESS_MERGE_LOCK_TIMEOUT:-1800}" || rc=$?
  if [ "$rc" = 0 ]; then CARDS_LOCK_TOOK=yes; fi
  return "$rc"
}

# cards_merge_release: releases the merge lock only when the last cards_merge_lock took it.
cards_merge_release() {
  [ "$CARDS_LOCK_TOOK" = yes ] || return 0
  h_lock_release "$MERGE_LOCK"
}

# cards_record_ensure: creates the record at the current main when there is none; 75 without the merge lock.
cards_record_ensure() {
  local ref head rc=0
  [ -n "$RECORD_MAIN" ] || return 0
  ref="$(cg_record_ref "$RECORD_MAIN")"
  if git -C "$ROOT" rev-parse --verify --quiet "$ref" >/dev/null 2>&1; then
    RECORD_READY=yes
    return 0
  fi
  cards_merge_lock || return 75
  if ! git -C "$ROOT" rev-parse --verify --quiet "$ref" >/dev/null 2>&1; then
    head="$(git -C "$ROOT" rev-parse --verify --quiet "refs/heads/$RECORD_MAIN")" || rc=1
    # the empty old value means: only when the ref is absent
    if [ "$rc" = 0 ]; then git -C "$ROOT" update-ref "$ref" "$head" "" >/dev/null 2>&1 || rc=1; fi
  fi
  cards_merge_release
  if [ "$rc" = 0 ]; then RECORD_READY=yes; fi
  return "$rc"
}

# cards_record_check: the code of cg_record_check (1 differs, 2 no record), its detail lines in RECORD_DETAIL.
cards_record_check() {
  local rc=0
  RECORD_DETAIL=""
  [ -n "$RECORD_MAIN" ] || return 0
  RECORD_DETAIL="$(cg_record_check "$ROOT" "$RECORD_MAIN")" || rc=$?
  if [ "$rc" = 2 ]; then
    RECORD_DETAIL="the record of the card loop, $(cg_record_ref "$RECORD_MAIN"), is missing"
  fi
  return "$rc"
}

# cards_report_stray: reports RECORD_DETAIL and the accept command, and keeps a copy for the check at the end of the run.
cards_report_stray() {
  local line
  [ -n "$RECORD_MAIN" ] || return 0
  while IFS= read -r line; do
    report "STRAY $RECORD_MAIN: $line"
  done <<EOF
$RECORD_DETAIL
EOF
  report "STRAY $RECORD_MAIN: after checking the commits, accept them with: git -C $ROOT update-ref $(cg_record_ref "$RECORD_MAIN") refs/heads/$RECORD_MAIN"
  printf '%s\n' "$RECORD_DETAIL" >"$RUN_DIR/stray.txt"
}

# cards_park_stray ID: parks the card (not failed) and stops every lane. Nothing is smoked, reverted, pushed or removed.
cards_park_stray() {
  local id="$1"
  [ -n "$RECORD_MAIN" ] || return 0
  if [ "$(board_status "$id")" != blocked ]; then
    board_block "$id" "night run: main holds commits no recorded merge explains"
  fi
  BLOCKED_COUNT=$((BLOCKED_COUNT + 1))
  report "BLOCKED $id: main is not where the loop left it; nothing more is merged or pushed and the run stops"
  cards_report_stray
  rc_notify parked
  h_lock_release "$MERGE_LOCK" || true
  STOP_NOW="unexplained commits on $RECORD_MAIN"
  STOP_RC=1
  STOP_GLOBAL=yes
}

# cards_main_guard ID: 0 = main is where the loop left it, 1 = the caller returns at once.
cards_main_guard() {
  local id="$1" rc=0
  [ -n "$RECORD_MAIN" ] || return 0
  if cards_record_check; then return 0; fi
  # another lane may be between its merge and its record update: judge again under the merge lock
  if ! cards_merge_lock; then
    report "NOTE $id: the merge lock was not obtained; main was not judged and nothing is pushed"
    STOP_NOW="merge lock not obtained"
    STOP_RC=1
    return 1
  fi
  cards_record_check || rc=$?
  cards_merge_release
  [ "$rc" != 0 ] || return 0
  cards_park_stray "$id"
  return 1
}

# cards_record_start: at the start of a run; returns 1 when no lane may start.
cards_record_start() {
  local rc=0
  [ -n "$RECORD_MAIN" ] || return 0
  if ! cards_record_ensure; then
    report "NOTE record: the merge lock was not obtained; the record of main is not created yet"
    return 0
  fi
  if cards_record_check; then return 0; fi
  if ! cards_merge_lock; then
    report "NOTE record: the merge lock was not obtained; main was not judged and no lane is started"
    return 1
  fi
  cards_record_check || rc=$?
  cards_merge_release
  [ "$rc" != 0 ] || return 0
  report "STOP: main is not where the loop left it; no lane is started"
  cards_report_stray
  return 1
}

# cards_record_drop: at the end of a run; removes the record when main is where it says, else returns 1 and keeps it.
cards_record_drop() {
  local ref old rc=0
  [ -n "$RECORD_MAIN" ] || return 0
  ref="$(cg_record_ref "$RECORD_MAIN")"
  # a run that never had a record has nothing to judge
  if [ "$RECORD_READY" != yes ] && ! git -C "$ROOT" rev-parse --verify --quiet "$ref" >/dev/null 2>&1; then
    return 0
  fi
  if ! cards_merge_lock; then
    report "NOTE record: the merge lock was not obtained; main was not judged and the record is kept"
    return 0
  fi
  cards_record_check || rc=$?
  if [ "$rc" = 0 ]; then
    old="$(git -C "$ROOT" rev-parse --verify --quiet "$ref")"
    if [ -z "$old" ] || ! git -C "$ROOT" update-ref -d "$ref" "$old" >/dev/null 2>&1; then
      report "NOTE record: the record of main could not be removed; it is kept"
    fi
    cards_merge_release
    return 0
  fi
  cards_merge_release
  report "STOP: main is not where the loop left it"
  # a lane that reported the same finding already printed the commits
  if [ "$RECORD_DETAIL" != "$(cat "$RUN_DIR/stray.txt" 2>/dev/null || true)" ]; then cards_report_stray; fi
  return 1
}

# ---------------------------------------------------------------- one card

# stop_card ID PGID: stops the process group of a card (TERM, grace, KILL) and reports every survivor.
stop_card() {
  local id="$1" pgid="$2" out line rc=0
  out="$(h_stop_group "$pgid" "$KILL_GRACE")" || rc=$?
  if [ "$rc" != 0 ]; then
    report "NOTE $id: the group stop was refused (exit $rc); the card process may still run"
  fi
  while IFS= read -r line; do
    case "$line" in
      'survivor pid='*) report "SURVIVOR $id: ${line#survivor } (still alive after the group stop; not killed)" ;;
    esac
  done <<EOF
$out
EOF
  return 0
}

# git_repo: true when the project is a git repository with a commit (otherwise the cards run in place, without git).
git_repo() { git -C "$ROOT" rev-parse --verify --quiet HEAD >/dev/null 2>&1; }

# card_git_check: the refusals of harness-card-git check, printed as `launch refused: ...`; returns 2 on a refusal.
card_git_check() {
  local out args=(check --root "$ROOT" --writable "$RC_DATA_DIR" --tool-dir "$SELF_ROOT" --tool-dir "$PLUGIN_ROOT")
  git_repo || return 0
  if [ -n "${HARNESS_PRE_VERIFY_CMD:-}" ]; then
    rc__guard_refuse "HARNESS_PRE_VERIFY_CMD is set; before a merge it would run project files outside the sandbox (unset it, HARNESS_SMOKE_CMD checks main after the merge)"
    return $?
  fi
  if ! out="$("$PBIN/harness-card-git" "${args[@]}" 2>&1)"; then
    rc__guard_refuse "${out#harness-card-git: }"
    return $?
  fi
}

# card_git_start ID: starts the git helper of a card and waits for its first sign of life; sets GIT_PID and GIT_CHAN.
card_git_start() {
  local n=0
  GIT_PID="" GIT_CHAN=""
  git_repo || return 0
  GIT_CHAN="${CARD_OUT%.stdout.jsonl}.git"
  # the merge of a project card finds its card file only with the board of this run
  local benv=()
  if [ -n "$BOARD_ABS" ]; then benv=(HARNESS_BOARD_DIR="$BOARD_ABS"); fi
  env ${benv[@]+"${benv[@]}"} "$PBIN/harness-card-git" serve --root "$ROOT" --task "$1" --channel "$GIT_CHAN" --night-pid "$$" --grace "$KILL_GRACE" \
    >"$GIT_CHAN.log" 2>&1 </dev/null &
  GIT_PID=$!
  while [ ! -e "$GIT_CHAN/alive" ]; do
    n=$((n + 1))
    if [ "$n" -gt 200 ] || ! kill -0 "$GIT_PID" 2>/dev/null; then
      card_git_stop
      return 1
    fi
    /bin/sleep 0.1 # a real wait for a real process, whatever `sleep` is on PATH
  done
}

# card_git_stop: ends the git helper; a commit or merge that is running gets the kill grace to finish.
card_git_stop() {
  [ -n "${GIT_PID:-}" ] || return 0
  kill -TERM "$GIT_PID" 2>/dev/null || true
  wait "$GIT_PID" 2>/dev/null || true
  GIT_PID=""
}

# launch_card ID [RESUME_SID]: runs claude and watches it, the stream goes to CARD_OUT (named by process_card); sets
# CARD_RC, END_REASON, INIT_FAIL, CARD_SID. With RESUME_SID the launch continues that session.
launch_card() {
  local id="$1" resume="${2:-}" out err pid now start last hb=0 stopping=0 res_polls=0 size last_size=-1 turn=open ic cause sid gerr="" grc=0
  out="$CARD_OUT"
  err="$RUN_DIR/card-$id.stderr.txt"
  LAUNCH_REFUSED=""
  rc_launch_guard "$PLUGIN_ROOT" "$ROOT" "$CARD_PLUGIN_DIR" 2>"$RUN_DIR/guard-$id.err" || grc=$?
  if [ "$grc" != 0 ]; then
    gerr="$(head -n 1 "$RUN_DIR/guard-$id.err" 2>/dev/null || true)"
    LAUNCH_REFUSED="${gerr:-launch refused: the launch check failed (exit $grc)}"
    END_REASON=""
    INIT_FAIL=""
    CARD_RC=0
    INIT_OK=0
    CARD_SID=""
    rc_log "launch refused for card $id"
    return 0
  fi
  CMD=(claude -p "/harness:run-card $id --unattended")
  if [ -n "$resume" ]; then
    CMD[${#CMD[@]}]=--resume
    CMD[${#CMD[@]}]="$resume"
  fi
  CMD[${#CMD[@]}]=--plugin-dir
  CMD[${#CMD[@]}]="$CARD_PLUGIN_DIR"
  CMD[${#CMD[@]}]=--model
  CMD[${#CMD[@]}]="$OPT_MODEL"
  rc_launch_args card 2>"$RUN_DIR/guard-$id.err" || grc=$?
  if [ "$grc" != 0 ]; then
    gerr="$(head -n 1 "$RUN_DIR/guard-$id.err" 2>/dev/null || true)"
    LAUNCH_REFUSED="${gerr:-launch refused: the launch check failed (exit $grc)}"
    END_REASON=""
    INIT_FAIL=""
    CARD_RC=0
    INIT_OK=0
    CARD_SID=""
    rc_log "launch refused for card $id"
    return 0
  fi
  CMD[${#CMD[@]}]=--output-format
  CMD[${#CMD[@]}]=stream-json
  CMD[${#CMD[@]}]=--verbose
  END_REASON=""
  INIT_FAIL=""
  CARD_RC=0
  INIT_OK=0
  if ! card_git_start "$id"; then
    LAUNCH_REFUSED="launch refused: the git helper of the card did not start: $(tail -n 1 "$GIT_CHAN.log" 2>/dev/null || true)"
    CARD_SID=""
    return 0
  fi
  start="$(rc_now)"
  rc_log "launch card $id"
  (
    cd "$ROOT"
    if [ -n "$BOARD_ABS" ]; then export HARNESS_BOARD_DIR="$BOARD_ABS"; fi
    # the session reads the capability file of the data directory the loop granted with --add-dir
    export HARNESS_HOME="$RC_DATA_DIR"
    if [ -n "$GIT_CHAN" ]; then export HARNESS_CARD_GIT="$GIT_CHAN"; fi
    NIGHT_RUN=1 HARNESS_NIGHT_PID="$$" h_exec_session "${CMD[@]}"
  ) >>"$out" 2>"$err" </dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    sleep "$POLL_S"
    kill -0 "$pid" 2>/dev/null || break
    now="$(rc_now)"
    hb=$((hb + POLL_S))
    if [ "$stopping" = 0 ] && { [ -e "$RUN_DIR/STOP" ] || [ -e "$RUN_DIR/STOPPED" ]; }; then
      stopping=1
      END_REASON=stop
      stop_card "$id" "$pid"
      continue
    fi
    if [ "$INIT_OK" = 0 ] && [ "$stopping" = 0 ]; then
      ic=0
      cause="$(rc_init_check "$out")" || ic=$?
      case "$ic" in
        0) INIT_OK=1 ;;
        1) ;;
        *)
          stopping=1
          END_REASON=init
          INIT_FAIL="$cause"
          stop_card "$id" "$pid"
          continue
          ;;
      esac
    fi
    # The stream is read again only when it grew. The poll that sees new output restarts the grace and does not
    # count itself, so a session that exits right after its result is not stopped for linger.
    if [ "$stopping" = 0 ]; then
      size="$(rc_fsize "$out")"
      if [ "$size" != "$last_size" ]; then
        last_size="$size"
        res_polls=0
        turn="$(rc_turn_state "$out")"
      elif [ "$turn" = final ]; then
        res_polls=$((res_polls + 1))
        if [ $((res_polls * POLL_S)) -ge "$RESULT_GRACE" ]; then
          stopping=1
          END_REASON=result-linger
          stop_card "$id" "$pid"
          continue
        fi
      fi
    fi
    if [ "$stopping" = 0 ]; then
      last="$(h_mtime "$out" 2>/dev/null || echo "$now")"
      if [ $((now - last)) -gt $((STUCK_MINUTES * 60)) ]; then
        stopping=1
        # silent after a closed turn is linger, silent inside a turn is stuck
        END_REASON=result-linger
        if [ "$turn" = open ]; then END_REASON=stuck; fi
        stop_card "$id" "$pid"
        continue
      fi
    fi
    if [ "$stopping" = 0 ] && [ "$CARD_TIMEOUT" -gt 0 ] && [ $((now - start)) -gt "$CARD_TIMEOUT" ]; then
      stopping=1
      END_REASON=card-timeout
      stop_card "$id" "$pid"
      continue
    fi
  done
  wait "$pid" || CARD_RC=$?
  card_git_stop
  if [ "$INIT_OK" = 0 ] && [ -z "$INIT_FAIL" ]; then
    ic=0
    cause="$(rc_init_check "$out")" || ic=$?
    case "$ic" in 2 | 3) INIT_FAIL="$cause" ;; esac
  fi
  sid="$(rc_session_id "$out")"
  CARD_SID="$sid"
}

# account_card ID COST: adds the cost of the card to spent.tsv and the shared usage file; nothing when COST is empty.
account_card() {
  local id="$1" cost="${2:-}"
  [ -n "$cost" ] || return 0
  printf '%s\t%s\n' "$id" "$cost" >>"$RUN_DIR/spent.tsv"
  rc_usage_append "$ROOT/.harness/usage.tsv" "$id" run-card "${CARD_SID:-}" "$cost"
  rc_log "cost of card $id: $cost USD, run total $(spent_total)"
}

# seal_card_stream ID: seals the launch file of the card just processed once, after the last reader;
# a failed or deferred seal keeps the plain file, adds a NOTE line and never changes the card outcome.
seal_card_stream() {
  local id="$1" out rc=0
  [ -n "$CARD_OUT" ] || return 0
  [ -f "$CARD_OUT" ] || return 0
  out="$(rc_seal "$CARD_OUT" 2>&1)" || rc=$?
  if [ "$rc" = 0 ]; then
    rc_log "sealed stream of card $id: $out"
  else
    report "NOTE $id: the stream was not sealed, the plain file was kept: $out"
  fi
  CARD_OUT=""
  return 0
}

# smoke_and_revert ID FROM TO: sets SMOKE_RESULT to green or red (a red run reverts the merge when it can); the
# merge lock is held by this runner and released by the caller.
# SMOKE_RAN is yes only when the smoke command ran and exited 0 (a skipped run leaves it no).
# SMOKE_REVERTED is yes only when the revert of the merge succeeded.
smoke_and_revert() {
  local id="$1" from="$2" to="$3" log="$RUN_DIR/smoke-$1.log" rc=0 head
  SMOKE_RAN=no
  SMOKE_REVERTED=no
  if [ -z "${HARNESS_SMOKE_CMD:-}" ]; then
    report "SMOKE $id: skipped (HARNESS_SMOKE_CMD is not set)"
    SMOKE_RESULT=green
    return 0
  fi
  (cd "$ROOT" && h_timeout "$SMOKE_TIMEOUT" bash -c "$HARNESS_SMOKE_CMD") >"$log" 2>&1 </dev/null || rc=$?
  if [ "$rc" = 0 ]; then
    report "SMOKE $id: green (log smoke-$id.log)"
    SMOKE_RAN=yes
    SMOKE_RESULT=green
    return 0
  fi
  SMOKE_RESULT=red
  report "SMOKE $id: RED (exit $rc, log smoke-$id.log); reverting exactly the merge $to"
  head="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"
  if [ "$head" != "$to" ]; then
    report "REVERT $id: NOT DONE, the main branch is at $head and not at the merge $to; the owner must look at it (rollback tag: night-start-*)"
    return 0
  fi
  if git -C "$ROOT" revert -m 1 --no-edit "$to" >>"$log" 2>&1; then
    SMOKE_REVERTED=yes
    report "REVERT $id: done, main was $to before the revert (the merge started from $from)"
    # the record follows the revert only when the revert sits directly on the merge
    if [ -n "$RECORD_MAIN" ] && [ "$(git -C "$ROOT" rev-parse "refs/heads/$RECORD_MAIN^" 2>/dev/null)" = "$to" ]; then
      head="$(git -C "$ROOT" rev-parse "refs/heads/$RECORD_MAIN" 2>/dev/null)"
      cg_record_advance "$ROOT" "$RECORD_MAIN" "$to" "$head" \
        || report "NOTE $id: the record of main was not moved to the revert"
    fi
  else
    git -C "$ROOT" revert --abort >/dev/null 2>&1 || true
    report "REVERT $id: FAILED, the owner must revert $to by hand (rollback tag: night-start-*)"
  fi
}

# remove_card_worktree ID: after a green smoke run of a merged card, remove its worktree with git worktree remove and no force flag; every outcome is a WORKTREE report line and the function always returns 0
remove_card_worktree() {
  local id="$1" wt wtroot real gd out rc=0
  if [ "${SMOKE_RAN:-no}" != yes ]; then
    report "WORKTREE $id: kept, no smoke run was configured"
    return 0
  fi
  wt="$(state_get "$id" worktree)"
  if [ -z "$wt" ] || [ "$wt" = null ]; then
    report "WORKTREE $id: REFUSED, state.json records no worktree path"
    return 0
  fi
  case "$wt" in
    /*) ;;
    *) wt="$ROOT/$wt" ;;
  esac
  if [ ! -d "$ROOT/.worktrees" ]; then
    report "WORKTREE $id: REFUSED, $ROOT/.worktrees does not exist"
    return 0
  fi
  wtroot="$(h_realpath "$ROOT/.worktrees")"
  real="$(h_realpath "$wt" 2>/dev/null)" || real=""
  if [ -z "$real" ]; then
    report "WORKTREE $id: REFUSED, the recorded path cannot be resolved: $wt"
    return 0
  fi
  case "$real" in
    "$wtroot"/?*) ;;
    *) report "WORKTREE $id: REFUSED, $real is not under $wtroot"; return 0 ;;
  esac
  if [ ! -d "$real" ]; then
    report "WORKTREE $id: kept, the worktree path is already gone: $real"
    return 0
  fi
  # the git directory comes from the repository, not from the file .git in the worktree, which the card can edit
  gd="$(cg_wt_gitdir "$ROOT" "$real")" || gd=""
  if [ -z "$gd" ]; then
    report "WORKTREE $id: kept, it is not a registered worktree of the project: $real"
    return 0
  fi
  if [ -n "$(git --git-dir="$gd" --work-tree="$real" -C "$real" status --porcelain --ignore-submodules=all 2>/dev/null)" ]; then
    report "WORKTREE $id: kept, the worktree has uncommitted changes: $real"
    return 0
  fi
  out="$(git -C "$ROOT" worktree remove "$real" 2>&1)" || rc=$?
  if [ "$rc" = 0 ]; then
    report "WORKTREE $id: removed $real"
  else
    report "WORKTREE $id: kept, git refused: $(cg_error_line "$out")"
  fi
  return 0
}

# clean_card_scratch ID: after a green smoke run of a merged card, prune the files of its execution/scratch with harness-state prune (all sizes); every outcome is a SCRATCH report line and the function always returns 0
clean_card_scratch() {
  local id="$1" out="" rc=0 n total
  if [ "${SMOKE_RAN:-no}" != yes ]; then
    report "SCRATCH $id: kept, no smoke run was configured"
    return 0
  fi
  out="$("$PBIN/harness-state" prune --scratch "$ROOT/.tasks/$id" --apply --min-bytes -1 2>&1)" || rc=$?
  printf '%s\n' "$out" >"$RUN_DIR/scratch-$id.log" 2>/dev/null || true
  if [ "$rc" = 0 ]; then
    n="$(printf '%s\n' "$out" | grep -c '^removed ' || true)"
    total="$(printf '%s\n' "$out" | awk '$1 == "total" { print $2; exit }')"
    report "SCRATCH $id: pruned $n file(s), ${total:-0} bytes, listing in scratch-$id.log"
  else
    report "SCRATCH $id: kept, harness-state prune exited $rc: ${out%%$'\n'*}"
  fi
  return 0
}

unlock_merge() {
  HARNESS_NIGHT_PID="$$" "$PBIN/harness-merge" --unlock --root "$ROOT" >/dev/null 2>&1 || true
}

card_failed() { # ID REASON
  CONSEC=$((CONSEC + 1))
  FAILED_COUNT=$((FAILED_COUNT + 1))
  report "FAILED $1: $2"
  board_block "$1" "night run: failed: $2"
  rc_notify failed
}

# park_card_denials ID TASK_DIR: parks the permission denials recorded in the stream CARD_OUT of the card into
# the PARKED.md of the card (one entry per distinct tool and family) and reports them. Never fails the card loop.
park_card_denials() {
  local id="$1" td="$2" recs="" rrc=0 n=0
  recs="$(rc_denials "$CARD_OUT" 2>/dev/null)" || rrc=$?
  if [ "$rrc" != 0 ]; then
    report "NOTE $id: the permission denials of the stream could not be read (code $rrc); nothing was parked"
    return 0
  fi
  if [ -z "$recs" ]; then return 0; fi
  n="$(printf '%s\n' "$recs" | grep -c . || true)"
  mkdir -p "$td/execution/unattended"
  # the subshell keeps the card loop's own UD (the run directory) intact: rc_park_append writes $UD/PARKED.md
  ( UD="$td/execution/unattended"; rc_park_denials run-card "$CARD_OUT" >/dev/null ) || {
    report "NOTE $id: the permission denials could not be parked (code $?)"
    return 0
  }
  report "DENIED $id: $n permission denial(s) parked in $td/execution/unattended/PARKED.md"
  return 0
}

# smoke_red_stop ID: after a red smoke run: block the card and stop every lane. The board note says reverted only
# when the revert succeeded.
smoke_red_stop() {
  local note="night run: smoke red, the merge was reverted" detail
  if [ "$SMOKE_REVERTED" != yes ]; then
    note="night run: smoke red, the merge was not reverted"
    # read under the merge lock, so no other lane has moved main; the status is non-zero when main differs
    if ! cards_record_check; then
      detail="${RECORD_DETAIL//$'\n'/; }"
      note="$note; check of main: $detail"
    fi
  fi
  unlock_merge
  board_block "$1" "$note"
  SMOKE_RED=$((SMOKE_RED + 1))
  STOP_NOW="smoke red after card $1"
  STOP_RC=1
  STOP_GLOBAL=yes
  rc_notify failed
}

# recorded_merge ID: prints `<from> <to>` and returns 0 when state.json says done with a merge that the recorded main
# branch contains and has not reverted; returns 1 otherwise.
recorded_merge() {
  local id="$1" st from to main messages
  st="$(state_get "$id" status)"
  # shellcheck disable=SC1010 # done is a value, not the keyword
  [ "$st" = done ] || return 1
  from="$(state_get "$id" merge.from)"
  to="$(state_get "$id" merge.to)"
  main="$(state_get "$id" merge.main)"
  if [ -z "$to" ] || [ "$to" = null ] || [ -z "$main" ] || [ "$main" = null ]; then return 1; fi
  git -C "$ROOT" merge-base --is-ancestor "$to" "$main" >/dev/null 2>&1 || return 1
  messages="$(git -C "$ROOT" log --format=%B "$to..$main" 2>/dev/null)" || return 1
  case "$messages" in *"This reverts commit ${to:0:7}"*) return 1 ;; esac
  printf '%s %s\n' "${from:-unknown}" "$to"
}

# finish_merged ID FROM TO: finishes an already merged card with no session, under the merge lock.
finish_merged() {
  local id="$1" from="$2" to="$3" locks head lrc=0
  locks="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)/harness/locks"
  mkdir -p "$locks"
  h_lock_acquire "$locks/merge.lock" "${HARNESS_MERGE_LOCK_TIMEOUT:-1800}" || lrc=$?
  if [ "$lrc" != 0 ]; then
    report "NOTE $id: the merge lock was not obtained; the merged card is left unfinished"
    return 0
  fi
  SMOKE_RESULT=green
  # a record that still cannot be created is caught by the guard: no record, no smoke run
  if [ "$RECORD_READY" != yes ]; then cards_record_ensure || true; fi
  # the smoke command must never execute an unexplained commit
  if ! cards_main_guard "$id"; then return 0; fi
  head="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"
  # a smoke run on a later HEAD would judge, and could revert, more than this card
  if [ -n "${HARNESS_SMOKE_CMD:-}" ] && [ "$head" != "$to" ]; then
    report "SMOKE $id: skipped (the main branch moved past the recorded merge)"
  else
    smoke_and_revert "$id" "$from" "$to"
    if [ "$SMOKE_RESULT" = red ]; then
      smoke_red_stop "$id"
      return 0
    fi
  fi
  if ! cards_main_guard "$id"; then return 0; fi
  remove_card_worktree "$id"
  clean_card_scratch "$id"
  unlock_merge
  board_finish "$id"
  printf '%s\n' "$id" >>"$RUN_DIR/done.txt"
  DONE_COUNT=$((DONE_COUNT + 1))
  CONSEC=0
  report "DONE $id: already merged $from..$to; finished from the recorded state with no session"
  # shellcheck disable=SC1010 # done is a value, not the keyword
  rc_notify done
}

# process_card ID: sets STOP_NOW (empty or a reason) and STOP_RC.
process_card() {
  local id="$1" td pf_stage ensure st prc=0 msg before_merge size_before size_after grew pd class line to from merged=no lf
  local cut=no resumes=0 resume_sid="" cost card_cost="" gate added note recorded
  CARD_OUT=""
  SMOKE_RAN=no
  td="$ROOT/.tasks/$id"
  if ! msg="$(card_git_check 2>&1)"; then
    report "STOPPED $id: $msg; the card stays ready on the board"
    STOP_NOW="$msg"
    STOP_RC=2
    STOP_GLOBAL=yes
    return 0
  fi
  # an already merged card needs no preflight and no session
  if recorded="$(recorded_merge "$id")"; then
    finish_merged "$id" "${recorded%% *}" "${recorded#* }"
    return 0
  fi
  # no session ever runs without a record; one that was seen once and is gone later is never created again
  if [ "$RECORD_READY" != yes ] && ! cards_record_ensure; then
    report "NOTE $id: the record of main could not be created; the card is not launched"
    STOP_NOW="the record of main could not be created"
    STOP_RC=1
    return 0
  fi
  st="$(state_get "$id" status)"
  pf_stage=prepare
  ensure=(--ensure-isolation)
  if [ "$st" = planned ]; then pf_stage=build; ensure=(); fi

  "$PF_BIN/harness-preflight" --stage "$pf_stage" --task "$id" --plugin-root "$PLUGIN_ROOT" --cwd "$ROOT" ${ensure[@]+"${ensure[@]}"} \
    >"$RUN_DIR/preflight-$id.out" 2>"$RUN_DIR/preflight-$id.err" </dev/null || prc=$?
  if [ "$prc" != 0 ]; then
    msg="$(head -n 1 "$RUN_DIR/preflight-$id.err" 2>/dev/null || true)"
    report "BLOCKED $id: preflight refused stage $pf_stage (exit $prc): $msg"
    board_block "$id" "night run: preflight refused stage $pf_stage: $msg"
    BLOCKED_COUNT=$((BLOCKED_COUNT + 1))
    return 0
  fi

  before_merge="$(state_get "$id" merge.to)"
  size_before="$(rc_fsize "$td/execution/unattended/PARKED.md")"
  if ! lf="$(rc_launch_next "$RUN_DIR/card-$id" 2>&1)"; then
    report "BLOCKED $id: no launch file could be created: $lf"
    board_block "$id" "night run: no launch file could be created"
    BLOCKED_COUNT=$((BLOCKED_COUNT + 1))
    return 0
  fi
  CARD_OUT="$lf"
  # one round per launch; a turn that ended with work still running is continued in the same session
  while true; do
    cut=no
    launch_card "$id" "$resume_sid"
    if [ -n "$LAUNCH_REFUSED" ]; then
      # the cause is the host, not the card: the card stays ready and every lane stops
      CARD_SID="$resume_sid"
      account_card "$id" "$card_cost"
      unlock_merge
      report "STOPPED $id: $LAUNCH_REFUSED; the card stays ready on the board"
      STOP_NOW="$LAUNCH_REFUSED"
      STOP_RC=2
      STOP_GLOBAL=yes
      return 0
    fi
    # a continued session reports the cost of the whole session, so the largest figure is the cost of the card
    cost="$(rc_result_cost "$CARD_OUT")"
    if [ -n "$cost" ] && { [ -z "$card_cost" ] || rc_usd_ge "$cost" "$card_cost"; }; then card_cost="$cost"; fi
    park_card_denials "$id" "$td"
    size_after="$(rc_fsize "$td/execution/unattended/PARKED.md")"
    grew=no
    if [ "$size_after" -gt "$size_before" ]; then grew=yes; fi
    pd=no
    # shellcheck disable=SC1010 # done is a value, not the keyword
    if [ "$(state_get "$id" status)" = done ]; then pd=yes; fi

    # a merge that reached main is always smoke-tested, whatever the card process did afterwards
    to="$(state_get "$id" merge.to)"
    from="$(state_get "$id" merge.from)"
    if [ -n "$to" ] && [ "$to" != "$before_merge" ]; then merged=yes; fi

    if [ -z "$END_REASON" ] && [ -z "$INIT_FAIL" ] && [ "$CARD_RC" = 0 ] && [ "$pd" = no ] && [ "$merged" = no ] \
      && [ "$grew" = no ] && [ "$(board_status "$id")" != blocked ] \
      && [ "$(rc_classify "$CARD_OUT" "$RUN_DIR/card-$id.stderr.txt" "$CARD_RC" "$pd" "$grew")" = failed ] \
      && rc_cut_work "$CARD_OUT"; then
      cut=yes
    fi
    [ "$cut" = yes ] || break
    [ "$resumes" -lt "$RESUME_MAX" ] || break
    [ -n "$CARD_SID" ] || break
    if [ -e "$RUN_DIR/STOP" ] || [ -e "$RUN_DIR/STOPPED" ]; then break; fi
    if [ -n "$MAX_USD" ] && rc_usd_ge "$(rc_usd_add "$(spent_total)" "${card_cost:-0}")" "$MAX_USD"; then break; fi
    if ! lf="$(rc_launch_next "$RUN_DIR/card-$id" 2>&1)"; then
      report "NOTE $id: the session was not continued, no launch file could be created: $lf"
      break
    fi
    rc_log "card $id ended: exit $CARD_RC, class failed"
    resumes=$((resumes + 1))
    report "RESUME $id: the session ended its turn with work still running; continuing the same session ($resumes of $RESUME_MAX)"
    resume_sid="$CARD_SID"
    seal_card_stream "$id"
    CARD_OUT="$lf"
  done
  account_card "$id" "$card_cost"
  if ! cards_main_guard "$id"; then return 0; fi

  if [ "$merged" = yes ]; then
    smoke_and_revert "$id" "$from" "$to"
    if [ "$SMOKE_RESULT" = red ]; then
      smoke_red_stop "$id"
      return 0
    fi
    if ! cards_main_guard "$id"; then return 0; fi
  fi

  if [ "$END_REASON" = stop ]; then
    unlock_merge
    report "STOPPED $id: a STOP file ended the card"
    STOP_NOW="STOP file"
    STOP_RC=0
    STOP_GLOBAL=yes
    return 0
  fi

  # a session that moved its own card to blocked is parked, with or without new text in PARKED.md
  gate="$grew"
  if [ "$pd" = no ] && [ "$(board_status "$id")" = blocked ]; then gate=yes; fi
  class="$(rc_classify "$CARD_OUT" "$RUN_DIR/card-$id.stderr.txt" "$CARD_RC" "$pd" "$gate")"
  rc_log "card $id ended: exit $CARD_RC, class $class${END_REASON:+, reason $END_REASON}"
  if [ -n "$INIT_FAIL" ]; then class=failed; fi

  # the session preflight refused the card: no turn ran, so the card is blocked and not counted as failed
  if [ -z "$INIT_FAIL" ] && [ "$CARD_RC" = 0 ] && [ "$merged" = no ] && msg="$(rc_preflight_refusal "$CARD_OUT")"; then
    unlock_merge
    board_block "$id" "night run: the session preflight refused the card: $msg"
    BLOCKED_COUNT=$((BLOCKED_COUNT + 1))
    report "BLOCKED $id: the session preflight refused the card: $msg"
    return 0
  fi

  case "$class" in
    ok)
      if [ "$merged" = yes ]; then
        remove_card_worktree "$id"
        clean_card_scratch "$id"
        # the push happens under the merge lock, so no other lane merges in between
        if [ "${HARNESS_PUSH:-}" = 1 ]; then
          if "$PBIN/harness-merge" --push-only --root "$ROOT" >/dev/null 2>&1; then
            report "PUSH $id: main pushed after the green smoke run"
          else
            if ! cards_main_guard "$id"; then return 0; fi
            report "PUSH $id: the push was rejected; main is merged locally only"
          fi
        fi
        unlock_merge
        board_finish "$id"
        printf '%s\n' "$id" >>"$RUN_DIR/done.txt"
        DONE_COUNT=$((DONE_COUNT + 1))
        CONSEC=0
        report "DONE $id: merged $from..$to"
        # shellcheck disable=SC1010 # done is a value, not the keyword
        rc_notify done
      else
        unlock_merge
        card_failed "$id" "the card ended done but recorded no merge"
      fi
      ;;
    parked)
      unlock_merge
      # only the text added during this card tells a question or a denial apart from any other owner gate
      added=""
      if [ "$grew" = yes ]; then added="$(tail -c "+$((size_before + 1))" "$td/execution/unattended/PARKED.md" 2>/dev/null || true)"; fi
      if grep -qE '^(inbox |PERMISSION-DENIED:)' <<<"$added"; then
        note="night run: a blocking question is in the inbox"
        msg="BLOCKED $id: a blocking question went to the inbox; the run continues"
      else
        note="night run: parked at an owner gate"
        msg="BLOCKED $id: parked at an owner gate; the run continues"
      fi
      if [ "$(board_status "$id")" != blocked ]; then board_block "$id" "$note"; fi
      BLOCKED_COUNT=$((BLOCKED_COUNT + 1))
      report "$msg"
      rc_notify parked
      ;;
    auth-expired)
      unlock_merge
      report "STOPPED $id: authentication expired"
      STOP_NOW="authentication expired"
      STOP_RC=21
      STOP_GLOBAL=yes
      rc_notify auth
      ;;
    usage-limit)
      unlock_merge
      line="$(rc_limit_line "$CARD_OUT" "$RUN_DIR/card-$id.stderr.txt")"
      report "STOPPED $id: usage limit reached: ${line:-no limit line}"
      STOP_NOW="usage limit"
      STOP_RC=20
      STOP_GLOBAL=yes
      rc_notify parked
      ;;
    *)
      unlock_merge
      if [ -n "$INIT_FAIL" ]; then
        card_failed "$id" "$INIT_FAIL"
      elif [ "$cut" = yes ]; then
        card_failed "$id" "work was still running when the session ended, after $resumes continuation(s), exit $CARD_RC"
      elif [ "$END_REASON" = result-linger ] && [ "$pd" = no ]; then
        # not a failed card: the counter is neither raised nor reset, and the blocked card is not taken again
        board_block "$id" "night run: the process stayed alive after its result event"
        BLOCKED_COUNT=$((BLOCKED_COUNT + 1))
        report "BLOCKED $id: the process stayed alive after its result event, exit $CARD_RC; the card is not relaunched"
      elif [ "$CARD_RC" = 0 ] && [ "$merged" = no ]; then
        card_failed "$id" "the card ended without closing the task or recording a merge"
      else
        card_failed "$id" "$class${END_REASON:+ ($END_REASON)}, exit $CARD_RC"
      fi
      ;;
  esac
  return 0
}

# ---------------------------------------------------------------- one lane

lane_stop() { # REASON RC GLOBAL
  report "STOP lane $LANE_NO: $1"
  if [ "$3" = yes ] && [ ! -e "$RUN_DIR/STOPPED" ]; then printf '%s\n' "$1" >"$RUN_DIR/STOPPED"; fi
  LANE_RC="$2"
}

run_lane() {
  local id n total prc waiting=no busy
  CONSEC=0 FAILED_COUNT=0 DONE_COUNT=0 BLOCKED_COUNT=0 SMOKE_RED=0
  STOP_NOW="" STOP_RC=0 STOP_GLOBAL=no LANE_RC=0 CUR_CARD="" LAUNCH_REFUSED=""
  trap 'if [ -n "$CUR_CARD" ]; then inflight_clear "$CUR_CARD"; fi; card_git_stop; unlock_merge' EXIT
  # not fatal here: process_card tries again before a session is launched
  cards_record_ensure || true
  report "LANE $LANE_NO started"
  while true; do
    if [ -e "$RUN_DIR/STOP" ]; then lane_stop "STOP file present" 0 yes; break; fi
    if [ -e "$RUN_DIR/STOPPED" ]; then lane_stop "another lane stopped the run: $(head -n 1 "$RUN_DIR/STOPPED")" 0 no; break; fi
    if [ -n "$UNTIL_EPOCH" ] && [ "$(rc_now)" -ge "$UNTIL_EPOCH" ]; then lane_stop "window over (until $OPT_UNTIL)" 0 no; break; fi
    if [ "$CONSEC" -ge 2 ]; then lane_stop "2 consecutive failed cards" 1 no; break; fi
    total="$(spent_total)"
    if [ -n "$MAX_USD" ] && rc_usd_ge "$total" "$MAX_USD"; then
      lane_stop "USD cap reached: spent $total of $MAX_USD" 1 yes
      rc_notify failed
      break
    fi
    prc=0
    h_lock_acquire "$RUN_DIR/pick.lock" 120 || prc=$?
    [ "$prc" = 0 ] || { lane_stop "could not take the pick lock" 1 no; break; }
    n=0
    if [ -s "$RUN_DIR/cards.txt" ]; then n="$(wc -l <"$RUN_DIR/cards.txt" | tr -d ' ')"; fi
    if [ -n "$OPT_MAX_CARDS" ] && [ "$n" -ge "$OPT_MAX_CARDS" ]; then
      h_lock_release "$RUN_DIR/pick.lock"
      lane_stop "max cards ($OPT_MAX_CARDS) reached" 0 no
      break
    fi
    # read before the pick: a card leaves the in-flight set only after its board moves, so an empty set here means
    # the pick below sees every finished card
    busy=no
    if inflight_any; then busy=yes; fi
    prc=0
    id="$(pick_card)" || prc=$?
    h_lock_release "$RUN_DIR/pick.lock"
    if [ "$prc" != 0 ]; then
      if [ "$busy" = yes ]; then
        if [ "$waiting" = no ]; then report "WAIT lane $LANE_NO: no ready cards, waiting for the cards in flight"; fi
        waiting=yes
        sleep "$WAIT_S"
        continue
      fi
      lane_stop "no ready cards" 0 no
      break
    fi
    waiting=no
    CUR_CARD="$id"
    report "CARD $id taken by lane $LANE_NO"
    STOP_NOW=""
    process_card "$id"
    seal_card_stream "$id"
    inflight_clear "$id"
    CUR_CARD=""
    if [ -n "$STOP_NOW" ]; then lane_stop "$STOP_NOW" "$STOP_RC" "$STOP_GLOBAL"; break; fi
  done
  report "LANE $LANE_NO ended: done=$DONE_COUNT failed=$FAILED_COUNT blocked=$BLOCKED_COUNT smoke_red=$SMOKE_RED"
  trap - EXIT
  return "$LANE_RC"
}

# ---------------------------------------------------------------- main

cards_login_check() {
  local out rc=0 text
  out="$(h_timeout 60 claude auth status 2>"$RUN_DIR/auth.stderr.txt" </dev/null)" || rc=$?
  text="$out
$(cat "$RUN_DIR/auth.stderr.txt" 2>/dev/null || true)"
  if rc_has_auth_text "$text" || printf '%s' "$out" | jq -e '.loggedIn == false' >/dev/null 2>&1; then
    report "STOP: login check reports that no valid login exists"
    rc_notify auth
    return 21
  fi
  return 0
}

# cards_direction ARGS...: harness-direction with the board of this run; its stderr is kept in the run directory.
cards_direction() {
  if [ -n "$BOARD_ABS" ]; then
    HARNESS_BOARD_DIR="$BOARD_ABS" "$PBIN/harness-direction" "$@" </dev/null 2>>"$RUN_DIR/direction.err"
  else
    "$PBIN/harness-direction" "$@" </dev/null 2>>"$RUN_DIR/direction.err"
  fi
}

# cards_direction_report: appends to report.md one direction block per distinct pages directory of the cards taken,
# in the order of the first card taken (of the project root when no card has a task directory). A failing call
# becomes one NOTE line. Always returns 0: the report must not change the result of the run or end it early.
cards_direction_report() {
  local id kind dir candidates="" pages seen=$'\n' rc had_err=no noted=no appended=no args
  if [ -e "$RUN_DIR/direction.err" ]; then had_err=yes; fi
  if [ -s "$RUN_DIR/cards.txt" ]; then
    while IFS= read -r id; do
      [[ $id =~ $CARD_ID_RE ]] || continue
      # a card refused at preflight may have no task directory, and harness-direction refuses a missing one
      [ -d "$ROOT/.tasks/$id" ] || continue
      candidates="$candidates--task-dir"$'\t'"$ROOT/.tasks/$id"$'\n'
    done <"$RUN_DIR/cards.txt"
  fi
  if [ -z "$candidates" ]; then candidates="--project-dir"$'\t'"$ROOT"$'\n'; fi
  while IFS=$'\t' read -r kind dir; do
    [ -n "$kind" ] || continue
    # applicable comes first: it needs no python 3.11, so a project without a direction never gets a NOTE for that
    rc=0
    pages="$(cards_direction applicable --tree "$ROOT" "$kind" "$dir")" || rc=$?
    if [ "$rc" = 0 ]; then
      [ "$pages" = yes ] || continue
      pages="$(cards_direction applicable --tree "$ROOT" "$kind" "$dir" --pages-dir)" || rc=$?
    fi
    if [ "$rc" != 0 ]; then
      report "NOTE direction: harness-direction applicable exited $rc, see direction.err" || true
      noted=yes
      continue
    fi
    case "$seen" in *$'\n'"$pages"$'\n'*) continue ;; esac
    seen="$seen$pages"$'\n'
    args=(report --tree "$ROOT" "$kind" "$dir")
    if [ "$appended" = no ] && [ -e "$RUN_DIR/direction-diffs.diff" ]; then
      args[${#args[@]}]=--diffs
      args[${#args[@]}]="$RUN_DIR/direction-diffs.diff"
    fi
    rc=0
    cards_direction "${args[@]}" >"$RUN_DIR/direction.out" || rc=$?
    if [ "$rc" != 0 ]; then
      report "NOTE direction: harness-direction report exited $rc, see direction.err" || true
      noted=yes
      continue
    fi
    if [ -s "$RUN_DIR/direction.out" ]; then
      # not through report(): that would copy the whole block to driver.log
      cat "$RUN_DIR/direction.out" >>"$REPORT" || rc_log "direction block not appended" || true
      appended=yes
    fi
  done <<EOF
$candidates
EOF
  rm -f "$RUN_DIR/direction.out" || true
  # not judged by emptiness: a successful git call may write warnings to stderr
  if [ "$noted" = no ] && [ "$had_err" = no ]; then rm -f "$RUN_DIR/direction.err" || true; fi
  return 0
}

cards_main() {
  local i day ymd tag rc worst=0 pids=() lanes_rc=() lane_busy=no
  cards_parse "$@"
  resolve_root
  if [ "$OPT_DRY" = yes ]; then
    cards_dry_run
    return 0
  fi
  h_have claude || cards_die "claude is not on PATH"
  h_have jq || cards_die "jq is required"
  h_have python3 || cards_die "python3 is required"
  # every lane is a separate bash process and runs this line itself; a refusal creates no run directory and starts no card
  rc_launch_guard "$PLUGIN_ROOT" "$ROOT" "$CARD_PLUGIN_DIR" || exit 2
  card_git_check || exit 2
  cards_record_scope

  if [ -n "${HARNESS_CARDS_LANE:-}" ]; then
    # a lane process started by the main run below
    LANE_NO="$HARNESS_CARDS_LANE"
    RUN_DIR="${HARNESS_CARDS_RUN_DIR:?}"
    UNTIL_EPOCH="${HARNESS_CARDS_UNTIL_EPOCH:-}"
    cards_lane_setup
    rc=0
    run_lane || rc=$?
    return "$rc"
  fi

  day="$(cards_fmt "$(rc_now)" %Y-%m-%d)"
  ymd="$(printf '%s' "$day" | tr -d -)"
  RUN_DIR="$ROOT/.night/$day"
  mkdir -p "$RUN_DIR"
  LANE_NO=0
  CLAIMS="$RUN_DIR/claims.$$"
  cards_lane_setup
  if [ -e "$RUN_DIR/STOP" ]; then
    report "STOP: a STOP file is present in $RUN_DIR, refusing to start"
    return 0
  fi
  rm -f "$RUN_DIR/STOPPED" "$RUN_DIR/stray.txt"
  report "RUN start $(rc_utc_now): lanes=$OPT_LANES lane=${OPT_LANE:-any} until=${OPT_UNTIL:-none} max_cards=${OPT_MAX_CARDS:-unlimited} max_usd=${MAX_USD:-unbudgeted} smoke=$(if [ -n "${HARNESS_SMOKE_CMD:-}" ]; then echo set; else echo none; fi)"
  rc=0
  cards_login_check || rc=$?
  if [ "$rc" != 0 ]; then return "$rc"; fi
  if ! cards_record_start; then
    rmdir "$INFLIGHT" "$CLAIMS" 2>/dev/null || true
    return 1
  fi

  tag="night-start-$ymd"
  if git -C "$ROOT" rev-parse --verify --quiet HEAD >/dev/null 2>&1; then
    if git -C "$ROOT" rev-parse --verify --quiet "refs/tags/$tag" >/dev/null 2>&1; then
      report "TAG $tag already exists; the rollback point of this date is the older one"
    elif git -C "$ROOT" tag "$tag" >/dev/null 2>&1; then
      report "TAG $tag created at $(git -C "$ROOT" rev-parse --short HEAD); rollback of the whole night: reset the main branch to it by hand"
    else
      report "TAG $tag could not be created"
    fi
  else
    report "TAG none: the project is not a git repository with a commit"
  fi

  set_window
  i=1
  while [ "$i" -le "$OPT_LANES" ]; do
    (
      HARNESS_CARDS_LANE="$i" HARNESS_CARDS_RUN_DIR="$RUN_DIR" HARNESS_CARDS_UNTIL_EPOCH="${UNTIL_EPOCH:-}" HARNESS_CARDS_CLAIMS="$CLAIMS" \
        exec "$PBIN/harness-lock" "lane-$i" --scope "$(lane_scope)" --timeout 1 -- bash "$CARDS_FILE" "${ORIG_CARDS_ARGS[@]}"
    ) &
    pids[${#pids[@]}]=$!
    i=$((i + 1))
  done
  for i in "${!pids[@]}"; do
    rc=0
    wait "${pids[$i]}" || rc=$?
    lanes_rc[${#lanes_rc[@]}]="$rc"
    case "$rc" in
      21) worst=21 ;;
      20) if [ "$worst" != 21 ]; then worst=20; fi ;;
      75) lane_busy=yes; report "STOP lane $((i + 1)): another runner already holds this lane"; if [ "$worst" = 0 ]; then worst=1; fi ;;
      0) ;;
      *) if [ "$worst" = 0 ]; then worst=1; fi ;;
    esac
  done
  for i in "$CLAIMS"/*; do
    if [ -d "$i" ]; then rmdir "$i" 2>/dev/null || true; fi
  done
  rm -f "$INFLIGHT"/* 2>/dev/null || true
  rmdir "$INFLIGHT" 2>/dev/null || true
  rmdir "$CLAIMS" 2>/dev/null || true
  rm -f "$RUN_DIR/STOPPED"
  # a lane that did not start belongs to another runner, which still needs the record
  if [ "$lane_busy" = no ] && ! cards_record_drop && [ "$worst" = 0 ]; then worst=1; fi
  cards_direction_report
  report "RUN end $(rc_utc_now): cards taken=$(if [ -s "$RUN_DIR/cards.txt" ]; then wc -l <"$RUN_DIR/cards.txt" | tr -d ' '; else echo 0; fi) done=$(if [ -s "$RUN_DIR/done.txt" ]; then wc -l <"$RUN_DIR/done.txt" | tr -d ' '; else echo 0; fi) spent_usd=$(spent_total) exit=$worst"
  return "$worst"
}

# lane_scope: the lock scope of the lane locks (the repository when there is one).
lane_scope() {
  if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    echo repo
  else
    mkdir -p "$RUN_DIR/locks"
    echo "dir:$RUN_DIR/locks"
  fi
}

# cards_lane_setup: variables every process of the run needs.
cards_lane_setup() {
  # shellcheck disable=SC2034 # read by the sourced run-common.sh
  UD="$RUN_DIR"
  # shellcheck disable=SC2034 # read by the sourced run-common.sh
  TASK_ID=night
  REPORT="$RUN_DIR/report.md"
  CLAIMS="${HARNESS_CARDS_CLAIMS:-${CLAIMS:-$RUN_DIR/claims}}"
  INFLIGHT="$CLAIMS/.inflight"
  mkdir -p "$CLAIMS" "$INFLIGHT"
}

# run_cards ARGS...: the entry point; harness-run passes its original arguments.
run_cards() {
  ORIG_CARDS_ARGS=("$@")
  cards_main "$@"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  rcx=0
  run_cards "$@" || rcx=$?
  exit "$rcx"
fi
