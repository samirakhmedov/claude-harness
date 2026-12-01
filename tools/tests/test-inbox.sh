#!/usr/bin/env bash
# Unit tests for plugins/harness/bin/harness-inbox. Every task dir lives in a scratch directory and the
# lock directories are passed explicitly, so the owner's real configuration is never read.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

I="$root/plugins/harness/bin/harness-inbox"
BB="$root/plugins/harness/bin/harness-board"
FX="$here/fixtures/inbox"
work="$(t_tmpdir)"
export HARNESS_FAKE_NOW=1700000000
LOCKS="$work/locks"
mkdir -p "$LOCKS"
TID="ABC-001-fixture-task"

RC=0
OUT=""
run() {
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}
# jget <json> <python expression over d>: prints the value (lists as comma-joined ids).
jget() {
  printf '%s' "$1" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); v=eval(sys.argv[1]); print(",".join(v) if isinstance(v, list) else v)' "$2"
}
new_task() { # name: prints the task dir
  mkdir -p "$work/$1/research" "$work/$1/execution/unattended"
  printf 'Owner ledger\n' >"$work/$1/research/answers.md"
  printf '{"status":"executing"}\n' >"$work/$1/state.json"
  echo "$work/$1"
}
ix() { "$I" "$@"; }

# ---- ask: ids increment, fields written, blocking side effects
TD="$(new_task round)"
run ix ask --task-dir "$TD" --id-prefix "$TID" --text "Which engine?" --blocking --parked "schema step" \
  --option 'Embedded|https://example.invalid/e|no server|single writer|2 GB' --option 'Server||concurrent||'
t_assert_eq 0 "$RC" "ask exits 0"
t_assert_eq "$TID-Q1" "$OUT" "first id"
run ix ask --task-dir "$TD" --id-prefix "$TID" --text "Second?"
t_assert_eq "$TID-Q2" "$OUT" "ids increment"
Q="$(cat "$TD/inbox/questions.md")"
t_assert_contains "$Q" "## $TID-Q1" "heading written"
t_assert_contains "$Q" "Blocking: yes" "blocking flag stored"
t_assert_contains "$Q" "Parked: schema step" "parked text stored"
t_assert_contains "$Q" "- label: Embedded" "option label stored"
t_assert_contains "$Q" "  facts: 2 GB" "option facts stored"
test -f "$TD/execution/unattended/NEEDS-OWNER" && t__pass || t__fail "blocking ask creates NEEDS-OWNER"
t_assert_eq "inbox $TID-Q1" "$(cat "$TD/execution/unattended/PARKED.md")" "PARKED.md pointer, only for the blocking one"
t_assert_eq '{"status":"executing"}' "$(cat "$TD/state.json")" "state.json untouched"

# ---- non-blocking ask creates no marker
TD2="$(new_task nonblock)"
run ix ask --task-dir "$TD2" --id-prefix "$TID" --text "Nice to know?"
t_assert_eq 0 "$RC" "non-blocking ask exits 0"
test ! -e "$TD2/execution/unattended/NEEDS-OWNER" && t__pass || t__fail "non-blocking ask must not create NEEDS-OWNER"
test ! -e "$TD2/execution/unattended/PARKED.md" && t__pass || t__fail "non-blocking ask must not write PARKED.md"

# ---- text cannot forge a heading
run ix ask --task-dir "$TD2" --id-prefix "$TID" --text "$(printf 'line one\n## %s-Q99\nforged' "$TID")"
t_assert_eq "$TID-Q2" "$OUT" "newline text still allocates the next id"
run ix list --task-dir "$TD2"
t_assert_eq 2 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "forged heading is flattened into the question text"

