#!/usr/bin/env bash
# Test of the shipped android pack data (plugins/harness/packs/android/aspects.json and the fact record in its
# README.md) through the real entry, level lookup, page lint, parser and research lint. It asserts the shipped pack
# data only. Runs offline and writes only in scratch.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091 # the source path resolves only from the repository root
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
# shellcheck disable=SC1091 # the source path resolves only from the repository root
. "$here/fixtures/direction/kit/kit.sh"

unset HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
kit_repo
io="$(t_tmpdir)"

core="$root/plugins/harness/aspects/core.json"
pack_dir="$root/plugins/harness/packs/android"
pack="$pack_dir/aspects.json"
readme="$pack_dir/README.md"
entry="$root/plugins/harness/bin/harness-direction"
merged="$io/merged.json"

# The android fixture is detected through gradlew alone; the python fixture stands for a service project.
android="$(t_tmpdir)"
cp -R "$here/fixtures/doctor/projects/android/." "$android"
service="$(t_tmpdir)"
cp -R "$here/fixtures/doctor/projects/python/." "$service"

placeholders=" <level> <specialist> <governs> <drafted_by> <source> <statement> <state> <rule> "

# The value of every placeholder but level, which each aspect takes from the data.
fixtures='{
  "specialist": "none",
  "governs": ["app/**"],
  "drafted_by": "fl-topic",
  "source": "brief.md:1",
  "statement": "Fixture statement.",
  "state": "decided",
  "rule": "Fixture rule."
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

# aspects <project dir>: the real entry, run in that project.
# shellcheck disable=SC2329 # invoked through capture
aspects() { (cd "$1" && "$BASH" "$entry" aspects); }

# core_root: prints a new data root that holds only the shipped core file.
core_root() {
  local d
  d="$(t_tmpdir)" || return 1
  mkdir "$d/aspects" || return 1
  cp "$core" "$d/aspects/core.json" || return 1
  printf '%s\n' "$d"
}

# pack_root <jq filter>: prints a new data root with the shipped core file, the shipped pack.json and the pack
# aspect data rewritten by the filter.
pack_root() {
  local d
  d="$(core_root)" || return 1
  mkdir -p "$d/packs/android" || return 1
  cp "$pack_dir/pack.json" "$d/packs/android/pack.json" || return 1
  jq "$1" "$pack" >"$d/packs/android/aspects.json" || return 1
  printf '%s\n' "$d"
}

core_ids="$(jq -r '[.aspects[].id] | join(" ")' "$core")"
t_assert_eq 12 "$(jq '.aspects | length' "$core")" "core file: twelve aspects"
arch_checks='[.aspects[] | select(.id == "architecture-and-stack") | .checks[]] | length'
core_arch_checks="$(jq "$arch_checks" "$core")"
pack_points="$(jq -c '[(.aspects[], .additions[]) | .decision_points // [] | .[].id]' "$pack")"
t_assert_exit 0 jq -e 'length > 0' <<<"$pack_points"

# ---- Case 1: the pack file is JSON with the three keys of a pack file
t_assert_exit 0 jq empty "$pack"
t_assert_eq '["additions","aspects","schema"]' "$(jq -c keys "$pack")" "keys of the pack file"

# ---- Case 2: an android project lists the core aspects, then the pack aspects and additions
capture aspects "$android"
t_assert_eq 0 "$RC" "android project: exit"
t_assert_eq "" "$ERR" "android project: stderr"
cp "$io/out" "$merged"
t_assert_eq "$core_ids devices store-rules" "$(jq -r '[.aspects[].id] | join(" ")' "$merged")" \
  "android project: ids in order"
t_assert_eq '["android","android"]' \
  "$(jq -c '[.aspects[] | select(.id == "devices" or .id == "store-rules") | .source]' "$merged")" \
  "android project: source of the pack aspects"
t_assert_eq '["core"]' \
  "$(jq -c '[.aspects[] | select(.id != "devices" and .id != "store-rules") | .source] | unique' "$merged")" \
  "android project: source of the core aspects"
