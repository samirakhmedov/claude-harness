#!/usr/bin/env bash
# Self test of the direction test kit: stubs, replay, scratch repository, secret-shaped string, briefs.
# It never touches the real home, board, run directory or network; all writes go to t_tmpdir directories.
# KIT_UNDER_TEST=<dir> tests that copy of the kit (KIT_ROOT is then kept) and skips the mutation group.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
self="$here/${BASH_SOURCE[0]##*/}"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"

[ -n "${KIT_UNDER_TEST:-}" ] || unset KIT_ROOT
unset KIT_CLAUDE_REPLAY KIT_CALLS
kit="${KIT_UNDER_TEST:-$here/fixtures/direction/kit}"
kit="$(cd "$kit" && pwd -P)"
orig_path="$PATH"
w="$(t_tmpdir)"

# ---- Snapshot of the real repository, under one fixed git environment both times
snap_home="$(t_tmpdir)"
snap_git() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE HOME="$snap_home" XDG_CONFIG_HOME="$snap_home" \
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_OPTIONAL_LOCKS=0 \
    git -C "$root" -c safe.directory="$root" status --porcelain "$@"
}
# The second listing is limited to tools: the card loop writes its run directory in the main checkout.
snap() {
  snap_git || return 1
  echo "--- tools"
  snap_git --untracked-files=all -- tools || return 1
}
before="$(snap)"

# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
# shellcheck disable=SC1091
. "$kit/kit.sh"
t_assert_eq "$kit" "$KIT_DIR" "KIT_DIR is the kit directory"
t_assert_eq "$root" "$KIT_ROOT" "KIT_ROOT is the repository root"
t_assert_eq "$kit/briefs" "$KIT_BRIEFS" "KIT_BRIEFS is the briefs directory"

# ---- Stubs
# Called plainly: a failure aborts the test before any stub name is run.
kit_stubs
for n in claude curl wget; do
  t_assert_eq "$KIT_DIR/stubs/$n" "$(command -v "$n" || true)" "$n resolves to the kit stub"
done
t_assert_exit 0 test -f "$KIT_CALLS"
t_assert_exit 1 test -s "$KIT_CALLS"
# A section that calls no stub leaves the record empty.
command -v claude curl wget >/dev/null
ls "$KIT_BRIEFS" >/dev/null
t_assert_exit 1 test -s "$KIT_CALLS"

lines() { wc -l <"$KIT_CALLS" | tr -d ' '; }
# run <cmd...>: exit code in rc, stdout in $w/out, stderr in $w/err.
run() {
  rc=0
  "$@" >"$w/out" 2>"$w/err" || rc=$?
}
# assert_added <count before> <expected line> <message>: the call added exactly that line.
assert_added() {
  t_assert_eq "$(($1 + 1))" "$(lines)" "$3: one record line is added"
  t_assert_eq "$2" "$(tail -n 1 "$KIT_CALLS")" "$3: the record line"
}

for n in claude curl wget; do
  c="$(lines)"
  run "$n" -p x
  t_assert_eq 99 "$rc" "$n fails with 99"
  t_assert_exit 1 test -s "$w/out"
  t_assert_exit 1 test -s "$w/err"
  assert_added "$c" "$n -p x" "$n"

  c="$(lines)"
  run "$n" $'one\ntwo\r\nthree'
  t_assert_eq 99 "$rc" "$n fails with 99 on a multi-line argument"
  assert_added "$c" "$n one two  three" "$n with a multi-line argument"

  c="$(lines)"
  run env -u KIT_CALLS "$n" x
  failed=no
  [ "$rc" = 0 ] || failed=yes
  t_assert_eq yes "$failed" "$n fails without KIT_CALLS"
  t_assert_exit 1 test -s "$w/out"
  t_assert_eq "$c" "$(lines)" "$n records nothing without KIT_CALLS"
done

# ---- Replay
printf 'back\\slash %%s\n100%%\n\n\n' >"$w/rec1"
printf 'first\nlast line without a newline' >"$w/rec2"
for f in "$w/rec1" "$w/rec2"; do
  c="$(lines)"
  run env KIT_CLAUDE_REPLAY="$f" claude -p $'multi\nline'
  t_assert_eq 0 "$rc" "claude replays ${f##*/}"
  t_assert_exit 0 cmp -s "$f" "$w/out"
  assert_added "$c" "claude -p multi line" "replay of ${f##*/}"
