# shellcheck shell=bash
# Platform-neutral device pool: leases, FIFO queue, TTL and heartbeat, build lock, capacity, board.
# Sourced by bin/harness-lease, never executed; safe under `set -euo pipefail`. Requires lib/portable.sh,
# lib/lock.sh and lib/drivers.sh to be sourced first. The pool knows nothing about any device kind: every
# device operation goes through drv_run.
#
# State (all under $HARNESS_HOME, default ${XDG_STATE_HOME:-$HOME/.local/state}/harness):
#   pool/<driver>/leases/<id>.lock/{task,since,beat}   one directory per leased device (mkdir is the atomic claim)
#   pool/<driver>/queue/<ns>-<task>                    FIFO ticket; content "<beat-epoch> <waiter-pid>"
#   pool/<driver>/start.lock/                          one `boot` at a time (named lock from lock.sh)
#   pool/<driver>/state/                               HARNESS_DRIVER_STATE_DIR of the driver
#   <git-common-dir>/harness/build-<key>.lock/         one build per worktree (outside a repo: pool/_build/)
#
# Environment:
#   HARNESS_LEASE_TTL     seconds a lease, ticket or build lock lives without a heartbeat (default 1800)
#   HARNESS_BOOT_TIMEOUT  limit for the driver `boot` op in seconds (default 240; applied by drv_run)
#   HARNESS_MAX_DEVICES   cap on the devices of one driver (default 4)
#   HARNESS_POOL_POLL     seconds between queue and build-lock polls (default 5; fractions allowed)
#   HARNESS_FAKE_NOW      replaces the wall clock (see portable.sh); a wait is then bounded by the number of polls
#   HARNESS_FAKE_CAPACITY replaces the computed device limit (test hook)
# The heartbeat time is kept in a `beat` file written with h_epoch_now, so HARNESS_FAKE_NOW drives expiry;
# a lease without that file falls back to its mtime.

POOL_TICKET=""
POOL_TICKET_DIR=""
POOL_LIMIT=1
POOL_DRV_CAP=0
POOL_MAX=4
POOL_PRUNE_VERBOSE=0

pool_ttl() {
  local t="${HARNESS_LEASE_TTL:-1800}"
  case "$t" in '' | *[!0-9]*) t=1800 ;; esac
  printf '%s\n' "$t"
}

pool_poll() {
  local p="${HARNESS_POOL_POLL:-5}"
  case "$p" in '' | . | *[!0-9.]* | *.*.*) p=5 ;; esac
  printf '%s\n' "$p"
}

pool_max_devices() {
  local m="${HARNESS_MAX_DEVICES:-4}"
  case "$m" in '' | *[!0-9]*) m=4 ;; esac
  printf '%s\n' "$m"
}

