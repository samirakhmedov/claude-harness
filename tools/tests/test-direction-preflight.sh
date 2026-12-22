#!/usr/bin/env bash
# Test of the guard of `harness-preflight --stage prepare --ensure-isolation` against approved direction pages that
# are not committed: which pages refuse the worktree (exit 13, nothing created), which calls pass (committed pages,
# no page, drafts only, in place, a resumed task), a refused check, stderr of a passing check, an old python3 and a
# project with its own pages directory. All work is on scratch repositories with a scratch home and data directory;
# the real workspace and home directory are never touched.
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

unset HARNESS_MAIN_BRANCH HARNESS_DIRECTION_SELF_ROOT HARNESS_PREFLIGHT HARNESS_PROFILE IS_SANDBOX SANDBOX_NAME \
  CLAUDE_PLUGIN_DATA HARNESS_FAKE_HOSTNAME HARNESS_FAKE_UNAME_S HARNESS_DRIVER_DIRS
kit_repo
PF="$root/plugins/harness/bin/harness-preflight"
DOCTOR="$root/plugins/harness/bin/harness-doctor"
fx="$here/fixtures/direction/applicable"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
real_py="$(command -v python3)"
real_git="$(command -v git)"

cp -R "$here/fixtures/preflight/plugin-root" "$w/plugin-root"
mkdir -p "$w/plugin-root/.claude-plugin"
printf '{"name":"harness","version":"1.0.0"}\n' >"$w/plugin-root/.claude-plugin/plugin.json"

# ---- Fakes. The python3 and git stubs pass everything to the real tool unless their switch is on.
mkdir -p "$w/bin"
mkfake() { # name body
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$w/bin/$1"
  chmod +x "$w/bin/$1"
}
mkfake claude 'echo "2.1.322 (Claude Code)"'
# shellcheck disable=SC2016 # literal payload: the stub expands it when it runs
mkfake docker 'case "${1:-}" in --version) echo "Docker version 27.0.1, build fake" ;; info) exit 1 ;; *) exit 0 ;; esac'
mkfake ssh 'exit 1'
# shellcheck disable=SC2016 # literal payload: the stub expands it when it runs
mkfake python3 "real=$(printf '%q' "$real_py")"'
if [ "${PF_OLD_PY:-0}" = 1 ]; then
  case "$*" in
    -V | --version | "-I -V") echo "Python 3.10.12"; exit 0 ;;
    *version_info*) exit 1 ;;
  esac
fi
exec "$real" "$@"'
# shellcheck disable=SC2016 # literal payload: the stub expands it when it runs
mkfake git "real=$(printf '%q' "$real_git")"'
if [ "${PF_GIT_WARN:-0}" = 1 ]; then
  case " $* " in
    *" hash-object "*) echo "warning: planted" >&2 ;;
  esac
fi
exec "$real" "$@"'
export PF_OLD_PY=0 PF_GIT_WARN=0
export PATH="$w/bin:$PATH"

# The capability file is written with every stub on PATH: the preflight compares the command -v results with it.
"$BASH" "$DOCTOR" write --data-dir "$HARNESS_HOME" --plugin-root "$w/plugin-root" >/dev/null 2>&1

t_assert_eq "$w/bin/python3" "$(command -v python3)" "the python3 stub is first on PATH"
t_assert_eq "Python 3.10.12" "$(PF_OLD_PY=1 python3 -I -V)" "the python3 stub reports an old version"
t_assert_exit 1 env PF_OLD_PY=1 python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'

# ---- Helpers
# newproj <name>: a new repository on main with one empty commit; sets P.
newproj() {
  P="$w/$1"
  mkdir -p "$P"
  git -C "$P" init -q
  git -C "$P" symbolic-ref HEAD refs/heads/main
  git -C "$P" commit -q --allow-empty -m initial
  mkdir -p "$P/.tasks" "$P/.git/info"
  printf '.tasks/\n.worktrees/\n' >>"$P/.git/info/exclude"
}

