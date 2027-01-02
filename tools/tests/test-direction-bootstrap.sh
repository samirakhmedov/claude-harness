#!/usr/bin/env bash
# Test of `harness-direction bootstrap` on the bootstrap fixtures and on scratch edits of them: usage errors, the draft
# pages of a project with past task artefacts, which items count as owner answers, a rerun with and without a
# superseded entry, the pages the run leaves alone, secrets and secret paths, a project without past tasks, unreadable
# artefacts and manifests, the page size limit and the edge cases of an entry.
# Runs offline and writes only in scratch.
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
entry="$root/plugins/harness/bin/harness-direction"
fx="$here/fixtures/direction/bootstrap"
io="$(t_tmpdir)"

all_pages="architecture-and-stack build-release-and-operations code-style quality-and-testing "

# setup_project [notasks]: a new scratch project that holds the fixture tree and, without notasks, the past tasks.
# Sets pages. It calls kit_repo, so it must not run in $(...) or a pipeline.
setup_project() {
  kit_repo
  cp -R "$fx/tree/." "$KIT_REPO/"
  git -C "$KIT_REPO" add pyproject.toml Jenkinsfile src web tests
  if [ "${1:-}" != notasks ]; then
    cp -R "$fx/tasks" "$KIT_REPO/.tasks"
  fi
  pages="$KIT_REPO/docs/direction"
}

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

boot() { capture "$BASH" "$entry" bootstrap --tree "$KIT_REPO"; }

# page_names: the names of the pages of the scratch project, each followed by a space.
page_names() {
  local f names=""
  for f in "$pages"/*.md; do
    [ -f "$f" ] || continue
    f="${f##*/}"
    names="$names${f%.md} "
  done
  printf '%s\n' "$names"
}

# block <page file> <entry id>: the lines of that entry, up to the next heading or empty line.
block() {
  [ ! -f "$1" ] || awk -v head="### $2" '$0 == head { inside = 1; print; next } /^#/ || /^$/ { inside = 0 } inside' "$1"
}

# entry_has <page file> <entry id> <line> <label>
entry_has() { t_assert_contains "$(block "$1" "$2")"$'\n' $'\n'"$3"$'\n' "$4"; }

# count_line <file> <line>: how many lines of the file are exactly that line; 0 without the file.
count_line() {
  local n=0
  [ ! -f "$1" ] || n="$(grep -cxF -- "$2" "$1" || true)"
  printf '%s\n' "$n"
}

# reports <line> <label>: stdout of the last run holds exactly that line. A failure does not echo stdout, which a broken
# run of the secret cases could fill with a planted string.
reports() {
  local found=no
  case $'\n'"$OUT" in *$'\n'"$1"$'\n'*) found=yes ;; esac
  t_assert_eq yes "$found" "$2: no line [$1]"
}

# reports_none <start of a line> <label>
reports_none() { t_assert_not_contains $'\n'"$OUT" $'\n'"$1" "$2"; }

# absent <label> <string>: neither stream of the last run nor any page holds the string, which a failure does not echo.
absent() {
  local text="$OUT$ERR" found=no
  [ ! -d "$pages" ] || text="$text$(find "$pages" -type f -exec cat {} +)"
  case "$text" in *"$2"*) found=yes ;; esac
  t_assert_eq no "$found" "$1: a planted string is in the output"
}

# decided_entries <page file>...: one line per entry with state decided, "ok <page>#<id>" when it names the artefact
# line it comes from and the owner, else "bad <page>#<id>".
decided_entries() {
  awk '
    function flush() { if (decided) print ((sourced && owner) ? "ok" : "bad"), name; decided = sourced = owner = 0 }
    FNR == 1 { flush() }
    /^### / { flush(); name = FILENAME "#" $2; next }
    /^## / { flush(); next }
    /^- state: decided$/ { decided = 1 }
    /^- source: \.tasks\/[^ ]+:[0-9]+$/ { sourced = 1 }
    /^- by: owner$/ { owner = 1 }
    END { flush() }
  ' "$@"
}

