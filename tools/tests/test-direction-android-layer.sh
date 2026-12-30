#!/usr/bin/env bash
# Test of the layer rule of an Android project with the shipped android pack data: the native import scan where the
# tree has no ArchUnit test, and the recorded JUnit XML results that decide where it has one. The results are copied
# into the tree and never produced by running Gradle. All work is on scratch copies of the fixtures; the suite never
# writes under its fixtures, never runs a JVM or Gradle and makes no model or network call.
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

unset HARNESS_MAIN_BRANCH HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
kit_repo
entry="$root/plugins/harness/bin/harness-direction"
core="$root/plugins/harness/aspects/core.json"
pack_dir="$root/plugins/harness/packs/android"
fx="$here/fixtures/direction/android-layer"
results="$here/fixtures/direction/check-imports/results"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
page=docs/direction/architecture-and-stack.md
src=app/src/main/java/com/example

# ---- Stubs of Gradle, one on PATH and one as the wrapper of the project: they record every call and fail
stubs="$(t_tmpdir)"
stubs="$(cd "$stubs" && pwd -P)"
cat >"$stubs/gradle" <<'STUB'
#!/usr/bin/env bash
printf 'call %s\n' "$*" >>"${0%/*}/calls"
exit 1
STUB
chmod +x "$stubs/gradle"
: >"$stubs/calls"
export PATH="$stubs:$PATH"

# ---- Baseline: the Android project fixture, the source tree and the approved page, committed on main
base="$KIT_REPO"
cp -R "$here/fixtures/doctor/projects/android/." "$base/"
cp -R "$fx/tree/." "$base/"
mkdir -p "$base/docs/direction"
cp "$fx/page.md" "$base/$page"
printf 'build/\n' >"$base/.gitignore"
# shellcheck disable=SC2016 # the stub expands its own arguments when it runs
printf '#!/bin/sh\nprintf '\''call %%s\\n'\'' "$*" >>'\''%s'\''\nexit 1\n' "$stubs/calls" >"$base/gradlew"
t_assert_exit 1 gradle probe
t_assert_eq "call probe" "$(cat "$stubs/calls")" "the gradle stub records a call"
: >"$stubs/calls"
git -C "$base" add gradlew build.gradle.kts settings.gradle.kts .gitignore app docs
git -C "$base" commit -q -m baseline

# ---- Helpers
# new_case: sets c to a fresh copy of the baseline repository.
new_case() {
  c="$(t_tmpdir)"
  c="$(cd "$c" && pwd -P)"
  cp -Rp "$base/." "$c/"
}

# drop_plants: removes the two files of the case that hold a planted import.
drop_plants() { git -C "$c" rm -q -- "$src/data/Repo.kt" "$src/data/Store.java"; }

