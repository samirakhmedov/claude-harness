#!/usr/bin/env bash
# Test of harness-direction aspects on the fixture data root and on mutated copies of it: the clean merged
# document, findings (exit 1), input errors (exit 2), detected packs, the level of a decision point, the data root
# without the seam, and a run that calls no stub and writes nothing. It asserts nothing about shipped data.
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

data="$here/fixtures/direction/aspects/data"
entry="$root/plugins/harness/bin/harness-direction"
pack=packs/fixture-pack
marker="$KIT_REPO/fixture-pack.marker"
p='harness-direction: aspects: '
ids="product-and-scope architecture-and-stack data interfaces-and-contracts design-and-user-experience"
ids="$ids quality-and-testing security-and-privacy build-release-and-operations performance-and-resources"
ids="$ids dependencies-and-tools documentation code-style"
io="$(t_tmpdir)"

# run_entry <entry script> <cwd> [args...]: runs the aspects subcommand and sets RC, OUT and ERR.
run_entry() {
  local script="$1" cwd="$2"
  shift 2
  RC=0
  (cd "$cwd" && "$BASH" "$script" aspects "$@" </dev/null) >"$io/out" 2>"$io/err" || RC=$?
  OUT="$(cat "$io/out")"
  ERR="$(cat "$io/err")"
}

# run_aspects <data root> <cwd> [args...]: the entry of this tree with the seam set.
run_aspects() {
  local seam="$1" cwd="$2"
  shift 2
  HARNESS_DIRECTION_DATA_ROOT="$seam" run_entry "$entry" "$cwd" "$@"
}

# copy_data: prints a scratch copy of the fixture data root.
copy_data() {
  local d
  d="$(t_tmpdir)" || return 1
  cp -R "$data/." "$d/" || return 1
  printf '%s\n' "$d"
}

# mutant <file below the data root> <jq filter>: prints a copy of the data root with that one file rewritten.
mutant() {
  local d
  d="$(copy_data)" || return 1
  jq "$2" "$data/$1" >"$d/$1" || return 1
  printf '%s\n' "$d"
}

# q <jq filter>: applies it to the stdout of the last run.
q() { jq -rc "$1" "$io/out"; }

# expect_finding <data root> <label> <text> <message>: exit 1, nothing on stdout, a finding line for the label and
# the text somewhere on stderr.
expect_finding() {
  run_aspects "$1" "$KIT_REPO"
  t_assert_eq 1 "$RC" "$4: exit"
  t_assert_eq "" "$OUT" "$4: stdout"
  t_assert_contains "$ERR" "$p$2: " "$4: named"
  t_assert_contains "$ERR" "$3" "$4: cause"
}

# expect_input_error <data root> <text> <message> [args...]: exit 2, nothing on stdout, no PASS.
expect_input_error() {
  local seam="$1" text="$2" what="$3"
  shift 3
  run_aspects "$seam" "$KIT_REPO" "$@"
  t_assert_eq 2 "$RC" "$what: exit"
  t_assert_eq "" "$OUT" "$what: stdout"
  t_assert_contains "$ERR" "$p" "$what: prefix"
  t_assert_contains "$ERR" "$text" "$what: cause"
  t_assert_not_contains "$OUT$ERR" PASS "$what: no PASS"
}

# ---- Clean data without the marker: the core aspects only
run_aspects "$data" "$KIT_REPO"
t_assert_eq 0 "$RC" "clean exit"
t_assert_eq "" "$ERR" "clean stderr"
t_assert_eq 1 "$(q .schema)" "clean schema"
t_assert_eq "$ids" "$(q '[.aspects[].id] | join(" ")')" "core ids in file order"
t_assert_eq '["core"]' "$(q '[.aspects[].source] | unique')" "every source is core"
t_assert_eq '[11,12,13,14,15,16,17,18,19,20,21,22]' "$(q '[.aspects[].page_size_limit]')" "limits passed through"
t_assert_eq "Template of data" "$(q '.aspects[] | select(.id == "data") | .page_template')" "template passed through"
t_assert_eq '[true,null]' "$(q '.aspects[] | select(.id == "data") | .checks[0] | [has("enforcer"), .enforcer]')" \
  "null enforcer kept"
t_assert_not_contains "$OUT" devices "no pack aspect without the marker"
t_assert_not_contains "$OUT" on-device "no pack point without the marker"
merged="$io/merged.json"
cp "$io/out" "$merged"

# ---- Findings in one core aspect
sel='(.aspects[] | select(.id == "data"))'
for key in decision_points page_template checks page_size_limit; do
  d="$(mutant aspects/core.json "del($sel | .$key)")"
  expect_finding "$d" data "$key" "no $key"
