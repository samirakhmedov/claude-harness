#!/usr/bin/env bash
# Tests for the web driver (plugins/harness-testing/drivers/web). Browser work goes through the fixture
# runner in fixtures/drivers/web-stubs (HARNESS_WEB_RUNNER), so no browser is started and Playwright is never
# needed. The runner's own resolution code is exercised with a fake playwright package in a scratch
# directory. The only network use is 127.0.0.1 (the driver's static server).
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
DDIR="$PT/drivers/web"
DRIVER="$DDIR/driver"
STUBS="$here/fixtures/drivers/web-stubs"
RUNNER_STUB="$STUBS/web-runner"
BASH_BIN="${BASH:-bash}"
chmod +x "$RUNNER_STUB"
work="$(t_tmpdir)"
unset HARNESS_WEB_RUNNER HARNESS_WEB_CDP_URL HARNESS_WEB_MAX HARNESS_WEB_NODE HARNESS_PLAYWRIGHT_DIR \
  HARNESS_WEB_BOOT_TIMEOUT HARNESS_DRIVER_TIMEOUT HARNESS_DRIVER_STATE_DIR HARNESS_STUB_UNUSABLE \
  HARNESS_STUB_BOOT_FAIL HARNESS_STUB_CDP_DOWN HARNESS_STUB_LOG CLAUDE_PROJECT_DIR || true

OUT=""
ERR=""
RC=0
ERRF="$work/stderr"

