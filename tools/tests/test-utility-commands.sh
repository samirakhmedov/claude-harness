#!/usr/bin/env bash
# Tests for the relocated utility commands and fragments under plugins/harness/commands.
# Banned words are spelled in bracket form so this source never contains them.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

C="$root/plugins/harness/commands"
FR="$C/_fragments"
files="$C/review-diff.md $C/plan-summary.md $C/web-research.md $C/worktree-open.md $C/caveman.md $C/security.md $FR/critic-gate.md $FR/worktree.md $FR/resolve-diff-target.md"

# ---- every file exists and is non-empty
for f in $files; do
  if [ -s "$f" ]; then t_assert_eq 0 0 "non-empty $f"; else t_assert_eq 0 1 "missing or empty $f"; fi
done

# ---- command lint is clean on all nine files
# shellcheck disable=SC2086
t_assert_exit 0 bash "$root/tools/check-commands.sh" $files

# ---- fragment contract names appear verbatim
wt="$(cat "$FR/worktree.md")"
for k in NAME BASE MODE WORKTREE BRANCH ISOLATION new-branch existing-branch detached; do
  t_assert_contains "$wt" "$k" "worktree fragment names $k"
done
rd="$(cat "$FR/resolve-diff-target.md")"
for k in DIFF_PATH CHANGED_FILES REPO_PATH BASE_REF HEAD_REF SLUG -- --staged --base --range --commit --files; do
  t_assert_contains "$rd" "$k" "resolve-diff-target names $k"
done
cg="$(cat "$FR/critic-gate.md")"
for k in STAGE ARTEFACT_PATHS PRODUCER RUBRIC_PATH VERDICT ITER critic_cap "harness-ladder"; do
  t_assert_contains "$cg" "$k" "critic-gate names $k"
done

# ---- no numeric critic cap in the critic-gate prose
if grep -nE 'cap of [0-9]|[0-9]+ iterations|default [0-9]' "$FR/critic-gate.md" >/dev/null; then
  t_assert_eq 0 1 "numeric cap in critic-gate prose"
else
  t_assert_eq 0 0 "no numeric cap in critic-gate prose"
fi

# ---- plugin agent names are used and no inline fallback remains
rdiff="$(cat "$C/review-diff.md")"
t_assert_contains "$rdiff" "harness:review-lens"
t_assert_contains "$rdiff" "harness:review-synth"
t_assert_contains "$cg" "harness:fl-critic"
if grep -nE 'general-purpose' $files >/dev/null; then
  t_assert_eq 0 1 "inline general-purpose fallback present"
else
  t_assert_eq 0 0 "no inline general-purpose fallback"
fi

# ---- no retired name (V13 words) in any of the nine files
if grep -nE '[f]low-init|[a]gent-sandbox|IMPORT-[R]EFRESH|[f]low-bundle' $files >/dev/null; then
  t_assert_eq 0 1 "retired word present"
else
  t_assert_eq 0 0 "no retired word"
fi

# ---- plugin-root paths only: no canon-dir path and no legacy fragment names
if grep -nE '[.]agents/|_workflow-' $files >/dev/null; then
  t_assert_eq 0 1 "legacy path or fragment name present"
else
  t_assert_eq 0 0 "no legacy path or fragment name"
fi

t_summary
