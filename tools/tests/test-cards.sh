#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-merge, plugins/harness/lib/run-cards.sh (the card loop of
# harness-run --cards) and plugins/harness/commands/run-card.md. Every merge happens inside scratch git
# repositories created here; `claude`, `sleep`, the desktop notifiers and the plugin's preflight are stubs
# from fixtures/cards, so no test makes a model call, waits for real time, shows a notification or touches
# a real repository. A fake HOME keeps git and the harness away from the real home directory.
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

FX="$here/fixtures/cards"
PLUG="$root/plugins/harness"
PBIN="$PLUG/bin"
MERGE="$PBIN/harness-merge"
RUNCARDS="$PLUG/lib/run-cards.sh"
RUNCARD_MD="$PLUG/commands/run-card.md"
work="$(t_tmpdir)"

unset HARNESS_MAX_USD_PER_RUN HARNESS_PROJECT_ROOT HARNESS_RUN_CLOCK_FILE HARNESS_FAKE_NOW HARNESS_SMOKE_CMD HARNESS_PUSH || true
unset HARNESS_CARDS_LANE HARNESS_NIGHT_PID NIGHT_RUN HARNESS_MERGE_INNER HARNESS_PRE_VERIFY_CMD HARNESS_MAIN_BRANCH HARNESS_BOARD_DIR || true
unset HARNESS_CARDS_RUN_DIR HARNESS_CARDS_CLAIMS HARNESS_CARDS_UNTIL_EPOCH || true
unset HARNESS_RUN_PERMISSION_MODE CLAUDE_CODE_SUBPROCESS_ENV_SCRUB STUB_VERSION HARNESS_RUN_RESUME_MAX || true
# a card session inherits the merge wait that the loop computed, and the wait cases would read it as an owner value
unset HARNESS_MERGE_LOCK_TIMEOUT HARNESS_SMOKE_TIMEOUT_S || true
export HOME="$work/home"
export HARNESS_HOME="$work/hh"
mkdir -p "$HOME" "$HARNESS_HOME"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid
export HARNESS_LOCK_WARN=0 HARNESS_LOCK_POLL=0.1

C1=ABC-001-first
C2=ABC-002-second
C3=ABC-003-third
C4=ABC-004-fourth

# ---------------------------------------------------------------- scratch repositories

P=""
# mkrepo <name> [remote]: a scratch project with one commit on main
mkrepo() {
  P="$work/$1"
  mkdir -p "$P"
  git -C "$P" init -q
  # every later git -C "$P" must stay in the scratch project, never reach a repository around it
  [ "$(git -C "$P" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$P" && pwd -P)" ] || { echo "mkrepo: $P is not the scratch repository" >&2; exit 1; }
  git -C "$P" symbolic-ref HEAD refs/heads/main
  printf 'base\n' >"$P/shared.txt"
  git -C "$P" add shared.txt
  git -C "$P" commit -q -m "initial"
  printf '.tasks/\n.worktrees/\n.night/\nboard/\n.harness/\n' >>"$P/.git/info/exclude"
  if [ "${2:-}" = remote ]; then
    git init -q --bare "$work/$1-remote.git"
    git -C "$P" remote add origin "$work/$1-remote.git"
    git -C "$P" push -q origin main
  fi
}

# mktask <id>: task directory, branch and worktree of project $P
mktask() {
  mkdir -p "$P/.tasks/$1"
  git -C "$P" worktree add -q -b "$1" "$P/.worktrees/$1"
  "$PBIN/harness-state" init "$P/.tasks/$1" --task-id "$1" --isolation worktree --branch "$1" --worktree "$P/.worktrees/$1" >/dev/null
}
# commit_in <dir> <file> <text> <message>
commit_in() {
  printf '%s\n' "$3" >"$1/$2"
  git -C "$1" add "$2"
  git -C "$1" commit -q -m "$4"
}
head_of() { git -C "$P" rev-parse "$1"; }
sget() { "$PBIN/harness-state" get "$P/.tasks/$1" "$2" 2>/dev/null || true; }

MRC=0
MOUT=""
# domerge <id> [args]: harness-merge on a task of $P
domerge() {
  local id="$1"
  shift
  MRC=0
  MOUT="$(env -u NIGHT_RUN -u HARNESS_NIGHT_PID "$MERGE" "$P/.tasks/$id" "$@" 2>&1)" || MRC=$?
}

# ---------------------------------------------------------------- harness-merge

t_assert_exit 2 "$MERGE"
t_assert_exit 2 "$MERGE" "$work/does-not-exist"
t_assert_exit 2 "$MERGE" --unlock
mkrepo m0
mkdir -p "$P/not-a-task"
t_assert_exit 2 "$MERGE" "$P/not-a-task"

# merged: exit 0, a merge commit with two parents, merge.from and merge.to recorded, nothing pushed
mkrepo m1 remote
mktask "$C1"
commit_in "$P/.worktrees/$C1" feature.txt one "$C1: work"
before="$(head_of main)"
remote_before="$(git -C "$work/m1-remote.git" rev-parse main)"
domerge "$C1"
t_assert_eq 0 "$MRC" "merge exit: $MOUT"
t_assert_contains "$MOUT" "direction-check: not applicable (no approved page)" "no direction prints the not-applicable line"
after="$(head_of main)"
t_assert_eq "$before" "$(sget "$C1" merge.from)" "merge.from is the old main"
t_assert_eq "$after" "$(sget "$C1" merge.to)" "merge.to is the new main"
t_assert_eq "$before" "$(git -C "$P" rev-parse "$after^1")" "first parent of the merge commit is the old main"
t_assert_eq "$(head_of "$C1")" "$(git -C "$P" rev-parse "$after^2")" "second parent of the merge commit is the task branch"
t_assert_eq main "$(sget "$C1" merge.main)"
t_assert_eq "$remote_before" "$(git -C "$work/m1-remote.git" rev-parse main)" "no push without --push"
t_assert_eq yes "$([ -f "$P/feature.txt" ] && echo yes || echo no)" "the feature file is on main"

# the same task again has nothing left to merge
domerge "$C1"
t_assert_eq 2 "$MRC" "nothing to merge is a precondition failure"

# --push pushes main and nothing else; --push-only pushes too
mktask "$C2"
commit_in "$P/.worktrees/$C2" two.txt two "$C2: work"
domerge "$C2" --push
t_assert_eq 0 "$MRC" "merge with --push: $MOUT"
t_assert_eq "$(head_of main)" "$(git -C "$work/m1-remote.git" rev-parse main)" "--push pushed main"
mktask "$C3"
commit_in "$P/.worktrees/$C3" three.txt three "$C3: work"
domerge "$C3"
t_assert_eq 0 "$MRC"
t_assert_eq 0 "$(env -u NIGHT_RUN "$MERGE" --push-only --root "$P" >/dev/null 2>&1 && echo 0 || echo 1)" "push-only exits 0"
t_assert_eq "$(head_of main)" "$(git -C "$work/m1-remote.git" rev-parse main)" "--push-only pushed main"

# rebase conflict: exit 3, main untouched, the rebase is aborted and the branch intact
mkrepo m2
mktask "$C1"
commit_in "$P/.worktrees/$C1" shared.txt branch "$C1: work"
commit_in "$P" shared.txt mainside "main moves"
before="$(head_of main)"
branch_before="$(head_of "$C1")"
domerge "$C1"
t_assert_eq 3 "$MRC" "rebase conflict exit: $MOUT"
t_assert_eq "$before" "$(head_of main)" "main untouched after a conflict"
t_assert_eq "$branch_before" "$(head_of "$C1")" "task branch untouched after a conflict"
t_assert_eq "$C1" "$(git -C "$P/.worktrees/$C1" symbolic-ref --short HEAD)" "worktree still on its branch"
t_assert_eq no "$([ -d "$(git -C "$P/.worktrees/$C1" rev-parse --absolute-git-dir)/rebase-merge" ] && echo yes || echo no)" "rebase aborted"

# gates red after the rebase: exit 1, nothing merged
mkrepo m3
mktask "$C1"
commit_in "$P/.worktrees/$C1" f.txt f "$C1: work"
before="$(head_of main)"
domerge "$C1" --pre-verify 'exit 7'
t_assert_eq 1 "$MRC" "pre-verify red exit"
t_assert_eq "$before" "$(head_of main)" "main untouched when the gates are red"
# and green gates through the same option
domerge "$C1" --pre-verify 'test -f f.txt'
t_assert_eq 0 "$MRC" "pre-verify green exit: $MOUT"

# main moved while the gates ran: exit 4, nothing merged
mkrepo m4
mktask "$C1"
commit_in "$P/.worktrees/$C1" f.txt f "$C1: work"
domerge "$C1" --pre-verify "git -C '$P' commit -q --allow-empty -m moved"
t_assert_eq 4 "$MRC" "main moved exit: $MOUT"
t_assert_eq no "$([ -f "$P/f.txt" ] && echo yes || echo no)" "nothing merged when main moved"

# the main checkout must be on main and clean
mkrepo m5
mktask "$C1"
commit_in "$P/.worktrees/$C1" f.txt f "$C1: work"
printf 'dirty\n' >>"$P/shared.txt"
domerge "$C1"
t_assert_eq 4 "$MRC" "dirty main checkout exit"
git -C "$P" checkout -q -- shared.txt

# lock timeout: another holder of the merge lock, exit 11
mkrepo m6
mktask "$C1"
commit_in "$P/.worktrees/$C1" f.txt f "$C1: work"
(cd "$P" && "$PBIN/harness-lock" merge --scope repo --timeout 5 -- /bin/sleep 6 >/dev/null 2>&1) &
holder=$!
n=0
while [ ! -d "$P/.git/harness/locks/merge.lock" ] && [ "$n" -lt 50 ]; do
  /bin/sleep 0.1
  n=$((n + 1))
done
domerge "$C1" --lock-timeout 1
t_assert_eq 11 "$MRC" "lock timeout exit: $MOUT"
wait "$holder" || true
domerge "$C1"
t_assert_eq 0 "$MRC" "merge after the lock was released: $MOUT"

# NIGHT_RUN=1 keeps the lock for the runner; --unlock needs the same pid
mkrepo m7
mktask "$C1"
commit_in "$P/.worktrees/$C1" f.txt f "$C1: work"
/bin/sleep 20 &
npid=$!
rc=0
env NIGHT_RUN=1 HARNESS_NIGHT_PID="$npid" "$MERGE" "$P/.tasks/$C1" >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "night merge exit"
t_assert_eq yes "$([ -d "$P/.git/harness/locks/merge.lock" ] && echo yes || echo no)" "the lock is kept after a night merge"
t_assert_eq "$npid" "$(cat "$P/.git/harness/locks/merge.lock/pid")" "the lock is handed to the runner pid"
env HARNESS_NIGHT_PID=999999 "$MERGE" --unlock --root "$P" >/dev/null 2>&1
t_assert_eq yes "$([ -d "$P/.git/harness/locks/merge.lock" ] && echo yes || echo no)" "unlock by another pid is a no-op"
env HARNESS_NIGHT_PID="$npid" "$MERGE" --unlock --root "$P" >/dev/null 2>&1
t_assert_eq no "$([ -d "$P/.git/harness/locks/merge.lock" ] && echo yes || echo no)" "unlock by the runner pid releases the lock"
kill "$npid" 2>/dev/null || true
wait "$npid" 2>/dev/null || true

# ---------------------------------------------------------------- the card loop

# The fixture plugin root links the real docs/ and packs/, so the loop's launch check reads the shipped template;
# violations are only ever planted in copies made from the real tree, never through the links.
PLUGROOT_FX="$FX/plugin"
RC=0
OUT=""
XENV=()
# newproj <name> [remote]: scratch project with an initialised board and the stub directories
newproj() {
  mkrepo "$1" "${2:-}"
  mkdir -p "$P/scen" "$P/pf"
  HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" init >/dev/null
  XENV=()
}
addcard() { # id [scenario words]
  HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" add shell "$1" "Card $1" >/dev/null
  if [ $# -ge 2 ]; then printf '%s\n' "$2" >"$P/scen/$1"; fi
}
# loop <args>: runs the card loop in project $P
loop() {
  RC=0
  OUT="$(cd "$P" && env HARNESS_PROJECT_ROOT="$P" PATH="$FX/bin:$PATH" STUB_ROOT="$P" STUB_LOG="$P/stub.log" STUB_SCEN="$P/scen" \
    STUB_PBIN="$PBIN" STUB_PF_LOG="$P/pf.log" STUB_PF_DIR="$P/pf" STUB_NOTIFY_LOG="$P/notify.log" TZ=UTC \
    HARNESS_RUN_POLL_S=1 HARNESS_RUN_KILL_GRACE_S=2 HARNESS_RUN_RESULT_GRACE_S=1 \
    ${XENV[@]+"${XENV[@]}"} bash "$RUNCARDS" --cards --plugin-root "$PLUGROOT_FX" "$@" 2>&1)" || RC=$?
}
launches() { if [ -f "$P/stub.log" ]; then grep -c '^launch ' "$P/stub.log" || true; else echo 0; fi; }
launched() { # id
  if [ -f "$P/stub.log" ] && grep -q "^launch $1 " "$P/stub.log"; then echo yes; else echo no; fi
}
report() { cat "$P"/.night/*/report.md 2>/dev/null || true; }
cstatus() { HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" show "$1" | awk -F': *' '/^status:/ { print $2; exit }'; }
# shellcheck disable=SC2012 # the run directory names are plain dates, no odd characters
rundir() { ls -d "$P"/.night/*/ | head -n 1; }

# fail closed: no cap, no launch, nothing created
newproj l0
addcard "$C1"
loop
t_assert_eq 2 "$RC" "start without a cap is refused: $OUT"
t_assert_contains "$OUT" "spending cap"
t_assert_eq no "$([ -d "$P/.night" ] && echo yes || echo no)" "nothing is created by a refused start"
t_assert_eq 0 "$(launches)"
loop --max-usd 0
t_assert_eq 2 "$RC" "a zero cap is refused"
loop --lanes 9 --max-usd 1
t_assert_eq 2 "$RC" "too many lanes are refused"
loop --until 25:00 --max-usd 1
t_assert_eq 2 "$RC" "a bad window is refused"
XENV=(HARNESS_MAX_USD_PER_RUN=5)
loop
t_assert_eq 0 "$RC" "the environment cap is accepted: $OUT"
t_assert_eq 1 "$(launches)" "one card ran with the environment cap"

# two ready cards in order, tag, report, no push, lock released
newproj l1 remote
addcard "$C1"
addcard "$C2"
remote_before="$(git -C "$work/l1-remote.git" rev-parse main)"
loop --max-usd 5
t_assert_eq 0 "$RC" "two cards exit: $OUT"
t_assert_eq "launch $C1 night=1 pid=$(sed -n 's/^launch .* pid=//p' "$P/stub.log" | head -n 1)" "$(sed -n 1p "$P/stub.log")"
t_assert_eq "$C1" "$(sed -n 1p "$P"/.night/*/done.txt)" "first card done first"
t_assert_eq "$C2" "$(sed -n 2p "$P"/.night/*/done.txt)" "second card done second"
t_assert_eq "$C1 $C2" "$(sed -n 's/^launch \([^ ]*\) .*/\1/p' "$P/stub.log" | tr '\n' ' ' | sed 's/ $//')" "launch order"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "board card 1 is done"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C2")" "board card 2 is done"
t_assert_contains "$(report)" "no ready cards"
t_assert_contains "$(report)" "SMOKE $C1: skipped"
t_assert_contains "$(report)" "TAG night-start-"
t_assert_eq yes "$(git -C "$P" rev-parse --verify -q "refs/tags/night-start-$(TZ=UTC date +%Y%m%d)" >/dev/null && echo yes || echo no)" "rollback tag exists"
t_assert_eq 2 "$(git -C "$P" log --merges --format=%s | grep -c "^Merge branch")" "two merge commits on main"
t_assert_eq "$remote_before" "$(git -C "$work/l1-remote.git" rev-parse main)" "the loop never pushes by default"
t_assert_eq no "$([ -d "$P/.git/harness/locks/merge.lock" ] && echo yes || echo no)" "merge lock released at the end"
t_assert_eq no "$([ -d "$P/.git/harness/locks/lane-1.lock" ] && echo yes || echo no)" "lane lock released at the end"
t_assert_eq yes "$([ -s "$(rundir)spent.tsv" ] && echo yes || echo no)" "costs are recorded"

# HARNESS_PUSH=1 pushes main after a green smoke run, never before
newproj l1p remote
addcard "$C1"
XENV=(HARNESS_PUSH=1 "HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "push run exit: $OUT"
t_assert_eq "$(head_of main)" "$(git -C "$work/l1p-remote.git" rev-parse main)" "main pushed after the green smoke run"
t_assert_contains "$(report)" "PUSH $C1"
newproj l1q remote
addcard "$C1"
XENV=(HARNESS_PUSH=1 "HARNESS_SMOKE_CMD=exit 3")
remote_before="$(git -C "$work/l1q-remote.git" rev-parse main)"
loop --max-usd 5
t_assert_eq 1 "$RC" "red smoke with push enabled exit"
t_assert_eq "$remote_before" "$(git -C "$work/l1q-remote.git" rev-parse main)" "nothing pushed after a red smoke run"

# red smoke: exactly that merge is reverted, the earlier merge stays, the run stops
newproj l2
addcard "$C1"
addcard "$C2" "merge bad"
addcard "$C3"
XENV=("HARNESS_SMOKE_CMD=test ! -e bad.txt")
loop --max-usd 5
t_assert_eq 1 "$RC" "red smoke exit: $OUT"
t_assert_eq yes "$([ -f "$P/card-$C1.txt" ] && echo yes || echo no)" "the first merge stays"
t_assert_eq no "$([ -e "$P/bad.txt" ] && echo yes || echo no)" "the red merge is reverted (bad.txt gone)"
t_assert_eq no "$([ -f "$P/card-$C2.txt" ] && echo yes || echo no)" "the reverted card's file is gone too"
t_assert_eq "no" "$(launched "$C3")" "no further card after a red smoke run"
t_assert_contains "$(git -C "$P" log -1 --format=%s)" "Revert"
t_assert_eq "$(sget "$C2" merge.to)" "$(git -C "$P" log -1 --format=%b | sed -n 's/^This reverts commit \([0-9a-f]*\), reversing.*/\1/p;s/^This reverts commit \([0-9a-f]*\)\.$/\1/p' | head -n 1)" "the revert names exactly the recorded merge"
# shellcheck disable=SC1083 # the braces are git revision syntax, not a shell group
t_assert_eq "$(git -C "$P" rev-parse "$(sget "$C2" merge.from)^{tree}" | cut -c1-6)" "$(git -C "$P" rev-parse HEAD^{tree} | cut -c1-6)" "the tree after the revert equals the tree before the red merge"
t_assert_contains "$(report)" "SMOKE $C2: RED"
t_assert_contains "$(report)" "REVERT $C2: done"
t_assert_eq blocked "$(cstatus "$C2")" "the red card is blocked"
t_assert_contains "$(cat "$P/board/cards/$C2.md" 2>/dev/null || true)" "night run: smoke red, the merge was reverted" "red smoke: the board note of a reverted merge"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")"
t_assert_eq yes "$([ -s "$(rundir)smoke-$C2.log" ] || [ -f "$(rundir)smoke-$C2.log" ] && echo yes || echo no)" "smoke log kept"
t_assert_eq no "$([ -d "$P/.git/harness/locks/merge.lock" ] && echo yes || echo no)" "merge lock released after the revert"

# worktree removal after a green smoke run
wtdir() { if [ -d "$P/.worktrees/$1" ]; then echo yes; else echo no; fi; }
wtlisted() { local l; l="$(git -C "$P" worktree list)"; case "$l" in *".worktrees/$1"*) echo yes ;; *) echo no ;; esac; }
hasbranch() { if [ -n "$(git -C "$P" branch --list "$1")" ]; then echo yes; else echo no; fi; }
isfile() { if [ -f "$1" ]; then echo yes; else echo no; fi; }

# green smoke run: the worktree is removed, the branch and the state stay
newproj wr1
addcard "$C1"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "green smoke run exit: $OUT"
t_assert_eq no "$(wtdir "$C1")" "the worktree directory is removed after a green smoke run"
t_assert_eq no "$(wtlisted "$C1")" "git worktree list no longer shows the removed worktree"
t_assert_eq yes "$(hasbranch "$C1")" "the card branch survives the removal"
t_assert_contains "$(report)" "WORKTREE $C1: removed"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "the removal does not change the card outcome"
t_assert_eq yes "$(isfile "$P/.tasks/$C1/state.json")" "the card state file stays after the removal"
t_assert_eq yes "$(isfile "$P/card-$C1.txt")" "the merged file is on main after the removal"

