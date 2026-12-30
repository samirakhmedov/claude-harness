#!/usr/bin/env bash
# Test of the build step build.direction-check on scratch projects, with the real ladder: when `harness-ladder steps`
# lists it, that `audit` names it when unrecorded, that unknown answers keep it, that a tree with no direction has the
# build steps it had before (also with an old python3 on PATH), and that it cannot be skipped. The answers of
# harness-direction that no tree can produce come from a stub next to a copy of harness-ladder.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
# shellcheck disable=SC1091
. "$here/fixtures/direction/kit/kit.sh"

unset HARNESS_MAIN_BRANCH HARNESS_DIRECTION_SELF_ROOT
kit_repo

P="$root/plugins/harness"
L="$P/bin/harness-ladder"
S="$P/bin/harness-state"
D="$P/bin/harness-direction"
CAPS="$here/fixtures/ladder/caps-none.json"
PG="$here/fixtures/direction/applicable/pages"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
printf '%s\n' '{"drivers":{"fake":{"usable":true}}}' >"$w/caps-usable.json"

# The build lists of a worktree task with no usable driver.
LIGHT_NONE=$'build.executors\nbuild.pre-verify\nbuild.owner-checks\nbuild.final-verifier'
FULL_NONE=$'build.executors\nbuild.verify-each-wave\nbuild.pre-verify\nbuild.owner-checks\nbuild.final-verifier\nbuild.critic'
LIGHT_DIR=$'build.executors\nbuild.pre-verify\nbuild.owner-checks\nbuild.direction-check\nbuild.final-verifier'
FULL_DIR=$'build.executors\nbuild.verify-each-wave\nbuild.pre-verify\nbuild.owner-checks\nbuild.direction-check\nbuild.final-verifier\nbuild.critic'

# ---- Helpers. They set globals, so none of them is called in $(...).
run() { # run <cmd...>: sets RC and OUT (stdout and stderr merged)
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}

# new_project <name>: sets PRJ to a new repository on main with one commit.
new_project() {
  PRJ="$w/$1"
  mkdir -p "$PRJ"
  git -C "$PRJ" init -q
  git -C "$PRJ" symbolic-ref HEAD refs/heads/main
  printf 'base\n' >"$PRJ/base.txt"
  git -C "$PRJ" add -- base.txt
  git -C "$PRJ" commit -q -m initial
}

# new_task <id>: sets TD and WT and creates the state of a worktree task.
new_task() {
  TD="$PRJ/.tasks/$1"
  WT="$PRJ/.worktrees/$1"
  mkdir -p "$TD" "$WT"
  bash "$S" init "$TD" --task-id "$1" --isolation worktree --branch "$1" --worktree "$WT"
}

# set_worktree <json|absent>: rewrites the recorded worktree, or drops the key.
set_worktree() {
  if [ "$1" = absent ]; then
    jq 'del(.worktree)' "$TD/state.json" >"$TD/state.json.tmp"
  else
    jq --argjson wt "$1" '.worktree = $wt' "$TD/state.json" >"$TD/state.json.tmp"
  fi
  mv "$TD/state.json.tmp" "$TD/state.json"
}

put_page() { # put_page <tree>: an approved page
  mkdir -p "$1/docs/direction"
  cp "$PG/approved.md" "$1/docs/direction/a.md"
}

put_draft() { # put_draft <tree>: a draft page
  mkdir -p "$1/docs/direction"
  cp "$PG/draft.md" "$1/docs/direction/a.md"
}

steps_of() { # steps_of <profile> [caps file]
  run bash "$L" steps --stage build --profile "$1" --task-dir "$TD" --capabilities "${2:-$CAPS}" --plugin-root "$P"
}

audit_of() { # audit_of <profile>
  run bash "$L" audit --stage build --profile "$1" --task-dir "$TD" --capabilities "$CAPS" --plugin-root "$P"
}

# lists <label> <light expected> <full expected>
lists() {
  steps_of light
  t_assert_eq 0 "$RC" "$1: light exit ($OUT)"
  t_assert_eq "$2" "$OUT" "$1: light list"
  steps_of full
  t_assert_eq 0 "$RC" "$1: full exit ($OUT)"
  t_assert_eq "$3" "$OUT" "$1: full list"
}

# record_done <ids, one per line>: records each step of the task as done.
record_done() {
  local id
  while IFS= read -r id; do
    run bash "$S" step "$TD" "$id" "done" --reason fixture --stage build
    t_assert_eq 0 "$RC" "record $id: exit ($OUT)"
  done <<<"$1"
}

# ---- Case 1: no page
new_project p1
new_task ABC-001-no-page
lists "no page" "$LIGHT_NONE" "$FULL_NONE"
audit_of light
t_assert_contains "$OUT" "AUDIT-NOT-APPLICABLE build.direction-check" "no page: audit"
record_done "$LIGHT_NONE"
audit_of light
t_assert_eq 0 "$RC" "no page: audit exit without a direction record ($OUT)"

