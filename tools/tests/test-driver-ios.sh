#!/usr/bin/env bash
# Tests for the iOS driver (plugins/harness-testing/drivers/ios). Every case runs against the stub xcrun in
# fixtures/drivers/ios-stubs on a scratch PATH: no real simulator is booted, shut down, installed onto or
# listed, and no real device is touched. The OS probe is driven with HARNESS_FAKE_UNAME_S.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"
# shellcheck source=plugins/harness/lib/portable.sh
. "$root/plugins/harness/lib/portable.sh"

PT="$root/plugins/harness-testing"
SUITE="$PT/bin/harness-driver-check"
DDIR="$PT/drivers/ios"
DRIVER="$DDIR/driver"
STUBS="$here/fixtures/drivers/ios-stubs"
BASH_BIN="${BASH:-bash}"
chmod +x "$STUBS/xcrun"
work="$(t_tmpdir)"
unset HARNESS_FAKE_UNAME_S HARNESS_FAKE_RAM_FREE_MB HARNESS_FAKE_NOW HARNESS_IOS_RAM_MB HARNESS_IOS_MAX \
  HARNESS_HOST_RESERVE_MB HARNESS_BOOT_TIMEOUT HARNESS_DRIVER_TIMEOUT HARNESS_DRIVER_STATE_DIR \
  HARNESS_STUB_FIND_FAIL HARNESS_STUB_LIST_BAD HARNESS_STUB_DEVICECTL_FAIL HARNESS_STUB_BOOT_HANG || true

# Fixture ids (see simctl-devices.json and devicectl-devices.json).
SIM_FREE=11111111-0000-4000-8000-000000000001
SIM_BOOTED=11111111-0000-4000-8000-000000000003
SIM_PRO=11111111-0000-4000-8000-000000000004
REAL_ON=22222222-0000-4000-8000-0000000000aa
REAL_OFF=22222222-0000-4000-8000-0000000000bb

OUT=""
ERR=""
RC=0
ERRF="$work/stderr"

