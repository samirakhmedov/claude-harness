#!/usr/bin/env bash
# Acceptance test of harness-direction cite-check (lib/direction-context.sh): a governing page that no live entry
# cites, missing and superseded citations, what counts as a citation, the paths of a plan part, open ask points with
# the two ways to settle them, refused arguments and input, sorted output and no side effect. Every archive is
# written by harness-inbox. Runs offline and writes only in scratch.
# shellcheck disable=SC2016 # bullets and card texts are literal Markdown: their $ and backticks must not expand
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
fx="$here/fixtures/direction/cite-check"
# Captured output and expected files stay outside the directories of the side-effect snapshot.
io="$(t_tmpdir)"
io="$(cd "$io" && pwd -P)"
work="$(t_tmpdir)"
work="$(cd "$work" && pwd -P)"

tree="$work/tree"
mkdir -p "$tree/docs/direction" "$work/parts" "$work/cards"
cp "$fx"/pages/*.md "$tree/docs/direction/"
cp "$fx"/parts/*.md "$work/parts/"
cp "$fx"/cards/*.json "$work/cards/"
proj="$work/proj"
mkdir "$proj"

# capture <command> [args...]: sets RC, OUT and ERR; the appended dot keeps trailing newlines.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out" && echo .)"
  OUT="${OUT%.}"
  ERR="$(cat "$io/err" && echo .)"
  ERR="${ERR%.}"
}

cite() { capture "$BASH" "$root/plugins/harness/bin/harness-direction" cite-check "$@"; }

# clean <case> <cite-check arguments...>: exit 0 and both streams empty.
clean() {
  local what="$1"
  shift
  cite "$@"
  t_assert_eq 0 "$RC" "$what: exit"
  t_assert_eq "" "$OUT" "$what: stdout"
  t_assert_eq "" "$ERR" "$what: stderr"
}

# finds <case> <expected lines> <cite-check arguments...>: exit 1, empty stderr and stdout equal byte for byte.
finds() {
  local what="$1" differs=0
  printf '%s\n' "$2" >"$io/want"
  shift 2
  cite "$@"
  t_assert_eq 1 "$RC" "$what: exit"
  t_assert_eq "" "$ERR" "$what: stderr"
  cmp "$io/want" "$io/out" >/dev/null 2>&1 || differs=$?
  t_assert_eq 0 "$differs" "$what: stdout differs, want [$(cat "$io/want")] got [$OUT]"
}

# refused <case> <stderr substring> <cite-check arguments...>: exit 2, empty stdout and no PASS anywhere.
refused() {
  local what="$1" needle="$2"
  shift 2
  cite "$@"
  t_assert_eq 2 "$RC" "$what: exit"
  t_assert_eq "" "$OUT" "$what: stdout"
  t_assert_contains "$ERR" "$needle" "$what: stderr"
  t_assert_not_contains "$OUT" PASS "$what: stdout"
  t_assert_not_contains "$ERR" PASS "$what: stderr"
}

# usage <case> <stderr substring> <cite-check arguments...>: a refusal of the module, on one line with its prefix.
usage() {
  local prefixed=no
  refused "$@"
  t_assert_eq 1 "$(grep -c '' "$io/err")" "$1: stderr lines"
  case "$ERR" in 'harness-direction: context: '*) prefixed=yes ;; esac
  t_assert_eq yes "$prefixed" "$1: stderr prefix"
}

# part <name> <line>...: sets P to a new plan part with these lines under Files touched; a later line may open
# another section for body text.
part() {
  P="$work/parts/$1.md"
  shift
  {
    printf '## Goal\nCheck.\n\n## Files touched\n'
    printf '%s\n' "$@"
  } >"$P"
}

# card <name> <areas JSON> <goal> <deps JSON> <decisions JSON>: sets C to a new decomposition file of one card.
card() {
  C="$work/cards/$1.json"
  jq -n --argjson areas "$2" --arg goal "$3" --argjson deps "$4" --argjson decisions "$5" \
    '{cards: [{id: "c-store", goal: $goal, acceptance: [], areas: $areas, deps: $deps}], decisions: $decisions}' >"$C"
}

# The lines of the findings, without the subject.
no_app='app: no live entry of this governing page is cited'
no_docs='docs: no live entry of this governing page is cited'
absent='cited entry does not exist'
gone='cited entry is superseded'
asked='open ask point with no open decision in deps and no archived question'
base=(--tree "$tree" --project-dir "$proj")

# A governed path.
finds "uncited card" "cite c-store $no_app" "${base[@]}" "$work/cards/uncited.json"
finds "uncited part" "cite $work/parts/uncited.md $no_app" "${base[@]}" "$work/parts/uncited.md"
clean "cited card" "${base[@]}" "$work/cards/cited.json"
clean "cited part" "${base[@]}" "$work/parts/cited.md"
card ungoverned '["other/a"]' 'Store the list.' '[]' '[]'
clean "card on a path that nothing governs" "${base[@]}" "$C"
card no-areas '[]' 'Store the list.' '[]' '[]'
clean "card without areas" "${base[@]}" "$C"
card every '["**"]' 'Store the list.' '[]' '[]'
finds "card on every path" "cite c-store $no_app"$'\n'"cite c-store $no_docs" "${base[@]}" "$C"

# A bad citation next to a live one, as a card and as a part.
bad_citation() {
  local what="$1" point="$2" detail="$3"
  card bad-citation '["app"]' "Store the list as app#data-store and $point say." '[]' '[]'
  finds "$what, card" "cite c-store $point: $detail" "${base[@]}" "$C"
  part bad-citation '- `app/a.kt`' '' '## Steps' "This relies on \`app#data-store\` and \`$point\`."
  finds "$what, part" "cite $P $point: $detail" "${base[@]}" "$P"
}
bad_citation "missing entry" 'app#nope' "$absent"
bad_citation "aspect without a page" 'data#store' "$absent"
bad_citation "superseded entry" 'app#old-cache' "$gone"

card only-old '["app"]' 'Keep app#old-cache.' '[]' '[]'
finds "only a superseded entry, card" "cite c-store app#old-cache: $gone"$'\n'"cite c-store $no_app" \
  "${base[@]}" "$C"
part only-old '- `app/a.kt`' '' '## Steps' 'Keep `app#old-cache`.'
finds "only a superseded entry, part" "cite $P app#old-cache: $gone"$'\n'"cite $P $no_app" "${base[@]}" "$P"

# Approval: a draft or not-applicable page is not demanded and its entries can be cited.
card draft-path '["draft/a", "lib/a"]' 'Store the list.' '[]' '[]'
clean "card under a draft and a not-applicable page" "${base[@]}" "$C"
part draft-path '- `draft/a.kt`' '- `lib/a.kt`'
clean "part under a draft and a not-applicable page" "${base[@]}" "$P"
card draft-cited '["other/a"]' 'Follow draft#draft-choice and skipped#skipped-shape.' '[]' '[]'
clean "citations of a draft and a not-applicable page" "${base[@]}" "$C"
card draft-nope '["other/a"]' 'Follow draft#nope.' '[]' '[]'
finds "missing entry of a draft page" "cite c-store draft#nope: $absent" "${base[@]}" "$C"
card draft-open '["other/a"]' 'Follow draft#draft-choice.' '[]' '[]'
finds "open point of a draft page" "open-point c-store draft#draft-choice: $asked" \
  "${base[@]}" --open-points "$C"

# The matcher.
n=0
for text in 'Follow app#data-store.' 'After app#data-store, stop.' 'See app#data-store: it holds.' \
  'Keep the store (app#data-store)' 'Keep `app#data-store`'; do
  n=$((n + 1))
  card "match-$n" '["app"]' "$text" '[]' '[]'
  clean "citation in [$text]" "${base[@]}" "$C"
done
card lookalikes '["app"]' \
  'Use app#data-store, ${data#x}, code-style.md#rules, https://example.invalid/app#nope and foo#bar' '[]' '[]'
clean "text that only looks like a citation" "${base[@]}" "$C"
card longer '["app"]' 'app#data-store_x' '[]' '[]'
finds "a longer word is not a citation" "cite c-store $no_app" "${base[@]}" "$C"

# The paths of a plan part.
part worktree '- `$WORKTREE/app/a.kt` (new, as described in `docs/guide.md`)'
finds "worktree prefix and a note in parentheses" "cite $P $no_app" "${base[@]}" "$P"
part project-root '- `${PROJECT_ROOT}/app/a.kt`'
finds "project root prefix" "cite $P $no_app" "${base[@]}" "$P"
part tree-prefix "- \`$tree/app/a.kt\`"
finds "absolute path under the tree" "cite $P $no_app" "${base[@]}" "$P"
part two-paths '- `app/a.kt` and `docs/b.md`'
finds "two paths in one bullet" "cite $P $no_app"$'\n'"cite $P $no_docs" "${base[@]}" "$P"
part unquoted '- docs/b.md (create)'
finds "unquoted path" "cite $P $no_docs" "${base[@]}" "$P"
part numbered '1. `app/a.kt`'
finds "numbered bullet" "cite $P $no_app" "${base[@]}" "$P"
part none '- none (read-only part), `app/a.kt` is only read'
clean "a none bullet" "${base[@]}" "$P"
part task-dir '- `$TASK_DIR/execution/log.md`'
clean "a task directory path" "${base[@]}" "$P"
part prose 'Reads `app/a.kt` first.' '- `other/a.kt`'
clean "a path in a prose line" "${base[@]}" "$P"
P="$work/parts/capital.md"
printf '## Files Touched\n- `app/a.kt`\n' >"$P"
finds "heading Files Touched" "cite $P $no_app" "${base[@]}" "$P"
P="$work/parts/fenced.md"
printf '%s\n' '## Steps' '' '```markdown' '## Files touched' '- `app/a.kt`' '```' '' \
  '## Files touched' '- none (read-only part)' >"$P"
clean "a heading and a bullet in a code fence" "${base[@]}" "$P"

# Open points.
open="$work/cards/open-point.json"
open_line="open-point c-store app#data-store: $asked"
title='app#data-store: which store?'
# decision <title> <status>: the decisions array with the one decision d1.
decision() { jq -c -n --arg title "$1" --arg status "$2" '[{id: "d1", title: $title, status: $status}]'; }
goal='Store the list as app#data-store says.'

clean "open point without the flag" "${base[@]}" "$open"
finds "open point with the flag" "$open_line" "${base[@]}" --open-points "$open"
card decided '["app"]' "$goal" '["d1"]' "$(decision "$title" open)"
clean "open decision in deps" "${base[@]}" --open-points "$C"
card answered-decision '["app"]' "$goal" '["d1"]' "$(decision "$title" answered)"
finds "answered decision" "$open_line" "${base[@]}" --open-points "$C"
card not-in-deps '["app"]' "$goal" '[]' "$(decision "$title" open)"
finds "decision not in deps" "$open_line" "${base[@]}" --open-points "$C"
card longer-title '["app"]' "$goal" '["d1"]' "$(decision 'app#data-store-backup: which store?' open)"
finds "decision of a longer point id" "$open_line" "${base[@]}" --open-points "$C"
card no-colon '["app"]' "$goal" '["d1"]' "$(decision 'app#data-store which store?' open)"
finds "decision title without the colon" "$open_line" "${base[@]}" --open-points "$C"

card queue '["app"]' 'Follow app#queue.' '[]' '[]'
clean "decide-and-report entry on an ask page" "${base[@]}" --open-points "$C"
card doc-tool '["docs"]' 'Follow docs#doc-tool.' '[]' '[]'
clean "entry of a decide-and-report page" "${base[@]}" --open-points "$C"
card doc-layout '["docs"]' 'Follow docs#doc-layout.' '[]' '[]'
finds "ask entry on a decide-and-report page" "open-point c-store docs#doc-layout: $asked" \
  "${base[@]}" --open-points "$C"
clean "plan part with the flag" "${base[@]}" --open-points "$work/parts/cited.md"

# answered <dir> <card|project>: files a question about app#data-store and applies an answer that names no option.
answered() {
  local dir="$1" qid
  mkdir -p "$dir"
  qid="$("$I" ask --task-dir "$dir" --id-prefix "$2" --text 'app#data-store: which store?' --option 'SQLite|||')"
  printf '## %s\n%s\n' "$qid" 'Something else.' >"$dir/inbox/answers.md"
  "$I" apply --task-dir "$dir" --locks-dir "$work/locks" --board-dir "$HARNESS_BOARD_DIR" >/dev/null
  t_assert_contains "$(cat "$dir/inbox/archive.md")" 'Question: app#data-store:' "archive of $dir"
}

own="$work/answered-proj"
answered "$own" project
clean "archived question of the project" --tree "$tree" --project-dir "$own" --open-points "$open"
task="$KIT_REPO/.tasks/ABC-002-add-list"
answered "$task" card
finds "archive of the task alone" "$open_line" --tree "$tree" --task-dir "$task" --open-points "$open"

# A card of a project: its pages directory and its archive are the project's.
mkdir -p "$HARNESS_BOARD_DIR/cards"
printf -- '---\nproject: ABC-900-shop\n---\n# Add the cart\n' >"$HARNESS_BOARD_DIR/cards/ABC-001-add-cart.md"
shop="$KIT_REPO/.tasks/ABC-900-shop"
mkdir -p "$shop"
printf '{"pages_dir": "design/pages"}\n' >"$shop/flow-config.json"
answered "$shop" project
shop_tree="$work/shop-tree"
mkdir -p "$shop_tree/design/pages"
cp "$fx/pages/app.md" "$shop_tree/design/pages/"
cart="$KIT_REPO/.tasks/ABC-001-add-cart"
mkdir -p "$cart"
clean "card of a project, archive" --tree "$shop_tree" --task-dir "$cart" --open-points "$open"
finds "card of a project, pages" "cite c-store $no_app" \
  --tree "$shop_tree" --task-dir "$cart" "$work/cards/uncited.json"

# Output.
part both '- `docs/b.md`' '- `app/a.kt`'
two_lines="cite $P $no_app"$'\n'"cite $P $no_docs"
finds "two findings" "$two_lines" "${base[@]}" "$P"
finds "two findings, second run" "$two_lines" "${base[@]}" "$P"
part order-a '- `app/a.kt`'
first="$P"
part order-b '- `app/a.kt`'
second="$P"
finds "files in reverse order" "cite $first $no_app"$'\n'"cite $second $no_app" "${base[@]}" "$second" "$first"
finds "one file twice" "cite $first $no_app" "${base[@]}" "$first" "$first"
part 'a part' '- `app/a.kt`'
finds "file name with a space" "cite $work/parts/a_part.md $no_app" "${base[@]}" "$P"
back="$PWD"
cd "$work"
finds "relative file argument" "cite parts/uncited.md $no_app" "${base[@]}" parts/uncited.md
cd "$back"
secret="$(kit_secret)"
part "$secret" '- `app/a.kt`'
finds "secret-shaped file name" "cite <subject> $no_app" "${base[@]}" "$P"
t_assert_not_contains "$OUT$ERR" "$secret" "secret-shaped file name: not echoed"

# Input refusals.
unread='cannot read the input file'
refused "absent file" "$unread" "${base[@]}" "$work/cards/absent.json"
refused "a good file and an absent one" "$unread" "${base[@]}" "$work/cards/uncited.json" "$work/parts/absent.md"
ln -s "$work/cards/cited.json" "$work/cards/link.json"
refused "symlinked input" "$unread" "${base[@]}" "$work/cards/link.json"
printf '## Files touched\n- `app/a.kt`\n\377\n' >"$work/parts/latin.md"
refused "part that is not UTF-8" 'is not UTF-8 text' "${base[@]}" "$work/parts/latin.md"

# bad_json <case> <stderr substring> <content>
bad_json() {
  printf '%s\n' "$3" >"$work/cards/bad.json"
  refused "$1" "$2" "${base[@]}" "$work/cards/bad.json"
}
bad_json "invalid JSON" 'is not one JSON object' '{"cards":['
bad_json "duplicate key" 'is not one JSON object' '{"cards":[],"cards":[],"decisions":[]}'
bad_json "no cards array" 'must be arrays' '{"decisions":[]}'
bad_json "card without areas" 'cards[0] needs' \
  '{"cards":[{"id":"c","goal":"g","acceptance":[],"deps":[]}],"decisions":[]}'
bad_json "decision without a title" 'decisions[0] needs' '{"cards":[],"decisions":[{"id":"d1","status":"open"}]}'
for area in '../x' '/abs'; do
  card bad-area "[\"$area\"]" 'Store the list.' '[]' '[]'
  refused "area $area" 'an area must be' "${base[@]}" "$C"
done

P="$work/parts/no-section.md"
printf '## Goal\nStore app#data-store.\n' >"$P"
refused "part without the section" 'no Files touched section' "${base[@]}" "$P"
part unfenced '- `app/a.kt`' '' '## Steps' '```' 'text'
refused "unclosed fence" 'unclosed code fence' "${base[@]}" "$P"
for bad in '../x' '/abs/x'; do
  part bad-path "- \`$bad\`"
  refused "bullet $bad" 'absolute or has a .. segment' "${base[@]}" "$P"
done

# Either unclosed shape could hide a path.
unclosed='an unclosed backtick run or parenthesis in a Files touched bullet of '
part open-tick '- `app/a.kt (create)'
usage "unclosed backtick run" "$unclosed" "${base[@]}" "$P"
part open-paren '- (new `app/a.kt`'
usage "unclosed parenthesis" "$unclosed" "${base[@]}" "$P"

bad_tree="$work/bad-tree"
mkdir -p "$bad_tree/docs/direction"
cp "$fx/pages/app.md" "$fx/pages/draft.md" "$bad_tree/docs/direction/"
printf '\n## Notes\n' >>"$bad_tree/docs/direction/draft.md"
clean "draft page that does not parse, not cited" --tree "$bad_tree" --project-dir "$proj" "$work/cards/cited.json"
card broken-draft '["other/a"]' 'Follow draft#draft-choice.' '[]' '[]'
refused "cited page that does not parse" 'a cited page does not parse' \
  --tree "$bad_tree" --project-dir "$proj" "$C"
printf '\n## Notes\n' >>"$bad_tree/docs/direction/app.md"
refused "approved page that does not parse" 'an approved page does not parse' \
  --tree "$bad_tree" --project-dir "$proj" "$work/cards/uncited.json"

# The link points at an archive that would settle the point, so following it would pass.
linked="$work/linked-proj"
mkdir -p "$linked/inbox"
ln -s "$own/inbox/archive.md" "$linked/inbox/archive.md"
refused "symlinked project archive" 'cannot read the inbox archive' \
  --tree "$tree" --project-dir "$linked" --open-points "$open"

# Usage refusals.
good="$work/cards/cited.json"
usage "no tree" '--tree is required' --project-dir "$proj" "$good"
usage "both directory flags" 'exactly one of' --tree "$tree" --task-dir "$task" --project-dir "$proj" "$good"
usage "no directory flag" 'exactly one of' --tree "$tree" "$good"
usage "repeated option" 'repeated option' --tree "$tree" --tree "$tree" --project-dir "$proj" "$good"
usage "repeated flag" 'repeated option: --open-points' "${base[@]}" --open-points --open-points "$good"
usage "unknown option" 'unknown option' "${base[@]}" --json "$good"
usage "no file" 'at least one file is required' "${base[@]}"
usage "empty argument" 'a file argument is empty' "${base[@]}" "$good" ''
usage "option without a value" 'needs a directory' --project-dir "$proj" "$good" --tree

# No side effect.
snapshot() {
  find "$work" "$KIT_REPO" | LC_ALL=C sort
  find "$work" "$KIT_REPO" -type f -exec cksum {} + | LC_ALL=C sort
}
before="$(snapshot)"
clean "snapshot: clean call" "${base[@]}" "$good"
finds "snapshot: call with findings" "cite c-store $no_app" "${base[@]}" "$work/cards/uncited.json"
clean "snapshot: call that reads an archive" --tree "$tree" --project-dir "$own" --open-points "$open"
refused "snapshot: refused call" "$unread" "${base[@]}" "$work/cards/absent.json"
t_assert_eq "$before" "$(snapshot)" "the calls write nothing"

t_summary
