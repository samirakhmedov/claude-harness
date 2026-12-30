#!/usr/bin/env bash
# Test of `harness-direction check`: the recorded facts, the link, path and symbol lint of the governed documents and
# the listing of rules, against pages filled from the shipped architecture and documentation templates. Covers the
# acceptance lines A1 to A5: this file runs by itself (A1); a changed recorded fact exits 1 until the page is updated
# (A2); a planted dead link and a planted missing symbol are reported and an external link is neither fetched nor
# reported (A3); a planted rule with no check is listed as unenforced with exit 0 (A4); the rules that the command
# checks are not listed, and a layer rule with no declared layer gives no finding (A5). All work is on scratch
# repositories.
# shellcheck disable=SC2016 # single-quoted backticks are Markdown code spans and must not expand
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
fx="$here/fixtures/direction/check-facts"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
page=docs/direction/architecture-and-stack.md
docpage=docs/direction/documentation.md

# ---- Baseline: the fixture tree and the two filled, approved pages, committed on main
# fill_page <aspect id> <jq filter over the fixture values>: the shipped page template of the aspect on stdout with
# every placeholder replaced by its value, literally.
fill_page() {
  jq "$2" "$fx/values.json" >"$w/values"
  jq -j --arg id "$1" '.aspects[] | select(.id == $id) | .page_template' "$core" |
    jq -j -R -s --slurpfile values "$w/values" \
      'reduce ($values[0] | to_entries[]) as $e
         (.; split("<" + $e.key + ">") | join($e.value | if type == "string" then . else tojson end))'
}

# approve <file of a filled page> <page path below the base>
approve() {
  awk '$0 == "approval: draft" { $0 = "approval: approved" } { print }' "$1" >"$base/$2"
}

base="$KIT_REPO"
cp -R "$fx/tree/." "$base/"
mkdir -p "$base/docs/direction"
fill_page architecture-and-stack . >"$w/filled"
approve "$w/filled" "$page"
fill_page documentation '.governs = ["README.md", "docs/**"] | .level = "decide-and-report"' >"$w/filled"
approve "$w/filled" "$docpage"
git -C "$base" add README.md package.json packages docs
git -C "$base" commit -q -m baseline
t_assert_contains "$(cat "$base/$page")" "approval: approved" "baseline: the architecture page is approved"
t_assert_contains "$(cat "$base/$docpage")" "approval: approved" "baseline: the documentation page is approved"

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

# pad_file <path> <text>: writes more than 1048576 bytes of newlines and then text, and adds the file to the index.
pad_file() {
  python3 -I -c 'import sys
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    handle.write("\n" * 1048577 + sys.argv[2] + "\n")' "$c/$1" "$2"
  git -C "$c" add -- "$1"
}

# web_deps <members of the dependencies object>
web_deps() { put packages/web/package.json "{\"name\": \"web\", \"dependencies\": {$1}}"; }

# edit_page <before|after|replace> <line> <text> [<page>]: edits the page, by default the architecture page, at every
# line equal to <line> and adds it to the index. A line that is not found ends the test, so that no case runs on an
# unchanged page.
edit_page() {
  local file="${4:-$page}"
  AT="$2" NEW="$3" awk -v how="$1" '
    $0 != ENVIRON["AT"] { print; next }
    { hit = 1 }
    how == "before" { print ENVIRON["NEW"]; print; next }
    how == "after" { print; print ENVIRON["NEW"]; next }
    { print ENVIRON["NEW"] }
    END { exit !hit }
  ' "$c/$file" >"$w/page"
  cat "$w/page" >"$c/$file"
  git -C "$c" add -- "$file"
}

# set_fact <entry id>...: makes each named decided entry of the architecture page a recorded fact. An entry that is
# not found ends the test.
set_fact() {
  local id
  for id in "$@"; do
    AT="### $id" awk '
      $0 == ENVIRON["AT"] { in_entry = 1; print; next }
      /^##/ { in_entry = 0 }
      in_entry && $0 == "- state: decided" { print "- state: fact"; in_entry = 0; hit = 1; next }
      { print }
      END { exit !hit }
    ' "$c/$page" >"$w/page"
    cat "$w/page" >"$c/$page"
  done
  git -C "$c" add -- "$page"
}

