#!/usr/bin/env bash
# Tests for the Android driver (plugins/harness-testing/drivers/android). Every case runs against the stub
# adb and emulator in fixtures/drivers/android-stubs on a scratch PATH and a scratch HOME: no real adb,
# no real emulator, no device and no adb server is ever touched.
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
ADIR="$PT/drivers/android"
DRV="$ADIR/driver"
STUBS="$here/fixtures/drivers/android-stubs"
BASH_BIN="${BASH:-bash}"
work="$(h_realpath "$(t_tmpdir)")"

unset ANDROID_SDK_ROOT ANDROID_HOME ANDROID_ADB_SERVER_PORT ANDROID_STUB_STATE ANDROID_STUB_UI_FAIL \
  ANDROID_STUB_INSTALL_FAIL ANDROID_STUB_LAUNCH_ERROR ANDROID_STUB_NO_PM ANDROID_STUB_BOOT_NEVER \
  DEVICE_EMU_RAM_MB DEVICE_EMU_CORES DEVICE_HOST_RESERVE_MB DEVICE_HOST_RESERVE_CORES DEVICE_MAX_EMULATORS \
  DEVICE_BOOT_TIMEOUT DEVICE_SHOT_WIDTH DEVICE_AVD DEVICE_FAKE_RAM_FREE_MB DEVICE_FAKE_NCPU \
  DEVICE_FAKE_CAPACITY HARNESS_DRIVER_STATE_DIR HARNESS_DRIVER_TIMEOUT || true
mkdir -p "$work/home" "$work/empty"
export HOME="$work/home"
export HARNESS_ANDROID_ASSUME_SERVER=1
ORIG_PATH="$PATH"
PATH="$STUBS:$ORIG_PATH"
export PATH

# Safety net: the stub must win over any real adb, and no real emulator may be reachable in these runs.
t_assert_eq "$STUBS/adb" "$(command -v adb)" "the stub adb is first on PATH"
if command -v emulator >/dev/null 2>&1 && [ "$(command -v emulator)" != "$STUBS/emulator" ]; then
  echo "refusing to run: a real emulator is on PATH" >&2
  exit 1
fi

OUT=""
ERR=""
RC=0
# drv <args...>: runs the driver; stdout in OUT, stderr in ERR, status in RC.
# Environment overrides go before the call: DEVICE_FAKE_NCPU=4 drv capacity
drv() {
  RC=0
  OUT="$("$BASH_BIN" "$DRV" "$@" 2>"$work/err")" || RC=$?
  ERR="$(cat "$work/err")"
}

WORLD=0
STUB_STATE=""
ST=""
# world <row>...: fresh stub device table and driver state dir; a row is serial|state|model|boot.
world() {
  local row
  WORLD=$((WORLD + 1))
  STUB_STATE="$work/stub-$WORLD"
  ST="$work/state-$WORLD"
  mkdir -p "$STUB_STATE" "$ST"
  : >"$STUB_STATE/devices"
  for row in "$@"; do
    printf '%s\n' "$row" | tr '|' '\t' >>"$STUB_STATE/devices"
  done
  export ANDROID_STUB_STATE="$STUB_STATE"
  export HARNESS_DRIVER_STATE_DIR="$ST"
}

# stub_has <serial>: true when the stub device table still lists the serial.
stub_has() {
  grep -q "^$1	" "$STUB_STATE/devices"
}

png_width() {
  python3 -I -c '
import struct, sys
with open(sys.argv[1], "rb") as fh:
    print(struct.unpack(">I", fh.read(24)[16:20])[0])
' "$1"
}

