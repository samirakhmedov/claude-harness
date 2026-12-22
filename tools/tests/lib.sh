#!/usr/bin/env bash
# Minimal assertion library for tools/tests/test-*.sh. Source it; never execute it.
# Assertions never abort the test (they count failures); call t_summary last.
# Counters live in the sourcing shell: assertions made inside a subshell are not counted.
# t_tmpdir registers every directory it creates in a registry file (so it also works from a
# command substitution) and the EXIT trap removes only those directories, and only when the
# name carries the harness-t. prefix. Tests must not install their own EXIT trap.
set -euo pipefail
# A test never resolves the default data directory under the real state directory.
unset XDG_STATE_HOME
# A card session inherits the loop environment, and a fixture loop that sees it works in the real run directory and board.
unset HARNESS_CARDS_RUN_DIR HARNESS_CARDS_LANE HARNESS_CARDS_CLAIMS HARNESS_CARDS_UNTIL_EPOCH HARNESS_NIGHT_PID NIGHT_RUN HARNESS_BOARD_DIR HARNESS_MAX_USD_PER_RUN
unset HARNESS_CARD_GIT HARNESS_CARD_ROOT HARNESS_CARD_ID

T_PASS=0
T_FAIL=0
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
    rm -rf "$p"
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

# t_summary: prints "PASS n / FAIL m" and exits non-zero when anything failed.
t_summary() {
  echo "PASS $T_PASS / FAIL $T_FAIL"
  if [ "$T_FAIL" -gt 0 ]; then exit 1; fi
  exit 0
}