# put_page <repo> <dir> <name> <fixture>
put_page() {
  mkdir -p "$1/$2"
  cp "$fx/pages/$4" "$1/$2/$3"
}

# commit_path <repo> <path>
commit_path() {
  git -C "$1" add -- "$2"
  git -C "$1" commit -q -m page
}

# run_pf <task-id> [extra args...]: sets RC, OUT (stdout), ERR (stderr) and HEAD_BEFORE.
run_pf() {
  local id="$1"
  shift
  HEAD_BEFORE="$(git -C "$P" rev-parse HEAD)"
  RC=0
  HARNESS_PROJECT_ROOT="$P" "$BASH" "$PF" --stage prepare --task "$id" --ensure-isolation \
    --plugin-root "$w/plugin-root" --cwd "$P" "$@" </dev/null >"$w/out" 2>"$w/err" || RC=$?
  OUT="$(cat "$w/out")"
  ERR="$(cat "$w/err")"
}

# assert_passed <label> <isolation>
assert_passed() {
  t_assert_eq 0 "$RC" "$1: exit (stderr: $ERR)"
  t_assert_contains "$OUT" "ISOLATION=$2" "$1: isolation"
}

# assert_refused <label> <task-id> <text>...: exit 13, one cause line with every text, and nothing created.
assert_refused() {
  local label="$1" id="$2" text
  shift 2
  t_assert_eq 13 "$RC" "$label: exit (stderr: $ERR)"
  t_assert_eq "" "$OUT" "$label: stdout is empty"
  t_assert_eq 1 "$(wc -l <"$w/err" | tr -d ' ')" "$label: one line on stderr: $ERR"
  t_assert_eq "harness-preflight:" "${ERR%% *}" "$label: prefix of the cause line"
  for text in "$@"; do
    t_assert_contains "$ERR" "$text" "$label: cause line"
  done
  t_assert_eq no "$([ -e "$P/.worktrees/$id" ] && echo yes || echo no)" "$label: no worktree directory"
  t_assert_eq no "$([ -e "$P/.tasks/$id/state.json" ] && echo yes || echo no)" "$label: no state.json"
  t_assert_eq 1 "$(git -C "$P" worktree list | wc -l | tr -d ' ')" "$label: one worktree"
  t_assert_eq "$HEAD_BEFORE" "$(git -C "$P" rev-parse HEAD)" "$label: HEAD unchanged"
}

# assert_no_branch <label> <task-id>
assert_no_branch() {
  t_assert_exit 1 git -C "$P" show-ref --verify -q "refs/heads/$2"
}

# ---- untracked approved page, then the same call after the commit
newproj untracked
id=ABC-201-untracked
put_page "$P" docs/direction approved.md approved.md
run_pf "$id"
assert_refused "untracked page" "$id" docs/direction/approved.md commit
assert_no_branch "untracked page" "$id"
commit_path "$P" docs/direction/approved.md
run_pf "$id"
assert_passed "after the commit" worktree
t_assert_exit 0 cmp -s "$P/docs/direction/approved.md" "$P/.worktrees/$id/docs/direction/approved.md"
t_assert_eq yes "$([ -f "$P/.tasks/$id/state.json" ] && echo yes || echo no)" "after the commit: state.json exists"
t_assert_exit 0 git -C "$P" show-ref --verify -q "refs/heads/$id"

# ---- changed approved page
newproj changed
id=ABC-202-changed
put_page "$P" docs/direction approved.md approved.md
commit_path "$P" docs/direction/approved.md
printf 'a later line\n' >>"$P/docs/direction/approved.md"
run_pf "$id"
assert_refused "changed page" "$id" docs/direction/approved.md
assert_no_branch "changed page" "$id"
commit_path "$P" docs/direction/approved.md
run_pf "$id"
assert_passed "after committing the change" worktree
t_assert_exit 0 grep -qxF 'a later line' "$P/.worktrees/$id/docs/direction/approved.md"