# pool_valid_name <s>: task ids and device ids are [A-Za-z0-9._-]+ and do not start with a dash.
pool_valid_name() {
  case "${1-}" in
    '' | -* | *[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

# pool_read1 <file>: first line of a file, empty when it is missing.
pool_read1() {
  local v=""
  if [ -f "$1" ]; then IFS= read -r v <"$1" || true; fi
  printf '%s\n' "$v"
}

pool_fmt_age() {
  local s="${1:-0}"
  if [ "$s" -lt 0 ]; then s=0; fi
  printf '%dm%02ds' $((s / 60)) $((s % 60))
}

# pool_elapsed <start-epoch> <polls>: seconds waited; with a fake clock every poll counts as one second.
pool_elapsed() {
  local now
  if [ -n "${HARNESS_FAKE_NOW:-}" ]; then
    printf '%s\n' "$2"
    return 0
  fi
  now="$(h_epoch_now)"
  printf '%s\n' $((now - $1))
}

# pool_entry_beat <path>: epoch of the last heartbeat of a lease directory or a ticket file.
pool_entry_beat() {
  local p="$1" b=""
  if [ -d "$p" ]; then
    b="$(pool_read1 "$p/beat")"
  elif [ -f "$p" ]; then
    b="$(pool_read1 "$p")"
    b="${b%% *}"
  fi
  case "$b" in
    '' | *[!0-9]*)
      h_mtime "$p" || echo 0
      return 0
      ;;
  esac
  printf '%s\n' "$b"
}

# ---- leases --------------------------------------------------------------------------------------------

pool_beat_dir() { h_epoch_now >"$1/beat"; }

# pool_try_lock <leases-dir> <id> <task>: claims a device; true when claimed or already held by the task.
pool_try_lock() {
  local ld="$1" id="$2" task="$3" d
  d="$ld/$id.lock"
  mkdir -p "$ld"
  if mkdir "$d" 2>/dev/null; then
    printf '%s\n' "$task" >"$d/task"
    h_epoch_now >"$d/since"
    h_epoch_now >"$d/beat"
    return 0
  fi
  if [ "$(pool_read1 "$d/task")" = "$task" ]; then
    pool_beat_dir "$d"
    return 0
  fi
  return 1
}

# pool_drop <leases-dir> <id>: removes a lease directory.
pool_drop() {
  local d="$1/$2.lock"
  rm -f "$d/task" "$d/since" "$d/beat"
  rmdir "$d" 2>/dev/null || true
}

# pool_held <leases-dir> <task> [device]: ids leased by the task, one per line.
pool_held() {
  local ld="$1" task="$2" dev="${3:-}" d id
  for d in "$ld"/*.lock; do
    [ -d "$d" ] || continue
    id="${d##*/}"
    id="${id%.lock}"
    [ "$(pool_read1 "$d/task")" = "$task" ] || continue
    if [ -n "$dev" ] && [ "$dev" != "$id" ]; then continue; fi
    printf '%s\n' "$id"
  done
}

# pool_iso_of <epoch>: ISO UTC time, or "unknown".
pool_iso_of() {
  case "${1-}" in
    '' | *[!0-9]*) echo unknown ;;
    *) h_iso_from_epoch "$1" ;;
  esac
}

# pool_since <lease-dir>: start epoch of a lease.
pool_since() {
  local s
  s="$(pool_read1 "$1/since")"
  case "$s" in
    '' | *[!0-9]*) pool_entry_beat "$1" ;;
    *) printf '%s\n' "$s" ;;
  esac
}

# ---- queue ---------------------------------------------------------------------------------------------

# pool_queue <queue-dir>: ticket names in FIFO order.
pool_queue() {
  local f
  for f in "$1"/*; do
    [ -f "$f" ] || continue
    case "${f##*/}" in
      [0-9]*-*) printf '%s\n' "${f##*/}" ;;
    esac
  done | LC_ALL=C sort
}

# pool_ticket_of <queue-dir> <task>: ticket name of the task, empty when it has none.
pool_ticket_of() {
  local n
  for n in $(pool_queue "$1"); do
    if [ "${n#*-}" = "$2" ]; then
      printf '%s\n' "$n"
      return 0
    fi
  done
  return 0
}

pool_ticket_write() { printf '%s %s\n' "$(h_epoch_now)" "$$" >"$1"; }

# ---- pruning -------------------------------------------------------------------------------------------

# pool_prune_kind <driver-pool-dir>: drops expired leases, expired tickets and tickets whose waiter is dead.
pool_prune_kind() {
  local kd="$1" now ttl d f id b p
  now="$(h_epoch_now)"
  ttl="$(pool_ttl)"
  for d in "$kd"/leases/*.lock; do
    [ -d "$d" ] || continue
    b="$(pool_entry_beat "$d")"
    if [ $((now - b)) -gt "$ttl" ]; then
      id="${d##*/}"
      id="${id%.lock}"
      if [ "$POOL_PRUNE_VERBOSE" = 1 ]; then
        echo "harness-lease: dropped stale lease $id of $(pool_read1 "$d/task") (${kd##*/})"
      fi
      pool_drop "$kd/leases" "$id"
    fi
  done
  for f in "$kd"/queue/*; do
    [ -f "$f" ] || continue
    b=""
    p=""
    IFS=' ' read -r b p <"$f" || true
    case "$b" in
      '' | *[!0-9]*) b="$(h_mtime "$f" || echo 0)" ;;
    esac
    if [ $((now - b)) -gt "$ttl" ]; then
      if [ "$POOL_PRUNE_VERBOSE" = 1 ]; then echo "harness-lease: dropped stale ticket ${f##*/} (${kd##*/})"; fi
      rm -f "$f"
      continue
    fi
    case "$p" in
      '' | *[!0-9]*) ;;
      *)
        if ! kill -0 "$p" 2>/dev/null; then
          if [ "$POOL_PRUNE_VERBOSE" = 1 ]; then echo "harness-lease: dropped ticket of a dead waiter ${f##*/} (${kd##*/})"; fi
          rm -f "$f"
        fi
        ;;
    esac
  done
}

