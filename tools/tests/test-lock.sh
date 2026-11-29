#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-lock and plugins/harness/lib/lock.sh: serialization, stale
# takeover, timeout (exit 75), release after failure and after signals, scopes, warning, copy drift.
# Every case runs in scratch directories; no real lock directory is touched.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"
# shellcheck source=plugins/harness/lib/portable.sh
. "$repo_root/plugins/harness/lib/portable.sh"
# shellcheck source=plugins/harness/lib/lock.sh
. "$repo_root/plugins/harness/lib/lock.sh"

BIN="$repo_root/plugins/harness/bin/harness-lock"
work="$(h_realpath "$(t_tmpdir)")"
locks="$work/locks"
mkdir -p "$locks"
export HARNESS_LOCK_POLL=0.2
export GIT_CEILING_DIRECTORIES="$work"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset HARNESS_FAKE_NOW HARNESS_LOCK_WARN || true

# lk <name> [args...]: runs harness-lock in the scratch lock directory.
lk() {
  local n="$1"
  shift
  "$BIN" "$n" --scope "dir:$locks" "$@"
}

# ---- two lockers serialize: the second waits for the first
log="$work/order.log"
: >"$log"
lk serial -- sh -c "echo A-start >>'$log'; sleep 2; echo A-end >>'$log'" 2>"$work/a.err" &
pa=$!
i=0
while ! grep -q A-start "$log" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
rcb=0
lk serial -- sh -c "echo B-run >>'$log'" 2>"$work/b.err" || rcb=$?
wait "$pa"
t_assert_eq 0 "$rcb" "second locker exit"
t_assert_eq "A-start A-end B-run" "$(tr '\n' ' ' <"$log" | sed 's/ $//')" "second locker waited for the first"
t_assert_contains "$(cat "$work/b.err")" "waited" "wait time reported on stderr"
t_assert_contains "$(cat "$work/a.err")" "ran" "run time reported on stderr"
t_assert_eq "no" "$([ -d "$locks/serial.lock" ] && echo yes || echo no)" "lock directory removed after both runs"

# ---- stale lock (dead pid) is taken over
sh -c 'exit 0' &
dead=$!
wait "$dead" || true
mkdir "$locks/stale.lock"
printf '%s\n' "$dead" >"$locks/stale.lock/pid"
rc=0
out="$(lk stale --timeout 5 -- echo ran 2>/dev/null)" || rc=$?
t_assert_eq 0 "$rc" "stale lock taken over"
t_assert_eq "ran" "$out" "command ran after takeover"
t_assert_eq "no" "$([ -d "$locks/stale.lock" ] && echo yes || echo no)" "stale lock released after the run"

# ---- a lock directory without a pid file is stale after the grace period
mkdir "$locks/nopid.lock"
rc=0
HARNESS_LOCK_GRACE=0 lk nopid --timeout 5 -- true 2>/dev/null || rc=$?
t_assert_eq 0 "$rc" "pid-less lock taken over once the grace is over"

# ---- a live holder blocks; the timeout returns 75
sleep 30 &
holder=$!
mkdir "$locks/busy.lock"
printf '%s\n' "$holder" >"$locks/busy.lock/pid"
rc=0
err="$(lk busy --timeout 1 -- echo never 2>&1)" || rc=$?
t_assert_eq 75 "$rc" "timeout exits 75"
t_assert_contains "$err" "gave up" "timeout message"
t_assert_not_contains "$err" "never" "command did not run"
t_assert_eq "yes" "$([ -d "$locks/busy.lock" ] && echo yes || echo no)" "live holder keeps its lock"
rc=0
lk busy --timeout 0 -- true 2>/dev/null || rc=$?
t_assert_eq 75 "$rc" "timeout 0 exits 75 on a held lock"
kill "$holder" 2>/dev/null || true
wait "$holder" 2>/dev/null || true
rc=0
lk busy --timeout 5 -- true 2>/dev/null || rc=$?
t_assert_eq 0 "$rc" "lock obtainable once the holder died"

# ---- exit code is forwarded and the lock is released after a failing command
rc=0
lk failing -- sh -c 'exit 7' 2>/dev/null || rc=$?
t_assert_eq 7 "$rc" "command exit code forwarded"
t_assert_eq "no" "$([ -d "$locks/failing.lock" ] && echo yes || echo no)" "lock released after a failing command"
t_assert_exit 0 lk failing --timeout 0 -- true

# ---- the lock is released when the child is killed
rc=0
lk killed -- sh -c 'kill -9 $$' 2>/dev/null || rc=$?
t_assert_eq 137 "$rc" "killed child status forwarded"
t_assert_eq "no" "$([ -d "$locks/killed.lock" ] && echo yes || echo no)" "lock released after the child was killed"

