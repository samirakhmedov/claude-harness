#!/usr/bin/env bash
# Behaviour test of the class intake of FR-13: the direction context block of commands/task.md, taken from that file
# and run as written on a scratch project (page selection, appended bytes, resume, nothing selected, refused input),
# and the class profiles of harness-ladder. Runs offline and writes only in scratch. It does not prove that a model
# follows the command text.
# shellcheck disable=SC2016 # literal Markdown and shell text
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

unset HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
kit_repo

cmd="$root/plugins/harness/commands/task.md"
L="$root/plugins/harness/bin/harness-ladder"
fx="$here/fixtures/direction/class-intake"
ctx="$here/fixtures/direction/context"
io="$(t_tmpdir)"
io="$(cd "$io" && pwd -P)"
work="$(t_tmpdir)"
work="$(cd "$work" && pwd -P)"

# block_of <file> <out>: writes the fenced blocks that hold the context call to <out> and prints their count.
block_of() {
  : >"$2"
  awk -v needle='harness-direction" context ' -v out="$2" '
    /^[[:space:]]*```/ {
      if (inside && index(block, needle)) { printf "%s", block >out; count++ }
      inside = !inside
      block = ""
      next
    }
    inside { block = block $0 "\n" }
    END { print count + 0 }
  ' "$1"
}

t_assert_eq 1 "$(block_of "$cmd" "$io/block.sh")" "task.md holds one block with the context call"
sed -e 's|<tree>|$TREE|g' -e 's|<path>\.\.\.|"$@"|' "$io/block.sh" >"$io/context.sh"
t_assert_eq 0 "$(grep -c '<' "$io/context.sh" || true)" "every placeholder is replaced"
t_assert_contains "$(cat "$io/context.sh")" '"$@"' "the block takes the paths"
t_assert_contains "$(cat "$io/context.sh")" '$TREE' "the block takes the tree"

mkdir -p "$KIT_REPO/docs/direction"
cp "$ctx"/pages/*.md "$KIT_REPO/docs/direction/"

# new_task <id>: sets T to a new task directory whose task.md holds the brief, and keeps a copy in $io/before.
new_task() {
  T="$KIT_REPO/.tasks/$1"
  mkdir -p "$T"
  {
    printf '# %s\n\n' "$1"
    cat "$fx/brief.md"
  } >"$T/task.md"
  cp "$T/task.md" "$io/before"
}

# run_block <script> <tree> <task dir> <path>...: sets RC and writes $io/out and $io/err.
run_block() {
  local script="$1" tree="$2" task="$3"
  shift 3
  RC=0
  TREE="$tree" TASK_DIR="$task" CLAUDE_PLUGIN_ROOT="$root/plugins/harness" \
    "$BASH" "$script" "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
}

# joined <file>...: the files with one empty line between two of them.
joined() {
  local file first=1
  for file in "$@"; do
    [ "$first" -eq 1 ] || echo
    cat "$file"
    first=0
  done
}

# Named path.
new_task DEMO-001-named-path
cat "$T/task.md" "$fx/section-head.md" "$ctx/expected/app.md" >"$io/want"
run_block "$io/context.sh" "$KIT_REPO" "$T" app/main.kt
t_assert_eq 0 "$RC" "named path: exit"
t_assert_exit 0 cmp "$io/want" "$T/task.md"
for absent in SENTINEL-SUPERSEDED SENTINEL-DRAFT SENTINEL-SKIPPED SENTINEL-UNBOUND SENTINEL-DOCS SENTINEL-SOURCE; do
  t_assert_not_contains "$(cat "$T/task.md")" "$absent" "named path"
done

# Resume: the section is there, so no path appends it again.
cp "$T/task.md" "$io/before"
for again in app/main.kt '**'; do
  run_block "$io/context.sh" "$KIT_REPO" "$T" "$again"
  t_assert_eq 0 "$RC" "resume [$again]: exit"
  t_assert_exit 0 cmp "$io/before" "$T/task.md"
done

# Select all.
new_task DEMO-002-select-all
{
  cat "$T/task.md" "$fx/section-head.md"
  joined "$ctx/expected/app.md" "$ctx/pages/docs.md" "$ctx/expected/source.md" "$ctx/pages/unbound.md"
} >"$io/want"
run_block "$io/context.sh" "$KIT_REPO" "$T" '**'
t_assert_eq 0 "$RC" "select all: exit"
t_assert_exit 0 cmp "$io/want" "$T/task.md"
for absent in SENTINEL-DRAFT SENTINEL-SKIPPED SENTINEL-SUPERSEDED SENTINEL-OLD-LAYOUT; do
  t_assert_not_contains "$(cat "$T/task.md")" "$absent" "select all"
done

# Nothing governs the path: no section, not even the heading.
new_task DEMO-003-nothing-governs
run_block "$io/context.sh" "$KIT_REPO" "$T" README.md
t_assert_eq 0 "$RC" "nothing governs: exit"
t_assert_exit 0 cmp "$io/before" "$T/task.md"

# Failing input: an approved page that does not parse, and a tree that does not exist.
mkdir -p "$work/bad-page/docs/direction"
cp "$ctx/pages/app.md" "$work/bad-page/docs/direction/"
printf '\n## Notes\n' >>"$work/bad-page/docs/direction/app.md"

# fails_closed <case> <task id> <tree>: exit 1 and an unchanged task.md.
fails_closed() {
  new_task "$2"
  run_block "$io/context.sh" "$3" "$T" app/main.kt
  t_assert_eq 1 "$RC" "$1: exit"
  t_assert_exit 0 cmp "$io/before" "$T/task.md"
}
fails_closed "page that does not parse" DEMO-004-bad-page "$work/bad-page"
fails_closed "tree does not exist" DEMO-005-no-tree "$work/absent"

# The class profiles that the command reads.
for name in fix change feature; do
  RC=0
  "$L" class "$name" >"$io/class.json" 2>"$io/err" || RC=$?
  t_assert_eq 0 "$RC" "harness-ladder class $name: exit"
  t_assert_eq "$name" "$(jq -r .class "$io/class.json")" "harness-ladder class $name: class"
done
t_assert_exit 2 "$L" class bogus

# Planted proofs: without the call no block is found, and without the heading guard a second run appends again.
grep -vF 'harness-direction" context ' "$cmd" >"$io/no-call.md" || true
t_assert_eq 0 "$(block_of "$io/no-call.md" "$io/no-call.sh")" "a command without the call holds no block"

sed 's/^\([[:space:]]*\)grep -qxF .## Direction context. .*|| {$/\1false || {/' "$io/context.sh" >"$io/no-guard.sh"
t_assert_exit 1 cmp "$io/context.sh" "$io/no-guard.sh"
new_task DEMO-006-no-guard
for run in first second; do
  run_block "$io/no-guard.sh" "$KIT_REPO" "$T" app/main.kt
  t_assert_eq 0 "$RC" "no guard, $run run: exit"
done
t_assert_eq 2 "$(grep -cxF '## Direction context' "$T/task.md" || true)" "no guard: two headings"

t_summary
