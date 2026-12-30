#!/usr/bin/env bash
# Test of the shipped aspect data plugins/harness/aspects/core.json through the real entry, level lookup, page lint
# and parser: the twelve ids, the levels, the size limits, the enforcers and the filled page templates. It asserts
# the shipped data only. Runs offline and writes only in scratch.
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
io="$(t_tmpdir)"

core="$root/plugins/harness/aspects/core.json"
entry="$root/plugins/harness/bin/harness-direction"
merged="$io/merged.json"

ids="product-and-scope architecture-and-stack data interfaces-and-contracts design-and-user-experience"
ids="$ids quality-and-testing security-and-privacy build-release-and-operations performance-and-resources"
ids="$ids dependencies-and-tools documentation code-style"
asks="architecture-and-stack data security-and-privacy"

placeholders=" <level> <specialist> <governs> <drafted_by> <source> <statement> <state> <rule> <languages>"
placeholders="$placeholders <dependencies> <modules> <top_level_dirs> <build_plugins> <platform_targets> <layers> "
fields="languages dependencies modules top_level_dirs build_plugins platform_targets layers"

# The value of every placeholder but level, which each aspect takes from the data.
fixtures='{
  "specialist": "none",
  "governs": ["app/**"],
  "drafted_by": "fl-topic",
  "source": "brief.md:1",
  "statement": "Fixture statement.",
  "state": "decided",
  "rule": "Fixture rule.",
  "languages": ["Kotlin"],
  "dependencies": ["org.example:library"],
  "modules": [":app"],
  "top_level_dirs": ["app", "docs"],
  "build_plugins": ["java-library"],
  "platform_targets": [{"name": "minSdk", "value": "24"}],
  "layers": [
    {"name": "domain", "paths": ["app/domain/**"], "imports": []},
    {"name": "ui", "paths": ["app/ui/**"], "imports": ["domain"]}
  ]
}'

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

# aspects: the real entry, run in the scratch project.
# shellcheck disable=SC2329 # invoked through capture
aspects() { (cd "$KIT_REPO" && "$BASH" "$entry" aspects); }

# data_root <aspect id> <jq filter>: prints a new data root that holds only the shipped core file, rewritten by the
# filter, which reads the id as $id.
data_root() {
  local d
  d="$(t_tmpdir)" || return 1
  mkdir "$d/aspects" || return 1
  jq --arg id "$1" "$2" "$core" >"$d/aspects/core.json" || return 1
  printf '%s\n' "$d"
}

# template <aspect id> <file>: writes the shipped page template byte for byte.
template() { jq -j --arg id "$1" '.aspects[] | select(.id == $id) | .page_template' "$core" >"$2"; }

# fill_page <template file> <level> <page file>: replaces every placeholder with its fixture value, literally.
fill_page() {
  jq -j -R -s --arg level "$2" --argjson fixtures "$fixtures" \
    'reduce ($fixtures + {level: $level} | to_entries[]) as $e
       (.; split("<" + $e.key + ">") | join($e.value | if type == "string" then . else tojson end))' \
    "$1" >"$3"
}

# ---- Case 1: the shipped file is JSON with the two keys of a core file
t_assert_exit 0 jq empty "$core"
t_assert_eq '["aspects","schema"]' "$(jq -c keys "$core")" "keys of the core file"

# ---- Case 2: the entry on the shipped data lists the twelve core aspects
capture aspects
t_assert_eq 0 "$RC" "shipped data: exit"
t_assert_eq "" "$ERR" "shipped data: stderr"
cp "$io/out" "$merged"
t_assert_eq "$ids" "$(jq -r '[.aspects[].id] | join(" ")' "$merged")" "shipped data: ids in order"
t_assert_eq '["core"]' "$(jq -c '[.aspects[].source] | unique' "$merged")" "shipped data: every source is core"

# ---- Case 3: removing any one aspect is a finding
for id in $ids; do
  # shellcheck disable=SC2016 # $id is a jq variable
  d="$(data_root "$id" 'del(.aspects[] | select(.id == $id))')"
  HARNESS_DIRECTION_DATA_ROOT="$d" capture aspects
  t_assert_eq 1 "$RC" "without $id: exit"
  t_assert_eq "" "$OUT" "without $id: stdout"
  t_assert_contains "$ERR" "harness-direction: aspects: $id: core aspect missing" "without $id: cause"
done

# ---- Case 4: the level of every decision point without an owner setting
export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-aspects.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-page.sh"

t_assert_eq 0 "$(jq '[.aspects[].decision_points[] | select(has("level"))] | length' "$merged")" \
  "no decision point carries its own level"
for id in $ids; do
  want=decide-and-report
  case " $asks " in *" $id "*) want=ask ;; esac
  points="$(jq -r --arg id "$id" '.aspects[] | select(.id == $id) | .decision_points[].id' "$merged")"
  t_assert_exit 0 test -n "$points"
  for point in $points; do
    RC=0
    got="$(direction_aspects_level "$id" "$point" "" "" <"$merged" 2>"$io/err")" || RC=$?
    t_assert_eq "0 $want" "$RC $got" "level of $id $point"
  done
done

# ---- Case 5: the five stack points of architecture and stack
for point in language runtime framework data-store build-system; do
  t_assert_eq true "$(jq --arg point "$point" '.aspects[] | select(.id == "architecture-and-stack")
    | any(.decision_points[]; .id == $point)' "$merged")" "stack point $point"