# clean_case: a new case without the two files that hold a planted import.
clean_case() {
  new_case
  drop_plants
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

# oversized <path>: an untracked file of the case that is one byte over the read bound.
oversized() {
  mkdir -p "$c/${1%/*}"
  python3 -I -c 'import sys; sys.stdout.write("a" * 1048577)' >"$c/$1"
}

# touch_sources: makes every Java and Kotlin source of the case, build scripts included, older than any result that
# result() writes.
touch_sources() {
  find "$c" -type f \( -name '*.java' -o -name '*.kt' -o -name '*.kts' \) -exec touch -t 202601010000 {} +
}

# tool_case: a new case whose ArchUnit test exists; every source is older than any result that result() writes.
tool_case() {
  new_case
  put app/src/test/java/checks/LayersTest.java "$(cat "$fx/project-test/LayersTest.java")"
  touch_sources
}

# result <passed|failed> [path]: copies a recorded result into the case, newer than every source of tool_case.
result() {
  local file="${2:-app/build/test-results/testDebugUnitTest/TEST-checks.LayersTest.xml}"
  mkdir -p "$c/${file%/*}"
  cp "$results/$1.xml" "$c/$file"
  touch -t 202601020000 "$c/$file"
}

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
may_not="layer data may not import layer ui:"
plant_lines="$P $src/data/Repo.kt:4: $may_not com.example.ui.Screen"$'\n'"$P $src/data/Store.java:3: $may_not com.example.ui.Screen"
T="$P ArchUnit, else native scan:"
run="run: ./gradlew test --rerun-tasks --continue"
xml=app/build/test-results/testDebugUnitTest/TEST-checks.LayersTest.xml
no_result="$T no result for app/src/test/java/checks/LayersTest.java; $run"
failed_line="$T failed test in $xml: checks.LayersTest.layersAreRespected"
no_layers="$T no layers declared"

# ---- The merged aspect data names the enforcer and its tool
new_case
RC=0
(cd "$c" && "$BASH" "$entry" aspects) </dev/null >"$w/out" 2>"$w/err" || RC=$?
t_assert_eq 0 "$RC" "aspects: exit (stderr: $(cat "$w/err"))"
got="$(jq -c '[.aspects[].checks[]?
  | select(.check == "Android module and package imports follow the declared layers")
  | {enforcer, keys: ((.tool // {}) | keys), command: .tool.command}]' "$w/out")"
want='[{"enforcer":"ArchUnit, else native scan","keys":["command","files","languages","pattern","result"],'
want="$want"'"command":"./gradlew test --rerun-tasks --continue"}]'
t_assert_eq "$want" "$got" "aspects: the Android layer check"

# ---- No ArchUnit test: the native scan decides
new_case
run_check --tree "$c"
check_line "no ArchUnit test, planted" 1 "$plant_lines"

clean_case
run_check --tree "$c"
check_clean "no ArchUnit test, clean" ""

new_case
put app/src/test/java/checks/PlainTest.java "$(
  cat <<'JAVA'
package checks;

import org.junit.Test;

public class PlainTest {
    @Test
    public void addsUp() {
    }
}
JAVA
)"
run_check --tree "$c"
check_line "ordinary unit test" 1 "$plant_lines"

new_case
put app/src/test/java/checks/Helpers.java "$(
  cat <<'JAVA'
package checks;

import com.tngtech.archunit.core.domain.JavaClasses;

class Helpers {
    JavaClasses classes;
}
JAVA
)"
run_check --tree "$c"
check_line "library import only" 1 "$plant_lines"

# The helper imports the test annotation and uses none.
new_case
put app/src/test/java/checks/Classes.kt "$(
  cat <<'KOTLIN'
package checks

import com.tngtech.archunit.core.importer.ClassFileImporter
import org.junit.jupiter.api.Test

object Classes {
    val all = ClassFileImporter().importPackages("com.example")
}
KOTLIN
)"
run_check --tree "$c"
check_line "helper without a test" 1 "$plant_lines"

# A large resource is no possible project test, so it is never read.
clean_case
oversized app/src/test/resources/big.json
run_check --tree "$c"
check_clean "large JSON resource" ""

clean_case
oversized app/src/test/resources/sample.jar
run_check --tree "$c"
check_clean "large jar resource" ""

# ---- ArchUnit test: the recorded results decide
tool_case
result passed
run_check --tree "$c"
check_clean "passed result decides" ""

tool_case
result failed
run_check --tree "$c"
check_line "failed result, planted" 1 "$failed_line"

tool_case
drop_plants
result failed
run_check --tree "$c"
check_line "failed result, clean" 1 "$failed_line"

tool_case
drop_plants
run_check --tree "$c"
check_line "missing result, clean" 1 "$no_result"

tool_case
run_check --tree "$c"
check_line "missing result, planted" 1 "$no_result"

tool_case
result passed app/build/test-results/testDebugUnitTest/TEST-checks.OtherLayersTest.xml
run_check --tree "$c"
check_line "result of another class" 1 "$no_result"

tool_case
result passed
touch -t 202601030000 "$c/$src/domain/Model.kt"
run_check --tree "$c"
check_line "stale result" 1 "$T result $xml is older than $src/domain/Model.kt; $run"

tool_case
result passed lib/build/test-results/test/TEST-checks.LayersTest.xml
run_check --tree "$c"
check_clean "plain JVM module result" ""

# The qualified annotation stands after the importer call.
new_case
put app/src/test/kotlin/checks/LayersTest.kt "$(
  cat <<'KOTLIN'
package checks

import com.tngtech.archunit.core.importer.ClassFileImporter

class LayersTest {
    private val classes = ClassFileImporter().importPackages("com.example")

    @org.junit.jupiter.api.Test
    fun layersAreRespected() {
    }
}
KOTLIN
)"
touch_sources
result passed
run_check --tree "$c"
check_clean "Kotlin project test" ""

# ---- Without the tool data the enforcer is unknown and the native scan decides
data="$(t_tmpdir)"
data="$(cd "$data" && pwd -P)"
mkdir -p "$data/aspects" "$data/packs/android"
cp "$core" "$data/aspects/core.json"
cp "$pack_dir/pack.json" "$data/packs/android/pack.json"
jq 'del(.additions[0].checks[0].tool)' "$pack_dir/aspects.json" >"$data/packs/android/aspects.json"
unknown="blocked architecture-and-stack#android-layer-imports $A $page:21: unknown enforcer: ArchUnit, else native scan"

tool_case
result passed
HARNESS_DIRECTION_DATA_ROOT="$data" run_check --tree "$c"
check_line "control without tool data" 1 "$unknown"$'\n'"$plant_lines"

# ---- No layers to check the rule against
new_case
edit_page "$(grep '^- value: ' "$base/$page")" "- value: []"
run_check --tree "$c"
check_line "no layers declared" 1 "$no_layers"

# ---- A rule without a check that nothing runs is listed
unenforced="unenforced: architecture-and-stack#android-layer-imports"

tool_case
edit_page '- check: ArchUnit, else native scan' '- check: none exists yet'
awk '/^- (field|value): / { hit = 1; next } { print } END { exit !hit }' "$c/$page" >"$w/page"
cat "$w/page" >"$c/$page"
git -C "$c" add -- "$page"
result failed
run_check --tree "$c"
check_clean "lost line without value" "$unenforced"

new_case
edit_page '- check: ArchUnit, else native scan' '- check: none exists yet'
edit_page "$(grep '^- value: ' "$base/$page")" "- value: []"
run_check --tree "$c"
check_clean "lost line empty value" "$unenforced"

# ---- No Gradle, model or network call
t_assert_eq "" "$(cat "$stubs/calls")" "Gradle was never called"
t_assert_eq "" "$(cat "$KIT_CALLS")" "KIT_CALLS is empty"

t_summary
