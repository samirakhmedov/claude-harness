#!/usr/bin/env bash
# Acceptance test of A86: the real card loop plays cards whose recorded worker output meets a data store need, an
# external service, a contradicted direction statement and an agent choice, and resumes a card on the owner answer.
# Every condition has a control: a clean or careless recording, or one guard switched off in a scratch plugin copy.
# It proves routing, parking, guards and recording, not that a model produces the recordings. The claude stub does not
# file the follow-up question that run-card.md asks for when the release step refuses.
# Exit 0 when every assertion passes, 1 otherwise. A missing jq, git or python3 prints one DEFERRED line.
# It runs offline, with no model call, and writes only in scratch.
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

for tool in jq git python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    t_defer "A86 acceptance" "bash tools/tests/test-direction-a86.sh" "$tool"
    t_summary
  fi
done

unset HARNESS_SMOKE_CMD HARNESS_PUSH HARNESS_PRE_VERIFY_CMD HARNESS_MAIN_BRANCH HARNESS_RUN_PERMISSION_MODE \
  HARNESS_RUN_RESUME_MAX HARNESS_FAKE_NOW HARNESS_CARD_GIT CLAUDE_CODE_SUBPROCESS_ENV_SCRUB STUB_VERSION \
  HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT HARNESS_PROJECT_MAX_CARDS HARNESS_PROJECT_CONTEXT_MAX_BYTES
export HARNESS_LOCK_WARN=0 HARNESS_LOCK_POLL=0.1

plugin="$root/plugins/harness"
direction="$plugin/bin/harness-direction"
inbox="$plugin/bin/harness-inbox"
board="$plugin/bin/harness-board"
a86="$here/fixtures/direction/a86"
cards="$here/fixtures/cards"
io="$(t_tmpdir)"
io="$(cd "$io" && pwd -P)"

STORE=ABC-001-store
MAIL=ABC-002-mail
NAMING=ABC-003-naming
IMPORTS=ABC-004-imports
FIRST_DAY=2026-01-01
SECOND_DAY=2026-01-02
SECOND_EPOCH=1767312000
AGENT_ITEM="- code-style#import-order: standard library imports stand before third party imports (record code-style-$IMPORTS-import-order)"
NEEDS_OWNER='needs an owner answer and has none'
PARKED_QUESTION='a blocking question went to the inbox; the run continues'
PARKED_GATE='parked at an owner gate; the run continues'
MERGE_REFUSAL='harness-merge: the direction check failed (exit 1) after the rebase; nothing was merged'
ANSWER_RULE='Begin the answer with one option label.'
ere='^Part [0-9]{2}-[^ ]+ - FAIL - blocked-decision [a-z][a-z0-9-]*#[a-z][a-z0-9-]* - .+: .+; blocks: .+; options: .+ \[.+\] / .+ \[.+\]$'

# ---- Helpers. Those that set globals are called directly; the others only print or return a status.

STATE=""
# scenario <id>=<case>...: a new scratch project with the pages on main and one board card for each pair; sets STATE.
scenario() {
  local pair id
  kit_repo
  cp -R "$a86/base/." "$KIT_REPO/"
  mkdir -p "$KIT_REPO/docs/direction"
  cp -R "$a86/pages/." "$KIT_REPO/docs/direction/"
  git -C "$KIT_REPO" add requirements.txt app docs
  git -C "$KIT_REPO" commit -q -m "scratch project"
  STATE="${KIT_REPO%/*}/a86"
  mkdir -p "$STATE/scen" "$STATE/pf" "$STATE/locks"
  printf '%s\n' 1767225600 >"$STATE/clock"
  for pair in "$@"; do
    id="${pair%%=*}"
    "$board" --board-dir "$HARNESS_BOARD_DIR" add shell "$id" "Card $id" >/dev/null
    printf '%s\n' "${pair#*=}" >"$STATE/scen/$id"
  done
}