json_field() { # <json> <key>: value as text, "true"/"false" for booleans
  JSON_TEXT="$1" python3 -I -c '
import json, os, sys
v = json.loads(os.environ["JSON_TEXT"])[sys.argv[1]]
print(("true" if v else "false") if isinstance(v, bool) else v)
' "$2"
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

# can_resize <png>: succeeds when sips or convert can write a resized copy in this session.
can_resize() {
  local out="$work/probe.png"
  rm -f "$out"
  if h_have sips && sips --resampleWidth 100 "$1" --out "$out" >/dev/null 2>&1 && [ -s "$out" ]; then
    return 0
  fi
  h_have convert && convert "$1" -resize 100x "$out" >/dev/null 2>&1 && [ -s "$out" ]
}

LIVE="emulator-5554|device|Pixel_9|1"
PHONE="R58M1234ABC|device|Pixel_8|1"

# ---- conformance suite against the stubs (usable branch, C6), and the repo wrapper
OUT="$("$BASH_BIN" "$SUITE" "$ADIR" --stubs "$STUBS" --expect-usable 2>&1)" || RC=$?
t_assert_contains "$OUT" "C6 serve prints one http:// or file:// URL" "C6 exercised the usable checks"
if t_can_bind; then
  t_assert_contains "$OUT" "# fail 0" "conformance suite has no failed check"
  t_assert_exit 0 "$BASH_BIN" "$here/driver-conformance.sh" "$ADIR" --stubs "$STUBS" --expect-usable
else
  only_serve_failed "$OUT" "$RC"
  RC=0
  OUT="$("$BASH_BIN" "$here/driver-conformance.sh" "$ADIR" --stubs "$STUBS" --expect-usable 2>&1)" || RC=$?
  only_serve_failed "$OUT" "$RC"
  t_defer "driver conformance needs a loopback listener" "HARNESS_TEST_ONLY=test-driver-android bash tools/tests/run.sh"
fi

# ---- driver.json
t_assert_eq android "$(json_field "$(cat "$ADIR/driver.json")" name)" "driver.json name"
t_assert_exit 0 python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["interface"] == 1 and d["needs"] == ["adb"] and d["platforms"] == ["darwin", "linux"]
need = "detect list attach release capacity boot install launch shot ui logs serve".split()
assert d["ops"] == need
' "$ADIR/driver.json"

# ---- check order with the real adb out of reach: empty PATH
world "$LIVE"
EMPTY_ENV_PATH="$work/empty"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" detect 2>/dev/null)" || RC=$?
t_assert_eq 0 "$RC" "detect on an empty PATH exits 0"
t_assert_eq false "$(json_field "$OUT" usable)" "detect on an empty PATH says usable:false"
t_assert_contains "$OUT" "adb not found" "unusable reason names the missing adb"
t_assert_contains "$OUT" "platform-tools" "unusable reason carries the install hint"
t_assert_eq 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "detect prints one line"
for op in list capacity boot; do
  RC=0
  OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" "$op" 2>/dev/null)" || RC=$?
  t_assert_eq 12 "$RC" "$op on an empty PATH exits 12"
  t_assert_eq "" "$OUT" "$op on an empty PATH prints nothing"
done
for op in attach release ui logs; do
  RC=0
  OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" "$op" emulator-5554 2>/dev/null)" || RC=$?
  t_assert_eq 12 "$RC" "$op on an empty PATH exits 12"
  t_assert_eq "" "$OUT" "$op on an empty PATH prints nothing"
done
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" install emulator-5554 "$here/lib.sh" 2>/dev/null)" || RC=$?
t_assert_eq 12 "$RC" "install on an empty PATH exits 12"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" launch emulator-5554 pkg 2>/dev/null)" || RC=$?
t_assert_eq 12 "$RC" "launch on an empty PATH exits 12"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" shot emulator-5554 "$work/x.png" 2>/dev/null)" || RC=$?
t_assert_eq 12 "$RC" "shot on an empty PATH exits 12"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" serve emulator-5554 "$work" 2>/dev/null)" || RC=$?
t_assert_eq 12 "$RC" "serve on an empty PATH exits 12"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" list --bad-flag 2>/dev/null)" || RC=$?
t_assert_eq 12 "$RC" "unusable (12) wins over argument validation (2)"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" no-such-op 2>/dev/null)" || RC=$?
t_assert_eq 2 "$RC" "unknown op exits 2 even when unusable"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$DRV" detect --bad-flag 2>/dev/null)" || RC=$?
t_assert_eq 2 "$RC" "detect with an argument exits 2"

# undeclared op (3) wins over unusable (12): scratch copy without shot
mkdir -p "$work/pt/drivers" "$work/pt/lib"
cp -R "$ADIR" "$work/pt/drivers/android-min"
cp "$PT/lib/portable.sh" "$work/pt/lib/portable.sh"
python3 -I -c '
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["ops"] = [o for o in d["ops"] if o != "shot"]
open(p, "w").write(json.dumps(d))
' "$work/pt/drivers/android-min/driver.json"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" "$BASH_BIN" "$work/pt/drivers/android-min/driver" shot x "$work/x.png" 2>/dev/null)" || RC=$?
t_assert_eq 3 "$RC" "undeclared op exits 3 before the unusable check"
drv shot emulator-5554 "$work/x.png"
t_assert_eq 0 "$RC" "the unmodified driver still declares shot"
RC=0
OUT="$("$BASH_BIN" "$work/pt/drivers/android-min/driver" shot emulator-5554 "$work/x.png" 2>/dev/null)" || RC=$?
t_assert_eq 3 "$RC" "undeclared op exits 3 on a usable host too"

# ---- detect with stubs
world "$LIVE" "$PHONE" "emulator-5556|offline|Stub|1"
drv detect
t_assert_eq 0 "$RC" "detect exits 0"
t_assert_eq true "$(json_field "$OUT" usable)" "detect with the stub adb says usable:true"
t_assert_eq 1.0.41 "$(json_field "$OUT" version)" "detect reports the adb version"
t_assert_contains "$(json_field "$OUT" reason)" "2 device(s) online" "detect counts online devices only"
t_assert_contains "$(json_field "$OUT" reason)" "emulator at" "detect names the emulator binary"
: >"$STUB_STATE/calls"
drv detect
t_assert_not_contains "$(cat "$STUB_STATE/calls")" "start-server" "detect never starts the adb server"

# server probe: without the assume hook a closed port means no adb call at all
: >"$STUB_STATE/calls"
RC=0
OUT="$(HARNESS_ANDROID_ASSUME_SERVER=0 ANDROID_ADB_SERVER_PORT=1 "$BASH_BIN" "$DRV" detect 2>/dev/null)" || RC=$?
t_assert_eq 0 "$RC" "detect with a closed server port exits 0"
t_assert_eq true "$(json_field "$OUT" usable)" "closed server port is still usable"
t_assert_contains "$OUT" "adb server not running; start it to list devices" "closed port reason"
t_assert_not_contains "$(cat "$STUB_STATE/calls")" "devices" "closed port: adb devices is never called"

# SDK discovery: adb only under ANDROID_SDK_ROOT
mkdir -p "$work/sdk/platform-tools" "$work/sdk/emulator" "$work/sdkpath"
printf '#!/bin/sh\necho "Android Debug Bridge version 1.0.41"\n' >"$work/sdk/platform-tools/adb"
chmod +x "$work/sdk/platform-tools/adb"
# a PATH with the helper tools but no adb at all
ln -s "$(command -v python3)" "$work/sdkpath/python3"
ln -s "$(command -v awk)" "$work/sdkpath/awk"
RC=0
OUT="$(PATH="$work/sdkpath" ANDROID_SDK_ROOT="$work/sdk" "$BASH_BIN" "$DRV" detect 2>/dev/null)" || RC=$?
t_assert_eq true "$(json_field "$OUT" usable)" "adb in the SDK platform-tools counts"
t_assert_contains "$OUT" "$work/sdk/platform-tools/adb" "reason names the SDK adb"
t_assert_contains "$OUT" "emulator not found" "reason says boot is unavailable without the emulator"
RC=0
OUT="$(PATH="$EMPTY_ENV_PATH" ANDROID_HOME="$work/sdk-none" "$BASH_BIN" "$DRV" detect 2>/dev/null)" || RC=$?
t_assert_eq false "$(json_field "$OUT" usable)" "an SDK dir without adb stays unusable"

# ---- state dir and usage
world "$LIVE"
RC=0
OUT="$(env -u HARNESS_DRIVER_STATE_DIR "$BASH_BIN" "$DRV" list 2>/dev/null)" || RC=$?
t_assert_eq 2 "$RC" "list without a state dir exits 2"
drv list --bad-flag
t_assert_eq 2 "$RC" "list with an argument exits 2"
drv capacity --bad-flag
t_assert_eq 2 "$RC" "capacity with an argument exits 2"
drv attach
t_assert_eq 2 "$RC" "attach without an id exits 2"
drv attach -x
t_assert_eq 2 "$RC" "attach with a bad id exits 2"
drv release
t_assert_eq 2 "$RC" "release without an id exits 2"

# ---- list and attach
world "$LIVE" "$PHONE" "emulator-5556|offline|Stub Tablet|1" "192.168.0.5:5555|device|Net|1" "ZX1|unauthorized|Locked|1"
drv list
t_assert_eq 0 "$RC" "list exits 0"
t_assert_contains "$OUT" "emulator-5554	online	Pixel 9" "list: online emulator with its model as label"
t_assert_contains "$OUT" "R58M1234ABC	online	Pixel 8" "list: physical device is online"
t_assert_contains "$OUT" "emulator-5556	offline	" "list: offline emulator"
t_assert_contains "$OUT" "ZX1	offline	" "list: unauthorized counts as offline"
t_assert_not_contains "$OUT" "192.168" "list skips ids outside the id alphabet"
t_assert_contains "$ERR" "skipping device id" "list says why it skipped one"
drv attach emulator-5554
t_assert_eq 0 "$RC" "attach of an online id exits 0"
t_assert_eq emulator-5554 "$OUT" "attach prints the id"
drv attach emulator-5556
t_assert_eq 10 "$RC" "attach of an offline id exits 10"
drv attach nope-xyz
t_assert_eq 10 "$RC" "attach of an unknown id exits 10"

# ---- capacity formula table (stub table: one online emulator, one physical phone, one offline emulator)
world "$LIVE" "$PHONE" "emulator-5556|offline|Stub|1"
# cap <expected> <label> [VAR=val ...]: prints of capacity under the given environment
cap() {
  local want="$1" label="$2"
  shift 2
  RC=0
  OUT="$(env "$@" "$BASH_BIN" "$DRV" capacity 2>"$work/err")" || RC=$?
  t_assert_eq "$want" "$OUT" "capacity: $label"
}
cap 2 "ram 12288, 8 cores: min(1+2, 3, 4) = 3, minus running 1" DEVICE_FAKE_RAM_FREE_MB=12288 DEVICE_FAKE_NCPU=8
cap 0 "4 cores: core term 1, floored at running" DEVICE_FAKE_RAM_FREE_MB=12288 DEVICE_FAKE_NCPU=4
cap 0 "low ram: limit falls back to running" DEVICE_FAKE_RAM_FREE_MB=1000 DEVICE_FAKE_NCPU=16
cap 3 "ample resources: capped by DEVICE_MAX_EMULATORS default 4" DEVICE_FAKE_RAM_FREE_MB=100000 DEVICE_FAKE_NCPU=64
cap 1 "DEVICE_MAX_EMULATORS=2" DEVICE_FAKE_RAM_FREE_MB=100000 DEVICE_FAKE_NCPU=64 DEVICE_MAX_EMULATORS=2
cap 1 "ram 8192, 6 cores, defaults" DEVICE_FAKE_RAM_FREE_MB=8192 DEVICE_FAKE_NCPU=6
cap 3 "DEVICE_EMU_RAM_MB=1024 DEVICE_EMU_CORES=1" DEVICE_FAKE_RAM_FREE_MB=8192 DEVICE_FAKE_NCPU=6 DEVICE_EMU_RAM_MB=1024 DEVICE_EMU_CORES=1
cap 1 "reserves set to 0: ram term 2, core term 2" DEVICE_FAKE_RAM_FREE_MB=6144 DEVICE_FAKE_NCPU=4 DEVICE_HOST_RESERVE_MB=0 DEVICE_HOST_RESERVE_CORES=0
cap 1 "DEVICE_HOST_RESERVE_MB=2048 lets 6144 fit one more" DEVICE_FAKE_RAM_FREE_MB=6144 DEVICE_FAKE_NCPU=8 DEVICE_HOST_RESERVE_MB=2048
cap 2 "DEVICE_FAKE_CAPACITY=3" DEVICE_FAKE_CAPACITY=3
cap 0 "DEVICE_FAKE_CAPACITY=1 equals running" DEVICE_FAKE_CAPACITY=1
cap 0 "DEVICE_FAKE_CAPACITY=0" DEVICE_FAKE_CAPACITY=0
cap 2 "DEVICE_FAKE_CAPACITY wins over the fake resources" DEVICE_FAKE_CAPACITY=3 DEVICE_FAKE_RAM_FREE_MB=10 DEVICE_FAKE_NCPU=1
cap 0 "DEVICE_EMU_RAM_MB=0 is clamped to 1, not a division by zero" DEVICE_FAKE_RAM_FREE_MB=4096 DEVICE_FAKE_NCPU=2 DEVICE_EMU_RAM_MB=0
RC=0
OUT="$(env DEVICE_MAX_EMULATORS=x "$BASH_BIN" "$DRV" capacity 2>/dev/null)" || RC=$?
t_assert_eq 2 "$RC" "a non-numeric DEVICE_MAX_EMULATORS exits 2"
world "$PHONE"
cap 1 "no running emulator, low ram: limit floors at 1" DEVICE_FAKE_RAM_FREE_MB=1000 DEVICE_FAKE_NCPU=1
cap 4 "no running emulator, ample resources: the ceiling" DEVICE_FAKE_RAM_FREE_MB=100000 DEVICE_FAKE_NCPU=64
drv capacity
t_assert_eq 0 "$RC" "capacity with the real probe exits 0"
case "$OUT" in
  '' | *[!0-9]*) t__fail "capacity real probe prints one integer, got [$OUT]" ;;
  *) t_assert_eq 1 1 "capacity real probe prints one integer" ;;