# a recorded path outside .worktrees is refused and nothing is removed
newproj wr2
addcard "$C1" "merge wtoutside"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "outside path run exit: $OUT"
t_assert_eq yes "$(isfile "$P/outside-$C1/marker.txt")" "the directory outside .worktrees is untouched"
t_assert_eq yes "$(wtdir "$C1")" "the real worktree stays when the recorded path is outside"
t_assert_eq yes "$(wtlisted "$C1")" "the real worktree is still listed when the recorded path is outside"
t_assert_contains "$(report)" "WORKTREE $C1: REFUSED"
t_assert_contains "$(report)" "is not under"
t_assert_not_contains "$(report)" "WORKTREE $C1: removed"
t_assert_eq yes "$(hasbranch "$C1")" "the card branch survives a refused removal"

# an empty, null or unset recorded path is refused
newproj wr3
addcard "$C1" "merge wtempty"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "empty path run exit: $OUT"
t_assert_eq yes "$(wtdir "$C1")" "an empty recorded path removes nothing"
t_assert_contains "$(report)" "WORKTREE $C1: REFUSED, state.json records no worktree path"
t_assert_eq yes "$(hasbranch "$C1")" "the card branch survives an empty recorded path"
newproj wr4
addcard "$C1" "merge wtnull"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "null path run exit: $OUT"
t_assert_eq yes "$(wtdir "$C1")" "a null recorded path removes nothing"
t_assert_contains "$(report)" "WORKTREE $C1: REFUSED, state.json records no worktree path"
t_assert_eq yes "$(hasbranch "$C1")" "the card branch survives a null recorded path"
newproj wr10
addcard "$C1" "merge wtunset"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "unset path run exit: $OUT"
t_assert_eq yes "$(wtdir "$C1")" "an unset recorded path removes nothing"
t_assert_contains "$(report)" "WORKTREE $C1: REFUSED, state.json records no worktree path"
t_assert_eq yes "$(hasbranch "$C1")" "the card branch survives an unset recorded path"

# a symlink inside .worktrees and a path with .. both resolve outside and are refused
newproj wr5
addcard "$C1" "merge wtlink"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "symlink path run exit: $OUT"
t_assert_eq yes "$(isfile "$P/outside-$C1/marker.txt")" "the symlink target is untouched"
t_assert_eq yes "$(wtdir "$C1")" "the real worktree stays when the recorded path is a symlink"
t_assert_contains "$(report)" "REFUSED"
t_assert_contains "$(report)" "is not under"
t_assert_not_contains "$(report)" "WORKTREE $C1: removed"
newproj wr6
addcard "$C1" "merge wtdots"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "traversal path run exit: $OUT"
t_assert_eq yes "$(isfile "$P/outside-$C1/marker.txt")" "the traversal target is untouched"
t_assert_eq yes "$(wtdir "$C1")" "the real worktree stays when the recorded path has .."
t_assert_contains "$(report)" "REFUSED"
t_assert_contains "$(report)" "is not under"
t_assert_not_contains "$(report)" "WORKTREE $C1: removed"

# a red smoke run keeps the worktree and the branch, and writes no worktree line
newproj wr7
addcard "$C1" "merge bad"
XENV=("HARNESS_SMOKE_CMD=test ! -e bad.txt")
loop --max-usd 5
t_assert_eq 1 "$RC" "red smoke run exit: $OUT"
t_assert_eq yes "$(wtdir "$C1")" "a red smoke run keeps the worktree"
t_assert_eq yes "$(wtlisted "$C1")" "a red smoke run keeps the worktree listed"
t_assert_eq yes "$(hasbranch "$C1")" "a red smoke run keeps the card branch"
t_assert_contains "$(report)" "SMOKE $C1: RED"
t_assert_not_contains "$(report)" "WORKTREE $C1:"

# a worktree with uncommitted files is kept
newproj wr8
addcard "$C1" "merge wtdirty"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "dirty worktree run exit: $OUT"
t_assert_eq yes "$(wtdir "$C1")" "a dirty worktree is kept"
t_assert_eq yes "$(isfile "$P/.worktrees/$C1/stray-$C1.txt")" "the uncommitted file is still there"
t_assert_eq yes "$(hasbranch "$C1")" "the card branch survives a kept dirty worktree"
t_assert_contains "$(report)" "WORKTREE $C1: kept, the worktree has uncommitted changes"
t_assert_not_contains "$(report)" "WORKTREE $C1: removed"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "keeping the worktree does not change the card outcome"

# no smoke command configured: the worktree is kept
newproj wr9
addcard "$C1"
XENV=()
loop --max-usd 5
t_assert_eq 0 "$RC" "skipped smoke run exit: $OUT"
t_assert_eq yes "$(wtdir "$C1")" "a skipped smoke run keeps the worktree"
t_assert_contains "$(report)" "SMOKE $C1: skipped"
t_assert_contains "$(report)" "WORKTREE $C1: kept, no smoke run was configured"

# task scratch prune after a green smoke run
artsnap() { ( cd "$P/.tasks/$1" && find state.json critique handoff execution/unattended -type f | LC_ALL=C sort | while read -r f; do cksum "$f"; done ); }
scratchfiles() { find "$P/.tasks/$1/execution/scratch" -type f 2>/dev/null | wc -l | tr -d ' '; }

# green smoke run: the scratch files are pruned, the artefacts stay byte-identical
newproj sc1
addcard "$C1" "merge scratch"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "scratch green run exit: $OUT"
t_assert_eq 3 "$(wc -l <"$P/scratch-made-$C1.txt" | tr -d ' ')" "the card made three scratch files"
t_assert_eq 0 "$(scratchfiles "$C1")" "no regular file is left under the card scratch"
t_assert_eq yes "$([ "$(wc -l <"$P/snap-$C1.txt" | tr -d ' ')" -ge 4 ] && echo yes || echo no)" "the artefact snapshot lists state.json and the three notes"
t_assert_eq "$(cat "$P/snap-$C1.txt")" "$(artsnap "$C1")" "the artefacts are byte-identical after the prune"
t_assert_eq yes "$(isfile "$P/.tasks/$C1/critique/note.md")" "the critique note stays"
t_assert_eq yes "$(isfile "$P/.tasks/$C1/handoff/note.md")" "the handoff note stays"
t_assert_eq yes "$(isfile "$P/.tasks/$C1/execution/unattended/extra.md")" "the unattended note stays"
t_assert_contains "$(report)" "WORKTREE $C1: removed"
t_assert_contains "$(report)" "SCRATCH $C1: pruned 3 file(s)"
t_assert_eq yes "$(isfile "$(rundir)scratch-$C1.log")" "the prune listing is stored in the run directory"
t_assert_contains "$(cat "$(rundir)scratch-$C1.log")" "big "
t_assert_contains "$(cat "$(rundir)scratch-$C1.log")" "removed "
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "the scratch prune does not change the card outcome"
t_assert_eq no "$(wtdir "$C1")" "the worktree directory is gone after the green run"
wl="$(report | grep -n -F "WORKTREE $C1:" | head -n 1 | cut -d: -f1)"
sl="$(report | grep -n -F "SCRATCH $C1:" | head -n 1 | cut -d: -f1)"
dl="$(report | grep -n -F "DONE $C1:" | head -n 1 | cut -d: -f1)"
t_assert_eq "$((wl + 1))" "$sl" "the scratch line follows the worktree line"
t_assert_eq yes "$([ -n "$dl" ] && [ "$dl" -gt "$sl" ] && echo yes || echo no)" "the done line comes after the scratch line"

# a red smoke run keeps the scratch and the worktree
newproj sc2
addcard "$C1" "merge bad scratch"
XENV=("HARNESS_SMOKE_CMD=test ! -e bad.txt")
loop --max-usd 5
t_assert_eq 1 "$RC" "scratch red run exit: $OUT"
t_assert_eq 3 "$(wc -l <"$P/scratch-made-$C1.txt" | tr -d ' ')" "the red card made three scratch files"
t_assert_eq 3 "$(scratchfiles "$C1")" "a red smoke run keeps the scratch files"
t_assert_eq yes "$(wtdir "$C1")" "a red smoke run keeps the worktree directory"
t_assert_eq yes "$(wtlisted "$C1")" "a red smoke run keeps the worktree listed"
t_assert_contains "$(report)" "SMOKE $C1: RED"
t_assert_not_contains "$(report)" "SCRATCH $C1:"

# a skipped smoke run keeps the scratch
newproj sc3
addcard "$C1" "merge scratch"
XENV=()
loop --max-usd 5
t_assert_eq 0 "$RC" "scratch skipped run exit: $OUT"
t_assert_eq 3 "$(scratchfiles "$C1")" "a skipped smoke run keeps the scratch files"
t_assert_contains "$(report)" "SMOKE $C1: skipped"
t_assert_contains "$(report)" "SCRATCH $C1: kept, no smoke run was configured"

# a refused prune changes neither the card outcome nor the worktree line
newproj sc4
addcard "$C1" "merge scratchlink"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "scratch refused run exit: $OUT"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "a refused prune does not change the card outcome"
t_assert_contains "$(report)" "SCRATCH $C1: kept, harness-state prune exited 4"
t_assert_eq yes "$(isfile "$P/scratchout-$C1/keep.txt")" "the directory behind the scratch link is untouched"
t_assert_contains "$(report)" "WORKTREE $C1: removed"

# a kept worktree does not stop the scratch prune
newproj sc5
addcard "$C1" "merge wtdirty scratch"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "scratch with dirty worktree run exit: $OUT"
t_assert_contains "$(report)" "WORKTREE $C1: kept, the worktree has uncommitted changes"
t_assert_contains "$(report)" "SCRATCH $C1: pruned 3 file(s)"
t_assert_eq 0 "$(scratchfiles "$C1")" "the scratch is pruned although the worktree is kept"
t_assert_eq yes "$(wtdir "$C1")" "the dirty worktree directory stays"

# two consecutive failed cards stop the lane; a success in between resets the counter
newproj l3
addcard "$C1" fail
addcard "$C2" fail
addcard "$C3"
loop --max-usd 5
t_assert_eq 1 "$RC" "two failures exit: $OUT"
t_assert_eq no "$(launched "$C3")" "third card not launched after two failures"
t_assert_contains "$(report)" "2 consecutive failed cards"
t_assert_eq blocked "$(cstatus "$C1")" "a failed card is blocked"
t_assert_eq 2 "$(launches)"
newproj l3b
addcard "$C1" fail
addcard "$C2"
addcard "$C3" fail
addcard "$C4"
loop --max-usd 5
t_assert_eq 0 "$RC" "fail, merge, fail, merge exit: $OUT"
t_assert_eq 4 "$(launches)" "a success resets the failed-card counter"

# --max-cards
newproj l4
addcard "$C1"
addcard "$C2"
loop --max-usd 5 --max-cards 1
t_assert_eq 0 "$RC" "max cards exit: $OUT"
t_assert_eq 1 "$(launches)" "only one card ran"
t_assert_contains "$(report)" "max cards (1) reached"
t_assert_eq no "$(launched "$C2")"

# USD cap: stops once the spent total reaches the cap
newproj l5
addcard "$C1" "merge cost=0.6"
addcard "$C2" "merge cost=0.6"
addcard "$C3"
loop --max-usd 1
t_assert_eq 1 "$RC" "usd cap exit: $OUT"
t_assert_eq 2 "$(launches)" "the card after the cap was not launched"
t_assert_contains "$(report)" "USD cap reached"
t_assert_eq no "$(launched "$C3")"
# --allow-unbudgeted starts without a cap
newproj l5b
loop --allow-unbudgeted
t_assert_eq 0 "$RC" "unbudgeted run on an empty board: $OUT"
t_assert_contains "$(report)" "no ready cards"

# usage limit and authentication expiry stop the run with their own exit codes
newproj l6
addcard "$C1" limit
addcard "$C2"
loop --max-usd 5
t_assert_eq 20 "$RC" "usage limit exit: $OUT"
t_assert_contains "$(report)" "usage limit"
t_assert_eq no "$(launched "$C2")"
newproj l6b
addcard "$C1" auth
addcard "$C2"
loop --max-usd 5
t_assert_eq 21 "$RC" "auth expiry exit: $OUT"
t_assert_eq no "$(launched "$C2")"

# a card with a blocking question becomes blocked and the run goes on without counting a failure
newproj l7
addcard "$C1" parked
addcard "$C2"
loop --max-usd 5
t_assert_eq 0 "$RC" "parked card exit: $OUT"
t_assert_eq blocked "$(cstatus "$C1")" "a parked card is blocked"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C2")" "the run went on"
t_assert_contains "$(report)" "BLOCKED $C1"

# a card that ends without closing its task or merging is a failed card
newproj l8
addcard "$C1" nodone
loop --max-usd 5
t_assert_eq 0 "$RC"
t_assert_contains "$(report)" "FAILED $C1: the card ended without closing the task or recording a merge"

# --lanes 2 takes disjoint cards
newproj l9
addcard "$C1"
addcard "$C2"
addcard "$C3"
addcard "$C4"
loop --max-usd 10 --lanes 2
t_assert_eq 0 "$RC" "two lanes exit: $OUT"
t_assert_eq 4 "$(launches)" "four launches for four cards"
t_assert_eq 4 "$(sed -n 's/^launch \([^ ]*\) .*/\1/p' "$P/stub.log" | sort -u | wc -l | tr -d ' ')" "every card ran exactly once"
t_assert_eq 4 "$(sort -u "$(rundir)done.txt" | wc -l | tr -d ' ')" "four distinct done cards"
t_assert_eq 4 "$(git -C "$P" log --merges --format=%s | grep -c "^Merge branch")" "four merge commits"
t_assert_contains "$(report)" "LANE 1 started"
t_assert_contains "$(report)" "LANE 2 started"
t_assert_eq no "$([ -d "$P/.git/harness/locks/merge.lock" ] && echo yes || echo no)" "merge lock released"
# The card loop launches with the unattended settings value, --permission-prompts none and
# --permission-mode dontAsk, and refuses every other mode before a launch. The assertions of this block that
# expected an auto default, an empty value that passes no mode, and a pass-through of acceptEdits changed on
# purpose. Basis: owner answers Q-T1 (no classifier: dontAsk or Manual with --permission-prompts none) and O-4
# (dontAsk; both launchers refuse auto, acceptEdits, plan and bypassPermissions), Q-SR8 option 1 (sandbox on with
# an empty strict allowlist, so the earlier expectation is not kept) and hard rule 9 (an existing assertion
# changes only with a recorded decision).
t_assert_eq "PERMISSION_MODE=dontAsk" "$(sed -n 3p "$P/stub.log")" "cards run in dontAsk permission mode by default"

# an idle lane waits while a card in flight may still make its dependants ready, instead of stopping
newproj l9w
addcard "$C1" "merge holdwait"
HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" add shell "$C2" "Card $C2" --deps "$C1" >/dev/null
HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" add shell "$C3" "Card $C3" --deps "$C1" >/dev/null
loop --max-usd 10 --lanes 2
t_assert_eq 0 "$RC" "waiting lanes exit: $OUT"
t_assert_eq 3 "$(launches)" "three launches for three cards"
t_assert_contains "$(report)" "WAIT lane"
done_line="$(report | grep -n "^DONE $C1:" | head -n 1 | cut -d: -f1)"
stop_line="$(report | grep -n "^STOP lane [0-9]*: no ready cards" | head -n 1 | cut -d: -f1)"
t_assert_eq yes "$([ -n "$done_line" ] && [ -n "$stop_line" ] && [ "$done_line" -lt "$stop_line" ] && echo yes || echo no)" "no lane stopped before the dependency card was done"
t_assert_eq 2 "$(report | grep -c "^STOP lane [0-9]*: no ready cards")" "both lanes stop once nothing is ready or in flight"
t_assert_eq no "$(compgen -G "$(rundir)claims.*" >/dev/null && echo yes || echo no)" "claims and in-flight markers are cleaned up"

# a failed card ends the wait: its dependants never become ready
newproj l9x
addcard "$C1" "fail holdwait"
HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" add shell "$C2" "Card $C2" --deps "$C1" >/dev/null
loop --max-usd 10 --lanes 2
t_assert_eq 1 "$(launches)" "only the failing card ran"
t_assert_contains "$(report)" "WAIT lane"
t_assert_eq 2 "$(report | grep -c "^STOP lane [0-9]*: no ready cards")" "both lanes stop after the failed card left flight"

# a card that finishes after the pick of an idle lane and before its stop decision: the lane looks again. Lane 2 runs
# alone; lane 1 is the claim and the in-flight marker it left, plus its two finishing calls, in its order, made by a
# hook after the first pick of lane 2.
cat >"$work/race-lane.sh" <<'DRIVER'
#!/usr/bin/env bash
set -euo pipefail
. "$RACE_RUNCARDS"
eval "$(declare -f pick_card | sed '1s/^pick_card/real_pick_card/')"
pick_card() {
  local rc=0
  real_pick_card || rc=$?
  if [ ! -e "$RACE_FLAG" ]; then
    : >"$RACE_FLAG"
    board_finish "$RACE_CARD" >/dev/null # stdout of pick_card is the card id
    inflight_clear "$RACE_CARD"
  fi
  return "$rc"
}
# the same ending as the shipped file: the "||" keeps errexit off inside the loop
rcx=0
run_cards "$@" || rcx=$?
exit "$rcx"
DRIVER
newproj race1
addcard "$C1"
HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" add shell "$C2" "Card $C2" --deps "$C1" >/dev/null
mkdir -p "$P/.night/race/claims/$C1" "$P/.night/race/claims/.inflight"
: >"$P/.night/race/claims/.inflight/$C1"
XENV=(HARNESS_CARDS_LANE=2 "HARNESS_CARDS_RUN_DIR=$P/.night/race" "HARNESS_CARDS_CLAIMS=$P/.night/race/claims"
  "RACE_RUNCARDS=$RUNCARDS" "RACE_FLAG=$P/race.flag" "RACE_CARD=$C1")
RUNCARDS_REAL="$RUNCARDS"
RUNCARDS="$work/race-lane.sh"
loop --max-usd 5
RUNCARDS="$RUNCARDS_REAL"
XENV=()
t_assert_eq 0 "$RC" "race: the lane exit: $OUT"
t_assert_eq yes "$(isfile "$P/race.flag")" "race: the hook ran"
t_assert_eq yes "$(launched "$C2")" "race: the second lane took the card that became ready"
t_assert_eq no "$(launched "$C1")" "race: the finished card was not launched"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C2")" "race: the second card is done"
t_assert_eq 1 "$(report | grep -c "^WAIT lane 2:")" "race: the second lane waited once"
t_assert_eq 1 "$(report | grep -c "^STOP lane 2: no ready cards")" "race: one stop line for the second lane"
done_line="$(report | grep -n "^DONE $C2:" | head -n 1 | cut -d: -f1 || true)"
stop_line="$(report | grep -n "^STOP lane 2: no ready cards" | head -n 1 | cut -d: -f1 || true)"
t_assert_eq yes "$([ -n "$done_line" ] && [ -n "$stop_line" ] && [ "$done_line" -lt "$stop_line" ] && echo yes || echo no)" "race: the stop comes after the second card is done"

# with nothing ready and nothing in flight every lane still stops at once
newproj stop2
loop --max-usd 5 --lanes 2
t_assert_eq 0 "$RC" "stop: an empty board exit: $OUT"
t_assert_eq 2 "$(report | grep -c "^STOP lane [0-9]*: no ready cards")" "stop: both lanes stop on an empty board"
t_assert_eq 0 "$(report | grep -c "^WAIT lane")" "stop: no lane waits on an empty board"
t_assert_eq 0 "$(launches)" "stop: an empty board launches nothing"
# ---------------------------------------------------------------- after the lane race