# drv <state-dir> [VAR=value ...] -- <op> [args...]: runs the driver on the stub PATH as a Darwin host.
drv() {
  local st="$1" pairs=()
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    pairs[${#pairs[@]}]="$1"
    shift
  done
  shift
  RC=0
  OUT="$(env PATH="$STUBS:$PATH" HARNESS_FAKE_UNAME_S=Darwin HARNESS_DRIVER_STATE_DIR="$st" \
    ${pairs[@]+"${pairs[@]}"} "$BASH_BIN" "$DRIVER" "$@" 2>"$ERRF" </dev/null)" || RC=$?
  ERR="$(cat "$ERRF")"
}

# newstate: a fresh driver state directory.
newstate() {
  local d
  d="$(t_tmpdir)"
  printf '%s\n' "$d"
}

# jfield <json> <key>: prints one top-level field of a JSON object.
jfield() {
  printf '%s' "$1" | python3 -I -c 'import json, sys; v = json.load(sys.stdin)[sys.argv[1]]; print(str(v).lower() if isinstance(v, bool) else v)' "$2"
}

calls() { # state-dir: the xcrun stub call log
  cat "$1/xcrun-stub.calls" 2>/dev/null || true
}

# only_serve_failed <output> <status>: the suite failed on the one check that needs a listener.
only_serve_failed() {
  local notok
  notok="$(printf '%s\n' "$1" | grep '^not ok' || true)"
  t_assert_eq 1 "$2" "conformance fails without a listener"
  t_assert_eq 1 "$(printf '%s\n' "$notok" | grep -c '^not ok' || true)" "one failed conformance check"
  t_assert_contains "$notok" "C6 serve prints one http:// or file:// URL" "the failed check is serve"
  t_assert_contains "$1" "# fail 1" "the suite summary counts one failure"
}

# plant [word]: starts a sleeping process that is not a child of this shell and prints its pid.
plant() {
  local ready i=0
  ready="$(mktemp "$work/ready.XXXXXX")"
  python3 -I -c 'import os, sys, time; os.unlink(sys.argv[1]); time.sleep(60)' "$ready" "$@" >/dev/null 2>&1 </dev/null &
  while [ -e "$ready" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  printf '%s\n' "$!"
}

pid_state() {
  if kill -0 "$1" 2>/dev/null; then printf 'alive\n'; else printf 'gone\n'; fi
}

# the stub must win over the real xcrun on the scratch PATH
t_assert_eq "$STUBS/xcrun" "$(PATH="$STUBS:$PATH" command -v xcrun)" "stub xcrun comes first on PATH"

# ---- driver.json
t_assert_eq "ios" "$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["name"])' "$DDIR/driver.json")" "driver.json name"
t_assert_exit 0 python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); sys.exit(0 if "ui" not in d["ops"] and d["platforms"] == ["darwin"] else 1)' "$DDIR/driver.json"

# ---- conformance suite: usable run (the faked Darwin makes detect usable on any host)
RC=0
OUT="$(HARNESS_FAKE_UNAME_S=Darwin "$BASH_BIN" "$SUITE" "$DDIR" --stubs "$STUBS" --expect-usable 2>&1)" || RC=$?
if t_can_bind; then
  t_assert_eq 0 "$RC" "conformance passes with --expect-usable"
  t_assert_contains "$OUT" "# fail 0" "conformance has no failed check"
else
  only_serve_failed "$OUT" "$RC"
  t_defer "driver conformance needs a loopback listener" "HARNESS_TEST_ONLY=test-driver-ios bash tools/tests/run.sh"
fi
t_assert_contains "$OUT" "C4 undeclared op ui exits 3" "conformance: ui is undeclared"
t_assert_contains "$OUT" "C6 attach of a listed id exits 0" "conformance: usable checks ran"
t_assert_contains "$OUT" "C6 shot creates a non-empty file" "conformance: shot ran"
t_assert_contains "$OUT" "C6 serve prints one http:// or file:// URL" "conformance: serve ran"
t_assert_contains "$OUT" "C6 logs exits 0" "conformance: logs ran"

# ---- conformance suite: Linux host is unusable, every other op exits 12
RC=0
OUT="$(HARNESS_FAKE_UNAME_S=Linux "$BASH_BIN" "$SUITE" "$DDIR" --stubs "$STUBS" 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "conformance passes on an unusable host without --expect-usable"
t_assert_contains "$OUT" "C5 unusable driver: list exits 12 with empty stdout" "Linux: C5 list"
t_assert_contains "$OUT" "C5 unusable driver: boot exits 12 with empty stdout" "Linux: C5 boot"
t_assert_contains "$OUT" "C5 unusable driver: serve exits 12 with empty stdout" "Linux: C5 serve"
RC=0
OUT="$(HARNESS_FAKE_UNAME_S=Linux "$BASH_BIN" "$SUITE" "$DDIR" --stubs "$STUBS" --expect-usable 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "Linux fails with --expect-usable"

# ---- Linux: detect says unusable, every op exits 12 with empty stdout, no xcrun call is made
st="$(newstate)"
drv "$st" HARNESS_FAKE_UNAME_S=Linux -- detect
t_assert_eq 0 "$RC" "Linux detect exits 0"
t_assert_eq false "$(jfield "$OUT" usable)" "Linux detect usable:false"
t_assert_contains "$(jfield "$OUT" reason)" "macOS" "Linux detect names macOS"
for op in list capacity boot; do
  drv "$st" HARNESS_FAKE_UNAME_S=Linux -- "$op"
  t_assert_eq 12 "$RC" "Linux $op exits 12"
  t_assert_eq "" "$OUT" "Linux $op prints nothing"
done
for op in attach release logs; do
  drv "$st" HARNESS_FAKE_UNAME_S=Linux -- "$op" "$SIM_BOOTED"
  t_assert_eq 12 "$RC" "Linux $op exits 12"
done
drv "$st" HARNESS_FAKE_UNAME_S=Linux -- install "$SIM_BOOTED" "$work/app"
t_assert_eq 12 "$RC" "Linux install exits 12"
drv "$st" HARNESS_FAKE_UNAME_S=Linux -- boot --harness-bad-flag
t_assert_eq 12 "$RC" "unusable host (12) is answered before argument validation (2)"
drv "$st" HARNESS_FAKE_UNAME_S=Linux -- ui "$SIM_BOOTED"
t_assert_eq 3 "$RC" "Linux ui exits 3 (not declared, checked before the host)"
drv "$st" HARNESS_FAKE_UNAME_S=Linux -- no-such-op
t_assert_eq 2 "$RC" "Linux unknown op exits 2"
t_assert_eq "" "$(calls "$st")" "Linux makes no xcrun call"

# ---- Darwin detect
st="$(newstate)"
drv "$st" -- detect
t_assert_eq 0 "$RC" "detect exits 0"
t_assert_eq true "$(jfield "$OUT" usable)" "detect usable:true"
t_assert_eq 99.1 "$(jfield "$OUT" version)" "detect version from the Xcode answer"
t_assert_contains "$(jfield "$OUT" reason)" "4 available, 1 booted" "detect counts iOS simulators only"
t_assert_contains "$(jfield "$OUT" reason)" "real devices: 2" "detect counts real devices (simulated entries skipped)"
drv "$st" -- detect --harness-bad-flag
t_assert_eq 2 "$RC" "detect with an unknown flag exits 2"
drv "$st" HARNESS_STUB_FIND_FAIL=1 -- detect
t_assert_eq 0 "$RC" "detect exits 0 when simctl cannot be found"
t_assert_eq false "$(jfield "$OUT" usable)" "detect usable:false without simctl"
t_assert_contains "$(jfield "$OUT" reason)" "xcrun simctl" "detect names xcrun simctl"
drv "$st" HARNESS_STUB_LIST_BAD=1 -- detect
t_assert_eq false "$(jfield "$OUT" usable)" "detect usable:false on unparsable simulator JSON"
drv "$st" HARNESS_STUB_FIND_FAIL=1 -- list
t_assert_eq 12 "$RC" "list exits 12 when simctl cannot be found"
drv "$st" HARNESS_STUB_DEVICECTL_FAIL=1 -- detect
t_assert_eq true "$(jfield "$OUT" usable)" "detect stays usable without devicectl"
t_assert_contains "$(jfield "$OUT" reason)" "not listed" "detect says real devices are not listed"

# ---- list
drv "$st" -- list
t_assert_eq 0 "$RC" "list exits 0"
t_assert_contains "$OUT" "$SIM_BOOTED	online	iPhone 17 iOS 27.2" "list: booted simulator is online with name and runtime"
t_assert_contains "$OUT" "$SIM_FREE	offline	iPhone 16e iOS 26.1" "list: shut down simulator is offline"
t_assert_contains "$OUT" "$REAL_ON	online	real" "list: real device appended with label real"
t_assert_contains "$OUT" "$REAL_OFF	offline	real" "list: unavailable real device is offline"
t_assert_not_contains "$OUT" "Watch" "list: only iOS runtimes"
t_assert_eq 1 "$(printf '%s\n' "$OUT" | grep -c "^$SIM_FREE" || true)" "list: a simulator devicectl also lists appears once"
drv "$st" HARNESS_STUB_DEVICECTL_FAIL=1 -- list
t_assert_eq 0 "$RC" "list exits 0 without devicectl"
t_assert_not_contains "$OUT" "real" "list: no real devices without devicectl"
drv "$st" -- list --harness-bad-flag
t_assert_eq 2 "$RC" "list with an argument exits 2"

# ---- attach
drv "$st" -- attach "$SIM_BOOTED"
t_assert_eq 0 "$RC" "attach of a booted simulator exits 0"
t_assert_eq "$SIM_BOOTED" "$OUT" "attach prints the id"
drv "$st" -- attach "$SIM_FREE"
t_assert_eq 10 "$RC" "attach of a shut down simulator exits 10"
drv "$st" -- attach "$REAL_ON"
t_assert_eq 0 "$RC" "attach of a connected real device exits 0"
drv "$st" -- attach "$REAL_OFF"
t_assert_eq 10 "$RC" "attach of an unavailable real device exits 10"
drv "$st" -- attach nope-xyz
t_assert_eq 10 "$RC" "attach of an unknown id exits 10"
drv "$st" -- attach
t_assert_eq 2 "$RC" "attach without an id exits 2"
drv "$st" -- attach -x
t_assert_eq 2 "$RC" "attach with a bad id exits 2"

# ---- ui is not declared
drv "$st" -- ui "$SIM_BOOTED"
t_assert_eq 3 "$RC" "ui exits 3"
t_assert_eq "" "$OUT" "ui prints nothing"

# ---- capacity table (one simulator is booted in the fixture; max 2, RAM 2048 per simulator, reserve 4096)
cap() { # free-mb [VAR=value ...]
  local free="$1"
  shift
  drv "$st" HARNESS_FAKE_RAM_FREE_MB="$free" ${1+"$@"} -- capacity
}
cap 0
t_assert_eq 0 "$OUT" "capacity: no free RAM"
cap 4096
t_assert_eq 0 "$OUT" "capacity: free RAM equals the reserve"
cap 6143
t_assert_eq 0 "$OUT" "capacity: one MB short of one simulator"
cap 6144
t_assert_eq 1 "$OUT" "capacity: exactly one simulator of RAM"
cap 8192
t_assert_eq 1 "$OUT" "capacity: RAM for two but only one slot left under the cap"
cap 8192 HARNESS_IOS_MAX=5
t_assert_eq 2 "$OUT" "capacity: RAM bound with a higher cap"
cap 100000 HARNESS_IOS_MAX=5
t_assert_eq 4 "$OUT" "capacity: cap bound (5 minus one booted)"
cap 100000 HARNESS_IOS_MAX=1
t_assert_eq 0 "$OUT" "capacity: cap already reached"
cap 100000 HARNESS_IOS_MAX=0
t_assert_eq 0 "$OUT" "capacity: cap zero"
cap 10000 HARNESS_IOS_MAX=5 HARNESS_IOS_RAM_MB=1024 HARNESS_HOST_RESERVE_MB=1000
t_assert_eq 4 "$OUT" "capacity: RAM per simulator and reserve are tunable"
cap 100000 HARNESS_IOS_RAM_MB=abc
t_assert_eq 2 "$RC" "capacity: bad HARNESS_IOS_RAM_MB exits 2"
cap abc
t_assert_eq 2 "$RC" "capacity: bad free RAM exits 2"
drv "$st" -- capacity --harness-bad-flag
t_assert_eq 2 "$RC" "capacity with an argument exits 2"
drv "$st" -- capacity
t_assert_eq 0 "$RC" "capacity with measured RAM exits 0"
case "$OUT" in
  '' | *[!0-9]*) t_assert_eq "an integer" "[$OUT]" "capacity prints an integer" ;;
  *) t_assert_eq 1 1 "capacity prints an integer" ;;