# case 1: usage errors exit 2, print nothing and write nothing
setup_project
plain="$(t_tmpdir)"
cp -R "$fx/tree/." "$plain/"

# refused <label> <arguments of bootstrap...>
refused() {
  local label="case 1: $1"
  shift
  capture "$BASH" "$entry" bootstrap "$@"
  t_assert_eq 2 "$RC" "$label: exit"
  t_assert_eq "" "$OUT" "$label: stdout"
  t_assert_exit 1 test -e "$pages"
}

refused "no arguments"
refused "unknown option" --tree "$KIT_REPO" --force
refused "repeated option" --tree "$KIT_REPO" --tree "$KIT_REPO"
refused "option without a value" --tree
refused "extra operand" --tree "$KIT_REPO" extra
refused "no git checkout" --tree "$plain"
t_assert_exit 1 test -e "$plain/docs"

# case 2: a project with past tasks gets draft pages with decided and inferred entries
setup_project
boot
aas="$pages/architecture-and-stack.md"
style="$pages/code-style.md"
t_assert_eq 0 "$RC" "case 2: exit"
t_assert_eq "$all_pages" "$(page_names)" "case 2: the written pages"
for name in $all_pages; do
  t_assert_eq 1 "$(count_line "$pages/$name.md" 'approval: draft')" "case 2: $name is a draft"
  reports "written docs/direction/$name.md" "case 2: $name is reported"
done

decided="$(decided_entries "$pages"/*.md || true)"
t_assert_eq "5 0" "$(printf '%s\n' "$decided" | awk '$1 == "ok" { ok++ } $1 == "bad" { bad++ } END { print ok + 0, bad + 0 }')" \
  "case 2: decided entries with and without their source and the owner"

entry_has "$aas" dependencies '- field: dependencies' "case 2: the field of the chosen option"
entry_has "$aas" dependencies '- value: ["requests", "rich"]' "case 2: the value of the chosen option"
entry_has "$aas" dependencies '- rule: pinned exactly' "case 2: the label of the chosen option"
entry_has "$aas" dependencies-in-code '- value: ["requests"]' "case 2: the code differs from the owner"
entry_has "$aas" dependencies-in-code '- state: inferred' "case 2: the code value is inferred"
t_assert_eq 0 "$(count_line "$aas" '### language-in-code')" "case 2: equal code and owner values give one entry"
t_assert_eq 1 "$(count_line "$aas" '### modules')" "case 2: modules"
t_assert_eq 1 "$(count_line "$aas" '### build-plugins')" "case 2: build plugins"

t_assert_eq 1 "$(count_line "$aas" '### answer-add-cart-l5')" "case 2: answer cited by the architecture spec"
t_assert_eq 0 "$(count_line "$style" '### answer-add-cart-l5')" "case 2: answer not cited by the code style"
t_assert_eq 1 "$(count_line "$style" '### answer-add-cart-l6')" "case 2: answer cited by the code style"
t_assert_eq 0 "$(count_line "$aas" '### answer-add-cart-l6')" "case 2: answer not cited by the architecture spec"
entry_has "$style" answer-add-cart-l6 'Owner answer: Use plain functions, no classes, in the cart module.' \
  "case 2: the indented lines of an answer"

entry_has "$aas" stack-python '- state: inferred' "case 2: a stack row is inferred"
entry_has "$style" rule-one-function-per-step '- check: none exists yet' "case 2: a rule row"

t_assert_contains $'\n'"$OUT" $'\nask-inferred architecture-and-stack#modules:' "case 2: sweep list, census entry"
t_assert_contains $'\n'"$OUT" $'\nask-inferred architecture-and-stack#stack-python:' "case 2: sweep list, stack row"
reports_none 'ask-inferred code-style' "case 2: sweep list holds ask aspects only"
reports 'older .tasks/add-search/research/answers.md:3 architecture-and-stack#data-store' "case 2: the older answer"
reports 'unmapped .tasks/add-cart/research/answers.md:13' "case 2: an answer without a place"
reports 'unmapped .tasks/add-cart/execution/decisions.md: 1 blocks name no point' "case 2: a block without a point"
reports 'withheld .tasks/add-cart/specs/testing.md:8' "case 2: a row that names a secret path"
t_assert_exit 0 test -f "$KIT_CALLS"
t_assert_exit 1 test -s "$KIT_CALLS"

