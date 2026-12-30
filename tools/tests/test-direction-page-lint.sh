#!/usr/bin/env bash
# Test of the page module lib/direction-page.sh on the page-lint fixtures and on edited copies of the clean page:
# the parser values, every lint rule with a passing case and planted bad inputs, secrets that are never printed,
# missing input (exit 2), the size limit and frontmatter boundaries, and the module entry, which refuses `page write`,
# `record` and `merge-page` without arguments and serves no `promote` yet. Runs offline and writes only in scratch.
# It asserts nothing about shipped aspect data.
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

fx="$here/fixtures/direction/page-lint"
data="$fx/data"
export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
export HARNESS_DIRECTION_DATA_ROOT="$data"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-page.sh"

file=architecture-and-stack.md
pages="$fx/pages"
clean="$pages/$file"
previous="$fx/previous/$file"
io="$(t_tmpdir)"

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

# lint <page> <pages dir> [<previous page>]: the scratch project is the tree.
lint() { capture direction_page_lint "$KIT_REPO" "$@"; }

parse() { capture direction_page_parse "$@"; }

# expect_clean <label>
expect_clean() {
  t_assert_eq 0 "$RC" "$1: exit"
  t_assert_eq "" "$OUT" "$1: stdout"
  t_assert_eq "" "$ERR" "$1: stderr"
}

# expect_only <rule> <label>: exit 1 and finding lines of this rule only.
expect_only() {
  local other
  t_assert_eq 1 "$RC" "$2: exit"
  t_assert_eq "" "$OUT" "$2: stdout"
  t_assert_contains "$ERR" ": $1: " "$2: rule"
  other="$(grep -vE "^harness-direction: page: .+:[0-9]+: $1: .+" "$io/err" || true)"
  t_assert_eq "" "$other" "$2: a line of another rule or form"
}

# expect_missing <label>
expect_missing() {
  t_assert_eq 2 "$RC" "$1: exit"
  t_assert_not_contains "$OUT$ERR" PASS "$1: no PASS"
}

# unprinted <label> <string>: neither stream of the last run holds the string, which a failure does not echo.
unprinted() {
  local found=no
  case "$OUT$ERR" in *"$2"*) found=yes ;; esac
  t_assert_eq no "$found" "$1: a planted string is printed"
}

# edit <entry id or empty> <line prefix> [<new text>]: prints a copy of the clean page in which the first line with
# the prefix, inside the entry when one is named, is replaced by the text, or dropped without one. It fails when no
# line matched. The text passes through ENVIRON, so a backslash stays literal.
edit() {
  local d drop=0
  [ $# -ge 3 ] || drop=1
  d="$(t_tmpdir)" || return 1
  E="${1:+### $1}" P="$2" N="${3:-}" D="$drop" awk '
    BEGIN { inside = (ENVIRON["E"] == "") }
    ENVIRON["E"] != "" && /^##/ { inside = ($0 == ENVIRON["E"]) }
    inside && !hit && index($0, ENVIRON["P"]) == 1 { hit = 1; if (ENVIRON["D"] != "1") print ENVIRON["N"]; next }
    { print }
    END { exit hit ? 0 : 1 }
  ' "$clean" >"$d/$file" || return 1
  printf '%s\n' "$d/$file"
}

# append <line>...: prints a copy of the clean page with these lines at its end.
append() {
  local d
  d="$(t_tmpdir)" || return 1
  { cat "$clean" && printf '%s\n' "$@"; } >"$d/$file" || return 1
  printf '%s\n' "$d/$file"
}

# copy_as <file name>: prints an unchanged copy of the clean page under that name.
copy_as() {
  local d
  d="$(t_tmpdir)" || return 1
  cp "$clean" "$d/$1" || return 1
  printf '%s\n' "$d/$1"
}

# fact_page [<field line>...]: prints a copy of the clean page whose found-frameworks entry holds "- state: fact"
# and these lines only.
fact_page() {
  local d block
  d="$(t_tmpdir)" || return 1
  block="$(printf '%s\n' "- state: fact" "$@")"
  B="$block" awk '
    /^##/ {
      inside = ($0 == "### found-frameworks")
      if (inside) { print; print ENVIRON["B"]; print ""; hit = 1; next }
    }
    !inside { print }
    END { exit hit ? 0 : 1 }
  ' "$clean" >"$d/$file" || return 1
  printf '%s\n' "$d/$file"
}

