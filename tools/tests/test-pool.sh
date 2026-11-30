#!/usr/bin/env bash
# Tests for plugins/harness-testing/bin/harness-lease (the platform-neutral device pool): FIFO queue, TTL and
# heartbeat, release, recovery after a killed holder or waiter, capacity and boot, build lock, DEFERRED for an
# unusable driver, delegated device ops and driver discovery.
# Only the loopback driver and tiny stub drivers are used, always through a scratch driver root; the pool state
# (HARNESS_HOME) lives in scratch directories. No real device, emulator or simulator is touched.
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
BIN="$PT/bin/harness-lease"
work="$(h_realpath "$(t_tmpdir)")"

export GIT_CEILING_DIRECTORIES="$work"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset HARNESS_FAKE_NOW HARNESS_FAKE_CAPACITY HARNESS_LEASE_TTL HARNESS_MAX_DEVICES HARNESS_PROJECT_DIR || true
unset HARNESS_LOOPBACK_DEVICES HARNESS_LOOPBACK_MAX HARNESS_LOOPBACK_OFFLINE HARNESS_LOOPBACK_BOOT_FAIL || true
unset HARNESS_BOOT_TIMEOUT HARNESS_DRIVER_TIMEOUT || true
export HARNESS_POOL_POLL=0.2

# The only driver root of the tests: a symlink to the loopback driver (its own path is resolved when it runs).
roots="$work/roots"
mkdir -p "$roots"
ln -s "$PT/drivers/loopback" "$roots/loopback"
export HARNESS_DRIVER_DIRS="$roots"
cd "$work"

RC=0
OUT=""
ERR=""
# lease <args...>: runs harness-lease, sets RC, OUT (stdout) and ERR (stderr).
lease() {
  RC=0
  OUT="$("$BIN" "$@" 2>"$work/err")" || RC=$?
  ERR="$(cat "$work/err")"
}

N=0
# fresh: a new empty pool home and a two-device loopback.
fresh() {
  N=$((N + 1))
  export HARNESS_HOME="$work/h$N"
  mkdir -p "$HARNESS_HOME"
  export HARNESS_LOOPBACK_DEVICES=2
  export HARNESS_LOOPBACK_MAX=4
  unset HARNESS_LOOPBACK_OFFLINE HARNESS_LOOPBACK_BOOT_FAIL HARNESS_FAKE_NOW HARNESS_FAKE_CAPACITY HARNESS_MAX_DEVICES || true
}