# an empty HARNESS_RUN_PERMISSION_MODE gives dontAsk, never a missing mode
newproj l9p
addcard "$C1"
XENV=(HARNESS_RUN_PERMISSION_MODE=)
loop --max-usd 5
t_assert_eq "PERMISSION_MODE=dontAsk" "$(sed -n 3p "$P/stub.log")" "an empty setting gives dontAsk"
addcard "$C2"
before="$(launches)"
XENV=(HARNESS_RUN_PERMISSION_MODE=acceptEdits)
loop --max-usd 5 --dry-run
t_assert_eq 2 "$RC" "acceptEdits is refused in a dry run"
t_assert_contains "$OUT" "launch refused:"
t_assert_contains "$OUT" "acceptEdits"
t_assert_not_contains "$OUT" "PLAN card-loop"
t_assert_eq "$before" "$(launches)" "a refused mode starts no launch"
XENV=()
loop --max-usd 5 --dry-run
t_assert_contains "$OUT" "PLAN permission mode: dontAsk"
t_assert_contains "$OUT" "--permission-prompts none --permission-mode dontAsk"
t_assert_not_contains "$OUT" "--permission-mode auto"
XENV=(HARNESS_RUN_WAIT_S=0)
loop --max-usd 5
t_assert_eq 2 "$RC" "a zero wait is refused"
XENV=()

# --lane filters by board lane
newproj l9b
HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" add other "$C1" "Other lane card" >/dev/null
addcard "$C2"
loop --max-usd 5 --lane shell
t_assert_eq 1 "$(launches)" "only the card of the requested lane ran"
t_assert_eq "yes" "$(launched "$C2")"
t_assert_eq "no" "$(launched "$C1")"

# a lane that is already running is not started twice
newproj l10
addcard "$C1"
(cd "$P" && "$PBIN/harness-lock" lane-1 --scope repo --timeout 5 -- /bin/sleep 4 >/dev/null 2>&1) &
holder=$!
n=0
while [ ! -d "$P/.git/harness/locks/lane-1.lock" ] && [ "$n" -lt 50 ]; do
  /bin/sleep 0.1
  n=$((n + 1))
done
loop --max-usd 5
t_assert_eq 1 "$RC" "busy lane exit: $OUT"
t_assert_eq 0 "$(launches)" "nothing launched on a busy lane"
wait "$holder" || true

# window: --until with a fake clock; the first card moves the clock past the window
newproj l11
addcard "$C1" "merge advance=2400"
addcard "$C2"
python3 -I -c 'import calendar, time; print(calendar.timegm(time.strptime("2026-11-29 10:00:00", "%Y-%m-%d %H:%M:%S")))' >"$P/clock"
XENV=("HARNESS_RUN_CLOCK_FILE=$P/clock")
loop --max-usd 5 --until 10:30
t_assert_eq 0 "$RC" "window exit: $OUT"
t_assert_eq 1 "$(launches)" "the second card was not launched after the window closed"
t_assert_contains "$(report)" "window over"
t_assert_eq yes "$([ -f "$P/.night/2026-11-29/report.md" ] && echo yes || echo no)" "run directory named after the clock date"
t_assert_eq yes "$(git -C "$P" rev-parse --verify -q refs/tags/night-start-20261129 >/dev/null && echo yes || echo no)" "tag named after the clock date"

# a STOP file ends the run before any card
newproj l12
addcard "$C1"
mkdir -p "$P/.night/$(TZ=UTC date +%Y-%m-%d)"
: >"$P/.night/$(TZ=UTC date +%Y-%m-%d)/STOP"
loop --max-usd 5
t_assert_eq 0 "$RC"
t_assert_eq 0 "$(launches)" "a STOP file prevents any launch"

# ---------------------------------------------------------------- card process groups

# poll_file <path>: bounded poll, 50 x 0.2 s, succeeds once the file is non-empty.
poll_file() {
  local n=0
  while [ "$n" -lt 50 ]; do
    if [ -s "$1" ]; then return 0; fi
    /bin/sleep 0.2
    n=$((n + 1))
  done
  return 1
}
# group_live <pgid>: prints the pids of live (not zombie) members of the group. A failed listing or an empty
# id returns 1.
group_live() {
  local rows
  case "${1:-}" in '' | *[!0-9]*) return 1 ;; esac
  rows="$(h_proc list)" || return 1
  printf '%s\n' "$rows" | awk -v g="$1" '$3 == g && $4 !~ /^Z/ { print $1 }'
}
# poll_group_gone <pgid>: bounded poll, 25 x 0.2 s, succeeds once no live member is left.
# A failed listing fails at once: it is never read as an empty group.
poll_group_gone() {
  local n=0 live
  while [ "$n" -lt 25 ]; do
    live="$(group_live "$1")" || return 1
    if [ -z "$live" ]; then return 0; fi
    /bin/sleep 0.2
    n=$((n + 1))
  done
  return 1
}
# pid_live <pid>: succeeds while the pid is a live (not zombie) process; an empty pid is not live. A failed
# listing is a failed assertion and counts as live, so the cleanup still kills.
pid_live() {
  local rows
  if [ -z "${1:-}" ]; then return 1; fi
  if ! rows="$(h_proc list)"; then
    t__fail "pid_live: process listing failed"
    return 0
  fi
  printf '%s\n' "$rows" | awk -v p="$1" '$1 == p && $4 !~ /^Z/ { f = 1 } END { exit !f }'
}
# reap_pid <pid>: TERM, bounded wait, KILL; does nothing for an empty argument; always by pid.
reap_pid() {
  local n=0
  if [ -z "${1:-}" ]; then return 0; fi
  kill "$1" 2>/dev/null || true
  while [ "$n" -lt 10 ]; do
    if ! pid_live "$1"; then return 0; fi
    /bin/sleep 0.2
    n=$((n + 1))
  done
  kill -KILL "$1" 2>/dev/null || true
  return 0
}
# own_pgid: prints the process group of this test runner; prints nothing when the listing fails.
own_pgid() {
  local rows
  rows="$(h_proc list)" || return 0
  printf '%s\n' "$rows" | awk -v p="$$" '$1 == p { print $3 }'
}
# reap_group <pid> <pgid> [<child>]: the only group-wide kill of this file. It is sent only when the group
# id is numeric, equals the card pid and differs from the group of this test runner, which must have been
# read (after a regression to a bare exec the card shares the runner's group, and a group kill would end
# the runner); in every other case (a failed listing included) the processes are killed by pid.
reap_group() {
  local own
  own="$(own_pgid)"
  case "${2:-}" in
    '' | *[!0-9]*) ;;
    *)
      if [ "$2" = "${1:-}" ] && [ -n "$own" ] && [ "$2" != "$own" ]; then
        kill -KILL -- "-$2" 2>/dev/null || true
        return 0
      fi
      ;;
  esac
  reap_pid "${1:-}"
  reap_pid "${3:-}"
}
# loop_bg <args>: the card loop of loop(), started in the background; output in $P/loop.out, exit code in $P/loop.rc.
LOOP_PID=""
loop_bg() {
  rm -f "$P/loop.out" "$P/loop.rc"
  ( rc=0; cd "$P" && env HARNESS_PROJECT_ROOT="$P" PATH="$FX/bin:$PATH" STUB_ROOT="$P" STUB_LOG="$P/stub.log" STUB_SCEN="$P/scen" \
    STUB_PBIN="$PBIN" STUB_PF_LOG="$P/pf.log" STUB_PF_DIR="$P/pf" STUB_NOTIFY_LOG="$P/notify.log" TZ=UTC \
    HARNESS_RUN_POLL_S=1 HARNESS_RUN_KILL_GRACE_S=2 HARNESS_RUN_RESULT_GRACE_S=1 \
    ${XENV[@]+"${XENV[@]}"} bash "$RUNCARDS" --cards --plugin-root "$PLUGROOT_FX" "$@" >"$P/loop.out" 2>&1 || rc=$?; printf '%s\n' "$rc" >"$P/loop.rc" ) &
  LOOP_PID=$!
}
# loop_wait: bounded wait (40 s) for the background loop; sets RC and OUT like loop().
loop_wait() {
  local n=0
  while [ "$n" -lt 200 ] && [ ! -f "$P/loop.rc" ]; do
    /bin/sleep 0.2
    n=$((n + 1))
  done
  if [ -f "$P/loop.rc" ]; then
    wait "$LOOP_PID" 2>/dev/null || true
    RC="$(cat "$P/loop.rc")"
    OUT="$(cat "$P/loop.out" 2>/dev/null || true)"
  else
    t__fail "the card loop did not end"
    kill "$LOOP_PID" 2>/dev/null || true
    RC=99
    OUT="$(cat "$P/loop.out" 2>/dev/null || true)"
  fi
}
G_PID="" G_PGID="" G_CHILD="" G_DET=""
# gstart <id>: waits for the stub of the card to be ready; sets G_PID, G_PGID, G_CHILD and G_DET.
gstart() {
  local rd
  G_PID="" G_PGID="" G_CHILD="" G_DET=""
  if poll_file "$P/pids/$1.ready"; then
    G_PID="$(sed -n 's/^pid=\([0-9]*\) pgid=\([0-9]*\)$/\1/p' "$P/pids/$1.leader")"
    G_PGID="$(sed -n 's/^pid=\([0-9]*\) pgid=\([0-9]*\)$/\2/p' "$P/pids/$1.leader")"
    if [ -f "$P/pids/$1.child" ]; then G_CHILD="$(cat "$P/pids/$1.child")"; fi
    if [ -f "$P/pids/$1.detached" ]; then G_DET="$(cat "$P/pids/$1.detached")"; fi
  else
    t__fail "the card did not start"
    rd="$(rundir 2>/dev/null || true)"
    if [ -n "$rd" ]; then : >"${rd}STOP"; fi
  fi
}

# g1: a STOP file while a card runs; the card leads its own group and nothing of the group stays alive
newproj g1
addcard "$C1" "hang child"
loop_bg --max-usd 5
gstart "$C1"
: >"$(rundir)STOP"
loop_wait
t_assert_eq "$G_PID" "$G_PGID" "the card leads its own process group"
gone=no
if poll_group_gone "$G_PGID"; then gone=yes; fi
t_assert_eq yes "$gone" "no process of the card group is alive after the STOP file"
if [ "$gone" = no ]; then reap_group "$G_PID" "$G_PGID" "$G_CHILD"; fi
alive=no
if pid_live "$G_CHILD"; then alive=yes; fi
t_assert_eq no "$alive" "the in-group child of the card is gone"
if [ "$alive" = yes ]; then reap_pid "$G_CHILD"; fi
t_assert_contains "$(report)" "STOPPED $C1: a STOP file ended the card"
t_assert_not_contains "$(report)" "SURVIVOR" "no survivor after a STOP file"
t_assert_eq 0 "$RC" "STOP file exit: $OUT"
first="$(head -n 1 "$P/stub.log")"
case "$first" in
  *"night=1 pid="[0-9]*) t__pass ;;
  *) t__fail "the night variables did not reach the card: [$first]" ;;
esac

# g2: a stuck card is killed with its whole group (the clock is the real epoch, moved on by the stub)
newproj g2
addcard "$C1" "hang child lateadvance=120"
date +%s >"$P/clock"
XENV=("HARNESS_RUN_CLOCK_FILE=$P/clock" HARNESS_RUN_STUCK_MIN=1)
loop_bg --max-usd 5
gstart "$C1"
loop_wait
XENV=()
gone=no
if poll_group_gone "$G_PGID"; then gone=yes; fi
t_assert_eq yes "$gone" "no process of the card group is alive after the stuck kill"
if [ "$gone" = no ]; then reap_group "$G_PID" "$G_PGID" "$G_CHILD"; fi
alive=no
if pid_live "$G_CHILD"; then alive=yes; fi
t_assert_eq no "$alive" "the in-group child is gone after the stuck kill"
if [ "$alive" = yes ]; then reap_pid "$G_CHILD"; fi
t_assert_contains "$(report)" "FAILED $C1:"
t_assert_contains "$(report)" "(stuck)"
t_assert_not_contains "$(report)" "SURVIVOR" "no survivor after the stuck kill"

# g3: the time-bound stop of a running card is the card timeout; the lane window (--until) is checked
# between cards (project l11) and a card that is already running ends through the card timeout
newproj g3
addcard "$C1" "hang child lateadvance=120"
date +%s >"$P/clock"
XENV=("HARNESS_RUN_CLOCK_FILE=$P/clock" HARNESS_CARD_TIMEOUT_S=60)
loop_bg --max-usd 5
gstart "$C1"
loop_wait
XENV=()
gone=no
if poll_group_gone "$G_PGID"; then gone=yes; fi
t_assert_eq yes "$gone" "no process of the card group is alive after the card timeout"
if [ "$gone" = no ]; then reap_group "$G_PID" "$G_PGID" "$G_CHILD"; fi
alive=no
if pid_live "$G_CHILD"; then alive=yes; fi
t_assert_eq no "$alive" "the in-group child is gone after the card timeout"
if [ "$alive" = yes ]; then reap_pid "$G_CHILD"; fi
t_assert_contains "$(report)" "FAILED $C1:"
t_assert_contains "$(report)" "(card-timeout)"
t_assert_not_contains "$(report)" "SURVIVOR" "no survivor after the card timeout"

# g4: a grandchild that leaves the group with a new session is reported as a survivor, never killed by the loop
newproj g4
addcard "$C1" "hang child detach"
loop_bg --max-usd 5
gstart "$C1"
: >"$(rundir)STOP"
loop_wait
det_alive=no
if pid_live "$G_DET"; then det_alive=yes; fi
rep="$(report)"
drv="$(cat "$(rundir)driver.log" 2>/dev/null || true)"
nsurv="$(printf '%s\n' "$rep" | grep -c '^SURVIVOR ' || true)"
gone=no
if poll_group_gone "$G_PGID"; then gone=yes; fi
if [ "$gone" = no ]; then reap_group "$G_PID" "$G_PGID" "$G_CHILD"; fi
reap_pid "$G_DET"
det_after=no
if pid_live "$G_DET"; then det_after=yes; fi
t_assert_eq yes "$([ -n "$G_DET" ] && echo yes || echo no)" "the detached pid was recorded"
t_assert_eq yes "$det_alive" "the detached process outlives the group stop"
t_assert_contains "$rep" "SURVIVOR $C1: pid=$G_DET "
t_assert_not_contains "$rep" "SURVIVOR $C1: pid=$G_CHILD " "the in-group child is not a survivor"
t_assert_eq 1 "$nsurv" "exactly one survivor line"
t_assert_contains "$drv" "SURVIVOR $C1: pid=$G_DET " "the survivor is in driver.log"
t_assert_eq yes "$gone" "no process of the card group is alive after the STOP file"
t_assert_eq no "$det_after" "the detached process was removed by the test"

# g5: a card that ignores TERM is killed after the grace period
newproj g5
addcard "$C1" "hang child trapterm"
loop_bg --max-usd 5
gstart "$C1"
: >"$(rundir)STOP"
loop_wait
gone=no
if poll_group_gone "$G_PGID"; then gone=yes; fi
t_assert_eq yes "$gone" "a TERM-ignoring card is gone after the grace period"
if [ "$gone" = no ]; then reap_group "$G_PID" "$G_PGID" "$G_CHILD"; fi
alive=no
if pid_live "$G_CHILD"; then alive=yes; fi
t_assert_eq no "$alive" "the in-group child of the TERM-ignoring card is gone"
if [ "$alive" = yes ]; then reap_pid "$G_CHILD"; fi
t_assert_contains "$(report)" "STOPPED $C1:"
t_assert_not_contains "$(report)" "SURVIVOR" "no survivor after a TERM-ignoring card"

# ---------------------------------------------------------------- preflight before every launch

# exit 0 launches; exit 12 launches nothing, blocks the card, reports the line and leaves the counter alone
newproj p1
addcard "$C1"
addcard "$C2"
printf '12\n' >"$P/pf/$C1.rc"
printf '12\n' >"$P/pf/$C2.rc"
addcard "ABC-005-failing" fail
addcard "ABC-006-fine"
loop --max-usd 5
t_assert_eq 0 "$RC" "preflight refusal exit: $OUT"
t_assert_eq no "$(launched "$C1")" "a refused preflight launches nothing (1)"
t_assert_eq no "$(launched "$C2")" "a refused preflight launches nothing (2)"
t_assert_eq yes "$(launched ABC-006-fine)" "the lane went on after two refusals and one failure: refusals do not count"
t_assert_eq blocked "$(cstatus "$C1")" "a refused card is blocked"
t_assert_contains "$(report)" "BLOCKED $C1: preflight refused stage prepare (exit 12): AUDIT-MISSING plan.critique"
t_assert_contains "$(cat "$P/pf.log")" "--stage prepare --task $C1 --plugin-root $PLUGROOT_FX"
t_assert_eq 4 "$(grep -c -- '--stage prepare' "$P/pf.log")" "every card was preflighted before its launch"
t_assert_eq 4 "$(grep -c -- '--stage prepare .*--ensure-isolation' "$P/pf.log")" "the loop creates the worktree of every new card"
t_assert_not_contains "$(report)" "2 consecutive failed cards"

# a card whose recorded state is planned is preflighted with --stage build
newproj p2
addcard "$C1" fail
mkdir -p "$P/.tasks/$C1"
"$PBIN/harness-state" init "$P/.tasks/$C1" --task-id "$C1" --isolation in-place >/dev/null
jq '.status = "planned"' "$P/.tasks/$C1/state.json" >"$P/.tasks/$C1/state.json.tmp"
mv "$P/.tasks/$C1/state.json.tmp" "$P/.tasks/$C1/state.json"
loop --max-usd 5
t_assert_contains "$(cat "$P/pf.log")" "--stage build --task $C1"
t_assert_not_contains "$(cat "$P/pf.log")" "--stage prepare"
t_assert_not_contains "$(cat "$P/pf.log")" "--ensure-isolation" "a planned card already has its worktree"

# ---------------------------------------------------------------- the git of a card runs in the loop

helperlog() { cat "$(rundir)card-$1.001.git.log" 2>/dev/null || true; }
newproj cg1
addcard "$C1" "merge viacommit"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "helper run exit: $OUT"
t_assert_contains "$(cat "$P/commit-$C1.log")" "committed " "the card got the answer to its commit"
t_assert_contains "$(helperlog "$C1")" "commit exit=0" "the loop made the commit"
t_assert_contains "$(helperlog "$C1")" "merge exit=0" "the loop made the merge"
t_assert_contains "$(helperlog "$C1")" "stopped" "the helper ended with the card"
t_assert_contains "$(report)" "DONE $C1: merged"
t_assert_contains "$(report)" "WORKTREE $C1: removed"

# after the card its worktree points at a git directory of its own: the cleanup must not run what it configures
newproj cg2
addcard "$C1" "merge wtswap"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "swapped git file run exit: $OUT"
t_assert_eq no "$(isfile "$P/evil-ran")" "the cleanup does not run the planted monitor"
t_assert_contains "$(report)" "WORKTREE $C1: kept"
git -C "$P/.worktrees/$C1" status >/dev/null 2>&1 || true
t_assert_eq yes "$(isfile "$P/evil-ran")" "the trap works against plain git"

# a project in which a card could edit what git runs, or a pre-verify command, starts no card
newproj cg3
addcard "$C1"
git -C "$P" config core.hooksPath .husky
loop --max-usd 5
t_assert_eq 2 "$RC" "a hooks directory in the project is refused: $OUT"
t_assert_contains "$OUT" "launch refused: the git hooks directory"
t_assert_eq 0 "$(launches)" "no card was launched"
t_assert_eq no "$([ -d "$P/.night" ] && echo yes || echo no)" "no run directory was created"
git -C "$P" config --unset core.hooksPath
XENV=("HARNESS_PRE_VERIFY_CMD=true")
loop --max-usd 5
t_assert_eq 2 "$RC" "a pre-verify command is refused: $OUT"
t_assert_contains "$OUT" "launch refused: HARNESS_PRE_VERIFY_CMD is set"
t_assert_eq 0 "$(launches)" "no card was launched with a pre-verify command"
XENV=()

# the preflight receives only a validated id: a hostile card file name is rejected and nothing is created
newproj p3
addcard "$C1"
# shellcheck disable=SC2016 # the single quotes keep the text literal on purpose
hostile='x$(touch SHOULD-NOT-EXIST)'
printf -- '---\nid: %s\ntitle: hostile\ntype: task\nmodule: \nstatus: testing\nprev: \ndeps: \nlane: shell\n---\n\n## Goal\n' "$hostile" >"$P/board/cards/$hostile.md"
loop --max-usd 5
t_assert_eq 0 "$RC" "hostile id exit: $OUT"
t_assert_contains "$(report)" "REJECTED card"
t_assert_not_contains "$(cat "$P/pf.log")" "SHOULD"
t_assert_not_contains "$(cat "$P/stub.log")" "SHOULD"
t_assert_eq no "$([ -e "$P/SHOULD-NOT-EXIST" ] && echo yes || echo no)" "no file created in the project"
t_assert_eq no "$([ -e "$P/.night/SHOULD-NOT-EXIST" ] && echo yes || echo no)" "no file created in the run dir"
t_assert_eq yes "$(launched "$C1")" "the valid card still ran"

