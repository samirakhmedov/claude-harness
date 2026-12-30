#!/usr/bin/env bash
# Test of the layer and import rules of `harness-direction check`: the native import scan of Python, Java, Kotlin,
# JavaScript and TypeScript with a planted forbidden import per language; the known and unknown enforcers of a page
# rule; the rule tool of a fixture pack, decided from a JUnit XML result that the test writes and never produced by
# running the command; languages without a reader; and the inputs that cannot be read. All work is on scratch
# repositories with a scratch data root; no model, network or pack command is called.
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
fx="$here/fixtures/direction/check-imports"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
page=docs/direction/architecture-and-stack.md

# ---- A stub of the pack command, first on PATH: it records every call and fails
stubs="$(t_tmpdir)"
stubs="$(cd "$stubs" && pwd -P)"
cat >"$stubs/fixture-layers" <<'STUB'
#!/usr/bin/env bash
printf 'call %s\n' "$*" >>"${0%/*}/calls"
exit 1
STUB
chmod +x "$stubs/fixture-layers"
: >"$stubs/calls"
export PATH="$stubs:$PATH"
t_assert_exit 1 fixture-layers probe
t_assert_eq "call probe" "$(cat "$stubs/calls")" "the pack command stub records a call"
: >"$stubs/calls"

# ---- Baseline: the fixture tree and the approved page, committed on main
base="$KIT_REPO"
cp -R "$fx/tree/." "$base/"
mkdir -p "$base/docs/direction"
cp "$fx/page.md" "$base/$page"
git -C "$base" add py java kotlin js ts docs
git -C "$base" commit -q -m baseline

# ---- Data roots: the fixture pack as given, without the tool object, and without the tool command
# data_root [jq filter]: sets d to a new data root; the filter edits the aspect data of the fixture pack.
data_root() {
  d="$(t_tmpdir)"
  d="$(cd "$d" && pwd -P)"
  mkdir -p "$d/aspects" "$d/packs/fixturepack"
  cp "$core" "$d/aspects/core.json"
  cp "$fx/pack/pack.json" "$d/packs/fixturepack/pack.json"
  jq "${1:-.}" "$fx/pack/aspects.json" >"$d/packs/fixturepack/aspects.json"
}

data_root
data="$d"
data_root 'del(.additions[0].checks[0].tool)'
data_without_tool="$d"
data_root 'del(.additions[0].checks[0].tool.command)'
data_without_command="$d"

# ---- Helpers
# new_case: sets c to a fresh copy of the baseline repository.
new_case() {
  c="$(t_tmpdir)"
  c="$(cd "$c" && pwd -P)"
  cp -Rp "$base/." "$c/"
}

# clean_case: a new case without the five files that hold a planted import.
clean_case() {
  new_case
  git -C "$c" rm -q -- py/data/repo.py java/data/Repo.java kotlin/data/Store.kt js/data/repo.js ts/data/repo.ts
}