# pool_kind_dirs: every driver pool directory that exists, one per line.
pool_kind_dirs() {
  local home d n
  home="$(drv_home)" || return 0
  for d in "$home"/pool/*/; do
    [ -d "$d" ] || continue
    n="${d%/}"
    n="${n##*/}"
    case "$n" in _*) continue ;; esac
    printf '%s\n' "${d%/}"
  done
}

# ---- capacity ------------------------------------------------------------------------------------------

# pool_online_ids <driver>: ids that `list` reports online, one per line; returns list's exit code.
pool_online_ids() {
  local out rc=0
  out="$(drv_run "$1" list)" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  printf '%s\n' "$out" | awk -F'\t' '$2 == "online" && $1 != "" {print $1}'
}

# pool_limit <driver> <online-count>: sets POOL_LIMIT, POOL_DRV_CAP, POOL_MAX.
# limit = max(min(online + driver_capacity, HARNESS_MAX_DEVICES), online, 1); HARNESS_FAKE_CAPACITY replaces it.
pool_limit() {
  local kind="$1" online="$2" c="" rc=0 lim
  POOL_MAX="$(pool_max_devices)"
  POOL_DRV_CAP=0
  case "${HARNESS_FAKE_CAPACITY:-}" in
    '') ;;
    *[!0-9]*) ;;
    *)
      POOL_LIMIT="$HARNESS_FAKE_CAPACITY"
      return 0
      ;;
  esac
  c="$(drv_run "$kind" capacity)" || rc=$?
  case "$c" in '' | *[!0-9]*) c=0 ;; esac
  if [ "$rc" -ne 0 ]; then c=0; fi
  # shellcheck disable=SC2034 # read by the sourcing script
  POOL_DRV_CAP="$c"
  lim=$((online + c))
  if [ "$lim" -gt "$POOL_MAX" ]; then lim="$POOL_MAX"; fi
  if [ "$online" -gt "$lim" ]; then lim="$online"; fi
  if [ "$lim" -lt 1 ]; then lim=1; fi
  POOL_LIMIT="$lim"
}

# ---- acquire -------------------------------------------------------------------------------------------

# pool_exit_cleanup: EXIT trap of the CLI; removes this process's ticket and start lock.
pool_exit_cleanup() {
  if [ -n "$POOL_TICKET" ] && [ -n "$POOL_TICKET_DIR" ]; then rm -f "$POOL_TICKET_DIR/$POOL_TICKET"; fi
  if [ -n "$POOL_TICKET_DIR" ]; then h_lock_release "${POOL_TICKET_DIR%/queue}/start.lock" || true; fi
  return 0
}

# pool_booked <task> <kind> <id> <leases-dir>
pool_booked() {
  echo "BOOKED $1 $2 $3 since $(pool_iso_of "$(pool_since "$4/$3.lock")")" >&2
}

# pool_grab <kind> <task> <device> <leases-dir> <ids>: leases the first free online device (or the named one).
# Prints the id and returns 0 on success, 1 when none could be leased, 12 when the driver became unusable.
pool_grab() {
  local kind="$1" task="$2" dev="$3" ld="$4" ids="$5" id rc
  for id in $ids; do
    if [ -n "$dev" ] && [ "$dev" != "$id" ]; then continue; fi
    pool_try_lock "$ld" "$id" "$task" || continue
    rc=0
    drv_run "$kind" attach "$id" >/dev/null || rc=$?
    case "$rc" in
      0)
        printf '%s\n' "$id"
        return 0
        ;;
      12)
        pool_drop "$ld" "$id"
        return 12
        ;;
      *) pool_drop "$ld" "$id" ;;
    esac
  done
  return 1
}