# ---- Case 2: an approved page in the recorded worktree only
new_project p2
new_task ABC-002-approved
put_page "$WT"
lists "approved page" "$LIGHT_DIR" "$FULL_DIR"
steps_of light "$w/caps-usable.json"
t_assert_eq 0 "$RC" "approved page, usable driver: exit"
t_assert_eq $'build.executors\nbuild.pre-verify\nbuild.owner-checks\nbuild.device-test\nbuild.direction-check\nbuild.final-verifier' \
  "$OUT" "approved page, usable driver: list"
record_done "$LIGHT_NONE"
audit_of light
t_assert_eq 1 "$RC" "approved page, step unrecorded: audit exit ($OUT)"
t_assert_contains "$OUT" "AUDIT-MISSING build.direction-check" "approved page, step unrecorded: audit"
record_done build.direction-check
audit_of light
t_assert_eq 0 "$RC" "approved page, step recorded: audit exit ($OUT)"
t_assert_contains "$OUT" "OK audit build" "approved page, step recorded: audit"

# ---- Case 3: the configured pages directory of the project is missing
new_project p3
new_task ABC-003-missing-dir
TD3="$TD"
mkdir -p "$HARNESS_BOARD_DIR/cards" "$PRJ/.tasks/ABC-900-shop"
printf '%s\n' '---' 'id: ABC-003-missing-dir' 'project: ABC-900-shop' '---' \
  >"$HARNESS_BOARD_DIR/cards/ABC-003-missing-dir.md"
printf '%s\n' '{"pages_dir":"design/pages"}' >"$PRJ/.tasks/ABC-900-shop/flow-config.json"
run bash "$D" applicable --tree "$WT" --task-dir "$TD"
t_assert_eq 2 "$RC" "missing directory: applicable exit ($OUT)"
t_assert_contains "$OUT" "pages directory not found in the tree" "missing directory: applicable message"
lists "missing directory" "$LIGHT_DIR" "$FULL_DIR"
audit_of light
t_assert_contains "$OUT" "AUDIT-MISSING build.direction-check" "missing directory: audit"
mkdir -p "$WT/design/pages"
lists "the configured directory exists and is empty" "$LIGHT_NONE" "$FULL_NONE"

# ---- Case 4: only a draft page
new_project p4
new_task ABC-004-draft
put_draft "$WT"
lists "draft page" "$LIGHT_NONE" "$FULL_NONE"

# ---- Case 5: which tree is asked
new_project p5
new_task ABC-005-tree
put_page "$PRJ"
lists "page in the root only, recorded worktree" "$LIGHT_NONE" "$FULL_NONE"

set_worktree '".worktrees/ABC-005-tree"'
# A current directory outside the project: a relative worktree must not be resolved against it.
steps_elsewhere() {
  # shellcheck disable=SC2016 # the inner shell expands its own arguments
  run bash -c 'cd "$1" && shift && bash "$@"' _ "$w" "$L" steps --stage build --profile light --task-dir "$TD" \
    --capabilities "$CAPS" --plugin-root "$P"
}
steps_elsewhere
t_assert_eq 0 "$RC" "relative worktree without a page: exit ($OUT)"
t_assert_eq "$LIGHT_NONE" "$OUT" "relative worktree without a page: list"
put_page "$WT"
steps_elsewhere
t_assert_eq 0 "$RC" "relative worktree with a page: exit ($OUT)"
t_assert_eq "$LIGHT_DIR" "$OUT" "relative worktree with a page: list"

for value in null absent; do
  set_worktree "$value"
  lists "worktree $value, page in the root" "$LIGHT_DIR" "$FULL_DIR"
  rm "$PRJ/docs/direction/a.md"
  lists "worktree $value, page only outside the root tree" "$LIGHT_NONE" "$FULL_NONE"
  put_page "$PRJ"
done

# ---- Case 6: unknown answers keep the step. No page anywhere.
new_project p6
new_task ABC-006-unknown
set_worktree "\"$PRJ/.worktrees/gone\""
lists "recorded worktree does not exist" "$LIGHT_DIR" "$FULL_DIR"
set_worktree '""'
lists "recorded worktree is empty" "$LIGHT_DIR" "$FULL_DIR"
set_worktree 5
lists "recorded worktree is a number" "$LIGHT_DIR" "$FULL_DIR"

TD="$w/outside/ABC-006-outside"
mkdir -p "$TD"
bash "$S" init "$TD" --task-id ABC-006-outside --isolation worktree --branch ABC-006-outside --worktree "$WT"
lists "task directory outside .tasks" "$LIGHT_DIR" "$FULL_DIR"