# drv <state-dir> [VAR=value ...] -- <op> [args...]: runs the driver with the fixture runner.
drv() {
  local st="$1" pairs=()
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    pairs[${#pairs[@]}]="$1"
    shift
  done
  shift
  RC=0
  OUT="$(env HARNESS_WEB_RUNNER="$RUNNER_STUB" HARNESS_DRIVER_STATE_DIR="$st" HARNESS_STUB_LOG="$st.log" \
    ${pairs[@]+"${pairs[@]}"} "$BASH_BIN" "$DRIVER" "$@" 2>"$ERRF" </dev/null)" || RC=$?
  ERR="$(cat "$ERRF")"
}

# drv_plain <state-dir> [VAR=value ...] -- <op> [args...]: no fixture runner (real runner or stub node).
drv_plain() {
  local st="$1" pairs=()
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    pairs[${#pairs[@]}]="$1"
    shift
  done
  shift
  RC=0
  OUT="$(env HARNESS_DRIVER_STATE_DIR="$st" ${pairs[@]+"${pairs[@]}"} "$BASH_BIN" "$DRIVER" "$@" 2>"$ERRF" </dev/null)" || RC=$?
  ERR="$(cat "$ERRF")"
}

newstate() {
  local d
  d="$(t_tmpdir)"
  printf '%s\n' "$d"
}

jfield() { # json key
  printf '%s' "$1" | python3 -I -c 'import json, sys; v = json.load(sys.stdin)[sys.argv[1]]; print(str(v).lower() if isinstance(v, bool) else v)' "$2"
}

stub_log() { cat "$1.log" 2>/dev/null || true; }

# only_serve_failed <output> <status>: the suite failed on the one check that needs a listener.
only_serve_failed() {
  local notok
  notok="$(printf '%s\n' "$1" | grep '^not ok' || true)"
  t_assert_eq 1 "$2" "conformance fails without a listener"
  t_assert_eq 1 "$(printf '%s\n' "$notok" | grep -c '^not ok' || true)" "one failed conformance check"
  t_assert_contains "$notok" "C6 serve prints one http:// or file:// URL" "the failed check is serve"
  t_assert_contains "$1" "# fail 1" "the suite summary counts one failure"
}

# plant <mark-file> [word...]: starts a sleeper that is not a child of this shell and prints its pid.
# On SIGTERM it creates the mark file and lives on.
plant() {
  local ready i=0
  ready="$(mktemp "$work/ready.XXXXXX")"
  python3 -I -c 'import os, signal, sys, time; signal.signal(signal.SIGTERM, lambda *a: open(sys.argv[2], "w").close()); os.unlink(sys.argv[1]); time.sleep(60)' "$ready" "$@" >/dev/null 2>&1 </dev/null &
  while [ -e "$ready" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  printf '%s\n' "$!"
}

# dead <pid>: true once the process is gone (waits briefly).
# shellcheck disable=SC2329 # called through t_assert_exit
dead() {
  local i=0
  while [ "$i" -lt 30 ]; do
    kill -0 "$1" 2>/dev/null || return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

# ---- driver.json
t_assert_eq web "$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["name"])' "$DDIR/driver.json")" "driver.json name"
t_assert_exit 0 python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); sys.exit(0 if "install" not in d["ops"] and "serve" in d["ops"] and d["needs"] == ["node"] else 1)' "$DDIR/driver.json"

# ---- conformance suite against the fixture runner (usable branch)
RC=0
OUT="$(HARNESS_WEB_RUNNER="$RUNNER_STUB" "$BASH_BIN" "$SUITE" "$DDIR" --stubs "$STUBS" --expect-usable 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "conformance passes with --expect-usable"
t_assert_contains "$OUT" "# fail 0" "conformance has no failed check"
t_assert_contains "$OUT" "C4 undeclared op install exits 3" "conformance: install is undeclared"
t_assert_contains "$OUT" "C3 detect prints one JSON line with boolean usable and string reason (usable:true)" "conformance: usable detect"

# with an external CDP endpoint the suite also reaches attach, shot, ui, logs and serve
RC=0
OUT="$(HARNESS_WEB_CDP_URL=http://127.0.0.1:9333 HARNESS_WEB_RUNNER="$RUNNER_STUB" "$BASH_BIN" "$SUITE" "$DDIR" --stubs "$STUBS" --expect-usable 2>&1)" || RC=$?
if t_can_bind; then
  t_assert_eq 0 "$RC" "conformance with an external CDP url passes"
else
  only_serve_failed "$OUT" "$RC"
  t_defer "driver conformance needs a loopback listener" "HARNESS_TEST_ONLY=test-driver-web bash tools/tests/run.sh"
fi
t_assert_contains "$OUT" "ok 19 - C6 attach of a listed id exits 0 and prints the id" "conformance: attach ran"
t_assert_contains "$OUT" "C6 shot creates a non-empty file" "conformance: shot ran"
t_assert_contains "$OUT" "C6 ui prints a non-empty dump" "conformance: ui ran"
t_assert_contains "$OUT" "C6 logs exits 0" "conformance: logs ran"
t_assert_contains "$OUT" "C6 serve prints one http:// or file:// URL" "conformance: serve ran"
t_assert_not_contains "$OUT" "# SKIP" "conformance: nothing skipped with an external endpoint"
if t_can_bind; then
  t_assert_not_contains "$OUT" "# fail 1" "conformance: no failure"
fi

# ---- unusable: stub node answers the ping with a failure
bin="$work/bin"
mkdir -p "$bin"
cat >"$bin/node" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -p) echo 20 ;;
  *) echo '{"ok":false,"reason":"playwright is not resolvable (stub node)"}'; exit 1 ;;
esac
EOF
chmod +x "$bin/node"
st="$(newstate)"
drv_plain "$st" PATH="$bin:$PATH" -- detect
t_assert_eq 0 "$RC" "unusable detect exits 0"
t_assert_eq false "$(jfield "$OUT" usable)" "unusable detect usable:false"
t_assert_contains "$(jfield "$OUT" reason)" "npx playwright install chromium" "unusable detect carries the install hint"
t_assert_contains "$(jfield "$OUT" reason)" "stub node" "unusable detect carries the runner reason"
drv_plain "$st" PATH="$bin:$PATH" -- detect --harness-bad-flag
t_assert_eq 2 "$RC" "detect with an unknown flag exits 2"
for op in list capacity boot; do
  drv_plain "$st" PATH="$bin:$PATH" -- "$op"
  t_assert_eq 12 "$RC" "unusable: $op exits 12"
  t_assert_eq "" "$OUT" "unusable: $op prints nothing"
done
for op in attach release ui logs; do
  drv_plain "$st" PATH="$bin:$PATH" -- "$op" web-1
  t_assert_eq 12 "$RC" "unusable: $op exits 12"
done
drv_plain "$st" PATH="$bin:$PATH" -- launch web-1 http://127.0.0.1/
t_assert_eq 12 "$RC" "unusable: launch exits 12"
drv_plain "$st" PATH="$bin:$PATH" -- shot web-1 "$work/x.png"
t_assert_eq 12 "$RC" "unusable: shot exits 12"
drv_plain "$st" PATH="$bin:$PATH" -- serve web-1 "$work"
t_assert_eq 12 "$RC" "unusable: serve exits 12"
drv_plain "$st" PATH="$bin:$PATH" -- boot --harness-bad-flag
t_assert_eq 12 "$RC" "unusable host (12) is answered before argument validation (2)"
drv_plain "$st" PATH="$bin:$PATH" -- install web-1 "$work"
t_assert_eq 3 "$RC" "install exits 3 (not declared)"
drv_plain "$st" PATH="$bin:$PATH" -- no-such-op
t_assert_eq 2 "$RC" "unknown op exits 2"
RC=0
OUT="$(PATH="$bin:$PATH" "$BASH_BIN" "$SUITE" "$DDIR" 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "conformance passes on an unusable host without --expect-usable"
t_assert_contains "$OUT" "C5 unusable driver: boot exits 12 with empty stdout" "conformance: C5 ran"
RC=0
OUT="$(PATH="$bin:$PATH" "$BASH_BIN" "$SUITE" "$DDIR" --expect-usable 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "unusable host fails with --expect-usable"

# stub node reporting success makes the driver usable (node version gate and ping path)
cat >"$bin/node" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -p) echo 20 ;;
  *) echo '{"ok":true,"version":"playwright 9.9.9","executable":"/stub/chromium"}' ;;
esac
EOF
drv_plain "$st" PATH="$bin:$PATH" -- detect
t_assert_eq true "$(jfield "$OUT" usable)" "stub node ping: usable:true"
t_assert_eq "playwright 9.9.9" "$(jfield "$OUT" version)" "stub node ping: version"
cat >"$bin/node" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -p) echo 16 ;;
  *) echo '{"ok":true}' ;;
