#!/usr/bin/env bash
# Test of `harness-direction page write` on the page-write fixtures and on scratch copies of them: the pages directory
# of the project, the refusal of a draft over an approved or not-applicable page, the lint on write, a card worktree as
# the tree, missing and unreadable input, and usage errors. Every refused or failed call leaves the tree as it was.
# Runs offline and writes only in scratch. It asserts nothing about shipped aspect data.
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

data="$here/fixtures/direction/page-lint/data"
export HARNESS_DIRECTION_DATA_ROOT="$data"
entry="$root/plugins/harness/bin/harness-direction"
io="$(t_tmpdir)"

fx="$here/fixtures/direction/page-write"
file=architecture-and-stack.md
approved="$fx/approved/$file"
draft="$fx/draft/$file"
inapplicable="$fx/not-applicable/$file"
good="$fx/second-good/data.md"
malformed="$fx/second-malformed/data.md"
with_superseded="$here/fixtures/direction/page-lint/pages/$file"
applicable="$here/fixtures/direction/applicable"

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

write_page() { capture "$BASH" "$entry" page write "$@"; }

# snapshot <dir>: every path below the directory and the checksum of every file.
snapshot() {
  find "$1" | LC_ALL=C sort
  find "$1" -type f -exec cksum {} + | LC_ALL=C sort
}

# unprinted <label> <string>: neither stream of the last run holds the string, which a failure does not echo.
unprinted() {
  local found=no
  case "$OUT$ERR" in *"$2"*) found=yes ;; esac
  t_assert_eq no "$found" "$1: a planted string is printed"
}

# tree_with <page file>: prints a scratch tree that holds a copy of the page in the default pages directory.
tree_with() {
  local d
  d="$(t_tmpdir)" || return 1
  mkdir -p "$d/docs/direction" || return 1
  cp "$1" "$d/docs/direction/${1##*/}" || return 1
  printf '%s\n' "$d"
}

# scratch_copy <file> <name>: prints a copy of the file under that name in its own scratch directory.
scratch_copy() {
  local d
  d="$(t_tmpdir)" || return 1
  cp "$1" "$d/$2" || return 1
  printf '%s\n' "$d/$2"
}

# reworded <page> <sed script>: prints a scratch copy of the page, edited by the script, under the same file name.
reworded() {
  local d
  d="$(t_tmpdir)" || return 1
  sed "$2" "$1" >"$d/${1##*/}" || return 1
  printf '%s\n' "$d/${1##*/}"
}

# expect_written <label>: exit 0 and nothing printed.
expect_written() {
  t_assert_eq 0 "$RC" "$1: exit"
  t_assert_eq "" "$OUT" "$1: stdout"
  t_assert_eq "" "$ERR" "$1: stderr"
}

# expect_kept <label> <exit> <reason> <tree> <arguments...>: the call ends with that code, names the reason on
# stderr and leaves the tree as it was.
expect_kept() {
  local label="$1" code="$2" reason="$3" tree="$4" before
  shift 4
  before="$(snapshot "$tree")"
  write_page "$@"
  t_assert_eq "$code" "$RC" "$label: exit"
  t_assert_eq "" "$OUT" "$label: stdout"
  t_assert_contains "$ERR" "$reason" "$label: stderr"
  t_assert_eq "$before" "$(snapshot "$tree")" "$label: the tree changed"
}

# no_temp_files <label> <pages dir>
no_temp_files() {
  local left
  left="$(find "$2" -name '.*.tmp')"
  t_assert_eq "" "$left" "$1: a temporary file is left"
}

# ---- The pages directory
tree="$(t_tmpdir)"
write_page --tree "$tree" "$approved"
expect_written "no directory flag"
t_assert_exit 0 cmp "$approved" "$tree/docs/direction/$file"
no_temp_files "successful write" "$tree/docs/direction"

project="$(t_tmpdir)"
cp "$applicable/project/flow-config.json" "$project/flow-config.json"
tree="$(t_tmpdir)"
mkdir -p "$tree/design/pages"
write_page --tree "$tree" --project-dir "$project" "$approved"
expect_written "--project-dir with pages_dir"
t_assert_exit 0 cmp "$approved" "$tree/design/pages/$file"
t_assert_exit 1 test -e "$tree/docs/direction"

project="$(t_tmpdir)"
printf '{}\n' >"$project/flow-config.json"
tree="$(t_tmpdir)"
write_page --tree "$tree" --project-dir "$project" "$approved"
expect_written "--project-dir with a config without pages_dir"
t_assert_exit 0 cmp "$approved" "$tree/docs/direction/$file"

project="$(t_tmpdir)"
tree="$(t_tmpdir)"
write_page --tree "$tree" --project-dir "$project" "$approved"
expect_written "--project-dir without flow-config.json"
t_assert_exit 0 cmp "$approved" "$tree/docs/direction/$file"