# ---- two uncommitted pages are named on one line
newproj two-pages
id=ABC-203-two-pages
put_page "$P" docs/direction first.md approved.md
put_page "$P" docs/direction second.md approved.md
run_pf "$id"
assert_refused "two pages" "$id" docs/direction/first.md docs/direction/second.md
assert_no_branch "two pages" "$id"

# ---- no approved page: not stopped, also with an old python3
newproj no-page
PF_OLD_PY=1
run_pf ABC-204-no-page
assert_passed "no page" worktree

newproj draft-only
put_page "$P" docs/direction draft.md draft.md
run_pf ABC-205-draft-only
assert_passed "draft only" worktree

newproj old-python
id=ABC-206-old-python
put_page "$P" docs/direction approved.md approved.md
run_pf "$id"
assert_refused "old python3" "$id" docs/direction/approved.md
assert_no_branch "old python3" "$id"
PF_OLD_PY=0

# ---- in place
newproj in-place
id=ABC-207-in-place
put_page "$P" docs/direction approved.md approved.md
run_pf "$id" --in-place
assert_passed "in place" in-place
t_assert_eq yes "$([ -f "$P/.tasks/$id/state.json" ] && echo yes || echo no)" "in place: state.json exists"
t_assert_eq no "$([ -e "$P/.worktrees/$id" ] && echo yes || echo no)" "in place: no worktree directory"

# ---- a check that cannot answer refuses too
newproj linked-page
id=ABC-208-linked-page
mkdir -p "$P/docs/direction"
cp "$fx/pages/approved.md" "$P/linked-target.md"
ln -s "$P/linked-target.md" "$P/docs/direction/a.md"
run_pf "$id"
assert_refused "linked page" "$id" "symbolic link"
assert_no_branch "linked page" "$id"

newproj no-card
id=ABC-209-no-card
mkdir -p "$P/.tasks/$id"
printf '# Task\n\n## Project context\n' >"$P/.tasks/$id/task.md"
run_pf "$id"
assert_refused "project brief without card" "$id" HARNESS_BOARD_DIR
assert_no_branch "project brief without card" "$id"

# ---- a resumed task creates no worktree, so nothing is checked
newproj resumed
id=ABC-210-resumed
run_pf "$id"
assert_passed "first run" worktree
put_page "$P" docs/direction approved.md approved.md
run_pf "$id"
assert_passed "resumed task" worktree

# ---- an existing branch is not turned into a worktree and is left where it is
newproj old-branch
id=ABC-211-old-branch
git -C "$P" branch "$id"
old="$(git -C "$P" rev-parse "refs/heads/$id")"
put_page "$P" docs/direction approved.md approved.md
run_pf "$id"
assert_refused "existing branch" "$id" docs/direction/approved.md
t_assert_eq "$old" "$(git -C "$P" rev-parse "refs/heads/$id")" "existing branch: still at its commit"

# ---- stderr of a passing check is not taken for a page
newproj git-warning
id=ABC-212-git-warning
put_page "$P" docs/direction approved.md approved.md
commit_path "$P" docs/direction/approved.md
planted="$(PF_GIT_WARN=1 git -C "$P" hash-object -- docs/direction/approved.md 2>&1 >/dev/null)"
t_assert_contains "$planted" "warning: planted" "the git stub prints the warning"
PF_GIT_WARN=1
run_pf "$id"
PF_GIT_WARN=0
assert_passed "git warning" worktree

# ---- a project with its own pages directory, found through the card
P="$KIT_REPO"
id=ABC-001-add-cart
mkdir -p "$P/.tasks/ABC-900-shop" "$HARNESS_BOARD_DIR/cards"
cp "$fx/project/flow-config.json" "$P/.tasks/ABC-900-shop/flow-config.json"
cp "$fx/cards/with-project.md" "$HARNESS_BOARD_DIR/cards/$id.md"
put_page "$P" design/pages approved.md approved.md
run_pf "$id"
assert_refused "project pages directory" "$id" design/pages/approved.md
assert_no_branch "project pages directory" "$id"

t_summary