# entry_is <entry id> <expected {field, value}>: compares the entry of the parser output in $io/out.
entry_is() {
  local want got
  want="$(jq -cS . <<<"$2")"
  got="$(jq -cS --arg id "$1" '.entries[] | select(.id == $id) | {field, value}' "$io/out")" || got="no JSON"
  t_assert_eq "$want" "$got" "parsed field and value of $1"
}

# ---- The clean page
lint "$clean" "$pages"
expect_clean "clean page"
lint "$clean" "$pages" "$previous"
expect_clean "clean page against the previous page, which holds a live entry that is gone"

# ---- The planted pages
# planted <name> <rule>
planted() {
  lint "$fx/planted/$1/$file" "$fx/planted/$1"
  expect_only "$2" "planted $1"
}
planted over-limit page-size
planted state-maybe page-state
planted no-mark page-statement-mark
planted duplicate-id page-duplicate-id
planted secret-path page-secret-path
planted broken-supersedes page-supersedes-missing

gone="$fx/planted/removed-superseded"
lint "$gone/$file" "$gone" "$previous"
expect_only page-superseded-deleted "removed superseded entry"
lint "$gone/$file" "$gone"
expect_clean "removed superseded entry without a previous page"
page="$(edit old-build-tool "- superseded:")"
lint "$page" "$pages" "$previous"
expect_only page-superseded-deleted "superseded entry that lost its mark"

# ---- Parser values
parse "$clean"
t_assert_eq 0 "$RC" "parse of the clean page"
t_assert_eq "" "$ERR" "parse of the clean page: stderr"
entry_is approved-libraries '{"field": "dependencies", "value": ["org.slf4j:slf4j-api", "@angular/core"]}'
entry_is allowed-modules '{"field": "modules", "value": [":app", ":core-lib"]}'
entry_is allowed-top-level '{"field": "top_level_dirs", "value": ["app", "core-lib", "docs"]}'
entry_is project-languages '{"field": "languages", "value": ["Kotlin", "Objective-C++"]}'
entry_is allowed-build-plugins \
  '{"field": "build_plugins", "value": ["com.android.application", "org.jetbrains.kotlin.jvm"]}'
entry_is platform-minimum '{"field": "platform_targets",
  "value": [{"name": "minSdk", "value": "24"}, {"name": "targetSdk", "value": "35"}]}'
entry_is layer-direction '{"field": "layers", "value": [
  {"name": "domain", "paths": ["app/domain/**"], "imports": []},
  {"name": "ui", "paths": ["app/ui/**"], "imports": ["domain"]}]}'
entry_is found-frameworks '{"field": "frameworks", "value": ["Jetpack Compose"]}'
t_assert_eq fact "$(jq -r '.entries[] | select(.id == "found-frameworks") | .state' "$io/out")" "state of the fact"

# ---- Malformed values
# refused_value <entry id> <value> <label>
refused_value() {
  local page
  page="$(edit "$1" "- value:" "- value: $2")"
  lint "$page" "$pages"
  expect_only page-value "$1, $3"
  parse "$page"
  t_assert_eq 1 "$RC" "$1, $3: parse exit"
  t_assert_eq "" "$OUT" "$1, $3: parse stdout"
}
refused_value approved-libraries '["org.slf4j:slf4j-api",' "not JSON"
refused_value approved-libraries '["org.slf4j:slf4j-api", 1]' "a number in a string array"
refused_value allowed-modules '[":app" ":core-lib"]' "not JSON"
refused_value allowed-modules '":app"' "a string instead of an array"
refused_value allowed-top-level '["app",]' "not JSON"
refused_value allowed-top-level '["app", "app"]' "a duplicate name"
refused_value project-languages '[Kotlin]' "not JSON"
refused_value project-languages '["Kotlin", ""]' "an empty name"
refused_value allowed-build-plugins '["com.android.application"' "not JSON"
refused_value allowed-build-plugins '{"name": "com.android.application"}' "an object instead of an array"
refused_value platform-minimum '[{"name": "minSdk", "value": }]' "not JSON"
refused_value platform-minimum '[{"name": "minSdk"}]' "an object without value"
refused_value layer-direction '[{"name": "ui"' "not JSON"
refused_value layer-direction '[{"name": "ui", "paths": ["app/ui/**"], "imports": ["domain"]}]' \
  "an import of an undeclared layer"

