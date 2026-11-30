#!/usr/bin/env bash
# Tests for the driver conformance suite (plugins/harness-testing/bin/harness-driver-check), the loopback
# driver and their agreement with the doctor's generic driver scan. Every case runs in scratch
# directories with the loopback driver and fixtures only: no hardware, no real tool, no network.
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
WRAP="$here/driver-conformance.sh"
LOOP="$PT/drivers/loopback"
FXD="$here/fixtures/drivers"
BASH_BIN="${BASH:-bash}"
work="$(h_realpath "$(t_tmpdir)")"
unset HARNESS_FAKE_NOW HARNESS_LOOPBACK_DEVICES HARNESS_LOOPBACK_MAX HARNESS_LOOPBACK_OFFLINE \
  HARNESS_LOOPBACK_BOOT_FAIL HARNESS_DRIVER_STATE_DIR HARNESS_DRIVER_TIMEOUT HARNESS_DRIVER_DIRS || true

# suite <args...>: runs the suite; output in $OUT, status in $RC.
OUT=""
RC=0
suite() {
  RC=0
  OUT="$("$BASH_BIN" "$SUITE" "$@" 2>&1)" || RC=$?
}

# ---- loopback passes, with and without --expect-usable, and through the repo wrapper
suite "$LOOP"
t_assert_eq 0 "$RC" "loopback passes"
t_assert_contains "$OUT" "# fail 0" "loopback has no failed check"
suite "$LOOP" --expect-usable
t_assert_eq 0 "$RC" "loopback passes with --expect-usable"
t_assert_exit 0 "$BASH_BIN" "$WRAP" "$LOOP" --expect-usable
suite "$LOOP" --skip-optional
t_assert_eq 0 "$RC" "loopback passes with --skip-optional"
t_assert_not_contains "$OUT" "C6 shot" "--skip-optional skips the optional behaviour checks"

# ---- broken driver fails and names the broken checks
suite "$FXD/broken"
t_assert_eq 1 "$RC" "broken driver fails"
t_assert_contains "$OUT" "not ok 1 - C1" "broken: C1 named (missing required op)"
t_assert_contains "$OUT" "required op missing from ops: capacity" "broken: missing op reported"
t_assert_contains "$OUT" "not ok 3 - C3" "broken: C3 named (invalid detect JSON)"
t_assert_contains "$OUT" "C4 declared op list exits 2" "broken: C4 named (wrong exit code)"

# ---- unusable driver: legal without the flag, rejected with it
suite "$FXD/unusable"
t_assert_eq 0 "$RC" "unusable driver passes without --expect-usable"
t_assert_contains "$OUT" "C5 unusable driver: list exits 12" "unusable: C5 ran"
suite "$FXD/unusable" --expect-usable
t_assert_eq 1 "$RC" "unusable driver fails with --expect-usable"
t_assert_contains "$OUT" "not ok 3 - C3 detect says usable" "unusable: C3 fails under --expect-usable"

# ---- usage errors
mkdir -p "$work/nodriver"
suite "$work/nodriver"
t_assert_eq 2 "$RC" "directory without driver.json refused"
t_assert_contains "$OUT" "no driver.json" "refusal names the missing file"
suite "$work/missing-dir"
t_assert_eq 2 "$RC" "missing directory refused"
suite
t_assert_eq 2 "$RC" "no argument refused"
suite "$LOOP" --stubs "$work/missing-stubs"
t_assert_eq 2 "$RC" "missing stubs directory refused"

# ---- a new driver needs no change to the suite or the core: scratch copy renamed loopback2
mkdir -p "$work/pt/drivers" "$work/pt/lib"
cp -R "$LOOP" "$work/pt/drivers/loopback2"
cp "$PT/lib/portable.sh" "$work/pt/lib/portable.sh"
LOOP2_NAME=loopback2 LOOP2_FILE="$work/pt/drivers/loopback2/driver.json" python3 -I -c '
import json, os
p = os.environ["LOOP2_FILE"]
with open(p, encoding="utf-8") as fh:
    d = json.load(fh)
d["name"] = os.environ["LOOP2_NAME"]
with open(p, "w", encoding="utf-8") as fh:
    json.dump(d, fh, indent=2)
    fh.write("\n")
'
diffs="$(diff -rq "$LOOP" "$work/pt/drivers/loopback2" || true)"
changed="$(printf '%s' "$diffs" | tr -d '\n')"
t_assert_contains "$changed" "driver.json" "scratch copy differs in driver.json"
t_assert_eq 1 "$(printf '%s\n' "$diffs" | wc -l | tr -d ' ')" "scratch copy differs in exactly one file"
suite "$work/pt/drivers/loopback2" --expect-usable
t_assert_eq 0 "$RC" "renamed copy passes the unchanged suite"