# case 3: what is not an owner answer never becomes one
for marker in MARKER-ASSUMED MARKER-ORCHESTRATOR MARKER-FENCED MARKER-NOPOINT; do
  absent "case 3: $marker" "$marker"
done
# The marked items name no point, so only the report would show that one was read as an answer.
t_assert_not_contains "$OUT" 'add-cart/research/answers.md:18' "case 3: an item under an assumptions heading"
t_assert_not_contains "$OUT" 'add-cart/research/answers.md:22' "case 3: an item under an orchestrator heading"
entry_has "$aas" decision-add-cart-1 '- state: inferred' "case 3: a decision block is inferred"
t_assert_not_contains "$(block "$aas" decision-add-cart-1)" '- by:' "case 3: a decision block is not by the owner"

# case 4: a second run rebuilds its own drafts byte for byte
mkdir "$io/first"
# A run that wrote nothing must fail by its assertions, not end the test here or in case 4b.
mkdir -p "$pages"
[ -f "$style" ] || : >"$style"
cp -R "$pages/." "$io/first/"
boot
t_assert_eq 0 "$RC" "case 4: exit"
t_assert_eq "$all_pages" "$(page_names)" "case 4: the pages"
for name in $all_pages; do
  t_assert_exit 0 cmp "$io/first/$name.md" "$pages/$name.md"
  reports "written docs/direction/$name.md" "case 4: $name is rebuilt"
done

# case 4b: a rebuilt draft carries its superseded entries
awk '/^### / { inside = ($2 == "rule-no-silent-except") }
  { print }
  inside && /^- check: / { print "- superseded: rule-one-function-per-step" }' "$style" >"$io/edited"
cp "$io/edited" "$style"
t_assert_eq 1 "$(count_line "$style" '- superseded: rule-one-function-per-step')" "case 4b: the planted line"
boot
t_assert_eq 0 "$RC" "case 4b: exit"
t_assert_eq 1 "$(count_line "$style" '### rule-no-silent-except')" "case 4b: the entry stands once"
entry_has "$style" rule-no-silent-except '- superseded: rule-one-function-per-step' "case 4b: still superseded"
reports 'older .tasks/add-cart/specs/code-style.md:18 code-style#rule-no-silent-except' "case 4b: the new row"

# case 5: approved pages, not-applicable pages and drafts of another drafter stay as they are
setup_project
mkdir -p "$pages"
cp "$fx/pages/"*.md "$pages/"
cat >"$pages/code-style.md" <<'EOF'
---
aspect: code-style
level: decide-and-report
approval: draft
specialist: none
governs: []
drafted_by: fl-topic
---
# Code style

## Direction

### indentation
- source: brief.md:4
Shell code is indented with two spaces.
EOF
mkdir "$io/kept"
cp "$pages/"*.md "$io/kept/"
boot
t_assert_eq 0 "$RC" "case 5: exit"
for name in build-release-and-operations quality-and-testing code-style; do
  t_assert_exit 0 cmp "$io/kept/$name.md" "$pages/$name.md"
done
reports 'kept docs/direction/build-release-and-operations.md: approved' "case 5: approved"
reports 'kept docs/direction/quality-and-testing.md: not-applicable' "case 5: not applicable"
reports 'kept docs/direction/code-style.md: draft by fl-topic' "case 5: another drafter"
reports 'written docs/direction/architecture-and-stack.md' "case 5: the other page is written"