# ---- Census fields
census='languages top_level_dirs dependencies frameworks modules build_plugins build_settings platform_targets tests ci'
for name in $census; do
  case "$name" in
    build_settings | platform_targets) value='[{"name": "a", "value": "b"}]' ;;
    *) value='["a"]' ;;
  esac
  page="$(fact_page "- field: $name" "- value: $value")"
  lint "$page" "$pages"
  expect_clean "fact of $name"
  parse "$page"
  t_assert_eq 0 "$RC" "fact of $name: parse exit"
  entry_is found-frameworks "{\"field\": \"$name\", \"value\": $value}"
done

# refused_fact <label> [<field line>...]
refused_fact() {
  local label="$1" page
  shift
  page="$(fact_page "$@")"
  lint "$page" "$pages"
  expect_only page-census-field "$label"
}
refused_fact "fact of an unknown field" "- field: linters" '- value: ["a"]'
refused_fact "fact of layers" "- field: layers" '- value: [{"name": "a", "paths": ["app/**"], "imports": []}]'
refused_fact "fact without field and value"
refused_fact "fact with a value and no field" '- value: ["a"]'

# ---- A token-shaped string is found and never printed
planted_string="$(kit_secret)"
escaped='\u0067'"${planted_string#g}"

# hidden <label> <page>
hidden() {
  local found=no
  lint "$2" "$pages"
  t_assert_eq 1 "$RC" "$1: lint exit"
  case "$ERR" in *": page-secret: "*) found=yes ;; esac
  t_assert_eq yes "$found" "$1: lint names page-secret"
  unprinted "$1, lint" "$planted_string"
  unprinted "$1, lint, escaped" "$escaped"
  parse "$2"
  t_assert_eq 1 "$RC" "$1: parse exit"
  unprinted "$1, parse" "$planted_string"
  unprinted "$1, parse, escaped" "$escaped"
}
page="$(edit no-server "No server part." "No server part $planted_string")"
hidden "token in body text" "$page"
page="$(edit "" "specialist:" "specialist: $planted_string")"
hidden "token in a head value" "$page"
page="$(edit "" "### open-cache" "### $planted_string")"
hidden "token in an entry heading" "$page"
page="$(edit approved-libraries "- value:" "- value: [\"$planted_string\"]")"
hidden "token in a value" "$page"
page="$(edit approved-libraries "- value:" "- value: [\"$escaped\"]")"
hidden "escaped token in a value" "$page"

