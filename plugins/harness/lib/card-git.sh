# shellcheck shell=bash
# Git helpers shared by harness-preflight, harness-merge, harness-commit and the card loop. Sourced, never executed.
#
# Strict mode: the card loop runs git for a card outside the sandbox (see bin/harness-card-git). The card can write
# its state.json, its worktree and the file <worktree>/.git, so in strict mode none of them is trusted:
# HARNESS_CARD_ROOT and HARNESS_CARD_ID, set by the loop, name the project root and the card, the task directory, the
# branch and the worktree must be the ones that follow from them, and the git directory of the worktree is looked up
# in <root>/.git/worktrees, which the sandbox does not let a card write.

# cg_strict: true when the card loop runs this script for a card.
cg_strict() { [ -n "${HARNESS_CARD_ID:-}" ] && [ -n "${HARNESS_CARD_ROOT:-}" ]; }

# cg_error_line TEXT: prints the line of a git output that names the error. Git prints progress first
# (`Preparing worktree ...`, `Rebasing (1/2)`), so the first line hides the cause. Order: fatal, conflict, error, and
# without any of them every line but the hints, joined with `; `.
cg_error_line() {
  printf '%s\n' "$1" | tr '\r' '\n' | awk '
    /^fatal:/ && f == "" { f = $0 }
    /^CONFLICT / && c == "" { c = $0 }
    /^error:/ && e == "" { e = $0 }
    /[^[:space:]]/ && !/^hint:/ { l = l (l == "" ? "" : "; ") $0 }
    END { print (f != "" ? f : c != "" ? c : e != "" ? e : l) }'
}

# cg_wt_gitdir ROOT WORKTREE: prints the git directory registered for the worktree; never reads <worktree>/.git.
cg_wt_gitdir() {
  local root="$1" wt="$2" f line
  for f in "$root"/.git/worktrees/*/gitdir; do
    [ -f "$f" ] || continue
    line=""
    IFS= read -r line <"$f" || true
    [ "${line##*/}" = .git ] || continue
    line="$(h_realpath "${line%/.git}" 2>/dev/null)" || continue
    if [ "$line" = "$wt" ]; then
      printf '%s\n' "${f%/gitdir}"
      return 0
    fi
  done
  return 1
}

# cg_strict_check TASK_DIR BRANCH WORKTREE: strict mode only; sets CG_GITDIR, or sets CG_CAUSE and returns 1 when a
# recorded value is not the one of this card.
# shellcheck disable=SC2034 # both variables are read by the script that sources this file
cg_strict_check() {
  local root="$HARNESS_CARD_ROOT" id="$HARNESS_CARD_ID"
  CG_CAUSE="the task directory is not $root/.tasks/$id"
  [ "$1" = "$root/.tasks/$id" ] || return 1
  CG_CAUSE="state.json records branch '$2', a card uses only its own branch $id"
  [ "$2" = "$id" ] || return 1
  CG_CAUSE="state.json records worktree '$3', a card uses only $root/.worktrees/$id"
  [ "$(h_realpath "$3" 2>/dev/null || true)" = "$root/.worktrees/$id" ] || return 1
  CG_CAUSE="$root/.worktrees/$id is not a registered worktree of $root"
  CG_GITDIR="$(cg_wt_gitdir "$root" "$root/.worktrees/$id")" || return 1
}