esac

# ---- install
world "$LIVE" "emulator-5556|offline|Stub|1"
printf 'apk\n' >"$work/app.apk"
drv install emulator-5554
t_assert_eq 2 "$RC" "install without an artifact exits 2"
drv install emulator-5554 "$work/missing.apk"
t_assert_eq 2 "$RC" "install of a missing artifact exits 2"
drv install emulator-5556 "$work/app.apk"
t_assert_eq 10 "$RC" "install on an offline device exits 10"
drv install emulator-5554 "$work/app.apk"
t_assert_eq 0 "$RC" "install exits 0"
t_assert_contains "$(cat "$STUB_STATE/installed")" "emulator-5554 $work/app.apk" "install reached the stub with the artifact"
t_assert_contains "$(cat "$STUB_STATE/calls")" "-s emulator-5554 install -r $work/app.apk" "install uses -s and -r"
ANDROID_STUB_INSTALL_FAIL=1 drv install emulator-5554 "$work/app.apk"
t_assert_eq 1 "$RC" "a failed install exits 1"

# ---- launch
world "$LIVE" "emulator-5556|offline|Stub|1"
drv launch emulator-5554
t_assert_eq 2 "$RC" "launch without a target exits 2"
drv launch emulator-5556 com.example.app
t_assert_eq 10 "$RC" "launch on an offline device exits 10"
drv launch emulator-5554 com.example.app
t_assert_eq 0 "$RC" "launch of a package exits 0"
t_assert_contains "$(cat "$STUB_STATE/launched")" "monkey -p 'com.example.app' -c android.intent.category.LAUNCHER 1" "package launches through monkey"
drv launch emulator-5554 com.example.app/.MainActivity --es key value
t_assert_eq 0 "$RC" "launch of a component exits 0"
t_assert_contains "$(cat "$STUB_STATE/launched")" "am start -n 'com.example.app/.MainActivity' '--es' 'key' 'value'" "component launches through am start -n"
drv launch emulator-5554 "http://127.0.0.1:9/index.html"
t_assert_eq 0 "$RC" "launch of a URL exits 0"
t_assert_contains "$(cat "$STUB_STATE/launched")" "-a android.intent.action.VIEW -d 'http://127.0.0.1:9/index.html'" "URL launches as a VIEW intent"
drv launch emulator-5554 com.example.app extra
t_assert_eq 2 "$RC" "extra arguments for a bare package exit 2"
drv launch emulator-5554 "it's/x"
t_assert_eq 2 "$RC" "a quote in the target exits 2"
ANDROID_STUB_LAUNCH_ERROR=1 drv launch emulator-5554 com.example.app/.Gone
t_assert_eq 1 "$RC" "a launch error reported by am exits 1"

