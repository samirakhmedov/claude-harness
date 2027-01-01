#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-preflight. Every run uses a scratch project, a fake HOME, a fake
# PATH prefix, a fixture plugin root (small ladder, host and sbx packs) and a fixed clock. The tests never
# read a task directory of the real workspace and never touch the real home directory.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

PF="$root/plugins/harness/bin/harness-preflight"
STATE="$root/plugins/harness/bin/harness-state"
DOCTOR="$root/plugins/harness/bin/harness-doctor"
FX="$here/fixtures/preflight"
BASH_BIN="${BASH:-bash}"
NOW=1767607200

work="$(t_tmpdir)"
fakehome="$work/home"
fakebin="$work/fakebin"
mkdir -p "$fakehome" "$fakebin" "$work/mark"

mkfake() { # name body
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$fakebin/$1"
  chmod +x "$fakebin/$1"
}
# shellcheck disable=SC2016 # literal payload: the stub expands it when it runs
mkfake docker 'case "${1:-}" in --version) echo "Docker version 27.0.1, build fake" ;; info) exit 1 ;; *) exit 0 ;; esac'
mkfake claude 'echo "2.1.322 (Claude Code)"'
mkfake curl 'exit 0'
mkfake ssh 'exit 1'

# Fixture plugin root with a manifest version (copied, so the fixture directory stays untouched).
PR="$work/plugin-root"
cp -R "$FX/plugin-root" "$PR"
mkdir -p "$PR/.claude-plugin"
printf '{"name":"harness","version":"1.0.0"}\n' >"$PR/.claude-plugin/plugin.json"

HH="$work/harness-home"
EMPTY_HH="$work/empty-harness-home"
mkdir -p "$EMPTY_HH"

