#!/bin/bash
# Linux-runnable harness for agent-sandbox.sh: checks everything that does not need macOS.
# macOS behaviour (pf, launchd, dscl, Seatbelt, tmux sessions) stays DEFERRED: see TEST-CHECKLIST.md.
# Usage: HARNESS_TMP=/abs/scratch/dir bash tests/run-harness.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SCRIPT="$ROOT/agent-sandbox.sh"
EXAMPLE="$ROOT/profile.example"
: "${HARNESS_TMP:?set HARNESS_TMP (a directory under the task scratch area)}"
mkdir -p "$HARNESS_TMP"
T="$(cd "$HARNESS_TMP" && pwd)"
[ -f "$SCRIPT" ] || { echo "missing $SCRIPT" >&2; exit 2; }

# Keep the caller's environment from leaking into the option precedence cases.
unset STRICT_DNS STRICT_TRUSTD ALLOW_SIMULATOR ALLOW_GUI AGENT_LOCAL_PORTS EXTRA_LOCAL_PORTS || true

PASSED=0; FAILED=0; SKIPPED=0
pass() { PASSED=$((PASSED + 1)); echo "PASS  $1"; }
fail() { FAILED=$((FAILED + 1)); echo "FAIL  $1"; }
skip() { SKIPPED=$((SKIPPED + 1)); echo "SKIP  $1"; }

# in_lib FUNC ARGS...: source the script without running main, then run FUNC in that subshell.
in_lib() {
  (
    AGENT_SANDBOX_SOURCE_ONLY=1; export AGENT_SANDBOX_SOURCE_ONLY
    set +e
    # shellcheck disable=SC1090
    . "$SCRIPT" 2>/dev/null
    "$@"
  ) < /dev/null
}

expect_ok() {
  local label=$1 rc=0; shift
  in_lib "$@" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then pass "$label"; else fail "$label (exit $rc, expected 0)"; fi
}
expect_bad() {
  local label=$1 rc=0; shift
  in_lib "$@" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then pass "$label"; else fail "$label (exit 0, expected failure)"; fi
}

# --- case functions (run inside the sourced subshell) ------------------------------
case_load() { load_task_profile "$1"; }
case_precedence() {
  STATE="$T/state-prec"; mkdir -p "$STATE"
  load_task_profile "$1"
  load_options
  apply_task_profile
  [ "$OPT_ALLOW_BROWSER" = 1 ] || exit 1
}
case_env_overlay() {
  ALLOW_GUI=1; export ALLOW_GUI
  load_task_profile "$1"
  [ "$OPT_ALLOW_GUI" = 1 ] || exit 1
  profile_delta | grep -q 'ALLOW_GUI' || exit 1
}
case_delta_empty() {
  load_task_profile "$1"
  [ -z "$(profile_delta)" ] || exit 1
}
case_delta_nonempty() {
  load_task_profile "$1"
  [ -n "$(profile_delta)" ] || exit 1
}
case_consent() {
  NAME=harness
  load_task_profile "$1"
  consent_gate
}
case_window_base() {
  OPT_INSTALL_DOMAINS=""
  [ "$(window_hosts | tr '\n' ' ' | sed 's/ $//')" = "$INSTALL_ALLOW" ] || exit 1
}
case_window_install() {
  OPT_INSTALL_DOMAINS="r.example.org"
  window_hosts | grep -qx 'r.example.org' || exit 1
  [ "$(window_hosts | wc -l | tr -d ' ')" -eq $(( $(printf '%s\n' $INSTALL_ALLOW | wc -l | tr -d ' ') + 1 )) ] || exit 1
}
case_window_alone() {
  OPT_INSTALL_DOMAINS=""
  OPT_ALLOW_DOMAINS="a.example.org"; OPT_TOOLS_NPM="x"; OPT_ALLOW_BROWSER=1
  [ "$(window_hosts | tr '\n' ' ' | sed 's/ $//')" = "$INSTALL_ALLOW" ] || exit 1
}
case_guard() {
  BASE="$T/gen-guard"; GUARD_PLIST="$T/gen-guard.plist"
  mkdir -p "$BASE"
  launchctl() { return 0; }
  chown() { return 0; }
  dscl() { return 0; }
  pfctl() { return 0; }
  write_guard
}
# case_pf PORTS: writes pf.rules for EXTRA_LOCAL_PORTS=PORTS with the default ephemeral range.
case_pf() {
  STATE="$T/gen-pf"; mkdir -p "$STATE"; rm -f "$STATE/pf.rules"
  NAME=harness; UID_N=601; PORT=20601; DEV_LO=36010; DEV_HI=36019; EMU_PORT=5678; EMU_PORT2=5679
  OPT_EXTRA_LOCAL_PORTS=$1
  pfctl() { return 0; }
  sysctl() { return 1; }
  write_pf_rules 2>/dev/null
  PF_IN=$(grep '^block drop in ' "$STATE/pf.rules")
  PF_OUT=$(grep '^pass  out quick on lo0 proto tcp from any to any port' "$STATE/pf.rules")
}
case_pf_ephemeral() {
  case_pf "$1"
  case "$PF_IN" in *"$2"*) exit 1;; esac
  case "$PF_OUT" in *"$2"*) ;; *) exit 1;; esac
}
case_pf_owned() {
  case_pf "$1"
  case "$PF_IN" in *"$2"*) ;; *) exit 1;; esac
}
case_pf_never_ephemeral() {
  case_pf "$1"
  printf '%s\n' "$PF_IN" | grep -qE '(^|[^0-9])(49[1-9][0-9][0-9]|5[0-9]{4}|6[0-5][0-9]{3})([^0-9]|$)' && exit 1
  exit 0
}
case_proxy() {
  BASE="$T/gen-proxy"; mkdir -p "$BASE"
  chown() { return 0; }
  write_proxy
  [ -s "$BASE/proxy.py" ] || exit 1
}
case_profile() {
  STATE="$T/gen-profile"; mkdir -p "$STATE"
  HOME_DIR="/Users/agent-harness"; USER_NAME="agent-harness"; ATMP="/private/tmp/agent-harness"
  OPT_STRICT_DNS=1; OPT_STRICT_TRUSTD=0; OPT_ALLOW_SIMULATOR=0; OPT_ALLOW_GUI=0
  chown() { return 0; }
  write_profile
  grep -q '(version 1)' "$STATE/profile.sb" || exit 1
}
case_profile_body() {
  STATE="$T/gen-body"; mkdir -p "$STATE"
  HOME_DIR="/Users/agent-harness"; USER_NAME="agent-harness"; ATMP="/private/tmp/agent-harness"
  OPT_STRICT_DNS=1; OPT_STRICT_TRUSTD=0; OPT_ALLOW_SIMULATOR=0; OPT_ALLOW_GUI=0
  profile_body full > "$T/profile-body.sb"
}