# add_rule <entry id> <rule> <check>: appends an entry to the rules section, which ends the architecture page.
add_rule() {
  printf '\n### %s\n- rule: %s\n- check: %s\n' "$1" "$2" "$3" >>"$c/$page"
  git -C "$c" add -- "$page"
}

commit_case() { git -C "$c" commit -q -m change; }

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
F="aspect=$P level=ask:"
E="enforced elsewhere: $P#stack-decisions (rubric item)"
D="blocked documentation#links-and-symbols aspect=documentation level=decide-and-report:"

# ---- Baseline: nothing that the command checks is listed
new_case
run_check --tree "$c"
check_line "baseline" 0 "$E"
t_assert_eq "" "$ERR" "baseline: stderr"

# ---- Recorded facts
# fact_case: a new case whose entries with a census value are recorded facts.
fact_case() {
  new_case
  set_fact dependencies language modules top-level-directories platform-targets
}

fact_case
run_check --tree "$c"
check_line "facts that hold" 0 "$E"

fact_case
web_deps ''
run_check --tree "$c"
check_line "removed dependency" 1 \
  "blocked $P#dependencies $F recorded fact differs: dependencies not in the tree: left-pad"$'\n'"$E"
edit_page replace '- value: ["left-pad"]' '- value: []'
run_check --tree "$c"
check_line "removed dependency, page updated" 0 "$E"

fact_case
put package.json '{"private": true, "workspaces": ["packages/*"], "engines": {"node": ">=22"}}'
run_check --tree "$c"
want="blocked $P#platform-targets $F changed platform target: node=>=22 (package.json)"$'\n'
want+="blocked $P#platform-targets $F recorded fact differs: platform_targets not on the page: node=>=22"$'\n'
want+="blocked $P#platform-targets $F recorded fact differs: platform_targets not in the tree: node=>=20"$'\n'
check_line "changed platform target" 1 "$want$E"
edit_page replace '- value: [{"name":"node","value":">=20"}]' '- value: [{"name":"node","value":">=22"}]'
run_check --tree "$c"
check_line "changed platform target, page updated" 0 "$E"

fact_case
edit_page after "### framework" $'- field: frameworks\n- value: []'
set_fact framework
web_deps '"left-pad": "1.3.0", "react": "18.0.0"'
run_check --tree "$c"
want="blocked $P#dependencies $F new direct dependency: react (packages/web/package.json)"$'\n'
want+="blocked $P#framework $F recorded fact differs: frameworks not on the page: React"$'\n'
want+="blocked $P#dependencies $F recorded fact differs: dependencies not on the page: react"$'\n'
check_line "added framework" 1 "$want$E"

fact_case
edit_page before "## Rules" $'### test-layout\n- state: fact\n- rule: Fixture rule.\n- field: tests\n- value: []\nTests.\n'
put packages/web/app.test.js 'export const tested = true;'
run_check --tree "$c"
check_line "added test layout" 1 \
  "blocked $P#test-layout $F recorded fact differs: tests not on the page: *.test.*"$'\n'"$E"

# ---- Recorded facts: entries that are not read, and an unreadable manifest
fact_case
edit_page before "## Rules" \
  $'### old-dependencies\n- state: fact\n- superseded: dependencies\n- field: dependencies\n- value: ["right-pad"]\nOld.\n'
run_check --tree "$c"
check_line "superseded fact entry" 0 "$E"

fact_case
edit_page replace "approval: approved" "approval: draft"
commit_case
web_deps ''
run_check --tree "$c"
check_line "facts of a draft page" 0 ""