esac

# ---- boot, capacity drop, release shuts down only what this driver booted
st="$(newstate)"
drv "$st" -- boot --harness-bad-flag
t_assert_eq 2 "$RC" "boot with an unknown flag exits 2"
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=1 -- boot
t_assert_eq 1 "$RC" "boot exits 1 with no capacity left"
t_assert_eq "" "$OUT" "boot without capacity prints nothing"
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=3 -- boot --spec "no such phone"
t_assert_eq 1 "$RC" "boot of an unknown spec exits 1"
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=3 -- boot --spec "$SIM_BOOTED"
t_assert_eq 1 "$RC" "boot refuses a simulator that is already booted"
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=3 -- boot --spec
t_assert_eq 2 "$RC" "boot --spec without a value exits 2"
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=3 -- boot
t_assert_eq 0 "$RC" "boot exits 0"
t_assert_eq "$SIM_PRO" "$OUT" "boot without a spec picks the newest shut down iPhone"
t_assert_contains "$(calls "$st")" "simctl boot $SIM_PRO" "boot called xcrun simctl boot"
t_assert_contains "$(calls "$st")" "simctl bootstatus $SIM_PRO -b" "boot waited with bootstatus -b"
t_assert_contains "$(cat "$st/booted")" "$SIM_PRO" "boot recorded the id in the state dir"
drv "$st" -- list
t_assert_contains "$OUT" "$SIM_PRO	online	" "list shows the booted simulator online"
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=2 -- capacity
t_assert_eq 0 "$OUT" "capacity drops to 0 once two simulators are booted"
drv "$st" -- release "$SIM_BOOTED"
t_assert_eq 0 "$RC" "release of a simulator this driver did not boot exits 0"
t_assert_not_contains "$(calls "$st")" "shutdown $SIM_BOOTED" "release leaves a foreign booted simulator alone"
drv "$st" -- attach "$SIM_BOOTED"
t_assert_eq 0 "$RC" "the foreign simulator is still booted"
drv "$st" -- release "$SIM_PRO"
t_assert_eq 0 "$RC" "release of a simulator this driver booted exits 0"
t_assert_contains "$(calls "$st")" "simctl shutdown $SIM_PRO" "release shut down the booted simulator"
drv "$st" -- attach "$SIM_PRO"
t_assert_eq 10 "$RC" "the released simulator is offline"
drv "$st" -- release "$SIM_PRO"
t_assert_eq 0 "$RC" "release is idempotent"
t_assert_eq 1 "$(calls "$st" | grep -c "simctl shutdown" || true)" "release shut down exactly once"
drv "$st" -- release nope-xyz
t_assert_eq 0 "$RC" "release of an unknown id exits 0"
drv "$st" -- release
t_assert_eq 2 "$RC" "release without an id exits 2"

