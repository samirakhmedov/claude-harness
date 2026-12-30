#!/usr/bin/env bash
# Acceptance test of the direction sections of the night report (acceptance A-1 to A-3): a fixture night of the
# card loop and direct `harness-direction report` calls. A night without an approved page gives the recorded
# report byte for byte; a night with approved pages lists the agent decisions, the waiting decision requests,
# the unenforced rules and the applied review diffs, and withholds secrets. `claude` is a stub in every run; the
# projects, boards and run directories are scratch.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
. "$here/fixtures/direction/kit/kit.sh"
# shellcheck source=tools/tests/fixtures/direction/report/night.sh
. "$here/fixtures/direction/report/night.sh"

for tool in jq python3 git; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): bash tools/tests/test-direction-report.sh"
    t_summary
  fi
done

direction="$KIT_ROOT/plugins/harness/bin/harness-direction"
inbox="$KIT_ROOT/plugins/harness/bin/harness-inbox"
board="$KIT_ROOT/plugins/harness/bin/harness-board"
withheld='<withheld: a secret or a secret path>'
out="$(t_tmpdir)"

# holds <label> <fixed string> <file>: the string stands somewhere in the file. The message prints no searched
# text, because some of the searched strings are secret-shaped.
holds() {
  local rc=0
  grep -qF -- "$2" "$3" || rc=$?
  t_assert_eq 0 "$rc" "$1"
}

# absent <label> <fixed string> <file>: the file is readable and does not hold the string.
absent() {
  local rc=0
  grep -qF -- "$2" "$3" || rc=$?
  t_assert_eq 1 "$rc" "$1"
}

# count <whole line> <file>: how many lines of the file equal the line.
count() { grep -cxF -- "$1" "$2" || true; }

# line_no <whole line> <file>: the number of the first line that equals the line, or nothing.
line_no() { grep -nxF -- "$1" "$2" | sed -n '1s/:.*//p' || true; }

# place_of <whole line> <file>: the "###" and "####" headings under which each such line stands.
place_of() {
  WANT="$1" awk '/^## / { s = ""; a = "" } /^### / { s = $0; a = "" } /^#### / { a = $0 }
    $0 == ENVIRON["WANT"] { print s "|" a }' "$2"
}

# note_count <file>: the number of NOTE lines of the direction block.
note_count() { grep -c '^NOTE direction: ' "$1" || true; }

# run_paths: the run directory and the report of the night that was built last.
run_paths() {
  run="$KIT_REPO/.night/$NIGHT_DAY"
  report="$run/report.md"
}

# report_call <arguments...>: a direct report of the scratch project; sets rc, leaves stdout and stderr in $out.
report_call() {
  rc=0
  "$direction" report --tree "$KIT_REPO" --project-dir "$KIT_REPO" "$@" >"$out/direct.md" 2>"$out/direct.err" || rc=$?
}

# add_card <id>: one more board card.
add_card() { "$board" --board-dir "$HARNESS_BOARD_DIR" add shell "$1" "Card $1" >/dev/null; }

# alt_project: approved pages in docs/alt, and NIGHT_CARD as a card of a project whose pages_dir names them.
alt_project() {
  local card="$HARNESS_BOARD_DIR/cards/$NIGHT_CARD.md"
  mkdir -p "$KIT_REPO/docs/alt" "$KIT_REPO/.tasks/ABC-100-proj"
  cp -R "$NIGHT_FX/pages/." "$KIT_REPO/docs/alt/"
  git -C "$KIT_REPO" add docs/alt
  git -C "$KIT_REPO" commit -q -m "alt pages"
  awk '{ print } /^id:/ { print "project: ABC-100-proj" }' "$card" >"$card.new"
  mv "$card.new" "$card"
  t_assert_eq 1 "$(count 'project: ABC-100-proj' "$card")" "the card names its project once"
  printf '{"pages_dir":"docs/alt"}\n' >"$KIT_REPO/.tasks/ABC-100-proj/flow-config.json"
}

# run_on_moved_board: the night with the board outside its default place, named only by --board-dir.
run_on_moved_board() {
  mv "$KIT_REPO/board" "$NIGHT_STATE/board-alt"
  unset HARNESS_BOARD_DIR
  night_run --board-dir "$NIGHT_STATE/board-alt"
}

