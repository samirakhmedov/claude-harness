#!/usr/bin/env bash
# Test of `harness-direction check`: the page lint, the report of removed pages and the structure diff against a page
# filled from the shipped architecture and stack template; the merge base and a task in place; refusals, usage and
# unreadable input; no write and no model or network call. All work is on scratch repositories.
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

unset HARNESS_MAIN_BRANCH HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
kit_repo
entry="$root/plugins/harness/bin/harness-direction"
core="$root/plugins/harness/aspects/core.json"
fx="$here/fixtures/direction/check-structure"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
page=docs/direction/architecture-and-stack.md

# ---- Baseline: the fixture tree and the filled, approved page, committed on main
# fill_page: the shipped page template on stdout with every placeholder replaced by its fixture value, literally.
fill_page() {
  jq -j '.aspects[] | select(.id == "architecture-and-stack") | .page_template' "$core" |
    jq -j -R -s --slurpfile values "$fx/values.json" \
      'reduce ($values[0] | to_entries[]) as $e
         (.; split("<" + $e.key + ">") | join($e.value | if type == "string" then . else tojson end))'
}

base="$KIT_REPO"
cp -R "$fx/tree/." "$base/"
mkdir -p "$base/docs/direction"
fill_page >"$w/filled"
awk '$0 == "approval: draft" { $0 = "approval: approved" } { print }' "$w/filled" >"$base/$page"
git -C "$base" add package.json packages docs
git -C "$base" commit -q -m baseline
t_assert_contains "$(cat "$base/$page")" "approval: approved" "baseline: the page is approved"

# ---- Helpers
# new_case: sets c to a fresh copy of the baseline repository.
new_case() {
  c="$(t_tmpdir)"
  c="$(cd "$c" && pwd -P)"
  cp -Rp "$base/." "$c/"
}