# boot by name and by UDID
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=3 -- boot --spec "iPhone 16e"
t_assert_eq "$SIM_FREE" "$OUT" "boot --spec by name"
drv "$st" -- release "$SIM_FREE"
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=3 -- boot --spec "$SIM_FREE"
t_assert_eq "$SIM_FREE" "$OUT" "boot --spec by UDID"
drv "$st" -- release "$SIM_FREE"

# boot timeout: exit 11, the recorded simulator is shut down by release
st="$(newstate)"
drv "$st" HARNESS_FAKE_RAM_FREE_MB=100000 HARNESS_IOS_MAX=3 HARNESS_STUB_BOOT_HANG=1 HARNESS_BOOT_TIMEOUT=1 -- boot
t_assert_eq 11 "$RC" "boot exits 11 on timeout"
drv "$st" -- release "$SIM_PRO"
t_assert_contains "$(calls "$st")" "simctl shutdown $SIM_PRO" "release cleans up after a boot timeout"

# ---- install and launch
st="$(newstate)"
printf 'app\n' >"$work/app"
drv "$st" -- install "$SIM_BOOTED" "$work/app"
t_assert_eq 0 "$RC" "install on a booted simulator exits 0"
t_assert_contains "$(calls "$st")" "simctl install $SIM_BOOTED $work/app" "install uses xcrun simctl install"
drv "$st" -- install "$SIM_FREE" "$work/app"
t_assert_eq 10 "$RC" "install on a shut down simulator exits 10"
drv "$st" -- install "$REAL_ON" "$work/app"
t_assert_eq 0 "$RC" "install on a real device exits 0"
t_assert_contains "$(calls "$st")" "devicectl device install app --device $REAL_ON $work/app" "install on a real device uses devicectl"
drv "$st" -- install "$SIM_BOOTED" "$work/missing"
t_assert_eq 2 "$RC" "install of a missing app exits 2"
drv "$st" -- install
t_assert_eq 2 "$RC" "install without arguments exits 2"
drv "$st" -- launch "$SIM_BOOTED" com.example.app one two
t_assert_eq 0 "$RC" "launch on a booted simulator exits 0"
t_assert_eq "" "$OUT" "launch keeps stdout empty"
t_assert_contains "$(calls "$st")" "simctl launch $SIM_BOOTED com.example.app one two" "launch passes bundle id and arguments"
drv "$st" -- launch "$REAL_ON" com.example.app
t_assert_eq 0 "$RC" "launch on a real device exits 0"
t_assert_contains "$(calls "$st")" "devicectl device process launch --device $REAL_ON com.example.app" "launch on a real device uses devicectl"
drv "$st" -- launch "$SIM_BOOTED"
t_assert_eq 2 "$RC" "launch without a bundle id exits 2"