esac
EOF
drv_plain "$st" PATH="$bin:$PATH" -- detect
t_assert_eq false "$(jfield "$OUT" usable)" "node 16: usable:false"
t_assert_contains "$(jfield "$OUT" reason)" "18" "node 16: reason names the minimum"
drv_plain "$st" HARNESS_WEB_NODE="$work/no-such-node" -- detect
t_assert_eq false "$(jfield "$OUT" usable)" "missing node: usable:false"
t_assert_contains "$(jfield "$OUT" reason)" "npx playwright install chromium" "missing node: install hint"

# ---- the real runner's Playwright resolution (needs a real node; never launches a browser)
if command -v node >/dev/null 2>&1; then
  empty="$work/empty"
  home="$work/home"
  mkdir -p "$empty" "$home"
  st="$(newstate)"
  drv_plain "$st" HARNESS_PLAYWRIGHT_DIR="$empty" HARNESS_HOME="$home" HARNESS_WEB_NO_NPM_GLOBAL=1 -- detect
  t_assert_eq 0 "$RC" "real runner: detect exits 0 without playwright"
  t_assert_eq false "$(jfield "$OUT" usable)" "real runner: usable:false without playwright"
  t_assert_contains "$(jfield "$OUT" reason)" "npx playwright install chromium" "real runner: install hint"

  pw="$work/pw/node_modules/playwright"
  mkdir -p "$pw"
  : >"$work/fake-chromium"
  printf '{"name":"playwright","version":"1.2.3","main":"index.js"}\n' >"$pw/package.json"
  printf 'exports.chromium = { executablePath: () => process.env.FAKE_CHROMIUM };\n' >"$pw/index.js"
  drv_plain "$st" HARNESS_PLAYWRIGHT_DIR="$work/pw" HARNESS_HOME="$home" HARNESS_WEB_NO_NPM_GLOBAL=1 FAKE_CHROMIUM="$work/fake-chromium" -- detect
  t_assert_eq true "$(jfield "$OUT" usable)" "real runner: usable with a fake playwright package"
  t_assert_eq "playwright 1.2.3" "$(jfield "$OUT" version)" "real runner: playwright version"
  drv_plain "$st" HARNESS_PLAYWRIGHT_DIR="$work/pw" HARNESS_HOME="$home" HARNESS_WEB_NO_NPM_GLOBAL=1 FAKE_CHROMIUM="$work/missing-chromium" -- detect
  t_assert_eq false "$(jfield "$OUT" usable)" "real runner: usable:false when the Chromium executable is missing"
  t_assert_contains "$(jfield "$OUT" reason)" "executable is missing" "real runner: names the missing executable"
  drv_plain "$st" HARNESS_PLAYWRIGHT_DIR="$empty" HARNESS_HOME="$work/pw" HARNESS_WEB_NO_NPM_GLOBAL=1 FAKE_CHROMIUM="$work/fake-chromium" -- detect
  t_assert_eq true "$(jfield "$OUT" usable)" "real runner: HARNESS_HOME/node_modules is searched"