mkdir -p "$KIT_REPO/.tasks/ABC-001-add-cart" "$KIT_REPO/.tasks/ABC-900-shop" "$HARNESS_BOARD_DIR/cards"
cp "$applicable/cards/with-project.md" "$HARNESS_BOARD_DIR/cards/ABC-001-add-cart.md"
cp "$applicable/project/flow-config.json" "$KIT_REPO/.tasks/ABC-900-shop/flow-config.json"
tree="$(t_tmpdir)"
mkdir -p "$tree/design/pages"
write_page --tree "$tree" --task-dir "$KIT_REPO/.tasks/ABC-001-add-cart" "$approved"
expect_written "--task-dir of a card with a project"
t_assert_exit 0 cmp "$approved" "$tree/design/pages/$file"
t_assert_exit 1 test -e "$tree/docs/direction"

# ---- A draft does not replace a page that is kept
kept_reason="approved or not-applicable"
tree="$(tree_with "$approved")"
expect_kept "draft over approved" 1 "$kept_reason" "$tree" --tree "$tree" "$draft"
t_assert_exit 0 cmp "$approved" "$tree/docs/direction/$file"
no_temp_files "refused write" "$tree/docs/direction"

tree="$(tree_with "$inapplicable")"
expect_kept "draft over not-applicable" 1 "$kept_reason" "$tree" --tree "$tree" "$draft"
t_assert_exit 0 cmp "$inapplicable" "$tree/docs/direction/$file"

tree="$(t_tmpdir)"
expect_kept "malformed second candidate" 1 "approval must be draft, approved or not-applicable" "$tree" \
  --tree "$tree" "$draft" "$malformed"
t_assert_exit 1 test -e "$tree/docs"

tree="$(tree_with "$approved")"
expect_kept "refused second candidate" 1 "$kept_reason" "$tree" --tree "$tree" "$good" "$draft"
t_assert_exit 1 test -e "$tree/docs/direction/data.md"
t_assert_exit 0 cmp "$approved" "$tree/docs/direction/$file"

tree="$(t_tmpdir)"
write_page --tree "$tree" "$draft" "$good"
expect_written "two clean candidates"
t_assert_exit 0 cmp "$draft" "$tree/docs/direction/$file"
t_assert_exit 0 cmp "$good" "$tree/docs/direction/data.md"

# ---- Replacements that are allowed
# replaced <label> <old page> <candidate>: the page holds the old page first and the candidate afterwards.
replaced() {
  local tree
  tree="$(tree_with "$2")"
  t_assert_exit 1 cmp "$2" "$3"
  write_page --tree "$tree" "$3"
  expect_written "$1"
  t_assert_exit 0 cmp "$3" "$tree/docs/direction/$file"
}
replaced "draft over draft" "$draft" "$(reworded "$draft" 's/as two processes/as three processes/')"
replaced "approved over approved" "$approved" "$(reworded "$approved" 's/stays one process/remains one process/')"
replaced "approved over not-applicable" "$inapplicable" "$approved"
replaced "approved over draft" "$draft" "$approved"

# ---- Lint on write
tree="$(tree_with "$with_superseded")"
expect_kept "dropped superseded entry" 1 page-superseded-deleted "$tree" --tree "$tree" "$approved"

planted="$(kit_secret)"
secret_page="$(scratch_copy "$approved" "$file")"
printf 'Token %s\n' "$planted" >>"$secret_page"
tree="$(t_tmpdir)"
expect_kept "token-shaped string" 1 page-secret "$tree" --tree "$tree" "$secret_page"
unprinted "token-shaped string" "$planted"

# limit_root <n>: prints a scratch data root in which the limit of the fixture page's aspect is <n>.
limit_root() {
  local d
  d="$(t_tmpdir)" || return 1
  mkdir "$d/aspects" || return 1
  jq --argjson n "$1" '(.aspects[] | select(.id == "architecture-and-stack") | .page_size_limit) = $n' \
    "$data/aspects/core.json" >"$d/aspects/core.json" || return 1
  printf '%s\n' "$d"
}
small="$(limit_root 5)"
export HARNESS_DIRECTION_DATA_ROOT="$small"
tree="$(t_tmpdir)"
expect_kept "page above the size limit" 1 page-size "$tree" --tree "$tree" "$approved"
t_assert_exit 1 test -e "$tree/docs"
export HARNESS_DIRECTION_DATA_ROOT="$data"

# ---- A card worktree as the tree
main_page="$KIT_REPO/docs/direction/$file"
mkdir -p "$KIT_REPO/docs/direction"
cp "$approved" "$main_page"
git -C "$KIT_REPO" add "docs/direction/$file"
git -C "$KIT_REPO" commit -q -m page
card="$(t_tmpdir)/card"
git -C "$KIT_REPO" worktree add -q -b card "$card"
main_copy="$(scratch_copy "$main_page" "$file")"
changed="$(reworded "$approved" 's/stays one process/remains one process/')"
write_page --tree "$card" "$changed"
expect_written "card worktree"
t_assert_exit 0 cmp "$changed" "$card/docs/direction/$file"
t_assert_exit 0 cmp "$main_copy" "$main_page"
status="$(git -C "$KIT_REPO" status --porcelain -- docs)"
t_assert_eq "" "$status" "card worktree: the main checkout changed"