# ---- shot
world "$LIVE" "emulator-5556|offline|Stub|1"
mkdir -p "$work/shots"
drv shot emulator-5554
t_assert_eq 2 "$RC" "shot without an outfile exits 2"
drv shot emulator-5554 "$work/shots/a.png" --width
t_assert_eq 2 "$RC" "shot with a dangling --width exits 2"
drv shot emulator-5554 "$work/shots/a.png" --width 0
t_assert_eq 2 "$RC" "shot with width 0 exits 2"
drv shot emulator-5554 "$work/no-such-dir/a.png"
t_assert_eq 2 "$RC" "shot into a missing directory exits 2"
drv shot emulator-5556 "$work/shots/a.png"
t_assert_eq 10 "$RC" "shot on an offline device exits 10"
drv shot emulator-5554 "$work/shots/full.png" --width 4000
t_assert_eq 0 "$RC" "shot with a wide limit exits 0"
t_assert_eq 1080 "$(png_width "$work/shots/full.png")" "a screenshot narrower than the limit stays full size"
drv shot emulator-5554 "$work/shots/default.png"
t_assert_eq 0 "$RC" "shot with the default width exits 0"
if can_resize "$work/shots/full.png"; then
  t_assert_eq 540 "$(png_width "$work/shots/default.png")" "shot downscales to DEVICE_SHOT_WIDTH 540 by default"
  DEVICE_SHOT_WIDTH=300 drv shot emulator-5554 "$work/shots/w300.png"
  t_assert_eq 300 "$(png_width "$work/shots/w300.png")" "DEVICE_SHOT_WIDTH is honoured"
  drv shot emulator-5554 "$work/shots/w200.png" --width 200
  t_assert_eq 200 "$(png_width "$work/shots/w200.png")" "--width wins over DEVICE_SHOT_WIDTH"