done

# ---- Case 6: twelve separate page_size_limit fields of 500
t_assert_eq '[500,500,500,500,500,500,500,500,500,500,500,500]' \
  "$(jq -c '[.aspects[].page_size_limit]' "$core")" "shipped size limits"
for id in $ids; do
  # shellcheck disable=SC2016 # $id is a jq variable
  d="$(data_root "$id" '(.aspects[] | select(.id == $id) | .page_size_limit) = 42')"
  HARNESS_DIRECTION_DATA_ROOT="$d" capture aspects
  t_assert_eq 0 "$RC" "limit of $id changed: exit"
  t_assert_eq '[42]' "$(jq -c --arg id "$id" '[.aspects[] | select(.id == $id) | .page_size_limit]' "$io/out")" \
    "limit of $id changed: its own value"
  t_assert_eq '[500,500,500,500,500,500,500,500,500,500,500]' \
    "$(jq -c --arg id "$id" '[.aspects[] | select(.id != $id) | .page_size_limit]' "$io/out")" \
    "limit of $id changed: the other eleven"
done

# ---- Case 7: every check names an enforcer of the known set, or null
t_assert_eq 12 "$(jq '[.aspects[] | select((.checks | length) > 0)] | length' "$core")" "aspects with a check"
t_assert_eq '[]' "$(jq -c '[.aspects[].checks[] | select((has("enforcer")
  and (.enforcer == null or .enforcer == "rubric item" or .enforcer == "existing gate"
    or .enforcer == "structure diff" or .enforcer == "import rules" or .enforcer == "document lint")) | not)]' "$core")" \
  "checks with a missing or unknown enforcer"

# ---- Cases 8 and 9: a page filled from each template passes the lint, and the parser returns its entries
pages="$io/pages"
mkdir "$pages"
for id in $ids; do
  tpl="$io/$id.template"
  page="$pages/$id.md"
  template "$id" "$tpl"
  tokens="$(grep -oE '<[a-z_]+>' "$tpl" | sort -u || true)"
  t_assert_exit 0 test -n "$tokens"
  unknown=""
  for token in $tokens; do
    case "$placeholders" in
      *" $token "*) ;;
      *) unknown="$unknown $token" ;;
    esac
  done
  t_assert_eq "" "$unknown" "$id: placeholders outside the closed set"

  level="$(jq -r --arg id "$id" '.aspects[] | select(.id == $id) | .level' "$core")"
  fill_page "$tpl" "$level" "$page"
  t_assert_eq "" "$(grep -oE '<[a-z_]+>' "$page" || true)" "$id: placeholders left in the filled page"
  capture direction_page_lint "$KIT_REPO" "$page" "$pages"
  t_assert_eq 0 "$RC" "$id: lint exit"
  t_assert_eq "" "$OUT" "$id: lint stdout"
  t_assert_eq "" "$ERR" "$id: lint stderr"

  capture direction_page_parse "$page"
  t_assert_eq 0 "$RC" "$id: parser exit"
  parsed="$io/$id.parsed.json"
  cp "$io/out" "$parsed"
  want="$(jq -c --arg id "$id" '[.aspects[] | select(.id == $id) | .decision_points[].id]' "$core")"
  got="$(jq -c '[.entries[] | select(.section == "decision-points") | .id]' "$parsed")"
  t_assert_eq "$want" "$got" "$id: decision point entries"
  want="$(jq -c --arg id "$id" '[.aspects[] | select(.id == $id) | .checks[]
    | [.check, (.enforcer // "none exists yet")]]' "$core")"
  got="$(jq -c '[.entries[] | select(.section == "rules") | [.rule, .check]]' "$parsed")"
  t_assert_eq "$want" "$got" "$id: rule entries"
done

# Case 9: exactly one entry of the filled architecture page per compared field, with the fixture value.
parsed="$io/architecture-and-stack.parsed.json"
for field in $fields; do
  want="$(jq -cS --arg field "$field" '[.[$field]]' <<<"$fixtures")"
  got="$(jq -cS --arg field "$field" '[.entries[] | select(.field == $field) | .value]' "$parsed")"
  t_assert_eq "$want" "$got" "architecture page: the value of $field"
done

# ---- Case 10: planted bad inputs
unfilled="$io/unfilled"
mkdir "$unfilled"
template architecture-and-stack "$unfilled/architecture-and-stack.md"
capture direction_page_lint "$KIT_REPO" "$unfilled/architecture-and-stack.md" "$unfilled"
t_assert_eq 1 "$RC" "unfilled template: lint exit"
t_assert_eq "" "$OUT" "unfilled template: lint stdout"
t_assert_contains "$ERR" ": page-format: " "unfilled template: the governs placeholder is refused"
t_assert_contains "$ERR" ": page-value: " "unfilled template: a value placeholder is refused"

d="$(t_tmpdir)"
HARNESS_DIRECTION_DATA_ROOT="$d" capture aspects
t_assert_eq 2 "$RC" "data root without a core file: exit"
t_assert_eq "" "$OUT" "data root without a core file: stdout"
t_assert_contains "$ERR" "harness-direction: aspects: cannot read aspects/core.json" \
  "data root without a core file: cause"

t_summary