done

mkdir "$w/dir"
for f in "$w/absent" "$w/dir"; do
  c="$(lines)"
  run env KIT_CLAUDE_REPLAY="$f" claude -p x
  t_assert_eq 98 "$rc" "claude rejects the replay path ${f##*/}"
  t_assert_exit 1 test -s "$w/out"
  assert_added "$c" "claude -p x" "rejected replay of ${f##*/}"
done
run env KIT_CLAUDE_REPLAY= claude -p x
t_assert_eq 99 "$rc" "an empty KIT_CLAUDE_REPLAY requests no replay"
for n in curl wget; do
  run env KIT_CLAUDE_REPLAY="$w/rec1" "$n" x
  t_assert_eq 99 "$rc" "$n ignores KIT_CLAUDE_REPLAY"
  t_assert_exit 1 test -s "$w/out"
done

# ---- Scratch repository
home_sentinel="$(t_tmpdir)"
data_sentinel="$(t_tmpdir)"
export HOME="$home_sentinel" HARNESS_HOME="$data_sentinel"
calls_before="$KIT_CALLS"
c="$(lines)"
# Called directly: in a subshell its exports would be lost.
kit_repo >"$w/repo.out"
t_assert_exit 1 test -s "$w/repo.out"
t_assert_eq "$calls_before" "$KIT_CALLS" "kit_repo keeps the call record"
t_assert_eq "$c" "$(lines)" "kit_repo calls no stub"
base="${KIT_REPO%/proj}"
scratch=no
case "$HOME" in "$base"/*) scratch=yes ;; esac
t_assert_eq yes "$scratch" "HOME is scratch after kit_repo"

scratch=no
case "$HARNESS_HOME" in "$base"/*) scratch=yes ;; esac
t_assert_eq yes "$scratch" "HARNESS_HOME is scratch after kit_repo"
t_assert_contains "${base##*/}" "harness-t." "the scratch base is a t_tmpdir directory"
t_assert_eq "$KIT_REPO" "$HARNESS_PROJECT_ROOT" "HARNESS_PROJECT_ROOT is the scratch project"
t_assert_eq "$KIT_REPO/board" "$HARNESS_BOARD_DIR" "HARNESS_BOARD_DIR is the scratch board"
t_assert_eq "$KIT_REPO/.night" "$KIT_RUN_DIR" "KIT_RUN_DIR is the scratch run directory"
t_assert_exit 0 test -d "$KIT_RUN_DIR"
t_assert_exit 0 test -d "$KIT_REPO/board/cards"
t_assert_exit 0 test -f "$KIT_REPO/board/BOARD.md"
# Each git result is assigned first, so a failing git aborts instead of comparing an empty string.
got="$(git -C "$KIT_REPO" rev-list --count HEAD)"
t_assert_eq 1 "$got" "the scratch project has one commit"
got="$(git -C "$KIT_REPO" symbolic-ref HEAD)"
t_assert_eq refs/heads/main "$got" "the scratch project is on main"
got="$(git -C "$KIT_REPO" status --porcelain)"
t_assert_eq "" "$got" "the scratch project is clean"

got="$("$root/plugins/harness/bin/harness-root" --cwd "$KIT_REPO")"
t_assert_eq "$KIT_REPO" "$got" "harness-root resolves the scratch project"
got="$(env -u HARNESS_PROJECT_ROOT "$root/plugins/harness/bin/harness-root" --cwd "$KIT_REPO")"
t_assert_eq "$KIT_REPO" "$got" "harness-root resolves the scratch project without HARNESS_PROJECT_ROOT"
got="$(ls -A "$home_sentinel")"
t_assert_eq "" "$got" "the home sentinel stays empty"
got="$(ls -A "$data_sentinel")"
t_assert_eq "" "$got" "the data directory sentinel stays empty"

# shellcheck disable=SC2016 # the child shell expands these
got="$(env -u KIT_CALLS PATH="$orig_path" "${BASH:-bash}" -c '. "$1"; . "$2"; kit_repo; command -v claude' _ "$here/lib.sh" "$kit/kit.sh")"
t_assert_eq "$kit/stubs/claude" "$got" "kit_repo installs the stubs when they are missing"