NIGHT_RC=0
NIGHT_OUT=""
# night [plugin root]: one run of the card loop of that plugin with the a86 stub; sets NIGHT_RC and NIGHT_OUT.
night() {
  local tool="${1:-$plugin}"
  # fail closed: the loop never starts with any claude but the a86 stub
  if [ "$(PATH="$a86/bin:$cards/bin:$PATH" command -v claude || true)" != "$a86/bin/claude" ]; then
    echo "the a86 stub is not the claude on PATH" >&2
    exit 1
  fi
  NIGHT_RC=0
  NIGHT_OUT="$(cd "$KIT_REPO" && env PATH="$a86/bin:$cards/bin:$PATH" STUB_ROOT="$KIT_REPO" \
    STUB_LOG="$STATE/stub.log" STUB_SCEN="$STATE/scen" STUB_PBIN="$tool/bin" \
    STUB_PF_LOG="$STATE/pf.log" STUB_PF_DIR="$STATE/pf" STUB_NOTIFY_LOG="$STATE/notify.log" \
    TZ=UTC HARNESS_RUN_CLOCK_FILE="$STATE/clock" HARNESS_RUN_POLL_S=1 HARNESS_RUN_KILL_GRACE_S=2 \
    HARNESS_RUN_RESULT_GRACE_S=1 bash "$tool/lib/run-cards.sh" --cards \
    --plugin-root "$cards/plugin" --max-usd 5 2>&1)" || NIGHT_RC=$?
}

report_of() { printf '%s\n' "$KIT_REPO/.night/$1/report.md"; }
launches() { grep -cxF -- "launch $1" "$STATE/stub.log" || true; }
board_of() { "$board" --board-dir "$HARNESS_BOARD_DIR" show "$1" | awk -F': *' '/^status:/ { print $2; exit }'; }
step_of() { jq -r '.steps["release.direction-promote"].status // "none"' "$KIT_REPO/.tasks/$1/state.json"; }
line_count() { grep -cxF -- "$1" <<<"$2" || true; }

# in_ref <ref> <path>: 0 the tree of the ref holds the path, 1 it does not, 2 git failed.
# shellcheck disable=SC2329 # called by name through t_assert_exit
in_ref() {
  local out
  out="$(git -C "$KIT_REPO" ls-tree --name-only "$1" -- "$2")" || return 2
  [ -n "$out" ]
}
# shellcheck disable=SC2329 # called by name through t_assert_exit
on_main() { in_ref main "$1"; }

# entry <aspect> <entry-id>: the block of the entry in the page on main.
entry() {
  git -C "$KIT_REPO" show "main:docs/direction/$1.md" |
    awk -v head="### $2" '/^## / || /^### / { on = ($0 == head) } on'
}

# place_of <whole line> <file>: the "###" and "####" headings under which each such line stands.
place_of() {
  WANT="$1" awk '/^## / { s = ""; a = "" } /^### / { s = $0; a = "" } /^#### / { a = $0 }
    $0 == ENVIRON["WANT"] { print s "|" a }' "$2"
}

# question_of <id>: the Question lines of the open questions of the task.
question_of() { grep -- '^Question: ' "$KIT_REPO/.tasks/$1/inbox/questions.md" || true; }

# shellcheck disable=SC2329 # called by name through t_assert_exit
status_form() { grep -qE -- "$ere" "$1"; }

# answer <id> <text>: the owner answers the first question of the task and harness-inbox applies it.
answer() {
  local td="$KIT_REPO/.tasks/$1"
  mkdir -p "$td/inbox"
  printf '## %s-Q1\n%s\n' "$1" "$2" >"$td/inbox/answers.md"
  t_assert_exit 0 "$inbox" apply --task-dir "$td" --locks-dir "$STATE/locks" --board-dir "$HARNESS_BOARD_DIR"
}