# wait_until <seconds> <shell condition>: polls every 0.1 s; true when the condition held in time.
wait_until() {
  local i=0 max=$(($1 * 10))
  while [ "$i" -lt "$max" ]; do
    if eval "$2"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

queue_count() {
  local n=0 f
  for f in "$HARNESS_HOME"/pool/loopback/queue/*; do
    [ -f "$f" ] && n=$((n + 1))
  done
  echo "$n"
}

# mk_stub <dir> <name> <up|down> <ops-json>: a tiny driver; `down` answers every op with exit 12.
mk_stub() {
  local dir="$1" name="$2" state="$3" ops="$4"
  mkdir -p "$dir"
  NAME="$name" OPS="$ops" python3 -I -c '
import json, os, sys
meta = {"name": os.environ["NAME"], "interface": 1, "description": "stub", "platforms": ["any"],
        "ops": json.loads(os.environ["OPS"]), "needs": []}
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    json.dump(meta, fh)
' "$dir/driver.json"
  if [ "$state" = up ]; then
    printf '%s\n' '{"usable":true,"reason":"stub is up"}' >"$dir/detect.json"
  else
    printf '%s\n' '{"usable":false,"reason":"stub is down"}' >"$dir/detect.json"
  fi
  cat >"$dir/driver" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
here="${BASH_SOURCE[0]%/*}"
op="${1:-}"
if [ "$op" = detect ]; then cat "$here/detect.json"; exit 0; fi
if grep -q '"usable":false' "$here/detect.json"; then exit 12; fi
case "$op" in
  list) printf 'stub-1\tonline\tStub\n' ;;
  capacity) echo 0 ;;
  attach) echo "$2" ;;
  release) ;;
  *) exit 3 ;;
esac
STUB
  chmod +x "$dir/driver"
}

# ---- usage errors
fresh
lease
t_assert_eq 2 "$RC" "no command"
lease bogus
t_assert_eq 2 "$RC" "unknown command"
lease acquire
t_assert_eq 2 "$RC" "acquire without task"
lease acquire 'bad id'
t_assert_eq 2 "$RC" "bad task id"
lease acquire T1 --kind nosuch
t_assert_eq 2 "$RC" "unknown driver"
lease acquire T1 --timeout x
t_assert_eq 2 "$RC" "bad timeout"
lease shot Z "$work/z.png"
t_assert_eq 4 "$RC" "device op without a lease"

# ---- acquire: stdout is only the id, stderr has BOOKED; the same task gets the same lease back
fresh
lease acquire TA
t_assert_eq 0 "$RC" "acquire exit"
t_assert_eq loop-1 "$OUT" "acquire stdout is only the id"
t_assert_contains "$ERR" "BOOKED TA loopback loop-1 since " "BOOKED line on stderr"
lease acquire TA
t_assert_eq loop-1 "$OUT" "second acquire of the same task returns the same lease"
lease acquire TB
t_assert_eq loop-2 "$OUT" "another task gets the other device"
lease status TA
t_assert_eq 0 "$RC" "status exit"
t_assert_contains "$OUT" "lease loopback loop-1 TA since " "status line"
lease status NOBODY
t_assert_eq 4 "$RC" "status of a task without lease"
lease pool
t_assert_contains "$OUT" "loopback loop-1 leased by TA" "pool shows the lease"
lease board
t_assert_contains "$OUT" "KIND" "board header"
t_assert_contains "$OUT" "capacity loopback: running=2 limit=" "board capacity row"

# ---- offline devices are never leased
fresh
export HARNESS_LOOPBACK_OFFLINE="loop-1"
lease acquire TA
t_assert_eq loop-2 "$OUT" "an offline device is skipped"
lease acquire TB --device loop-1 --timeout 2
t_assert_eq 10 "$RC" "a named offline device is unreachable"
t_assert_contains "$ERR" "DEVICE_UNREACHABLE" "unreachable message"

# ---- release is idempotent and frees the device for the next task
fresh
export HARNESS_LOOPBACK_DEVICES=1 HARNESS_LOOPBACK_MAX=1
lease acquire TA
t_assert_eq loop-1 "$OUT" "TA leases the only device"
lease acquire TB --timeout 1
t_assert_eq 11 "$RC" "a busy pool times out with exit 11"
t_assert_contains "$ERR" "QUEUE_TIMEOUT TB" "timeout message"
t_assert_eq 0 "$(queue_count)" "a timed-out waiter leaves no ticket"
lease release TA
t_assert_eq 0 "$RC" "release exit"
lease release TA
t_assert_eq 0 "$RC" "second release is a no-op"
lease release NEVER-HELD
t_assert_eq 0 "$RC" "release of an unknown task is a no-op"
lease acquire TB --timeout 3
t_assert_eq loop-1 "$OUT" "the device is free after release"

# ---- FIFO: the waiter that came first is served first
fresh
export HARNESS_LOOPBACK_DEVICES=1 HARNESS_LOOPBACK_MAX=1
lease acquire TA
rm -f "$work/b.out" "$work/c.out"
"$BIN" acquire TB --timeout 60 >"$work/b.out" 2>"$work/b.err" &
pb=$!
wait_until 10 '[ "$(queue_count)" = 1 ]' || t_assert_eq ok "ticket B missing" "queue B"
"$BIN" acquire TC --timeout 60 >"$work/c.out" 2>"$work/c.err" &
pc=$!
wait_until 10 '[ "$(queue_count)" = 2 ]' || t_assert_eq ok "ticket C missing" "queue C"
lease release TA
wait_until 15 '[ -s "$work/b.out" ]' || t_assert_eq ok "B never served" "B served"
t_assert_eq loop-1 "$(cat "$work/b.out")" "B (first in the queue) gets the device"
sleep 1
t_assert_eq "" "$(cat "$work/c.out")" "C is still waiting while B holds the device"
lease release TB
wait_until 15 '[ -s "$work/c.out" ]' || t_assert_eq ok "C never served" "C served"
t_assert_eq loop-1 "$(cat "$work/c.out")" "C gets the device after B released"
wait "$pb" "$pc"

# ---- TTL: a lease that is not renewed expires; a heartbeat extends it
t0=1700000000
fresh
export HARNESS_LOOPBACK_DEVICES=1 HARNESS_LOOPBACK_MAX=1
HARNESS_FAKE_NOW="$t0" lease acquire TA
t_assert_eq loop-1 "$OUT" "TA leases at t0"
HARNESS_FAKE_NOW=$((t0 + 1800)) lease acquire TB --timeout 1
t_assert_eq 11 "$RC" "a lease of exactly the TTL age is still valid"
HARNESS_FAKE_NOW=$((t0 + 1801)) lease acquire TB --timeout 1
t_assert_eq 0 "$RC" "an expired lease is pruned and the device is leased"
t_assert_eq loop-1 "$OUT" "TB took over the expired lease"

fresh
export HARNESS_LOOPBACK_DEVICES=1 HARNESS_LOOPBACK_MAX=1
HARNESS_FAKE_NOW="$t0" lease acquire TA
HARNESS_FAKE_NOW=$((t0 + 1000)) lease heartbeat TA
t_assert_eq 0 "$RC" "heartbeat exit"
HARNESS_FAKE_NOW=$((t0 + 1801)) lease acquire TB --timeout 1
t_assert_eq 11 "$RC" "a heartbeat keeps the lease alive past the original TTL"
HARNESS_FAKE_NOW=$((t0 + 2801)) lease acquire TB --timeout 1
t_assert_eq 0 "$RC" "the lease expires one TTL after the last heartbeat"

# prune reports and drops stale leases
fresh
export HARNESS_LOOPBACK_DEVICES=1 HARNESS_LOOPBACK_MAX=1
HARNESS_FAKE_NOW="$t0" lease acquire TA
HARNESS_FAKE_NOW=$((t0 + 5000)) lease prune
t_assert_eq 0 "$RC" "prune exit"
t_assert_contains "$OUT" "dropped stale lease loop-1 of TA" "prune names the dropped lease"
lease status TA
t_assert_eq 4 "$RC" "the pruned lease is gone"

# ---- kill -9 recovery: a dead waiter does not block the queue, a dead holder expires by TTL
fresh
export HARNESS_LOOPBACK_DEVICES=1 HARNESS_LOOPBACK_MAX=1
lease acquire TA
"$BIN" acquire TB --timeout 120 >"$work/kb.out" 2>"$work/kb.err" &
pb=$!
wait_until 10 '[ "$(queue_count)" = 1 ]' || t_assert_eq ok "ticket missing" "queue before kill"
kill -9 "$pb"
{ wait "$pb"; } 2>/dev/null || true
t_assert_eq 1 "$(queue_count)" "the killed waiter left its ticket behind"
lease release TA
lease acquire TC --timeout 20
t_assert_eq 0 "$RC" "a dead waiter at the head of the queue is skipped"
t_assert_eq loop-1 "$OUT" "TC got the device"
# TC never releases (simulated kill -9 of its session): the TTL frees the device
HARNESS_FAKE_NOW=$(($(date +%s) + 1801)) lease acquire TD --timeout 1
t_assert_eq 0 "$RC" "a lease of a killed holder is freed by the TTL"
t_assert_eq loop-1 "$OUT" "TD took the device of the killed holder"

# ---- capacity and boot
fresh
lease capacity
t_assert_contains "$OUT" "driver=loopback limit=4 running=2 driver_capacity=2 max=4" "capacity formula without hooks"
lease acquire TA
lease acquire TB
lease acquire TC --timeout 20
t_assert_eq 0 "$RC" "a third task boots a device when capacity remains"
t_assert_eq loop-3 "$OUT" "the booted device is leased"
t_assert_contains "$ERR" "starting a new loopback device" "boot announced"
t_assert_eq yes "$([ -f "$HARNESS_HOME/pool/loopback/state/devices/loop-3/booted" ] && echo yes || echo no)" "the driver booted loop-3"
lease release TC
t_assert_eq no "$([ -d "$HARNESS_HOME/pool/loopback/state/devices/loop-3" ] && echo yes || echo no)" "release stops what the driver started"
t_assert_eq yes "$([ -d "$HARNESS_HOME/pool/loopback/state/devices/loop-1" ] && echo yes || echo no)" "release leaves devices the driver did not start"

fresh
export HARNESS_MAX_DEVICES=2
lease acquire TA
lease acquire TB
lease acquire TC --timeout 1
t_assert_eq 11 "$RC" "HARNESS_MAX_DEVICES caps the pool: no boot, queue timeout"
t_assert_eq no "$([ -d "$HARNESS_HOME/pool/loopback/state/devices/loop-3" ] && echo yes || echo no)" "no device was booted over the cap"
lease capacity
t_assert_contains "$OUT" "limit=2 running=2" "capacity honours HARNESS_MAX_DEVICES"

fresh
export HARNESS_FAKE_CAPACITY=2
lease acquire TA
lease acquire TB
lease acquire TC --timeout 1
t_assert_eq 11 "$RC" "HARNESS_FAKE_CAPACITY=2 allows no third device"
export HARNESS_FAKE_CAPACITY=3
lease acquire TC --timeout 20
t_assert_eq loop-3 "$OUT" "HARNESS_FAKE_CAPACITY=3 allows a third device"

fresh
export HARNESS_LOOPBACK_BOOT_FAIL=timeout
lease acquire TA
lease acquire TB
lease acquire TC --timeout 20
t_assert_eq 11 "$RC" "a boot timeout in the driver is exit 11"
t_assert_contains "$ERR" "DEVICE_BOOT_TIMEOUT" "boot timeout message"

# ---- build lock
fresh
export HARNESS_POOL_POLL=0.2
lease build-lock begin TA
t_assert_eq 0 "$RC" "build-lock begin"
t_assert_contains "$ERR" "BUILD_LOCK_ACQUIRED TA" "build lock message"
lease build-lock begin TA
t_assert_eq 0 "$RC" "the holder may begin again"
lease build-lock begin TB --timeout 1
t_assert_eq 11 "$RC" "a held build lock times out with exit 11"
t_assert_contains "$ERR" "BUILD_LOCK_TIMEOUT TB" "build lock timeout message"
mkdir -p "$work/other"
lease build-lock begin TB "$work/other" --timeout 1
t_assert_eq 0 "$RC" "another worktree has its own build lock"
lease build-lock end TA
t_assert_eq 0 "$RC" "build-lock end"
lease build-lock end TA
t_assert_eq 0 "$RC" "build-lock end is idempotent"
lease build-lock begin TB --timeout 2
t_assert_eq 0 "$RC" "the build lock is free after end"
lease build-lock bogus TB
t_assert_eq 2 "$RC" "bad build-lock subcommand"
# an unreleased build lock expires with the TTL
HARNESS_FAKE_NOW=$(($(date +%s) + 1801)) lease build-lock begin TC --timeout 1
t_assert_eq 0 "$RC" "a stale build lock is pruned"

# in a git repository the build locks live in the common dir
fresh
git init -q "$work/repo"
(cd "$work/repo" && "$BIN" build-lock begin TA 2>/dev/null)
found="$(ls "$work/repo/.git/harness" 2>/dev/null | grep -c '^build-.*\.lock$' || true)"
t_assert_eq 1 "$found" "build lock directory in <git-common-dir>/harness"
rc=0
(cd "$work/repo" && "$BIN" build-lock begin TB --timeout 1 2>/dev/null) || rc=$?
t_assert_eq 11 "$rc" "the repo build lock is shared by every task of the worktree"
(cd "$work/repo" && "$BIN" build-lock end TA 2>/dev/null)
t_assert_eq 0 "$(ls "$work/repo/.git/harness" | grep -c '^build-.*\.lock$' || true)" "build lock removed by end"

# ---- stub drivers: discovery from HARNESS_HOME/drivers, DEFERRED for an unusable driver, undeclared ops
fresh
REQ='["detect","list","attach","release","capacity"]'
mk_stub "$HARNESS_HOME/drivers/stubup" stubup up "$REQ"
mk_stub "$HARNESS_HOME/drivers/stubdown" stubdown down "$REQ"
mkdir -p "$HARNESS_HOME/drivers/broken"
printf '%s\n' '{"name":"broken","interface":1,"ops":["detect"]}' >"$HARNESS_HOME/drivers/broken/driver.json"
lease drivers
t_assert_eq 0 "$RC" "drivers exit"
t_assert_contains "$OUT" "loopback	usable" "loopback discovered from HARNESS_DRIVER_DIRS"
t_assert_contains "$OUT" "stubup	usable" "a driver dropped into HARNESS_HOME/drivers is discovered"
t_assert_contains "$OUT" "stubdown	unusable" "an unusable driver is listed"
t_assert_contains "$OUT" "stub is down" "the detect reason is shown"
t_assert_contains "$ERR" "a required op is missing" "an invalid driver.json is reported"
t_assert_not_contains "$OUT" "broken" "an invalid driver is not listed"
lease acquire TA --kind stubup
t_assert_eq stub-1 "$OUT" "the pool leases from a driver it has never heard of"
t_assert_contains "$ERR" "BOOKED TA stubup stub-1 since " "BOOKED names the driver"
lease shot TA "$work/s.png"
t_assert_eq 12 "$RC" "an op the driver does not declare is exit 12"
t_assert_contains "$ERR" "DEFERRED: driver stubup does not implement shot" "undeclared op message"
lease release TA
lease acquire TX --kind stubdown
t_assert_eq 12 "$RC" "acquire against an unusable driver exits 12"
t_assert_eq "" "$OUT" "nothing on stdout for an unusable driver"
t_assert_contains "$ERR" "DEFERRED: driver stubdown unusable: stub is down" "canonical DEFERRED line"
lease board
t_assert_contains "$OUT" "driver stubdown: DEFERRED unusable: stub is down" "board reports the unusable driver"
lease capacity --driver stubdown
t_assert_eq 12 "$RC" "capacity of an unusable driver exits 12"
lease acquire TY
t_assert_eq loop-1 "$OUT" "without --kind the first usable driver in discovery order is used"

# a stale drivers.d entry is reported and skipped
fresh
mkdir -p "$HARNESS_HOME/drivers.d"
printf '%s\n' "$work/no-such-root" >"$HARNESS_HOME/drivers.d/old.path"
lease drivers
t_assert_eq 0 "$RC" "drivers with a stale root"
t_assert_contains "$ERR" "stale driver root" "stale root reported"

# ---- register is idempotent and makes the drivers discoverable through drivers.d
fresh
mkdir -p "$work/plug/drivers"
ln -s "$PT/drivers/loopback" "$work/plug/drivers/loopback"
lease register --plugin-root "$work/plug"
t_assert_eq 0 "$RC" "register exit"
reg="$HARNESS_HOME/drivers.d/harness-testing.path"
t_assert_eq "$work/plug/drivers" "$(cat "$reg")" "register writes <plugin-root>/drivers"
cp "$reg" "$work/reg.before"
lease register --plugin-root "$work/plug"
t_assert_eq 0 "$RC" "second register exit"
t_assert_contains "$OUT" "already registered" "second register changes nothing"
t_assert_eq "" "$(diff "$work/reg.before" "$reg" || true)" "register file unchanged"
lease register --plugin-root "$work/nowhere"
t_assert_eq 2 "$RC" "register without a drivers directory"
lease register
t_assert_eq "$PT/drivers" "$(cat "$reg")" "register defaults to the plugin the script belongs to"
lease register --plugin-root "$work/plug"
OUT="$(HARNESS_DRIVER_DIRS="" "$BIN" drivers 2>&1 || true)"
t_assert_contains "$OUT" "loopback	usable" "drivers.d roots are searched"

# ---- delegated device ops go through the driver
fresh
lease acquire TS
t_assert_eq loop-1 "$OUT" "lease for the delegated ops"
lease shot TS "$work/shot.png"
t_assert_eq 0 "$RC" "delegated shot exit"
t_assert_eq yes "$([ -s "$work/shot.png" ] && echo yes || echo no)" "shot wrote a file through the driver"
t_assert_eq PNG "$(head -c 4 "$work/shot.png" | tail -c 3)" "the file is an image"
lease shot TS "$work/shot2.png" --width 100
t_assert_eq 0 "$RC" "delegated shot with --width"
lease ui TS
t_assert_contains "$OUT" "<node" "delegated ui prints text"
lease launch TS com.example.app
t_assert_eq 0 "$RC" "delegated launch"
t_assert_contains "$(cat "$HARNESS_HOME/pool/loopback/state/devices/loop-1/launched")" "com.example.app" "launch reached the driver"
printf 'x' >"$work/artifact.bin"
lease install TS "$work/artifact.bin"
t_assert_eq 0 "$RC" "delegated install"
lease logs TS --since 0
t_assert_eq 0 "$RC" "delegated logs"
t_assert_contains "$OUT" "fixture log line" "logs lines from the driver"
mkdir -p "$work/site"
lease serve TS "$work/site"
t_assert_contains "$OUT" "file://" "serve prints a URL"
lease shot TS "$work/bad-width.png" --width x
t_assert_eq 2 "$RC" "a driver usage error passes through"
lease acquire TT
lease shot TS --kind loopback --device loop-1 "$work/shot3.png"
t_assert_eq 0 "$RC" "explicit --kind and --device"
lease release TS
lease shot TS "$work/shot4.png"
t_assert_eq 4 "$RC" "no lease after release"

# a task with two leases must say which one
fresh
lease acquire TM
lease acquire TM --device loop-2
lease shot TM "$work/m.png"
t_assert_eq 2 "$RC" "several leases need a selection"
lease shot TM --device loop-2 "$work/m.png"
t_assert_eq 0 "$RC" "the selected lease is used"

# ---- the driver timeout kills a call that hangs
fresh
mk_stub "$HARNESS_HOME/drivers/slow" slow up "$REQ"
printf '%s\n' '#!/usr/bin/env bash' 'if [ "${1:-}" = detect ]; then echo "{\"usable\":true,\"reason\":\"slow\"}"; exit 0; fi' 'sleep 30' >"$HARNESS_HOME/drivers/slow/driver"
chmod +x "$HARNESS_HOME/drivers/slow/driver"
HARNESS_DRIVER_TIMEOUT=1 lease acquire TZ --kind slow --timeout 5
t_assert_eq 11 "$RC" "a driver call over HARNESS_DRIVER_TIMEOUT is killed (exit 11)"

t_summary