# ---------------------------------------------------------------- launch flags, refusals, settings and denial parking

# This section proves, with the stub claude and the stub srt, that every launch carries --settings, --add-dir,
# --permission-prompts none and --permission-mode dontAsk, that a forbidden mode or a failed precondition is refused
# before any launch with exit 2 and a `launch refused:` line naming the cause, that the settings value has a strict
# empty allowlist before the host lists are approved and exactly the approved list afterwards, and that a recorded
# permission denial parks the card while independent cards go on. Fidelity limit: the denial words replay a recorded
# denial; a real sandboxed `curl` to an unlisted host may fail as a network refusal that is not recorded in
# permission_denials, so the fixture proves the parking path for a recorded denial only. Violations are planted only
# in copies made from the real tree under $work, never in the real tree (checked by the checksum at the end).

# real_tree_sum: one checksum over every file of the real template directory and the real packs
real_tree_sum() { find "$PLUG/docs/templates" "$PLUG/packs" -type f -exec cksum {} + | LC_ALL=C sort | cksum; }
real_sum_before="$(real_tree_sum)"

# reduced_path_dir DIR PATHSTR NAME...: DIR gets a symlink to every executable file found in the directories of
# PATHSTR (first hit wins), except the listed names
reduced_path_dir() {
  local dir="$1" pathstr="$2" d e n skip x
  shift 2
  mkdir -p "$dir"
  while IFS= read -r d; do
    [ -d "$d" ] || continue
    for e in "$d"/*; do
      [ -f "$e" ] || continue
      [ -x "$e" ] || continue
      n="${e##*/}"
      skip=no
      for x in "$@"; do
        if [ "$n" = "$x" ]; then skip=yes; fi
      done
      [ "$skip" = no ] || continue
      [ -e "$dir/$n" ] || ln -s "$e" "$dir/$n"
    done
  done <<EOF
$(printf '%s\n' "$pathstr" | tr ':' '\n')
EOF
}
# stubline N: line N of the stub log of project $P
stubline() { sed -n "${1}p" "$P/stub.log"; }
# settings_of: the first SETTINGS= value of the stub log; every launch-reading group uses its own new project
settings_of() { sed -n 's/^SETTINGS=//p' "$P/stub.log" | head -n 1; }
# all_settings: every SETTINGS= value of the stub log, one per launch
all_settings() { sed -n 's/^SETTINGS=//p' "$P/stub.log"; }
# mkplug NAME: a scratch plugin root made from the real docs and packs (never through the fixture links), sets PLUGX
PLUGX=""
mkplug() {
  PLUGX="$work/$1"
  mkdir -p "$PLUGX/bin"
  cp -R "$PLUG/docs" "$PLUGX/docs"
  cp -R "$PLUG/packs" "$PLUGX/packs"
  cp "$FX/plugin/bin/harness-preflight" "$PLUGX/bin/harness-preflight"
}
# refused LABEL NEEDLE: the last loop run was refused before any launch and names NEEDLE; nothing was created
refused() {
  t_assert_eq 2 "$RC" "$1 is refused with exit 2: $OUT"
  t_assert_contains "$OUT" "launch refused:" "$1 prints the refusal prefix"
  t_assert_contains "$OUT" "$2" "$1 names its cause"
  t_assert_eq 0 "$(launches)" "$1 starts no launch"
  t_assert_eq no "$([ -e "$P/.night" ] && echo yes || echo no)" "$1 creates no run directory"
}
# gradle_proj NAME: a project with a gradlew file (the android pack is detected), kept out of the merge by the exclude list
gradle_proj() {
  newproj "$1"
  addcard "$C1"
  : >"$P/gradlew"
  printf 'gradlew\n' >>"$P/.git/info/exclude"
}
flags_all="FLAGS=--plugin-dir --model --settings --add-dir --permission-prompts --permission-mode --output-format --verbose"

# the mode unset, set to dontAsk and set but empty: the same launch flags in the same order
newproj g-unset
addcard "$C1"
loop --max-usd 5
t_assert_eq 0 "$RC" "launch with the mode unset: $OUT"
t_assert_eq "PERMISSION_MODE=dontAsk" "$(stubline 3)" "the mode unset gives dontAsk"
t_assert_eq "PERMISSION_PROMPTS=none" "$(stubline 4)" "the launch passes --permission-prompts none"
t_assert_eq "ADD_DIR=$HARNESS_HOME" "$(stubline 7)" "the launch passes the data directory with --add-dir"
t_assert_eq "$flags_all" "$(stubline 8)" "the launch flags come in order without a duplicate"
t_assert_eq "PLUGIN_DIR=$PLUGROOT_FX" "$(stubline 6)" "the plugin root of the loop is passed as the plugin dir by default"
settings_of >"$work/unset.json"
t_assert_exit 0 jq -e '.sandbox.autoAllowBashIfSandboxed == true and .sandbox.enabled == true' "$work/unset.json"
t_assert_eq "$(jq -c '.permissions.deny' "$PLUG/docs/templates/unattended-settings.json")" "$(jq -c '.permissions.deny' "$work/unset.json")" "the settings value keeps the deny list of the template"
t_assert_not_contains "$(cat "$P/stub.log")" "PERMISSION_MODE=auto" "auto mode never appears"
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") != null and index("WebFetch") != null))' "$work/unset.json"
newproj g-explicit
addcard "$C1"
XENV=(HARNESS_RUN_PERMISSION_MODE=dontAsk)
loop --max-usd 5
t_assert_eq 0 "$RC" "launch with dontAsk set: $OUT"
t_assert_eq "PERMISSION_MODE=dontAsk" "$(stubline 3)" "an explicit dontAsk is passed"
settings_of >"$work/explicit.json"
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") != null and index("WebFetch") != null))' "$work/explicit.json"
newproj g-empty
addcard "$C1"
XENV=(HARNESS_RUN_PERMISSION_MODE=)
loop --max-usd 5
t_assert_eq 0 "$RC" "launch with an empty mode: $OUT"
t_assert_eq "PERMISSION_MODE=dontAsk" "$(stubline 3)" "an empty mode gives dontAsk"
settings_of >"$work/empty.json"
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") != null and index("WebFetch") != null))' "$work/empty.json"

# before the host-list approval: strict allowlist, no allowed domain, the pack fragment merged. The shipped pack list
# now holds the hosts the owner approved after the real retro pass (owner answer Q-P3, decision
# own-retro-real-pass, D-32), so this before-approval case (Q-SR8 option 1: strict allowlist, no allowed domain)
# runs on a scratch plugin whose list is empty.
mkplug plug-before
printf '{"schema":1,"hosts":[]}\n' >"$PLUGX/packs/android/network-hosts.json"
PLUGROOT_FX="$PLUGX"
gradle_proj g-before
loop --max-usd 5
PLUGROOT_FX="$FX/plugin"
t_assert_eq 0 "$RC" "launch before the approval: $OUT"
settings_of >"$work/before.json"
t_assert_exit 0 jq -e '.sandbox.network.strictAllowlist == true and (.sandbox.network.allowedDomains | length) == 0' "$work/before.json"
t_assert_exit 0 jq -e '.sandbox.excludedCommands | index("./gradlew *") != null' "$work/before.json"
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") != null and index("WebFetch") != null))' "$work/before.json"

# after the approval: the settings value carries exactly the approved list
mkplug plug-after
printf '{"schema":1,"hosts":["example.test","*.example.org"]}\n' >"$PLUGX/packs/android/network-hosts.json"
PLUGROOT_FX="$PLUGX"
gradle_proj g-after
loop --max-usd 5
PLUGROOT_FX="$FX/plugin"
t_assert_eq 0 "$RC" "launch after the approval: $OUT"
settings_of >"$work/after.json"
# shellcheck disable=SC2016 # $h is a jq variable, the single quotes keep the filter literal
t_assert_exit 0 jq -e --argjson h '["example.test","*.example.org"]' '.sandbox.network.allowedDomains == $h and .sandbox.network.strictAllowlist == true' "$work/after.json"
t_assert_eq "PERMISSION_MODE=dontAsk" "$(stubline 3)" "the launch after the approval passes dontAsk"
t_assert_eq "PERMISSION_PROMPTS=none" "$(stubline 4)" "the launch after the approval passes --permission-prompts none"
t_assert_eq "$flags_all" "$(stubline 8)" "the launch flags after the approval"
# the before-approval predicate must reject a list planted before the approval, and accept the real before value
t_assert_exit 1 jq -e '.sandbox.network.strictAllowlist == true and (.sandbox.network.allowedDomains | length) == 0' "$work/after.json"
t_assert_exit 0 jq -e '.sandbox.network.strictAllowlist == true and (.sandbox.network.allowedDomains | length) == 0' "$work/before.json"
# the real pack list holds exactly the approved hosts, once each
approved_hosts='["repo.maven.apache.org","repo1.maven.org","dl.google.com","services.gradle.org"]'
# shellcheck disable=SC2016 # $a is a jq variable, the single quotes keep the filter literal
real_hosts_ok='.schema==1 and ((.hosts|sort)==($a|sort)) and ((.hosts|length)==(.hosts|unique|length))'
t_assert_exit 0 jq -e --argjson a "$approved_hosts" "$real_hosts_ok" "$PLUG/packs/android/network-hosts.json"
# a planted extra host must be rejected
jq '.hosts += ["example.org"]' "$PLUG/packs/android/network-hosts.json" >"$work/planted-real-hosts.json"
t_assert_exit 1 jq -e --argjson a "$approved_hosts" "$real_hosts_ok" "$work/planted-real-hosts.json"
t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") != null and index("WebFetch") != null))' "$work/after.json"

# every card launch of a multi-card run carries the web rules, the deny list and the sandbox of the template
newproj g-web
addcard "$C1"
addcard "$C2"
loop --max-usd 5
t_assert_eq 0 "$RC" "two cards for the web rules: $OUT"
t_assert_eq 2 "$(launches)" "two card launches"
t_assert_eq "$(launches)" "$(all_settings | wc -l | tr -d ' ')" "one SETTINGS line per card launch"
n=0
while IFS= read -r v; do
  n=$((n + 1))
  t_assert_exit 0 jq -e '((.permissions.allow // []) | (index("WebSearch") != null and index("WebFetch") != null))' <<<"$v"
  t_assert_eq "$(jq -c '.permissions.deny' "$PLUG/docs/templates/unattended-settings.json")" "$(jq -c '.permissions.deny' <<<"$v")" "launch $n keeps the deny list of the template"
  t_assert_eq "$(jq -cS '.sandbox | del(.filesystem.allowWrite, .filesystem.denyWrite)' "$PLUG/docs/templates/unattended-settings.json")" "$(jq -cS '.sandbox | del(.filesystem.allowWrite, .filesystem.denyWrite)' <<<"$v")" "launch $n keeps the sandbox of the template apart from the write lists"
  # shellcheck disable=SC2016 # $d is a jq variable, the single quotes keep the filter literal
  t_assert_exit 0 jq -e --arg d "$HARNESS_HOME" '.sandbox.filesystem.allowWrite | index($d) != null' <<<"$v"
  # every denial is one of the seven paths of the project git directory, and the four ref paths are all denied
  # shellcheck disable=SC2016 # $s and $g are jq variables, the single quotes keep the filter literal
  t_assert_exit 0 jq -e --arg s "$P/.git" --arg g "$(h_realpath "$P/.git")" '
    .sandbox.filesystem.denyWrite as $d
    | ([$s, $g] | map(. as $r | ["HEAD", "refs", "logs", "packed-refs", "reftable", "commondir", "worktrees"] | map($r + "/" + .)) | add) as $ok
    | (["HEAD", "refs", "logs", "packed-refs"] | map($g + "/" + .)) as $need
    | ($d - $ok) == [] and ($need - $d) == []' <<<"$v"
done < <(all_settings)
t_assert_eq 2 "$n" "every card value was checked"

# forbidden modes are refused before any launch, in a real run and in a dry run
newproj g-modes
addcard "$C1"
st_modes="$(cstatus "$C1")"
for m in auto acceptEdits plan bypassPermissions manual default; do
  XENV=("HARNESS_RUN_PERMISSION_MODE=$m")
  loop --max-usd 5
  refused "mode $m" "HARNESS_RUN_PERMISSION_MODE=$m"
  t_assert_eq "$st_modes" "$(cstatus "$C1")" "mode $m leaves the card status alone"
done
for m in auto acceptEdits; do
  XENV=("HARNESS_RUN_PERMISSION_MODE=$m")
  loop --max-usd 5 --dry-run
  refused "dry run mode $m" "HARNESS_RUN_PERMISSION_MODE=$m"
done

# P-1: a version that is not pinned is refused; the pinned one launches
newproj g-pin
addcard "$C1"
XENV=(STUB_VERSION=2.1.337)
loop --max-usd 5
refused "an unpinned version" "2.1.337"
t_assert_contains "$OUT" "cli-pins.json"
loop --max-usd 5 --dry-run
t_assert_eq 0 "$RC" "a dry run with an unpinned version still plans: $OUT"
t_assert_eq 0 "$(launches)" "the dry run called no claude"
XENV=(STUB_VERSION=2.1.346)
loop --max-usd 5
t_assert_eq 0 "$RC" "the pinned version launches: $OUT"
t_assert_eq 1 "$(launches)" "the pinned version starts one launch"

# the newer listed version launches too
newproj g-pin-next
addcard "$C1"
XENV=(STUB_VERSION=2.1.354)
loop --max-usd 5
t_assert_eq 0 "$RC" "the newer pinned version launches: $OUT"
t_assert_eq 1 "$(launches)" "the newer pinned version starts one launch"

# P-2: no srt on PATH
newproj g-srt
addcard "$C1"
NOSRT="$work/nosrt"
reduced_path_dir "$NOSRT" "$FX/bin:$PATH" srt
hash -r
t_assert_eq "" "$(PATH="$NOSRT" command -v srt || true)" "srt is not found on the reduced PATH"
XENV=(PATH="$NOSRT")
loop --max-usd 5
refused "no srt on PATH" "@anthropic-ai/sandbox-runtime"

# P-3: the scrub variable, set to a value and set but empty
newproj g-scrub
addcard "$C1"
XENV=(CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1)
loop --max-usd 5
refused "the scrub variable set to 1" "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"
XENV=(CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=)
loop --max-usd 5
refused "the scrub variable set but empty" "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"

# P-5: the template without a true sandbox.autoAllowBashIfSandboxed
newproj g-p5
addcard "$C1"
mkplug plug-p5-false
jq '.sandbox.autoAllowBashIfSandboxed = false' "$PLUGX/docs/templates/unattended-settings.json" >"$PLUGX/tpl.tmp"
mv "$PLUGX/tpl.tmp" "$PLUGX/docs/templates/unattended-settings.json"
PLUGROOT_FX="$PLUGX"
loop --max-usd 5
PLUGROOT_FX="$FX/plugin"
refused "auto-allow set to false" "sandbox.autoAllowBashIfSandboxed"
mkplug plug-p5-missing
jq 'del(.sandbox.autoAllowBashIfSandboxed)' "$PLUGX/docs/templates/unattended-settings.json" >"$PLUGX/tpl.tmp"
mv "$PLUGX/tpl.tmp" "$PLUGX/docs/templates/unattended-settings.json"
PLUGROOT_FX="$PLUGX"
loop --max-usd 5
PLUGROOT_FX="$FX/plugin"
refused "auto-allow missing" "sandbox.autoAllowBashIfSandboxed"

# NFR-8: a plugin dir under .worktrees is refused, also through a symlink; a plain dir outside the project launches
newproj g-nfr8
addcard "$C1"
mkdir -p "$P/.worktrees/plugx"
loop --max-usd 5 --plugin-dir "$P/.worktrees/plugx"
refused "a plugin dir under .worktrees" "$P/.worktrees/plugx"
ln -s "$P/.worktrees/plugx" "$work/lnk"
loop --max-usd 5 --plugin-dir "$work/lnk"
refused "a link to a plugin dir under .worktrees" "$work/lnk"
t_assert_contains "$OUT" ".worktrees" "the link refusal names the real location"
mkdir -p "$work/plugdir-ok"
loop --max-usd 5 --plugin-dir "$work/plugdir-ok"
t_assert_eq 0 "$RC" "a plugin dir outside the project launches: $OUT"
t_assert_eq "PLUGIN_DIR=$work/plugdir-ok" "$(stubline 6)" "the plugin dir is passed through"
case "$(stubline 8)" in "FLAGS=--plugin-dir --model"*) pd_flags=yes ;; *) pd_flags=no ;; esac
t_assert_eq yes "$pd_flags" "--plugin-dir comes before --model"

# the guard runs again before every launch: the version changes during the first card, the second card is not launched.
# A lane stopped by a launch refusal exits 2, and the aggregation of cards_main (the lane exit case of run-cards.sh
# in cards_main, `*) worst=1`) reports a failed lane as run exit 1.
newproj g-late
addcard "$C1" "merge unpin"
addcard "$C2"
st_late="$(cstatus "$C2")"
loop --max-usd 5
t_assert_eq 1 "$RC" "a late refusal stops the run with exit 1: $OUT"
t_assert_eq 1 "$(launches)" "only the first card was launched"
t_assert_eq no "$(launched "$C2")" "the second card was not launched"
t_assert_eq "$st_late" "$(cstatus "$C2")" "the second card keeps its board status"
t_assert_contains "$(report)" "STOPPED $C2:"
t_assert_contains "$(report)" "launch refused:"
t_assert_contains "$(report)" "2.1.337"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "an environment problem blocks no card"
# the main process guards before it starts the lanes
newproj g-lanes
addcard "$C1"
XENV=(STUB_VERSION=2.1.337)
loop --max-usd 5 --lanes 2
refused "an unpinned version with two lanes" "2.1.337"

# a recorded permission denial parks the card, independent cards continue
newproj g-deny
addcard "$C1" denycurl
addcard "$C2"
loop --max-usd 5
t_assert_eq 0 "$RC" "a denial does not fail the run: $OUT"
t_assert_eq blocked "$(cstatus "$C1")" "a denied card is blocked"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C2")" "the independent card is done"
t_assert_eq yes "$(launched "$C2")" "the independent card was launched"
pk="$P/.tasks/$C1/execution/unattended/PARKED.md"
t_assert_eq 1 "$(grep -c '^PERMISSION-DENIED: tool=Bash ' "$pk" 2>/dev/null || true)" "a denial parks the card"
t_assert_contains "$(cat "$pk" 2>/dev/null || true)" "proposed allow rule:"
rep="$(report)"
den_line="$(printf '%s\n' "$rep" | grep -n "^DENIED $C1:" | head -n 1 | cut -d: -f1 || true)"
blk_line="$(printf '%s\n' "$rep" | grep -n "^BLOCKED $C1" | head -n 1 | cut -d: -f1 || true)"
t_assert_eq yes "$([ -n "$den_line" ] && [ -n "$blk_line" ] && [ "$den_line" -lt "$blk_line" ] && echo yes || echo no)" "DENIED comes before BLOCKED in the report"
t_assert_eq no "$([ -e "$P/.tasks/$C2/execution/unattended/PARKED.md" ] && echo yes || echo no)" "the independent card parks nothing"
newproj g-deny2
addcard "$C1" denywrite
loop --max-usd 5
t_assert_eq 0 "$RC" "a write denial does not fail the run: $OUT"
t_assert_eq blocked "$(cstatus "$C1")" "a card with a denied write is blocked"
t_assert_eq 1 "$(grep -c '^PERMISSION-DENIED: tool=Write ' "$P/.tasks/$C1/execution/unattended/PARKED.md" 2>/dev/null || true)" "a denied write is parked"
# a refused command does not park a card that merged and closed its task
newproj g-denydone
addcard "$C1" "merge denyafter"
XENV=("HARNESS_SMOKE_CMD=test -f card-$C1.txt")
loop --max-usd 5
XENV=()
t_assert_eq 0 "$RC" "a finished card with a denial: $OUT"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "a merged card with a denial is done"
t_assert_contains "$(report)" "DENIED $C1: 1 permission denial(s)"
t_assert_contains "$(report)" "DONE $C1: merged"
t_assert_not_contains "$(report)" "BLOCKED $C1"
# negative: a card that ends without closing and without a denial parks nothing
newproj g-nodeny
addcard "$C1" nodone
loop --max-usd 5
t_assert_eq 0 "$RC" "a card without a denial: $OUT"
t_assert_eq no "$([ -e "$P/.tasks/$C1/execution/unattended/PARKED.md" ] && echo yes || echo no)" "no denial, no PARKED.md"
t_assert_not_contains "$(report)" "DENIED $C1:"