# case 6: secrets and secret paths reach neither a page nor a stream
setup_project
secret="$(kit_secret)"
mkdir -p "$KIT_REPO/.tasks/secrets/specs"
printf '%s\n' '# Architecture' '' '## Stack and technologies' '' '| technology | version |' '|---|---|' \
  '| CANARY-SECRETDIR | 1 |' >"$KIT_REPO/.tasks/secrets/specs/architecture.md"
blob="$(printf 'CANARY-BLOB\n' | git -C "$KIT_REPO" hash-object -w --stdin)"
# Index entries only: nothing of these names is written to disk.
for planted in .env.example secrets/tool.py; do
  git -C "$KIT_REPO" update-index --add --cacheinfo "100644,$blob,$planted"
done
printf '| keyed-rule | src | CANARY-ROW use %s | a | b | major | x |\n' "$secret" \
  >>"$KIT_REPO/.tasks/add-cart/specs/code-style.md"
listed=$'\n'"$(git -C "$KIT_REPO" ls-files)"$'\n'
for planted in .env.example secrets/tool.py; do
  t_assert_contains "$listed" $'\n'"$planted"$'\n' "case 6: planted path is in the index"
done
boot
t_assert_eq 0 "$RC" "case 6: exit"
t_assert_eq "$all_pages" "$(page_names)" "case 6: the written pages"
number=0
for needle in CANARY-SECRETDIR CANARY-BLOB CANARY-ROW "$secret" seed.sql prod.json secrets .env; do
  number=$((number + 1))
  absent "case 6: planted string $number" "$needle"
done
reports 'withheld .tasks/add-cart/specs/code-style.md:19' "case 6: the row with a secret"

# case 7: a project without past tasks gets census entries only
setup_project notasks
t_assert_exit 1 test -e "$KIT_REPO/.tasks"
boot
t_assert_eq 0 "$RC" "case 7: exit"
t_assert_eq "architecture-and-stack build-release-and-operations quality-and-testing " "$(page_names)" \
  "case 7: the written pages"
sources="$(grep -h '^- source:' "$pages"/*.md | LC_ALL=C sort -u || true)"
t_assert_eq '- source: census' "$sources" "case 7: every source is the census"
decided="$(grep -h '^- state: decided' "$pages"/*.md || true)"
t_assert_eq "" "$decided" "case 7: nothing is decided"
for group in older unmapped withheld; do
  reports_none "$group " "case 7: no $group line"
done

# case 8: an unreadable artefact is named and nothing is written
setup_project
printf '\377\n' >"$KIT_REPO/.tasks/add-cart/specs/testing.md"
rm "$KIT_REPO/.tasks/add-cart/execution/decisions.md"
mkdir "$KIT_REPO/.tasks/add-cart/execution/decisions.md"
boot
t_assert_eq 2 "$RC" "case 8: exit"
t_assert_eq "" "$OUT" "case 8: stdout"
for document in specs/testing.md execution/decisions.md; do
  t_assert_contains "$ERR" "harness-direction: bootstrap: unreadable artefact: .tasks/add-cart/$document" \
    "case 8: $document is named"
done
t_assert_exit 1 test -e "$pages"

# case 9: an unreadable manifest leaves its fields out and the run exits 1
setup_project
printf '[project\n' >"$KIT_REPO/pyproject.toml"
boot
aas="$pages/architecture-and-stack.md"
t_assert_eq 1 "$RC" "case 9: exit"
t_assert_contains "$ERR" 'pyproject.toml' "case 9: the manifest is named"
t_assert_eq "$all_pages" "$(page_names)" "case 9: the written pages"
t_assert_eq 1 "$(count_line "$aas" '### modules')" "case 9: modules"
t_assert_eq 0 "$(count_line "$aas" '### dependencies-in-code')" "case 9: no dependencies from the code"
t_assert_eq 0 "$(count_line "$aas" '### build-plugins')" "case 9: no build plugins"