else
  echo "SKIP: node is absent, real runner resolution not tested" >&2
fi

# ---- session lifecycle against the fixture runner
# boot picks its port by a bind. Where that is refused, only the boot calls below get a stubbed pick.
BOOTPATH="$PATH"
if ! t_can_bind; then
  st="$(newstate)"
  drv "$st" -- boot
  t_assert_eq 1 "$RC" "boot fails without a listener"
  t_assert_eq "" "$OUT" "boot without a listener prints no id"
  t_assert_contains "$ERR" "PermissionError" "boot without a listener says so"
  mkdir "$work/noport"
  # shellcheck disable=SC2016 # literal text of the generated stub
  {
    printf '#!/bin/sh\n'
    printf 'case "$*" in *"s.getsockname()"*) echo %s; exit 0 ;; esac\n' "$(t_port)"
    printf 'exec "%s" "$@"\n' "$(command -v python3)"
  } >"$work/noport/python3"
  chmod +x "$work/noport/python3"
  BOOTPATH="$work/noport:$PATH"
  t_defer "boot's own port pick needs a bind" "HARNESS_TEST_ONLY=test-driver-web bash tools/tests/run.sh"
fi

st="$(newstate)"
drv "$st" -- detect
t_assert_eq true "$(jfield "$OUT" usable)" "fixture runner: detect usable:true"
t_assert_eq stub-1 "$(jfield "$OUT" version)" "fixture runner: version from ping"
drv "$st" -- list
t_assert_eq "" "$OUT" "list is empty before boot"
drv "$st" -- capacity
t_assert_eq 3 "$OUT" "capacity defaults to 3"
drv "$st" PATH="$BOOTPATH" -- boot --spec firefox
t_assert_eq 2 "$RC" "boot with an unsupported spec exits 2"
drv "$st" PATH="$BOOTPATH" -- boot
t_assert_eq 0 "$RC" "boot exits 0"
t_assert_eq web-1 "$OUT" "boot prints web-1"
pid1="$(cat "$st/web/web-1/pid")"
t_assert_exit 0 kill -0 "$pid1"
drv "$st" -- list
t_assert_eq 0 "$RC" "list exits 0"
# shellcheck disable=SC2140 # the quoted parts put literal tabs into the pattern
case "$OUT" in
  web-1"	"online"	"*) t_assert_eq ok ok "list shows web-1 online" ;;
  *) t_assert_eq "web-1<TAB>online<TAB>..." "$OUT" "list shows web-1 online" ;;
esac
drv "$st" -- capacity
t_assert_eq 2 "$OUT" "capacity drops after a boot"
drv "$st" -- attach web-1
t_assert_eq 0 "$RC" "attach of web-1 exits 0"
t_assert_eq web-1 "$OUT" "attach prints the id"
drv "$st" -- attach web-9
t_assert_eq 10 "$RC" "attach of an unknown id exits 10"
drv "$st" HARNESS_STUB_CDP_DOWN=all -- attach web-1
t_assert_eq 10 "$RC" "attach exits 10 when the CDP endpoint does not answer"
drv "$st" HARNESS_STUB_CDP_DOWN=all -- list
# shellcheck disable=SC2140 # the quoted parts put literal tabs into the pattern
case "$OUT" in
  web-1"	"offline"	"*) t_assert_eq ok ok "list shows web-1 offline" ;;
  *) t_assert_eq "web-1<TAB>offline<TAB>..." "$OUT" "list shows web-1 offline" ;;