elif h_have sips || h_have convert; then
  t_assert_contains "$ERR" "full size" "a resize tool that cannot write leaves the screenshot full size with a note"
  t_defer "screenshot downscaling needs a working sips or convert" "HARNESS_TEST_ONLY=test-driver-android bash tools/tests/run.sh"
else
  t_assert_contains "$ERR" "full size" "without sips and convert the screenshot stays full size with a note"
fi
# no resize tool: fake tools that fail, so the driver must degrade to full size with a note
mkdir -p "$work/notools"
printf '#!/bin/sh\nexit 1\n' >"$work/notools/sips"
cp "$work/notools/sips" "$work/notools/convert"
chmod +x "$work/notools/sips" "$work/notools/convert"
PATH="$work/notools:$PATH" drv shot emulator-5554 "$work/shots/degraded.png"
t_assert_eq 0 "$RC" "shot degrades without a working resize tool"
t_assert_eq 1080 "$(png_width "$work/shots/degraded.png")" "degraded screenshot is full size"
t_assert_contains "$ERR" "full size" "degraded shot says so on stderr"

# ---- ui
drv ui
t_assert_eq 2 "$RC" "ui without an id exits 2"
drv ui emulator-5556
t_assert_eq 10 "$RC" "ui on an offline device exits 10"
drv ui emulator-5554
t_assert_eq 0 "$RC" "ui exits 0"
t_assert_contains "$OUT" "text='Sign in' id=login click focused bounds=[100,1000][980,1160]" "ui line: text, resource-id, bounds"
t_assert_contains "$OUT" "text='Welcome' id=title" "ui lists a text node"
t_assert_contains "$OUT" "desc='More options' id=menu click disabled" "ui lists a clickable node by description"
t_assert_not_contains "$OUT" "layout_only" "ui drops layout-only nodes"
t_assert_eq 3 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "ui prints one line per node worth showing"
ANDROID_STUB_UI_FAIL=1 drv ui emulator-5554
t_assert_eq 1 "$RC" "a failed uiautomator dump exits 1"
t_assert_contains "$ERR" "use shot" "the failed dump hint points to shot"

