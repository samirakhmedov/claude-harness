#!/usr/bin/env bash
# Minimal assertion library for tools/tests/test-*.sh. Source it; never execute it.
# Assertions never abort the test (they count failures); call t_summary last.
# Counters live in the sourcing shell: assertions made inside a subshell are not counted.
# t_tmpdir registers every directory it creates in a registry file (so it also works from a
# command substitution) and the EXIT trap removes only those directories, and only when the
# name carries the harness-t. prefix. Tests must not install their own EXIT trap.
# A removal the host refuses leaves the files behind and does not change the verdict; the trap prints nothing then,
# because the runner shows the last output line of a test as its summary.
# The probes t_can_ps and t_can_bind try the operation itself and read no variable. A test uses them and t_defer as
# `if t_can_x; then <asserts>; else t_defer <what> <exact command>; fi`. t_defer must run in the sourcing shell with
# stdout not captured, otherwise the count is lost or the runner never sees the line.
set -euo pipefail
# A test never resolves the default data directory under the real state directory.
unset XDG_STATE_HOME
# A card session inherits the loop environment, and a fixture loop that sees it works in the real run directory and board.
unset HARNESS_CARDS_RUN_DIR HARNESS_CARDS_LANE HARNESS_CARDS_CLAIMS HARNESS_CARDS_UNTIL_EPOCH HARNESS_NIGHT_PID NIGHT_RUN HARNESS_BOARD_DIR HARNESS_MAX_USD_PER_RUN
unset HARNESS_CARD_GIT HARNESS_CARD_ROOT HARNESS_CARD_ID

T_PASS=0
T_FAIL=0
T_DEFER=0
T_REG="$(mktemp "${TMPDIR:-/tmp}/harness-t-reg.XXXXXX")"

t__cleanup() {
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "${p##*/}" in
      harness-t.??????*) ;;
      *) echo "t_tmpdir: refusing to remove $p (missing harness-t. prefix)" >&2; continue ;;
    esac
    [ -d "$p" ] && [ ! -L "$p" ] || continue
    rm -rf "$p" 2>/dev/null || true
  done <"$T_REG"
  rm -f "$T_REG"
}
trap t__cleanup EXIT

t__pass() { T_PASS=$((T_PASS + 1)); }
t__fail() {
  T_FAIL=$((T_FAIL + 1))
  echo "FAIL: $*" >&2
}

# t_assert_eq <expected> <actual> [message]
t_assert_eq() {
  if [ "$1" = "$2" ]; then
    t__pass
  else
    t__fail "${3:-assert_eq}: expected [$1] got [$2]"
  fi
}

# t_assert_exit <expected-code> <cmd...>: runs the command, output discarded.
t_assert_exit() {
  local want="$1" rc=0
  shift
  "$@" >/dev/null 2>&1 || rc=$?
  if [ "$rc" = "$want" ]; then
    t__pass
  else
    t__fail "assert_exit: expected $want got $rc for: $*"
  fi
}

# t_assert_contains <haystack> <needle> [message]: fixed-string containment.
t_assert_contains() {
  case "$1" in
    *"$2"*) t__pass ;;
    *) t__fail "${3:-assert_contains}: [$2] not found in [$1]" ;;
  esac
}

# t_assert_not_contains <haystack> <needle> [message]
t_assert_not_contains() {
  case "$1" in
    *"$2"*) t__fail "${3:-assert_not_contains}: [$2] unexpectedly found in [$1]" ;;
    *) t__pass ;;
  esac
}

# t_tmpdir: creates a scratch directory under ${TMPDIR:-/tmp} and prints its path.
t_tmpdir() {
  local base="${TMPDIR:-/tmp}" d
  while [ "${base%/}" != "$base" ]; do base="${base%/}"; done
  d="$(mktemp -d "$base/harness-t.XXXXXX")"
  printf '%s\n' "$d" >>"$T_REG"
  printf '%s\n' "$d"
}

# The two probes also return non-zero when their tool is missing. The caller checks `command -v ps` or
# `command -v python3` and passes the tool name to t_defer only when the tool is absent. Neither probe caches its
# result, so every call tries the operation again.

# t_can_ps: succeeds when this session may run ps.
t_can_ps() { ps -axo pid=,pgid=,stat= >/dev/null 2>&1; }

# t_can_bind: succeeds when this session may bind and listen on a loopback port.
t_can_bind() {
  python3 -I -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(1)
s.close()' >/dev/null 2>&1
}

# t_port: prints a port number for a caller that opens no listener; two calls may print the same number.
t_port() { echo "$((20000 + RANDOM % 10000))"; }

# t_defer <what> <exact command> [<absent tool>]: prints one DEFERRED line and counts it, never as a pass. A named
# tool that is present, or an empty argument, is a failed assertion and prints no line. Always returns 0.
t_defer() {
  local what="${1:-}" cmd="${2:-}" tool="${3:-}"
  if [ -z "$what" ] || [ -z "$cmd" ]; then
    t__fail "t_defer: needs <what> <exact command>"
    return 0
  fi
  if [ -n "$tool" ]; then
    if command -v "$tool" >/dev/null 2>&1; then
      t__fail "t_defer: $tool is present, so [$what] is not deferred"
      return 0
    fi
    echo "DEFERRED (tool-absent:$tool): $cmd"
  else
    echo "DEFERRED (owner-consent): $cmd # sandbox: $what"
  fi
  T_DEFER=$((T_DEFER + 1))
}

# t_summary: prints "PASS n / FAIL m", with " / DEFERRED k" only after a deferral, and exits non-zero when anything
# failed.
t_summary() {
  local suffix=""
  if [ "$T_DEFER" -gt 0 ]; then suffix=" / DEFERRED $T_DEFER"; fi
  echo "PASS $T_PASS / FAIL $T_FAIL$suffix"
  if [ "$T_FAIL" -gt 0 ]; then exit 1; fi
  exit 0
}