case_workdir_single() {
  HOME_DIR="$T/home-one"; mkdir -p "$HOME_DIR/workspace/import-a/.claude/agents" "$HOME_DIR/workspace/import-b"
  [ "$(agent_workdir 2>/dev/null)" = "import-a" ] || exit 1
}
case_workdir_none() {
  HOME_DIR="$T/home-none"; mkdir -p "$HOME_DIR/workspace/import-a"
  [ -z "$(agent_workdir 2>/dev/null)" ] || exit 1
}
case_workdir_two() {
  HOME_DIR="$T/home-two"; mkdir -p "$HOME_DIR/workspace/import-a/.claude/agents" "$HOME_DIR/workspace/import-b/.claude/agents"
  [ -z "$(agent_workdir 2>/dev/null)" ] || exit 1
}
case_workdir_dir() {
  HOME_DIR="$T/home-dir"; mkdir -p "$HOME_DIR/workspace/proj"
  [ "$(agent_workdir proj 2>/dev/null)" = "proj" ] || exit 1
}
case_workdir_bad() { HOME_DIR="$T/home-dir"; agent_workdir "../etc"; }
case_workdir_link() {
  HOME_DIR="$T/home-link"; mkdir -p "$HOME_DIR/workspace" "$T/elsewhere/.claude/agents"
  ln -sfn "$T/elsewhere" "$HOME_DIR/workspace/import-x"
  [ -z "$(agent_workdir 2>/dev/null)" ] || exit 1
}
# Refresh: baseline manifest at import, then owner-side changes; the agent changed one file.
case_refresh() {
  local src="$T/rf-src" dst="$T/rf-dst" man="$T/rf.manifest" out
  rm -rf "$src" "$dst"; mkdir -p "$src/t/research" "$src/t/plan"
  printf 'a1\n' > "$src/t/research/answers.md"; printf 'p1\n' > "$src/t/plan/index.md"; printf 's1\n' > "$src/t/state.json"
  cp -R "$src" "$dst"
  python3 -I -S -c "$MANIFEST_PY" "$dst" > "$man" || exit 1
  printf 'a2\n' > "$src/t/research/answers.md"        # owner edit, agent untouched: updated
  printf 's1\n' > "$src/t/state.json"; printf 's-agent\n' > "$dst/t/state.json"; printf 's2\n' > "$src/t/state.json"   # both changed: kept
  printf 'n\n' > "$src/t/research/new.md"             # new: added
  printf 'x\n' > "$src/t/.env"                        # secret: never copied
  out=$(python3 -I -S -c "$REFRESH_PY" "$src" "$dst" "$man" "$(id -u)" 0 t) || exit 1
  [ "$(cat "$dst/t/research/answers.md")" = a2 ] || exit 1
  [ "$(cat "$dst/t/state.json")" = s-agent ] || exit 1
  [ "$(cat "$dst/t/state.json.owner")" = s2 ] || exit 1
  [ "$(cat "$dst/t/research/new.md")" = n ] || exit 1
  [ ! -e "$dst/t/.env" ] || exit 1
  printf '%s\n' "$out" | grep -q '1 added, 1 updated, 1 unchanged, 1 kept' || exit 1
  grep -q 'refresh:' "$dst/IMPORT-REFRESH.log" || exit 1
  grep -q '  t/research/new.md$' "$man" || exit 1
}
case_refresh_symlink() {
  local src="$T/rs-src" dst="$T/rs-dst"
  rm -rf "$src" "$dst" "$T/rs-outside"; mkdir -p "$src/t/sub" "$dst/t" "$T/rs-outside"
  printf 'x\n' > "$src/t/sub/f.md"
  ln -s "$T/rs-outside" "$dst/t/sub"                   # agent-planted link must not be followed
  python3 -I -S -c "$REFRESH_PY" "$src" "$dst" "$T/rs.manifest" "$(id -u)" 0 t >/dev/null 2>&1 && exit 1
  [ ! -e "$T/rs-outside/f.md" ] || exit 1
}