# ---- logs
drv logs
t_assert_eq 2 "$RC" "logs without an id exits 2"
drv logs emulator-5554 --since
t_assert_eq 2 "$RC" "logs with a dangling --since exits 2"
drv logs emulator-5554
t_assert_eq 0 "$RC" "logs exits 0"
t_assert_eq 4 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "logs without --since prints everything"
drv logs emulator-5554 --since 1700000002
t_assert_eq 2 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "--since keeps lines at or after the epoch second"
t_assert_not_contains "$OUT" "first line" "--since drops older lines"
drv logs emulator-5554 --since 1700000009
t_assert_eq 0 "$RC" "--since beyond the log exits 0"
t_assert_eq "" "$OUT" "--since beyond the log prints nothing"

# ---- serve and release
world "$LIVE" "emulator-5556|offline|Stub|1"
mkdir -p "$work/site"
printf '<html>ok</html>\n' >"$work/site/index.html"
drv serve emulator-5554
t_assert_eq 2 "$RC" "serve without a directory exits 2"
drv serve emulator-5554 "$work/not-a-dir"
t_assert_eq 2 "$RC" "serve of a missing directory exits 2"
drv serve emulator-5556 "$work/site"
t_assert_eq 10 "$RC" "serve on an offline device exits 10"
drv serve emulator-5554 "$work/site"
if t_can_bind; then
  t_assert_eq 0 "$RC" "serve exits 0"
  case "$OUT" in
    http://127.0.0.1:*/) port="${OUT#http://127.0.0.1:}"; port="${port%/}"; t_assert_eq 1 1 "serve prints one http URL" ;;
    *) port=""; t__fail "serve prints one http URL, got [$OUT]" ;;
  esac
  if [ -n "$port" ]; then
    t_assert_contains "$(cat "$STUB_STATE/reverse")" "emulator-5554 tcp:$port tcp:$port" "serve sets adb reverse"
    if (: </dev/tcp/127.0.0.1/"$port") 2>/dev/null; then
      t_assert_eq 1 1 "the served port answers"
    else
      t__fail "the served port answers"
    fi
    drv release emulator-5556
    t_assert_eq 0 "$RC" "release of another device exits 0"
    if (: </dev/tcp/127.0.0.1/"$port") 2>/dev/null; then
      t_assert_eq 1 1 "releasing another device leaves the server running"
    else
      t__fail "releasing another device leaves the server running"
    fi
    drv release emulator-5554
    t_assert_eq 0 "$RC" "release exits 0"
    if (: </dev/tcp/127.0.0.1/"$port") 2>/dev/null; then
      t__fail "release stops the server"
    else
      t_assert_eq 1 1 "release stops the server"
    fi
    t_assert_not_contains "$(cat "$STUB_STATE/reverse")" "tcp:$port" "release removes the adb reverse"
    t_assert_eq "" "$(find "$ST/serve" -type f -name 'emulator-5554@*' ! -name '*.log' 2>/dev/null | tr -d '\n')" "release removes the server record"
    drv release emulator-5554
    t_assert_eq 0 "$RC" "release twice exits 0"
  fi
