# shellcheck shell=bash
# Git helpers shared by harness-preflight, harness-merge, harness-commit and the card loop. Sourced, never executed.
#
# Strict mode: the card loop runs git for a card outside the sandbox (see bin/harness-card-git). The card can write
# its state.json, its worktree and the file <worktree>/.git, so in strict mode none of them is trusted:
# HARNESS_CARD_ROOT and HARNESS_CARD_ID, set by the loop, name the project root and the card, the task directory, the
# branch and the worktree must be the ones that follow from them, and the git directory of the worktree is looked up
# in <root>/.git/worktrees, which the sandbox does not let a card write.
#
# Record of the card loop: the ref refs/harness/loop/<main> holds where the card loop left main. The sandbox denies
# sessions its directory, so it is trusted where state.json is not, and cg_record_check is the only test of it.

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

# cg_main_branch ROOT: prints the first branch that exists of $HARNESS_MAIN_BRANCH, main and master; returns 1 and
# prints nothing when there is none.
cg_main_branch() {
  local root="$1" c
  for c in "${HARNESS_MAIN_BRANCH:-}" main master; do
    [ -n "$c" ] || continue
    if git -C "$root" rev-parse --verify --quiet "refs/heads/$c" >/dev/null; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  return 1
}

# cg_record_ref MAIN: prints the name of the record ref of that branch.
cg_record_ref() {
  local main="$1"
  printf 'refs/harness/loop/%s\n' "$main"
}

# cg_record_check ROOT MAIN: returns 0 when main is where the record says, 1 when it is not (the detail lines go to
# stdout) and 2 when there is no record.
cg_record_check() {
  local root="$1" main="$2" record head list
  # tested before any git command: the file makes git answer from another repository
  if [ -e "$root/.git/commondir" ] || [ -L "$root/.git/commondir" ]; then
    printf 'the git directory of the project is redirected: %s/.git/commondir exists (remove the file after you checked it)\n' "$root"
    return 1
  fi
  record="$(git -C "$root" rev-parse --verify --quiet "$(cg_record_ref "$main")")" || return 2
  head="$(git -C "$root" rev-parse --verify --quiet "refs/heads/$main" || true)"
  [ "$head" != "$record" ] || return 0
  # a replace ref must not hide a commit from the list
  list="$(git -C "$root" --no-replace-objects log --format='%h %s' "$record..refs/heads/$main" 2>/dev/null)" || list=""
  if [ -n "$list" ]; then
    printf '%s\n' "$list"
  else
    printf '%s is at %s, the loop left it at %s\n' "$main" "${head:-no commit}" "$record"
  fi
  return 1
}

# cg_record_advance ROOT MAIN OLD NEW: moves the record from OLD to NEW (compare and swap); returns the status of git.
cg_record_advance() {
  local root="$1" main="$2" old="$3" new="$4"
  git -C "$root" update-ref "$(cg_record_ref "$main")" "$new" "$old" >/dev/null 2>&1
}