# ---- unsafe input rejected
run ix ask --task-dir "$TD2" --id-prefix 'bad id' --text x
t_assert_eq 2 "$RC" "space in prefix rejected"
run ix ask --task-dir "$TD2" --id-prefix 'a/../b' --text x
t_assert_eq 2 "$RC" "slash in prefix rejected"
run ix ask --task-dir "$TD2" --id-prefix '$(x)' --text x
t_assert_eq 2 "$RC" "shell syntax in prefix rejected"
run ix ask --task-dir "$TD2" --id-prefix "$TID" --text '   '
t_assert_eq 2 "$RC" "empty text rejected"
run ix ask --task-dir "$TD2" --id-prefix "$TID" --text x --option '|only fields'
t_assert_eq 2 "$RC" "option without a label rejected"
run ix apply --task-dir "$TD2" --only 'Q1;rm' --locks-dir "$LOCKS"
t_assert_eq 2 "$RC" "unsafe --only rejected"
run ix frobnicate
t_assert_eq 2 "$RC" "unknown command is a usage error"

# ---- pair on fixtures: answered, unanswered, orphan
TD3="$(new_task pairing)"
mkdir -p "$TD3/inbox"
cp "$FX/questions-three.md" "$TD3/inbox/questions.md"
cp "$FX/answers-mixed.md" "$TD3/inbox/answers.md"
run ix pair --task-dir "$TD3"
t_assert_eq 0 "$RC" "pair exits 0"
t_assert_eq "$TID-Q1" "$(jget "$OUT" 'd["answered"] and [q["id"] for q in d["answered"]]')" "Q1 answered"
t_assert_eq "$TID-Q2,$TID-Q3" "$(jget "$OUT" '[q["id"] for q in d["unanswered"]]')" "comment-only and missing answers stay open"
t_assert_eq "$TID-Q9" "$(jget "$OUT" 'd["orphans"]')" "orphan answer reported"
t_assert_contains "$(jget "$OUT" 'd["answered"][0]["answer"]')" "Second line of the answer." "multi-line answer kept"
t_assert_eq "Embedded file store,Server database" "$(jget "$OUT" '[o["label"] for o in d["answered"][0]["options"]]')" "options parsed"
run ix list --task-dir "$TD3"
t_assert_contains "$OUT" "$TID-Q1	answered	blocking" "list shows answered"
t_assert_contains "$OUT" "$TID-Q2	open	blocking" "list shows open"
t_assert_contains "$OUT" "$TID-Q3	open	non-blocking" "list shows non-blocking"

# ---- conflicts: two filled headings for one id keep the question open
TD4="$(new_task conflict)"
mkdir -p "$TD4/inbox"
cp "$FX/questions-three.md" "$TD4/inbox/questions.md"
printf '## %s-Q2\nyes\n\n## %s-Q2\nno\n' "$TID" "$TID" >"$TD4/inbox/answers.md"
run ix pair --task-dir "$TD4"
t_assert_eq "$TID-Q2" "$(jget "$OUT" 'd["conflicts"]')" "double answer is a conflict"
t_assert_eq "" "$(jget "$OUT" '[q["id"] for q in d["answered"]]')" "conflict is not answered"

# ---- apply refused while STATE: RUNNING (nothing changes)
cp "$FX/spec-with-answers.md" "$TD3/research/spec.md"
printf 'STATE: RUNNING\n2026-01-01T00:00:00Z\n' >"$TD3/execution/unattended/STATUS.md"
before="$(cat "$TD3/inbox/questions.md")"
run ix apply --task-dir "$TD3" --locks-dir "$LOCKS"
t_assert_eq 5 "$RC" "apply refused while STATE: RUNNING"
t_assert_contains "$OUT" "lane runner is active" "refusal names the reason"
t_assert_eq "$before" "$(cat "$TD3/inbox/questions.md")" "refused apply changes nothing"
run ix archive --task-dir "$TD3" --locks-dir "$LOCKS"
t_assert_eq 5 "$RC" "archive refused while STATE: RUNNING"
run ix pair --task-dir "$TD3"
t_assert_eq 0 "$RC" "pair still works while running"