esac

drv "$st" -- launch web-1 http://127.0.0.1:1/page
t_assert_eq 0 "$RC" "launch exits 0"
t_assert_contains "$(stub_log "$st")" "navigate http://127.0.0.1:1/page" "launch navigates"
drv "$st" -- launch web-1 ftp://example.invalid/
t_assert_eq 2 "$RC" "launch with an unsupported scheme exits 2"
drv "$st" -- launch web-1
t_assert_eq 2 "$RC" "launch without a url exits 2"

drv "$st" -- shot web-1 "$work/s1.png"
t_assert_eq 0 "$RC" "shot exits 0"
t_assert_eq PNG "$(head -c 4 "$work/s1.png" | tail -c 3)" "shot writes a PNG"
drv "$st" -- shot web-1 "$work/s2.png" --width 320
t_assert_eq 0 "$RC" "shot --width exits 0"
t_assert_contains "$(stub_log "$st")" "width=320" "shot passes the width"
drv "$st" -- shot web-1 "$work/s3.png" --width abc
t_assert_eq 2 "$RC" "shot with a bad width exits 2"
drv "$st" -- shot web-1 "$work/no-dir/s.png"
t_assert_eq 2 "$RC" "shot into a missing directory exits 2"
drv "$st" -- shot web-1
t_assert_eq 2 "$RC" "shot without a file exits 2"
drv "$st" -- shot web-9 "$work/s4.png"
t_assert_eq 10 "$RC" "shot of an unknown id exits 10"

drv "$st" -- ui web-1
t_assert_eq 0 "$RC" "ui exits 0"
t_assert_contains "$OUT" 'button "Go"' "ui prints the accessibility lines"
t_assert_contains "$OUT" 'value="abc"' "ui prints values"
drv "$st" -- ui
t_assert_eq 2 "$RC" "ui without an id exits 2"

drv "$st" -- logs web-1
t_assert_eq 0 "$RC" "logs exits 0"
t_assert_contains "$OUT" "console.log hello from the stub page" "logs shows console entries"
t_assert_contains "$OUT" "net 200 GET" "logs shows network entries"
coll="$(cat "$st/web/web-1/collector.pid")"
t_assert_exit 0 kill -0 "$coll"
drv "$st" -- logs web-1 --since 99999999999
t_assert_eq 0 "$RC" "logs --since in the future exits 0"
t_assert_eq "" "$OUT" "logs --since filters older lines"
drv "$st" -- logs web-1 --bad
t_assert_eq 2 "$RC" "logs with an unknown flag exits 2"
t_assert_eq 1 "$(grep -c '^logs ' "$st.log")" "the collector is started once per session"

mkdir "$work/site"
printf 'hello-web-driver\n' >"$work/site/index.html"
drv "$st" -- serve web-1 "$work/site"
if t_can_bind; then
  t_assert_eq 0 "$RC" "serve exits 0"
  case "$OUT" in
    http://127.0.0.1:*/) t_assert_eq ok ok "serve prints a loopback URL" ;;
    *) t_assert_eq "http://127.0.0.1:<port>/" "$OUT" "serve prints a loopback URL" ;;
  esac
  url="$OUT"
  got="$(python3 -I -c 'import sys, urllib.request; print(urllib.request.urlopen(sys.argv[1], timeout=5).read().decode().strip())' "$url" 2>/dev/null || true)"
  t_assert_eq hello-web-driver "$got" "the served page is reachable on 127.0.0.1"
  srv="$(cat "$st/web/web-1/serve.pid")"
else
  t_assert_eq 1 "$RC" "serve fails without a listener"
  t_assert_eq "" "$OUT" "serve without a listener prints no URL"
  t_assert_contains "$ERR" "PermissionError" "serve without a listener says so"
  t_assert_eq no "$([ -e "$st/web/web-1/serve.pid" ] && echo yes || echo no)" "serve without a listener records no pid"
  t_defer "serve needs a loopback listener" "HARNESS_TEST_ONLY=test-driver-web bash tools/tests/run.sh"