# case 10: a page stops at its size limit and keeps the newer entries
setup_project
awk 'BEGIN { for (i = 1; i <= 200; i++) printf "| r%03d | src | Rule number %03d | a | b | minor | x |\n", i, i }' \
  >>"$KIT_REPO/.tasks/add-cart/specs/code-style.md"
boot
style="$pages/code-style.md"
t_assert_eq 0 "$RC" "case 10: exit"
length=0
[ ! -f "$style" ] || length="$(awk 'END { print NR }' "$style")"
within=no
if [ "$length" -gt 0 ] && [ "$length" -le 500 ]; then within=yes; fi
t_assert_eq yes "$within" "case 10: a page of at most 500 lines, got $length"
t_assert_eq 1 "$(count_line "$style" '### rule-r200')" "case 10: the newest row"
t_assert_eq 1 "$(count_line "$style" '### answer-add-cart-l6')" "case 10: the decided entry"
t_assert_eq 0 "$(count_line "$style" '### rule-r001')" "case 10: the oldest row"
t_assert_contains $'\n'"$OUT" $'\nomitted code-style: ' "case 10: the omitted entries are counted"

# case 11: entry edge cases
# setup_edge: a new project without past tasks and an empty task directory "edge", whose path is set in edge.
setup_edge() {
  setup_project notasks
  edge="$KIT_REPO/.tasks/edge"
  mkdir -p "$edge/specs" "$edge/research"
}

# rule_table <rule id> <scope glob>: a code style table of one row, which is line 3.
rule_table() { printf '| rule_id | scope glob | rule |\n|---|---|---|\n| %s | %s | A long scope rule |\n' "$1" "$2"; }

# An answer that takes the id of a renamed census entry: each id stands once.
setup_edge
printf '%s\n' '- edge-Q1 (2026-03-01): architecture-and-stack#dependencies stays as pinned' \
  '- edge-Q2 (2026-03-02): architecture-and-stack#dependencies-in-code lists requests only' \
  >"$edge/research/answers.md"
boot
aas="$pages/architecture-and-stack.md"
t_assert_eq 0 "$RC" "case 11 repeated id: exit"
t_assert_eq 1 "$(count_line "$aas" '### dependencies')" "case 11 repeated id: dependencies"
t_assert_eq 1 "$(count_line "$aas" '### dependencies-in-code')" "case 11 repeated id: dependencies-in-code"
entry_has "$aas" dependencies-in-code '- by: owner' "case 11 repeated id: the answer holds the id"

# The cut of a long body ends right after lib/secrets, which makes a secret path of a harmless one.
setup_edge
rule_table long-scope "$(printf '%0376d' 0) lib/secrets-tool/**" >"$edge/specs/code-style.md"
boot
t_assert_eq 0 "$RC" "case 11 cut into a secret path: exit"
reports 'withheld .tasks/edge/specs/code-style.md:3' "case 11 cut into a secret path: withheld"
absent "case 11 cut into a secret path" 'lib/secrets'

# A URL anchor is no point reference, also after a query.
setup_edge
printf '%s\n' '- edge-Q1 (2026-03-01): See https://example.com/documentation#install for the steps' \
  '- edge-Q2 (2026-03-01): See https://example.com/?page=documentation#install too' >"$edge/research/answers.md"
boot
t_assert_eq 0 "$RC" "case 11 URL anchor: exit"
t_assert_exit 1 test -e "$pages/documentation.md"
reports 'unmapped .tasks/edge/research/answers.md:1' "case 11 URL anchor: after a path"
reports 'unmapped .tasks/edge/research/answers.md:2' "case 11 URL anchor: after a query"

# The cut would keep 14 characters of a secret, which no test of the cut body sees; and an answer with a secret path.
setup_edge
secret="$(kit_secret)"
rule_table long-secret "$(printf '%0373d' 0) $secret" >"$edge/specs/code-style.md"
printf '%s\n' '- edge-Q1 (2026-03-01): architecture-and-stack#data-store is in lib/secrets/db.json' \
  >"$edge/research/answers.md"