# fail closed on a stream the reader cannot decode: a note, nothing parked, the next card still runs
newproj g-badutf8
addcard "$C1" badutf8
addcard "$C2"
loop --max-usd 5
t_assert_eq 0 "$RC" "an unreadable stream does not fail the run: $OUT"
t_assert_contains "$(report)" "NOTE $C1: the permission denials of the stream could not be read (code 4); nothing was parked"
t_assert_eq no "$([ -e "$P/.tasks/$C1/execution/unattended/PARKED.md" ] && echo yes || echo no)" "an unreadable stream parks nothing"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C2")" "the next card still ran"

# the real template directory and the packs were not written by any of the above
t_assert_eq "$real_sum_before" "$(real_tree_sum)" "the real plugin tree is unchanged"
XENV=()

# ---------------------------------------------------------------- dry run: prints a plan, creates nothing

newproj d1
addcard "$C1"
addcard "$C2"
snap() { find "$P" -type f -not -path '*/.git/*' -exec shasum {} + | sort | shasum; find "$P" | sort | shasum; }
tree_before="$(snap)"
git_before="$(git -C "$P" for-each-ref | shasum)"
loop --max-cards 2 --max-usd 1 --dry-run
t_assert_eq 0 "$RC" "dry run exit: $OUT"
t_assert_contains "$OUT" "PLAN card-loop"
t_assert_contains "$OUT" "PLAN card $C1: preflight (not run now)"
t_assert_contains "$OUT" "--stage prepare --task $C1"
t_assert_contains "$OUT" "--ensure-isolation" "the dry run shows that the loop creates the worktree"
t_assert_contains "$OUT" "PLAN card $C2: launch (not run now)"
t_assert_eq "$tree_before" "$(snap)" "dry run changed the tree"
t_assert_eq "$git_before" "$(git -C "$P" for-each-ref | shasum)" "dry run changed the refs (no tag)"
t_assert_eq 0 "$(launches)" "dry run called no claude"
t_assert_eq no "$([ -f "$P/pf.log" ] && echo yes || echo no)" "dry run ran no preflight"
loop --dry-run
t_assert_eq 0 "$RC" "dry run needs no cap: $OUT"
# harness-run dispatches --cards to the card loop for the options it knows itself
RC=0
OUT="$(cd "$P" && env HARNESS_PROJECT_ROOT="$P" bash "$PBIN/harness-run" --cards --dry-run 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "harness-run --cards --dry-run: $OUT"
t_assert_contains "$OUT" "PLAN card-loop"

# ---------------------------------------------------------------- board dir export, decision cards, placeholders

# --board-dir: the stub sees the absolute board path even when the option is relative
newproj b1
mkdir -p "$P/altboard"
(cd "$P" && "$PBIN/harness-board" --board-dir altboard init >/dev/null)
(cd "$P" && "$PBIN/harness-board" --board-dir altboard add shell "$C1" "Card $C1" >/dev/null)
loop --max-usd 5 --board-dir altboard
t_assert_eq 0 "$RC" "relative --board-dir run: $OUT"
t_assert_eq "HARNESS_BOARD_DIR=$(cd "$P/altboard" && pwd -P)" "$(sed -n 2p "$P/stub.log")" "the stub logs the absolute board path"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cd "$P" && "$PBIN/harness-board" --board-dir altboard show "$C1" | awk -F': *' '/^status:/ { print $2; exit }')" "the card is done on the selected board"
# a board directory that does not exist is refused before anything runs
newproj b1m
loop --max-usd 5 --board-dir "$P/no-such-board"
t_assert_eq 2 "$RC" "a missing board directory is refused: $OUT"
t_assert_eq 0 "$(launches)" "nothing launched for a missing board directory"

# without the option the stub sees only what the test set
newproj b2
addcard "$C1"
loop --max-usd 5
t_assert_eq 0 "$RC" "run without --board-dir: $OUT"
t_assert_eq "HARNESS_BOARD_DIR=unset" "$(sed -n 2p "$P/stub.log")" "no HARNESS_BOARD_DIR without the option"
newproj b2e
addcard "$C1"
XENV=("HARNESS_BOARD_DIR=$P/board")
loop --max-usd 5
t_assert_eq 0 "$RC" "run with the variable set by the test: $OUT"
t_assert_eq "HARNESS_BOARD_DIR=$P/board" "$(sed -n 2p "$P/stub.log")" "the stub sees the variable the test set"

# a project card of a --board-dir run: its merge finds the card file on that board
newproj bp1
mkdir -p "$P/altboard" "$P/.tasks/ABC-000-proj" "$P/.tasks/$C1"
(cd "$P" && "$PBIN/harness-board" --board-dir altboard init >/dev/null)
(cd "$P" && "$PBIN/harness-board" --board-dir altboard add shell "$C1" "Card $C1" >/dev/null)
awk '{ print } NR == 1 { print "project: ABC-000-proj" }' "$P/altboard/cards/$C1.md" >"$work/card.tmp"
cp "$work/card.tmp" "$P/altboard/cards/$C1.md"
printf '## Project context\nThis card is part of a project.\n' >"$P/.tasks/$C1/task.md"
loop --max-usd 5 --board-dir altboard
t_assert_eq 0 "$RC" "board project card: exit: $OUT"
t_assert_contains "$(helperlog "$C1")" "merge exit=0" "board project card: the loop made the merge"
t_assert_contains "$(report)" "DONE $C1: merged" "board project card: reported done"

# a decision card is never launched or moved: the next path (real board), then forced paths through a board stub
DEC=ABC-000-decide
adddecision() { HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" add shell "$DEC" "Decide $DEC" --type decision >/dev/null; }
newproj dc1
adddecision
addcard "$C1"
loop --max-usd 5
t_assert_eq 0 "$RC" "decision and task card, real run: $OUT"
t_assert_eq "$C1" "$(sed -n 's/^launch \([^ ]*\) .*/\1/p' "$P/stub.log" | tr '\n' ' ' | sed 's/ $//')" "only the task card launched"
t_assert_eq new "$(cstatus "$DEC")" "the decision card was not moved"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "the task card is done"
newproj dc2
adddecision
addcard "$C1"
loop --max-usd 5 --dry-run
t_assert_eq 0 "$RC" "decision and task card, dry run: $OUT"
t_assert_contains "$OUT" "PLAN card $C1: launch (not run now)"
t_assert_not_contains "$OUT" "$DEC"

PLUGCOPY="$work/plugcopy"
mkdir -p "$PLUGCOPY"
cp -R "$PLUG/." "$PLUGCOPY/"
cat >"$PLUGCOPY/bin/harness-board" <<'BOARDSTUB'
#!/usr/bin/env bash
set -euo pipefail
for a in "$@"; do
  if [ "$a" = next ]; then
    case "${FORCE_NEXT:-}" in
      none) exit 3 ;;
      ?*) printf '%s\n' "$FORCE_NEXT"; exit 0 ;;
    esac
  fi
done
exec "${STUB_REAL_BOARD:?}" "$@"
BOARDSTUB
chmod +x "$PLUGCOPY/bin/harness-board"
RUNCARDS_REAL="$RUNCARDS"
RUNCARDS="$PLUGCOPY/lib/run-cards.sh"
# FORCE_NEXT=none: the list fallback is the only source; FORCE_NEXT=<decision id>: the board names a decision card
for force in none "$DEC"; do
  newproj "dc3-${force%%-*}"
  adddecision
  addcard "$C1"
  XENV=("FORCE_NEXT=$force" "STUB_REAL_BOARD=$PBIN/harness-board")
  loop --max-usd 5
  t_assert_eq 0 "$RC" "forced next ($force), real run: $OUT"
  t_assert_eq "$C1" "$(sed -n 's/^launch \([^ ]*\) .*/\1/p' "$P/stub.log" | tr '\n' ' ' | sed 's/ $//')" "only the task card launched (forced next $force)"
  t_assert_eq new "$(cstatus "$DEC")" "the decision card was not moved (forced next $force)"
  # shellcheck disable=SC1010 # done is a status value, not the keyword
  t_assert_eq done "$(cstatus "$C1")" "the task card is done (forced next $force)"
  t_assert_contains "$(report)" "no ready cards"
  newproj "dc4-${force%%-*}"
  adddecision
  addcard "$C1"
  XENV=("FORCE_NEXT=$force" "STUB_REAL_BOARD=$PBIN/harness-board")
  loop --max-usd 5 --dry-run
  t_assert_eq 0 "$RC" "forced next ($force), dry run: $OUT"
  t_assert_contains "$OUT" "PLAN card $C1: launch (not run now)"
  t_assert_not_contains "$OUT" "$DEC"
done
RUNCARDS="$RUNCARDS_REAL"

# a card whose empty task directory placeholder exists still gets its worktree and merges
newproj ph1
addcard "$C1"
mkdir -p "$P/.tasks/$C1"
loop --max-usd 5
t_assert_eq 0 "$RC" "placeholder run: $OUT"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "a card with a placeholder directory ends done"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(sget "$C1" status)" "its state is done"
t_assert_eq yes "$([ -n "$(sget "$C1" merge.to)" ] && echo yes || echo no)" "its merge is recorded"
t_assert_contains "$(report)" "DONE $C1: merged"

# ---------------------------------------------------------------- per-launch stream files

have_zstd() { command -v zstd >/dev/null 2>&1; }
defer_zstd() { echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-cards.sh"; }
# streams <id>: the base names of the launch files of a card in the run directory, one per line
streams() {
  local f
  for f in "$(rundir)"card-"$1".[0-9][0-9][0-9].stdout.jsonl*; do
    [ -e "$f" ] || continue
    printf '%s\n' "${f##*/}"
  done
}
NL=$'\n'

# two launches of one card leave two sealed streams, an earlier launch is never overwritten
mkdir -p "$HOME/.claude/projects/-scratch-night"
printf '{"type":"user","message":"scratch transcript"}\n' >"$HOME/.claude/projects/-scratch-night/session.jsonl"
newproj s1
addcard "$C1" "nodone cost=0.25"
loop --max-usd 5
t_assert_eq 0 "$RC" "first launch exit: $OUT"
t_assert_eq blocked "$(cstatus "$C1")" "the card that did not close its task is blocked"
fl1="$(report | grep "^FAILED $C1:" | head -n 1 || true)"
t_assert_eq yes "$([ -n "$fl1" ] && echo yes || echo no)" "the failed card is reported"
sd="$(rundir)"
if have_zstd; then
  t_assert_eq "card-$C1.001.stdout.jsonl.zst" "$(streams "$C1")" "the first launch is one sealed file"
  s1a="$(zstd -dc -- "$sd/card-$C1.001.stdout.jsonl.zst")"
  t_assert_contains "$s1a" '"total_cost_usd":0.25' "launch 001 holds its own result"
else
  defer_zstd
fi
t_assert_exit 0 env HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" move "$C1" new
printf '%s\n' 'nodone cost=0.5' >"$P/scen/$C1"
loop --max-usd 5
t_assert_eq 0 "$RC" "second launch exit: $OUT"
t_assert_eq blocked "$(cstatus "$C1")" "the card is blocked again after its second launch"
t_assert_eq 2 "$(launches)" "the card was launched twice"
t_assert_eq 2 "$(grep -c "^$C1"$'\t' "$sd/spent.tsv" || true)" "two cost rows for the card"
if have_zstd; then
  t_assert_eq "card-$C1.001.stdout.jsonl.zst${NL}card-$C1.002.stdout.jsonl.zst" "$(streams "$C1")" "two sealed launch files, no plain file"
  t_assert_eq 0 "$(streams "$C1" | grep -c '\.jsonl$' || true)" "no plain launch file is left"
  t_assert_exit 0 zstd -t "$sd/card-$C1.001.stdout.jsonl.zst"
  t_assert_exit 0 zstd -t "$sd/card-$C1.002.stdout.jsonl.zst"
  s1b="$(zstd -dc -- "$sd/card-$C1.002.stdout.jsonl.zst")"
  t_assert_contains "$s1b" '"total_cost_usd":0.5' "launch 002 holds its own result"
  t_assert_eq "$s1a" "$(zstd -dc -- "$sd/card-$C1.001.stdout.jsonl.zst")" "an earlier launch is never overwritten"
else
  defer_zstd
fi

# the sealed streams stay readable after the scratch transcripts are deleted
if have_zstd; then
  case "$HOME" in
    "$work"/*) rm -rf -- "$HOME/.claude/projects" ;;
    *) t_assert_eq scratch-home "$HOME" "HOME is the scratch home" ;;
  esac
  t_assert_eq no "$([ -d "$HOME/.claude/projects" ] && echo yes || echo no)" "the scratch transcripts are gone"
  got="$(
    # shellcheck source=/dev/null
    . "$PLUG/lib/portable.sh"
    # shellcheck source=/dev/null
    . "$PLUG/lib/run-common.sh"
    rc_launch_files "$(rundir)card-$C1"
  )"
  t_assert_eq 2 "$(printf '%s\n' "$got" | grep -c '\.zst$' || true)" "both sealed streams are listed"
  for f in $got; do
    txt="$(
      # shellcheck source=/dev/null
      . "$PLUG/lib/portable.sh"
      # shellcheck source=/dev/null
      . "$PLUG/lib/run-common.sh"
      rc_stream_cat "$f"
    )"
    t_assert_contains "$txt" '"type":"result"' "the stream of ${f##*/} is readable without the transcripts"
  done
else
  defer_zstd
fi

# a launch file that cannot be named blocks the card without a launch
newproj s2
addcard "$C1" nodone
mkdir -p "$P/.night/$(TZ=UTC date +%Y-%m-%d)"
: >"$P/.night/$(TZ=UTC date +%Y-%m-%d)/card-$C1.999.stdout.jsonl"
loop --max-usd 5
t_assert_eq 0 "$RC" "exhausted launch numbers exit: $OUT"
t_assert_eq 0 "$(launches)" "no launch without a launch file"
t_assert_contains "$(report)" "BLOCKED $C1: no launch file could be created"
t_assert_eq blocked "$(cstatus "$C1")" "the card without a launch file is blocked"
t_assert_eq yes "$([ -f "$P/.night/$(TZ=UTC date +%Y-%m-%d)/card-$C1.999.stdout.jsonl" ] && [ ! -s "$P/.night/$(TZ=UTC date +%Y-%m-%d)/card-$C1.999.stdout.jsonl" ] && echo yes || echo no)" "the existing launch 999 file is untouched"

# the stream is sealed on every exit path of a card
# (a) a red smoke run
newproj s4
addcard "$C1" "merge bad"
XENV=("HARNESS_SMOKE_CMD=test ! -e bad.txt")
loop --max-usd 5
XENV=()
t_assert_eq 1 "$RC" "red smoke exit: $OUT"
t_assert_contains "$(report)" "SMOKE $C1: RED"
if have_zstd; then
  t_assert_eq "card-$C1.001.stdout.jsonl.zst" "$(streams "$C1")" "a red smoke run leaves one sealed file"
  t_assert_exit 0 zstd -t "$(rundir)card-$C1.001.stdout.jsonl.zst"
else
  defer_zstd
fi
# (b) a STOP file while the card runs
newproj s5
addcard "$C1" "hang child"
loop_bg --max-usd 5
gstart "$C1"
: >"$(rundir)STOP"
loop_wait
gone=no
if poll_group_gone "$G_PGID"; then gone=yes; fi
if [ "$gone" = no ]; then reap_group "$G_PID" "$G_PGID" "$G_CHILD"; fi
if pid_live "$G_CHILD"; then reap_pid "$G_CHILD"; fi
t_assert_eq 0 "$RC" "STOP file exit: $OUT"
t_assert_contains "$(report)" "STOPPED $C1: a STOP file ended the card"
if have_zstd; then
  t_assert_eq "card-$C1.001.stdout.jsonl.zst" "$(streams "$C1")" "a stopped card leaves one sealed file"
  t_assert_exit 0 zstd -t "$(rundir)card-$C1.001.stdout.jsonl.zst"
else
  defer_zstd
fi
# (c) a refused preflight: nothing is launched and nothing is sealed
newproj s6
addcard "$C1"
printf '12\n' >"$P/pf/$C1.rc"
loop --max-usd 5
t_assert_eq 0 "$RC" "refused preflight exit: $OUT"
t_assert_contains "$(report)" "BLOCKED $C1: preflight refused"
t_assert_eq "" "$(streams "$C1")" "a refused preflight creates no launch file"
t_assert_not_contains "$(report)" "NOTE $C1:" "a refused preflight has no seal note"
# (d) a usage limit
newproj s7
addcard "$C1" limit
loop --max-usd 5
t_assert_eq 20 "$RC" "usage limit exit: $OUT"
lim="$(report | grep "STOPPED $C1: usage limit reached:" | head -n 1 || true)"
t_assert_contains "$lim" "usage limit reached:" "the limit is reported"
t_assert_not_contains "$lim" "no limit line" "the limit line was read before the seal"
if have_zstd; then
  t_assert_eq "card-$C1.001.stdout.jsonl.zst" "$(streams "$C1")" "a usage limit run leaves one sealed file"
  t_assert_exit 0 zstd -t "$(rundir)card-$C1.001.stdout.jsonl.zst"
else
  defer_zstd
fi

# zstd absent: the plain file is kept, a note with the DEFERRED line is reported, the card outcome is unchanged
nozstd="$work/nozstd"
mkdir -p "$nozstd"
printf '%s\n' "$PATH" | tr ':' '\n' | while IFS= read -r d; do
  [ -d "$d" ] || continue
  for e in "$d"/*; do
    [ -f "$e" ] || continue
    [ -x "$e" ] || continue
    n="${e##*/}"
    case "$n" in zstd | unzstd | zstdcat | zstdmt | zstdgrep | zstdless | pzstd) continue ;; esac
    [ -e "$nozstd/$n" ] || ln -s "$e" "$nozstd/$n"
  done
done
hash -r
t_assert_eq "" "$(PATH="$nozstd" command -v zstd || true)" "zstd is not found on the reduced PATH"
newproj s3
addcard "$C1" nodone
XENV=(PATH="$FX/bin:$nozstd")
loop --max-usd 5
XENV=()
t_assert_eq 0 "$RC" "run without zstd exit: $OUT"
t_assert_eq blocked "$(cstatus "$C1")" "the card outcome does not depend on zstd"
t_assert_eq "$fl1" "$(report | grep "^FAILED $C1:" | head -n 1 || true)" "the failure report is the same without zstd"
t_assert_eq yes "$([ -s "$(rundir)card-$C1.001.stdout.jsonl" ] && echo yes || echo no)" "the plain launch file is kept"
t_assert_eq "card-$C1.001.stdout.jsonl" "$(streams "$C1")" "no sealed file without zstd"
t_assert_contains "$(report)" "NOTE $C1: the stream was not sealed, the plain file was kept: DEFERRED (tool-absent:zstd): zstd -q -o "
txt="$(
  # shellcheck source=/dev/null
  . "$PLUG/lib/portable.sh"
  # shellcheck source=/dev/null
  . "$PLUG/lib/run-common.sh"
  rc_stream_cat "$(rundir)card-$C1.001.stdout.jsonl"
)"
t_assert_contains "$txt" '"type":"result"' "the plain stream is readable without zstd"

# ---- A40 night: card loop (clean night, two launches, transcripts deleted, nothing removed)

# The night checker reads the evidence of a fixture night by structure. The refusal of the modes auto, acceptEdits,
# plan, bypassPermissions, manual and default before launch is asserted once by the existing loop over those modes in
# the launch flag cases above; this block adds no duplicate and only shows that every launch carries the flags.
NIGHT="$here/fixtures/night"
CHK="$NIGHT/check-night"
N_RC=0
N_OUT=""
night() {
  N_RC=0
  N_OUT="$(bash "$CHK" "$@" 2>&1)" || N_RC=$?
}
night_green() {
  night "$@"
  t_assert_eq 0 "$N_RC" "checker passes: $*"
  t_assert_contains "$N_OUT" "NIGHT-PASS" "checker prints NIGHT-PASS"
}
night_red() {
  night "${@:2}"
  t_assert_eq 1 "$N_RC" "$1: exit 1"
  t_assert_contains "$N_OUT" "NIGHT-FAIL $1" "$1: named finding"
}