# put <path> <content>: writes a file of the case and adds it to the index.
put() {
  case "$1" in */*) mkdir -p "$c/${1%/*}" ;; esac
  printf '%s\n' "$2" >"$c/$1"
  git -C "$c" add -- "$1"
}

# web_deps <members of the dependencies object>
web_deps() { put packages/web/package.json "{\"name\": \"web\", \"dependencies\": {$1}}"; }
plant_right_pad() { web_deps '"left-pad": "1.3.0", "right-pad": "1.0.0"'; }

# edit_page <before|after|replace> <line> <text>: edits the page at every line equal to <line> and adds it to the
# index. A line that is not found ends the test, so that no case runs on an unchanged page.
edit_page() {
  AT="$2" NEW="$3" awk -v how="$1" '
    $0 != ENVIRON["AT"] { print; next }
    { hit = 1 }
    how == "before" { print ENVIRON["NEW"]; print; next }
    how == "after" { print; print ENVIRON["NEW"]; next }
    { print ENVIRON["NEW"] }
    END { exit !hit }
  ' "$c/$page" >"$w/page"
  cat "$w/page" >"$c/$page"
  git -C "$c" add -- "$page"
}

commit_case() { git -C "$c" commit -q -m change; }
side_branch() { git -C "$c" checkout -q -b side; }

# run_check <args...>: sets RC, OUT (stdout with its newlines) and ERR (stderr without the cache noise of git).
run_check() {
  RC=0
  "$BASH" "$entry" check "$@" </dev/null >"$w/out" 2>"$w/err" || RC=$?
  OUT="$(cat "$w/out" && printf .)"
  OUT="${OUT%.}"
  ERR="$(grep -v '^git: error: couldn.t create cache file ' "$w/err" || true)"
}

# check_line <label> <exit code> <stdout without its last newline, empty for no output>
check_line() {
  local label="$1" code="$2" want="$3"
  [ -z "$want" ] || want="$want"$'\n'
  t_assert_eq "$code" "$RC" "$label: exit (stderr: $ERR)"
  t_assert_eq "$want" "$OUT" "$label: stdout"
}

P=architecture-and-stack
A="aspect=$P level=ask:"
removed="blocked $P $A approved page removed: $page"
right_pad="blocked $P#dependencies $A new direct dependency: right-pad (packages/web/package.json)"
python_line="blocked $P#language $A new language: Python"
# The report that ends every run on the approved page, whose layers list is empty.
report="unenforced: architecture-and-stack#layer-imports"$'\n'"enforced elsewhere: architecture-and-stack#stack-decisions (rubric item)"

# ---- Unchanged tree
new_case
run_check --tree "$c"
check_line "unchanged tree" 0 "$report"
t_assert_eq "" "$ERR" "unchanged tree: stderr"

# ---- Planted differences
new_case
plant_right_pad
run_check --tree "$c"
check_line "new dependency" 1 "$right_pad"$'\n'"$report"

new_case
put packages/api/package.json '{"name":"api"}'
run_check --tree "$c"
check_line "new module" 1 "blocked $P#modules $A new module: api (packages/api)"$'\n'"$report"

new_case
put scripts/notes.txt 'Notes.'
run_check --tree "$c"
check_line "new top-level directory" 1 "blocked $P#top-level-directories $A new top-level directory: scripts"$'\n'"$report"

new_case
put packages/web/tool.py 'VALUE = 1'
run_check --tree "$c"
check_line "second language" 1 "$python_line"$'\n'"$report"

new_case
put packages/web/pyproject.toml $'[build-system]\nrequires = ["hatchling"]'
run_check --tree "$c"
check_line "new build plugin" 1 \
  "blocked $P#build-plugins $A new build plugin: hatchling (packages/web/pyproject.toml)"$'\n'"$report"

new_case
put package.json '{"private": true, "workspaces": ["packages/*"], "engines": {"node": ">=22"}}'
run_check --tree "$c"
check_line "platform target changed" 1 \
  "blocked $P#platform-targets $A changed platform target: node=>=22 (package.json)"$'\n'"$report"

new_case
put package.json '{"private": true, "workspaces": ["packages/*"]}'
run_check --tree "$c"
check_line "platform target removed" 1 "blocked $P#platform-targets $A platform target no longer declared: node"$'\n'"$report"

new_case
put packages/web/util.js 'module.exports = 2;'
web_deps '"left-pad": "1.3.1"'
run_check --tree "$c"
check_line "allowed change" 0 "$report"
t_assert_eq "" "$ERR" "allowed change: stderr"

new_case
web_deps '"leftpad-ng": "1.3.0"'
run_check --tree "$c"
check_line "library swap" 1 \
  "blocked $P#dependencies $A new direct dependency: leftpad-ng (packages/web/package.json)"$'\n'"$report"

# ---- Which entries approve a name, which id and which level a finding carries
old_entry=$'### old-dependencies\n- state: decided\n- superseded: dependencies\n'
old_entry+=$'- field: dependencies\n- value: ["right-pad"]\nOld.\n'
open_entry=$'### open-dependencies\n- state: open\n- field: dependencies\n- value: ["right-pad"]\nOpen.\n'

new_case
edit_page before "## Rules" "$old_entry"$'\n'"$open_entry"
plant_right_pad
run_check --tree "$c"
check_line "superseded and open entries" 1 "$right_pad"$'\n'"$report"

new_case
edit_page after "### data-store" $'- field: dependencies\n- value: ["left-pad"]'
plant_right_pad
run_check --tree "$c"
check_line "canonical id preferred" 1 "$right_pad"$'\n'"$report"

new_case
edit_page replace "level: ask" "level: decide-and-report"
plant_right_pad
run_check --tree "$c"
check_line "level of the page" 1 \
  "blocked $P#dependencies aspect=$P level=decide-and-report: new direct dependency: right-pad (packages/web/package.json)"$'\n'"$report"
edit_page after "### dependencies" "- level: ask"
run_check --tree "$c"
check_line "level of the entry" 1 "$right_pad"$'\n'"$report"

new_case
edit_page replace "approval: approved" "approval: draft"
commit_case
plant_right_pad
run_check --tree "$c"
check_line "draft page only" 0 ""
t_assert_eq "" "$ERR" "draft page only: stderr"

# ---- A page that was approved at the base
new_case
side_branch
edit_page replace "approval: approved" "approval: draft"
commit_case
run_check --tree "$c"
check_line "approved to draft" 1 "$removed"

new_case
side_branch
edit_page replace "approval: approved" $'approval: not-applicable\nreason: Fixture reason.'
commit_case
run_check --tree "$c"
check_line "approved to not-applicable" 1 "$removed"

new_case
awk 'BEGIN { for (i = 0; i < 500; i++) print "Filler." }' >>"$c/$page"
git -C "$c" add -- "$page"
run_check --tree "$c"
check_line "page over its limit" 1 \
  "blocked page-size $A $page:501: more lines than the page_size_limit of the aspect"$'\n'"$report"

new_case
side_branch
git -C "$c" rm -q -- "$page"
commit_case
run_check --tree "$c"
check_line "removal" 1 "$removed"

new_case
edit_page before "## Rules" "$old_entry"
commit_case
run_check --tree "$c"
check_line "superseded entry present" 0 "$report"
side_branch
cp "$base/$page" "$c/$page"
git -C "$c" add -- "$page"
commit_case
run_check --tree "$c"
check_line "superseded entry deleted" 1 \
  "blocked page-superseded-deleted $A $page:1: a superseded entry of the previous page is missing or no longer marked"$'\n'"$report"

# ---- A task in place: the base is HEAD
task=.tasks/ab-001-in-place
new_case
mkdir -p "$c/$task"
printf '%s\n' '{"isolation":"in-place"}' >"$c/$task/state.json"
rm "$c/$page"
run_check --tree "$c" --task-dir "$c/$task"
check_line "in place, deletion not committed" 1 "$removed"

new_case
mkdir -p "$c/$task"
printf '%s\n' '{"isolation":"in-place"}' >"$c/$task/state.json"
side_branch
git -C "$c" rm -q -- "$page"
commit_case
run_check --tree "$c" --task-dir "$c/$task"
check_line "in place, deletion committed" 0 ""
run_check --tree "$c"
check_line "same tree without the task directory" 1 "$removed"

# ---- Refusals and usage
new_case
mkdir -p "$w/project"
printf '%s\n' '{"pages_dir":"docs/nothing"}' >"$w/project/flow-config.json"
run_check --tree "$c" --project-dir "$w/project"
check_line "configured directory missing" 2 ""
t_assert_contains "$ERR" "pages directory not found in the tree: docs/nothing" "configured directory missing: stderr"

mkdir -p "$c/$task"
run_check --tree "$c" --pending
check_line "--pending without --task-dir" 2 ""
t_assert_contains "$ERR" "--pending needs --task-dir" "--pending without --task-dir: stderr"
run_check --tree "$c" --task-dir "$c/$task" --pending
check_line "--pending on the unchanged tree" 0 "$report"

run_check
check_line "no --tree" 2 ""
t_assert_contains "$ERR" "--tree is required" "no --tree: stderr"
run_check --tree "$c" --task-dir "$c/$task" --project-dir "$w/project"
check_line "both directory options" 2 ""
t_assert_contains "$ERR" "only one of --task-dir and --project-dir" "both directory options: stderr"
run_check --tree "$c" --nope
check_line "unknown option" 2 ""
t_assert_contains "$ERR" "unknown argument: --nope" "unknown option: stderr"
run_check --tree "$c" --tree "$c"
check_line "repeated --tree" 2 ""
t_assert_contains "$ERR" "repeated option: --tree" "repeated --tree: stderr"

new_case
put packages/web/package.json '{'
put packages/web/tool.py 'VALUE = 1'
run_check --tree "$c"
check_line "unreadable manifest" 2 "$python_line"$'\n'"$report"
t_assert_contains "$ERR" "unreadable manifest, dependencies not compared: packages/web/package.json" \
  "unreadable manifest: stderr"

bare="$(t_tmpdir)"
bare="$(cd "$bare" && pwd -P)"
cp -R "$base/package.json" "$base/packages" "$base/docs" "$bare/"
run_check --tree "$bare"
check_line "not a git checkout" 2 ""
t_assert_contains "$ERR" "not a git checkout" "not a git checkout: stderr"

# ---- Output safety and no write
secret="$(kit_secret)"
new_case
web_deps "\"left-pad\": \"1.3.0\", \"$secret\": \"1.0.0\""
run_check --tree "$c"
check_line "secret-shaped name" 1 \
  "blocked $P#dependencies $A new direct dependency: <masked> (packages/web/package.json)"$'\n'"$report"
t_assert_not_contains "$OUT" "$secret" "secret-shaped name: stdout"
t_assert_not_contains "$ERR" "$secret" "secret-shaped name: stderr"

# snapshot: every path of the case directory and the checksum of every file.
snapshot() {
  (cd "$c" && find . -print | LC_ALL=C sort && find . -type f -exec cksum {} + | LC_ALL=C sort)
}

new_case
plant_right_pad
before="$(snapshot)"
run_check --tree "$c"
check_line "nothing written: the run has findings" 1 "$right_pad"$'\n'"$report"
t_assert_eq "$before" "$(snapshot)" "nothing written"

# ---- No model and no network call
for n in claude curl wget; do
  t_assert_eq "$KIT_DIR/stubs/$n" "$(command -v "$n" || true)" "$n resolves to the kit stub"
done
t_assert_eq "" "$(cat "$KIT_CALLS")" "KIT_CALLS is empty"

t_summary