boot
t_assert_eq 0 "$RC" "case 11 shortened secret: exit"
reports 'withheld .tasks/edge/specs/code-style.md:3' "case 11 shortened secret: the row"
reports 'withheld .tasks/edge/research/answers.md:1' "case 11 shortened secret: the answer"
absent "case 11 shortened secret: part of the value" "${secret:0:10}"
absent "case 11 shortened secret: the path in the answer" 'lib/secrets'

# case 12: a census value with a secret is left out, and the clean values of its field are kept
# plant_secret_dir: a new project without past tasks whose index holds a top-level directory named like a secret, which
# is set in secret.
plant_secret_dir() {
  local blob
  setup_project notasks
  secret="$(kit_secret)"
  blob="$(printf 'CANARY-BLOB\n' | git -C "$KIT_REPO" hash-object -w --stdin)"
  git -C "$KIT_REPO" update-index --add --cacheinfo "100644,$blob,$secret/tool.txt"
}
plant_secret_dir
boot
t_assert_eq 0 "$RC" "case 12: exit"
entry_has "$pages/architecture-and-stack.md" top-level-directories '- value: ["src", "tests", "web"]' \
  "case 12: the clean values are kept"
reports 'withheld census top_level_dirs' "case 12: the withheld field is named"
absent "case 12: the directory named like a secret" "$secret"

# case 13: --project-dir reaches page write, so the pages land in the configured pages directory
# boot_configured: a bootstrap of a new project without past tasks whose flow-config.json names design/pages. Sets
# pages to that directory.
boot_configured() {
  local proj
  setup_project notasks
  proj="$(t_tmpdir)"
  printf '{"pages_dir": "design/pages"}\n' >"$proj/flow-config.json"
  mkdir -p "$KIT_REPO/design/pages"
  pages="$KIT_REPO/design/pages"
  capture "$BASH" "$entry" bootstrap --tree "$KIT_REPO" --project-dir "$proj"
}
boot_configured
t_assert_eq 0 "$RC" "case 13: exit"
t_assert_eq "architecture-and-stack build-release-and-operations quality-and-testing " "$(page_names)" \
  "case 13: the pages of the configured directory"
t_assert_exit 1 test -e "$KIT_REPO/docs/direction"
reports 'written design/pages/architecture-and-stack.md' "case 13: the configured directory is reported"

# Mutant controls of cases 12 and 13: each runs a scratch copy of the plugin with one line of the module changed.
mdir="$(t_tmpdir)"
cp -R "$root/plugins/harness" "$mdir/harness"
lib="$root/plugins/harness/lib/direction-bootstrap.sh"
entry="$mdir/harness/bin/harness-direction"

# control 12: without the filter of single values the whole entry is withheld
sed 's/kept = \[member for member in members if not withheld(entry(\[member]))]/kept = list(members)/' "$lib" \
  >"$mdir/harness/lib/direction-bootstrap.sh"
t_assert_exit 1 cmp -s "$lib" "$mdir/harness/lib/direction-bootstrap.sh"
plant_secret_dir
boot
t_assert_eq 0 "$RC" "control 12: exit"
t_assert_eq 1 "$(count_line "$pages/architecture-and-stack.md" 'approval: draft')" "control 12: the page is written"
t_assert_eq 0 "$(count_line "$pages/architecture-and-stack.md" '### top-level-directories')" \
  "control 12: the mutant drops the entry"

# control 13: without --project-dir the pages land in the default directory
# shellcheck disable=SC2016
sed 's/extra=(--project-dir "\$project")/extra=()/' "$lib" >"$mdir/harness/lib/direction-bootstrap.sh"
t_assert_exit 1 cmp -s "$lib" "$mdir/harness/lib/direction-bootstrap.sh"
boot_configured
t_assert_eq 0 "$RC" "control 13: exit"
t_assert_eq "" "$(page_names)" "control 13: the configured directory holds no page"
t_assert_exit 0 test -d "$KIT_REPO/docs/direction"
entry="$root/plugins/harness/bin/harness-direction"

t_summary