fi
drv "$st" -- serve web-1 "$work/no-such-dir"
t_assert_eq 2 "$RC" "serve of a missing directory exits 2"
drv "$st" -- serve web-9 "$work/site"
t_assert_eq 10 "$RC" "serve of an unknown id exits 10"

# capacity ceiling and boot failure modes
drv "$st" PATH="$BOOTPATH" HARNESS_WEB_MAX=1 -- boot
t_assert_eq 1 "$RC" "boot over the ceiling exits 1"
drv "$st" HARNESS_WEB_MAX=1 -- capacity
t_assert_eq 0 "$OUT" "capacity is 0 at the ceiling"
drv "$st" PATH="$BOOTPATH" HARNESS_STUB_BOOT_FAIL=timeout -- boot
t_assert_eq 11 "$RC" "boot timeout exits 11"
# shellcheck disable=SC2012 # session names are web-<n>
t_assert_eq 1 "$(ls "$st/web" | wc -l | tr -d ' ')" "a failed boot leaves no session behind"
drv "$st" PATH="$BOOTPATH" -- boot
t_assert_eq web-2 "$OUT" "a second boot gets the next id"
pid2="$(cat "$st/web/web-2/pid")"

# release stops only what the driver started, and is idempotent
drv "$st" -- release web-1
t_assert_eq 0 "$RC" "release exits 0"
t_assert_exit 0 dead "$pid1"
t_assert_exit 0 dead "$coll"
if t_can_bind; then
  t_assert_exit 0 dead "$srv"
fi
t_assert_contains "$(stub_log "$st")" "close http://127.0.0.1:" "release closes the pages of its own browser"
if t_can_bind; then
  t_assert_eq "" "$(python3 -I -c 'import sys, urllib.request; print(urllib.request.urlopen(sys.argv[1], timeout=2).read())' "$url" 2>/dev/null || true)" "the static server is gone after release"
fi
t_assert_eq no "$([ -e "$st/web/web-1" ] && echo yes || echo no)" "release removes the session directory"
t_assert_exit 0 kill -0 "$pid2"
drv "$st" -- release web-1
t_assert_eq 0 "$RC" "release twice exits 0"
drv "$st" -- release web-99
t_assert_eq 0 "$RC" "release of an unknown id exits 0"
drv "$st" -- release
t_assert_eq 2 "$RC" "release without an id exits 2"
drv "$st" -- release web-2
t_assert_exit 0 dead "$pid2"

# a stale pid file never causes a signal to an unrelated process
drv "$st" PATH="$BOOTPATH" -- boot
real="$(cat "$st/web/web-1/pid")"
sleep 30 &
other=$!
printf '%s\n' "$other" >"$st/web/web-1/pid"
drv "$st" -- release web-1
t_assert_exit 0 kill -0 "$other"
kill "$other" 2>/dev/null || true
wait "$other" 2>/dev/null || true
kill "$real" 2>/dev/null || true
drv "$st" -- list
t_assert_eq "" "$OUT" "list is empty after releasing everything"

# ---- an unreadable or changed command line is not signalled
mkdir -p "$work/blind" "$work/once"
printf '#!/bin/sh\nexit 1\n' >"$work/blind/ps"
printf '#!/bin/sh\nprintf "Unknown\\n"\n' >"$work/blind/uname"
cp "$work/blind/uname" "$work/once/uname"
chmod +x "$work/blind/ps" "$work/blind/uname" "$work/once/uname"

st="$(newstate)"
needle="--user-data-dir=$st/web/web-1/profile"
mkdir -p "$st/web/web-1"
: >"$st/web/web-1/own"
echo http://127.0.0.1:9 >"$st/web/web-1/cdp"
pp="$(plant "$work/blind/got-term" "$needle")"
echo "$pp" >"$st/web/web-1/pid"
t_assert_contains "$(h_proc cmdline "$pp")" "$needle" "the planted command line is readable"
rc=0
PATH="$work/blind:$PATH" h_proc cmdline "$pp" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "the stubs make the planted command line unreadable"
drv "$st" PATH="$work/blind:$PATH" -- release web-1
sleep 0.5
t_assert_eq 0 "$RC" "unreadable command line: release exits 0"
t_assert_exit 0 kill -0 "$pp"
t_assert_eq no "$([ -e "$work/blind/got-term" ] && echo yes || echo no)" "unreadable command line: no signal was sent"
kill -9 "$pp" 2>/dev/null || true