fact_case
put packages/web/package.json '{'
run_check --tree "$c"
check_line "unreadable manifest" 2 "$E"
line="harness-direction: check: unreadable manifest, dependencies not compared: packages/web/package.json"
count="$(printf '%s\n' "$ERR" | grep -cxF -- "$line" || true)"
t_assert_eq 1 "$count" "unreadable manifest: the line occurs once (stderr: $ERR)"

# ---- Documentation lint: the planted file
new_case
cp "$fx/planted.md" "$c/docs/planted.md"
git -C "$c" add -- docs/planted.md
run_check --tree "$c"
want="$D docs/planted.md:3: link to a missing file: missing.md"$'\n'
want+="$D docs/planted.md:5: missing path: packages/web/gone.js"$'\n'
want+="$D docs/planted.md:6: missing symbol: renderGone()"$'\n'
check_line "planted document" 1 "$want$E"
t_assert_not_contains "$OUT" "example.invalid" "planted document: stdout"
t_assert_not_contains "$ERR" "example.invalid" "planted document: stderr"

# ---- Documentation lint: reported forms
# doc_case <line>: a new case with the planted document docs/case.md of that one line.
doc_case() {
  new_case
  put docs/case.md "$1"
}

# reported <label> <detail>: the case as it stands has one finding, on line 1 of docs/case.md.
reported() {
  run_check --tree "$c"
  check_line "$1" 1 "$D docs/case.md:1: $2"$'\n'"$E"
}

doc_case '![x](missing.png)'
reported "image" "link to a missing file: missing.png"
doc_case '[r]: missing-ref.md'
reported "reference definition" "link to a missing file: missing-ref.md"
doc_case '[x](<gone file.md>)'
reported "destination in angle brackets" "link to a missing file: gone file.md"
doc_case '[x](../../outside.md)'
reported "destination outside the tree" "link to a missing file: ../../outside.md"
doc_case '[x](../Packages/web/index.js)'
reported "destination in another case" "link to a missing file: ../Packages/web/index.js"
doc_case '[x](gone.log)'
put .gitignore '*.log'
reported "ignored destination" "link to a missing file: gone.log"
doc_case 'The mark `<!--` opens a comment, see [x](after-span.md).'
reported "comment mark in a code span" "link to a missing file: after-span.md"
doc_case 'See `../packages/web/gone.js`.'
reported "path from the document" "missing path: ../packages/web/gone.js"

doc_case 'It calls `onlyElsewhere()`.'
put packages/web/notes.md 'onlyElsewhere'
printf 'onlyElsewhere\0\n' >"$c/docs/blob.bin"
git -C "$c" add -- docs/blob.bin
reported "word only in a document and a binary file" "missing symbol: onlyElsewhere()"

# ---- Documentation lint: silent cases
# silent <label>: the case as it stands has no finding.
silent() {
  run_check --tree "$c"
  check_line "$1" 0 "$E"
}

doc_case '[x](a%20b.md)'
put "docs/a b.md" 'Spaced.'
silent "percent-encoded destination"
doc_case '[^n]: missing.md'
silent "footnote definition"
doc_case 'Write `[x](missing.md)` for a link.'
silent "link in a code span"
doc_case 'See `../packages/web/index.js`.'
silent "held path from the document"
doc_case 'See `packages/web/debug.log`.'
put .gitignore '*.log'
silent "ignored named path"
doc_case 'The name `my_file.json` is a file name.'
silent "file name with an underscore"
doc_case '[x](../.env)'
silent "secret destination"
doc_case 'See `packages/.env`.'
silent "secret named path"

doc_case '[x](linked/nothing.md)'
ln -s ../packages/web "$c/docs/linked"
git -C "$c" add -- docs/linked
silent "destination below a symlink"

doc_case 'See `packages/web/node_modules/pkg/nothing.js`.'
put .gitignore 'node_modules'
mkdir -p "$c/packages/web/node_modules"
ln -s .. "$c/packages/web/node_modules/pkg"
silent "named path below an ignored symlink"