# ---- undeclared optional ops answer 3: copy with required ops only
cp -R "$LOOP" "$work/pt/drivers/loopback-min"
MIN_FILE="$work/pt/drivers/loopback-min/driver.json" python3 -I -c '
import json, os
p = os.environ["MIN_FILE"]
with open(p, encoding="utf-8") as fh:
    d = json.load(fh)
d["name"] = "loopback-min"
d["ops"] = ["detect", "list", "attach", "release", "capacity"]
with open(p, "w", encoding="utf-8") as fh:
    json.dump(d, fh)
'
suite "$work/pt/drivers/loopback-min" --expect-usable
t_assert_eq 0 "$RC" "required-ops-only driver passes"
t_assert_contains "$OUT" "C4 undeclared op shot exits 3" "undeclared op checked"
st="$work/st-min"
mkdir -p "$st"
t_assert_exit 3 env HARNESS_DRIVER_STATE_DIR="$st" "$work/pt/drivers/loopback-min/driver" shot loop-1 "$work/x.png"

# ---- mutants: the suite must be able to fail
# mutant <name> <shell case body>: wrapper driver that delegates to loopback except for the given ops.
mutant() {
  local name="$1" body="$2" d="$work/mut-$1"
  mkdir -p "$d"
  cp "$LOOP/driver.json" "$d/driver.json"
  printf '#!/usr/bin/env bash\nset -euo pipefail\nreal="%s/driver"\n%s\nexec "$real" "$@"\n' "$LOOP" "$body" >"$d/driver"
  chmod +x "$d/driver"
  echo "$d"
}
d="$(mutant attach-ok 'if [ "${1:-}" = attach ] && [ $# -eq 2 ]; then echo "$2"; exit 0; fi')"
suite "$d"
t_assert_eq 1 "$RC" "mutant: attach never unreachable fails"
t_assert_contains "$OUT" "not ok" "mutant attach-ok reports a failure"
t_assert_contains "$OUT" "C6 attach of an unknown id exits 10" "mutant attach-ok caught by C6"
d="$(mutant release-once 'if [ "${1:-}" = release ] && [ $# -eq 2 ]; then
  if [ -f "$HARNESS_DRIVER_STATE_DIR/rel-$2" ]; then echo "already released" >&2; exit 1; fi
  : >"$HARNESS_DRIVER_STATE_DIR/rel-$2"
fi')"
suite "$d"
t_assert_eq 1 "$RC" "mutant: non-idempotent release fails"
t_assert_contains "$OUT" "not ok" "mutant release-once reports a failure"
d="$(mutant detect-two-lines 'if [ "${1:-}" = detect ] && [ $# -eq 1 ]; then "$real" detect; echo extra; exit 0; fi')"
suite "$d"
t_assert_eq 1 "$RC" "mutant: detect with two lines fails"
t_assert_contains "$OUT" "not ok 3 - C3" "mutant detect-two-lines caught by C3"
d="$(mutant empty-shot 'if [ "${1:-}" = shot ] && [ $# -ge 3 ]; then : >"$3"; exit 0; fi')"
suite "$d"
t_assert_eq 1 "$RC" "mutant: empty screenshot fails"
t_assert_contains "$OUT" "not ok" "mutant empty-shot reports a failure"
t_assert_contains "$OUT" "C6 shot creates a non-empty file" "mutant empty-shot caught by C6"
d="$(mutant bad-capacity 'if [ "${1:-}" = capacity ] && [ $# -eq 1 ]; then echo "-1"; exit 0; fi')"
suite "$d"
t_assert_eq 1 "$RC" "mutant: negative capacity fails"
# not executable driver
cp -R "$LOOP" "$work/noexec"
chmod -x "$work/noexec/driver"
suite "$work/noexec"
t_assert_eq 1 "$RC" "non-executable driver fails"
t_assert_contains "$OUT" "not ok 2 - C2" "non-executable driver caught by C2"

# ---- stubs directory is prepended to PATH for the driver
mkdir -p "$work/stubs" "$work/stubdrv"
printf '#!/usr/bin/env bash\necho stub-adb\n' >"$work/stubs/stubtool"
chmod +x "$work/stubs/stubtool"
cp "$LOOP/driver.json" "$work/stubdrv/driver.json"
printf '#!/usr/bin/env bash\nset -euo pipefail\nif [ "${1:-}" = detect ] && [ $# -eq 1 ]; then\n  if [ "$(stubtool)" = stub-adb ]; then echo %s; else echo %s; fi\n  exit 0\nfi\nexec "%s/driver" "$@"\n' \
  "'{\"usable\":true,\"reason\":\"stub found\"}'" "'{\"usable\":false,\"reason\":\"no stub\"}'" "$LOOP" >"$work/stubdrv/driver"
