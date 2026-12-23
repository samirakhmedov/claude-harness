#!/usr/bin/env bash
# Unit tests for the pinned CLI list reader (cap_cli_pinned) in plugins/harness/lib/capabilities.sh.
# Every run uses a scratch plugin root and scratch HOME; nothing touches the real home directory,
# a device or the network.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"
# shellcheck source=plugins/harness/lib/portable.sh
# shellcheck disable=SC1091
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=plugins/harness/lib/capabilities.sh
# shellcheck disable=SC1091
. "$root/plugins/harness/lib/capabilities.sh"

work="$(t_tmpdir)"
home="$work/home"
mkdir -p "$home"
export HOME="$home"
export HARNESS_HOME="$work/harness-home"

# mkroot <name> <json text or ->: scratch plugin root with docs/templates/, and the list file when text is given.
mkroot() {
  mkdir -p "$work/$1/docs/templates"
  if [ "$2" != "-" ]; then
    printf '%s\n' "$2" >"$work/$1/docs/templates/cli-pins.json"
  fi
}

# run_pin <plugin_root> <version line>: sets PIN_RC, PIN_OUT and PIN_ERR in the current shell.
run_pin() {
  PIN_RC=0
  PIN_OUT="$(cap_cli_pinned "$1" "$2" 2>"$work/pin.err")" || PIN_RC=$?
  PIN_ERR="$(cat "$work/pin.err")"
}

# expect_unreadable <label> <plugin_root>: the reader must fail closed and name the list path.
expect_unreadable() {
  run_pin "$2" '2.1.346 (Claude Code)'
  t_assert_eq 2 "$PIN_RC" "$1: exit code"
  t_assert_eq "" "$PIN_OUT" "$1: nothing on stdout"
  t_assert_contains "$PIN_ERR" "$2/docs/templates/cli-pins.json" "$1: stderr names the list path"
  t_assert_contains "$PIN_ERR" "cannot read pin list" "$1: stderr says the list cannot be read"
}

# ---- shipped list against the real plugin root
real="$root/plugins/harness"

run_pin "$real" '2.1.346 (Claude Code)'
t_assert_eq 0 "$PIN_RC" "shipped list accepts 2.1.346 (Claude Code)"
t_assert_eq "" "$PIN_OUT" "accepted line prints nothing on stdout"

run_pin "$real" '2.1.354 (Claude Code)'
t_assert_eq 0 "$PIN_RC" "shipped list accepts 2.1.354 (Claude Code)"

run_pin "$real" '2.1.337 (Claude Code)'
t_assert_eq 1 "$PIN_RC" "shipped list rejects 2.1.337 (Claude Code)"
t_assert_contains "$PIN_ERR" "2.1.337" "rejection names the version"

run_pin "$real" '2.1.34 (Claude Code)'
t_assert_eq 1 "$PIN_RC" "a version prefix is not pinned"
run_pin "$real" '2.1.3460 (Claude Code)'
t_assert_eq 1 "$PIN_RC" "a longer version is not pinned"
run_pin "$real" '2.1.346 (Other Tool)'
t_assert_eq 1 "$PIN_RC" "the same version of another CLI is not pinned"
run_pin "$real" '2.1.346'
t_assert_eq 1 "$PIN_RC" "a bare version without a CLI name is not pinned"
run_pin "$real" ''
t_assert_eq 1 "$PIN_RC" "an empty line is not pinned"
run_pin "$real" '  2.1.346 (Claude Code)  '
t_assert_eq 0 "$PIN_RC" "surrounding spaces are trimmed"

# ---- the shipped file itself
shipped="$real/docs/templates/cli-pins.json"
shipped_text="$(cat "$shipped")"
t_assert_contains "$shipped_text" "Claude Code" "shipped list names Claude Code"
t_assert_contains "$shipped_text" "2.1.346" "shipped list holds 2.1.346"
t_assert_contains "$shipped_text" "2.1.354" "shipped list holds 2.1.354"
t_assert_not_contains "$shipped_text" "2.1.337" "shipped list does not hold 2.1.337"
if h_have jq; then
  t_assert_exit 0 jq -e 'any(.pins[]; .cli == "Claude Code" and (.versions | index("2.1.354")) != null and (.versions | index("2.1.346")) != null)' "$shipped"
else
  echo "DEFERRED (tool-absent:jq): jq -e 'any(.pins[]; .cli == \"Claude Code\" and (.versions | index(\"2.1.354\")) != null and (.versions | index(\"2.1.346\")) != null)' cli-pins.json"
fi

# ---- fixture lists
mkroot two '{"schema":1,"pins":[{"cli":"Claude Code","versions":["2.1.346","2.1.400"]},{"cli":"Other Tool","versions":["1.0.0"]}]}'
run_pin "$work/two" '2.1.400 (Claude Code)'
t_assert_eq 0 "$PIN_RC" "second version of an entry is accepted"
run_pin "$work/two" '1.0.0 (Other Tool)'
t_assert_eq 0 "$PIN_RC" "second entry is accepted"
run_pin "$work/two" '1.0.0 (Claude Code)'
t_assert_eq 1 "$PIN_RC" "a version pinned for another CLI is rejected"

mkroot empty '{"schema":1,"pins":[]}'
run_pin "$work/empty" '2.1.346 (Claude Code)'
t_assert_eq 1 "$PIN_RC" "an empty pins list rejects everything"

# ---- fail-closed cases
mkroot absent -
expect_unreadable "absent file" "$work/absent"

mkroot garbage 'this is not json {'
expect_unreadable "garbage text" "$work/garbage"

mkroot blank -
: >"$work/blank/docs/templates/cli-pins.json"
expect_unreadable "empty file" "$work/blank"

mkroot isdir -
mkdir -p "$work/isdir/docs/templates/cli-pins.json"
expect_unreadable "path is a directory" "$work/isdir"

mkroot shape1 '{"pins":"Claude Code"}'
expect_unreadable "pins is a string" "$work/shape1"

mkroot shape2 '[]'
expect_unreadable "top-level array" "$work/shape2"

mkroot shape3 '{"pins":[{"versions":["2.1.346"]}]}'
expect_unreadable "entry without cli" "$work/shape3"

mkroot shape4 '{"pins":[{"cli":"Claude Code","versions":"2.1.346"}]}'
expect_unreadable "versions is not a list" "$work/shape4"

mkroot shape5 '{"pins":[{"cli":"Claude Code","versions":[2]}]}'
expect_unreadable "non-string version" "$work/shape5"

# ---- contract edges
run_pin "" '2.1.346 (Claude Code)'
t_assert_eq 2 "$PIN_RC" "empty plugin root exits 2"
t_assert_contains "$PIN_ERR" "docs/templates/cli-pins.json" "empty plugin root message names the list"

py_rc=0
# shellcheck disable=SC2329 # invoked by cap_cli_pinned
( h_have() { return 1; }; cap_cli_pinned "$real" '2.1.346 (Claude Code)' ) >/dev/null 2>"$work/py.err" || py_rc=$?
py_err="$(cat "$work/py.err")"
t_assert_eq 2 "$py_rc" "python3 absent exits 2"
t_assert_contains "$py_err" "$real/docs/templates/cli-pins.json" "python3 absent message names the list path"

t_assert_exit 0 test -n "${CAP_PY_CLI_PIN:-}"

t_summary