# pool_acquire <kind> <task> <device> <timeout>: leases one device. Prints ONLY the id on stdout.
# Exit codes: 0 leased, 10 unreachable, 11 queue timeout, 12 driver unusable (DEFERRED).
pool_acquire() {
  local kind="$1" task="$2" dev="$3" tmo="$4" kd ld qd start polls=0 poll ids rc id head pos out lastpos="" r
  drv_ensure_usable "$kind" || return $?
  kd="$(drv_pool_dir "$kind")"
  ld="$kd/leases"
  qd="$kd/queue"
  mkdir -p "$ld" "$qd"
  POOL_TICKET_DIR="$qd"
  poll="$(pool_poll)"
  start="$(h_epoch_now)"
  while :; do
    pool_prune_kind "$kd"
    rc=0
    ids="$(pool_online_ids "$kind")" || rc=$?
    if [ "$rc" -eq 12 ]; then return 12; fi
    if [ "$rc" -eq 11 ]; then
      echo "QUEUE_TIMEOUT $task: driver $kind list timed out" >&2
      return 11
    fi
    if [ "$rc" -ne 0 ]; then ids=""; fi
    # a lease the task already holds is returned as is
    for id in $(pool_held "$ld" "$task" "$dev"); do
      case "
$ids
" in
        *"
$id
"*)
          pool_beat_dir "$ld/$id.lock"
          pool_booked "$task" "$kind" "$id" "$ld"
          printf '%s\n' "$id"
          return 0
          ;;
      esac
    done
    POOL_TICKET="$(pool_ticket_of "$qd" "$task")"
    if [ -z "$POOL_TICKET" ]; then
      POOL_TICKET="$(h_now_ns)-$task"
      pool_ticket_write "$qd/$POOL_TICKET"
    else
      pool_ticket_write "$qd/$POOL_TICKET"
    fi
    head="$(pool_queue "$qd" | head -n 1)"
    if [ "$head" = "$POOL_TICKET" ]; then
      r=0
      out="$(pool_grab "$kind" "$task" "$dev" "$ld" "$ids")" || r=$?
      if [ "$r" -eq 0 ]; then
        rm -f "$qd/$POOL_TICKET"
        POOL_TICKET=""
        pool_booked "$task" "$kind" "$out" "$ld"
        printf '%s\n' "$out"
        return 0
      fi
      if [ "$r" -eq 12 ]; then return 12; fi
      if [ -n "$dev" ]; then
        case "
$ids
" in
          *"
$dev
"*) ;;
          *)
            echo "DEVICE_UNREACHABLE $dev is not an online $kind device" >&2
            return 10
            ;;
        esac
      else
        rc=0
        pool_try_boot "$kind" "$task" "$ld" "$ids" || rc=$?
        case "$rc" in
          0)
            # pool_try_boot leased a new device and printed nothing; its id is in POOL_BOOTED
            rm -f "$qd/$POOL_TICKET"
            POOL_TICKET=""
            pool_booked "$task" "$kind" "$POOL_BOOTED" "$ld"
            printf '%s\n' "$POOL_BOOTED"
            return 0
            ;;
          1) ;;
          *) return "$rc" ;;
        esac
      fi
    fi
    pos="$(pool_queue "$qd" | grep -n -x -- "$POOL_TICKET" | cut -d: -f1 || true)"
    if [ "$pos" != "$lastpos" ] || [ $((polls % 12)) -eq 0 ]; then
      echo "harness-lease: $task waits for a free $kind device, position ${pos:-?}" >&2
      lastpos="$pos"
    fi
    if [ "$(pool_elapsed "$start" "$polls")" -ge "$tmo" ]; then
      echo "QUEUE_TIMEOUT $task" >&2
      return 11
    fi
    sleep "$poll"
    polls=$((polls + 1))
  done
}

POOL_BOOTED=""