# ---- shot
drv "$st" -- shot "$SIM_BOOTED" "$work/shot.png"
t_assert_eq 0 "$RC" "shot of a booted simulator exits 0"
t_assert_eq 1 "$([ -s "$work/shot.png" ] && echo 1 || echo 0)" "shot wrote a non-empty file"
t_assert_contains "$(calls "$st")" "simctl io $SIM_BOOTED screenshot --type=png $work/shot.png" "shot uses xcrun simctl io"
drv "$st" -- shot "$REAL_ON" "$work/real.png"
t_assert_eq 3 "$RC" "shot on a real device exits 3"
t_assert_eq 0 "$([ -e "$work/real.png" ] && echo 1 || echo 0)" "shot on a real device writes nothing"
drv "$st" -- shot "$SIM_FREE" "$work/off.png"
t_assert_eq 10 "$RC" "shot of a shut down simulator exits 10"
drv "$st" -- shot "$SIM_BOOTED" "$work/shot.png" --width abc
t_assert_eq 2 "$RC" "shot with a bad width exits 2"
drv "$st" -- shot "$SIM_BOOTED" "$work/no-such-dir/x.png"
t_assert_eq 2 "$RC" "shot into a missing directory exits 2"
drv "$st" -- shot
t_assert_eq 2 "$RC" "shot without arguments exits 2"