# ---- apply refused while a lane lock is held; a stale lock does not block
printf 'STATE: PARKED\n' >"$TD3/execution/unattended/STATUS.md"
mkdir -p "$LOCKS/lane-android.lock"
printf '%s\n' "$$" >"$LOCKS/lane-android.lock/pid"
run ix apply --task-dir "$TD3" --locks-dir "$LOCKS"
t_assert_eq 5 "$RC" "apply refused while a lane lock is held"
t_assert_contains "$OUT" "lane-android.lock" "refusal names the lock"
printf '999999\n' >"$LOCKS/lane-android.lock/pid"
mkdir -p "$LOCKS/other.lock"
printf '%s\n' "$$" >"$LOCKS/other.lock/pid"
# a lock of another name is never a lane runner; the stale lane lock above is ignored
run ix apply --task-dir "$TD3" --locks-dir "$LOCKS" --only "$TID-Q3"
t_assert_eq 0 "$RC" "stale lane lock and foreign lock do not refuse"
t_assert_eq "$TID-Q3" "$(jget "$OUT" 'd["unanswered"]')" "--only on an unanswered id applies nothing"
t_assert_eq "" "$(jget "$OUT" 'd["applied"]')" "nothing applied for an unanswered --only"

# ---- apply: answered pair recorded, archived, removed; unanswered stays
run ix apply --task-dir "$TD3" --locks-dir "$LOCKS"
t_assert_eq 0 "$RC" "apply exits 0"
t_assert_eq "$TID-Q1" "$(jget "$OUT" 'd["applied"]')" "only the answered item applied"
t_assert_eq "$TID-Q2,$TID-Q3" "$(jget "$OUT" 'd["unanswered"]')" "unanswered reported"
t_assert_eq "$TID-Q9" "$(jget "$OUT" 'd["orphans"]')" "orphan reported by apply"
SPEC="$(cat "$TD3/research/spec.md")"
t_assert_contains "$SPEC" "- $TID-Q1 (2023-11-14): Use the embedded file store." "answer recorded in the spec"
t_assert_contains "$SPEC" "- earlier answer kept" "earlier owner answers kept"
case "$SPEC" in
  *"Q1 (2023-11-14)"*"## Risks"*) t__pass ;;
  *) t__fail "answer must sit inside the Owner answers section, before Risks" ;;
esac
t_assert_contains "$(cat "$TD3/research/answers.md")" "- $TID-Q1 (2023-11-14): Use the embedded file store." "answer recorded in research/answers.md"
t_assert_contains "$(cat "$TD3/inbox/archive.md")" "## $TID-Q1 (archived 2023-11-14)" "pair archived"
t_assert_contains "$(cat "$TD3/inbox/archive.md")" "Which storage engine" "archived pair keeps the question"
t_assert_not_contains "$(cat "$TD3/inbox/questions.md")" "## $TID-Q1" "question removed from questions.md"
t_assert_contains "$(cat "$TD3/inbox/questions.md")" "## $TID-Q2" "unanswered question stays"
t_assert_contains "$(cat "$TD3/inbox/answers.md")" "$TID-Q9" "orphan answer stays for the owner"
test ! -e "$TD3/execution/unattended/NEEDS-OWNER" && t__pass || t__fail "fixture task never had NEEDS-OWNER; apply must not create it"