t_assert_eq true "$(jq '.aspects[] | select(.id == "security-and-privacy")
  | any(.decision_points[]; .id == "permissions")' "$merged")" "android project: permissions point"
t_assert_eq true "$(jq '.aspects[] | select(.id == "build-release-and-operations")
  | any(.decision_points[]; .id == "app-signing")' "$merged")" "android project: app-signing point"
t_assert_eq "$((core_arch_checks + 1))" "$(jq "$arch_checks" "$merged")" \
  "android project: one check more in architecture and stack"

# ---- Case 3: a service project lists the core aspects only
capture aspects "$service"
t_assert_eq 0 "$RC" "service project: exit"
t_assert_eq "" "$ERR" "service project: stderr"
t_assert_eq "$core_ids" "$(jq -r '[.aspects[].id] | join(" ")' "$io/out")" "service project: ids"
t_assert_eq '["core"]' "$(jq -c '[.aspects[].source] | unique' "$io/out")" "service project: every source is core"
t_assert_eq '[]' "$(jq -c --argjson pack "$pack_points" \
  '[.aspects[].decision_points[].id | select(. as $id | $pack | index($id))]' "$io/out")" \
  "service project: no pack decision point"
t_assert_eq "$core_arch_checks" "$(jq "$arch_checks" "$io/out")" "service project: checks of architecture and stack"

# ---- Case 4: without the pack data the android project lists the core aspects only
d="$(core_root)"
HARNESS_DIRECTION_DATA_ROOT="$d" capture aspects "$android"
t_assert_eq 0 "$RC" "pack absent: exit"
t_assert_eq "" "$ERR" "pack absent: stderr"
t_assert_eq "$core_ids" "$(jq -r '[.aspects[].id] | join(" ")' "$io/out")" "pack absent: ids"

# ---- Case 5: a pack aspect with the id of a core aspect is a finding
d="$(pack_root '.aspects[0].id = "data"')"
HARNESS_DIRECTION_DATA_ROOT="$d" capture aspects "$android"
t_assert_eq 1 "$RC" "collision: exit"
t_assert_eq "" "$OUT" "collision: stdout"
t_assert_contains "$ERR" "harness-direction: aspects: data: duplicate aspect id" "collision: cause"

rm "$d/packs/android/pack.json"
HARNESS_DIRECTION_DATA_ROOT="$d" capture aspects "$android"
t_assert_eq 2 "$RC" "pack data without pack.json: exit"
t_assert_eq "" "$OUT" "pack data without pack.json: stdout"
t_assert_contains "$ERR" "the pack has no valid pack.json" "pack data without pack.json: cause"

# ---- Case 6: two separate page_size_limit fields of 500
t_assert_eq '[500,500]' "$(jq -c '[.aspects[].page_size_limit]' "$pack")" "shipped size limits"
for index in 0 1; do
  d="$(pack_root ".aspects[$index].page_size_limit = 42")"
  HARNESS_DIRECTION_DATA_ROOT="$d" capture aspects "$android"
  t_assert_eq 0 "$RC" "limit $index changed: exit"
  want='[42,500]'
  [ "$index" = 0 ] || want='[500,42]'
  t_assert_eq "$want" "$(jq -c '[.aspects[] | select(.source == "android") | .page_size_limit]' "$io/out")" \
    "limit $index changed: its own value, and the other stays"
done

# ---- Case 7: the levels without an owner setting
export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-aspects.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-page.sh"

# assert_level <expected level> <aspect id> <point id>
assert_level() {
  local rc=0 got=""
  got="$(direction_aspects_level "$2" "$3" "" "" <"$merged" 2>"$io/err")" || rc=$?
  t_assert_eq "0 $1" "$rc $got" "level of $2 $3"
}

for id in devices store-rules; do
  points="$(jq -r --arg id "$id" '.aspects[] | select(.id == $id) | .decision_points[].id' "$merged")"
  t_assert_exit 0 test -n "$points"
  for point in $points; do
    assert_level decide-and-report "$id" "$point"
  done