done
d="$(mutant aspects/core.json "$sel.decision_points = []")"
expect_finding "$d" data decision_points "empty decision_points"
for value in 0 '"7"' true; do
  d="$(mutant aspects/core.json "$sel.page_size_limit = $value")"
  expect_finding "$d" data page_size_limit "page_size_limit $value"
done
d="$(mutant aspects/core.json "$sel.level = \"sometimes\"")"
expect_finding "$d" data level "unknown aspect level"
d="$(mutant aspects/core.json "$sel.decision_points[0].level = \"sometimes\"")"
expect_finding "$d" data level "unknown point level"
d="$(mutant aspects/core.json "del($sel.checks[0].enforcer)")"
expect_finding "$d" data enforcer "check without enforcer"
d="$(mutant aspects/core.json "$sel.decision_points[0].levle = \"ask\"")"
expect_finding "$d" data levle "misspelled key"
d="$(mutant aspects/core.json '.aspects += [.aspects[] | select(.id == "data")]')"
expect_finding "$d" data "${p}data: duplicate aspect id" "duplicate aspect id"
d="$(mutant aspects/core.json "$sel.decision_points += [{\"id\": \"store\", \"title\": \"Again\"}]")"
expect_finding "$d" data store "duplicate point id"
d="$(mutant aspects/core.json '.aspects[2].id = "Data"')"
expect_finding "$d" data "${p}core[2]: " "invalid id"
d="$(mutant aspects/core.json '.aspects[2].id = ["x"]')"
expect_finding "$d" data "${p}core[2]: " "id that is a list"
# With the pack detected, its addition meets the broken aspect.
: >"$marker"
d="$(mutant aspects/core.json "del($sel | .decision_points)")"
expect_finding "$d" data decision_points "no decision_points under an addition"
rm "$marker"

# ---- The core set
d="$(mutant aspects/core.json 'del(.aspects[] | select(.id == "documentation"))')"
expect_finding "$d" documentation "${p}documentation: core aspect missing" "core aspect removed"
d="$(mutant aspects/core.json '.aspects += [.aspects[] | select(.id == "data") | .id = "extra"]')"
expect_finding "$d" extra "${p}extra: not a core aspect" "extra core aspect"
d="$(mutant aspects/core.json \
  "$sel.level = \"sometimes\" | (.aspects[] | select(.id == \"documentation\")).page_size_limit = 0")"
expect_finding "$d" data "${p}documentation: " "two broken aspects"

# ---- Input errors
d="$(copy_data)"
rm "$d/aspects/core.json"
expect_input_error "$d" core.json "core file absent"
for content in '{' '[]'; do
  d="$(copy_data)"
  printf '%s\n' "$content" >"$d/aspects/core.json"
  expect_input_error "$d" core.json "core content $content"
done
for value in 2 true; do
  d="$(mutant aspects/core.json ".schema = $value")"
  expect_input_error "$d" schema "schema $value"
done
d="$(copy_data)"
rm "$d/aspects/core.json"
ln -s "$data/aspects/core.json" "$d/aspects/core.json"
expect_input_error "$d" core.json "core file is a symbolic link"

# pad <file> <size>: appends blanks until the file has that many bytes, so that only its size changes.
pad() {
  python3 -I -c 'import os, sys
with open(sys.argv[1], "ab") as fh:
    fh.write(b" " * (int(sys.argv[2]) - os.path.getsize(sys.argv[1])))' "$1" "$2"
}
d="$(copy_data)"
pad "$d/aspects/core.json" 1048576
run_aspects "$d" "$KIT_REPO"
t_assert_eq 0 "$RC" "core file at the size limit"
pad "$d/aspects/core.json" 1048577
expect_input_error "$d" core.json "core file above the size limit"
expect_input_error "$data" "takes no arguments" "extra argument" extra

# ---- The detected pack
: >"$marker"
run_aspects "$data" "$KIT_REPO"
t_assert_eq 0 "$RC" "pack run exit"
t_assert_eq "" "$ERR" "pack run stderr"
t_assert_eq "$ids devices" "$(q '[.aspects[].id] | join(" ")')" "pack aspect comes last"
t_assert_eq fixture-pack "$(q '.aspects[-1].source')" "pack aspect source"
t_assert_eq core "$(q '.aspects[] | select(.id == "data") | .source')" "an addition keeps the source"
t_assert_eq '["store","naming","on-device"]' "$(q '[.aspects[] | select(.id == "data") | .decision_points[].id]')" \
  "points of data"
t_assert_eq '{"any":"object"}' "$(q '.aspects[] | select(.id == "data") | .checks[1].tool')" "tool passed through"
full="$OUT"
mkdir -p "$KIT_REPO/sub/deep"
run_aspects "$data" "$KIT_REPO/sub/deep"
t_assert_eq 0 "$RC" "subdirectory exit"
t_assert_eq "$full" "$OUT" "a subdirectory gives the same document"