st="$(newstate)"
mkdir -p "$st/web/web-1"
: >"$st/web/web-1/own"
echo http://127.0.0.1:9 >"$st/web/web-1/cdp"
pp="$(plant "$work/once/got-term")"
echo "$pp" >"$st/web/web-1/pid"
printf '#!/bin/sh\n[ ! -e "%s" ] || exit 1\n: >"%s"\nprintf "x %%s\\n" "%s"\n' \
  "$work/once/used" "$work/once/used" "--user-data-dir=$st/web/web-1/profile" >"$work/once/ps"
chmod +x "$work/once/ps"
drv "$st" PATH="$work/once:$PATH" -- release web-1
sleep 0.5
t_assert_eq 0 "$RC" "command line lost before the second signal: release exits 0"
t_assert_eq yes "$([ -e "$work/once/got-term" ] && echo yes || echo no)" "command line lost before the second signal: the first signal was sent"
t_assert_exit 0 kill -0 "$pp"
kill -9 "$pp" 2>/dev/null || true

# ---- external browser (HARNESS_WEB_CDP_URL): never closed or killed by the driver
st="$(newstate)"
ext=http://127.0.0.1:9444
drv "$st" HARNESS_WEB_CDP_URL="$ext" -- list
# shellcheck disable=SC2140 # the quoted parts put literal tabs into the pattern
case "$OUT" in
  web-cdp"	"online"	"*) t_assert_eq ok ok "list shows web-cdp online" ;;
  *) t_assert_eq "web-cdp<TAB>online<TAB>..." "$OUT" "list shows web-cdp online" ;;
esac
drv "$st" HARNESS_WEB_CDP_URL="$ext" -- capacity
t_assert_eq 3 "$OUT" "an external browser does not use capacity"
drv "$st" HARNESS_WEB_CDP_URL="$ext" -- logs web-cdp
t_assert_eq 0 "$RC" "logs of web-cdp exits 0"
t_assert_contains "$OUT" "console.log hello" "logs of web-cdp shows entries"
ecoll="$(cat "$st/web/web-cdp/collector.pid")"
drv "$st" HARNESS_WEB_CDP_URL="$ext" -- release web-cdp
t_assert_eq 0 "$RC" "release of web-cdp exits 0"
t_assert_exit 0 dead "$ecoll"
t_assert_not_contains "$(stub_log "$st")" "close " "release never closes an external browser"
drv "$st" -- attach web-cdp
t_assert_eq 10 "$RC" "web-cdp is unknown without the environment variable"
drv "$st" HARNESS_WEB_CDP_URL="$ext" HARNESS_STUB_CDP_DOWN=:9444 -- attach web-cdp
t_assert_eq 10 "$RC" "an unreachable external endpoint exits 10"

# ---- bad invocations
st="$(newstate)"
drv "$st" -- attach
t_assert_eq 2 "$RC" "attach without an id exits 2"
drv "$st" -- attach -bad
t_assert_eq 2 "$RC" "attach with a bad id exits 2"
drv "$st" -- list extra
t_assert_eq 2 "$RC" "list with an argument exits 2"
drv "$st" -- capacity --x
t_assert_eq 2 "$RC" "capacity with an argument exits 2"
drv "$st" -- boot --x
t_assert_eq 2 "$RC" "boot with an unknown flag exits 2"
drv "$st" HARNESS_WEB_MAX=abc -- capacity
t_assert_eq 2 "$RC" "a bad HARNESS_WEB_MAX exits 2"
drv "$st" -- install web-1 "$work"
t_assert_eq 3 "$RC" "install exits 3"
drv "$st" -- bogus
t_assert_eq 2 "$RC" "unknown op exits 2"
RC=0
OUT="$(HARNESS_WEB_RUNNER="$RUNNER_STUB" "$BASH_BIN" "$DRIVER" list 2>&1 </dev/null)" || RC=$?
t_assert_eq 2 "$RC" "a missing state directory exits 2"

t_summary
