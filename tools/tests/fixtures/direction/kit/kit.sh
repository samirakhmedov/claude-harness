#!/usr/bin/env bash
# Helper of the direction test kit. Source it after tools/tests/lib.sh; never execute it.
# Sourcing exports KIT_DIR, KIT_ROOT (a preset value is kept) and KIT_BRIEFS and changes nothing else.
#   kit_stubs   puts stubs/{claude,curl,wget} first on PATH, exports KIT_CALLS (a new empty call record)
#               and unsets KIT_CLAUDE_REPLAY.
#   kit_repo    builds a scratch git project with its own home, data directory, board and run directory,
#               installing the stubs first when needed. Exports KIT_REPO, KIT_RUN_DIR, HARNESS_HOME,
#               HARNESS_PROJECT_ROOT, HARNESS_BOARD_DIR, the home directory and the git variables.
#   kit_secret  prints a secret-shaped string assembled at run time.
# Call kit_stubs and kit_repo directly, never in $(...) or a pipeline: their exports would stay in the
# subshell and the test would keep the real home directory.

if ! declare -F t_tmpdir >/dev/null 2>&1; then
  echo "kit.sh: source tools/tests/lib.sh before this file" >&2
  return 1
fi

KIT_DIR="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
: "${KIT_ROOT:=$(cd "$KIT_DIR/../../../../.." && pwd -P)}"
KIT_BRIEFS="$KIT_DIR/briefs"
export KIT_DIR KIT_ROOT KIT_BRIEFS

# kit__stubs_ok: succeeds only when all three names resolve to the kit stubs.
kit__stubs_ok() {
  local n
  for n in claude curl wget; do
    [ "$(command -v "$n" || true)" = "$KIT_DIR/stubs/$n" ] || return 1
  done
}

kit_stubs() {
  local d
  d="$(t_tmpdir)" || return 1
  [ -n "$d" ] || return 1
  : >"$d/calls" || return 1
  export KIT_CALLS="$d/calls"
  export PATH="$KIT_DIR/stubs:$PATH"
  unset KIT_CLAUDE_REPLAY
  if ! kit__stubs_ok; then
    echo "kit_stubs: claude, curl and wget do not all resolve to $KIT_DIR/stubs" >&2
    return 1
  fi
}

kit_repo() {
  local base home
  if [ ! -f "${KIT_CALLS:-}" ] || ! kit__stubs_ok; then
    kit_stubs || return 1
  fi

  base="$(t_tmpdir)" || return 1
  # An empty value would make cd stay in the current, real repository.
  [ -n "$base" ] || return 1
  base="$(cd "$base" && pwd -P)" || return 1
  home="$base/home"
  mkdir -p "$home" "$base/hh" "$base/proj/.night" || return 1
  export KIT_REPO="$base/proj"
  export KIT_RUN_DIR="$KIT_REPO/.night"

  export HOME="$home" # kit:scratch-home
  export HARNESS_HOME="$base/hh"
  export HARNESS_PROJECT_ROOT="$KIT_REPO"
  export HARNESS_BOARD_DIR="$KIT_REPO/board"

  # Inherited git variables would point git, or its objects, outside the scratch project.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY XDG_CONFIG_HOME
  : >"$home/gitconfig" || return 1
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_CONFIG_GLOBAL="$home/gitconfig"
  export GIT_AUTHOR_NAME=Tester GIT_COMMITTER_NAME=Tester
  export GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_EMAIL=tester@example.invalid

  git -C "$KIT_REPO" init -q || return 1
  git -C "$KIT_REPO" symbolic-ref HEAD refs/heads/main || return 1
  printf 'base\n' >"$KIT_REPO/base.txt" || return 1
  git -C "$KIT_REPO" add base.txt || return 1
  git -C "$KIT_REPO" commit -q -m initial || return 1
  mkdir -p "$KIT_REPO/.git/info" || return 1
  printf '.tasks/\n.worktrees/\n.night/\nboard/\n.harness/\n' >>"$KIT_REPO/.git/info/exclude" || return 1
  "$KIT_ROOT/plugins/harness/bin/harness-board" --board-dir "$HARNESS_BOARD_DIR" init >/dev/null || return 1
}

# kit_secret: the value is assembled here so that no source line has the shape of a secret.
kit_secret() {
  local pre body=""
  pre="gh"
  pre="${pre}p_"
  for _ in 1 2 3; do
    body="${body}a1B2c3D4e5F6"
  done
  printf '%s%s\n' "$pre" "$body"
}