# ---- The other secret patterns, each assembled here so that no source line has the shape of a secret
word="pass""word"
samples=(
  "-----BEGIN RSA PRIVATE ""KEY-----"
  "AK""IA""ABCDEFGHIJKLMNOP"
  "github_""pat_a1B2c3D4"
  "glpat""-a1B2c3D4"
  "xox""b-a1B2c3D4"
  "sk""-a1B2c3D4e5F6a1B2c3D4e5F6"
  "$word = \"a1B2c3D4e5F6\""
)
for sample in "${samples[@]}"; do
  label="pattern sample ${sample%"${sample#????}"}"
  page="$(edit no-server "No server part." "No server part $sample")"
  lint "$page" "$pages"
  expect_only page-secret "$label"
  unprinted "$label" "$sample"
done

# ---- Missing input
absent="$(t_tmpdir)"
lint "$absent/$file" "$pages"
expect_missing "lint of an absent page"
parse "$absent/$file"
expect_missing "parse of an absent page"
lint "$clean" "$absent/no-pages"
expect_missing "absent pages dir"
lint "$clean" "$pages" "$absent/$file"
expect_missing "absent previous page"
page="$(edit "" "---")"
lint "$clean" "$pages" "$page"
expect_missing "previous page without frontmatter"

export HARNESS_DIRECTION_DATA_ROOT="$absent"
lint "$clean" "$pages"
expect_missing "data root without aspects/core.json"
export HARNESS_DIRECTION_DATA_ROOT="$data"

linked="$(t_tmpdir)"
mkdir "$linked/decisions"
cp "$pages/decisions/"*.md "$linked/decisions/"
lint "$clean" "$linked"
expect_clean "copied decision records"
ln -s architecture-and-stack-build-tool.md "$linked/decisions/architecture-and-stack-linked.md"
lint "$clean" "$linked"
expect_missing "symbolic link as a decision record"

unclosed="$(t_tmpdir)"
mkdir "$unclosed/decisions"
printf '%s\n' '---' 'supersedes: architecture-and-stack-old-build-tool' '# Open head' \
  >"$unclosed/decisions/architecture-and-stack-open-head.md"
lint "$clean" "$unclosed"
expect_missing "decision record with an unclosed frontmatter"

lint "$clean"
expect_missing "lint with two arguments"
lint "$clean" "$pages" "$previous" extra
expect_missing "lint with five arguments"
parse
expect_missing "parse without an argument"
parse "$clean" "$clean"
expect_missing "parse with two arguments"

# ---- Boundaries of the size limit
# limit_root <n>: prints a scratch data root in which the limit of the clean page's aspect is <n>.
limit_root() {
  local d
  d="$(t_tmpdir)" || return 1
  mkdir "$d/aspects" || return 1
  jq --argjson n "$1" '(.aspects[] | select(.id == "architecture-and-stack") | .page_size_limit) = $n' \
    "$data/aspects/core.json" >"$d/aspects/core.json" || return 1
  printf '%s\n' "$d"
}
count="$(awk 'END { print NR }' "$clean")"
at_limit="$(limit_root "$count")"
below="$(limit_root "$((count - 1))")"
cut="$(t_tmpdir)/$file"
printf '%s' "$(cat "$clean")" >"$cut"
t_assert_eq "$((count - 1))" "$(wc -l <"$cut" | tr -d '[:space:]')" "the cut copy ends without a newline"

export HARNESS_DIRECTION_DATA_ROOT="$at_limit"
lint "$clean" "$pages"
expect_clean "line count equal to the limit"
lint "$cut" "$pages"
expect_clean "unterminated last line at the limit"
export HARNESS_DIRECTION_DATA_ROOT="$below"
lint "$clean" "$pages"
expect_only page-size "one line above the limit"
lint "$cut" "$pages"
expect_only page-size "unterminated last line above the limit"
export HARNESS_DIRECTION_DATA_ROOT="$data"

# ---- Boundaries of the frontmatter and of secret paths
# head_case <label> <head line prefix> <new text>: an edit of the frontmatter that must be page-format.
head_case() {
  local page
  page="$(edit "" "$2" "$3")"
  lint "$page" "$pages"
  expect_only page-format "$1"
}
head_case "quoted approval" "approval:" 'approval: "approved"'
head_case "approval followed by a no-break space" "approval:" "approval: approved$(printf '\302\240')"
head_case "duplicate head key" "level:" $'level: ask\nlevel: ask'
bom="$(t_tmpdir)/$file"
{
  printf '\357\273\277'
  cat "$clean"
} >"$bom"
lint "$bom" "$pages"
expect_only page-format "byte order mark"

t_assert_exit 0 grep -qw secrets "$clean"
# refused_path <label> <entry id or empty> <line prefix> <new text>
refused_path() {
  local page
  page="$(edit "$2" "$3" "$4")"
  lint "$page" "$pages"
  expect_only page-secret-path "$1"
}
refused_path "governs glob under an env segment" "" "governs:" 'governs: ["app/.env/**"]'
refused_path "escaped governs glob under an env segment" "" "governs:" 'governs: ["app/\u002eenv/**"]'
refused_path "escaped env path in a value" allowed-modules "- value:" '- value: ["config/\u002eenv.local"]'

# ---- Format faults
# refused <rule> <label> <page>
refused() {
  lint "$3" "$pages"
  expect_only "$1" "$2"
}
page="$(append "" "## Notes")"
refused page-format "unknown section heading" "$page"
page="$(edit "" "## Direction" $'## Direction\nLoose text.')"
refused page-format "text before the first entry of Direction" "$page"
# shellcheck disable=SC2016 # the backticks are a literal code fence
page="$(append '```')"
refused page-format "unclosed fence" "$page"
page="$(edit no-server "No server part." $'No server part.\n\n- superseded: build-tool')"
refused page-format "field line after a blank line" "$page"
page="$(edit "" "aspect:")"
refused page-format "no aspect line" "$page"
page="$(edit "" "aspect:" "aspect:")"
refused page-format "empty aspect" "$page"
page="$(edit "" "aspect:" "aspect: no-such-aspect")"
mv "$page" "${page%/*}/no-such-aspect.md"
refused page-aspect "unknown aspect" "${page%/*}/no-such-aspect.md"
page="$(copy_as other-name.md)"
refused page-aspect "file stem that differs from the aspect" "$page"

# shellcheck disable=SC2016 # the backticks are a literal code fence
page="$(append '```' "### maybe-not" "- state: maybe" '```')"
lint "$page" "$pages"
expect_clean "entry heading and state inside a closed fence"

# ---- Frontmatter values
# accepted <label> <head line prefix> <new text>
accepted() {
  local page
  page="$(edit "" "$2" "$3")"
  lint "$page" "$pages"
  expect_clean "$1"
}
accepted "approval not-applicable with a reason" "approval:" $'approval: not-applicable\nreason: no such part'
head_case "approval not-applicable without a reason" "approval:" "approval: not-applicable"
accepted "approval draft" "approval:" "approval: draft"
accepted "level decide-and-report" "level:" "level: decide-and-report"
head_case "unknown level" "level:" "level: sometimes"
head_case "unknown approval" "approval:" "approval: maybe"

# ---- The page is not ignored by the project
mkdir -p "$KIT_REPO/docs/direction"
cp "$clean" "$KIT_REPO/docs/direction/$file"
t_assert_exit 1 git -C "$KIT_REPO" check-ignore -q "docs/direction/$file"

# ---- Module contract: missing arguments are refused, `promote` is not built, and nothing is written
entry="$root/plugins/harness/bin/harness-direction"
# snapshot: every path of the scratch project and the checksum of every file.
snapshot() {
  find "$KIT_REPO" | LC_ALL=C sort
  find "$KIT_REPO" -type f -exec cksum {} + | LC_ALL=C sort
}
# run_entry <arguments...>
# shellcheck disable=SC2329 # invoked through capture
run_entry() { (cd "$KIT_REPO" && "$BASH" "$entry" "$@"); }
before="$(snapshot)"
capture run_entry page write
t_assert_eq 2 "$RC" "page write without arguments: exit"
t_assert_eq "" "$OUT" "page write without arguments: stdout"
t_assert_contains "$ERR" "harness-direction: page write: --tree is required" "page write without arguments: stderr"
capture run_entry record
t_assert_eq 2 "$RC" "record without arguments: exit"
t_assert_eq "" "$OUT" "record without arguments: stdout"
t_assert_contains "$ERR" "harness-direction: record: --tree is required" "record without arguments: stderr"
capture run_entry merge-page
t_assert_eq 2 "$RC" "merge-page without operands: exit"
t_assert_eq "" "$OUT" "merge-page without operands: stdout"
t_assert_contains "$ERR" "harness-direction: merge-page: " "merge-page without operands: stderr"
capture run_entry promote
t_assert_eq 1 "$RC" "promote: exit"
t_assert_eq "" "$OUT" "promote: stdout"
t_assert_contains "$ERR" "is not built yet" "promote: stderr"
t_assert_eq "$before" "$(snapshot)" "the module entry changed the project"
t_assert_eq 0 "$(wc -c <"$KIT_CALLS" | tr -d '[:space:]')" "no stub was called"

t_summary
