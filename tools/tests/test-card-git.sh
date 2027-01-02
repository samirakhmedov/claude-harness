#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-card-git, bin/harness-commit, lib/card-git.sh and the strict mode of
# bin/harness-merge: the git of an unattended card that runs outside the sandbox. Everything happens in scratch
# repositories; no sandbox and no claude is involved, so the tests prove what the helper accepts and refuses, not what
# the sandbox denies. The planted attacks are first shown to work against plain git.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"

PBIN="$root/plugins/harness/bin"
CG="$PBIN/harness-card-git"
COMMIT="$PBIN/harness-commit"
MERGE="$PBIN/harness-merge"
# shellcheck source=plugins/harness/lib/portable.sh
# shellcheck disable=SC1091
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=plugins/harness/lib/card-git.sh
# shellcheck disable=SC1091
. "$root/plugins/harness/lib/card-git.sh"

work="$(h_realpath "$(t_tmpdir)")"
export HOME="$work/home" HARNESS_HOME="$work/hh"
mkdir -p "$HOME" "$HARNESS_HOME"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$HOME/gitconfig"
: >"$GIT_CONFIG_GLOBAL"
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid
export HARNESS_LOCK_POLL=0.1
unset HARNESS_PRE_VERIFY_CMD HARNESS_MAIN_BRANCH HARNESS_MERGE_INNER || true
ID=ABC-001-card

P="" WT="" TD=""
# mkcard <name>: a project with one commit on main and the task, branch and worktree of $ID
mkcard() {
  P="$work/$1"
  mkdir -p "$P/.tasks/$ID"
  git -C "$P" init -q
  [ "$(git -C "$P" rev-parse --show-toplevel)" = "$P" ] || { echo "mkcard: $P is not its own repository" >&2; exit 1; }
  git -C "$P" symbolic-ref HEAD refs/heads/main
  printf 'base\n' >"$P/shared.txt"
  printf 'old\n' >"$P/old.txt"
  git -C "$P" add shared.txt old.txt
  git -C "$P" commit -q -m initial
  printf '.tasks/\n.worktrees/\nchan/\nevil/\n' >>"$P/.git/info/exclude"
  WT="$P/.worktrees/$ID"
  TD="$P/.tasks/$ID"
  git -C "$P" worktree add -q -b "$ID" "$WT"
  "$PBIN/harness-state" init "$TD" --task-id "$ID" --isolation worktree --branch "$ID" --worktree "$WT" >/dev/null
}
RC=0 OUT=""
try() { RC=0; OUT="$("$@" 2>&1)" || RC=$?; }
yes_no() { if "$@"; then echo yes; else echo no; fi; }
staged() { git -C "$WT" diff --cached --name-only; }
tip() { git -C "$P" rev-parse "$ID"; }

# ---------------------------------------------------------------- the error line

t_assert_eq "fatal: no space" "$(cg_error_line $'Preparing worktree (new branch \'x\')\nfatal: no space\nhint: free some')" "the fatal line wins over progress"
t_assert_eq "CONFLICT (content): Merge conflict in a" "$(cg_error_line $'Rebasing (1/2)\rAuto-merging a\nCONFLICT (content): Merge conflict in a\nerror: could not apply 1')" "the conflict line names the file"
t_assert_eq "one; two" "$(cg_error_line $'one\n\ntwo\nhint: three')" "without a marker all lines but the hints are kept"

# ---------------------------------------------------------------- check

mkcard c1
check() { try "$CG" check --root "$P" --writable "$HARNESS_HOME" "$@"; }
check --tool-dir "$root/plugins/harness"
t_assert_eq 0 "$RC" "a plain project passes: $OUT"
git -C "$P" config core.hooksPath .husky
check
t_assert_eq 2 "$RC" "a hooks directory in the project is refused"
t_assert_contains "$OUT" ".husky can be edited by a card"
git -C "$P" config core.hooksPath "$HARNESS_HOME/hooks"
check
t_assert_eq 2 "$RC" "a hooks directory in the data directory is refused"
git -C "$P" config core.hooksPath "$work/owner-hooks"
check
t_assert_eq 0 "$RC" "a hooks directory of the owner outside the project passes: $OUT"
git -C "$P" config --unset core.hooksPath
ln -s ../../tools/pre-commit "$P/.git/hooks/pre-commit"
check
t_assert_eq 2 "$RC" "a hook that links into the project is refused"
t_assert_contains "$OUT" "the git hook pre-commit links to"
rm "$P/.git/hooks/pre-commit"
printf '[user]\n\tname = x\n' >"$P/team.gitconfig"
git -C "$P" config include.path ../team.gitconfig
check
t_assert_eq 2 "$RC" "a config include inside the project is refused"
t_assert_contains "$OUT" "team.gitconfig, which a card can edit"
git -C "$P" config --unset include.path
mkdir -p "$P/plugins/harness" "$HARNESS_HOME/plugin"
check --tool-dir "$P/plugins/harness"
t_assert_eq 2 "$RC" "harness scripts inside the project are refused"
check --tool-dir "$HARNESS_HOME/plugin"
t_assert_eq 2 "$RC" "harness scripts in the data directory are refused"
mv "$P/.worktrees" "$P/wt-real"
ln -s wt-real "$P/.worktrees"
check
t_assert_eq 2 "$RC" "a linked .worktrees is refused"
rm "$P/.worktrees"
mv "$P/wt-real" "$P/.worktrees"