else
  t_assert_eq 1 "$RC" "serve fails without a listener"
  t_assert_eq "" "$OUT" "serve without a listener prints no URL"
  t_assert_eq "" "$(find "$ST/serve" -type f 2>/dev/null | tr -d '\n')" "serve without a listener leaves no record"
  drv release emulator-5556
  t_assert_eq 0 "$RC" "release of another device exits 0"
  drv release emulator-5554
  t_assert_eq 0 "$RC" "release exits 0"
  drv release emulator-5554
  t_assert_eq 0 "$RC" "release twice exits 0"
  t_defer "serve needs a loopback listener" "HARNESS_TEST_ONLY=test-driver-android bash tools/tests/run.sh"
fi

# ---- boot, capacity guard and release of what the driver booted
world "$LIVE"
export DEVICE_FAKE_CAPACITY=4
drv boot --bad
t_assert_eq 2 "$RC" "boot with a bad flag exits 2"
drv boot --spec
t_assert_eq 2 "$RC" "boot with a dangling --spec exits 2"
drv boot --spec "bad name;"
t_assert_eq 2 "$RC" "boot with an invalid AVD name exits 2"
DEVICE_BOOT_TIMEOUT=0 drv boot --spec Pixel_9
t_assert_eq 2 "$RC" "DEVICE_BOOT_TIMEOUT=0 exits 2"
drv boot --spec Pixel_9
t_assert_eq 0 "$RC" "boot exits 0"
t_assert_eq emulator-5556 "$OUT" "boot prints the new serial on the first free even port"
t_assert_contains "$(cat "$STUB_STATE/emulator-args")" "-avd Pixel_9 -port 5556" "boot starts the requested AVD on the port"
t_assert_contains "$(cat "$STUB_STATE/emulator-args")" "-no-window -no-audio" "boot starts headless without audio"
t_assert_eq true "$([ -f "$ST/emulators/emulator-5556" ] && echo true || echo false)" "boot records the emulator it started"
drv list
t_assert_contains "$OUT" "emulator-5556	online" "the booted emulator is listed online"
# a second boot takes the next port; release then stops only what the driver started
drv boot
t_assert_eq 0 "$RC" "boot without --spec exits 0"
t_assert_eq emulator-5558 "$OUT" "the second boot takes the next even port"
t_assert_contains "$(cat "$STUB_STATE/emulator-args")" "-avd Pixel_9 -port 5558" "boot without --spec prefers Pixel_9"
: >"$STUB_STATE/calls"
drv release emulator-5554
t_assert_eq 0 "$RC" "release of an emulator the driver did not boot exits 0"
t_assert_eq true "$(stub_has emulator-5554 && echo true || echo false)" "a non-booted emulator is left running"
t_assert_not_contains "$(cat "$STUB_STATE/calls")" "emu kill" "no kill was sent for a non-booted emulator"
drv release emulator-5556
t_assert_eq 0 "$RC" "release of a booted emulator exits 0"
t_assert_eq false "$(stub_has emulator-5556 && echo true || echo false)" "the booted emulator was stopped"
t_assert_eq false "$([ -f "$ST/emulators/emulator-5556" ] && echo true || echo false)" "its record is gone"
t_assert_eq true "$(stub_has emulator-5558 && echo true || echo false)" "the other booted emulator keeps running"
t_assert_eq true "$(stub_has emulator-5554 && echo true || echo false)" "the owner's emulator is still there"
drv release emulator-5556
t_assert_eq 0 "$RC" "release of a stopped emulator is idempotent"
DEVICE_AVD=Stub_Tablet drv release emulator-5558
t_assert_eq 0 "$RC" "release of the second booted emulator exits 0"
t_assert_eq false "$(stub_has emulator-5558 && echo true || echo false)" "the second booted emulator was stopped"
DEVICE_AVD=Stub_Tablet drv boot
t_assert_eq 0 "$RC" "boot with DEVICE_AVD exits 0"
t_assert_contains "$(cat "$STUB_STATE/emulator-args")" "-avd Stub_Tablet" "DEVICE_AVD selects the AVD"
drv release "$OUT"
t_assert_eq 0 "$RC" "release of the DEVICE_AVD emulator exits 0"
export DEVICE_FAKE_CAPACITY=1
drv boot --spec Pixel_9
t_assert_eq 1 "$RC" "boot with no capacity left exits 1"
t_assert_contains "$ERR" "no capacity" "the refusal says why"
unset DEVICE_FAKE_CAPACITY

# boot timeout: the emulator never reports sys.boot_completed; the driver stops what it started
world "$LIVE"
DEVICE_FAKE_CAPACITY=4 ANDROID_STUB_BOOT_NEVER=1 DEVICE_BOOT_TIMEOUT=2 drv boot --spec Pixel_9
t_assert_eq 11 "$RC" "boot exits 11 when the emulator never finishes booting"
t_assert_eq false "$([ -f "$ST/emulators/emulator-5556" ] && echo true || echo false)" "a timed out boot leaves no record"
t_assert_eq false "$(stub_has emulator-5556 && echo true || echo false)" "a timed out boot stops its emulator"
t_assert_eq true "$(stub_has emulator-5554 && echo true || echo false)" "a timed out boot leaves the owner's emulator alone"