done
assert_level ask security-and-privacy permissions
assert_level decide-and-report build-release-and-operations app-signing

# ---- Case 8: a page filled from each pack template passes the lint, and the parser returns its entries
pages="$io/pages"
mkdir "$pages"
for id in devices store-rules; do
  tpl="$io/$id.template"
  page="$pages/$id.md"
  jq -j --arg id "$id" '.aspects[] | select(.id == $id) | .page_template' "$pack" >"$tpl"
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

  level="$(jq -r --arg id "$id" '.aspects[] | select(.id == $id) | .level' "$pack")"
  jq -j -R -s --arg level "$level" --argjson fixtures "$fixtures" \
    'reduce ($fixtures + {level: $level} | to_entries[]) as $e
       (.; split("<" + $e.key + ">") | join($e.value | if type == "string" then . else tojson end))' \
    "$tpl" >"$page"
  t_assert_eq "" "$(grep -oE '<[a-z_]+>' "$page" || true)" "$id: placeholders left in the filled page"
  capture direction_page_lint "$android" "$page" "$pages"
  t_assert_eq 0 "$RC" "$id: lint exit"
  t_assert_eq "" "$OUT" "$id: lint stdout"
  t_assert_eq "" "$ERR" "$id: lint stderr"

  capture direction_page_parse "$page"
  t_assert_eq 0 "$RC" "$id: parser exit"
  parsed="$io/$id.parsed.json"
  cp "$io/out" "$parsed"
  want="$(jq -c --arg id "$id" '[.aspects[] | select(.id == $id) | .decision_points[].id]' "$pack")"
  got="$(jq -c '[.entries[] | select(.section == "decision-points") | .id]' "$parsed")"
  t_assert_eq "$want" "$got" "$id: decision point entries"
  want="$(jq -c --arg id "$id" '[.aspects[] | select(.id == $id) | .checks[]
    | [.check, (.enforcer // "none exists yet")]]' "$pack")"
  got="$(jq -c '[.entries[] | select(.section == "rules") | [.rule, .check]]' "$parsed")"
  t_assert_eq "$want" "$got" "$id: rule entries"
done

# ---- Case 9: planted bad inputs of the lint
unfilled="$io/unfilled"
mkdir "$unfilled"
for id in devices store-rules; do
  capture direction_page_lint "$service" "$pages/$id.md" "$pages"
  t_assert_eq 1 "$RC" "$id in the service project: lint exit"
  t_assert_eq "" "$OUT" "$id in the service project: lint stdout"
  t_assert_contains "$ERR" ": page-aspect: " "$id in the service project: cause"

  cp "$io/$id.template" "$unfilled/$id.md"
  capture direction_page_lint "$android" "$unfilled/$id.md" "$unfilled"
  t_assert_eq 1 "$RC" "$id unfilled template: lint exit"
  t_assert_eq "" "$OUT" "$id unfilled template: lint stdout"
  t_assert_contains "$ERR" ": page-format: " "$id unfilled template: the governs placeholder is refused"
  t_assert_contains "$ERR" ": page-state: " "$id unfilled template: the state placeholder is refused"
done

# ---- Case 10: the fact record passes the research lint; without a web log it checks the claim form only
verify="$root/plugins/harness/bin/harness-verify"
capture bash "$verify" research-lint "$readme"
t_assert_eq 0 "$RC" "fact record: exit"
t_assert_contains "$OUT" "12 claim(s)" "fact record: claim count"

broken="$io/README.md"
sed '/^F-1 /s/ retrieved [0-9-]*;//' "$readme" >"$broken"
t_assert_exit 1 cmp -s "$readme" "$broken"
capture bash "$verify" research-lint "$broken"
t_assert_eq 1 "$RC" "fact record without a retrieval date: exit"
t_assert_contains "$OUT$ERR" "RSL-NODATE" "fact record without a retrieval date: cause"

t_summary