# ---------------------------------------------------------------- harness-commit without a card loop

mkcard d1
printf 'a\n' >"$WT/a.txt"
printf 'b\n' >"$WT/b.txt"
rm "$WT/old.txt"
try "$COMMIT" "$TD" --message "Add a" -- a.txt "$WT/old.txt"
t_assert_eq 0 "$RC" "a direct commit: $OUT"
t_assert_eq "A	a.txt D	old.txt" "$(git -C "$WT" show --format= --name-status "$ID" | tr '\n' ' ' | sed 's/ $//')" "exactly the named files, a deletion included"
t_assert_eq "?? b.txt" "$(git -C "$WT" status --porcelain)" "the other file is left alone"
before="$(tip)"
refused() { # MESSAGE WANT ARGS...: exit 2, the reason, no commit and nothing left in the index
  local m="$1" want="$2"
  shift 2
  try "$COMMIT" "$TD" "$@"
  t_assert_eq 2 "$RC" "$m: exit ($OUT)"
  t_assert_contains "$OUT" "$want" "$m: reason"
  t_assert_eq "$before" "$(tip)" "$m: no commit"
  t_assert_eq "" "$(staged)" "$m: nothing stays staged"
}
mkdir -p "$WT/dir"
printf 'x\n' >"$WT/dir/x"
printf 'x\n' >"$WT/.env.local"
ln -s "$work" "$WT/out"
refused "a directory" "is not a file" --message m -- dir
refused "the whole worktree" "is not a file" --message m -- .
refused "a path outside" "is not a file in the worktree" --message m -- ../../shared.txt
refused "an absolute path outside" "is not in the worktree" --message m -- "$P/shared.txt"
refused "a path below a link" "is below a link" --message m -- out/file
refused "a git path" "inside a git directory" --message m -- .git
refused "a secret file" ".env.local looks like a secret file" --message m -- b.txt .env.local
refused "a long subject" "the limit is 72" --message "$(printf '%073d' 0)" -- b.txt
refused "two lines" "one line" --message $'a\nb' -- b.txt
refused "an unchanged file" "no change to commit" --message m -- a.txt
refused "no files" "usage" --message m
i=0
many=()
while [ "$i" -lt 51 ]; do
  printf 'x\n' >"$WT/dir/f$i"
  many[${#many[@]}]="dir/f$i"
  i=$((i + 1))
done
refused "too many files" "51 files are staged, the limit is 50" --message m -- "${many[@]}"
printf '#!/bin/sh\necho hook says no\nexit 1\n' >"$P/.git/hooks/pre-commit"
chmod +x "$P/.git/hooks/pre-commit"
try "$COMMIT" "$TD" --message m -- b.txt
t_assert_eq 4 "$RC" "a failing hook stops the commit"
t_assert_contains "$OUT" "hook says no"
t_assert_eq "" "$(staged)" "nothing stays staged after a failed hook"
rm "$P/.git/hooks/pre-commit"
# the protected list binds cards only
mkdir -p "$WT/.claude"
printf '{}\n' >"$WT/.claude/settings.json"
try "$COMMIT" "$TD" --message "Settings" -- .claude/settings.json
t_assert_eq 0 "$RC" "an attended commit may change the settings: $OUT"

# ---------------------------------------------------------------- lint

# shellcheck disable=SC2329 # called through t_assert_exit
lint() { printf ':000000 %s 0000000 1111111 A\0%s\0' "$1" "$2" | "$CG" lint --card; }
for p in .claude .claude/settings.json .Claude/Settings.json .claude/agents/x.md .claude/commands .claude/skills/a/b .claude/hooks/h .mcp.json .gitmodules .vscode/tasks.json; do
  t_assert_exit 2 lint 100644 "$p"
done
for p in .claude/notes.md docs/.mcp.json .claude-plugin/plugin.json src/settings.json; do
  t_assert_exit 0 lint 100644 "$p"
done
t_assert_exit 2 lint 160000 vendor/lib
t_assert_exit 2 lint 100644 keys/id_rsa_test

# ---------------------------------------------------------------- the helper

SRV="" CHAN=""
start() { # starts the helper for $P with this shell as the runner
  CHAN="$P/chan"
  "$CG" serve --root "$P" --task "$ID" --channel "$CHAN" --night-pid "$$" --grace 5 >"$P.log" 2>&1 </dev/null &
  SRV=$!
  local n=0
  while [ ! -e "$CHAN/alive" ] && [ "$n" -lt 100 ]; do /bin/sleep 0.1; n=$((n + 1)); done
}
stop() {
  kill -TERM "$SRV" 2>/dev/null || true
  wait "$SRV" 2>/dev/null || true
}
card() { try env HARNESS_CARD_GIT="$CHAN" "$@"; }
# answer_to JSON: writes a raw request file and prints the answer
answer_to() {
  local n=0
  rm -f "$CHAN/00000000000000aa.res"
  printf '%s' "$1" >"$CHAN/00000000000000aa.req"
  while [ ! -e "$CHAN/00000000000000aa.res" ] && [ "$n" -lt 100 ]; do /bin/sleep 0.1; n=$((n + 1)); done
  cat "$CHAN/00000000000000aa.res"
}

mkcard s1
start
printf 'a\n' >"$WT/a.txt"
card "$COMMIT" "$TD" --message "$ID: Add a" -- a.txt
t_assert_eq 0 "$RC" "a card commit: $OUT"
t_assert_contains "$OUT" "committed $(tip) on $ID"
t_assert_contains "$(cat "$P.log")" "commit exit=0" "the helper made the commit"

before="$(tip)"
mkdir -p "$WT/.claude/agents"
printf '{}\n' >"$WT/.claude/settings.json"
card "$COMMIT" "$TD" --message m -- .claude/settings.json
t_assert_eq 2 "$RC" "a card cannot commit the settings"
t_assert_contains "$OUT" "later sessions"
t_assert_eq "$before" "$(tip)" "no commit after the refusal"
t_assert_eq "" "$(staged)" "nothing stays staged after the refusal"
rm "$WT/.claude/settings.json"

# requests are data for one card: another card, an unknown word, extra options and broken JSON are refused
t_assert_contains "$(answer_to '{"op":"merge","task":"ABC-002-other"}')" "not for card $ID"
t_assert_contains "$(answer_to '{"op":"push","task":"ABC-001-card"}')" "unknown request"
t_assert_contains "$(answer_to '{"op":"commit","task":"ABC-001-card","message":"m","paths":[["x"]]}')" "is not a file name"
t_assert_contains "$(answer_to 'not json')" "unreadable"
card "$MERGE" "$TD" --pre-verify "touch $P/pwned"
t_assert_eq 2 "$RC" "a card passes no pre-verify command"
card "$MERGE" "$TD" --push
t_assert_eq 2 "$RC" "a card passes no push"
t_assert_eq no "$(yes_no test -e "$P/pwned")" "no command of the card ran"
printf 'o\n' >"$WT/-o"
card "$COMMIT" "$TD" --message "--amend" -- -o
t_assert_eq 0 "$RC" "a message and a file name that look like options stay data: $OUT"
t_assert_eq "--amend" "$(git -C "$P" log -1 --format=%s "$ID")" "the message was not read as an option"

# a link planted in the channel is replaced, never followed
printf 'keep\n' >"$P/victim"
ln -s "$P/victim" "$CHAN/alive.tmp"
rm -f "$CHAN/alive"
ln -s "$P/victim" "$CHAN/alive"
/bin/sleep 3
t_assert_eq keep "$(cat "$P/victim")" "the file behind a planted link is unchanged"
ln -s "$P/victim" "$CHAN/00000000000000bb.req"
/bin/sleep 1
t_assert_contains "$(cat "$CHAN/00000000000000bb.res")" "unreadable" "a linked request is not read"

# state.json is written by the card, so a foreign branch or worktree in it is refused
cp "$TD/state.json" "$P/state.keep"
jq '.branch = "main"' "$P/state.keep" >"$TD/state.json"
card "$MERGE" "$TD"
t_assert_eq 2 "$RC" "a foreign branch is refused"
t_assert_contains "$OUT" "a card uses only its own branch"
jq --arg w "$P" '.worktree = $w' "$P/state.keep" >"$TD/state.json"
card "$COMMIT" "$TD" --message m -- a.txt
t_assert_eq 2 "$RC" "a foreign worktree is refused"
t_assert_contains "$OUT" "a card uses only $WT"
cp "$P/state.keep" "$TD/state.json"

# the file .git of the worktree is written by the card: a git directory of its own with a monitor command
cp "$WT/.git" "$P/gitfile.keep"
git init -q --bare "$P/evil"
git --git-dir="$P/evil" config core.bare false
printf '#!/bin/sh\n: >"%s/evil-ran"\n' "$P" >"$P/evil/monitor"
chmod +x "$P/evil/monitor"
git --git-dir="$P/evil" config core.fsmonitor "$P/evil/monitor"
printf 'gitdir: %s\n' "$P/evil" >"$WT/.git"
git -C "$WT" status >/dev/null 2>&1 || true
t_assert_eq yes "$(yes_no test -e "$P/evil-ran")" "the trap works against plain git"
rm -f "$P/evil-ran"
printf 'c\n' >"$WT/c.txt"
card "$COMMIT" "$TD" --message "$ID: Add c" -- c.txt
t_assert_eq 0 "$RC" "the commit goes to the registered git directory: $OUT"
t_assert_eq c.txt "$(git -C "$P" show --format= --name-only "$ID")" "the commit is on the card branch"

# a commit made past harness-commit (objects and refs are writable for a card) is checked before the merge
blob="$(printf '{}\n' | git -C "$P" hash-object -w --stdin)"
good="$(tip)"
GIT_INDEX_FILE="$P/idx" git -C "$P" read-tree "$good"
GIT_INDEX_FILE="$P/idx" git -C "$P" update-index --add --cacheinfo "100644,$blob,.claude/settings.json"
bad="$(git -C "$P" commit-tree -p "$good" -m sneaky "$(GIT_INDEX_FILE="$P/idx" git -C "$P" write-tree)")"
git -C "$P" worktree add -q --detach "$work/s1-side" "$bad"
git -C "$P" update-ref "refs/heads/$ID" "$bad"
printf '{}\n' >"$WT/.claude/settings.json"
git --git-dir="$P/.git/worktrees/$ID" --work-tree="$WT" -C "$WT" read-tree "$bad"
main_before="$(git -C "$P" rev-parse main)"
card "$MERGE" "$TD"
t_assert_eq 2 "$RC" "a branch that changes the settings is not merged: $OUT"
t_assert_contains "$OUT" ".claude/settings.json is loaded by later sessions"
t_assert_eq "$main_before" "$(git -C "$P" rev-parse main)" "main is untouched"
t_assert_eq no "$(yes_no test -e "$P/.claude/settings.json")" "the settings did not reach the main checkout"
t_assert_eq no "$(yes_no test -e "$P/.git/harness/locks/merge.lock")" "a refused merge frees the lock"
git -C "$P" update-ref "refs/heads/$ID" "$good"
git --git-dir="$P/.git/worktrees/$ID" --work-tree="$WT" -C "$WT" read-tree "$good"
rm "$WT/.claude/settings.json"

card "$MERGE" "$TD"
t_assert_eq 0 "$RC" "the card merges: $OUT"
t_assert_eq yes "$(yes_no test -f "$P/c.txt")" "the work is on main"
t_assert_eq "$(git -C "$P" rev-parse main)" "$("$PBIN/harness-state" get "$TD" merge.to)" "merge.to is recorded"
t_assert_eq "$$" "$(cat "$P/.git/harness/locks/merge.lock/pid")" "the lock is held for the runner"
t_assert_eq no "$(yes_no test -e "$P/evil-ran")" "the planted git directory was never used"
main_after="$(git -C "$P" rev-parse main)"
card "$MERGE" "$TD"
t_assert_eq 0 "$RC" "a repeated merge request is answered at once"
t_assert_contains "$OUT" "already merged in this run"
t_assert_eq "$main_after" "$(git -C "$P" rev-parse main)" "and merges nothing"

stop
t_assert_contains "$(tail -n 1 "$P.log")" "stopped"
card env HARNESS_CARD_GIT_SILENT_S=1 "$MERGE" "$TD"
t_assert_eq 5 "$RC" "a card without a helper is told so: $OUT"
card env HARNESS_CARD_GIT="$P/nowhere" "$COMMIT" "$TD" --message m -- a.txt
t_assert_eq 5 "$RC" "a missing channel is told so"

# the helper ends with its runner and gives a running request the grace period
mkcard s2
printf 'a\n' >"$WT/a.txt"
printf '#!/bin/sh\n: >"%s/in-hook"\n/bin/sleep 2\n' "$P" >"$P/.git/hooks/pre-commit"
chmod +x "$P/.git/hooks/pre-commit"
start
before="$(tip)"
env HARNESS_CARD_GIT="$CHAN" "$COMMIT" "$TD" --message "$ID: Add a" -- a.txt >/dev/null 2>&1 &
req=$!
n=0
while [ ! -e "$P/in-hook" ] && [ "$n" -lt 100 ]; do /bin/sleep 0.1; n=$((n + 1)); done
stop
wait "$req" || true
t_assert_eq yes "$([ "$(tip)" != "$before" ] && echo yes || echo no)" "a running commit is finished before the helper stops"
rm -r "$CHAN"
orphan="$(bash -c '"$1" serve --root "$2" --task "$3" --channel "$4" --night-pid 1 --grace 1 >/dev/null 2>&1 </dev/null & echo $!; while [ ! -e "$4/alive" ]; do /bin/sleep 0.1; done' _ "$CG" "$P" "$ID" "$CHAN")"
n=0
while kill -0 "$orphan" 2>/dev/null && [ "$n" -lt 100 ]; do /bin/sleep 0.1; n=$((n + 1)); done
t_assert_exit 1 kill -0 "$orphan"

# ---------------------------------------------------------------- the record of the card loop

REF=refs/harness/loop/main
record() { git -C "$P" rev-parse --verify --quiet "$REF" || true; }
set_record() { git -C "$P" update-ref "$REF" "$(git -C "$P" rev-parse main)"; }
main_tip() { git -C "$P" rev-parse main; }
named_tip() { git -C "$P" log -1 --format='%h %s' main; }
stray() { git -C "$P" commit -q --allow-empty -m "$1"; }
feature() {
  printf 'f\n' >"$WT/f.txt"
  git -C "$WT" add f.txt
  git -C "$WT" commit -q -m feature
}
strict() { try env HARNESS_CARD_ROOT="$P" HARNESS_CARD_ID="$ID" "$MERGE" "$TD"; }

mkcard r1
t_assert_eq main "$(cg_main_branch "$P")" "record: main is the main branch"
git -C "$P" branch other
t_assert_eq other "$(HARNESS_MAIN_BRANCH=other cg_main_branch "$P")" "record: an existing HARNESS_MAIN_BRANCH wins"
t_assert_eq main "$(HARNESS_MAIN_BRANCH=absent cg_main_branch "$P")" "record: a missing HARNESS_MAIN_BRANCH falls back to main"
T="$work/trunk"
mkdir -p "$T"
git -C "$T" init -q
[ "$(git -C "$T" rev-parse --show-toplevel)" = "$T" ] || { echo "$T is not its own repository" >&2; exit 1; }
git -C "$T" symbolic-ref HEAD refs/heads/trunk
git -C "$T" commit -q --allow-empty -m initial
try cg_main_branch "$T"
t_assert_eq 1 "$RC" "record: no candidate branch returns 1"
t_assert_eq "" "$(cg_main_branch "$T" 2>/dev/null || true)" "record: no candidate branch prints nothing"

try cg_record_check "$P" main
t_assert_eq 2 "$RC" "record: no record returns 2 ($OUT)"
set_record
try cg_record_check "$P" main
t_assert_eq 0 "$RC" "record: main at the record returns 0 ($OUT)"
left="$(main_tip)"
stray "stray commit"
ahead="$(main_tip)"
try cg_record_check "$P" main
t_assert_eq 1 "$RC" "record: a stray commit returns 1"
t_assert_contains "$OUT" "$(named_tip)" "record: the stray commit is named by id and subject"
git -C "$P" update-ref "$REF" "$ahead"
git -C "$P" update-ref refs/heads/main "$left"
try cg_record_check "$P" main
t_assert_eq 1 "$RC" "record: main behind the record returns 1"
t_assert_contains "$OUT" "main is at $left, the loop left it at $ahead" "record: both ids are named"
printf '.\n' >"$P/.git/commondir"
try cg_record_check "$P" main
t_assert_eq 1 "$RC" "record: a planted commondir returns 1"
t_assert_contains "$OUT" "redirected" "record: a planted commondir is named"
rm "$P/.git/commondir"

set_record
try cg_record_advance "$P" main "$ahead" "$ahead"
t_assert_eq no "$(yes_no test "$RC" = 0)" "record: a wrong old value fails"
t_assert_eq "$left" "$(record)" "record: a wrong old value leaves the record"
try cg_record_advance "$P" main "$left" "$ahead"
t_assert_eq 0 "$RC" "record: the right old value moves the record ($OUT)"
t_assert_eq "$ahead" "$(record)" "record: the record is at the new value"

mkcard r2
feature
strict
t_assert_eq 0 "$RC" "record: a card merges without a record: $OUT"
t_assert_eq "" "$(record)" "record: a merge without a record creates none"

mkcard r3
set_record
before="$(main_tip)"
feature
strict
t_assert_eq 0 "$RC" "record: a card merges with a record at main: $OUT"
t_assert_eq no "$(yes_no test "$(main_tip)" = "$before")" "record: main moved with the merge"
t_assert_eq "$(main_tip)" "$(record)" "record: the record follows the merge"
t_assert_eq "$("$PBIN/harness-state" get "$TD" merge.to)" "$(record)" "record: the record equals merge.to"

mkcard r4
set_record
left="$(record)"
stray "stray commit"
feature
before="$(main_tip)"
card_before="$(tip)"
strict
t_assert_eq 4 "$RC" "record: a card merge after a stray commit is refused: $OUT"
t_assert_contains "$OUT" "main is not where the card loop left it; nothing was merged" "record: the merge refusal says why"
t_assert_contains "$OUT" "$(named_tip)" "record: the merge refusal names the stray commit"
t_assert_eq "$before" "$(main_tip)" "record: a refused merge leaves main"
t_assert_eq "$card_before" "$(tip)" "record: a refused merge leaves the card branch"
t_assert_eq "$left" "$(record)" "record: a refused merge leaves the record"
t_assert_eq no "$(yes_no test -e "$P/.git/harness/locks/merge.lock")" "record: a refused merge frees the lock"

mkcard r5
set_record
feature
before="$(main_tip)"
printf '.\n' >"$P/.git/commondir"
strict
t_assert_eq no "$(yes_no test "$RC" = 0)" "record: a card merge with a planted commondir fails"
t_assert_contains "$OUT" "redirected" "record: the merge names the redirection"
t_assert_eq "$before" "$(main_tip)" "record: a redirected merge leaves main"

mkcard r6
REMOTE_DIR="$work/r6-remote.git"
git init -q --bare "$REMOTE_DIR"
[ "$(git -C "$REMOTE_DIR" rev-parse --absolute-git-dir)" = "$REMOTE_DIR" ] || { echo "$REMOTE_DIR is not its own repository" >&2; exit 1; }
remote_tip() { git -C "$REMOTE_DIR" rev-parse refs/heads/main; }
git -C "$P" remote add origin "$REMOTE_DIR"
git -C "$P" push -q origin main
set_record
before="$(remote_tip)"
stray "stray commit"
try "$MERGE" --push-only --root "$P"
t_assert_eq 4 "$RC" "record: a push after a stray commit is refused: $OUT"
t_assert_contains "$OUT" "nothing was pushed: main is not where the card loop left it" "record: the push refusal says why"
t_assert_contains "$OUT" "$(named_tip)" "record: the push refusal names the stray commit"
t_assert_eq "$before" "$(remote_tip)" "record: a refused push leaves the remote"
set_record
try "$MERGE" --push-only --root "$P"
t_assert_eq 0 "$RC" "record: a record at main is pushed: $OUT"
t_assert_eq "$(main_tip)" "$(remote_tip)" "record: the remote has the recorded commit"
git -C "$P" update-ref -d "$REF"
stray "owner commit"
try "$MERGE" --push-only --root "$P"
t_assert_eq 0 "$RC" "record: without a record main is pushed: $OUT"
t_assert_eq "$(main_tip)" "$(remote_tip)" "record: the remote has main"

mkcard r7
set_record
left="$(record)"
stray "owner commit"
feature
try "$MERGE" "$TD"
t_assert_eq 0 "$RC" "record: an attended merge ignores a record that differs: $OUT"
t_assert_eq yes "$(yes_no test -f "$P/f.txt")" "record: the attended work is on main"
t_assert_eq "$left" "$(record)" "record: an attended merge leaves such a record"

t_summary