# try_gen NAME FUNC: pass on exit 0, skip when a macOS-only tool is missing, otherwise fail.
try_gen() {
  local name=$1 func=$2 rc=0 err
  err=$(in_lib "$func" 2>&1 >/dev/null) || rc=$?
  if [ "$rc" -eq 0 ]; then pass "$name"; return 0; fi
  if printf '%s' "$err" | grep -q 'command not found'; then skip "$name (macOS tool missing)"; return 0; fi
  if [ ! -x /usr/bin/sandbox-exec ] && printf '%s' "$err" | grep -q 'does not compile'; then
    skip "$name (sandbox-exec unavailable)"; return 0
  fi
  fail "$name (exit $rc: $(printf '%s' "$err" | head -n 1))"
  return 0
}

# mkprof NAME CONTENT: write a profile file under the scratch dir and print its path.
mkprof() {
  printf '%s\n' "$2" > "$T/$1"
  printf '%s' "$T/$1"
}

echo "== profile validation =="
BASELINE=$(mkprof baseline.prof 'TASK_SUMMARY=Baseline task')
expect_ok "valid profile.example accepted" case_load "$EXAMPLE"
expect_ok "baseline profile accepted" case_load "$BASELINE"
expect_bad "unknown key rejected" case_load "$(mkprof bad-key.prof 'FOO=1')"
expect_bad "ALLOW_DOMAINS with ; rejected" case_load "$(mkprof bad-semi.prof 'ALLOW_DOMAINS=a.example.org;id')"
expect_bad "ALLOW_DOMAINS leading dot rejected" case_load "$(mkprof bad-dot-allow.prof 'ALLOW_DOMAINS=.example.org')"
expect_bad "INSTALL_DOMAINS leading dot rejected" case_load "$(mkprof bad-dot-inst.prof 'INSTALL_DOMAINS=.example.org')"
expect_bad "TOOLS_BREW command substitution rejected" case_load "$(mkprof bad-brew.prof 'TOOLS_BREW=$(id)')"
ITEMS=""; i=0
while [ "$i" -lt 33 ]; do ITEMS="$ITEMS pkg$i"; i=$((i + 1)); done
expect_bad "33-item list rejected" case_load "$(mkprof bad-many.prof "TOOLS_BREW=$ITEMS")"
expect_bad "duplicate key rejected" case_load "$(mkprof bad-dup.prof 'TOOLS_BREW=jq
TOOLS_BREW=ripgrep')"
BIG="$T/bad-big.prof"
{ printf 'TASK_SUMMARY='; head -c 5000 /dev/zero | tr '\0' 'a'; printf '\n'; } > "$BIG"
expect_bad "file over 4096 bytes rejected" case_load "$BIG"
NP="$T/bad-nonprint.prof"
printf 'TASK_SUMMARY=ab\001cd\n' > "$NP"
expect_bad "non-printable byte rejected" case_load "$NP"
ln -sf "$BASELINE" "$T/link.prof"
expect_bad "symlink path rejected" case_load "$T/link.prof"
mkdir -p "$T/dir.prof"
expect_bad "directory path rejected" case_load "$T/dir.prof"
expect_bad "ALLOW_GUI=2 rejected" case_load "$(mkprof bad-gui.prof 'ALLOW_GUI=2')"