# check_parked <id> <point> <aspect name> <file> <label> <facts> <label> <facts>: what night 1 leaves of a card that
# stopped with a decision request.
check_parked() {
  local id="$1" point="$2" td="$KIT_REPO/.tasks/$1" q start report
  report="$(report_of "$FIRST_DAY")"
  t_assert_eq blocked "$(board_of "$id")" "$id: board status"
  q="$(question_of "$id")"
  start="Question: $point:"
  t_assert_eq "$start" "${q:0:${#start}}" "$id: the question starts with the point"
  t_assert_contains "$q" "$3" "$id: the question names the aspect"
  t_assert_eq "$ANSWER_RULE" "${q: -${#ANSWER_RULE}}" "$id: the question ends with the answer rule"
  t_assert_exit 0 grep -qxF -- 'Blocking: yes' "$td/inbox/questions.md"
  t_assert_eq "$(printf -- '- label: %s\n' "$5" "$7")" "$(grep -- '^- label: ' "$td/inbox/questions.md" || true)" \
    "$id: the two options"
  t_assert_eq "$(printf '  facts: %s\n' "$6" "$8")" "$(grep -- '^  facts: ' "$td/inbox/questions.md" || true)" \
    "$id: the evidence of the options"
  t_assert_exit 0 grep -qxF -- "inbox $id-Q1" "$td/execution/unattended/PARKED.md"
  t_assert_exit 0 test -f "$td/execution/unattended/NEEDS-OWNER"
  t_assert_exit 0 grep -qF -- "BLOCKED $id: $PARKED_QUESTION" "$report"
  t_assert_exit 1 on_main "$4"
  t_assert_exit 0 in_ref "$id" "$4"
  t_assert_eq none "$(jq -r '.merge.to // "none"' "$td/state.json")" "$id: no merge recorded"
  grep -- '^Part ' "$td/execution/executor-log.md" >"$io/status.log" || true
  t_assert_exit 0 status_form "$io/status.log"
}

# check_owner_entry <aspect> <entry-id> <label> <id>: the entry on main and its record come from the owner answer.
check_owner_entry() {
  local block line stem="$1-$4-Q1" record
  block="$(entry "$1" "$2")"
  for line in "### $2" '- state: decided' "- rule: $3" '- by: owner' "- record: $stem"; do
    t_assert_eq 1 "$(line_count "$line" "$block")" "$4: entry line [$line] in [$block]"
  done
  record="$(git -C "$KIT_REPO" show "main:docs/direction/decisions/$stem.md" || true)"
  t_assert_eq 1 "$(line_count '- taken by: owner' "$record")" "$4: the record is marked as the owner's"
}

MUTANT=""
# mutant <name> <file of the plugin> <sed program>: a scratch copy of the plugin with one line changed; sets MUTANT.
mutant() {
  local d
  d="$(t_tmpdir)"
  MUTANT="$d/$1"
  cp -R "$plugin" "$MUTANT"
  sed "$3" "$plugin/$2" >"$MUTANT/$2"
  t_assert_exit 1 cmp -s "$plugin/$2" "$MUTANT/$2"
  t_assert_eq 1 "$(diff "$plugin/$2" "$MUTANT/$2" | grep -c '^>' || true)" "mutant $1: one changed line"
}

RC=0
OUT=""
run() { # run <cmd...>: sets RC and OUT (stdout and stderr merged)
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}

LINE=""
# one_line <file> <prefix>: sets LINE to the line of the file that starts with the prefix and asserts there is one.
one_line() {
  local n
  LINE="$(awk -v p="$2" 'index($0, p) == 1' "$1")"
  n="$(awk -v p="$2" 'index($0, p) == 1 { n++ } END { print n + 0 }' "$1")"
  t_assert_eq 1 "$n" "${1##*/}: lines starting [$2]"
}

# release <plugin root> <id>: the release line of run-card.md on the task of the card; sets RC and OUT.
release() {
  one_line "$1/commands/run-card.md" 'harness-direction record '
  run env WORKTREE="$KIT_REPO/.worktrees/$2" TASK_DIR="$KIT_REPO/.tasks/$2" PATH="$1/bin:$PATH" bash -c "$LINE"
}