chmod +x "$work/stubdrv/driver"
suite "$work/stubdrv" --stubs "$work/stubs" --expect-usable
t_assert_eq 0 "$RC" "stubbed driver passes with --stubs"
t_assert_contains "$OUT" "(usable:true)" "stub found through PATH"
suite "$work/stubdrv" --expect-usable
t_assert_eq 1 "$RC" "without --stubs the same driver is unusable and --expect-usable fails it"

# ---- loopback behaviour
LB="$LOOP/driver"
st="$work/lb"
mkdir -p "$st"
lb() { env HARNESS_DRIVER_STATE_DIR="$st" "$@"; }
t_assert_eq 2 "$(lb "$LB" capacity)" "initial capacity is max minus devices"
t_assert_eq "loop-1	online	Loopback device loop-1
loop-2	online	Loopback device loop-2" "$(lb "$LB" list)" "default devices"
t_assert_eq "loop-3" "$(lb "$LB" boot)" "boot returns the next id"
t_assert_eq "loop-4" "$(lb "$LB" boot --spec small)" "boot --spec accepted"
t_assert_eq 0 "$(lb "$LB" capacity)" "capacity exhausted"
t_assert_exit 1 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" boot
lb "$LB" release loop-3
lb "$LB" release loop-3
t_assert_eq 1 "$(lb "$LB" capacity)" "released instance returns capacity"
lb "$LB" release loop-1
t_assert_eq 1 "$(lb "$LB" capacity)" "release keeps devices the driver did not start"
t_assert_exit 11 env HARNESS_DRIVER_STATE_DIR="$st" HARNESS_LOOPBACK_BOOT_FAIL=timeout "$LB" boot
t_assert_exit 10 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" attach nope-xyz
t_assert_exit 10 env HARNESS_DRIVER_STATE_DIR="$st" HARNESS_LOOPBACK_OFFLINE=loop-2 "$LB" attach loop-2
t_assert_contains "$(lb env HARNESS_LOOPBACK_OFFLINE=loop-2 "$LB" list)" "loop-2	offline" "offline device listed"
t_assert_exit 2 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" list --bad
t_assert_exit 2 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" attach
t_assert_exit 2 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" attach ../x
t_assert_exit 2 "$LB"
t_assert_exit 0 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" shot loop-1 "$work/s.png" --width 100
t_assert_eq "89504e470d0a1a0a" "$(od -An -tx1 -N8 "$work/s.png" | tr -d ' \n')" "screenshot has the PNG signature"
t_assert_eq 1 "$(lb "$LB" ui loop-1 | wc -l | tr -d ' ')" "ui prints one line"
t_assert_eq 3 "$(lb env HARNESS_FAKE_NOW=1000 "$LB" logs loop-1 | wc -l | tr -d ' ')" "logs prints fixture lines"
t_assert_eq 1 "$(lb env HARNESS_FAKE_NOW=1000 "$LB" logs loop-1 --since 1000 | wc -l | tr -d ' ')" "logs --since filters by fake clock"
mkdir -p "$work/site"
t_assert_contains "$(lb "$LB" serve loop-1 "$work/site")" "file://" "serve prints a file URL"
t_assert_exit 2 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" serve loop-1 "$work/not-a-dir"
printf 'artifact\n' >"$work/app.bin"
t_assert_exit 0 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" install loop-1 "$work/app.bin"
t_assert_exit 0 env HARNESS_DRIVER_STATE_DIR="$st" "$LB" launch loop-1 app.bin --flag
t_assert_eq "2" "$(env HARNESS_DRIVER_STATE_DIR="$work/lb2" HARNESS_LOOPBACK_MAX=5 HARNESS_LOOPBACK_DEVICES=3 "$LB" capacity)" "environment tunes devices and max"

# ---- the doctor's generic scan reads these drivers without change
# shellcheck source=plugins/harness/lib/drivers-scan.sh
. "$root/plugins/harness/lib/drivers-scan.sh"
mkdir -p "$work/data" "$work/scanstate"
scan="$(HARNESS_DRIVER_DIRS="$PT/drivers:$FXD" drv_scan "" "$work/data" "$work/scanstate" 2>/dev/null)"
t_assert_eq true "$(printf '%s' "$scan" | python3 -I -c 'import json,sys; print(str(json.load(sys.stdin)["loopback"]["usable"]).lower())')" "doctor scan: loopback usable"
t_assert_eq false "$(printf '%s' "$scan" | python3 -I -c 'import json,sys; print(str(json.load(sys.stdin)["unusable"]["usable"]).lower())')" "doctor scan: unusable fixture unusable"
t_assert_contains "$scan" "no-such-tool is not installed" "doctor scan keeps the reason"

t_summary