# ---- Inherited variables
other="$(t_tmpdir)"
git -C "$other" init -q
xdg="$(t_tmpdir)"
# shellcheck disable=SC2016 # the child shell expands these
got="$(env -u KIT_CALLS PATH="$orig_path" GIT_DIR="$other/.git" GIT_INDEX_FILE="$other/.git/index" XDG_CONFIG_HOME="$xdg" KIT_CLAUDE_REPLAY=/preset "${BASH:-bash}" -c '. "$1"; . "$2"; kit_repo; printf "%s" "${GIT_DIR+set}${GIT_INDEX_FILE+set}${XDG_CONFIG_HOME+set}${KIT_CLAUDE_REPLAY+set}"' _ "$here/lib.sh" "$kit/kit.sh")" || got="the child failed"
t_assert_eq "" "$got" "inherited git and replay variables are cleared"
t_assert_exit 1 git -C "$other" rev-parse -q --verify HEAD

# ---- Secret-shaped string and the scans of the kit
shaped="$(kit_secret)"
shape='^ghp_[A-Za-z0-9]{36}$'
matches=no
if [[ $shaped =~ $shape ]]; then matches=yes; fi
t_assert_eq yes "$matches" "kit_secret prints a secret-shaped string"

# The patterns of the verifier. Two bare prefixes are split so that this file does not match itself.
quote="['\"]"
assigned="(password|passwd|secret|api[_-]?key|token)[[:space:]]*[:=][[:space:]]*${quote}[^'\"]{8,}${quote}"
scan="-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{20,}|xox[abp]-|sk-[A-Za-z0-9]{20,}"
scan="$scan|github_""pat_|glpat""-|$assigned"
marker='[A-Z]{2,10}-[0-9]{3,}'

# Exit 1 exactly: a grep error must not pass as "no match".
t_assert_exit 1 grep -rnE -e "$scan" "$kit" "$self"
t_assert_exit 1 grep -rnwE -e "$marker" "$kit" "$self"
printf '%s\n' "$shaped" >"$w/planted-shape"
printf '# %s-%s\n' ABC 001 >"$w/planted-marker"
t_assert_exit 0 grep -rnE -e "$scan" "$w/planted-shape"
t_assert_exit 0 grep -rnwE -e "$marker" "$w/planted-marker"

# ---- Briefs
for n in service mobile-app extra-aspect; do
  t_assert_exit 0 test -s "$KIT_BRIEFS/$n.md"
done
t_assert_exit 1 cmp -s "$KIT_BRIEFS/service.md" "$KIT_BRIEFS/mobile-app.md"
t_assert_exit 1 cmp -s "$KIT_BRIEFS/service.md" "$KIT_BRIEFS/extra-aspect.md"
t_assert_exit 1 cmp -s "$KIT_BRIEFS/mobile-app.md" "$KIT_BRIEFS/extra-aspect.md"
t_assert_exit 0 grep -q Android "$KIT_BRIEFS/mobile-app.md"
t_assert_exit 0 grep -qx '## Content moderation' "$KIT_BRIEFS/extra-aspect.md"

# ---- Missing input
rc=0
# shellcheck disable=SC2016 # the child shell expands these
"${BASH:-bash}" -c '. "$1"' _ "$kit/kit.sh" >"$w/out" 2>"$w/err" || rc=$?
t_assert_eq 1 "$rc" "kit.sh refuses to load without lib.sh"
t_assert_exit 0 grep -qF lib.sh "$w/err"

# ---- Mutation: this test must fail on a kit that leaves the home directory in place
if [ -z "${KIT_UNDER_TEST:-}" ]; then
  md="$(t_tmpdir)"
  cp -R "$kit" "$md/kit"
  grep -v 'kit:scratch-home' "$kit/kit.sh" >"$md/kit/kit.sh"
  t_assert_exit 1 cmp -s "$kit/kit.sh" "$md/kit/kit.sh"
  rc=0
  got="$(env -u KIT_CALLS PATH="$orig_path" KIT_UNDER_TEST="$md/kit" KIT_ROOT="$root" "${BASH:-bash}" "$self" 2>&1)" || rc=$?
  t_assert_eq 1 "$rc" "the test fails on a kit without the scratch home"
  t_assert_contains "$got" "FAIL: HOME is scratch after kit_repo" "the mutated kit fails the home assertion"
fi

after="$(snap)"
t_assert_eq "$before" "$after" "git status is unchanged by the test"
t_summary