# ---- Plain night: no approved page, so the report is the recorded one and nothing is added
night_build "$NIGHT_FX/plain"
run_paths
night_run
plain_rc="$NIGHT_RC"
t_assert_eq 0 "$plain_rc" "plain night: exit code of the loop"
night_report >"$out/plain-report.md"
t_assert_exit 0 cmp "$out/plain-report.md" "$NIGHT_FX/expected-plain-report.md"
t_assert_exit 1 test -e "$run/direction.err"
# there is something to list, so the empty result comes from the draft state of the page
holds "plain night: a draft page" 'approval: draft' "$KIT_REPO/docs/direction/architecture-and-stack.md"
holds "plain night: an agent entry" '- by: agent' "$KIT_REPO/docs/direction/architecture-and-stack.md"
holds "plain night: a waiting request" 'data#store:' "$KIT_REPO/.tasks/$NIGHT_ASK/inbox/questions.md"
t_assert_exit 0 test -s "$run/direction-diffs.diff"
report_call --diffs "$run/direction-diffs.diff"
t_assert_eq 0 "$rc" "plain night: exit code of the direct report"
t_assert_exit 1 test -s "$out/direct.md"

# ---- Planted night
night_build "$NIGHT_FX/pages"
run_paths
secret="$(kit_secret)"
# assembled here so that no source line has the shape of a key block
key_kind='PRIVATE'
key_kind="$key_kind KEY"
key_body='planted-key-body-line'
"$inbox" ask --task-dir "$KIT_REPO/.tasks/$NIGHT_ASK" --id-prefix "$NIGHT_ASK" --text "data#secret: $secret" >/dev/null
{
  printf '+%s\n' "$secret"
  printf '+%s%s %s%s\n' '-----' BEGIN "$key_kind" '-----'
  printf '+%s\n' "$key_body"
  printf '+%s%s %s%s\n' '-----' END "$key_kind" '-----'
  printf '+line after the key block\n'
} >>"$run/direction-diffs.diff"
night_run

# the planted items are listed, each in its section and under its aspect
t_assert_eq "$plain_rc" "$NIGHT_RC" "planted night: exit code of the loop"
t_assert_eq 0 "$(note_count "$report")" "planted night: no NOTE line"
decisions='### Agent decisions|#### architecture-and-stack'
waiting='### Decision requests waiting|#### data'
t_assert_eq 1 "$(count '#### architecture-and-stack' "$report")" "one heading for the decisions of the aspect"
t_assert_eq 1 "$(count '#### data' "$report")" "one heading for the requests of the aspect"
t_assert_eq "$decisions" "$(place_of '- architecture-and-stack#data-store: Keep the records in one flat file. (record architecture-and-stack-ABC-900-old-data-store)' "$report")" "the decision with its record"
t_assert_eq "$decisions" "$(place_of '- architecture-and-stack#cache: Reads go through a cache.' "$report")" "the decision without a record"
t_assert_eq "$waiting" "$(place_of "- data#store: $NIGHT_ASK-Q1: Which store holds the data?" "$report")" "the waiting request"
t_assert_eq '### Unenforced rules|' "$(place_of '- unenforced: architecture-and-stack#planted-rule' "$report")" "the planted rule"
t_assert_eq '### Unenforced rules|' "$(place_of '- unenforced: architecture-and-stack#structure-limits' "$report")" "the structure-limits rule"
t_assert_eq '### Applied review diffs|' "$(place_of '    DONE applied by the review' "$report")" "the diff line, indented"
t_assert_eq 1 "$(count '## Direction (docs/direction)' "$report")" "one direction block"
heading="$(line_no '## Direction (docs/direction)' "$report")"
last="$(tail -n 1 "$report")"
case "$last" in
  'RUN end '*) t__pass ;;
  *) t__fail "the block stands before RUN end: the last report line is [$last]" ;;
esac
t_assert_exit 0 test "${heading:-0}" -gt 0