# ---- logs
drv "$st" -- logs "$SIM_BOOTED"
t_assert_eq 0 "$RC" "logs of a booted simulator exits 0"
t_assert_contains "$OUT" "stub log line one" "logs prints the simulator log"
t_assert_contains "$(calls "$st")" "log show --last 300s" "logs is bounded (default 300 s)"
drv "$st" HARNESS_FAKE_NOW=1000 -- logs "$SIM_BOOTED" --since 940
t_assert_contains "$(calls "$st")" "log show --last 60s" "logs --since becomes a bounded window"
drv "$st" HARNESS_FAKE_NOW=1000000 -- logs "$SIM_BOOTED" --since 1
t_assert_contains "$(calls "$st")" "log show --last 3600s" "logs window is capped at an hour"
drv "$st" -- logs "$REAL_ON"
t_assert_eq 3 "$RC" "logs on a real device exits 3"
drv "$st" -- logs "$SIM_BOOTED" --since abc
t_assert_eq 2 "$RC" "logs with a bad --since exits 2"
drv "$st" -- logs "$SIM_FREE"
t_assert_eq 10 "$RC" "logs of a shut down simulator exits 10"

# ---- serve and release stop the server this driver started
mkdir -p "$work/site"
printf '<html>ios-serve-test</html>\n' >"$work/site/index.html"
drv "$st" -- serve "$SIM_BOOTED" "$work/site"
if t_can_bind; then
  t_assert_eq 0 "$RC" "serve exits 0"
  url="$OUT"
  case "$url" in
    http://127.0.0.1:*/) t_assert_eq 1 1 "serve prints a loopback URL" ;;
    *) t_assert_eq "http://127.0.0.1:<port>/" "$url" "serve prints a loopback URL" ;;
  esac
  page="$(python3 -I -c 'import sys, urllib.request; print(urllib.request.urlopen(sys.argv[1], timeout=5).read().decode())' "$url" 2>&1 || true)"
  t_assert_contains "$page" "ios-serve-test" "the served page is reachable"
  pid="$(cat "$st/serve/$SIM_BOOTED.pid")"
  t_assert_exit 0 kill -0 "$pid"
  drv "$st" -- release "$SIM_BOOTED"
  t_assert_eq 0 "$RC" "release stops the server"
  tries=0
  while [ "$tries" -lt 30 ] && kill -0 "$pid" 2>/dev/null; do
    sleep 0.1
    tries=$((tries + 1))
  done
  t_assert_exit 1 kill -0 "$pid"
  t_assert_eq 0 "$([ -e "$st/serve/$SIM_BOOTED.pid" ] && echo 1 || echo 0)" "release removed the pid file"