# boot without an emulator binary: not supported for this target (3)
world "$LIVE"
mkdir -p "$work/onlyadb"
cp "$STUBS/adb" "$work/onlyadb/adb"
chmod +x "$work/onlyadb/adb"
if PATH="$work/onlyadb:$ORIG_PATH" command -v emulator >/dev/null 2>&1; then
  echo "skipping the no-emulator case: an emulator binary is on PATH" >&2
else
  RC=0
  OUT="$(PATH="$work/onlyadb:$ORIG_PATH" DEVICE_FAKE_CAPACITY=0 "$BASH_BIN" "$DRV" boot --spec Pixel_9 2>"$work/err")" || RC=$?
  t_assert_eq 3 "$RC" "boot without an emulator binary exits 3"
fi

# ---- a release signals a recorded pid only while its command line still names the program
# The refusing ps makes the library read the command line by its native way; the unknown uname leaves it no way.
mkdir -p "$work/refused-ps" "$work/blind"
printf '#!/bin/sh\nexit 1\n' >"$work/refused-ps/ps"
cp "$work/refused-ps/ps" "$work/blind/ps"
printf '#!/bin/sh\nprintf "Unknown\\n"\n' >"$work/blind/uname"
chmod +x "$work/refused-ps/ps" "$work/blind/ps" "$work/blind/uname"

# plant [word]: starts a sleeping process that is not a child of this shell and prints its pid.
# It returns once the sleeper runs; the redirection keeps the sleeper off the runner's pipe.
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

PID=""
REC=""
# plant_record <serve|emulator> [word]: a fresh world with a planted process recorded as that kind.
plant_record() {
  world "$LIVE"
  PID="$(plant ${2+"$2"})"
  mkdir -p "$ST/serve" "$ST/emulators"
  if [ "$1" = serve ]; then
    REC="$ST/serve/emulator-5554@9"
    printf 'pid=%s\nport=9\ndir=%s\n' "$PID" "$work" >"$REC"
  else
    REC="$ST/emulators/emulator-5554"
    printf 'pid=%s\navd=Stub\nlog=%s\n' "$PID" "$REC.log" >"$REC"
  fi
}

for kind in serve emulator; do
  word=http.server
  [ "$kind" = serve ] || word=emulator

  plant_record "$kind"
  t_assert_contains "$(PATH="$work/refused-ps:$PATH" h_proc cmdline "$PID")" "time.sleep" "the planted command line is readable"
  PATH="$work/refused-ps:$PATH" drv release emulator-5554
  sleep 0.5
  t_assert_eq 0 "$RC" "another command: release exits 0 ($kind record)"
  t_assert_eq alive "$(pid_state "$PID")" "another command: $kind record pid stays alive"
  t_assert_eq gone "$([ -e "$REC" ] && printf 'there\n' || printf 'gone\n')" "another command: $kind record is removed"
  kill "$PID" 2>/dev/null || true

  plant_record "$kind" "$word"
  rc=0
  PATH="$work/blind:$PATH" h_proc cmdline "$PID" >/dev/null 2>&1 || rc=$?
  t_assert_eq 1 "$rc" "the stubs make the planted command line unreadable"
  PATH="$work/blind:$PATH" drv release emulator-5554
  sleep 0.5
  t_assert_eq 0 "$RC" "unreadable command line: release exits 0 ($kind record)"
  t_assert_eq alive "$(pid_state "$PID")" "unreadable command line: $kind record pid stays alive"
  t_assert_eq gone "$([ -e "$REC" ] && printf 'there\n' || printf 'gone\n')" "unreadable command line: $kind record is removed"
  kill "$PID" 2>/dev/null || true
done

# the control: the same read lets a release stop a process whose command line holds the guard word
plant_record serve http.server
PATH="$work/refused-ps:$PATH" drv release emulator-5554
t_assert_eq 0 "$RC" "matching command line: release exits 0"
tries=0
while [ "$tries" -lt 30 ] && kill -0 "$PID" 2>/dev/null; do
  sleep 0.1
  tries=$((tries + 1))
done
t_assert_eq gone "$(pid_state "$PID")" "matching command line: serve record pid is stopped"
kill "$PID" 2>/dev/null || true

# ---- the stubs never reach a real tool
t_assert_not_contains "$(cat "$STUBS/adb" "$STUBS/emulator")" "/opt/homebrew" "stubs name no real tool path"

t_summary