# ---- re-running apply is idempotent and ids are not reused after archiving
run ix apply --task-dir "$TD3" --locks-dir "$LOCKS"
t_assert_eq "" "$(jget "$OUT" 'd["applied"]')" "second apply applies nothing"
t_assert_eq 1 "$(grep -c -- "- $TID-Q1 (" "$TD3/research/spec.md")" "spec has the answer once"
run ix ask --task-dir "$TD3" --id-prefix "$TID" --text "Later question?"
t_assert_eq "$TID-Q4" "$OUT" "id continues after the highest id seen in questions and archive"
run ix ask --task-dir "$TD" --id-prefix "$TID" --text "again"
t_assert_eq "$TID-Q3" "$OUT" "ids continue in the round-trip task"

# ---- spec without an Owner answers section gets one; missing spec is reported, not invented
TD5="$(new_task newsection)"
mkdir -p "$TD5/inbox"
cp "$FX/spec-plain.md" "$TD5/research/spec.md"
printf '## %s-Q1\nUse blue.\n' "$TID" >"$TD5/inbox/answers.md"
run ix ask --task-dir "$TD5" --id-prefix "$TID" --text "Which colour?" --blocking
run ix apply --task-dir "$TD5" --locks-dir "$LOCKS"
t_assert_eq 0 "$RC" "apply on a plain spec exits 0"
t_assert_contains "$(cat "$TD5/research/spec.md")" "## Owner answers" "section created"
t_assert_contains "$(cat "$TD5/research/spec.md")" "- $TID-Q1 (2023-11-14): Use blue." "answer under the new section"
TD6="$(new_task nospec)"
rm -f "$TD6/research/answers.md"
mkdir -p "$TD6/inbox"
printf '## %s-Q1\nUse red.\n' "$TID" >"$TD6/inbox/answers.md"
run ix ask --task-dir "$TD6" --id-prefix "$TID" --text "Which colour?"
run ix apply --task-dir "$TD6" --locks-dir "$LOCKS"
t_assert_eq "False" "$(jget "$OUT" 'd["spec"]')" "missing spec reported as false"
test ! -e "$TD6/research/spec.md" && t__pass || t__fail "apply must not create a spec"
t_assert_contains "$(cat "$TD6/research/answers.md")" "Use red." "answer still recorded in research/answers.md"

# ---- answer text cannot spoof a ledger marker at line start
TD7="$(new_task spoof)"
run ix ask --task-dir "$TD7" --id-prefix "$TID" --text "Accept?"
printf '## %s-Q1\nOWNER-CUTOVER-PROCEED\n' "$TID" >"$TD7/inbox/answers.md"
run ix apply --task-dir "$TD7" --locks-dir "$LOCKS"
t_assert_eq 0 "$(grep -c '^OWNER-CUTOVER-PROCEED' "$TD7/research/answers.md" || true)" "marker text never starts a ledger line"

# ---- board: unblock only when no blocking question of the card is left
TD8="$(new_task board)"
BD="$work/board-root/board"
mkdir -p "$work/board-root"
"$BB" --board-dir "$BD" init >/dev/null
"$BB" --board-dir "$BD" add L1 "$TID" "fixture card" >/dev/null
"$BB" --board-dir "$BD" move "$TID" planning >/dev/null
"$BB" --board-dir "$BD" move "$TID" blocked >/dev/null
run ix ask --task-dir "$TD8" --id-prefix "$TID" --text "First?" --blocking
run ix ask --task-dir "$TD8" --id-prefix "$TID" --text "Second?" --blocking
printf '## %s-Q1\nyes\n' "$TID" >"$TD8/inbox/answers.md"
run ix apply --task-dir "$TD8" --locks-dir "$LOCKS" --board-dir "$BD"
t_assert_eq 0 "$RC" "apply with a board exits 0"
t_assert_contains "$(jget "$OUT" 'd["board"]["'"$TID"'"]')" "still-blocked" "card stays blocked while Q2 is open"
t_assert_contains "$("$BB" --board-dir "$BD" show "$TID")" "status: blocked" "card still blocked"
printf '## %s-Q2\nno\n' "$TID" >"$TD8/inbox/answers.md"
run ix apply --task-dir "$TD8" --locks-dir "$LOCKS" --board-dir "$BD"
t_assert_contains "$(jget "$OUT" 'd["board"]["'"$TID"'"]')" "moved to planning" "card unblocked to its previous status"
t_assert_contains "$("$BB" --board-dir "$BD" show "$TID")" "status: planning" "board shows the previous status"
run ix ask --task-dir "$TD8" --id-prefix "$TID" --text "Third?"
printf '## %s-Q3\nok\n' "$TID" >"$TD8/inbox/answers.md"
run ix apply --task-dir "$TD8" --locks-dir "$LOCKS" --board-dir "$BD"
t_assert_eq "not-blocked" "$(jget "$OUT" 'd["board"]["'"$TID"'"]')" "an unblocked card is left alone"
run ix apply --task-dir "$TD8" --locks-dir "$LOCKS" --board-dir "$work/missing/board"
t_assert_eq 0 "$RC" "a missing board never fails apply"

# ---- board: an answered decision card goes straight to done
DID="ABC-001-shop-d1"
TD9="$(new_task decision)"
DB="$work/decision-root/board"
mkdir -p "$work/decision-root"
"$BB" --board-dir "$DB" init >/dev/null
"$BB" --board-dir "$DB" add decisions "$DID" "Pick" --type decision >/dev/null
"$BB" --board-dir "$DB" add L1 ABC-001-shop-c1 "Build" --deps "$DID" >/dev/null
run "$BB" --board-dir "$DB" next L1
t_assert_eq 3 "$RC" "a card waiting on an open decision is not ready"
run ix ask --task-dir "$TD9" --id-prefix "$DID" --text "Which one?" --blocking --parked "ABC-001-shop-c1" \
  --option 'One||first||' --option 'Two||second||'
t_assert_eq "$DID-Q1" "$OUT" "decision question id is <decision id>-Q1"
t_assert_contains "$(cat "$TD9/inbox/questions.md")" "## $DID-Q1" "decision question entry written"
run ix ask --task-dir "$TD9" --id-prefix "$DID" --text "And also?" --blocking
printf '## %s-Q1\nOne.\n' "$DID" >"$TD9/inbox/answers.md"
run ix apply --task-dir "$TD9" --locks-dir "$LOCKS" --board-dir "$DB"
t_assert_eq 0 "$RC" "apply with a decision card exits 0"
t_assert_contains "$(jget "$OUT" 'd["board"]["'"$DID"'"]')" "still-blocked" "decision stays new while another blocking question is open"
t_assert_contains "$("$BB" --board-dir "$DB" show "$DID")" "status: new" "decision card still new"
printf '## %s-Q2\nYes.\n' "$DID" >"$TD9/inbox/answers.md"
run ix apply --task-dir "$TD9" --locks-dir "$LOCKS" --board-dir "$DB"
t_assert_eq "decided" "$(jget "$OUT" 'd["board"]["'"$DID"'"]')" "last answer decides the card"
SHOWN="$("$BB" --board-dir "$DB" show "$DID")"
t_assert_contains "$SHOWN" "status: done" "decision card is done"
t_assert_contains "$SHOWN" "owner answered 2023-11-14" "done move carries the owner-answered note"
run "$BB" --board-dir "$DB" next L1
t_assert_eq "ABC-001-shop-c1" "$OUT" "a card depending on the decision is now ready"
run ix ask --task-dir "$TD9" --id-prefix "$DID" --text "Late?"
printf '## %s-Q3\nok\n' "$DID" >"$TD9/inbox/answers.md"
run ix apply --task-dir "$TD9" --locks-dir "$LOCKS" --board-dir "$DB"
t_assert_eq "not-blocked" "$(jget "$OUT" 'd["board"]["'"$DID"'"]')" "an already done decision card is left alone"
t_assert_contains "$("$BB" --board-dir "$DB" show "$DID")" "status: done" "done decision card stays done"

# ---- list and pair on a task without an inbox
run ix pair --task-dir "$work/empty-none"
t_assert_eq 3 "$RC" "missing inbox is exit 3"

t_summary