else
  t_assert_eq 1 "$RC" "serve fails without a listener"
  t_assert_eq "" "$OUT" "serve without a listener prints no URL"
  t_assert_eq 0 "$([ -e "$st/serve/$SIM_BOOTED.pid" ] && echo 1 || echo 0)" "serve without a listener leaves no pid file"
  drv "$st" -- release "$SIM_BOOTED"
  t_assert_eq 0 "$RC" "release without a server exits 0"
  t_defer "serve needs a loopback listener" "HARNESS_TEST_ONLY=test-driver-ios bash tools/tests/run.sh"
fi
drv "$st" -- serve "$REAL_ON" "$work/site"
t_assert_eq 3 "$RC" "serve on a real device exits 3"
drv "$st" -- serve "$SIM_BOOTED" "$work/missing-dir"
t_assert_eq 2 "$RC" "serve of a missing directory exits 2"
drv "$st" -- serve "$SIM_FREE" "$work/site"
t_assert_eq 10 "$RC" "serve on a shut down simulator exits 10"

# ---- devicectl writes to a file: the list arrives with /dev/stdout refused and nothing is left behind
mkdir -p "$work/nostdout" "$work/tmp-empty"
# shellcheck disable=SC2016 # literal text of the generated stub
{
  printf '#!/usr/bin/env bash\nset -euo pipefail\n'
  printf 'for a in "$@"; do [ "$a" != /dev/stdout ] || exit 1; done\n'
  printf 'if [ "${1:-} ${2:-}" = "devicectl list" ]; then printf "devicectl-noise\\n"; fi\n'
  printf 'exec "%s/xcrun" "$@"\n' "$STUBS"
} >"$work/nostdout/xcrun"
chmod +x "$work/nostdout/xcrun"
t_assert_exit 1 "$work/nostdout/xcrun" devicectl list devices -j /dev/stdout

stn="$(newstate)"
drv "$stn" PATH="$work/nostdout:$STUBS:$PATH" TMPDIR="$work/tmp-empty" -- list
t_assert_eq 0 "$RC" "devicectl: list exits 0 with /dev/stdout refused"
t_assert_contains "$OUT" "$REAL_ON	online	real" "devicectl: connected real device listed"
t_assert_contains "$OUT" "$REAL_OFF	offline	real" "devicectl: unavailable real device listed"
t_assert_not_contains "$OUT" "devicectl-noise" "devicectl: its table output is discarded"
t_assert_contains "$(calls "$stn")" "devicectl list devices -j " "devicectl: the call reached the stub"
t_assert_eq "" "$(find "$stn" -name '*devicectl*')" "devicectl: no temporary file is left in the state directory"
t_assert_eq "" "$(find "$work/tmp-empty" -mindepth 1)" "devicectl: no temporary file is left in TMPDIR"