# pool_try_boot <kind> <task> <leases-dir> <ids>: starts one more device when the driver declares `boot`
# and the limit leaves room. Returns 0 (device leased, id in POOL_BOOTED), 1 (nothing started, keep waiting),
# 10 (could not start), 11 (boot timed out) or 12 (driver unusable).
pool_try_boot() {
  local kind="$1" task="$2" ld="$3" ids="$4" online lock rc out id
  drv_declares "$kind" boot || return 1
  online="$(printf '%s\n' "$ids" | grep -c . || true)"
  pool_limit "$kind" "$online"
  if [ "$online" -ge "$POOL_LIMIT" ]; then return 1; fi
  lock="${ld%/leases}/start.lock"
  h_lock_acquire "$lock" 0 || return 1
  echo "harness-lease: starting a new $kind device (online=$online limit=$POOL_LIMIT)" >&2
  rc=0
  out="$(drv_run "$kind" boot)" || rc=$?
  h_lock_release "$lock" || true
  case "$rc" in
    0) ;;
    3) return 1 ;;
    11) echo "DEVICE_BOOT_TIMEOUT $kind" >&2; return 11 ;;
    12) return 12 ;;
    *)
      echo "DEVICE_UNREACHABLE no $kind device could be started (boot exit $rc)" >&2
      return 10
      ;;
  esac
  id="$(printf '%s\n' "$out" | head -n 1)"
  if ! pool_valid_name "$id"; then
    echo "DEVICE_UNREACHABLE boot of $kind returned a bad id" >&2
    return 10
  fi
  pool_try_lock "$ld" "$id" "$task" || return 1
  POOL_BOOTED="$id"
  return 0
}

# ---- heartbeat, release, status -----------------------------------------------------------------------

# pool_heartbeat <task> [device]: renews the task's leases, tickets and build locks.
pool_heartbeat() {
  local task="$1" dev="${2:-}" kd id f b n
  for kd in $(pool_kind_dirs); do
    for id in $(pool_held "$kd/leases" "$task" "$dev"); do pool_beat_dir "$kd/leases/$id.lock"; done
    n="$(pool_ticket_of "$kd/queue" "$task")"
    if [ -n "$n" ] && [ -f "$kd/queue/$n" ]; then
      # keep the waiter pid, renew the time
      b=""
      f=""
      IFS=' ' read -r b f <"$kd/queue/$n" || true
      printf '%s %s\n' "$(h_epoch_now)" "${f:-0}" >"$kd/queue/$n"
    fi
  done
  for b in $(pool_build_dirs); do
    if [ "$(pool_read1 "$b/task")" = "$task" ]; then pool_beat_dir "$b"; fi
  done
}

# pool_release <task> [device] [kind]: frees the task's leases and stops what the driver started. Idempotent.
pool_release() {
  local task="$1" dev="${2:-}" only="${3:-}" kd kind id f n=0
  for kd in $(pool_kind_dirs); do
    kind="${kd##*/}"
    if [ -n "$only" ] && [ "$only" != "$kind" ]; then continue; fi
    for id in $(pool_held "$kd/leases" "$task" "$dev"); do
      if ! DRV_QUIET=1 drv_run "$kind" release "$id" >/dev/null 2>&1; then
        echo "harness-lease: driver $kind could not release $id; the lease is dropped anyway" >&2
      fi
      pool_drop "$kd/leases" "$id"
      n=$((n + 1))
    done
    if [ -z "$dev" ]; then
      f="$(pool_ticket_of "$kd/queue" "$task")"
      if [ -n "$f" ]; then rm -f "$kd/queue/$f"; fi
    fi
  done
  echo "RELEASED $task ($n lease(s))" >&2
}

# pool_leases_of <task> [kind] [device]: "<kind><TAB><id>" rows of the task's leases.
pool_leases_of() {
  local task="$1" only="${2:-}" dev="${3:-}" kd id
  for kd in $(pool_kind_dirs); do
    if [ -n "$only" ] && [ "$only" != "${kd##*/}" ]; then continue; fi
    for id in $(pool_held "$kd/leases" "$task" "$dev"); do
      printf '%s\t%s\n' "${kd##*/}" "$id"
    done
  done
}