# ---- TERM sent to harness-lock stops the child and releases the lock
"$BIN" termed --scope "dir:$locks" -- sleep 30 2>/dev/null &
lp=$!
i=0
while [ ! -f "$locks/termed.lock/pid" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
t_assert_eq "yes" "$([ -d "$locks/termed.lock" ] && echo yes || echo no)" "lock held while the command runs"
kill -TERM "$lp"
rc=0
wait "$lp" || rc=$?
t_assert_eq 143 "$rc" "TERM exit status"
t_assert_eq "no" "$([ -d "$locks/termed.lock" ] && echo yes || echo no)" "lock released after TERM"

# ---- warning after --warn seconds of runtime, once
err="$(lk slow --warn 1 -- sleep 2 2>&1)" || true
t_assert_contains "$err" "run exceeded" "slow-run warning"
t_assert_eq 1 "$(printf '%s\n' "$err" | grep -c 'run exceeded')" "warning printed once"
err="$(lk quick --warn 5 -- true 2>&1)" || true
t_assert_not_contains "$err" "run exceeded" "no warning for a quick run"
err="$(HARNESS_LOCK_WARN=600 lk dflt -- true 2>&1)" || true
t_assert_not_contains "$err" "run exceeded" "default warn from the environment"

# ---- argument validation exits 2
t_assert_exit 2 "$BIN"
t_assert_exit 2 "$BIN" "bad name!" -- true
t_assert_exit 2 "$BIN" okname --
t_assert_exit 2 "$BIN" okname --scope nowhere -- true
t_assert_exit 2 "$BIN" okname --timeout abc -- true
t_assert_exit 2 "$BIN" okname --bogus -- true

# ---- scope home uses HARNESS_HOME/locks
hh="$work/hh"
rc=0
HARNESS_HOME="$hh" "$BIN" homelock -- sh -c "test -d '$hh/locks/homelock.lock'" 2>/dev/null || rc=$?
t_assert_eq 0 "$rc" "home scope lock lives in HARNESS_HOME/locks"
t_assert_eq "no" "$([ -d "$hh/locks/homelock.lock" ] && echo yes || echo no)" "home scope lock released"

# ---- scope repo uses <git-common-dir>/harness/locks, also from a linked worktree
repo="$work/repo"
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email t@example.invalid
git -C "$repo" config user.name tester
printf 'x\n' >"$repo/f"
git -C "$repo" add f
git -C "$repo" commit -q -m init
git -C "$repo" worktree add -q "$work/linked" -b side
rc=0
(cd "$repo" && "$BIN" repolock --scope repo -- sh -c "test -d '$repo/.git/harness/locks/repolock.lock'") 2>/dev/null || rc=$?
t_assert_eq 0 "$rc" "repo scope lock lives in the git common dir"
rc=0
(cd "$work/linked" && "$BIN" repolock --scope repo -- sh -c "test -d '$repo/.git/harness/locks/repolock.lock'") 2>/dev/null || rc=$?
t_assert_eq 0 "$rc" "linked worktree shares the main lock directory"
t_assert_eq "no" "$([ -d "$repo/.git/harness/locks/repolock.lock" ] && echo yes || echo no)" "repo scope lock released"
plain="$work/plain"
mkdir -p "$plain"
rc=0
(cd "$plain" && "$BIN" repolock --scope repo -- true) 2>/dev/null || rc=$?
t_assert_eq 2 "$rc" "repo scope outside a repository exits 2"

# ---- library functions
d="$work/libtest.lock"
t_assert_exit 0 h_lock_acquire "$d" 0
t_assert_eq "$$" "$(h_lock_holder "$d")" "holder is the calling shell"
t_assert_exit 75 h_lock_acquire "$d" 0
t_assert_exit 0 h_lock_release "$d"
t_assert_eq "" "$(h_lock_holder "$d")" "no holder after release"
t_assert_eq "no" "$([ -d "$d" ] && echo yes || echo no)" "lock directory gone after release"
sleep 30 &
other=$!
mkdir "$d"
printf '%s\n' "$other" >"$d/pid"
t_assert_exit 1 h_lock_release "$d"
t_assert_eq "yes" "$([ -d "$d" ] && echo yes || echo no)" "foreign lock left alone by release"
kill "$other" 2>/dev/null || true
wait "$other" 2>/dev/null || true
t_assert_exit 2 h_lock_acquire "$d" abc

# ---- frozen clock cannot wait forever
sleep 30 &
other=$!
printf '%s\n' "$other" >"$d/pid"
rc=0
HARNESS_FAKE_NOW=1700000000 h_lock_acquire "$d" 1 || rc=$?
t_assert_eq 75 "$rc" "timeout still ends under a frozen clock"
kill "$other" 2>/dev/null || true
wait "$other" 2>/dev/null || true

# ---- the vendored copy matches the source
t_assert_exit 0 cmp -s "$repo_root/plugins/harness/lib/lock.sh" "$repo_root/plugins/harness-testing/lib/lock.sh"
t_assert_exit 0 bash "$repo_root/tools/sync-shared.sh" --check

t_summary