stn="$(newstate)"
drv "$stn" PATH="$work/nostdout:$STUBS:$PATH" TMPDIR="$work/tmp-empty" HARNESS_STUB_DEVICECTL_FAIL=1 -- list
t_assert_eq 0 "$RC" "devicectl: list exits 0 when the call fails"
t_assert_not_contains "$OUT" "real" "devicectl: a failed call lists no real device"
t_assert_contains "$ERR" "devicectl unavailable" "devicectl: list says real devices are not listed"
t_assert_eq "" "$(find "$stn" -name '*devicectl*')" "devicectl: a failed call leaves nothing in the state directory"

# detect may run without a state directory: the file then lives under TMPDIR
drv "" PATH="$work/nostdout:$STUBS:$PATH" TMPDIR="$work/tmp-empty" -- detect
t_assert_eq 0 "$RC" "devicectl: detect exits 0 without a state directory"
t_assert_contains "$(jfield "$OUT" reason)" "real devices: 2" "devicectl: detect counts them without a state directory"
t_assert_eq "" "$(find "$work/tmp-empty" -mindepth 1)" "devicectl: detect leaves nothing in TMPDIR"

# ---- a release signals a recorded pid only while its command line still names the server
mkdir -p "$work/refused-ps" "$work/blind"
printf '#!/bin/sh\nexit 1\n' >"$work/refused-ps/ps"
cp "$work/refused-ps/ps" "$work/blind/ps"
printf '#!/bin/sh\nprintf "Unknown\\n"\n' >"$work/blind/uname"
chmod +x "$work/refused-ps/ps" "$work/blind/ps" "$work/blind/uname"

PID=""
stp=""
# plant_record [word]: a fresh state directory with a planted process recorded as the server.
plant_record() {
  stp="$(newstate)"
  PID="$(plant ${1+"$1"})"
  mkdir -p "$stp/serve"
  printf '%s\n' "$PID" >"$stp/serve/$SIM_BOOTED.pid"
}

plant_record
t_assert_contains "$(PATH="$work/refused-ps:$PATH" h_proc cmdline "$PID")" "time.sleep" "the planted command line is readable"
drv "$stp" PATH="$work/refused-ps:$STUBS:$PATH" -- release "$SIM_BOOTED"
sleep 0.5
t_assert_eq 0 "$RC" "another command: release exits 0"
t_assert_eq alive "$(pid_state "$PID")" "another command: serve pid stays alive"
t_assert_eq 0 "$([ -e "$stp/serve/$SIM_BOOTED.pid" ] && echo 1 || echo 0)" "another command: the pid file is removed"
kill "$PID" 2>/dev/null || true

plant_record http.server
rc=0
PATH="$work/blind:$PATH" h_proc cmdline "$PID" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "the stubs make the planted command line unreadable"
drv "$stp" PATH="$work/blind:$STUBS:$PATH" -- release "$SIM_BOOTED"
sleep 0.5
t_assert_eq 0 "$RC" "unreadable command line: release exits 0"
t_assert_eq alive "$(pid_state "$PID")" "unreadable command line: serve pid stays alive"
t_assert_eq 0 "$([ -e "$stp/serve/$SIM_BOOTED.pid" ] && echo 1 || echo 0)" "unreadable command line: the pid file is removed"
kill "$PID" 2>/dev/null || true

# the control: the same read lets a release stop a process whose command line holds the guard word
plant_record http.server
drv "$stp" PATH="$work/refused-ps:$STUBS:$PATH" -- release "$SIM_BOOTED"
t_assert_eq 0 "$RC" "matching command line: release exits 0"
tries=0
while [ "$tries" -lt 30 ] && kill -0 "$PID" 2>/dev/null; do
  sleep 0.1
  tries=$((tries + 1))
done
t_assert_eq gone "$(pid_state "$PID")" "matching command line: serve pid is stopped"
kill "$PID" 2>/dev/null || true

# ---- the driver never touches a real device or simulator in these tests: every xcrun call went to the stub
t_assert_contains "$(calls "$st")" "--find simctl" "calls went through the stub xcrun"

t_summary
