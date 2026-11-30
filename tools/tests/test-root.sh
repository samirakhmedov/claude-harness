#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-root: resolution order, linked worktrees, the $HOME
# refusal and --ensure idempotency. Every case runs in scratch directories with a fake $HOME.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"
# shellcheck source=plugins/harness/lib/portable.sh
. "$repo_root/plugins/harness/lib/portable.sh"

BIN="$repo_root/plugins/harness/bin/harness-root"
work="$(h_realpath "$(t_tmpdir)")"
fakehome="$work/home"
mkdir -p "$fakehome/.claude"
# Keep git discovery inside the scratch area whatever TMPDIR is.
export GIT_CEILING_DIRECTORIES="$work"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset HARNESS_PROJECT_ROOT || true

# run_root <dir> [args...]: runs harness-root with cwd=dir and the fake HOME; prints stdout.
run_root() {
  local d="$1"
  shift
  (cd "$d" && HOME="$fakehome" "$BIN" "$@")
}

git_init() {
  git -C "$1" init -q
  git -C "$1" config user.email t@example.invalid
  git -C "$1" config user.name tester
}

# ---- git repository root and subdirectory
repo="$work/repo"
mkdir -p "$repo/sub/deep"
git_init "$repo"
t_assert_eq "$repo" "$(run_root "$repo")" "repo root"
t_assert_eq "$repo" "$(run_root "$repo/sub/deep")" "subdirectory resolves to the repo root"
t_assert_eq "$repo" "$(run_root "$work" --cwd "$repo/sub")" "--cwd option"

# ---- linked worktree returns the main checkout
printf 'x\n' >"$repo/f"
git -C "$repo" add f
git -C "$repo" commit -q -m init
git -C "$repo" worktree add -q "$work/linked" -b side
t_assert_eq "$repo" "$(run_root "$work/linked")" "linked worktree resolves to the main checkout"

# ---- non-git directory returns the directory itself
plain="$work/plain/inner"
mkdir -p "$plain"
t_assert_eq "$plain" "$(run_root "$plain")" "non-git dir returns PWD"

# ---- under a fake HOME that has .claude: still the directory, never HOME
proj="$fakehome/proj"
mkdir -p "$proj/src"
t_assert_eq "$proj/src" "$(run_root "$proj/src")" "dir under HOME with HOME/.claude returns PWD"

# ---- nearest ancestor with .tasks/
mkdir -p "$work/anc/.tasks" "$work/anc/a/b"
t_assert_eq "$work/anc" "$(run_root "$work/anc/a/b")" "ancestor containing .tasks"

# ---- a .tasks directory directly in HOME is not taken as a root
mkdir -p "$fakehome/.tasks" "$fakehome/other"
t_assert_eq "$fakehome/other" "$(run_root "$fakehome/other")" ".tasks in HOME is ignored"
rmdir "$fakehome/.tasks"

# ---- HARNESS_PROJECT_ROOT override, and a bad value falling through
mkdir -p "$work/forced"
t_assert_eq "$work/forced" "$(cd "$repo" && HOME="$fakehome" HARNESS_PROJECT_ROOT="$work/forced" "$BIN")" "HARNESS_PROJECT_ROOT wins"
t_assert_eq "$repo" "$(cd "$repo" && HOME="$fakehome" HARNESS_PROJECT_ROOT="$work/missing" "$BIN")" "bad HARNESS_PROJECT_ROOT is ignored"

# ---- HOME itself and / are refused with exit 2 and a message
rc=0
err="$(cd "$fakehome" && HOME="$fakehome" "$BIN" 2>&1 >/dev/null)" || rc=$?
t_assert_eq 2 "$rc" "HOME refused: exit code"
t_assert_contains "$err" "refusing" "HOME refused: message"
rc=0
err="$(cd / && HOME="$fakehome" "$BIN" 2>&1 >/dev/null)" || rc=$?
t_assert_eq 2 "$rc" "/ refused: exit code"
t_assert_contains "$err" "refusing /" "/ refused: message"
t_assert_exit 2 env HOME="$fakehome" HARNESS_PROJECT_ROOT="$fakehome" "$BIN" --cwd "$repo"
t_assert_exit 2 env HOME="$fakehome" "$BIN" --bogus
t_assert_exit 2 env HOME="$fakehome" "$BIN" --cwd "$work/does-not-exist"
# A refused run creates nothing.
(cd "$fakehome" && HOME="$fakehome" "$BIN" --ensure >/dev/null 2>&1) || true
t_assert_exit 1 test -e "$fakehome/.tasks"

# ---- --ensure in a git repository: creates .tasks, exclude entries exactly once
t_assert_eq "$repo" "$(run_root "$repo/sub" --ensure)" "--ensure prints the root"
t_assert_exit 0 test -d "$repo/.tasks"
run_root "$repo" --ensure >/dev/null
excl="$repo/.git/info/exclude"
t_assert_eq 1 "$(grep -cxF '.tasks/' "$excl")" ".tasks/ exclude entry once"
t_assert_eq 1 "$(grep -cxF '.worktrees/' "$excl")" ".worktrees/ exclude entry once"
t_assert_eq "" "$(git -C "$repo" status --porcelain --untracked-files=all | grep -F '.tasks' || true)" ".tasks is ignored by git"
# From a linked worktree the entries go to the shared exclude file and stay single.
run_root "$work/linked" --ensure >/dev/null
t_assert_eq 1 "$(grep -cxF '.tasks/' "$excl")" "linked worktree does not duplicate the entry"

# ---- exclude file without a trailing newline
repo2="$work/repo2"
mkdir -p "$repo2"
git_init "$repo2"
printf 'keep-me' >"$repo2/.git/info/exclude"
run_root "$repo2" --ensure >/dev/null
t_assert_eq 1 "$(grep -cxF 'keep-me' "$repo2/.git/info/exclude")" "existing exclude line preserved"
t_assert_eq 1 "$(grep -cxF '.tasks/' "$repo2/.git/info/exclude")" "entry added on its own line"

# ---- --ensure in a non-git directory: .tasks/.gitignore with "*"
nong="$work/nong"
mkdir -p "$nong"
run_root "$nong" --ensure >/dev/null
run_root "$nong" --ensure >/dev/null
t_assert_eq '*' "$(cat "$nong/.tasks/.gitignore")" "non-git .tasks/.gitignore content"
t_assert_eq 1 "$(wc -l <"$nong/.tasks/.gitignore" | tr -d ' ')" "non-git .gitignore written once"

t_summary