# write <path> <content>: writes a file of the case and leaves it untracked.
write() {
  case "$1" in */*) mkdir -p "$c/${1%/*}" ;; esac
  printf '%s\n' "$2" >"$c/$1"
}

# put <path> <content>: writes a file of the case and adds it to the index.
put() {
  write "$1" "$2"
  git -C "$c" add -- "$1"
}

# tool_case: a new case where the fixture pack is detected and its project test exists. Only the JVM plants stay,
# and every JVM source is older than any result that result() writes.
tool_case() {
  new_case
  git -C "$c" rm -q -- py/data/repo.py js/data/repo.js ts/data/repo.ts
  put fixture.marker ''
  mkdir -p "$c/checks"
  cp "$fx/project-test/LayersTest.java" "$c/checks/LayersTest.java"
  git -C "$c" add -- checks/LayersTest.java
  find "$c" -type f \( -name '*.java' -o -name '*.kt' \) -exec touch -t 202601010000 {} +
}

# result_text <content> [test stem]: writes the result of a project test, newer than every source of tool_case.
result_text() {
  local file="build/results/TEST-${2:-LayersTest}.xml"
  write "$file" "$1"
  touch -t 202601020000 "$c/$file"
}

# result <fixture name> [test stem]
result() { result_text "$(cat "$fx/results/$1.xml")" "${2:-LayersTest}"; }

# edit_page <line> <text>: replaces every line of the page equal to <line> and adds the page to the index. A line
# that is not found ends the test, so that no case runs on an unchanged page.
edit_page() {
  AT="$1" NEW="$2" awk '
    $0 != ENVIRON["AT"] { print; next }
    { hit = 1; print ENVIRON["NEW"] }
    END { exit !hit }
  ' "$c/$page" >"$w/page"
  cat "$w/page" >"$c/$page"
  git -C "$c" add -- "$page"
}

rule() { edit_page "- check: none exists yet" "- check: $1"; }
value_line="$(grep '^- value: ' "$base/$page")"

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

# check_clean <label> <stdout without its last newline, empty for no output>: exit 0 and nothing on stderr.
check_clean() {
  check_line "$1" 0 "$2"
  t_assert_eq "" "$ERR" "$1: stderr"
}

A="aspect=architecture-and-stack level=ask:"
P="blocked architecture-and-stack#layers $A"
R="blocked architecture-and-stack#layer-imports $A"
may_not="layer data may not import layer ui:"
java_line="$P java/data/Repo.java:7: $may_not app.ui.View"
js_line="$P js/data/repo.js:4: $may_not ../ui/view"
kotlin_line="$P kotlin/data/Store.kt:5: $may_not app.kui.Screen"
py_line="$P py/data/repo.py:4: $may_not py.ui.view"
ts_line="$P ts/data/repo.ts:4: $may_not ../ui/view"
jvm_lines="$java_line"$'\n'"$kotlin_line"
plant_lines="$java_line"$'\n'"$js_line"$'\n'"$kotlin_line"$'\n'"$py_line"$'\n'"$ts_line"

# ---- Native scan
new_case
run_check --tree "$c"
check_line "baseline tree" 1 "$plant_lines"

clean_case
run_check --tree "$c"
check_clean "clean case" ""

clean_case
write py/data/new.py 'import py.ui.view'
run_check --tree "$c"
check_line "untracked file" 1 "$P py/data/new.py:1: $may_not py.ui.view"

clean_case
write .env-cache/data/new.py 'import py.ui.view'
run_check --tree "$c"
check_clean "secret path never read" ""

clean_case
write py/data/upper.PY 'import py.ui.view'
run_check --tree "$c"
check_line "upper-case Python extension" 1 "$P py/data/upper.PY:1: $may_not py.ui.view"

clean_case
write java/ui/Upper.JAVA $'package app.ui;\nclass Upper {}'
write java/data/Uses.java $'package app.data;\nimport app.ui.Upper;'
run_check --tree "$c"
check_line "upper-case Java extension" 1 "$P java/data/Uses.java:2: $may_not app.ui.Upper"

clean_case
put py/data/relative.py 'from ..ui import view'
run_check --tree "$c"
check_line "relative Python import" 1 "$P py/data/relative.py:1: $may_not ..ui.view"

clean_case
put js/data/export.js "export * from '../ui/view';"
run_check --tree "$c"
check_line "export from" 1 "$P js/data/export.js:1: $may_not ../ui/view"

clean_case
put js/data/require.js "const view = require('../ui/view');"
run_check --tree "$c"
check_line "require" 1 "$P js/data/require.js:1: $may_not ../ui/view"

clean_case
put js/data/dynamic.js "const view = import('../ui/view');"
run_check --tree "$c"
check_line "dynamic import" 1 "$P js/data/dynamic.js:1: $may_not ../ui/view"

clean_case
put java/data/Star.java $'package app.data;\nimport app.ui.*;'
run_check --tree "$c"
check_line "Java package import" 1 "$P java/data/Star.java:2: $may_not app.ui.*"

clean_case
put package.json '{"private": true, "workspaces": ["js/ui"]}'
put js/ui/package.json '{"name": "ui-kit"}'
put js/data/bare.js "import view from 'ui-kit/view';"
run_check --tree "$c"
check_line "workspace module" 1 "$P js/data/bare.js:1: $may_not ui-kit/view"

new_case
edit_page "approval: approved" "approval: draft"
git -C "$c" commit -q -m draft
run_check --tree "$c"
check_clean "draft page" ""

# ---- Enforcers
clean_case
rule "something-else"
run_check --tree "$c"
check_line "unknown enforcer" 1 "$R $page:21: unknown enforcer: something-else"

for name in "rubric item" "existing gate" "none exists yet" "native scan"; do
  clean_case
  rule "$name"
  run_check --tree "$c"
  want=""
  case "$name" in
    "rubric item" | "existing gate") want="enforced elsewhere: architecture-and-stack#layer-imports ($name)" ;;
  esac
  check_clean "enforcer $name" "$want"
done

tool_rule_line="$R $page:21: unknown enforcer: fixture layers test"

clean_case
rule "fixture layers test"
run_check --tree "$c"
check_line "tool enforcer without its pack" 1 "$tool_rule_line"

clean_case
rule "fixture layers test"
put fixture.marker ''
HARNESS_DIRECTION_DATA_ROOT="$data_without_tool" run_check --tree "$c"
check_line "tool enforcer without tool data" 1 "$tool_rule_line"
HARNESS_DIRECTION_DATA_ROOT="$data" run_check --tree "$c"
check_clean "control: tool enforcer with its tool data" ""

clean_case
edit_page "$value_line" "- value: []"
run_check --tree "$c"
check_clean "no layers, no enforcer named" "unenforced: architecture-and-stack#layer-imports"

clean_case
edit_page "$value_line" "- value: []"
rule "native scan"
run_check --tree "$c"
check_line "native scan with no layers" 1 "$P native scan: no layers declared"

tool_case
result passed
HARNESS_DIRECTION_DATA_ROOT="$data_without_command" run_check --tree "$c"
check_line "tool data without a command" 1 "$P fixture layers test: unusable tool data"$'\n'"$jvm_lines"

# ---- Rule tool
T="$P fixture layers test:"
run="run: fixture-layers test --all"
xml=build/results/TEST-LayersTest.xml

# tool_check <label> <exit code> <stdout>: a run of the case with the fixture pack.
tool_check() {
  HARNESS_DIRECTION_DATA_ROOT="$data" run_check --tree "$c"
  check_line "$@"
}

tool_case
result passed
tool_check "passed result" 0 ""
t_assert_eq "" "$ERR" "passed result: stderr"

tool_case
result failed
tool_check "failed result" 1 "$T failed test in $xml: checks.LayersTest.layersAreRespected"

tool_case
tool_check "no result" 1 "$T no result for checks/LayersTest.java; $run"

tool_case
result passed
touch -t 202601030000 "$c/java/domain/Model.java"
tool_check "stale result" 1 "$T result $xml is older than java/domain/Model.java; $run"

tool_case
result skipped
tool_check "skipped result" 1 "$T no executed test"

tool_case
result malformed
tool_check "malformed result" 1 "$T unreadable result"

tool_case
result doctype
tool_check "result with a document type" 1 "$T unreadable result"

tool_case
git -C "$c" rm -q --cached -- checks/LayersTest.java
rm "$c/checks/LayersTest.java"
result passed
tool_check "no project test" 1 "$jvm_lines"

tool_case
result passed
put js/data/repo.js "$(cat "$fx/tree/js/data/repo.js")"
tool_check "language outside the tool" 1 "$js_line"

tool_case
result passed
write java/domain/Upper.JAVA $'package app.domain;\nclass Upper {}'
touch -t 202601030000 "$c/java/domain/Upper.JAVA"
tool_check "stale result, upper-case source" 1 "$T result $xml is older than java/domain/Upper.JAVA; $run"

tool_case
result_text '<testsuite name="checks.LayersTest" tests="1" failures="1" errors="0">
  <testcase name="layersAreRespected" classname="checks.LayersTest"/>
</testsuite>'
tool_check "failure counter of a suite" 1 "$T failed test in $xml: checks.LayersTest"

tool_case
result_text '<testsuites name="all" failures="1">
  <testsuite name="checks.LayersTest" tests="1" failures="0">
    <testcase name="layersAreRespected" classname="checks.LayersTest"/>
  </testsuite>
</testsuites>'
tool_check "failure counter of the root" 1 "$T failed test in $xml: all"

# Two project tests: the result of one does not stand for the other.
tool_case
write checks/OtherTest.java $'package checks;\n\nimport fixture.arch.Layers;\n\nclass OtherTest {}'
touch -t 202601010000 "$c/checks/OtherTest.java"
result passed
tool_check "one of two project tests has a result" 1 "$T no result for checks/OtherTest.java; $run"
result passed OtherTest
tool_check "control: both project tests have a result" 0 ""
t_assert_eq "" "$ERR" "control: both project tests have a result: stderr"

# ---- A language with no import reader
clean_case
put swift/data/Store.swift 'import Foundation'
run_check --tree "$c"
check_clean "no import reader" "not scanned: Swift (no import reader): architecture-and-stack#layers"
t_assert_not_contains "$OUT" "PASS" "no import reader: no PASS on stdout"
t_assert_not_contains "$ERR" "PASS" "no import reader: no PASS on stderr"

# ---- Inputs that cannot be read
cannot="harness-direction: check: cannot read imports:"
unresolved="workspace imports not resolved"

new_case
put py/data/broken.py 'def (:'
run_check --tree "$c"
check_line "source that does not parse" 2 "$plant_lines"
t_assert_eq "$cannot py/data/broken.py" "$ERR" "source that does not parse: stderr"

clean_case
mkdir -p "$c/js/data"
python3 -I -c 'import sys; sys.stdout.write("//" + "a" * 1048576 + "\n")' >"$c/js/data/big.js"
run_check --tree "$c"
check_line "source over the read bound" 2 ""
t_assert_eq "$cannot js/data/big.js" "$ERR" "source over the read bound: stderr"

clean_case
put package.json '{"private": true, "workspaces": ["js/ui"]}'
put js/ui/package.json '{"name": "ui-kit"'
put js/data/bare.js "import view from 'ui-kit/view';"
run_check --tree "$c"
check_line "unreadable workspace manifest" 2 ""
t_assert_contains "$ERR" "harness-direction: check: unreadable manifest, $unresolved: js/ui/package.json" \
  "unreadable workspace manifest: stderr"

clean_case
git -C "$c" rm -q -r -- js ts
put package.json '{"name":'
run_check --tree "$c"
check_line "unreadable manifest, no script file" 0 ""
t_assert_not_contains "$ERR" "$unresolved" "unreadable manifest, no script file: stderr"

# ---- No pack command, model or network call
t_assert_eq "" "$(cat "$stubs/calls")" "the pack command was never called"
t_assert_eq "" "$(cat "$KIT_CALLS")" "KIT_CALLS is empty"

t_summary