doc_case 'It calls `lateSymbol()`.'
pad_file docs/big.js 'lateSymbol();'
silent "word after 1048576 bytes"

new_case
put packages/web/notes.md '[x](missing.md)'
silent "document outside governs"

doc_case '[x](missing.md)'
edit_page replace 'governs: ["README.md","docs/**"]' 'governs: []' "$docpage"
silent "governs: []"

doc_case '[x](missing.md)'
edit_page replace "approval: approved" "approval: draft" "$docpage"
commit_case
silent "draft documentation page"

# ---- Documentation lint: masked names, formats with no reader, unreadable input
secret="$(kit_secret)"
doc_case "[x]($secret.md)"
reported "secret-shaped destination" "link to a missing file: <masked>"
t_assert_not_contains "$OUT" "$secret" "secret-shaped destination: stdout"
t_assert_not_contains "$ERR" "$secret" "secret-shaped destination: stderr"

new_case
put docs/notes.rst 'Notes.'
run_check --tree "$c"
check_line "format with no reader" 0 \
  "not scanned: docs/notes.rst (no document reader): documentation#links-and-symbols"$'\n'"$E"

new_case
pad_file docs/big.md 'End.'
run_check --tree "$c"
check_line "document over the read bound" 2 "$E"
t_assert_contains "$ERR" "harness-direction: check: cannot read document: docs/big.md" \
  "document over the read bound: stderr"

doc_case 'It calls `renderGone()`.'
put docs/locked.js 'export const locked = 1;'
chmod 000 "$c/docs/locked.js"
if head -c 1 "$c/docs/locked.js" >/dev/null 2>&1; then
  t_defer "unreadable source file" "bash tools/tests/test-direction-check-facts.sh"
else
  run_check --tree "$c"
  check_line "unreadable source file" 2 "$D docs/case.md:1: missing symbol: renderGone()"$'\n'"$E"
  t_assert_contains "$ERR" "harness-direction: check: cannot search symbols: docs/locked.js" \
    "unreadable source file: stderr"
fi
chmod 644 "$c/docs/locked.js"

# ---- The listing of rules
# The layers value of the filled architecture page.
layers='- value: [{"name":"web","paths":["packages/web/**"],"imports":[]}]'

new_case
edit_page replace "$layers" "- value: []"
run_check --tree "$c"
check_line "new pages, no layer declared" 0 "unenforced: $P#layer-imports"$'\n'"$E"

# old_pages: a new case with the own rules as the earlier templates wrote them, an android layer rule and a planted
# rule that nothing checks.
old_pages() {
  new_case
  edit_page replace "- check: structure diff" "- check: none exists yet"
  edit_page replace "- check: import rules" "- check: none exists yet"
  edit_page replace "- check: document lint" "- check: none exists yet" "$docpage"
  add_rule android-layer-imports "Android module and package imports follow the declared layers" "none exists yet"
  add_rule planted-rule "Planted rule that nothing checks" "none exists yet"
}

old_pages
run_check --tree "$c"
check_line "old pages, layers declared" 0 "$E"$'\n'"unenforced: $P#planted-rule"

old_pages
edit_page replace "$layers" "- value: []"
run_check --tree "$c"
want="unenforced: $P#layer-imports"$'\n'"$E"$'\n'
want+="unenforced: $P#android-layer-imports"$'\n'"unenforced: $P#planted-rule"
check_line "old pages, no layer declared" 0 "$want"

old_pages
add_rule kept-gate "A kept rule of another gate" "existing gate"
run_check --tree "$c"
check_line "old pages and a rule of another gate" 0 \
  "$E"$'\n'"unenforced: $P#planted-rule"$'\n'"enforced elsewhere: $P#kept-gate (existing gate)"

# ---- No model and no network call
for n in claude curl wget; do
  t_assert_eq "$KIT_DIR/stubs/$n" "$(command -v "$n" || true)" "$n resolves to the kit stub"
done
t_assert_eq "" "$(cat "$KIT_CALLS")" "KIT_CALLS is empty"

t_summary
