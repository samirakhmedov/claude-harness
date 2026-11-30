# SHARED LIB: single source in plugins/harness/lib, copied byte-identically into other plugins by tools/sync-shared.sh; never edit a copy.
#
# Named directory locks for bash 3.2 and bash 5. Sourced, never executed; safe under `set -euo pipefail`.
# Requires lib/portable.sh to be sourced first (h_epoch_now, h_mtime, h_have).
#
# A lock is a directory created with mkdir (atomic on local filesystems; a lock directory on a network
# filesystem is out of scope). It holds two files written by the owner: `pid` (the owning shell, $$)
# and `since` (epoch seconds). No advisory-lock utility is used: macOS does not ship one.
#
# Stale detection: a lock whose pid is no longer alive (kill -0 fails) is stale and is taken over.
# A lock directory with no pid file yet is given HARNESS_LOCK_GRACE seconds (default 5) to receive it,
# after which it is stale too. Takeover is serialized through a short-lived "<dir>.reap" guard
# directory so two waiters never both remove a live lock that a third process just created.
#
# Environment:
#   HARNESS_LOCK_POLL   seconds between acquisition attempts (default 1; fractions allowed)
#   HARNESS_LOCK_GRACE  seconds a pid-less lock directory is trusted (default 5)
#   HARNESS_FAKE_NOW    replaces the wall clock (see portable.sh); waiting is then also bounded by the
#                       number of polls so a frozen clock cannot wait forever.

# h_lock_holder <dir>: prints the pid recorded in the lock, or nothing when there is none.
h_lock_holder() {
  local d="${1:?h_lock_holder: lock dir required}" p=""
  [ -f "$d/pid" ] || return 0
  p="$(cat "$d/pid" 2>/dev/null || true)"
  case "$p" in
    '' | *[!0-9]*) return 0 ;;
  esac
  printf '%s\n' "$p"
}

# h__lock_is_stale <dir>: true when the lock exists and its owner is gone.
h__lock_is_stale() {
  local d="$1" holder mt now grace
  [ -d "$d" ] || return 1
  holder="$(h_lock_holder "$d")"
  if [ -n "$holder" ]; then
    kill -0 "$holder" 2>/dev/null && return 1
    return 0
  fi
  grace="${HARNESS_LOCK_GRACE:-5}"
  mt="$(h_mtime "$d")" || return 1
  now="$(h_epoch_now)" || return 1
  [ $((now - mt)) -ge "$grace" ]
}

# h__lock_reap <dir>: removes a stale lock under the reap guard. Returns 0 when the lock is gone.
h__lock_reap() {
  local d="$1" guard="$1.reap" gm gn
  if ! mkdir "$guard" 2>/dev/null; then
    # A reaper that died leaves its guard behind; clear guards older than 30 s.
    gm="$(h_mtime "$guard" 2>/dev/null)" || return 1
    gn="$(h_epoch_now)" || return 1
    if [ $((gn - gm)) -ge 30 ]; then rmdir "$guard" 2>/dev/null || true; fi
    return 1
  fi
  if h__lock_is_stale "$d"; then
    rm -f "$d/pid" "$d/since"
    rmdir "$d" 2>/dev/null || true
  fi
  rmdir "$guard" 2>/dev/null || true
  [ ! -d "$d" ]
}

# h_lock_acquire <dir> <timeout-seconds>: takes the lock for the calling shell ($$).
# Returns 0 on success, 75 when the timeout elapsed first. The parent of <dir> must exist.
h_lock_acquire() {
  local d="${1:?h_lock_acquire: lock dir required}" max="${2:-0}" poll t0 now polls=0 waited
  case "$max" in
    '' | *[!0-9]*) echo "h_lock_acquire: timeout must be whole seconds: $max" >&2; return 2 ;;
  esac
  poll="${HARNESS_LOCK_POLL:-1}"
  case "$poll" in
    '' | *[!0-9.]*) poll=1 ;;
  esac
  t0="$(h_epoch_now)" || return 2
  while :; do
    if mkdir "$d" 2>/dev/null; then
      printf '%s\n' "$$" >"$d/pid"
      h_epoch_now >"$d/since"
      return 0
    fi
    if h__lock_is_stale "$d"; then
      h__lock_reap "$d" || true
      continue
    fi
    now="$(h_epoch_now)" || return 2
    waited=$((now - t0))
    if [ "$polls" -gt "$waited" ]; then waited=$polls; fi
    if [ "$waited" -ge "$max" ]; then return 75; fi
    sleep "$poll"
    polls=$((polls + 1))
  done
}

# h_lock_release <dir>: releases the lock when the calling shell owns it; a lock owned by another
# process is left alone. Returns 0 when the lock was released or was already gone.
h_lock_release() {
  local d="${1:?h_lock_release: lock dir required}" holder
  [ -d "$d" ] || return 0
  holder="$(h_lock_holder "$d")"
  if [ -n "$holder" ] && [ "$holder" != "$$" ]; then return 1; fi
  rm -f "$d/pid" "$d/since"
  rmdir "$d" 2>/dev/null || true
  return 0
}