# A stub predicate next to a copy of the program.
TD="$PRJ/.tasks/ABC-006-unknown"
WT="$PRJ/.worktrees/ABC-006-unknown"
set_worktree "\"$WT\""
mkdir -p "$w/copy/bin"
cp "$L" "$w/copy/bin/harness-ladder"
cat >"$w/copy/bin/harness-direction" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$STUB_LOG"
[ -z "$STUB_OUT" ] || printf '%s\n' "$STUB_OUT"
exit "$STUB_RC"
EOF
chmod +x "$w/copy/bin/harness-direction"
export STUB_LOG="$w/stub.log" STUB_OUT STUB_RC

steps_copy() { # steps_copy <stage>
  run bash "$w/copy/bin/harness-ladder" steps --stage "$1" --profile light --task-dir "$TD" \
    --capabilities "$CAPS" --plugin-root "$P"
}

# stub_gives <stub stdout> <stub exit> <expected list>
stub_gives() {
  STUB_OUT="$1"
  STUB_RC="$2"
  steps_copy build
  t_assert_eq 0 "$RC" "stub [$1] exit $2: exit ($OUT)"
  t_assert_eq "$3" "$OUT" "stub [$1] exit $2: list"
}

stub_gives no 0 "$LIGHT_NONE"
stub_gives no 2 "$LIGHT_DIR"
stub_gives no 1 "$LIGHT_DIR"
stub_gives yes 0 "$LIGHT_DIR"
stub_gives nope 0 "$LIGHT_DIR"
stub_gives "" 0 "$LIGHT_DIR"

STUB_OUT=no
STUB_RC=0
: >"$STUB_LOG"
steps_copy build
t_assert_eq 0 "$RC" "one build call: exit ($OUT)"
t_assert_eq "applicable --tree $WT --task-dir $TD" "$(cat "$STUB_LOG")" "one build call asks once, with tree and task"
: >"$STUB_LOG"
steps_copy plan
t_assert_eq 0 "$RC" "plan stage: exit ($OUT)"
t_assert_eq "" "$(cat "$STUB_LOG")" "plan stage asks nothing"

rm "$w/copy/bin/harness-direction"
steps_copy build
t_assert_eq 0 "$RC" "no predicate script: exit ($OUT)"
t_assert_eq "$LIGHT_DIR" "$OUT" "no predicate script: list"

# ---- Case 7: an old python3 and no direction. The stub goes on PATH after kit_repo, which needs the real one.
realpy="$(command -v python3)"
oldpath="$PATH"
pylog="$w/python.log"
mkdir -p "$w/py"
: >"$pylog"
cat >"$w/py/python3" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$pylog'
if [ "\$*" = "-I -V" ]; then echo 'Python 3.10.12'; exit 0; fi
case "\$*" in *version_info*) exit 1 ;; esac
exec '$realpy' "\$@"
EOF
chmod +x "$w/py/python3"
export PATH="$w/py:$PATH"
t_assert_exit 1 python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'
run bash "$D" check --tree "$w"
t_assert_eq 2 "$RC" "old python3: the check refuses it ($OUT)"
t_assert_contains "$OUT" "3.11 or later is required" "old python3: refusal message"
: >"$pylog"
PRJ="$w/p1"
TD="$PRJ/.tasks/ABC-001-no-page"
WT="$PRJ/.worktrees/ABC-001-no-page"
lists "old python3, no page" "$LIGHT_NONE" "$FULL_NONE"
audit_of light
t_assert_eq 0 "$RC" "old python3, no page: audit exit ($OUT)"
t_assert_contains "$OUT" "AUDIT-NOT-APPLICABLE build.direction-check" "old python3, no page: audit"
t_assert_exit 0 test -s "$pylog"
t_assert_exit 1 grep -qF -- version_info "$pylog"
t_assert_exit 1 grep -qxF -- "-I -V" "$pylog"
export PATH="$oldpath"

# ---- Case 8: the step cannot be skipped
TD="$TD3"
refusal="REFUSED build.direction-check: never-skip step"
run bash "$L" skip-check build.direction-check --plugin-root "$P"
t_assert_eq 4 "$RC" "skip-check: exit"
t_assert_contains "$OUT" "$refusal" "skip-check: message"
printf '%s\n' '{"skip":["build.direction-check"]}' >"$TD/flow-config.json"
steps_of light
t_assert_eq 4 "$RC" "config skip list: exit"
t_assert_contains "$OUT" "$refusal" "config skip list: message"
rm "$TD/flow-config.json"
before="$(cat "$TD/state.json")"
run bash "$S" step "$TD" build.direction-check skipped --reason x --stage build
t_assert_eq 4 "$RC" "record as skipped: exit ($OUT)"
t_assert_eq "$before" "$(cat "$TD/state.json")" "record as skipped: state.json is unchanged"

t_summary