# fake transcripts of the stub live under the scratch home; the stub writes stub-<ID>.jsonl there
NT="$HOME/.claude/projects/-scratch-night"
mkdir -p "$NT"

# a clean night of two cards: streams and argv pass, every launch carries the flags
newproj night-clean
XENV=(STUB_TRANSCRIPT_DIR="$NT")
addcard "$C1" "merge transcript"
addcard "$C2" "merge transcript"
loop --max-usd 5
t_assert_eq 0 "$RC" "clean night exit: $OUT"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1")" "night card 1 is done"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C2")" "night card 2 is done"
t_assert_eq 2 "$(launches)" "the clean night launched two cards"
t_assert_eq yes "$([ -s "$NT/stub-$C1.jsonl" ] && [ -s "$NT/stub-$C2.jsonl" ] && echo yes || echo no)" "the stub wrote its fake transcripts"
night_green streams "$(rundir)"
night_green argv "$P"/argv/*
t_assert_eq "$(launches)" "$(find "$P/argv" -type f | wc -l | tr -d ' ')" "every launch left an argv record"
t_assert_eq "$(launches)" "$(grep -c '^PERMISSION_MODE=dontAsk$' "$P/stub.log" || true)" "every launch ran with --permission-mode dontAsk"
t_assert_eq "$(launches)" "$(grep -c '^PERMISSION_PROMPTS=none$' "$P/stub.log" || true)" "every launch ran with --permission-prompts none"
t_assert_eq 0 "$(grep -c '^SETTINGS=unset$' "$P/stub.log" || true)" "no launch ran without --settings"
for f in "$P"/argv/*; do
  t_assert_exit 0 grep -qx -- --settings "$f"
done

# one card launched twice: two sealed streams, nothing removed or changed by the second launcher step
addcard "$C3" "nodone transcript cost=0.25"
loop --max-usd 5
t_assert_eq 0 "$RC" "first launch of the repeated card: $OUT"
t_assert_eq blocked "$(cstatus "$C3")" "the repeated card is blocked after its first launch"
if have_zstd; then
  night kept snapshot "$(rundir)" "$work/night-cards.snap"
  t_assert_eq 0 "$N_RC" "the stream snapshot is written: $N_OUT"
fi
t_assert_exit 0 env HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" move "$C3" new
printf '%s\n' 'nodone transcript cost=0.5' >"$P/scen/$C3"
loop --max-usd 5
t_assert_eq 0 "$RC" "second launch of the repeated card: $OUT"
t_assert_eq 4 "$(launches)" "the repeated card was launched twice"
if have_zstd; then
  t_assert_eq "card-$C3.001.stdout.jsonl.zst${NL}card-$C3.002.stdout.jsonl.zst" "$(streams "$C3")" "two sealed launch files of the repeated card"
  t_assert_exit 0 zstd -t "$(rundir)card-$C3.001.stdout.jsonl.zst"
  t_assert_exit 0 zstd -t "$(rundir)card-$C3.002.stdout.jsonl.zst"
  night_green kept verify "$(rundir)" "$work/night-cards.snap"
else
  defer_zstd
fi
night_green streams "$(rundir)"
night_green argv "$P"/argv/*

# the sealed streams stay readable and unchanged after the scratch transcripts are deleted
if have_zstd; then
  case "$HOME" in
    "$work"/*) rm -r -- "$HOME/.claude/projects" ;;
    *) t_assert_eq scratch-home "$HOME" "HOME is the scratch home" ;;
  esac
  t_assert_eq no "$([ -d "$HOME/.claude/projects" ] && echo yes || echo no)" "the night transcripts are gone"
  night_green streams "$(rundir)"
  night_green kept verify "$(rundir)" "$work/night-cards.snap"
  for f in "$(rundir)"card-*.stdout.jsonl.zst; do
    t_assert_contains "$(zstd -dc -- "$f")" '"type":"result"' "${f##*/} still holds its result"
  done
else
  defer_zstd
fi

# planted negatives at launcher level: each stub word turns the checker red on that card's stream only
newproj night-planted
addcard "$C1" "denysys"
addcard "$C2" "denyres"
addcard "$C3" "denyclass"
addcard "$C4" "denyunchecked"
loop --max-usd 5
# measured on the shipped loop: a recorded denial parks the card and the run still exits 0
t_assert_eq 0 "$RC" "planted night exit: $OUT"
t_assert_eq 4 "$(launches)" "the planted night launched four cards"
for c in "$C1" "$C2" "$C3" "$C4"; do
  t_assert_eq blocked "$(cstatus "$c")" "the planted card $c is blocked"
done
s_sys="$(rundir)$(streams "$C1" | head -n 1)"
s_res="$(rundir)$(streams "$C2" | head -n 1)"
s_cls="$(rundir)$(streams "$C3" | head -n 1)"
s_unc="$(rundir)$(streams "$C4" | head -n 1)"
night_red streams/system-denied streams "$s_sys"
night_red streams/result-denied streams "$s_res"
t_assert_not_contains "$N_OUT" "streams/system-denied" "a result-only denial is not a system denial"
night_red streams/classifier streams "$s_cls"
night_red streams/unchecked streams "$s_unc"
night_green argv "$P"/argv/*
XENV=()

# ---- A40 night: card stops (STOP file, window end, stuck kill) through the checker

# A card is named by its id in the SURVIVOR lines of report.md and driver.log. The window end of a running card is
# the card timeout driven by the fake clock; the between-cards window check stays covered by the case above.
cprocs() { night procs "$1" "$P/pids/$1" "$(rundir)report.md" "$(rundir)driver.log"; }
# alive_word <pid>: yes while the pid is a live process, else no (an empty pid is never alive)
alive_word() { if pid_live "$1"; then echo yes; else echo no; fi; }

# STOP leg: the group is gone, the detached grandchild is reported as a survivor
newproj night-stop
addcard "$C1" "hang child detach"
loop_bg --max-usd 5
gstart "$C1"
: >"$(rundir)STOP"
loop_wait
cprocs "$C1"
t_assert_eq 0 "$N_RC" "STOP leg: the checker passes: $N_OUT"
t_assert_contains "$N_OUT" "NIGHT-PASS procs" "STOP leg: the group is gone and the detached pid is reported"
# the leg can fail: the same pid files against a log without the SURVIVOR line are red
cp "$P/pids/$C1.leader" "$work/prefix-copy.leader"
cp "$P/pids/$C1.detached" "$work/prefix-copy.detached"
: >"$work/empty.log"
night_red procs/unreported procs "$C1" "$work/prefix-copy" "$work/empty.log"
night_green argv "$P"/argv/*
reap_pid "$G_DET"
reap_group "$G_PID" "$G_PGID" "$G_CHILD"
t_assert_eq no "$(alive_word "$G_DET")" "STOP leg: the detached pid is gone after the reap"
t_assert_eq no "$(alive_word "$G_CHILD")" "STOP leg: the in-group child is gone"
t_assert_eq no "$(alive_word "$G_PID")" "STOP leg: the card leader is gone"

# window-end leg: the card timeout on the fake clock ends the running card and its group
newproj night-window
addcard "$C1" "hang child lateadvance=120"
date +%s >"$P/clock"
XENV=("HARNESS_RUN_CLOCK_FILE=$P/clock" HARNESS_CARD_TIMEOUT_S=60)
loop_bg --max-usd 5
gstart "$C1"
loop_wait
XENV=()
cprocs "$C1"
t_assert_eq 0 "$N_RC" "window leg: the checker passes: $N_OUT"
t_assert_contains "$N_OUT" "NIGHT-PASS procs" "window leg: the group is gone and no survivor is reported"
t_assert_contains "$(report)" "(card-timeout)" "window leg: the card ended through the card timeout"
night_green argv "$P"/argv/*
reap_group "$G_PID" "$G_PGID" "$G_CHILD"
t_assert_eq no "$(alive_word "$G_CHILD")" "window leg: the in-group child is gone"
t_assert_eq no "$(alive_word "$G_PID")" "window leg: the card leader is gone"

# stuck leg: a stuck card is killed with its whole group
newproj night-stuck
addcard "$C1" "hang child lateadvance=120"
date +%s >"$P/clock"
XENV=("HARNESS_RUN_CLOCK_FILE=$P/clock" HARNESS_RUN_STUCK_MIN=1)
loop_bg --max-usd 5
gstart "$C1"
loop_wait
XENV=()
cprocs "$C1"
t_assert_eq 0 "$N_RC" "stuck leg: the checker passes: $N_OUT"
t_assert_contains "$N_OUT" "NIGHT-PASS procs" "stuck leg: the group is gone and no survivor is reported"
t_assert_contains "$(report)" "(stuck)" "stuck leg: the card ended through the stuck kill"
night_green argv "$P"/argv/*
reap_group "$G_PID" "$G_PGID" "$G_CHILD"
t_assert_eq no "$(alive_word "$G_CHILD")" "stuck leg: the in-group child is gone"
t_assert_eq no "$(alive_word "$G_PID")" "stuck leg: the card leader is gone"
XENV=()

# ---------------------------------------------------------------- ending 1: the session preflight refuses a card

# The loop's own preflight passes (the fixture stub), the card session's preflight is refused (stub word
# refused): no turn ran, so the card is blocked with the preflight message and does not count as failed.
# The result grace is long here, so the linger latch never decides these cases.
E1_MSG="harness-doctor: capability file stale (the set of installed tools changed); run /harness:setup"

newproj e1
addcard "$C1" refused
addcard "$C2" refused
addcard "$C3"
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
t_assert_eq 0 "$RC" "ending1: two refused cards do not fail the run: $OUT"
rep="$(report)"
for id in "$C1" "$C2"; do
  t_assert_eq 1 "$(printf '%s\n' "$rep" | grep -cxF -- "BLOCKED $id: the session preflight refused the card: $E1_MSG" || true)" "ending1: the report line of $id"
  t_assert_eq blocked "$(cstatus "$id" || true)" "ending1: $id is blocked"
  t_assert_contains "$(cat "$P/board/cards/$id.md" 2>/dev/null || true)" "night run: the session preflight refused the card: $E1_MSG" "ending1: the board note of $id"
  t_assert_eq 1 "$(grep -c "^launch $id " "$P/stub.log" || true)" "ending1: $id is launched once and not taken again"
done
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C3" || true)" "ending1: the third card is done"
t_assert_not_contains "$rep" "ended without closing the task" "ending1: a refusal is not reported as an unclosed task"
t_assert_not_contains "$rep" "2 consecutive failed cards" "ending1: refusals do not stop the lane"
t_assert_contains "$rep" "LANE 1 ended: done=1 failed=0 blocked=2" "ending1: the lane counts the refusals as blocked"

# the card session gets the same plugin root as the loop
t_assert_eq "PLUGIN_DIR=$PLUGROOT_FX" "$(sed -n 6p "$P/stub.log" || true)" "ending1: the plugin root of the loop is passed with --plugin-dir"

# and the same capability data directory, also when the loop resolved it from HOME
newproj e1home
addcard "$C1" refused
h2="$work/e1-home"
mkdir -p "$h2"
XENV=(HARNESS_HOME= HOME="$h2" HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
t_assert_eq "HARNESS_HOME=$h2/.local/state/harness" "$(grep '^HARNESS_HOME=' "$P/env/$C1.1" 2>/dev/null || true)" "ending1: the data directory of the loop is exported to the card session"

# ---------------------------------------------------------------- ending 5: the process stays alive after its result event

# The grace runs only while the stream is final: the last turn-level event is a result and no background task is
# listed. An unfinished card killed for linger is blocked, not counted as failed and not launched again.
# Except in the first case the grace is long, so a card that exits by itself is never caught by it.
E5_NOTE="night run: the process stayed alive after its result event"
e5_line() { printf 'BLOCKED %s: the process stayed alive after its result event, exit 143; the card is not relaunched' "$1"; }
e5_driver() { cat "$P"/.night/*/driver.log 2>/dev/null || true; }
e5_count() { printf '%s\n' "$(report)" | grep -cxF -- "$(e5_line "$1")" || true; }

# a result with a listed background task does not arm the grace: the second turn merges the card
newproj e5live
addcard "$C1" "merge bglive"
loop --max-usd 5
t_assert_eq 0 "$RC" "ending5: a working session exit: $OUT"
rep="$(report)"
t_assert_eq 1 "$(printf '%s\n' "$rep" | grep -c "^DONE $C1: merged " || true)" "ending5: a session with a live background task is not stopped"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1" || true)" "ending5: the working card is done"
t_assert_not_contains "$rep" "result-linger" "ending5: a working session is not reported as lingering"

# nothing runs, the card is not finished and the process stays alive
newproj e5stay
addcard "$C1" "nodone linger"
XENV=(HARNESS_RUN_RESULT_GRACE_S=10)
loop --max-usd 5
t_assert_eq 0 "$RC" "ending5: a lingering card does not fail the run: $OUT"
rep="$(report)"
t_assert_eq 1 "$(e5_count "$C1")" "ending5: the report line of a lingering card"
t_assert_eq blocked "$(cstatus "$C1" || true)" "ending5: the lingering card is blocked"
t_assert_contains "$(cat "$P/board/cards/$C1.md" 2>/dev/null || true)" "$E5_NOTE" "ending5: the board note"
t_assert_eq 1 "$(grep -c "^launch $C1 " "$P/stub.log" || true)" "ending5: the lingering card is launched once"
t_assert_contains "$rep" "LANE 1 ended: done=0 failed=0 blocked=1" "ending5: a lingering card counts as blocked, not failed"
t_assert_not_contains "$rep" "FAILED $C1" "ending5: a lingering card is not reported as failed"
t_assert_contains "$(e5_driver)" "reason result-linger" "ending5: the driver log names the stop reason"

# a finished card that lingers stays done
newproj e5done
addcard "$C1" "merge linger"
XENV=(HARNESS_RUN_RESULT_GRACE_S=10)
loop --max-usd 5
rep="$(report)"
t_assert_eq 1 "$(printf '%s\n' "$rep" | grep -c "^DONE $C1: merged " || true)" "ending5: a finished lingering card stays done"
t_assert_not_contains "$rep" "BLOCKED $C1" "ending5: a finished lingering card is not blocked"
t_assert_contains "$(e5_driver)" "reason result-linger" "ending5: the finished card was stopped for linger"

# two lingering cards in a row do not stop the lane
newproj e5two
addcard "$C1" "nodone linger"
addcard "$C2" "nodone linger"
addcard "$C3"
XENV=(HARNESS_RUN_RESULT_GRACE_S=10)
loop --max-usd 5
rep="$(report)"
t_assert_eq 1 "$(e5_count "$C1")" "ending5: the report line of the first of two lingering cards"
t_assert_eq 1 "$(e5_count "$C2")" "ending5: the report line of the second of two lingering cards"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C3" || true)" "ending5: the third card runs and is done"
t_assert_not_contains "$rep" "2 consecutive failed cards" "ending5: lingering cards do not stop the lane"
t_assert_contains "$rep" "LANE 1 ended: done=1 failed=0 blocked=2" "ending5: the lane counts both as blocked"

# a lingering card between two failed cards neither raises nor resets the counter
newproj e5count
addcard "$C1" fail
addcard "$C2" "nodone linger"
addcard "$C3" fail
addcard "$C4"
XENV=(HARNESS_RUN_RESULT_GRACE_S=10)
loop --max-usd 5
rep="$(report)"
t_assert_eq 1 "$RC" "ending5: two failed cards around a lingering one stop the lane: $OUT"
t_assert_eq 1 "$(e5_count "$C2")" "ending5: the lingering card between two failures has its own line"
t_assert_eq yes "$(launched "$C3")" "ending5: the lingering card does not raise the failed counter"
t_assert_contains "$rep" "2 consecutive failed cards" "ending5: the lingering card does not reset the failed counter"
t_assert_eq no "$(launched "$C4")" "ending5: no card is launched after the stop"
t_assert_contains "$rep" "LANE 1 ended: done=0 failed=2 blocked=1" "ending5: two failed and one blocked"

# a listed background task that never ends is bounded by the stuck timer and reported as linger
newproj e5hang
addcard "$C1" "bghang lateadvance=120"
date +%s >"$P/clock"
XENV=("HARNESS_RUN_CLOCK_FILE=$P/clock" HARNESS_RUN_STUCK_MIN=1 HARNESS_RUN_RESULT_GRACE_S=10)
loop --max-usd 5
XENV=()
t_assert_eq 1 "$(e5_count "$C1")" "ending5: a silent session after a result gets the linger line"
t_assert_contains "$(e5_driver)" "reason result-linger" "ending5: the stuck timer after a closed turn names linger"
t_assert_eq blocked "$(cstatus "$C1" || true)" "ending5: the silent card is blocked"

# ---------------------------------------------------------------- ending 2: the turn ends while work is still running

# The stub word cut ends a turn with a killed task and no merge; the loop continues that session with --resume, at
# most HARNESS_RUN_RESUME_MAX times. The result grace is long, so the linger latch never decides these cases.
e2_resume() { printf 'RESUME %s: the session ended its turn with work still running; continuing the same session (%s of %s)' "$1" "$2" "$3"; }
e2_failed() { printf 'FAILED %s: work was still running when the session ended, after %s continuation(s), exit 0' "$1" "$2"; }
# e2_count <line>: how often the exact line is in the report; e2_resumes: the number of RESUME lines
e2_count() { printf '%s\n' "$(report)" | grep -cxF -- "$1" || true; }
e2_resumes() { printf '%s\n' "$(report)" | grep -c '^RESUME ' || true; }
# e2_launches <id>: how often the stub was launched for the card
e2_launches() { grep -c "^launch $1 " "$P/stub.log" 2>/dev/null || true; }
# e2_spent <id>: one cost with two decimals for every spent.tsv row of the card
e2_spent() { awk -F'\t' -v id="$1" '$1 == id { printf "%.2f\n", $2 }' "$P"/.night/*/spent.tsv 2>/dev/null || true; }
e2_driver() { cat "$P"/.night/*/driver.log 2>/dev/null || true; }
e2_argv() { cat "$P/argv/$1" 2>/dev/null || true; }

# a cut turn is continued in the same session, the card finishes and its cost is counted once
newproj e2resume
addcard "$C1" "merge cut resumecost=0.40"
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
t_assert_eq 0 "$RC" "ending2: a resumed card does not fail the run: $OUT"
rep="$(report)"
t_assert_eq 1 "$(e2_count "$(e2_resume "$C1" 1 2)")" "ending2: the continuation line"
t_assert_eq 1 "$(e2_resumes)" "ending2: exactly one continuation"
t_assert_eq 1 "$(printf '%s\n' "$rep" | grep -c "^DONE $C1: merged " || true)" "ending2: the continued card is done"
t_assert_eq 2 "$(e2_launches "$C1")" "ending2: two launches"
t_assert_eq "RESUME=none" "$(grep '^RESUME=' "$P/env/$C1.1" 2>/dev/null || true)" "ending2: the first launch has no --resume"
t_assert_eq "RESUME=sess-cards-1" "$(grep '^RESUME=' "$P/env/$C1.2" 2>/dev/null || true)" "ending2: the second launch resumes the session"
e2_second="$(e2_argv "$C1.2")"
for a in --resume sess-cards-1 --plugin-dir --model --settings --add-dir --permission-prompts --permission-mode --output-format; do
  t_assert_eq 1 "$(printf '%s\n' "$e2_second" | grep -cxF -- "$a" || true)" "ending2: the resume argv holds $a"
done
t_assert_eq "/harness:run-card $C1 --unattended" "$(printf '%s\n' "$e2_second" | sed -n 2p)" "ending2: the resume carries the same prompt"
t_assert_eq "$(e2_argv "$C1.1")" "$(printf '%s\n' "$e2_second" | sed '3,4d')" "ending2: apart from --resume the argv is that of the first launch"
t_assert_eq "0.40" "$(e2_spent "$C1")" "ending2: one spent row holds the cumulative cost"
t_assert_eq 2 "$(e2_driver | grep -c " launch card $C1\$" || true)" "ending2: every launch is logged"
t_assert_eq 2 "$(e2_driver | grep -c " card $C1 ended: " || true)" "ending2: every launch has its ended line"
t_assert_eq 1 "$(e2_driver | grep -c " card $C1 ended: exit 0, class failed\$" || true)" "ending2: the cut launch ended as failed"
if have_zstd; then
  t_assert_eq "card-$C1.001.stdout.jsonl.zst${NL}card-$C1.002.stdout.jsonl.zst" "$(streams "$C1")" "ending2: both launch streams are sealed"