# ---- A configured pages directory that the tree does not hold
project="$(t_tmpdir)"
cp "$applicable/project/flow-config.json" "$project/flow-config.json"
tree="$(t_tmpdir)"
expect_kept "configured directory missing" 2 "pages directory not found in the tree" "$tree" \
  --tree "$tree" --project-dir "$project" "$approved"

# ---- Refused candidates
tree="$(t_tmpdir)"
bare="$(scratch_copy "$approved" architecture-and-stack)"
expect_kept "candidate name without .md" 1 "a page file name ends in .md" "$tree" --tree "$tree" "$bare"

expect_kept "two candidates with one file name" 2 "two candidates have the same file name" "$tree" \
  --tree "$tree" "$approved" "$draft"

expect_kept "absent candidate" 2 "cannot read the candidate" "$tree" --tree "$tree" "$(t_tmpdir)/$file"

linked="$(t_tmpdir)/$file"
ln -s "$approved" "$linked"
expect_kept "candidate that is a symbolic link" 2 "cannot read the candidate" "$tree" --tree "$tree" "$linked"

mkdir "$io/.aws"
cp "$approved" "$io/.aws/$file"
expect_kept "candidate under a secret path" 2 "cannot read the candidate" "$tree" --tree "$tree" "$io/.aws/$file"

# ---- Pages and pages directories that are refused
elsewhere="$(t_tmpdir)"
cp "$approved" "$elsewhere/$file"
before="$(snapshot "$elsewhere")"
tree="$(t_tmpdir)"
mkdir -p "$tree/docs/direction"
ln -s "$elsewhere/$file" "$tree/docs/direction/$file"
changed="$(reworded "$approved" 's/stays one process/remains one process/')"
expect_kept "page that is a symbolic link" 2 "cannot read the page" "$tree" --tree "$tree" "$changed"
t_assert_exit 0 test -L "$tree/docs/direction/$file"
t_assert_eq "$before" "$(snapshot "$elsewhere")" "page that is a symbolic link: the link target changed"

headless="$(t_tmpdir)/$file"
printf 'One line without a head.\n' >"$headless"
tree="$(tree_with "$headless")"
expect_kept "page without a head" 2 "the previous page does not parse" "$tree" --tree "$tree" "$approved"

empty_page="$(t_tmpdir)/$file"
: >"$empty_page"
tree="$(tree_with "$empty_page")"
expect_kept "empty page" 2 "the previous page does not parse" "$tree" --tree "$tree" "$approved"

outside="$(t_tmpdir)"
before="$(snapshot "$outside")"
tree="$(t_tmpdir)"
mkdir "$tree/docs"
ln -s "$outside" "$tree/docs/direction"
expect_kept "pages directory linked out of the tree" 2 "outside the tree" "$tree" --tree "$tree" "$approved"
t_assert_eq "$before" "$(snapshot "$outside")" "pages directory linked out of the tree: the target changed"

tree="$(t_tmpdir)"
mkdir "$tree/docs"
printf 'a file\n' >"$tree/docs/direction"
expect_kept "pages path that is a file" 2 "the pages directory is not a directory" "$tree" --tree "$tree" "$approved"

empty_root="$(t_tmpdir)"
export HARNESS_DIRECTION_DATA_ROOT="$empty_root"
tree="$(t_tmpdir)"
expect_kept "data root without aspects/core.json" 2 "aspects/core.json" "$tree" --tree "$tree" "$approved"
export HARNESS_DIRECTION_DATA_ROOT="$data"

# ---- Usage errors
usage_tree="$(t_tmpdir)"
project="$(t_tmpdir)"
# write_from <dir> <arguments...>: the call starts in that directory, so a default tree would show in its snapshot.
# shellcheck disable=SC2329 # invoked through capture
write_from() {
  local dir="$1"
  shift
  (cd "$dir" && "$BASH" "$entry" page write "$@")
}
# usage_case <label> <arguments...>
usage_case() {
  local label="$1" before
  shift
  before="$(snapshot "$usage_tree")"
  capture write_from "$usage_tree" "$@"
  t_assert_eq 2 "$RC" "$label: exit"
  t_assert_eq "" "$OUT" "$label: stdout"
  t_assert_contains "$ERR" "usage:" "$label: stderr"
  t_assert_eq "$before" "$(snapshot "$usage_tree")" "$label: the tree changed"
}
usage_case "no --tree" "$approved"
usage_case "no candidate" --tree "$usage_tree"
usage_case "both --task-dir and --project-dir" --tree "$usage_tree" \
  --task-dir "$KIT_REPO/.tasks/ABC-001-add-cart" --project-dir "$project" "$approved"
usage_case "unknown option" --tree "$usage_tree" --force "$approved"
usage_case "--tree given twice" --tree "$usage_tree" --tree "$usage_tree" "$approved"
usage_case "--tree without a value" "$approved" --tree

t_assert_eq 0 "$(wc -c <"$KIT_CALLS" | tr -d '[:space:]')" "no stub was called"

t_summary