echo "== precedence =="
expect_ok "profile ALLOW_BROWSER survives cmd_create sequence" case_precedence "$(mkprof browser.prof 'ALLOW_BROWSER=1')"
expect_ok "env ALLOW_GUI overlays baseline profile" case_env_overlay "$BASELINE"

echo "== consent =="
expect_ok "baseline delta is empty" case_delta_empty "$BASELINE"
expect_ok "baseline consent_gate passes without a TTY" case_consent "$BASELINE"
for kv in ALLOW_GUI=1 ALLOW_BROWSER=1 ALLOW_SIMULATOR=1 STRICT_DNS=0 EXTRA_LOCAL_PORTS=8080 TOOLS_NPM=x \
          ALLOW_DOMAINS=a.example.org INSTALL_DOMAINS=r.example.org; do
  pf=$(mkprof "consent-${kv%%=*}.prof" "$kv")
  expect_ok "${kv%%=*} yields a delta" case_delta_nonempty "$pf"
  expect_bad "${kv%%=*} refused by consent_gate without a TTY" case_consent "$pf"
done

echo "== install window =="
expect_ok "window_hosts baseline equals INSTALL_ALLOW" case_window_base
expect_ok "INSTALL_DOMAINS adds exactly its hosts" case_window_install
expect_ok "ALLOW_DOMAINS, TOOLS_NPM, ALLOW_BROWSER add no host" case_window_alone
if grep -qE 'registry\.npmjs|pypi\.org|pythonhosted|playwright\.dev|playwright\.download' "$SCRIPT"; then
  fail "script ships a registry or download host"
else
  pass "script ships no registry or download host"
fi

echo "== generators =="
expect_ok "write_guard runs with stubs" case_guard

echo "== pf loopback rules =="
expect_ok "ephemeral EXTRA_LOCAL_PORTS is outbound only, not in the inbound block" case_pf_ephemeral "49152:65535" "49152:65535"
expect_ok "range touching the ephemeral range is outbound only" case_pf_ephemeral "40000:50000" "40000:50000"
expect_ok "inbound block never covers an ephemeral port" case_pf_never_ephemeral "8080, 49152:65535, 60000"
expect_ok "non-ephemeral extra port stays squat-protected" case_pf_owned "8080, 9000 : 9009" "8080, 9000:9009"
expect_ok "default rules protect the dev and emulator blocks" case_pf_owned "" "36010:36019, 5678:5679"
for bad in "0" "9009:9000" "70000" "1:2:3"; do
  expect_bad "EXTRA_LOCAL_PORTS '$bad' rejected" case_pf "$bad"
done
DS=$(awk '/^cmd_destroy\(\)/ {on=1} on {print} on && /^}/ {exit}' "$SCRIPT")
RM_LN=$(printf '%s\n' "$DS" | grep -n 'rm -f "$STATE/pf.rules"' | head -1 | cut -d: -f1)
FL_LN=$(printf '%s\n' "$DS" | grep -n 'pfctl -a "agent-sandbox/$NAME" -F all' | head -1 | cut -d: -f1)
if [ -n "$RM_LN" ] && [ -n "$FL_LN" ] && [ "$RM_LN" -lt "$FL_LN" ]; then
  pass "cmd_destroy removes pf.rules before the first flush (guard cannot reload)"
else
  fail "cmd_destroy removes pf.rules before the first flush (guard cannot reload)"
fi
if [ "$(printf '%s\n' "$DS" | grep -c 'pfctl -a "agent-sandbox/$NAME" -F all')" -ge 2 ]; then
  pass "cmd_destroy flushes the anchor again after removing state"
else
  fail "cmd_destroy flushes the anchor again after removing state"
fi
G="$T/gen-guard/guard.sh"; P="$T/gen-guard.plist"
if bash -n "$G" 2>/dev/null; then pass "guard.sh passes bash -n"; else fail "guard.sh passes bash -n"; fi
if python3 -I -c 'import plistlib,sys;plistlib.load(open(sys.argv[1],"rb"))' "$P" 2>/dev/null; then
  pass "guard plist parses with plistlib"