# ---- build lock ----------------------------------------------------------------------------------------

# pool_build_base [worktree]: directory that holds the build locks of the repo (created on demand).
pool_build_base() {
  local wt="${1:-}" c base home
  c="$(git -C "${wt:-.}" rev-parse --git-common-dir 2>/dev/null || true)"
  if [ -n "$c" ]; then
    base="$(cd "${wt:-.}" && cd "$c" && pwd -P)/harness"
  else
    home="$(drv_home)" || return 1
    base="$home/pool/_build"
  fi
  mkdir -p "$base"
  printf '%s\n' "$base"
}

# pool_build_dirs: the build lock directories of the current repo (or of the fallback location).
pool_build_dirs() {
  local c base d home
  c="$(git rev-parse --git-common-dir 2>/dev/null || true)"
  if [ -n "$c" ]; then
    base="$(cd "$c" && pwd -P)/harness"
    for d in "$base"/build-*.lock; do [ -d "$d" ] && printf '%s\n' "$d"; done
  fi
  home="$(drv_home)" || return 0
  for d in "$home"/pool/_build/build-*.lock; do [ -d "$d" ] && printf '%s\n' "$d"; done
  return 0
}

pool_prune_builds() {
  local now ttl d b
  now="$(h_epoch_now)"
  ttl="$(pool_ttl)"
  for d in $(pool_build_dirs); do
    b="$(pool_entry_beat "$d")"
    if [ $((now - b)) -gt "$ttl" ]; then
      if [ "$POOL_PRUNE_VERBOSE" = 1 ]; then echo "harness-lease: dropped stale build lock ${d##*/}"; fi
      rm -f "$d/task" "$d/since" "$d/beat" "$d/worktree"
      rmdir "$d" 2>/dev/null || true
    fi
  done
}

# pool_build_key <worktree>: short stable key of a worktree path.
pool_build_key() {
  local real
  real="$(h_realpath "$1")"
  printf '%s' "$real" | h_sha256 | cut -c1-16
}

# pool_build_begin <task> <worktree|""> <timeout>: one build per worktree; polls until the lock is free.
# Returns 0, or 11 when the timeout elapsed first.
pool_build_begin() {
  local task="$1" wt="${2:-}" tmo="$3" base key d poll start polls=0 holder
  if [ -z "$wt" ]; then wt="$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)"; fi
  base="$(pool_build_base "$wt")"
  key="$(pool_build_key "$wt")"
  d="$base/build-$key.lock"
  poll="$(pool_poll)"
  start="$(h_epoch_now)"
  while :; do
    pool_prune_builds
    if mkdir "$d" 2>/dev/null; then
      printf '%s\n' "$task" >"$d/task"
      h_epoch_now >"$d/since"
      h_epoch_now >"$d/beat"
      printf '%s\n' "$wt" >"$d/worktree"
      echo "BUILD_LOCK_ACQUIRED $task $wt" >&2
      return 0
    fi
    holder="$(pool_read1 "$d/task")"
    if [ "$holder" = "$task" ]; then
      pool_beat_dir "$d"
      return 0
    fi
    if [ "$(pool_elapsed "$start" "$polls")" -ge "$tmo" ]; then
      echo "BUILD_LOCK_TIMEOUT $task $wt (held by ${holder:-unknown})" >&2
      return 11
    fi
    echo "harness-lease: $task waits for the build of $wt (held by ${holder:-unknown})" >&2
    sleep "$poll"
    polls=$((polls + 1))
  done
}

# pool_build_end <task> <worktree|"">: frees the build lock when the task holds it.
pool_build_end() {
  local task="$1" wt="${2:-}" base key d
  if [ -z "$wt" ]; then wt="$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)"; fi
  base="$(pool_build_base "$wt")"
  key="$(pool_build_key "$wt")"
  d="$base/build-$key.lock"
  if [ -d "$d" ] && [ "$(pool_read1 "$d/task")" = "$task" ]; then
    rm -f "$d/task" "$d/since" "$d/beat" "$d/worktree"
    rmdir "$d" 2>/dev/null || true
  fi
  echo "BUILD_LOCK_RELEASED $task" >&2
}