# what must not be listed; each plant is in its source
page="$KIT_REPO/docs/direction/architecture-and-stack.md"
for entry in build-system old-store layer-direction import-named old-rule open-rule; do
  t_assert_eq 1 "$(count "### $entry" "$page")" "the page holds $entry"
  absent "not listed: $entry" "$entry" "$report"
done
t_assert_eq 1 "$(count '### draft-rule' "$KIT_REPO/docs/direction/data.md")" "the draft page holds draft-rule"
absent "not listed: a rule of a draft page" 'draft-rule' "$report"
holds "the question without a point is waiting" 'release date' "$KIT_REPO/.tasks/$NIGHT_ASK/inbox/questions.md"
absent "not listed: a question without a point" 'release date' "$report"
holds "the applied request is archived" 'data#cache' "$KIT_REPO/.tasks/$NIGHT_ASK/inbox/archive.md"
absent "not listed: an applied request" 'data#cache' "$report"

# secrets: a token in a question and in a diff line, and a whole private key block
printf '%s\n' "$NIGHT_OUT" >"$out/night.out"
holds "the question holds the secret" "$secret" "$KIT_REPO/.tasks/$NIGHT_ASK/inbox/questions.md"
holds "the diffs file holds the secret" "$secret" "$run/direction-diffs.diff"
holds "the diffs file holds the key body" "$key_body" "$run/direction-diffs.diff"
absent "no secret in report.md" "$secret" "$report"
absent "no secret in the loop output" "$secret" "$out/night.out"
absent "no key body in report.md" "$key_body" "$report"
absent "no key body in the loop output" "$key_body" "$out/night.out"
absent "no key marker in report.md" "$key_kind" "$report"
t_assert_eq "$waiting" "$(place_of "- data#secret: $NIGHT_ASK-Q4: $withheld" "$report")" "the question with a secret is withheld"
# the token line and the three lines of the key block
t_assert_eq 4 "$(count "    $withheld" "$report")" "the withheld diff lines"
t_assert_eq '### Applied review diffs|' "$(place_of '    +line after the key block' "$report")" "the diff line after the key block"

# the report command prints the block of the night and calls no model
t_assert_eq "$KIT_DIR/stubs/claude" "$(command -v claude || true)" "the recording claude stub is first on PATH"
: >"$KIT_CALLS"
awk '/^## Direction \(/ { f = 1; print "" } /^RUN end / { f = 0 } f' "$report" >"$out/block.md"
report_call --diffs "$run/direction-diffs.diff"
t_assert_eq 0 "$rc" "direct report: exit code"
t_assert_exit 0 cmp "$out/block.md" "$out/direct.md"
absent "no secret in the direct report" "$secret" "$out/direct.md"
absent "no key body in the direct report" "$key_body" "$out/direct.md"

# the diffs section comes only from a diffs file with content
report_call
t_assert_eq 0 "$rc" "report without --diffs: exit code"
holds "report without --diffs: a block" '## Direction (docs/direction)' "$out/direct.md"
absent "report without --diffs: no diffs section" '### Applied review diffs' "$out/direct.md"
: >"$out/empty.diff"
report_call --diffs "$out/empty.diff"
t_assert_eq 0 "$rc" "report with an empty diffs file: exit code"
holds "report with an empty diffs file: a block" '## Direction (docs/direction)' "$out/direct.md"
absent "report with an empty diffs file: no diffs section" '### Applied review diffs' "$out/direct.md"
report_call --diffs "$out/no-such.diff"
t_assert_eq 2 "$rc" "report with a missing diffs file: exit code"
t_assert_exit 1 test -s "$out/direct.md"
t_assert_exit 0 test -f "$KIT_CALLS"
t_assert_exit 1 test -s "$KIT_CALLS"

# a page that does not parse: the same approved head passes without the unknown key and is refused with it
data="$KIT_REPO/docs/direction/data.md"
printf '%s\n' --- 'aspect: data' 'level: ask' 'approval: approved' 'specialist: none' 'governs: ["app/**"]' \
  'drafted_by: fl-topic' --- '# Data' >"$data"
report_call
t_assert_eq 0 "$rc" "report with a valid approved head: exit code"
printf '%s\n' --- 'aspect: data' 'level: ask' 'approval: approved' 'specialist: none' 'governs: ["app/**"]' \
  'drafted_by: fl-topic' 'planted_key: x' --- '# Data' >"$data"