d="$(mutant "$pack/aspects.json" '.aspects[0].id = "data"')"
expect_finding "$d" data "${p}data: duplicate aspect id" "pack id equal to a core id"
d="$(mutant "$pack/aspects.json" '.additions[0].aspect = "nosuch"')"
expect_finding "$d" nosuch nosuch "addition to an unknown aspect"
d="$(copy_data)"
cp -R "$d/$pack" "$d/packs/other-pack"
jq '.name = "other-pack"' "$data/$pack/pack.json" >"$d/packs/other-pack/pack.json"
jq 'del(.additions)' "$data/$pack/aspects.json" >"$d/packs/other-pack/aspects.json"
expect_finding "$d" devices "${p}devices: duplicate aspect id" "one aspect id in two packs"
d="$(copy_data)"
rm "$d/$pack/aspects.json"
run_aspects "$d" "$KIT_REPO"
t_assert_eq 0 "$RC" "detected pack without aspects.json"
t_assert_eq "$ids" "$(q '[.aspects[].id] | join(" ")')" "it adds no aspect"

# ---- Only detected packs are read
broken="$(copy_data)"
printf '{\n' >"$broken/$pack/aspects.json"
expect_input_error "$broken" aspects.json "broken file of a detected pack"
rm "$marker"
run_aspects "$broken" "$KIT_REPO"
t_assert_eq 0 "$RC" "broken file of a pack that is not detected"
t_assert_eq "$ids" "$(q '[.aspects[].id] | join(" ")')" "core ids only"
d="$(copy_data)"
rm "$d/$pack/pack.json"
expect_input_error "$d" aspects.json "aspects.json without pack.json"

# ---- The level of a decision point
export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-aspects.sh"

# run_level <aspect> <point> <owner point level> <owner aspect level>: sets RC, OUT and ERR.
run_level() {
  RC=0
  OUT="$(direction_aspects_level "$@" <"$merged" 2>"$io/err")" || RC=$?
  ERR="$(cat "$io/err")"
}

# expect_level <level> <the four arguments>
expect_level() {
  local want="$1"
  shift
  run_level "$@"
  t_assert_eq "0 $want" "$RC $OUT" "level of $1 $2, owner point [$3], owner aspect [$4]"
}

# refuse_level <the four arguments>: status 2 and nothing on stdout.
refuse_level() {
  run_level "$@"
  t_assert_eq 2 "$RC" "refused $*: status"
  t_assert_eq "" "$OUT" "refused $*: stdout"
  t_assert_contains "$ERR" "$p" "refused $*: message"
}

expect_level ask documentation layout ask ""
expect_level decide-and-report documentation layout decide-and-report ask
expect_level ask documentation layout "" ask
expect_level decide-and-report documentation layout "" ""
expect_level ask data store "" ""
expect_level decide-and-report data naming "" ""
expect_level ask data naming "" ask
refuse_level nosuch layout "" ""
refuse_level documentation nosuch "" ""
refuse_level documentation layout sometimes ""
refuse_level documentation layout "" sometimes
unset HARNESS_DIRECTION_SELF_ROOT

# ---- Without the seam the data root is the plugin root
plugin="$(t_tmpdir)"
cp -R "$root/plugins/harness/bin" "$root/plugins/harness/lib" "$plugin/"
run_entry "$plugin/bin/harness-direction" "$KIT_REPO"
t_assert_eq 2 "$RC" "plugin root without a core file: exit"
t_assert_eq "" "$OUT" "plugin root without a core file: stdout"
t_assert_contains "$ERR" "${p}cannot read aspects/core.json" "plugin root without a core file: cause"
mkdir "$plugin/aspects"
cp "$data/aspects/core.json" "$plugin/aspects/core.json"
run_entry "$plugin/bin/harness-direction" "$KIT_REPO"
t_assert_eq 0 "$RC" "plugin root with a core file: exit"
t_assert_eq "$ids" "$(q '[.aspects[].id] | join(" ")')" "plugin root with a core file: ids"

# ---- A run calls no stub and writes nothing
snapshot() { find "$KIT_REPO" "$1" -type f -exec cksum {} + | sort; }
: >"$marker"
d="$(copy_data)"
before="$(snapshot "$d")"
run_aspects "$d" "$KIT_REPO"
t_assert_eq 0 "$RC" "snapshot run exit"
t_assert_eq "$before" "$(snapshot "$d")" "the run writes nothing"
t_assert_eq "" "$(cat "$KIT_CALLS")" "no stub call"

t_summary