else
  fail "guard plist parses with plistlib"
fi
for marker in 'LaunchAgents present' 'crontab present' 'Aqua/GUI bootstrap' 'ALLOW_SIMULATOR=1'; do
  if grep -qF "$marker" "$G" 2>/dev/null; then pass "guard tripwire marker: $marker"; else fail "guard tripwire marker: $marker"; fi
done
n=$(grep -cF 'pfctl -f /etc/pf.conf' "$G" 2>/dev/null || true)
if [ "$n" = 1 ]; then pass "guard has exactly one pfctl -f /etc/pf.conf"; else fail "guard pfctl -f /etc/pf.conf count is $n"; fi

try_gen "write_proxy" case_proxy
if [ -s "$T/gen-proxy/proxy.py" ]; then
  if python3 -I -m py_compile "$T/gen-proxy/proxy.py" 2>/dev/null; then pass "proxy.py compiles"; else fail "proxy.py compiles"; fi
fi
try_gen "write_profile" case_profile
if [ -s "$T/gen-profile/profile.sb" ]; then
  if grep -q '(version 1)' "$T/gen-profile/profile.sb"; then pass "Seatbelt text present"; else fail "Seatbelt text present"; fi
fi
expect_ok "profile_body full generates" case_profile_body
if [ -s "$T/gen-proxy/proxy.py" ]; then
  if out=$(timeout 120 python3 -I "$HERE/proxy-fd-test.py" "$T/gen-proxy/proxy.py" "$T/proxy-fd" 2>&1); then
    pass "proxy answers 503 (not 'not in allowlist') when descriptors run out"
  else
    fail "proxy descriptor exhaustion: $(printf '%s' "$out" | tail -n 2 | tr '\n' ' ')"
  fi
fi

echo "== start directory and refresh =="
expect_ok "run/shell start in the single import holding .claude/agents" case_workdir_single
expect_ok "no import with .claude/: start in ~/workspace" case_workdir_none
expect_ok "two imports with .claude/: start in ~/workspace" case_workdir_two
expect_ok "--dir names a directory under ~/workspace" case_workdir_dir
expect_bad "--dir with .. rejected" case_workdir_bad
expect_ok "a symlinked import is not chosen" case_workdir_link
expect_ok "refresh: update, add, keep agent change, skip secrets, log, manifest" case_refresh
expect_ok "refresh refuses a symlink under the import" case_refresh_symlink
if grep -q '(allow default)' "$T/profile-body.sb" 2>/dev/null; then pass "profile_body Seatbelt text"; else fail "profile_body Seatbelt text"; fi

echo "== static =="
HELP=$(bash "$SCRIPT" help 2>&1 || true)
for w in create run attach watch shell allow lock unlock update stop status list audit export setpw destroy import refresh --profile --dir --replace; do
  if printf '%s\n' "$HELP" | grep -qF -- "$w"; then pass "help mentions $w"; else fail "help mentions $w"; fi
done

# Bash 3.2 scan; the patterns use bracket tricks so this file does not match itself.
BASH4='declare -[A]|map[f]ile|read[a]rray|\$\{[A-Za-z_]+(,,|[\^][\^])\}|;;[&]|[|][&]'
for f in "$SCRIPT" "$HERE"/*.sh "$ROOT"/bootstrap/*.sh "$ROOT"/../../.agents/bin/*.sh; do
  if grep -qE "$BASH4" "$f"; then fail "bash 3.2 scan: $(basename "$f")"; else pass "bash 3.2 scan: $(basename "$f")"; fi
done
MARK='PERS-[0-9]{1,}'
if grep -rqE "$MARK" "$ROOT" --include='*.sh' --include='*.example'; then fail "no task-id markers"; else pass "no task-id markers"; fi
IMP=$(awk '/^cmd_import\(\)/ {on=1} on {print} on && /^}/ {exit}' "$SCRIPT")
for w in kill_agent_procs import.tmp MANIFEST_PY; do
  if printf '%s\n' "$IMP" | grep -qF "$w"; then pass "cmd_import contains $w"; else fail "cmd_import contains $w"; fi
done
RF=$(awk '/^cmd_refresh\(\)/ {on=1} on {print} on && /^}/ {exit}' "$SCRIPT")
for w in kill_agent_procs resolve_src "has_session shell"; do
  if printf '%s\n' "$RF" | grep -qF "$w"; then pass "cmd_refresh contains $w"; else fail "cmd_refresh contains $w"; fi
done

echo "harness: $PASSED passed, $FAILED failed, $SKIPPED skipped"
[ "$FAILED" -eq 0 ]
