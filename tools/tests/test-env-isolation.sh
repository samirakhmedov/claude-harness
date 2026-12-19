#!/usr/bin/env bash
# Tests that tools/tests/lib.sh isolates every test from the card-loop environment. A card session inherits
# the loop variables; without the unset in lib.sh a fixture loop started from a test would work in the real run
# directory and board. Part A checks the variables directly. Part B starts a fixture card loop with the
# variables pointing at a scratch "real" run directory and board and checks that both stay byte-identical.
# `claude`, `sleep` and the notifiers are stubs from fixtures/cards; HOME and the git identity are scratch.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

fx="$here/fixtures/cards"

# ---- Part A: lib.sh clears the card-loop variables
for n in HARNESS_CARDS_RUN_DIR HARNESS_CARDS_LANE HARNESS_CARDS_CLAIMS HARNESS_CARDS_UNTIL_EPOCH HARNESS_NIGHT_PID NIGHT_RUN HARNESS_BOARD_DIR HARNESS_MAX_USD_PER_RUN; do
  # shellcheck disable=SC2016 # the child shell expands these
  got="$(env "$n=leak" bash -c '. "$1"; if [ -n "${!2+x}" ]; then echo set; else echo unset; fi' _ "$here/lib.sh" "$n")"
  t_assert_eq unset "$got" "$n is cleared by lib.sh"
done
# HARNESS_HOME is deliberately not cleared: tests that need a scratch home set it themselves.
# shellcheck disable=SC2016 # the child shell expands these
got="$(env HARNESS_HOME=keep bash -c '. "$1"; printf "%s" "${HARNESS_HOME-}"' _ "$here/lib.sh")"
t_assert_eq keep "$got" "HARNESS_HOME is left alone by lib.sh"

# ---- Part B: a fixture loop with leaking variables leaves the real run directory and board alone
missing=""
for tool in jq python3 git; do
  command -v "$tool" >/dev/null 2>&1 || { missing="$tool"; break; }
done
if [ -n "$missing" ]; then
  echo "DEFERRED (tool-absent:$missing): bash tools/tests/test-env-isolation.sh (the behavioural check was skipped)"
  t_summary
fi

work="$(t_tmpdir)"
export HOME="$work/home" HARNESS_HOME="$work/hh" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid
mkdir -p "$HOME" "$HARNESS_HOME" "$work/proj/scen" "$work/proj/pf"

# fail closed: the stub claude must come first on the child PATH, never a real binary
stub_path="$fx/bin:$PATH"
first="$(PATH="$stub_path" command -v claude || true)"
if [ "$first" != "$fx/bin/claude" ]; then
  t_assert_eq "$fx/bin/claude" "$first" "the stub claude is not first on PATH; refusing to run the fixture loop"
  t_summary
fi

# the scratch "real" night directory, with one spent line above the cap the child passes
real="$work/real"
mkdir -p "$real"
printf 'earlier run\n' >"$real/driver.log"
printf 'old\t99.0\n' >"$real/spent.tsv"

# the scratch project: one commit on main, run state excluded from git
git -C "$work/proj" init -q
git -C "$work/proj" symbolic-ref HEAD refs/heads/main
printf 'base\n' >"$work/proj/shared.txt"
git -C "$work/proj" add shared.txt
git -C "$work/proj" commit -q -m "initial"
printf '.tasks/\n.worktrees/\n.night/\nboard/\n.harness/\n' >>"$work/proj/.git/info/exclude"

# the scratch "real" board, empty
"$root/plugins/harness/bin/harness-board" --board-dir "$work/board" init >/dev/null

# snap <dir>: digest of the file contents and of the tree layout
snap() { (cd "$1" && { find . -type f -exec shasum {} + | sort; find . | sort; }) | shasum; }
real_before="$(snap "$real")"
board_before="$(snap "$work/board")"

# The child sources lib.sh first: with the unset line the loop starts as its own main run, without it the
# leaked lane variables send it into the scratch real run directory. No exec, so the EXIT trap of lib.sh runs.
rc=0
# shellcheck disable=SC2016 # the child shell expands these
(cd "$work/proj" && env HARNESS_CARDS_LANE=1 HARNESS_CARDS_RUN_DIR="$real" HARNESS_CARDS_CLAIMS="$real/claims" HARNESS_CARDS_UNTIL_EPOCH=9999999999 HARNESS_NIGHT_PID=$$ NIGHT_RUN="$real" HARNESS_BOARD_DIR="$work/board" HARNESS_MAX_USD_PER_RUN=1 HOME="$work/home" HARNESS_HOME="$work/hh" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid HARNESS_PROJECT_ROOT="$work/proj" PATH="$stub_path" STUB_ROOT="$work/proj" STUB_LOG="$work/proj/stub.log" STUB_SCEN="$work/proj/scen" STUB_PBIN="$root/plugins/harness/bin" STUB_PF_LOG="$work/proj/pf.log" STUB_PF_DIR="$work/proj/pf" STUB_NOTIFY_LOG="$work/proj/notify.log" TZ=UTC HARNESS_RUN_POLL_S=1 HARNESS_RUN_KILL_GRACE_S=2 HARNESS_RUN_RESULT_GRACE_S=1 bash -c '. "$1"; shift; bash "$@"' _ "$here/lib.sh" "$root/plugins/harness/lib/run-cards.sh" --cards --plugin-root "$fx/plugin" --board-dir "$work/board" --lanes 1 --max-usd 10) >"$work/child.out" 2>&1 || rc=$?

t_assert_eq "$real_before" "$(snap "$real")" "run directory is unchanged when the card-loop variables leak"
t_assert_eq no "$([ -e "$real/STOPPED" ] && echo yes || echo no)" "no STOPPED marker lands in the run directory"
t_assert_eq "$board_before" "$(snap "$work/board")" "board is unchanged when the card-loop variables leak"
t_assert_eq yes "$([ -d "$work/proj/.night" ] && echo yes || echo no)" "the fixture loop ran as its own main run (exit $rc: $(tail -n 3 "$work/child.out" | tr '\n' ' '))"

t_summary
