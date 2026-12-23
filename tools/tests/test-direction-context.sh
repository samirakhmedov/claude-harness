#!/usr/bin/env bash
# Acceptance test of harness-direction context (lib/direction-context.sh): the approved pages that govern the paths
# and ** for all of them, no superseded entry and no draft or not-applicable page, the overlap rule of
# harness-project, the answered line of an open point with proof from a task or a project archive, refused arguments
# and input, and no side effect. Every archive is written by harness-inbox. Runs offline and writes only in scratch.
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

export HARNESS_FAKE_NOW=1700000000
I="$root/plugins/harness/bin/harness-inbox"
fx="$here/fixtures/direction/context"
# Captured output and expected files stay outside the directories of the side-effect snapshot.
io="$(t_tmpdir)"
io="$(cd "$io" && pwd -P)"
work="$(t_tmpdir)"
work="$(cd "$work" && pwd -P)"

tree="$work/tree"
mkdir -p "$tree/docs/direction"
cp "$fx"/pages/*.md "$tree/docs/direction/"
proj="$work/proj"
mkdir "$proj"
: >"$io/empty"

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

# The entry under test; one case points it at a scratch copy of the plugin.
entry="$root/plugins/harness/bin/harness-direction"
context() { capture "$BASH" "$entry" context "$@"; }

# same <case> <expected file> <context arguments...>: exit 0, empty stderr and stdout equal byte for byte.
same() {
  local what="$1" want="$2" differs=0
  shift 2
  context "$@"
  t_assert_eq 0 "$RC" "$what: exit"
  t_assert_eq "" "$ERR" "$what: stderr"
  cmp "$want" "$io/out" >/dev/null 2>&1 || differs=$?
  t_assert_eq 0 "$differs" "$what: stdout differs from the expected file [$OUT]"
}

# refused <case> <stderr substring> <context arguments...>: exit 2 and empty stdout.
refused() {
  local what="$1" needle="$2"
  shift 2
  context "$@"
  t_assert_eq 2 "$RC" "$what: exit"
  t_assert_eq "" "$OUT" "$what: stdout"
  t_assert_contains "$ERR" "$needle" "$what: stderr"
}

# usage <case> <stderr substring> <context arguments...>: a refusal of the module, on one line with its prefix.
usage() {
  local prefixed=no
  refused "$@"
  t_assert_eq 1 "$(grep -c '' "$io/err")" "$1: stderr lines"
  case "$ERR" in 'harness-direction: context: '*) prefixed=yes ;; esac
  t_assert_eq yes "$prefixed" "$1: stderr prefix"
}

# joined <file>...: the files with one empty line between two of them.
joined() {
  local file first=1
  for file in "$@"; do
    [ "$first" -eq 1 ] || echo
    cat "$file"
    first=0
  done
}

# new_tree <name> <page file>...: sets T to a new scratch tree with those pages in the default directory.
new_tree() {
  T="$work/$1"
  shift
  mkdir -p "$T/docs/direction"
  cp "$@" "$T/docs/direction/"
}

# One page each.
same "app path" "$fx/expected/app.md" --tree "$tree" --project-dir "$proj" app/main.kt
for absent in SENTINEL-SUPERSEDED SENTINEL-DRAFT SENTINEL-SKIPPED SENTINEL-UNBOUND SENTINEL-DOCS SENTINEL-SOURCE; do
  t_assert_not_contains "$OUT" "$absent" "app path"
done
same "docs path" "$fx/pages/docs.md" --tree "$tree" --project-dir "$proj" docs/guide.md
same "source path" "$fx/expected/source.md" --tree "$tree" --project-dir "$proj" src/ab/x

# CRLF page: the output has LF line ends.
new_tree crlf "$fx/pages/app.md"
awk '{printf "%s\r\n", $0}' "$fx/pages/app.md" >"$T/docs/direction/app.md"
same "CRLF page" "$fx/expected/app.md" --tree "$T" --project-dir "$proj" app/main.kt

# Several paths: each page once, in file order.
joined "$fx/expected/app.md" "$fx/expected/source.md" >"$io/two.md"
same "several paths" "$io/two.md" --tree "$tree" --project-dir "$proj" src/ab/x app/main.kt app/other.kt
same "a path that nothing governs" "$io/empty" --tree "$tree" --project-dir "$proj" README.md

# Select all.
joined "$fx/expected/app.md" "$fx/pages/docs.md" "$fx/expected/source.md" "$fx/pages/unbound.md" >"$io/all.md"
for all in '**' './**'; do
  same "select all [$all]" "$io/all.md" --tree "$tree" --project-dir "$proj" "$all"
  for absent in SENTINEL-DRAFT SENTINEL-SKIPPED SENTINEL-SUPERSEDED SENTINEL-OLD-LAYOUT; do
    t_assert_not_contains "$OUT" "$absent" "select all [$all]"
  done
done

# Rule pairs.
same "literal directory" "$fx/pages/docs.md" --tree "$tree" --project-dir "$proj" site/index.html
same "glob prefix, shorter path" "$fx/expected/source.md" --tree "$tree" --project-dir "$proj" src
same "glob prefix, longer path" "$fx/expected/source.md" --tree "$tree" --project-dir "$proj" src/ab/x
same "directory spelling" "$fx/expected/app.md" --tree "$tree" --project-dir "$proj" ./app/
same "apart, literal" "$io/empty" --tree "$tree" --project-dir "$proj" sitemap.xml
same "apart, glob" "$io/empty" --tree "$tree" --project-dir "$proj" src/b/x

# Shared rule: the module takes the overlap rule from harness-project of its own plugin.
plug="$work/plugin"
mkdir -p "$plug/bin" "$plug/lib"
cp -p "$root/plugins/harness/bin/harness-direction" "$root/plugins/harness/bin/harness-project" "$plug/bin/"
cp -p "$root"/plugins/harness/lib/*.sh "$plug/lib/"
real="$root/plugins/harness/bin/harness-project"
entry="$plug/bin/harness-direction"
same "unchanged copy" "$fx/expected/app.md" --tree "$tree" --project-dir "$proj" app/main.kt

awk 'index($0, "# mut:overlap") { print "    return False"; next } { print }' "$real" >"$plug/bin/harness-project"
same "changed rule" "$io/empty" --tree "$tree" --project-dir "$proj" app/main.kt

awk '{ sub(/^def areas_overlap\(/, "def areas_overlap_gone("); print }' "$real" >"$plug/bin/harness-project"
refused "rule function renamed" "harness-direction: context: " --tree "$tree" --project-dir "$proj" app/main.kt

rm "$plug/bin/harness-project"
refused "harness-project removed" "harness-direction: context: " --tree "$tree" --project-dir "$proj" app/main.kt
entry="$root/plugins/harness/bin/harness-direction"

# Proof of an owner answer.
label='Use a café index'

# answered <dir> <card|project> <answer>: files a question about app#data-store and applies the answer.
answered() {
  local dir="$1" qid
  mkdir -p "$dir"
  qid="$("$I" ask --task-dir "$dir" --id-prefix "$2" --text 'app#data-store: which store?' --option "$label|||")"
  printf '## %s\n%s\n' "$qid" "$3" >"$dir/inbox/answers.md"
  "$I" apply --task-dir "$dir" --locks-dir "$work/locks" --board-dir "$HARNESS_BOARD_DIR" >/dev/null
}

# marked <question id> <file>: expected/app.md with its first open state line replaced by the answered line.
marked() {
  awk -v line="- answered: $label (question $1)" '!hit && $0 == "- state: open" { $0 = line; hit = 1 } { print }' \
    "$fx/expected/app.md" >"$2"
  t_assert_contains "$(cat "$2")" "- answered: $label (question $1)" "expected file of $1"
  t_assert_eq 1 "$(grep -c -x -- '- state: open' "$2")" "expected file of $1: queue stays open"
}

marked card-Q1 "$io/proven-card.md"
task="$KIT_REPO/.tasks/ABC-002-add-list"
answered "$task" card "$label"
same "proof of the task" "$io/proven-card.md" --tree "$tree" --task-dir "$task" app/main.kt
same "another project directory" "$fx/expected/app.md" --tree "$tree" --project-dir "$proj" app/main.kt

nolabel="$KIT_REPO/.tasks/ABC-003-no-label"
answered "$nolabel" card 'Something else.'
same "answer without a label" "$fx/expected/app.md" --tree "$tree" --task-dir "$nolabel" app/main.kt

# Proof of the project, directly and through the card file of a task.
marked project-Q1 "$io/proven-project.md"
own="$work/answered-proj"
answered "$own" project "$label"
same "project proof" "$io/proven-project.md" --tree "$tree" --project-dir "$own" app/main.kt

mkdir -p "$HARNESS_BOARD_DIR/cards"
printf -- '---\nproject: ABC-900-shop\n---\n# Add the cart\n' >"$HARNESS_BOARD_DIR/cards/ABC-001-add-cart.md"
shop="$KIT_REPO/.tasks/ABC-900-shop"
mkdir -p "$shop"
printf '{"pages_dir": "design/pages"}\n' >"$shop/flow-config.json"
answered "$shop" project "$label"
shop_tree="$work/shop-tree"
mkdir -p "$shop_tree/design/pages"
cp "$fx/pages/app.md" "$shop_tree/design/pages/"
cart="$KIT_REPO/.tasks/ABC-001-add-cart"
mkdir -p "$cart"
same "card of a project" "$io/proven-project.md" --tree "$shop_tree" --task-dir "$cart" app/main.kt
same "the project of that card" "$io/proven-project.md" --tree "$shop_tree" --project-dir "$shop" app/main.kt

# Usage refusals.
usage "both directory flags" 'exactly one of' --tree "$tree" --task-dir "$task" --project-dir "$proj" app/main.kt
usage "no directory flag" 'exactly one of' --tree "$tree" app/main.kt
usage "no tree" '--tree is required' --project-dir "$proj" app/main.kt
usage "no path" 'at least one path is required' --tree "$tree" --project-dir "$proj"
usage "repeated option" 'repeated option' --tree "$tree" --tree "$tree" --project-dir "$proj" app/main.kt
usage "unknown option" 'unknown option' --tree "$tree" --project-dir "$proj" --json app/main.kt
usage "option without a value" 'needs a directory' --project-dir "$proj" app/main.kt --tree
for bad in '' /abs/x ../x app/../x ./; do
  usage "path [$bad]" 'a path must' --tree "$tree" --project-dir "$proj" "$bad"
done
usage "a good path and an empty one" 'a path must' --tree "$tree" --project-dir "$proj" app/main.kt ''

# Input refusals.
refused "tree does not exist" 'not a directory' --tree "$work/absent" --project-dir "$proj" app/main.kt

nopages="$work/nopages-proj"
mkdir "$nopages"
printf '{"pages_dir": "nowhere"}\n' >"$nopages/flow-config.json"
refused "configured pages directory is missing" 'pages directory not found' \
  --tree "$tree" --project-dir "$nopages" app/main.kt

new_tree bad-page "$fx/pages/app.md"
printf '\n## Notes\n' >>"$T/docs/direction/app.md"
refused "approved page that does not parse" 'does not parse' --tree "$T" --project-dir "$proj" app/main.kt

lost="$KIT_REPO/.tasks/ABC-004-lost-card"
mkdir -p "$lost"
printf '## Project context\n' >"$lost/task.md"
refused "project card without its card file" 'HARNESS_BOARD_DIR' --tree "$tree" --task-dir "$lost" app/main.kt

new_tree secret-page "$fx/pages/app.md"
secret="$(kit_secret)"
printf '%s\n' "$secret" >>"$T/docs/direction/app.md"
refused "approved page with a secret" 'does not parse' --tree "$T" --project-dir "$proj" app/main.kt
t_assert_not_contains "$OUT$ERR" "$secret" "approved page with a secret: not echoed"

# A draft page is not parsed.
new_tree broken-draft "$fx/pages/app.md" "$fx/pages/draft.md"
printf '\n## Notes\n' >>"$T/docs/direction/draft.md"
same "draft that does not parse" "$fx/expected/app.md" --tree "$T" --project-dir "$proj" app/main.kt

# No side effect.
snapshot() {
  find "$work" "$KIT_REPO" | LC_ALL=C sort
  find "$work" "$KIT_REPO" -type f -exec cksum {} + | LC_ALL=C sort
}
before="$(snapshot)"
same "snapshot: plain call" "$fx/expected/app.md" --tree "$tree" --project-dir "$proj" app/main.kt
same "snapshot: proven call" "$io/proven-card.md" --tree "$tree" --task-dir "$task" app/main.kt
refused "snapshot: refused call" 'does not parse' --tree "$work/bad-page" --project-dir "$proj" app/main.kt
t_assert_eq "$before" "$(snapshot)" "the calls write nothing"

t_summary