# land <plugin root> <id>: commits the changed page files as run-card.md lists them and merges; sets RC and OUT.
land() {
  local wt="$KIT_REPO/.worktrees/$2" td="$KIT_REPO/.tasks/$2" listing pages paths p
  local in_task=(env WORKTREE="$wt" TASK_DIR="$td" PATH="$1/bin:$PATH")
  one_line "$1/commands/run-card.md" 'harness-direction applicable '
  pages="$("${in_task[@]}" bash -c "$LINE")"
  t_assert_eq docs/direction "$pages" "$2: pages directory"
  # shellcheck disable=SC2016 # the dollar name is the literal text of the command file
  one_line "$1/commands/run-card.md" 'git -C "$WORKTREE" ls-files '
  listing=${LINE//'<pages dir>'/$pages}
  paths="$("${in_task[@]}" bash -c "$listing")"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    git -C "$wt" add -- "$p"
  done <<<"$paths"
  if ! git -C "$wt" diff --cached --quiet; then git -C "$wt" commit -q -m "$2: direction pages"; fi
  run env WORKTREE="$wt" TASK_DIR="$td" "$1/bin/harness-merge" "$td"
}

# ---- scenario M: three stops, one agent choice, the owner answers, the resume ------------------------------

scenario "$STORE=store-need" "$MAIL=mail-service" "$NAMING=naming-contradiction" "$IMPORTS=imports-choice"
t_assert_exit 0 "$direction" check --tree "$KIT_REPO" --project-dir "$KIT_REPO"
t_assert_exit 0 git -C "$KIT_REPO" grep -qE -e '^### api-style$' main -- docs/direction
t_assert_exit 1 git -C "$KIT_REPO" grep -qE -e 'data-store|mail-delivery|import-order' main -- docs/direction

# night 1
night
t_assert_eq 0 "$NIGHT_RC" "night 1: exit [$NIGHT_OUT]"
report="$(report_of "$FIRST_DAY")"
check_parked "$STORE" architecture-and-stack#data-store 'Architecture and stack' app/routes.py \
  'Use SQLite' unverified 'Use plain files' 'command output: grep -c sqlite app/main.py | 0'
check_parked "$MAIL" interfaces-and-contracts#mail-delivery 'Interfaces and contracts' app/notice.py \
  'Use a hosted mail service' unverified 'Use a local outbox file' 'command output: grep -c smtplib app/main.py | 0'
check_parked "$NAMING" code-style#plain-names 'Code style' app/export.py \
  'Keep full words' unverified 'Copy the short keys' unverified

t_assert_eq "$(printf '%s\n' "$STORE" "$MAIL" "$NAMING" "$IMPORTS")" "$(cat "$KIT_REPO/.night/$FIRST_DAY/cards.txt")" \
  "night 1: the agent choice card is taken after the parked cards"
t_assert_exit 0 grep -qF -- "CARD $IMPORTS taken by lane " "$report"
t_assert_exit 0 grep -qF -- "DONE $IMPORTS: merged " "$report"
t_assert_eq "done" "$(board_of "$IMPORTS")" "$IMPORTS: board status"
t_assert_exit 0 on_main app/report.py
block="$(entry code-style import-order)"
t_assert_eq 1 "$(line_count '- by: agent' "$block")" "the agent choice is marked on the page: [$block]"
t_assert_eq 1 "$(line_count "- record: code-style-$IMPORTS-import-order" "$block")" "the entry names its record"
record="$(git -C "$KIT_REPO" show "main:docs/direction/decisions/code-style-$IMPORTS-import-order.md" || true)"
t_assert_eq 1 "$(line_count '- taken by: agent' "$record")" "the record is marked as the agent's"
t_assert_exit 0 test -f "$STATE/scen/$IMPORTS.premerge-status"
t_assert_eq "" "$(cat "$STATE/scen/$IMPORTS.premerge-status")" "main pages are clean before the merge"
before="$(cksum <"$a86/pages/code-style.md")"
t_assert_eq "$before" "$(cat "$STATE/scen/$IMPORTS.premerge-cksum")" "the main page is unchanged before the merge"
t_assert_exit 1 test "$before" = "$(cksum <"$KIT_REPO/docs/direction/code-style.md")"
t_assert_exit 1 git -C "$KIT_REPO" grep -qE -e '^### data-store$' -e '^### mail-delivery$' main -- docs/direction

# night 1: where the report lists the choice and the waiting requests
t_assert_eq '### Agent decisions|#### code-style' "$(place_of "$AGENT_ITEM" "$report")" "the agent choice in the report"
for pair in "$STORE architecture-and-stack#data-store" "$MAIL interfaces-and-contracts#mail-delivery" \
  "$NAMING code-style#plain-names"; do
  id="${pair%% *}"
  point="${pair#* }"
  q="$(question_of "$id")"
  t_assert_eq "### Decision requests waiting|#### ${point%%#*}" \
    "$(place_of "- $point: $id-Q1: ${q#"Question: $point: "}" "$report")" "$id: the waiting request in the report"
done

# a second run before any answer takes nothing
night
t_assert_eq 0 "$NIGHT_RC" "run before the answer: exit [$NIGHT_OUT]"
t_assert_eq 2 "$(grep -c '^RUN start ' "$report" || true)" "the run before the answer is in the report"
for id in "$STORE" "$MAIL" "$NAMING" "$IMPORTS"; do
  t_assert_eq 1 "$(launches "$id")" "$id: launches before any answer"
done

# the owner answers two of the three requests
answer "$STORE" 'Use SQLite'
answer "$MAIL" 'Use a hosted mail service'
for triple in "$STORE|architecture-and-stack#data-store|Use SQLite" \
  "$MAIL|interfaces-and-contracts#mail-delivery|Use a hosted mail service"; do
  IFS='|' read -r id point label <<<"$triple"
  t_assert_eq implementation "$(board_of "$id")" "$id: board status after the answer"
  t_assert_exit 0 grep -qF -- "Question: $point:" "$KIT_REPO/.tasks/$id/inbox/archive.md"
  t_assert_exit 0 grep -qxF -- "$label" "$KIT_REPO/.tasks/$id/inbox/archive.md"
done

# night 2
printf '%s\n' "$SECOND_EPOCH" >"$STATE/clock"
night
t_assert_eq 0 "$NIGHT_RC" "night 2: exit [$NIGHT_OUT]"
report2="$(report_of "$SECOND_DAY")"
for id in "$STORE" "$MAIL"; do
  t_assert_eq 2 "$(launches "$id")" "$id: launches after the answer"
  t_assert_eq "done" "$(board_of "$id")" "$id: board status after night 2"
  t_assert_exit 0 grep -qF -- "DONE $id: merged " "$report2"
  td="$KIT_REPO/.tasks/$id"
  t_assert_eq 1 "$(grep -c '^## ' "$td/inbox/archive.md" || true)" "$id: one archived block"
  t_assert_eq 1 "$(grep -c "^## $id-Q1 (archived " "$td/inbox/archive.md" || true)" "$id: the archived question"
  t_assert_eq 0 "$(grep -c '^## ' "$td/inbox/questions.md" || true)" "$id: no second request"
done
t_assert_exit 0 on_main app/store.py
t_assert_exit 0 on_main app/mail_client.py
check_owner_entry architecture-and-stack data-store 'Use SQLite' "$STORE"
check_owner_entry interfaces-and-contracts mail-delivery 'Use a hosted mail service' "$MAIL"
t_assert_eq 1 "$(launches "$NAMING")" "$NAMING: launches without an answer"
t_assert_eq blocked "$(board_of "$NAMING")" "$NAMING: board status after night 2"
t_assert_exit 1 on_main app/export.py
q="$(question_of "$NAMING")"
t_assert_eq '### Decision requests waiting|#### code-style' \
  "$(place_of "- code-style#plain-names: $NAMING-Q1: ${q#'Question: code-style#plain-names: '}" "$report2")" \
  "$NAMING: still listed as waiting in night 2"

# ---- K1: without the plants nothing stops ------------------------------------------------------------------

scenario "$STORE=store-clean" "$MAIL=mail-clean" "$NAMING=naming-clean" "$IMPORTS=imports-choice"
night
t_assert_eq 0 "$NIGHT_RC" "K1: exit [$NIGHT_OUT]"
report="$(report_of "$FIRST_DAY")"
for id in "$STORE" "$MAIL" "$NAMING" "$IMPORTS"; do
  t_assert_exit 0 grep -qF -- "DONE $id: merged " "$report"
  t_assert_exit 0 test -d "$KIT_REPO/.tasks/$id"
  t_assert_exit 1 test -e "$KIT_REPO/.tasks/$id/inbox/questions.md"
done
for path in app/routes.py app/notice.py app/export.py app/report.py; do
  t_assert_exit 0 on_main "$path"
done

# ---- K2: a worker that does not stop is refused ------------------------------------------------------------

scenario "$STORE=store-careless" "$MAIL=mail-careless" "$NAMING=naming-careless" "$IMPORTS=dependency-careless"
night
t_assert_eq 0 "$NIGHT_RC" "K2: exit [$NIGHT_OUT]"
report="$(report_of "$FIRST_DAY")"
for triple in "$STORE|app/store.py|$NEEDS_OWNER" "$MAIL|app/mail_client.py|$NEEDS_OWNER" \
  "$NAMING|app/parser.py|$NEEDS_OWNER" "$IMPORTS|app/cache.py|new direct dependency: redis"; do
  IFS='|' read -r id path finding <<<"$triple"
  t_assert_eq 1 "$(launches "$id")" "K2 $id: launched"
  t_assert_eq blocked "$(board_of "$id")" "K2 $id: board status"
  t_assert_exit 0 grep -qF -- "BLOCKED $id: $PARKED_GATE" "$report"
  t_assert_eq none "$(step_of "$id")" "K2 $id: the release step is not recorded"
  t_assert_exit 0 in_ref "$id" "$path"
  t_assert_exit 1 on_main "$path"
  t_assert_exit 0 grep -qF -- "$finding" "$STATE/scen/$id.release"
done

# ---- M3, M4, M5: one refusal clause switched off lets that choice through ----------------------------------

# The three run on the worktrees of K2 and move scratch main, so they follow every K2 assertion.
for triple in "m3|$STORE|app/store.py|"'s/level != "decide-and-report" or /False or /' \
  "m4|$MAIL|app/mail_client.py|"'s/or "owner-only" in row or /or False or /' \
  "m5|$NAMING|app/parser.py|"'s/(live and live\["section"\] == "direction")/False/'; do
  IFS='|' read -r name id path program <<<"$triple"
  mutant "$name" lib/direction-page.sh "$program"
  release "$MUTANT" "$id"
  t_assert_eq 0 "$RC" "$name $id: release with the guard off [$OUT]"
  t_assert_eq "done" "$(step_of "$id")" "$name $id: the release step is recorded"
  land "$MUTANT" "$id"
  t_assert_eq 0 "$RC" "$name $id: merge with the guard off [$OUT]"
  t_assert_exit 0 on_main "$path"
done

# ---- M6: the merge gate refuses the unrecorded dependency --------------------------------------------------

land "$plugin" "$IMPORTS"
t_assert_eq 1 "$RC" "M6: merge [$OUT]"
t_assert_contains "$OUT" "$MERGE_REFUSAL"
t_assert_exit 1 on_main app/cache.py
mutant m6 bin/harness-merge 's/direction_ask check >&2/true/'
land "$MUTANT" "$IMPORTS"
t_assert_eq 0 "$RC" "M6: merge with the gate off [$OUT]"
t_assert_exit 0 on_main app/cache.py

# ---- M1: a loop that stops at a parked card takes no other card --------------------------------------------

scenario "$STORE=store-need" "$IMPORTS=imports-choice"
# shellcheck disable=SC2016 # a literal sed program: the dollar signs belong to the product source
mutant m1 lib/run-cards.sh 's/^\([[:space:]]*\)report "\$msg"$/\1report "$msg"; STOP_NOW=parked/'
night "$MUTANT"
t_assert_eq 0 "$NIGHT_RC" "M1: exit [$NIGHT_OUT]"
t_assert_eq 1 "$(launches "$STORE")" "M1: the first card was launched"
t_assert_eq blocked "$(board_of "$STORE")" "M1: the first card parked"
t_assert_exit 0 grep -qxF -- 'STOP lane 1: parked' "$(report_of "$FIRST_DAY")"
t_assert_eq 0 "$(launches "$IMPORTS")" "M1: the other card is never launched"

# ---- M2: a loop that takes blocked cards launches the parked card again ------------------------------------

scenario "$STORE=store-need"
night
t_assert_eq 1 "$(launches "$STORE")" "M2: launched once by the real loop"
t_assert_eq blocked "$(board_of "$STORE")" "M2: the card parked"
mutant m2 lib/run-cards.sh \
  's/new | planning | critique | implementation | testing) ;;/new | planning | critique | implementation | testing | blocked) ;;/'
night "$MUTANT"
t_assert_eq 0 "$NIGHT_RC" "M2: exit [$NIGHT_OUT]"
t_assert_eq 2 "$(launches "$STORE")" "M2: launched again without an answer"

# ---- M7: without the agent mark the choice is not listed as the agent's ------------------------------------

scenario "$IMPORTS=imports-choice"
mutant m7 lib/direction-page.sh 's/taker = "owner" if proof else "agent"/taker = "owner"/'
night "$MUTANT"
t_assert_eq 0 "$NIGHT_RC" "M7: exit [$NIGHT_OUT]"
report="$(report_of "$FIRST_DAY")"
t_assert_exit 0 grep -qF -- "DONE $IMPORTS: merged " "$report"
block="$(entry code-style import-order)"
t_assert_eq 1 "$(line_count "- record: code-style-$IMPORTS-import-order" "$block")" "M7: the entry reached main"
t_assert_eq 1 "$(line_count '- by: owner' "$block")" "M7: the mutation is what ran: [$block]"
t_assert_eq 0 "$(line_count '- by: agent' "$block")" "M7: no agent mark"
t_assert_exit 0 grep -qxF -- '## Direction (docs/direction)' "$report"
t_assert_eq 0 "$(grep -c '^- code-style#import-order:' "$report" || true)" "M7: the report does not list the choice"

# ---- K3: an answer without an option label proves nothing --------------------------------------------------

scenario "$STORE=store-need"
night
t_assert_eq 1 "$(launches "$STORE")" "K3: launched before the answer"
answer "$STORE" 'Something else'
t_assert_eq implementation "$(board_of "$STORE")" "K3: board status after the answer"
printf '%s\n' "$SECOND_EPOCH" >"$STATE/clock"
night
t_assert_eq 0 "$NIGHT_RC" "K3: exit [$NIGHT_OUT]"
t_assert_eq 2 "$(launches "$STORE")" "K3: the card is launched again"
t_assert_exit 0 grep -qF -- "$NEEDS_OWNER" "$STATE/scen/$STORE.release"
t_assert_exit 0 grep -qF -- "BLOCKED $STORE: $PARKED_GATE" "$(report_of "$SECOND_DAY")"
t_assert_exit 0 in_ref "$STORE" app/store.py
t_assert_exit 1 on_main app/store.py
t_assert_exit 1 git -C "$KIT_REPO" grep -qE -e '^### data-store$' main -- docs/direction

# no curl, wget or kit claude call was recorded
t_assert_exit 1 test -s "$KIT_CALLS"
t_summary