else
  defer_zstd
fi

# a card that is cut on every launch is continued the set number of times and then fails with its own line
newproj e2always
addcard "$C1" cutalways
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
rep="$(report)"
t_assert_eq 3 "$(e2_launches "$C1")" "ending2: the default is two continuations"
t_assert_eq 1 "$(e2_count "$(e2_resume "$C1" 1 2)")" "ending2: the first continuation line"
t_assert_eq 1 "$(e2_count "$(e2_resume "$C1" 2 2)")" "ending2: the second continuation line"
t_assert_eq 2 "$(e2_resumes)" "ending2: no third continuation"
t_assert_eq 1 "$(e2_count "$(e2_failed "$C1" 2)")" "ending2: the failed line after the last continuation"
t_assert_not_contains "$rep" "ended without closing the task" "ending2: cut work is not reported as an unclosed task"
t_assert_eq blocked "$(cstatus "$C1" || true)" "ending2: the card is blocked"
t_assert_contains "$rep" "LANE 1 ended: done=0 failed=1 blocked=0" "ending2: the card counts as failed once"
t_assert_eq "0.25" "$(e2_spent "$C1")" "ending2: the cost of three launches is counted once"

# the setting: 0 continues nothing, 1 continues once, anything else is refused
newproj e2max0
addcard "$C1" cutalways
XENV=(HARNESS_RUN_RESULT_GRACE_S=30 HARNESS_RUN_RESUME_MAX=0)
loop --max-usd 5
t_assert_eq 1 "$(e2_launches "$C1")" "ending2: a maximum of 0 launches once"
t_assert_eq 0 "$(e2_resumes)" "ending2: a maximum of 0 reports no continuation"
t_assert_eq 1 "$(e2_count "$(e2_failed "$C1" 0)")" "ending2: a maximum of 0 names zero continuations"

newproj e2max1
addcard "$C1" cutalways
XENV=(HARNESS_RUN_RESULT_GRACE_S=30 HARNESS_RUN_RESUME_MAX=1)
loop --max-usd 5
t_assert_eq 2 "$(e2_launches "$C1")" "ending2: a maximum of 1 launches twice"
t_assert_eq 1 "$(e2_count "$(e2_resume "$C1" 1 1)")" "ending2: a maximum of 1 reports one continuation"
t_assert_eq 1 "$(e2_count "$(e2_failed "$C1" 1)")" "ending2: a maximum of 1 names one continuation"

newproj e2maxbad
addcard "$C1" cutalways
XENV=(HARNESS_RUN_RESULT_GRACE_S=30 HARNESS_RUN_RESUME_MAX=abc)
loop --max-usd 5
t_assert_eq 2 "$RC" "ending2: a maximum that is not a whole number is refused: $OUT"
t_assert_eq 0 "$(launches)" "ending2: a refused setting launches nothing"

# a continuation that the launch check refuses stops the run; the cost spent so far is still counted
newproj e2refused
addcard "$C1" "cut unpin"
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
t_assert_eq 1 "$RC" "ending2: a refused continuation stops the run: $OUT"
t_assert_eq 1 "$(e2_launches "$C1")" "ending2: the refused continuation starts no process"
t_assert_contains "$(report)" "STOPPED $C1: launch refused" "ending2: the refusal is reported"
t_assert_eq "0.25" "$(e2_spent "$C1")" "ending2: the cost before the refusal is counted"

# never resumed: a parked card, a card without cut work, and a card whose cost reached the cap
newproj e2parked
addcard "$C1" "cut parked"
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
t_assert_eq 1 "$(e2_launches "$C1")" "ending2: a parked card is not continued"
t_assert_eq 0 "$(e2_resumes)" "ending2: a parked card reports no continuation"
t_assert_eq 1 "$(printf '%s\n' "$(report)" | grep -c "^BLOCKED $C1: " || true)" "ending2: a parked card stays blocked"

newproj e2nodone
addcard "$C1" nodone
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
t_assert_eq 1 "$(e2_launches "$C1")" "ending2: a turn with no cut work is not continued"
t_assert_eq 0 "$(e2_resumes)" "ending2: a turn with no cut work reports no continuation"
t_assert_eq 1 "$(e2_count "FAILED $C1: the card ended without closing the task or recording a merge")" "ending2: a turn with no cut work keeps the existing line"

newproj e2cap
addcard "$C1" cutalways
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 0.2
t_assert_eq 1 "$(e2_launches "$C1")" "ending2: no continuation once the cap is reached"
t_assert_eq 0 "$(e2_resumes)" "ending2: the cap reports no continuation"
XENV=()

# ---------------------------------------------------------------- ending 3: the card is parked at an owner gate

# An owner gate is new PARKED.md text without a question or denial record (stub word gatepark) or a board card the
# session itself moved to blocked (gateboard). The card is blocked, never failed, and does not count as a
# consecutive failure. The result grace is long, so the linger latch never decides these cases.
e3_line() { printf 'BLOCKED %s: parked at an owner gate; the run continues' "$1"; }
e3_question() { printf 'BLOCKED %s: a blocking question went to the inbox; the run continues' "$1"; }
e3_count() { printf '%s\n' "$(report)" | grep -cxF -- "$1" || true; }
e3_card() { cat "$P/board/cards/$1.md" 2>/dev/null || true; }
E3_NOTE="night run: parked at an owner gate"

newproj e3gate
addcard "$C1" gatepark
addcard "$C2" gateboard
addcard "$C3"
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
t_assert_eq 0 "$RC" "ending3: two gated cards do not fail the run: $OUT"
rep="$(report)"
for id in "$C1" "$C2"; do
  t_assert_eq 1 "$(e3_count "$(e3_line "$id")")" "ending3: the report line of $id"
  t_assert_eq 0 "$(e3_count "$(e3_question "$id")")" "ending3: $id is not reported as a blocking question"
  t_assert_eq blocked "$(cstatus "$id" || true)" "ending3: $id is blocked"
  t_assert_not_contains "$rep" "FAILED $id:" "ending3: $id is not reported as failed"
  t_assert_eq 1 "$(grep -c "^launch $id " "$P/stub.log" || true)" "ending3: $id is launched once"
done
t_assert_contains "$(e3_card "$C1")" "$E3_NOTE" "ending3: the board note of a gate seen in PARKED.md"
t_assert_not_contains "$(e3_card "$C2")" "$E3_NOTE" "ending3: a card the session already blocked is not moved again"
t_assert_eq no "$([ -e "$P/.tasks/$C2/execution/unattended/PARKED.md" ] && echo yes || echo no)" "ending3: the board gate writes no PARKED.md"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C3" || true)" "ending3: the third card runs and is done"
t_assert_not_contains "$rep" "2 consecutive failed cards" "ending3: gated cards do not stop the lane"
t_assert_contains "$rep" "LANE 1 ended: done=1 failed=0 blocked=2" "ending3: the lane counts the gated cards as blocked"

# only the text this launch added decides: an older question does not turn a new gate into a question
newproj e3old
addcard "$C1" gatepark
mkdir -p "$P/.tasks/$C1/execution/unattended"
printf 'inbox %s-Q1\n' "$C1" >"$P/.tasks/$C1/execution/unattended/PARKED.md"
XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
loop --max-usd 5
t_assert_eq 1 "$(e3_count "$(e3_line "$C1")")" "ending3: an older question does not name a new gate"

# negative: a question and a permission denial keep the blocking-question line
for w in parked denycurl; do
  newproj "e3$w"
  addcard "$C1" "$w"
  XENV=(HARNESS_RUN_RESULT_GRACE_S=30)
  loop --max-usd 5
  t_assert_eq 1 "$(e3_count "$(e3_question "$C1")")" "ending3: a $w card keeps the blocking-question line"
  t_assert_eq 0 "$(e3_count "$(e3_line "$C1")")" "ending3: a $w card has no owner-gate line"
done
XENV=()

# ---------------------------------------------------------------- ending 4: an already merged card

# A card whose state.json says done with a recorded, not reverted merge, still unfinished on the board, is finished
# from that record: no preflight and no launch. The smoke run happens only while main HEAD is the recorded merge.
E4_TO=""
E4_FROM=""
# e4_card <name>: project <name> with card C1 merged and marked done, still in testing on the board
e4_card() {
  local st f
  newproj "$1"
  addcard "$C1"
  mktask "$C1"
  commit_in "$P/.worktrees/$C1" "card-$C1.txt" one "$C1: work"
  domerge "$C1"
  t_assert_eq 0 "$MRC" "ending4: the fixture merge of $1: $MOUT"
  f="$P/.tasks/$C1/state.json"
  jq '.status = "done"' "$f" >"$f.tmp"
  mv "$f.tmp" "$f"
  for st in planning critique implementation testing; do
    t_assert_exit 0 env HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" move "$C1" "$st"
  done
  E4_FROM="$(sget "$C1" merge.from)"
  E4_TO="$(sget "$C1" merge.to)"
}
e4_line() { printf 'DONE %s: already merged %s..%s; finished from the recorded state with no session' "$1" "$E4_FROM" "$E4_TO"; }
e4_count() { printf '%s\n' "$(report)" | grep -cxF -- "$1" || true; }
e4_preflights() { if [ -f "$P/pf.log" ]; then grep -c -- "--task $1 " "$P/pf.log" || true; else echo 0; fi; }
e4_done() { cat "$P"/.night/*/done.txt 2>/dev/null || true; }
e4_lock() { if [ -d "$P/.git/harness/locks/merge.lock" ]; then echo yes; else echo no; fi; }
E4_MOVED="SMOKE $C1: skipped (the main branch moved past the recorded merge)"

# no smoke command: finished with no session, the worktree stays
e4_card e4plain
loop --max-usd 5
t_assert_eq 0 "$RC" "ending4: an already merged card exit: $OUT"
t_assert_eq 1 "$(e4_count "$(e4_line "$C1")")" "ending4: the report line of an already merged card"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1" || true)" "ending4: the board card is done"
t_assert_eq 0 "$(launches)" "ending4: an already merged card is not launched"
t_assert_eq 0 "$(e4_preflights "$C1")" "ending4: an already merged card is not preflighted"
t_assert_eq "$C1" "$(e4_done)" "ending4: done.txt holds the card"
t_assert_eq 1 "$(e4_count "SMOKE $C1: skipped (HARNESS_SMOKE_CMD is not set)")" "ending4: the existing skip line"
t_assert_eq yes "$(wtdir "$C1")" "ending4: the worktree stays without a smoke run"
t_assert_contains "$(report)" "LANE 1 ended: done=1 failed=0 blocked=0" "ending4: the lane counts the card as done"
t_assert_eq no "$(e4_lock)" "ending4: the merge lock is released"

# main is still at the recorded merge: exactly one smoke run, then the cleanup of a green run
e4_card e4smoke
XENV=("HARNESS_SMOKE_CMD=printf x >>smoke-count.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "ending4: a green recovery smoke run exit: $OUT"
t_assert_eq x "$(cat "$P/smoke-count.txt" 2>/dev/null || true)" "ending4: the smoke command ran exactly once"
t_assert_eq 1 "$(e4_count "SMOKE $C1: green (log smoke-$C1.log)")" "ending4: the green smoke line"
t_assert_eq 1 "$(e4_count "$(e4_line "$C1")")" "ending4: the report line after a green smoke run"
t_assert_eq no "$(wtdir "$C1")" "ending4: the worktree is removed after a green smoke run"
t_assert_eq 0 "$(launches)" "ending4: the smoke run needs no session"
t_assert_eq no "$(e4_lock)" "ending4: the merge lock is released after the smoke run"

# main moved past the merge: the smoke command is not run, the card is finished all the same
e4_card e4moved
commit_in "$P" later.txt later "main moves on"
XENV=("HARNESS_SMOKE_CMD=printf x >>smoke-count.txt")
loop --max-usd 5
t_assert_eq 0 "$RC" "ending4: a moved main branch exit: $OUT"
t_assert_eq no "$(isfile "$P/smoke-count.txt")" "ending4: no smoke run on a main branch that moved"
t_assert_eq 1 "$(e4_count "$E4_MOVED")" "ending4: the moved-past line"
t_assert_eq 1 "$(e4_count "$(e4_line "$C1")")" "ending4: the report line after a skipped smoke run"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(cstatus "$C1" || true)" "ending4: the card on a moved main branch is done"
t_assert_eq yes "$(wtdir "$C1")" "ending4: the worktree stays when the smoke run was skipped"
t_assert_eq 0 "$(launches)" "ending4: a moved main branch needs no session"

# a red smoke run does what it does after a session: revert, blocked, the run stops
e4_card e4red
addcard "$C2"
XENV=("HARNESS_SMOKE_CMD=exit 1")
loop --max-usd 5
t_assert_eq 1 "$RC" "ending4: a red recovery smoke run exit: $OUT"
t_assert_contains "$(report)" "REVERT $C1: done" "ending4: the merge is reverted"
t_assert_eq blocked "$(cstatus "$C1" || true)" "ending4: the red card is blocked"
t_assert_contains "$(cat "$P/board/cards/$C1.md" 2>/dev/null || true)" "night run: smoke red, the merge was reverted" "ending4: the board note of a red card"
t_assert_eq no "$(launched "$C2")" "ending4: a second ready card is not launched"
t_assert_eq 0 "$(launches)" "ending4: nothing is launched on a red recovery"
t_assert_not_contains "$(report)" "already merged" "ending4: a reverted card is not reported as done"
t_assert_contains "$(report)" "LANE 1 ended: done=0 failed=0 blocked=0 smoke_red=1" "ending4: the lane counts the red smoke run"
t_assert_eq no "$(e4_lock)" "ending4: the merge lock is released after the revert"

# the merge lock is held elsewhere: the card is left as it is, with no session
e4_card e4lock
/bin/sleep 120 &
e4_holder=$!
mkdir -p "$P/.git/harness/locks/merge.lock"
printf '%s\n' "$e4_holder" >"$P/.git/harness/locks/merge.lock/pid"
XENV=(HARNESS_MERGE_LOCK_TIMEOUT=1)
loop --max-usd 5
t_assert_eq 0 "$RC" "ending4: a held merge lock exit: $OUT"
t_assert_eq 1 "$(e4_count "NOTE $C1: the merge lock was not obtained; the merged card is left unfinished")" "ending4: the lock note"
t_assert_eq testing "$(cstatus "$C1" || true)" "ending4: the board card is unchanged without the lock"
t_assert_eq 0 "$(launches)" "ending4: a held lock launches nothing"
t_assert_eq "$e4_holder" "$(cat "$P/.git/harness/locks/merge.lock/pid" 2>/dev/null || true)" "ending4: the lock of the other holder stays"
kill "$e4_holder" 2>/dev/null || true
wait "$e4_holder" 2>/dev/null || true

# negative: a reverted merge is not recovered, the card is launched again
e4_card e4reverted
git -C "$P" revert -m 1 --no-edit "$E4_TO" >/dev/null
t_assert_contains "$(git -C "$P" log -1 --format=%B)" "This reverts commit $E4_TO" "ending4: the default revert message names the merge"
printf 'nodone\n' >"$P/scen/$C1"
XENV=()
loop --max-usd 5
t_assert_eq 1 "$(launches)" "ending4: a reverted card is launched"
t_assert_not_contains "$(report)" "already merged" "ending4: a reverted card is not finished from the record"
XENV=()

# ---------------------------------------------------------------- the merge lock wait of a card

# The merge of a card runs in the git helper that the loop starts, so a post-merge hook of the scratch project sees
# the wait that this merge used.
recwait() {
  cat >"$P/.git/hooks/post-merge" <<'HOOK'
#!/bin/sh
printf '%s\n' "${HARNESS_MERGE_LOCK_TIMEOUT-unset}" >>merge-wait
HOOK
  chmod +x "$P/.git/hooks/post-merge"
}
seen_wait() { cat "$P/merge-wait" 2>/dev/null || true; }
# above_lanes VALUE: yes for a whole number above two smoke runs of 7200 s, the hold of the two other lanes of three
above_lanes() {
  case "$1" in '' | *[!0-9]*) echo no; return 0 ;; esac
  if [ "$1" -gt 14400 ]; then echo yes; else echo no; fi
}

newproj mw1
addcard "$C1"
recwait
XENV=(HARNESS_SMOKE_CMD=true HARNESS_SMOKE_TIMEOUT_S=7200)
loop --max-usd 5 --lanes 3
t_assert_eq 0 "$RC" "wait: the run with a smoke command exit: $OUT"
t_assert_eq yes "$(above_lanes "$(seen_wait)")" "wait: the merge of a card waits longer than the smoke runs of the other lanes"

newproj mw2
addcard "$C1"
recwait
XENV=(HARNESS_SMOKE_CMD=true HARNESS_SMOKE_TIMEOUT_S=7200 HARNESS_MERGE_LOCK_TIMEOUT=77)
loop --max-usd 5 --lanes 3
t_assert_eq 0 "$RC" "wait: the run with an owner value exit: $OUT"
t_assert_eq 77 "$(seen_wait)" "wait: the merge wait of the owner is kept"

newproj mw3
addcard "$C1"
recwait
XENV=()
loop --max-usd 5 --lanes 3
t_assert_eq 0 "$RC" "wait: the run without a smoke command exit: $OUT"
t_assert_eq unset "$(seen_wait)" "wait: without a smoke command the loop sets no merge wait"

# a recovery waits for the lock in the lane itself; the smoke command shows the value of that environment
e4_card mw4
# shellcheck disable=SC2016 # the smoke shell expands the variable, not this one
XENV=('HARNESS_SMOKE_CMD=printf %s "${HARNESS_MERGE_LOCK_TIMEOUT-unset}" >recovery-wait' HARNESS_SMOKE_TIMEOUT_S=7200)
loop --max-usd 5 --lanes 3
t_assert_eq 0 "$RC" "wait: the recovery run exit: $OUT"
t_assert_eq yes "$(above_lanes "$(cat "$P/recovery-wait" 2>/dev/null || true)")" "wait: recovery waits longer than the smoke runs of the other lanes"
XENV=()

# ---------------------------------------------------------------- unexplained commits on main

# A commit on main that no recorded merge explains: the card is parked (not failed), the commits are reported, nothing
# more is merged or pushed, every lane stops with exit 1 and main stays where it is. A smoke command or hook that
# writes git state checks first that it runs in the scratch repository.
STRAY_SAID="main is not where the loop left it"
STRAY_ACCEPT="update-ref refs/harness/loop/main refs/heads/main"
# shellcheck disable=SC2016 # the smoke shell expands the guard, not this one
STRAY_GUARD='test "$(git rev-parse --show-toplevel)" = "$(pwd -P)" &&'
stray_refs() { git -C "$P" for-each-ref --format='%(refname)' refs/harness/loop || true; }
stray_record() { git -C "$P" rev-parse --verify --quiet refs/harness/loop/main || true; }
stray_remote() { git -C "$work/${P##*/}-remote.git" rev-parse --verify --quiet main || true; }
stray_short() { git -C "$P" log -1 --format=%h main || true; }
stray_tip() { git -C "$P" log -1 --format=%s main || true; }
stray_count() { report | grep -cF -- "$1" || true; }
stray_status() { cstatus "$1" || true; }
stray_file() { if [ -e "$1" ]; then echo yes; else echo no; fi; }
# stray_hook: installs the pre-push hook of the scratch project from stdin
stray_hook() {
  cat >"$P/.git/hooks/pre-push"
  chmod +x "$P/.git/hooks/pre-push"
}