# ---- reports -------------------------------------------------------------------------------------------

# pool_usable_kinds [only]: names of the usable drivers (all, or the named one) on stdout; unusable ones are
# reported on stderr as DEFERRED lines when `report` is 1.
pool_usable_kinds() {
  local only="${1:-}" n
  for n in $(drv_names); do
    if [ -n "$only" ] && [ "$only" != "$n" ]; then continue; fi
    drv_detect "$n" || continue
    if [ "$DRV_USABLE" = 1 ]; then printf '%s\n' "$n"; fi
  done
}

# pool_board: table of every device with its lease, the queue, the build locks and the capacity per driver.
pool_board() {
  local now kind kd ld qd ids id t d b w pos n any=0 running
  now="$(h_epoch_now)"
  printf '%-10s %-24s %-16s %-24s %-8s %s\n' KIND ID STATE TASK AGE HEARTBEAT
  for kind in $(drv_names); do
    drv_detect "$kind" || continue
    if [ "$DRV_USABLE" != 1 ]; then
      printf '%-10s %-24s %-16s %-24s %-8s %s\n' "$kind" - unusable - - -
      echo "driver $kind: DEFERRED unusable: $DRV_REASON"
      continue
    fi
    any=1
    kd="$(drv_pool_dir "$kind")"
    ld="$kd/leases"
    qd="$kd/queue"
    pool_prune_kind "$kd"
    ids="$(pool_online_ids "$kind" || true)"
    for id in $ids; do
      d="$ld/$id.lock"
      if [ -d "$d" ]; then
        printf '%-10s %-24s %-16s %-24s %-8s %s\n' "$kind" "$id" leased "$(pool_read1 "$d/task")" \
          "$(pool_fmt_age $((now - $(pool_since "$d"))))" "$(pool_fmt_age $((now - $(pool_entry_beat "$d"))))"
      else
        printf '%-10s %-24s %-16s %-24s %-8s %s\n' "$kind" "$id" free - - -
      fi
    done
    for d in "$ld"/*.lock; do
      [ -d "$d" ] || continue
      id="${d##*/}"
      id="${id%.lock}"
      case "
$ids
" in
        *"
$id
"*) continue ;;
      esac
      printf '%-10s %-24s %-16s %-24s %-8s %s\n' "$kind" "$id" "leased(offline)" "$(pool_read1 "$d/task")" \
        "$(pool_fmt_age $((now - $(pool_since "$d"))))" "$(pool_fmt_age $((now - $(pool_entry_beat "$d"))))"
    done
    pos=0
    for n in $(pool_queue "$qd"); do
      pos=$((pos + 1))
      echo "queue $kind $pos ${n#*-} $(pool_fmt_age $((now - ${n%%-*} / 1000000000)))"
    done
    running="$(printf '%s\n' "$ids" | grep -c . || true)"
    pool_limit "$kind" "$running"
    echo "capacity $kind: running=$running limit=$POOL_LIMIT"
  done
  if [ "$any" = 0 ] && [ -z "$(drv_names)" ]; then echo "no drivers registered"; fi
  pool_prune_builds
  for d in $(pool_build_dirs); do
    w="$(pool_read1 "$d/worktree")"
    echo "build ${w:-${d##*/}} $(pool_read1 "$d/task") $(pool_fmt_age $((now - $(pool_since "$d"))))"
  done
}

# pool_list [kind]: "<kind> <id> free|leased by <task>" per online device.
pool_list() {
  local kind id d t
  for kind in $(pool_usable_kinds "${1:-}"); do
    pool_prune_kind "$(drv_pool_dir "$kind")"
    for id in $(pool_online_ids "$kind" || true); do
      d="$(drv_pool_dir "$kind")/leases/$id.lock"
      if [ -d "$d" ]; then
        t="$(pool_read1 "$d/task")"
        echo "$kind $id leased by ${t:--}"
      else
        echo "$kind $id free"
      fi
    done
  done
}