# pfx <env assignments...> -- <args...>: runs preflight with a clean harness environment.
pfenv() {
  env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_PROFILE -u HARNESS_PREFLIGHT -u HARNESS_PROJECT_ROOT \
    -u CLAUDE_PLUGIN_DATA -u HARNESS_FAKE_HOSTNAME -u HARNESS_FAKE_UNAME_S -u HARNESS_DRIVER_DIRS \
    HOME="$fakehome" PATH="$fakebin:$PATH" HARNESS_FAKE_NOW="$NOW" HARNESS_HOME="$HH" "$@"
}
# run <args...>: sets RC and OUT (stdout and stderr merged) for a preflight run in the work/mark directory.
RC=0
OUT=""
run() {
  RC=0
  OUT="$(cd "$work/mark" && pfenv "$BASH_BIN" "$PF" "$@" 2>&1)" || RC=$?
}
# runx <env assignments...> -- <args...>
runx() {
  local envs=()
  while [ "$1" != "--" ]; do
    envs[${#envs[@]}]="$1"
    shift
  done
  shift
  RC=0
  OUT="$(cd "$work/mark" && pfenv ${envs[@]+"${envs[@]}"} "$BASH_BIN" "$PF" "$@" 2>&1)" || RC=$?
}

# Valid capability file for the fake home (one measurement, reused by every test).
pfenv "$BASH_BIN" "$DOCTOR" write --data-dir "$HH" --plugin-root "$PR" >/dev/null 2>&1

# A scratch git project with one commit; tasks are copied in from the fixtures.
PROJ="$work/proj"
mkdir -p "$PROJ"
git -C "$PROJ" init -q
git -C "$PROJ" -c user.name=fixture -c user.email=fixture@example.invalid commit -q --allow-empty -m init
mkdir -p "$PROJ/.tasks"

addtask() { # fixture-id [target-id]: copies a fixture task tree into the scratch project
  local src="$1" dst="${2:-$1}"
  cp -R "$FX/tasks/$src" "$PROJ/.tasks/$dst"
}
mkwt() { mkdir -p "$PROJ/.worktrees/$1"; }
derive() { # src-id new-id jq-filter: copies a fixture and edits its state.json
  local src="$1" dst="$2" filter="$3" tmp
  addtask "$src" "$dst"
  tmp="$PROJ/.tasks/$dst/state.json.new"
  jq "$filter" "$PROJ/.tasks/$dst/state.json" >"$tmp"
  mv "$tmp" "$PROJ/.tasks/$dst/state.json"
}

# ---- decision D-1 form: no --task, checks 1-3 only
for st in build release any; do
  run --stage "$st" --plugin-root "$PR" --cwd "$PROJ"
  t_assert_eq 0 "$RC" "stage $st without --task passes with a valid capability file"
  t_assert_contains "$OUT" "TASK_ID=
" "stage $st prints an empty TASK_ID="
  runx HARNESS_HOME="$EMPTY_HH" -- --stage "$st" --plugin-root "$PR" --cwd "$PROJ"
  t_assert_eq 10 "$RC" "stage $st without --task and without a capability file exits 10"
  t_assert_contains "$OUT" "/harness:setup" "the exit 10 message names setup"
done

# ---- capability file: stale and other host
runx HARNESS_FAKE_NOW=$((NOW + 86401)) -- --stage build --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 10 "$RC" "stale capability file exits 10"
runx HARNESS_FAKE_HOSTNAME=another-host -- --stage build --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 10 "$RC" "capability file of another host exits 10"

# ---- invalid TASK_ID: data, never executed
rm -f "$work/mark/SHOULD-NOT-EXIST" "$PROJ/SHOULD-NOT-EXIST"
# shellcheck disable=SC2016 # literal payload: it must reach the preflight unexpanded
run --stage build --task 'x$(touch SHOULD-NOT-EXIST)' --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 11 "$RC" "command substitution payload is rejected"
t_assert_eq no "$([ -e "$work/mark/SHOULD-NOT-EXIST" ] || [ -e "$PROJ/SHOULD-NOT-EXIST" ] && echo yes || echo no)" "marker file not created (dollar payload)"
# shellcheck disable=SC2016 # literal payload: it must reach the preflight unexpanded
run --stage build --task 'x`touch SHOULD-NOT-EXIST`' --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 11 "$RC" "backtick payload is rejected"
t_assert_eq no "$([ -e "$work/mark/SHOULD-NOT-EXIST" ] || [ -e "$PROJ/SHOULD-NOT-EXIST" ] && echo yes || echo no)" "marker file not created (backtick payload)"
run --stage prepare --task 'abc' --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 11 "$RC" "short id rejected for prepare"
run --stage any --task '../ABC-001-fixture-task' --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 11 "$RC" "path traversal id rejected"

# ---- build: pass path, wrong state, ledger, cumulative audit
addtask ABC-001-fixture-task
mkwt ABC-001-fixture-task
run --stage build --task ABC-001-fixture-task --plugin-root "$PR" --cwd "$PROJ" --session-model claude-sonnet-5-5
t_assert_eq 0 "$RC" "build pass path"
t_assert_contains "$OUT" "HARNESS_ROOT=" "key HARNESS_ROOT"
t_assert_contains "$OUT" "TASK_ID=ABC-001-fixture-task" "key TASK_ID"
t_assert_contains "$OUT" "TASK_DIR=" "key TASK_DIR"
t_assert_contains "$OUT" "WORKTREE=" "key WORKTREE"
t_assert_contains "$OUT" "PROFILE=host" "key PROFILE"
t_assert_contains "$OUT" "ISOLATION=worktree" "key ISOLATION"
t_assert_contains "$OUT" "PLUGIN_VERSION=1.0.0" "key PLUGIN_VERSION"
t_assert_contains "$OUT" "LEDGER=OK audit" "ledger line"
t_assert_contains "$OUT" "--- PROFILE PACK ---" "pack marker"
t_assert_contains "$OUT" "HOST-PACK-MARKER" "host pack content"
t_assert_not_contains "$OUT" "WARN" "matching session model prints no warning"
runx HARNESS_PROFILE=sbx -- --stage build --task ABC-001-fixture-task --plugin-root "$PR" --cwd "$PROJ"
t_assert_contains "$OUT" "SBX-PACK-MARKER" "sbx pack selected by the profile"

run --stage build --task ABC-001-fixture-task --plugin-root "$PR" --cwd "$PROJ" --session-model claude-opus-5-5
t_assert_eq 0 "$RC" "a session model mismatch never fails"
t_assert_contains "$OUT" "WARN session model" "session model warning"

derive ABC-001-fixture-task ABC-007-wrong-state '.status = "planning"'
mkwt ABC-007-wrong-state
run --stage build --task ABC-007-wrong-state --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "wrong state for build exits 12"
t_assert_contains "$OUT" "state status" "exit 12 names the state item"

# A resumed build: status executing with execution in progress passes; planning, done and failed still fail.
derive ABC-001-fixture-task ABC-011-build-resume '.status = "executing" | .phases.execution = {"status": "in_progress"}'
mkwt ABC-011-build-resume
run --stage build --task ABC-011-build-resume --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "build resumes a task whose status is already executing"
t_assert_contains "$OUT" "LEDGER=OK audit" "resumed build reports a complete ledger"
# shellcheck disable=SC1010 # done is a data word, not the keyword
for bad in planning done failed; do
  derive ABC-001-fixture-task "ABC-012-build-$bad" ".status = \"$bad\""
  mkwt "ABC-012-build-$bad"
  run --stage build --task "ABC-012-build-$bad" --plugin-root "$PR" --cwd "$PROJ"
  t_assert_eq 12 "$RC" "build with status $bad exits 12"
  t_assert_contains "$OUT" "state status" "status $bad: exit 12 names the state item"
done
derive ABC-002-ledger-incomplete ABC-013-resume-ledger-gap '.status = "executing" | .phases.execution = {"status": "in_progress"}'
mkwt ABC-013-resume-ledger-gap
run --stage build --task ABC-013-resume-ledger-gap --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "a resumed build with an incomplete ledger exits 12"
t_assert_contains "$OUT" "AUDIT-MISSING plan.critique" "resumed build names the missing ledger step"

addtask ABC-002-ledger-incomplete
mkwt ABC-002-ledger-incomplete
run --stage build --task ABC-002-ledger-incomplete --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "incomplete previous-stage ledger exits 12"
t_assert_contains "$OUT" "AUDIT-MISSING plan.critique" "audit finding on stderr"

addtask ABC-003-full-missing-topic
mkwt ABC-003-full-missing-topic
run --stage build --task ABC-003-full-missing-topic --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "cumulative audit: a missing research step blocks build"
t_assert_contains "$OUT" "AUDIT-MISSING research.topic.stack" "cumulative finding names the research step"
# shellcheck disable=SC1010 # done is a data word, not the keyword
"$STATE" step "$PROJ/.tasks/ABC-003-full-missing-topic" research.topic.stack done --stage research --plugin-root "$PR" >/dev/null
run --stage build --task ABC-003-full-missing-topic --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "the same task with the record present passes"
t_assert_contains "$OUT" "LADDER_PROFILE=full" "full profile resolved from state"

addtask ABC-004-legacy-no-steps
mkwt ABC-004-legacy-no-steps
run --stage build --task ABC-004-legacy-no-steps --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "legacy task without steps passes"
t_assert_contains "$OUT" "AUDIT-NA" "legacy task reports AUDIT-NA"
addtask ABC-005-counters-no-steps
mkwt ABC-005-counters-no-steps
run --stage build --task ABC-005-counters-no-steps --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "counters without steps exits 12"
t_assert_contains "$OUT" "AUDIT-NO-LEDGER" "counters without steps names AUDIT-NO-LEDGER"

# ---- release: build.snapshots only under in-place isolation
addtask ABC-006-release-ready
mkwt ABC-006-release-ready
run --stage release --task ABC-006-release-ready --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "release under worktree isolation needs no snapshots record"
derive ABC-006-release-ready ABC-008-release-inplace '.isolation = "in-place" | .worktree = null | .branch = null'
run --stage release --task ABC-008-release-inplace --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "release under in-place isolation needs the snapshots record"
t_assert_contains "$OUT" "AUDIT-MISSING build.snapshots" "in-place finding names build.snapshots"
# shellcheck disable=SC1010 # done is a data word, not the keyword
"$STATE" step "$PROJ/.tasks/ABC-008-release-inplace" build.snapshots done --stage build --plugin-root "$PR" >/dev/null
run --stage release --task ABC-008-release-inplace --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "release passes once the snapshots record exists"

# ---- release: the verification verdict the real ladder requires
# The fixture ladder carries no such requirement, so a copy of it takes the release `requires` of the real one.
GR="$work/gate-root"
cp -R "$PR" "$GR"
requires="$(jq -c '.stages[] | select(.id=="release") | .requires' "$root/plugins/harness/ladder/ladder.json")"
jq --argjson r "$requires" '(.stages[] | select(.id=="release") | .requires) = $r' "$GR/ladder/ladder.json" >"$GR/ladder/ladder.json.new"
mv "$GR/ladder/ladder.json.new" "$GR/ladder/ladder.json"

derive ABC-006-release-ready ABC-014-verify-fail '.phases.verification = {"status": "fail"}'
mkwt ABC-014-verify-fail
run --stage release --task ABC-014-verify-fail --plugin-root "$GR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "release with a failed verification exits 12"
t_assert_contains "$OUT" "phase verification is 'fail'" "exit 12 names the failed verdict"

derive ABC-006-release-ready ABC-015-verify-running '.phases.verification = {"status": "in_progress"}'
mkwt ABC-015-verify-running
run --stage release --task ABC-015-verify-running --plugin-root "$GR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "release with a running verification exits 12"
t_assert_contains "$OUT" "phase verification is 'in_progress'" "exit 12 names the running verification"

derive ABC-006-release-ready ABC-016-verify-none 'del(.phases.verification)'
mkwt ABC-016-verify-none
run --stage release --task ABC-016-verify-none --plugin-root "$GR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "release without a verification status exits 12"
t_assert_contains "$OUT" "phase verification is None" "exit 12 names the missing verdict"

derive ABC-006-release-ready ABC-017-verify-pass '.phases.verification = {"status": "pass"}'
mkwt ABC-017-verify-pass
run --stage release --task ABC-017-verify-pass --plugin-root "$GR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "release with verification pass exits 0"

derive ABC-006-release-ready ABC-018-verify-deferred '.phases.verification = {"status": "pass_with_deferred"}'
mkwt ABC-018-verify-deferred
run --stage release --task ABC-018-verify-deferred --plugin-root "$GR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "release with verification pass_with_deferred exits 0"

# Without the requirement in the data the failed task passes, so the refusal comes from the data.
cp -R "$GR" "$work/old-root"
jq 'del((.stages[] | select(.id=="release")).requires.state.phases.verification)' "$GR/ladder/ladder.json" >"$work/old-root/ladder/ladder.json"
run --stage release --task ABC-014-verify-fail --plugin-root "$work/old-root" --cwd "$PROJ"
t_assert_eq 0 "$RC" "the old ladder data lets a failed verification through"

# ---- isolation: missing worktree, drift
derive ABC-001-fixture-task ABC-009-no-worktree '.worktree = ".worktrees/ABC-009-no-worktree"'
run --stage build --task ABC-009-no-worktree --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 13 "$RC" "missing recorded worktree exits 13"
derive ABC-001-fixture-task ABC-010-drift '.plugin_version = "0.9.0"'
mkwt ABC-010-drift
run --stage build --task ABC-010-drift --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "version drift never fails"
t_assert_contains "$OUT" "plugin version drift" "drift warning"

# ---- project root refused
run --stage build --plugin-root "$PR" --cwd "$fakehome"
t_assert_eq 14 "$RC" "HOME as cwd exits 14"

# ---- stage any
run --stage any --task ABC-001-fixture-task --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "stage any with an existing task"
run --stage any --task ABC-099-not-there --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "stage any with an unknown task exits 12"

# ---- stage prepare: no creation without --ensure-isolation, worktree once, idempotent
run --stage prepare --task ABC-100-new-task --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "prepare with --task but without --ensure-isolation passes"
t_assert_eq no "$([ -e "$PROJ/.tasks/ABC-100-new-task" ] || [ -e "$PROJ/.worktrees/ABC-100-new-task" ] && echo yes || echo no)" "nothing created without --ensure-isolation"
run --stage prepare --task ABC-100-new-task --ensure-isolation --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "prepare with --ensure-isolation"
t_assert_contains "$OUT" "ISOLATION=worktree" "worktree isolation in a git repository with a commit"
t_assert_eq yes "$([ -d "$PROJ/.worktrees/ABC-100-new-task" ] && echo yes || echo no)" "worktree directory created"
t_assert_eq 0 "$(git -C "$PROJ" show-ref --verify -q refs/heads/ABC-100-new-task && echo 0 || echo 1)" "branch created"
t_assert_eq worktree "$("$STATE" get "$PROJ/.tasks/ABC-100-new-task" isolation)" "isolation recorded"
# shellcheck disable=SC1010 # done is a data word, not the keyword
t_assert_eq done "$("$STATE" get "$PROJ/.tasks/ABC-100-new-task" steps.prepare.preflight | jq -r .status)" "prepare.preflight recorded"
# shellcheck disable=SC1010 # done is a data word, not the keyword
t_assert_eq done "$("$STATE" get "$PROJ/.tasks/ABC-100-new-task" steps.prepare.isolation | jq -r .status)" "prepare.isolation recorded"
count1="$(git -C "$PROJ" worktree list | wc -l | tr -d ' ')"
run --stage prepare --task ABC-100-new-task --ensure-isolation --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "second ensure run is idempotent"
t_assert_eq "$count1" "$(git -C "$PROJ" worktree list | wc -l | tr -d ' ')" "no second worktree"
# a refused worktree names the error of git, not its progress line
BLK="$work/blocked"
mkdir -p "$BLK/.tasks"
git -C "$BLK" init -q
git -C "$BLK" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m initial
printf 'a file, so git cannot create the directory\n' >"$BLK/.git/worktrees"
run --stage prepare --task ABC-103-blocked --ensure-isolation --plugin-root "$PR" --cwd "$BLK"
t_assert_eq 13 "$RC" "a refused git worktree add exits 13: $OUT"
t_assert_contains "$OUT" "git worktree add failed: fatal: could not create" "the error line of git is shown"
t_assert_not_contains "$OUT" "Preparing worktree" "the progress line is not shown as the cause"
printf '# fixture task\n' >"$PROJ/.tasks/ABC-100-new-task/task.md"
run --stage research --task ABC-100-new-task --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "research preflight passes after prepare"
t_assert_contains "$OUT" "LEDGER=OK audit prepare" "audit covers prepare"

run --stage prepare --task ABC-101-inplace-task --ensure-isolation --in-place --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "prepare --in-place"
t_assert_contains "$OUT" "ISOLATION=in-place" "in-place honoured"
t_assert_contains "$OUT" "NOTE" "in-place prints the snapshot note"
t_assert_eq no "$([ -e "$PROJ/.worktrees/ABC-101-inplace-task" ] && echo yes || echo no)" "no worktree for in-place"

# non-git directory: in-place plus the snapshot note
NG="$work/nongit"
mkdir -p "$NG"
run --stage prepare --task ABC-102-plain-dir --ensure-isolation --plugin-root "$PR" --cwd "$NG"
t_assert_eq 0 "$RC" "prepare in a non-git directory"
t_assert_contains "$OUT" "ISOLATION=in-place" "non-git directory yields in-place"
t_assert_contains "$OUT" "snapshots" "non-git note mentions snapshots"
t_assert_eq in-place "$("$STATE" get "$NG/.tasks/ABC-102-plain-dir" isolation)" "in-place recorded for a non-git directory"

# ---- bypass
runx HARNESS_HOME="$EMPTY_HH" HARNESS_PREFLIGHT=off -- --stage build --task ABC-001-fixture-task --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "bypass exits 0 even without a capability file"
t_assert_contains "$OUT" "PREFLIGHT BYPASSED" "bypass prints a loud line"
t_assert_contains "$(cat "$PROJ/.tasks/ABC-001-fixture-task/execution/decisions.md")" "## D-1 - Preflight bypassed" "bypass decision entry"
runx HARNESS_HOME="$EMPTY_HH" HARNESS_PREFLIGHT=off -- --stage build --task ABC-001-fixture-task --plugin-root "$PR" --cwd "$PROJ"
t_assert_contains "$(cat "$PROJ/.tasks/ABC-001-fixture-task/execution/decisions.md")" "## D-2 - Preflight bypassed" "second bypass entry is numbered"
# shellcheck disable=SC2016 # literal payload: it must reach the preflight unexpanded
runx HARNESS_HOME="$EMPTY_HH" HARNESS_PREFLIGHT=off -- --stage build --task 'x$(touch SHOULD-NOT-EXIST)' --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 11 "$RC" "bypass still rejects a malformed task id"

# ---- hook mode
hook() { # payload-file [env assignments before --]: runs --hook with stdin from a file
  local f="$1"
  shift
  RC=0
  OUT="$(cd "$work/mark" && pfenv "$@" "$BASH_BIN" "$PF" --hook --plugin-root "$PR" --cwd "$PROJ" <"$f" 2>&1)" || RC=$?
}
payload() { # command-name args: writes a payload file from the setup fixture and prints its path
  local f
  f="$(mktemp "$work/payload.XXXXXX")"
  jq --arg n "$1" --arg a "$2" '.command_name = $n | .command_args = $a | .prompt = ("/" + $n + " " + $a)' "$FX/hook-payload-setup.json" >"$f"
  printf '%s\n' "$f"
}
hook "$FX/hook-payload-userpromptexpansion.json"
t_assert_eq 0 "$RC" "hook: build payload for a ready task passes"
t_assert_eq "" "$OUT" "hook: a pass prints nothing"
hook "$FX/hook-payload-userpromptexpansion.json" HARNESS_HOME="$EMPTY_HH"
t_assert_eq 2 "$RC" "hook: build payload without a capability file exits 2"
hook "$(payload harness:build ABC-002-ledger-incomplete)"
t_assert_eq 2 "$RC" "hook: build payload with an incomplete ledger exits 2"
t_assert_contains "$OUT" "AUDIT-MISSING" "hook: the cause is on stderr"
hook "$(payload harness:build '')"
t_assert_eq 2 "$RC" "hook: build without a task id exits 2"
hook "$(payload harness:release 'not-an-id')"
t_assert_eq 2 "$RC" "hook: release with a malformed id exits 2"
hook "$(payload harness:release ABC-006-release-ready)"
t_assert_eq 0 "$RC" "hook: release payload for a ready task passes"
hook "$(payload harness:task 'add a login page')"
t_assert_eq 0 "$RC" "hook: task with free text and a capability file passes"
hook "$(payload harness:task 'add a login page')" HARNESS_HOME="$EMPTY_HH"
t_assert_eq 2 "$RC" "hook: task without a capability file exits 2"
# shellcheck disable=SC2016 # literal payload: the dollar sign is part of the malformed value
hook "$(payload harness:task '--task bad$id')"
t_assert_eq 2 "$RC" "hook: task with a malformed --task value exits 2"
hook "$FX/hook-payload-setup.json" HARNESS_HOME="$EMPTY_HH"
t_assert_eq 0 "$RC" "hook: setup payload passes with an absent capability file"
doctor_payload="$(payload harness:doctor '')"
hook "$doctor_payload" HARNESS_HOME="$EMPTY_HH"
t_assert_eq 0 "$RC" "hook: doctor payload passes with an absent capability file"
hook "$(payload harness:run-card ABC-001-fixture-task)" HARNESS_HOME="$EMPTY_HH"
t_assert_eq 0 "$RC" "hook: run-card is gated elsewhere"
hook "$(payload other:thing '')" HARNESS_HOME="$EMPTY_HH"
t_assert_eq 0 "$RC" "hook: a command outside the harness namespace passes"
hook "$FX/hook-payload-malformed.txt"
t_assert_eq 2 "$RC" "hook: malformed payload exits 2"
hook /dev/null
t_assert_eq 2 "$RC" "hook: empty stdin exits 2"
printf '{}\n' >"$work/empty-object.json"
hook "$work/empty-object.json"
t_assert_eq 2 "$RC" "hook: a payload without a command exits 2"
jq --arg c "$PROJ" '.cwd = $c' "$FX/hook-payload-userpromptexpansion.json" >"$work/with-cwd.json"
RC=0
(cd "$work/mark" && pfenv "$BASH_BIN" "$PF" --hook --plugin-root "$PR" <"$work/with-cwd.json" >/dev/null 2>&1) || RC=$?
t_assert_eq 0 "$RC" "hook: the payload cwd selects the project"

# ---- project stages: decompose, sweep and launch are accepted and checked against the ladder
mkproj() { # id jq-filter [files...]: a project-profile task derived from the build fixture, with the given files
  local id="$1" filter="$2" f
  shift 2
  derive ABC-001-fixture-task "$id" ".status = \"planning\" | .profile = \"project\" | $filter"
  mkwt "$id"
  for f in "$@"; do
    mkdir -p "$(dirname "$PROJ/.tasks/$id/$f")"
    printf 'fixture\n' >"$PROJ/.tasks/$id/$f"
  done
}
DONE='{"status": "done"}'
LINT="{\"decompose.lint\": $DONE}"
READY="{\"decompose.lint\": $DONE, \"sweep.readiness\": $DONE}"

mkproj ABC-120-decompose-ok ".phases = {\"flow_spec\": $DONE} | .steps = {}" features.json
run --stage decompose --task ABC-120-decompose-ok --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "stage decompose passes once the spec phase is done"
t_assert_not_contains "$OUT" "unknown stage" "decompose is a known stage"
mkproj ABC-121-decompose-no-spec '.phases = {} | .steps = {}' features.json
run --stage decompose --task ABC-121-decompose-no-spec --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "stage decompose without the spec phase exits 12"
t_assert_contains "$OUT" "phase flow_spec" "decompose names the missing phase"

mkproj ABC-122-sweep-ok ".phases = {\"flow_decompose\": $DONE} | .steps = $LINT" plan/decomposition.json
run --stage sweep --task ABC-122-sweep-ok --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "stage sweep passes once the decompose phase and its ledger are done"
t_assert_not_contains "$OUT" "unknown stage" "sweep is a known stage"
mkproj ABC-123-sweep-no-phase '.phases = {} | .steps = {}' plan/decomposition.json
run --stage sweep --task ABC-123-sweep-no-phase --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "stage sweep without the decompose phase exits 12"
t_assert_contains "$OUT" "phase flow_decompose" "sweep names the missing phase"
mkproj ABC-124-sweep-no-ledger ".phases = {\"flow_decompose\": $DONE} | .steps = {}" plan/decomposition.json
run --stage sweep --task ABC-124-sweep-no-ledger --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "stage sweep with an incomplete decompose ledger exits 12"
t_assert_contains "$OUT" "AUDIT-MISSING decompose.lint" "sweep names the missing ledger step"

mkproj ABC-125-launch-ok ".phases = {\"flow_sweep\": $DONE} | .steps = $READY" plan/access.md
run --stage launch --task ABC-125-launch-ok --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "stage launch passes once the sweep phase and the ledger are done"
t_assert_not_contains "$OUT" "unknown stage" "launch is a known stage"
mkproj ABC-126-launch-no-phase ".phases = {} | .steps = $READY" plan/access.md
run --stage launch --task ABC-126-launch-no-phase --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 12 "$RC" "stage launch without the sweep phase exits 12"
t_assert_contains "$OUT" "phase flow_sweep" "launch names the missing phase"

run --stage bogus --task ABC-120-decompose-ok --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 2 "$RC" "an unknown stage exits 2"
t_assert_contains "$OUT" "unknown stage" "the unknown stage message is printed"

# ---- placeholder directory (as harness-state alloc creates it) is tolerated everywhere
mkdir "$PROJ/.tasks/ABC-102-placeholder"
CHK="$(cd "$work/mark" && pfenv "$STATE" check --tasks-dir "$PROJ/.tasks" 2>&1 || true)"
t_assert_not_contains "$CHK" "ABC-102-placeholder" "state check skips a directory without state.json"
STAT="$(cd "$work/mark" && pfenv "$BASH_BIN" "$root/plugins/harness/bin/harness-status" --tasks-dir "$PROJ/.tasks" 2>&1 || true)"
t_assert_not_contains "$STAT" "ABC-102-placeholder" "status does not list a directory without state.json"
t_assert_eq no "$([ -e "$PROJ/.tasks/ABC-102-placeholder/state.json" ] && echo yes || echo no)" "the placeholder holds no state.json yet"
run --stage prepare --task ABC-102-placeholder --ensure-isolation --plugin-root "$PR" --cwd "$PROJ"
t_assert_eq 0 "$RC" "prepare --ensure-isolation fills an empty task directory"
t_assert_eq yes "$([ -f "$PROJ/.tasks/ABC-102-placeholder/state.json" ] && echo yes || echo no)" "state.json created in the placeholder"

t_summary