report_call
t_assert_eq 2 "$rc" "report with an unknown frontmatter key: exit code"
t_assert_exit 1 test -s "$out/direct.md"

# ---- No git needed: a copy of the approved pages in a directory without a repository
c="$(t_tmpdir)/copy"
mkdir -p "$c/docs/direction" "$c/.tasks"
cp -R "$NIGHT_FX/pages/." "$c/docs/direction/"
t_assert_exit 128 git -C "$c" rev-parse --git-dir
rc=0
env -u HARNESS_PROJECT_ROOT "$direction" report --tree "$c" --project-dir "$c" >"$out/copy.md" 2>"$out/copy.err" || rc=$?
t_assert_eq 0 "$rc" "report without git: exit code"
t_assert_eq 1 "$(count '- unenforced: architecture-and-stack#planted-rule' "$out/copy.md")" "without git: the planted rule"
t_assert_eq 1 "$(count '- unenforced: architecture-and-stack#structure-limits' "$out/copy.md")" "without git: the structure-limits rule"

# ---- A bad pages_dir gives one NOTE line and changes nothing else
night_build "$NIGHT_FX/pages"
run_paths
mkdir -p "$KIT_REPO/.tasks/$NIGHT_CARD"
printf '{"profile":"project","pages_dir":"../x"}\n' >"$KIT_REPO/.tasks/$NIGHT_CARD/flow-config.json"
night_run
t_assert_eq "$plain_rc" "$NIGHT_RC" "bad pages_dir: exit code of the loop"
t_assert_eq 1 "$(note_count "$report")" "bad pages_dir: one NOTE line"
absent "bad pages_dir: no direction block" '## Direction' "$report"
holds "bad pages_dir: the run ends" 'RUN end ' "$report"

# ---- A project card on a board named by --board-dir: the pages of its project are listed
night_build "$NIGHT_FX/plain"
run_paths
alt_project
run_on_moved_board
t_assert_eq 1 "$(count '## Direction (docs/alt)' "$report")" "project card: the block of docs/alt"
t_assert_eq 0 "$(note_count "$report")" "project card: no NOTE line"

# ---- Two cards of one project give one block
night_build "$NIGHT_FX/pages"
run_paths
add_card ABC-002-second
night_run
t_assert_eq "$plain_rc" "$NIGHT_RC" "two cards: exit code of the loop"
t_assert_eq 0 "$(note_count "$report")" "two cards: no NOTE line"
t_assert_eq 1 "$(count "$NIGHT_CARD" "$run/cards.txt")" "two cards: the first card was taken"
t_assert_eq 1 "$(count ABC-002-second "$run/cards.txt")" "two cards: the second card was taken"
t_assert_eq 1 "$(count '## Direction (docs/direction)' "$report")" "two cards: one block"

# ---- Two pages directories give one block each; the diffs stand in the first one only
night_build "$NIGHT_FX/pages"
run_paths
alt_project
add_card ABC-000-zero
run_on_moved_board
t_assert_eq "$plain_rc" "$NIGHT_RC" "two directories: exit code of the loop"
t_assert_eq 0 "$(note_count "$report")" "two directories: no NOTE line"
t_assert_eq "ABC-000-zero"$'\n'"$NIGHT_CARD" "$(cat "$run/cards.txt")" "two directories: the cards in id order"
t_assert_eq 1 "$(count '## Direction (docs/direction)' "$report")" "two directories: the block of docs/direction"
t_assert_eq 1 "$(count '## Direction (docs/alt)' "$report")" "two directories: the block of docs/alt"
t_assert_eq 1 "$(count '### Applied review diffs' "$report")" "two directories: one diffs section"
first="$(line_no '## Direction (docs/direction)' "$report")"
diffs="$(line_no '### Applied review diffs' "$report")"
second="$(line_no '## Direction (docs/alt)' "$report")"
t_assert_exit 0 test "${first:-0}" -gt 0
t_assert_exit 0 test "${diffs:-0}" -gt "${first:-0}"
t_assert_exit 0 test "${second:-0}" -gt "${diffs:-0}"

t_summary