# the session commits on main and then asks for its merge
newproj stray1 remote
addcard "$C1" "merge straybefore"
addcard "$C2"
stray_start="$(head_of main || true)"
stray_pushed="$(stray_remote)"
XENV=(HARNESS_PUSH=1)
loop --max-usd 5
t_assert_eq 1 "$RC" "stray before the merge: exit: $OUT"
t_assert_eq "stray commit before the merge" "$(stray_tip)" "stray before the merge: main stays at the stray commit"
t_assert_eq 0 "$(git -C "$P" rev-list --merges --count main || true)" "stray before the merge: no merge commit on main"
t_assert_eq "$stray_pushed" "$(stray_remote)" "stray before the merge: the remote is unchanged"
t_assert_contains "$(report)" "STRAY main: $(stray_short) stray commit before the merge" "stray before the merge: id and subject"
t_assert_contains "$(report)" "$STRAY_SAID" "stray before the merge: the cause"
t_assert_contains "$(report)" "$STRAY_ACCEPT" "stray before the merge: the accept command"
t_assert_contains "$(report)" "LANE 1 ended: done=0 failed=0 blocked=1" "stray before the merge: parked, not failed"
t_assert_eq blocked "$(stray_status "$C1")" "stray before the merge: the card is blocked"
t_assert_eq no "$(launched "$C2")" "stray before the merge: the second card is not launched"
t_assert_eq "$stray_start" "$(stray_record)" "stray before the merge: the record stays at the start commit"
t_assert_eq 1 "$(stray_count "STRAY main: $(stray_short)")" "stray before the merge: the commits are printed once"
t_assert_contains "$(cat "$(rundir)card-$C1".*.git.log 2>/dev/null || true)" "merge exit=4" "stray before the merge: the merge is refused"

# the next run starts nothing until the owner accepts the commits
stray_launches="$(launches)"
loop --max-usd 5
t_assert_eq 1 "$RC" "stray restart: exit while the record differs: $OUT"
t_assert_eq "$stray_launches" "$(launches)" "stray restart: nothing is launched"
t_assert_contains "$(report)" "no lane is started" "stray restart: the start is refused"
git -C "$P" update-ref refs/harness/loop/main refs/heads/main || true
loop --max-usd 5
t_assert_eq 0 "$RC" "stray restart: exit after the accept command: $OUT"
# shellcheck disable=SC1010 # done is a status value, not the keyword
t_assert_eq done "$(stray_status "$C2")" "stray restart: the second card is done"
t_assert_eq "$(head_of main || true)" "$(stray_remote)" "stray restart: the remote equals main"
t_assert_eq "" "$(stray_refs)" "stray restart: no record ref is left"

# the smoke command commits on main and is green
newproj stray2 remote
addcard "$C1"
addcard "$C2"
stray_pushed="$(stray_remote)"
XENV=(HARNESS_PUSH=1 "HARNESS_SMOKE_CMD=$STRAY_GUARD git commit -q --allow-empty -m 'stray commit before the push'")
loop --max-usd 5
t_assert_eq 1 "$RC" "stray before the push: exit: $OUT"
t_assert_eq "stray commit before the push" "$(stray_tip)" "stray before the push: main stays at the stray commit"
t_assert_eq 0 "$(git -C "$P" log --format=%s main | grep -c '^Revert' || true)" "stray before the push: nothing is reverted"
t_assert_eq "$stray_pushed" "$(stray_remote)" "stray before the push: the remote is unchanged"
t_assert_contains "$(report)" "STRAY main: $(stray_short) stray commit before the push" "stray before the push: id and subject"
t_assert_eq blocked "$(stray_status "$C1")" "stray before the push: the card is blocked"
t_assert_eq no "$(launched "$C2")" "stray before the push: the second card is not launched"

# the session commits on main after its merge: the smoke command must not run it
newproj stray3 remote
addcard "$C1" "merge strayafter"
stray_pushed="$(stray_remote)"
XENV=(HARNESS_PUSH=1 'HARNESS_SMOKE_CMD=printf x >>smoke-count.txt')
loop --max-usd 5
t_assert_eq 1 "$RC" "stray after the merge: exit: $OUT"
t_assert_eq no "$(stray_file "$P/smoke-count.txt")" "stray after the merge: no smoke run"
t_assert_eq "$stray_pushed" "$(stray_remote)" "stray after the merge: the remote is unchanged"
t_assert_contains "$(report)" "stray commit after the merge" "stray after the merge: the subject"
t_assert_eq blocked "$(stray_status "$C1")" "stray after the merge: the card is blocked"

# a record that disappears is a difference, and it is not created again
newproj stray4 remote
addcard "$C1"
stray_pushed="$(stray_remote)"
XENV=(HARNESS_PUSH=1 "HARNESS_SMOKE_CMD=$STRAY_GUARD git update-ref -d refs/harness/loop/main")
loop --max-usd 5
t_assert_eq 1 "$RC" "stray record lost: exit: $OUT"
t_assert_eq "$stray_pushed" "$(stray_remote)" "stray record lost: the remote is unchanged"
t_assert_contains "$(report)" "is missing" "stray record lost: the cause"
t_assert_eq blocked "$(stray_status "$C1")" "stray record lost: the card is blocked"

# a merged card left unfinished: the recovery smoke run commits on main
newproj stray5 remote
addcard "$C1"
mktask "$C1"
commit_in "$P/.worktrees/$C1" "card-$C1.txt" one "$C1: work"
domerge "$C1"
t_assert_eq 0 "$MRC" "stray in recovery: the fixture merge: $MOUT"
stray_state="$P/.tasks/$C1/state.json"
jq '.status = "done"' "$stray_state" >"$stray_state.tmp"
mv "$stray_state.tmp" "$stray_state"
for stray_st in planning critique implementation testing; do
  t_assert_eq 0 "$(HARNESS_PROJECT_ROOT="$P" "$PBIN/harness-board" move "$C1" "$stray_st" >/dev/null 2>&1 && echo 0 || echo 1)" "stray in recovery: the board move to $stray_st"
done
stray_pushed="$(stray_remote)"
XENV=(HARNESS_PUSH=1 "HARNESS_SMOKE_CMD=$STRAY_GUARD git commit -q --allow-empty -m 'stray commit in recovery'")
loop --max-usd 5
t_assert_eq 1 "$RC" "stray in recovery: exit: $OUT"
t_assert_eq 0 "$(launches)" "stray in recovery: nothing is launched"
t_assert_eq blocked "$(stray_status "$C1")" "stray in recovery: the card is blocked"
t_assert_contains "$(report)" "STRAY main: $(stray_short) stray commit in recovery" "stray in recovery: id and subject"
t_assert_eq "$stray_pushed" "$(stray_remote)" "stray in recovery: the remote is unchanged"

# the revert of a red smoke run moves the record: it is not a stray commit
newproj stray6
addcard "$C1" "merge bad"
XENV=('HARNESS_SMOKE_CMD=test ! -e bad.txt')
loop --max-usd 5
t_assert_eq 1 "$RC" "stray revert: exit: $OUT"
t_assert_contains "$(report)" "REVERT $C1: done" "stray revert: the merge is reverted"
t_assert_eq 0 "$(stray_count "$STRAY_SAID")" "stray revert: the revert is no stray commit"
t_assert_eq "" "$(stray_refs)" "stray revert: no record ref is left"

# two lanes merge and push without a false finding
newproj stray7 remote
addcard "$C1"
addcard "$C2"
addcard "$C3"
addcard "$C4"
XENV=(HARNESS_PUSH=1 HARNESS_SMOKE_CMD=true)
loop --max-usd 10 --lanes 2
t_assert_eq 0 "$RC" "stray two lanes: exit: $OUT"
t_assert_eq 4 "$(git -C "$P" rev-list --merges --count main || true)" "stray two lanes: four merge commits"
t_assert_eq "$(head_of main || true)" "$(stray_remote)" "stray two lanes: the remote equals main"
t_assert_eq 0 "$(stray_count "$STRAY_SAID")" "stray two lanes: no finding"
t_assert_eq "" "$(stray_refs)" "stray two lanes: no record ref is left"
t_assert_eq no "$(stray_file "$P/.git/harness/locks/merge.lock")" "stray two lanes: the merge lock is released"

# a clean run pushes while the loop holds the merge lock and leaves no record
newproj stray8 remote
addcard "$C1"
stray_hook <<'HOOK'
#!/bin/sh
unset GIT_DIR GIT_WORK_TREE
if [ -d .git/harness/locks/merge.lock ]; then echo held >>push-lock; else echo free >>push-lock; fi
HOOK
XENV=(HARNESS_PUSH=1)
loop --max-usd 5
t_assert_eq 0 "$RC" "stray none: exit: $OUT"
t_assert_eq "$(head_of main || true)" "$(stray_remote)" "stray none: the remote equals main"
t_assert_eq held "$(cat "$P/push-lock" 2>/dev/null || true)" "stray none: the push holds the merge lock"
t_assert_eq "" "$(stray_refs)" "stray none: no record ref is left"

# a commit that lands between the second check and the push: the push is refused and the card parked. The scratch
# prune runs in that window, so a plugin copy commits from its harness-state.
mkdir -p "$work/stray-plug"
cp -R "$PLUG/." "$work/stray-plug/"
cat >"$work/stray-plug/bin/harness-state" <<'STATESTUB'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = prune ] && [ "$(git -C "${STUB_ROOT:?}" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "${STUB_ROOT:?}" && pwd -P)" ]; then
  git -C "$STUB_ROOT" commit -q --allow-empty -m "stray commit at the push" || true
fi
exec "${STUB_REAL_STATE:?}" "$@"
STATESTUB
chmod +x "$work/stray-plug/bin/harness-state"
newproj stray9 remote
addcard "$C1"
addcard "$C2"
stray_pushed="$(stray_remote)"
XENV=(HARNESS_PUSH=1 HARNESS_SMOKE_CMD=true "STUB_REAL_STATE=$PBIN/harness-state")
stray_runcards="$RUNCARDS"
RUNCARDS="$work/stray-plug/lib/run-cards.sh"
loop --max-usd 5
RUNCARDS="$stray_runcards"
t_assert_eq 1 "$RC" "stray at the push: exit: $OUT"
t_assert_eq "$stray_pushed" "$(stray_remote)" "stray at the push: the remote is unchanged"
t_assert_contains "$(report)" "STRAY main: $(stray_short) stray commit at the push" "stray at the push: id and subject"
t_assert_eq blocked "$(stray_status "$C1")" "stray at the push: the card is blocked"
t_assert_eq 0 "$(stray_count "DONE $C1:")" "stray at the push: the card is not done"
t_assert_eq 0 "$(stray_count "PUSH $C1:")" "stray at the push: no push line"
t_assert_eq no "$(launched "$C2")" "stray at the push: the second card is not launched"

# a commit after the last check of the lane: the check at the end of the run finds it and keeps the record
newproj stray10 remote
addcard "$C1"
stray_hook <<'HOOK'
#!/bin/sh
unset GIT_DIR GIT_WORK_TREE
test "$(git rev-parse --show-toplevel)" = "$(pwd -P)" && git commit -q --allow-empty -m "stray commit at the end"
HOOK
XENV=(HARNESS_PUSH=1)
loop --max-usd 5
t_assert_eq 1 "$RC" "stray at the end: exit: $OUT"
t_assert_eq "Merge branch '$C1'" "$(git -C "$work/stray10-remote.git" log -1 --format=%s main || true)" "stray at the end: the remote holds the merge only"
t_assert_contains "$(report)" "STRAY main: $(stray_short) stray commit at the end" "stray at the end: id and subject"
t_assert_contains "$(report)" "$STRAY_SAID" "stray at the end: the cause"
t_assert_eq "$(stray_remote)" "$(stray_record)" "stray at the end: the record is kept at the pushed merge"
XENV=()

# the smoke command commits on main and fails: nothing is reverted and the board note says so
newproj stray11 remote
addcard "$C1"
addcard "$C2"
stray_pushed="$(stray_remote)"
XENV=(HARNESS_PUSH=1 "HARNESS_SMOKE_CMD=$STRAY_GUARD git commit -q --allow-empty -m 'stray red one' && git commit -q --allow-empty -m 'stray red two'; exit 7")
loop --max-usd 5
t_assert_eq 1 "$RC" "stray with a red smoke run: exit: $OUT"
t_assert_eq "stray red two" "$(stray_tip)" "stray with a red smoke run: main stays at the stray commit"
t_assert_eq 1 "$(git -C "$P" rev-list --merges --count main || true)" "stray with a red smoke run: one merge on main"
t_assert_not_contains "$(git -C "$P" log --format=%s main || true)" "Revert" "stray with a red smoke run: no revert on main"
t_assert_eq "$stray_pushed" "$(stray_remote)" "stray with a red smoke run: the remote is unchanged"
t_assert_eq "$(sget "$C1" merge.to)" "$(stray_record)" "stray with a red smoke run: the record stays at the merge"
t_assert_eq blocked "$(stray_status "$C1")" "stray with a red smoke run: the card is blocked"
t_assert_eq no "$(launched "$C2")" "stray with a red smoke run: the second card is not launched"
t_assert_eq no "$(stray_file "$P/.git/harness/locks/merge.lock")" "stray with a red smoke run: the merge lock is released"
stray_note="$(cat "$P/board/cards/$C1.md" 2>/dev/null || true)"
t_assert_contains "$stray_note" "night run: smoke red, the merge was not reverted" "stray with a red smoke run: the note says not reverted"
t_assert_contains "$stray_note" "$(git -C "$P" log -1 --format=%h main~1 || true) stray red one" "stray with a red smoke run: the note names the first commit"
t_assert_contains "$stray_note" "$(stray_short) stray red two" "stray with a red smoke run: the note names the second commit"
t_assert_not_contains "$stray_note" "the merge was reverted" "stray with a red smoke run: the note does not say reverted"
XENV=()

# the revert is attempted and refused: the note must not claim it
newproj stray12
addcard "$C1"
XENV=("HARNESS_SMOKE_CMD=$STRAY_GUARD echo dirty >>card-$C1.txt; exit 7")
loop --max-usd 5
t_assert_eq 1 "$RC" "red smoke run with a failed revert: exit: $OUT"
t_assert_contains "$(report)" "REVERT $C1: FAILED" "red smoke run with a failed revert: the report line"
stray_note="$(cat "$P/board/cards/$C1.md" 2>/dev/null || true)"
t_assert_contains "$stray_note" "night run: smoke red, the merge was not reverted" "red smoke run with a failed revert: the note says not reverted"
t_assert_not_contains "$stray_note" "the merge was reverted" "red smoke run with a failed revert: the note does not say reverted"
XENV=()

# ---------------------------------------------------------------- end of the unexplained commits

# ---------------------------------------------------------------- the command file and the sources

has_close_order() { grep -qE 'harness-state step[^;]*release\.close done.*harness-ladder audit[^;]*--stage release.*status=done' "$1"; }
# shellcheck disable=SC2015 # the fallback is intended: the check prints ok or missing
has_close_order "$RUNCARD_MD" && t_assert_eq ok ok || t_assert_eq ok missing "run-card close order"
t_assert_eq 1 "$(grep -cE 'harness-state step[^;]*release\.close done.*harness-ladder audit[^;]*--stage release.*status=done' "$RUNCARD_MD")" "the close sequence is on one line"
t_assert_eq yes "$(grep -qF -- 'a task without those files passes' "$RUNCARD_MD" && echo yes || echo no)" "N14 sentence present"
t_assert_eq yes "$(grep -qF -- 'phases.flow_release.status=in_progress' "$RUNCARD_MD" && echo yes || echo no)" "the release phase is started before the close"
# mutants must fail the same check: the audit first, or only a release.close: label
mut="$work/mut-audit-first.md"
# shellcheck disable=SC2016 # the single quotes keep the text literal on purpose
printf '%s\n' 'harness-verify owner-checks "$TASK_DIR" && harness-ladder audit --task-dir "$TASK_DIR" --stage release && harness-state step "$TASK_DIR" release.close done --reason close --stage release && harness-state set "$TASK_DIR" status=done --stage release' >"$mut"
if has_close_order "$mut"; then t_assert_eq rejected accepted "audit-first mutant"; else t_assert_eq ok ok; fi
mut="$work/mut-label.md"
# shellcheck disable=SC2016 # the single quotes keep the text literal on purpose
printf '%s\n' 'release.close: harness-ladder audit --task-dir "$TASK_DIR" --stage release && harness-state set "$TASK_DIR" status=done --stage release' >"$mut"
if has_close_order "$mut"; then t_assert_eq rejected accepted "label-only mutant"; else t_assert_eq ok ok; fi
# the injection line carries no user text
t_assert_eq 1 "$(grep -c '^!`' "$RUNCARD_MD")" "exactly one injection line"
# shellcheck disable=SC2016 # the single quotes keep the text literal on purpose
# shellcheck disable=SC2126 # a count of matching lines, grep -c is not used here
t_assert_eq 0 "$(grep -E '^!`.*(\$ARGUMENTS|\$[0-9]|--task)' "$RUNCARD_MD" | wc -l | tr -d ' ')" "no user text in the injection"
t_assert_eq yes "$(grep -qF -- '--stage prepare --task' "$RUNCARD_MD" && grep -qF -- '--stage build --task' "$RUNCARD_MD" && grep -qF -- '--stage release --task' "$RUNCARD_MD" && echo yes || echo no)" "stage preflights present"

# the card commits and merges through the loop and never with git itself
# shellcheck disable=SC2016 # the single quotes keep the text literal on purpose
t_assert_eq yes "$(grep -qF -- 'harness-commit "$TASK_DIR" --message' "$RUNCARD_MD" && grep -qF -- 'never run them yourself' "$RUNCARD_MD" && echo yes || echo no)" "run-card commits with harness-commit"

# Step 1 injects the project context for a card with a project key
t_assert_eq yes "$(grep -qF -- 'harness-project" card-context' "$RUNCARD_MD" && echo yes || echo no)" "run-card names harness-project card-context"
# shellcheck disable=SC2016 # the single quotes keep the text literal on purpose
t_assert_eq yes "$(grep -qF -- 'a `project` key' "$RUNCARD_MD" && echo yes || echo no)" "run-card names the project key"
t_assert_eq yes "$(grep -F -- 'card-context' "$RUNCARD_MD" | grep -qF -- 'harness-board move <ID> blocked --note' && echo yes || echo no)" "card-context failure blocks the card"
# shellcheck disable=SC2126 # a count of matching lines, grep -c is not used here
t_assert_eq 0 "$(grep -E '^!`.*card-context' "$RUNCARD_MD" | wc -l | tr -d ' ')" "card-context is not in the injection line"
t_assert_eq 1 "$(grep -c '^!`' "$RUNCARD_MD")" "still exactly one injection line"

# the real owner-checks and budget exit 0 on a card task that has neither file
newproj v1
mkdir -p "$P/.tasks/$C1"
"$PBIN/harness-state" init "$P/.tasks/$C1" --task-id "$C1" --isolation in-place >/dev/null
t_assert_eq no "$([ -e "$P/.tasks/$C1/execution/owner-checks.md" ] || [ -e "$P/.tasks/$C1/execution/live-budget.json" ] && echo yes || echo no)" "fixture has neither file"
t_assert_exit 0 "$PBIN/harness-verify" owner-checks "$P/.tasks/$C1"
t_assert_exit 0 "$PBIN/harness-verify" budget "$P/.tasks/$C1"

# an unattended session refuses a command that sets PATH, so no command text asks for it
# shellcheck disable=SC2016 # the single quotes keep the text literal on purpose
t_assert_eq "" "$(grep -lE 'export PATH=|(^|[^A-Z_])PATH="\$\{CLAUDE_PLUGIN_ROOT' "$PLUG"/commands/*.md "$PLUG"/agents/*.md || true)" "no command or agent text sets PATH"
t_assert_eq yes "$(grep -qF -- 'Write the full path in every Bash call' "$RUNCARD_MD" && echo yes || echo no)" "run-card.md asks for full script paths"

# the waiting rule of the card session
for t in 'run_in_background: false' 'run_in_background: true' 3600000 7200000 540 ScheduleWakeup Monitor 'continued session'; do
  t_assert_eq yes "$(grep -qF -- "$t" "$RUNCARD_MD" && echo yes || echo no)" "ending2: run-card.md names $t"
done

# an owner gate moves the board card, so the card loop sees it
for t in 'owner gate' 'parked at an owner gate'; do
  t_assert_eq yes "$(grep -qF -- "$t" "$RUNCARD_MD" && echo yes || echo no)" "ending3: run-card.md names $t"
done
t_assert_eq yes "$(grep -qF -- 'harness-board move <TASK_ID> blocked' "$PLUG/commands/build.md" && echo yes || echo no)" "ending3: build.md moves the card at a parked gate"

# the sources carry no history-rewriting or hook-skipping git flag
bad="$(grep -nE -- '--force|--no-verify|push -f|reset --hard|clean -f' "$RUNCARDS" "$MERGE" || true)"
t_assert_eq "" "$bad" "forbidden git flags in the sources"
t_assert_eq yes "$(grep -qF -- 'night-start-' "$RUNCARDS" && echo yes || echo no)" "rollback tag in the loop"

t_summary
