#!/usr/bin/env bash
# Unit tests for plugins/harness/bin/harness-board. Every board lives in a scratch directory.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

B="$root/plugins/harness/bin/harness-board"
work="$(t_tmpdir)"
export HARNESS_FAKE_NOW=1700000000

RC=0
OUT=""
run() {
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}
# bd <args...>: harness-board against the current scratch board.
bd() { "$B" --board-dir "$BD" "$@"; }

new_board() {
  BD="$work/$1/board"
  mkdir -p "$work/$1"
  bd init >/dev/null
}

# step_to <ID> <status...>: moves a card through the given statuses in order.
step_to() {
  local id="$1" s
  shift
  for s in "$@"; do bd move "$id" "$s" >/dev/null; done
}

# ---- uninitialised board is refused
BD="$work/none/board"
mkdir -p "$work/none"
run bd add L1 A-1 "first"
t_assert_eq 1 "$RC" "add before init refused"
t_assert_contains "$OUT" "harness-board init" "refusal names the fix"
run bd next
t_assert_eq 1 "$RC" "next before init refused"
t_assert_eq 0 "$(find "$work/none" -type f | wc -l | tr -d ' ')" "nothing created before init"

# ---- init is idempotent and renders
new_board init
test -d "$BD/cards" && t__pass || t__fail "init creates cards/"
test -f "$BD/BOARD.md" && t__pass || t__fail "init writes BOARD.md"
t_assert_exit 0 bd init
t_assert_contains "$(cat "$BD/BOARD.md")" "No cards yet." "empty board rendering"

# ---- default board root comes from harness-root
mkdir -p "$work/proj"
RC=0
OUT="$(HARNESS_PROJECT_ROOT="$work/proj" "$B" init 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "init with the default root"
test -d "$work/proj/board/cards" && t__pass || t__fail "default root is <project>/board"
RC=0
OUT="$(HARNESS_BOARD_DIR="$work/envboard" "$B" init 2>&1)" || RC=$?
test -d "$work/envboard/cards" && t__pass || t__fail "HARNESS_BOARD_DIR is honoured"

# ---- add, show, list
new_board basic
run bd add Lane1 T-1 "First task: with colon" --module M1 --deps "" --type task
t_assert_eq 0 "$RC" "add"
t_assert_eq "added Lane1/T-1" "$OUT" "add output"
card="$BD/cards/T-1.md"
test -f "$card" && t__pass || t__fail "card file is cards/<ID>.md"
shown="$(bd show T-1)"
t_assert_contains "$shown" "id: T-1" "front matter id"
t_assert_contains "$shown" "title: First task: with colon" "front matter title"
t_assert_contains "$shown" "type: task" "front matter type"
t_assert_contains "$shown" "module: M1" "front matter module"
t_assert_contains "$shown" "status: new" "front matter status"
t_assert_contains "$shown" "prev: " "front matter prev"
t_assert_contains "$shown" "deps: " "front matter deps"
t_assert_contains "$shown" "created" "log line"
run bd add Lane1 T-1 "again"
t_assert_eq 1 "$RC" "duplicate id refused"
run bd add Lane2 T-1 "again in another lane"
t_assert_eq 1 "$RC" "ids are unique across lanes"
run bd add Lane1 T-2 "bad type" --type epic
t_assert_eq 2 "$RC" "unknown type refused"
run bd add Lane1 T-2 "bad option" --colour red
t_assert_eq 2 "$RC" "unknown option refused"
run bd add Lane1 T-2 "bad dep" --deps "T-1,../x"
t_assert_eq 2 "$RC" "unsafe dep id refused"
run bd add Lane1 T-2 "self" --deps T-2
t_assert_eq 2 "$RC" "self dependency refused"
run bd add Lane1 T-2 "bad module" --module 'a/b'
t_assert_eq 2 "$RC" "unsafe module refused"
run bd add Lane1 T-2 ""
t_assert_eq 2 "$RC" "empty title refused"
run bd show NOPE-9
t_assert_eq 1 "$RC" "show of a missing card"
bd add Lane1 T-2 "second" >/dev/null
bd add Lane2 U-1 "other lane" >/dev/null
t_assert_eq 3 "$(bd list | wc -l | tr -d ' ')" "list shows every card"
t_assert_eq 2 "$(bd list Lane1 | wc -l | tr -d ' ')" "list lane filter"
t_assert_contains "$(bd list Lane2)" "U-1" "list lane content"

# ---- unsafe ids rejected, nothing written outside the board
new_board unsafe
for bad in 'a/b' '../x' 'a b' 'a;b' '$(x)' 'a`b`' '.hidden' '-lead' 'a|b' 'ä' '' '*'; do
  run bd add L1 "$bad" "title"
  t_assert_eq 2 "$RC" "unsafe id [$bad] rejected"
done
run bd add 'bad lane' OK-1 "title"
t_assert_eq 2 "$RC" "unsafe lane rejected"
run bd add '../up' OK-1 "title"
t_assert_eq 2 "$RC" "path lane rejected"
run bd move 'a/b' done
t_assert_eq 2 "$RC" "unsafe id on move rejected"
run bd show '../../etc/passwd'
t_assert_eq 2 "$RC" "unsafe id on show rejected"
t_assert_eq 0 "$(find "$BD/cards" -type f | wc -l | tr -d ' ')" "no card written for unsafe ids"
t_assert_eq 0 "$(find "$work/unsafe" -type f ! -path "$BD/*" | wc -l | tr -d ' ')" "nothing written outside the board"
run bd add L1 Fine.id_1-x "title"
t_assert_eq 0 "$RC" "safe id with dot, underscore and dash accepted"

# ---- move: validation and transitions
new_board moves
bd add L1 M-1 "mover" >/dev/null
run bd move M-1 wip
t_assert_eq 2 "$RC" "unknown status rejected"
t_assert_contains "$OUT" "unknown status" "unknown status message"
t_assert_contains "$(bd show M-1)" "status: new" "status unchanged after rejection"
run bd move M-1 testing
t_assert_eq 1 "$RC" "skipping a status refused"
run bd move M-1 new
t_assert_eq 1 "$RC" "moving to the same status refused"
run bd move M-1 planning --note "start planning"
t_assert_eq 0 "$RC" "forward one step"
t_assert_eq "M-1: new -> planning" "$OUT" "move output"
t_assert_contains "$(bd show M-1)" "new -> planning: start planning" "note lands in the log"
step_to M-1 critique implementation
run bd move M-1 planning --note "rework"
t_assert_eq 0 "$RC" "step back to an earlier status"
step_to M-1 critique implementation testing done
t_assert_contains "$(bd show M-1)" "status: done" "card reaches done"
run bd move M-1 blocked
t_assert_eq 1 "$RC" "a done card cannot be blocked"
run bd move M-1 testing
t_assert_eq 0 "$RC" "a done card can be reopened by a step back"

# ---- blocked remembers prev
new_board blocked
bd add L1 K-1 "blockable" >/dev/null
step_to K-1 planning critique
run bd move K-1 blocked --note "needs owner"
t_assert_eq 0 "$RC" "block from critique"
shown="$(bd show K-1)"
t_assert_contains "$shown" "status: blocked" "blocked status stored"
t_assert_contains "$shown" "prev: critique" "prev remembered"
run bd move K-1 blocked
t_assert_eq 1 "$RC" "blocking a blocked card refused"
run bd move K-1 implementation
t_assert_eq 1 "$RC" "unblocking to a status other than prev refused"
t_assert_contains "$OUT" "critique" "refusal names prev"
run bd move K-1 planning
t_assert_eq 1 "$RC" "unblocking backwards refused as well"
run bd move K-1 critique --note "answered"
t_assert_eq 0 "$RC" "unblock to prev"
shown="$(bd show K-1)"
t_assert_contains "$shown" "status: critique" "status restored"
t_assert_contains "$shown" "prev: " "prev field kept"
t_assert_not_contains "$shown" "prev: critique" "prev cleared after unblock"
t_assert_eq "" "$(bd next K-9 2>/dev/null || true)" "next on an unknown lane prints nothing"

# ---- deps gate forward moves and next
new_board deps
bd add L1 D-1 "dependency" >/dev/null
bd add L1 D-2 "dependent" --deps D-1 >/dev/null
run bd move D-2 planning
t_assert_eq 1 "$RC" "forward move with unfinished deps refused"
t_assert_contains "$OUT" "unfinished deps" "deps message"
bd add L1 D-3 "dangling" --deps GHOST-1 >/dev/null
run bd move D-3 planning
t_assert_eq 1 "$RC" "a dep that does not exist is not done"
run bd next L1
t_assert_eq 0 "$RC" "next with a ready card"
t_assert_eq D-1 "$OUT" "only the card with no open deps is ready"
step_to D-1 planning critique implementation testing done
run bd move D-2 planning
t_assert_eq 0 "$RC" "forward move allowed once deps are done"

# ---- next ordering: furthest along, bugs before tasks, ID order
new_board order
bd add L1 B-task "task new" >/dev/null
bd add L1 A-task "task new earlier id" >/dev/null
bd add L1 C-bug "bug new" --type bug >/dev/null
run bd next
t_assert_eq C-bug "$OUT" "bug before tasks at the same status"
bd add L1 Z-rework "rework new" --type rework >/dev/null
bd move C-bug blocked >/dev/null
run bd next
t_assert_eq A-task "$OUT" "ID order among equals (blocked bug skipped, rework is no bug)"
step_to Z-rework planning
run bd next
t_assert_eq Z-rework "$OUT" "furthest along beats bugs and IDs"
step_to Z-rework critique implementation testing
run bd next
t_assert_eq Z-rework "$OUT" "testing is still picked before new cards"
bd add L1 Y-bug "bug at planning" --type bug >/dev/null
step_to Y-bug planning critique implementation testing
run bd next
t_assert_eq Y-bug "$OUT" "bug before task at the same advanced status"
step_to Y-bug done
step_to Z-rework done
bd move C-bug new >/dev/null
run bd next
t_assert_eq C-bug "$OUT" "unblocked bug is picked again"
step_to C-bug planning critique implementation testing done
step_to A-task planning critique implementation testing done
step_to B-task planning critique implementation testing done
RC=0
OUT="$("$B" --board-dir "$BD" next 2>/dev/null)" || RC=$?
t_assert_eq 3 "$RC" "next exits 3 when everything is done"
t_assert_eq "" "$OUT" "next prints nothing when none"

# ---- next: lane filter, blocked, modules
new_board lanes
bd add Alpha A-1 "alpha one" >/dev/null
bd add Beta B-1 "beta one" >/dev/null
bd module Mod-1 "a module" >/dev/null
run bd next Alpha
t_assert_eq A-1 "$OUT" "lane filter Alpha"
run bd next Beta
t_assert_eq B-1 "$OUT" "lane filter Beta"
RC=0
OUT="$("$B" --board-dir "$BD" next Gamma 2>/dev/null)" || RC=$?
t_assert_eq 3 "$RC" "empty lane exits 3"
t_assert_eq "" "$OUT" "empty lane prints nothing"
bd move A-1 blocked >/dev/null
RC=0
OUT="$("$B" --board-dir "$BD" next Alpha 2>/dev/null)" || RC=$?
t_assert_eq 3 "$RC" "a blocked card is never next"
t_assert_contains "$(bd list)" "_modules" "module listed in its own lane"
run bd next
t_assert_eq B-1 "$OUT" "modules are never picked"
run bd move Mod-1 critique
t_assert_eq 1 "$RC" "module flow has no critique"
run bd move Mod-1 planning
t_assert_eq 0 "$RC" "module flow forward"
run bd module Mod-2 "needs mod 1" --deps Mod-1
t_assert_eq 0 "$RC" "module with deps"
run bd next Alpha extra
t_assert_eq 2 "$RC" "next with two lanes is a usage error"

# ---- render
new_board render
bd add Alpha R-1 "pipe | title" >/dev/null
bd add Alpha R-2 "waiting card" --deps R-1 >/dev/null
bd add Beta R-3 "other lane" >/dev/null
bd module Mod-9 "module card" >/dev/null
step_to R-1 planning
run bd render
t_assert_eq 0 "$RC" "render"
t_assert_eq "$BD/BOARD.md" "$OUT" "render prints the file path"
md="$(cat "$BD/BOARD.md")"
t_assert_contains "$md" "# Board (2023-11-14 22:13)" "render header uses the fake clock"
t_assert_contains "$md" "## Lane: Alpha" "lane section"
t_assert_contains "$md" "## Lane: Beta" "second lane section"
t_assert_contains "$md" "## Modules" "modules section"
t_assert_contains "$md" "| new | planning | critique | implementation | testing | done | blocked |" "card columns"
t_assert_contains "$md" "R-2 waiting card (waits)" "unready card marked"
t_assert_contains "$md" 'R-1 pipe \| title' "pipe escaped in a cell"
t_assert_not_contains "$md" "R-3 other lane (waits)" "ready card not marked"

# ---- malformed card files are skipped, not trusted
new_board corrupt
bd add L1 G-1 "good" >/dev/null
printf 'not a card\n' >"$BD/cards/X-1.md"
printf -- '---\nid: Y-1\ntitle: t\ntype: task\nmodule:\nstatus: bogus\nprev:\ndeps:\nlane: L1\n---\n' >"$BD/cards/Y-1.md"
printf -- '---\nid: other\ntitle: t\ntype: task\nmodule:\nstatus: new\nprev:\ndeps:\nlane: L1\n---\n' >"$BD/cards/Z-1.md"
run bd next
t_assert_contains "$OUT" "G-1" "good card still picked"
t_assert_contains "$OUT" "skipping malformed card X-1.md" "bad file reported"
t_assert_contains "$OUT" "skipping malformed card Y-1.md" "bad status reported"
t_assert_contains "$OUT" "skipping malformed card Z-1.md" "id/file mismatch reported"
run bd show Y-1
t_assert_eq 1 "$RC" "a malformed card cannot be shown"

# ---- --set: extra front matter keys
new_board setkeys
run bd add L1 S-1 "with extras" --set project=shop --set decomp=api-users --set area=src/api
t_assert_eq 0 "$RC" "add with repeated --set"
shown="$(bd show S-1)"
t_assert_contains "$shown" "project: shop" "first --set key shown"
t_assert_contains "$shown" "decomp: api-users" "second --set key shown"
t_assert_contains "$shown" "area: src/api" "third --set key shown"
fm="$(sed -n '2,/^---$/p' "$BD/cards/S-1.md")"
t_assert_eq "id title type module status prev deps lane area decomp project" \
  "$(printf '%s\n' "$fm" | sed -n 's/^\([a-z_]*\):.*/\1/p' | tr '\n' ' ' | sed 's/ $//')" \
  "standard keys first, extra keys sorted"
run bd move S-1 planning
t_assert_eq 0 "$RC" "a card with extra keys moves"
t_assert_contains "$(bd show S-1)" "project: shop" "extra keys survive a move"
run bd list
t_assert_contains "$OUT" "S-1" "a card with extra keys survives load_cards"
t_assert_not_contains "$OUT" "skipping malformed" "extra keys do not make a card malformed"
run bd add L1 S-2 "value with equals" --set note=a=b
t_assert_eq 0 "$RC" "value may contain ="
t_assert_contains "$(bd show S-2)" "note: a=b" "split at the first ="
cards_before="$(find "$BD/cards" -type f | wc -l | tr -d ' ')"
for bad in id title type module status prev deps lane; do
  run bd add L1 S-3 "reserved" --set "$bad=x"
  t_assert_eq 2 "$RC" "reserved --set key [$bad] refused"
done
run bd add L1 S-3 "long key" --set "a23456789012345678901234567890123=x"
t_assert_eq 2 "$RC" "key over 32 characters refused"
run bd add L1 S-3 "max key" --set "a2345678901234567890123456789012=x"
t_assert_eq 0 "$RC" "key of 32 characters accepted"
bad_cards="$(find "$BD/cards" -type f | wc -l | tr -d ' ')"
t_assert_eq $((cards_before + 1)) "$bad_cards" "only the 32 character key made a card"
run bd add L1 S-4 "repeat" --set k=1 --set k=2
t_assert_eq 2 "$RC" "repeated key refused"
for bad in 'Upper=x' '1abc=x' 'a-b=x' 'a b=x' '=x' 'a.b=x' 'noequals' '../x=y'; do
  run bd add L1 S-4 "unsafe key" --set "$bad"
  t_assert_eq 2 "$RC" "unsafe --set [$bad] refused"
done
run bd add L1 S-4 "blank" --set "k="
t_assert_eq 2 "$RC" "empty value refused"
run bd add L1 S-4 "blank" --set "k=   "
t_assert_eq 2 "$RC" "blank value refused"
run bd add L1 S-4 "newline" --set "k=$(printf 'a\nstatus: done')"
t_assert_eq 2 "$RC" "newline in value refused"
run bd add L1 S-4 "control" --set "k=$(printf 'a\001b')"
t_assert_eq 2 "$RC" "control character in value refused"
run bd add L1 S-4 "tab" --set "k=$(printf 'a\tb')"
t_assert_eq 2 "$RC" "tab in value refused"
long="$(head -c 1001 /dev/zero | tr '\0' 'v')"
run bd add L1 S-4 "long value" --set "k=$long"
t_assert_eq 2 "$RC" "value over 1000 characters refused"
long="$(head -c 1000 /dev/zero | tr '\0' 'v')"
run bd add L1 S-5 "max value" --set "k=$long"
t_assert_eq 0 "$RC" "value of 1000 characters accepted"
run bd add L1 S-4 "dangling" --set
t_assert_eq 2 "$RC" "--set without a value is a usage error"
test -f "$BD/cards/S-4.md" && t__fail "a refused add left a card file" || t__pass
t_assert_eq $((cards_before + 2)) "$(find "$BD/cards" -type f | wc -l | tr -d ' ')" "refusals created no card file"
run bd add L1 S-6 "bad option" --colour red --set k=v
t_assert_eq 2 "$RC" "unknown option still refused next to --set"

# ---- --body-file
new_board bodies
printf 'Build the thing.\n\n- one\n- two\nstatus: done\n' >"$work/body.md"
run bd add L1 BF-1 "with body" --body-file "$work/body.md" --set project=shop
t_assert_eq 0 "$RC" "add with --body-file"
shown="$(bd show BF-1)"
t_assert_contains "$shown" "Build the thing." "body text shown"
t_assert_contains "$shown" "- two" "body list shown"
t_assert_not_contains "$shown" "## Goal" "body replaces the default text"
t_assert_eq 1 "$(printf '%s\n' "$shown" | grep -c '^## Log$')" "exactly one ## Log section"
t_assert_eq 1 "$(printf '%s\n' "$shown" | grep -c '^status: new$')" "a body line status: done leaves one status: new line"
t_assert_contains "$shown" "created" "board appends its own log entry"
last_log="$(printf '%s\n' "$shown" | tail -n 2)"
t_assert_contains "$last_log" "## Log" "log header sits right above the entry"
t_assert_eq "$(printf '%s\n' "$shown" | grep -n '^## Log$' | cut -d: -f1)" \
  "$(( $(printf '%s\n' "$shown" | wc -l | tr -d ' ') - 1 ))" "## Log is the last section"
t_assert_eq "BF-1" "$(bd next)" "a card with a body is an ordinary card for next"
run bd move BF-1 planning
t_assert_eq 0 "$RC" "a card with a body moves"
t_assert_eq 1 "$(bd show BF-1 | grep -c '^status: planning$')" "status changed once in the front matter"
t_assert_contains "$(bd show BF-1)" "Build the thing." "body survives a move"
cards_before="$(find "$BD/cards" -type f | wc -l | tr -d ' ')"
run bd add L1 BF-2 "missing" --body-file "$work/does-not-exist.md"
t_assert_eq 2 "$RC" "missing body file refused"
run bd add L1 BF-2 "a directory" --body-file "$work"
t_assert_eq 2 "$RC" "a directory as body file refused"
printf 'text\n## Log\n- injected\n' >"$work/log.md"
run bd add L1 BF-2 "log line" --body-file "$work/log.md"
t_assert_eq 2 "$RC" "body with a ## Log line refused"
printf 'text\n## Logbook\nmore\n' >"$work/logbook.md"
run bd add L1 BF-2 "logbook line" --body-file "$work/logbook.md"
t_assert_eq 2 "$RC" "body with a ## Logbook line refused"
printf '## Log\n' >"$work/log-first.md"
run bd add L1 BF-2 "log first line" --body-file "$work/log-first.md"
t_assert_eq 2 "$RC" "body whose first line is ## Log refused"
printf 'ab\0cd\n' >"$work/nul.md"
run bd add L1 BF-2 "nul" --body-file "$work/nul.md"
t_assert_eq 2 "$RC" "body with a NUL byte refused"
printf 'bad \377\376 bytes\n' >"$work/latin.md"
run bd add L1 BF-2 "not utf-8" --body-file "$work/latin.md"
t_assert_eq 2 "$RC" "body that is not UTF-8 refused"
head -c 65537 /dev/zero | tr '\0' 'a' >"$work/big.md"
run bd add L1 BF-2 "too big" --body-file "$work/big.md"
t_assert_eq 2 "$RC" "body over 64 KiB refused"
head -c 65536 /dev/zero | tr '\0' 'a' >"$work/max.md"
run bd add L1 BF-3 "max size" --body-file "$work/max.md"
t_assert_eq 0 "$RC" "body of exactly 64 KiB accepted"
t_assert_eq $((cards_before + 1)) "$(find "$BD/cards" -type f | wc -l | tr -d ' ')" "refused bodies created no card file"
test -f "$BD/cards/BF-2.md" && t__fail "a refused body left a card file" || t__pass
run bd add L1 BF-4 "dangling" --body-file
t_assert_eq 2 "$RC" "--body-file without a value is a usage error"

# ---- both flags on module
new_board modflags
printf 'Module goal text.\n' >"$work/mod.md"
run bd module Mod-1 "a module" --set project=shop --body-file "$work/mod.md" --deps ""
t_assert_eq 0 "$RC" "module with --set and --body-file"
shown="$(bd show Mod-1)"
t_assert_contains "$shown" "project: shop" "module extra key shown"
t_assert_contains "$shown" "Module goal text." "module body shown"
t_assert_contains "$shown" "type: module" "module type unchanged"
run bd module Mod-2 "bad" --set status=done
t_assert_eq 2 "$RC" "module refuses a reserved key"
run bd module Mod-2 "bad" --body-file "$work/log.md"
t_assert_eq 2 "$RC" "module refuses a ## Log body"
run bd module Mod-2 "bad" --colour red
t_assert_eq 2 "$RC" "module still refuses an unknown option"
test -f "$BD/cards/Mod-2.md" && t__fail "a refused module left a card file" || t__pass

# ---- decision cards
new_board decisions
run bd add L1 DC-1 "pick a database" --type decision
t_assert_eq 0 "$RC" "--type decision accepted"
t_assert_contains "$(bd show DC-1)" "type: decision" "decision type stored"
run bd add L1 X-1 "bad type" --type epic
t_assert_eq 2 "$RC" "--type epic still refused"
run bd add L1 X-1 "bad option" --colour red
t_assert_eq 2 "$RC" "--colour still refused"
run bd move DC-1 done --note "owner answered"
t_assert_eq 0 "$RC" "decision goes new -> done in one move"
t_assert_eq "DC-1: new -> done" "$OUT" "decision move output"
t_assert_contains "$(bd show DC-1)" "status: done" "decision is done"
bd add L1 TK-1 "plain task" >/dev/null
run bd move TK-1 done
t_assert_eq 1 "$RC" "a task card still refuses new -> done"
run bd move DC-1 planning
t_assert_eq 1 "$RC" "a decision has no planning status"
run bd move DC-1 new
t_assert_eq 0 "$RC" "a done decision can be reopened"
run bd move DC-1 blocked
t_assert_eq 0 "$RC" "a decision can be blocked"
run bd move DC-1 new
t_assert_eq 0 "$RC" "a blocked decision returns to prev"
run bd move DC-1 done
t_assert_eq 0 "$RC" "decision done after unblock"

# ---- next never returns a decision card
new_board decnext
bd add L1 DN-1 "only a decision" --type decision >/dev/null
RC=0
OUT="$("$B" --board-dir "$BD" next 2>/dev/null)" || RC=$?
t_assert_eq 3 "$RC" "next exits 3 with only a ready decision card"
t_assert_eq "" "$OUT" "next prints nothing for a decision card"
RC=0
OUT="$("$B" --board-dir "$BD" next L1 2>/dev/null)" || RC=$?
t_assert_eq 3 "$RC" "next <lane> exits 3 with only a ready decision card"
t_assert_eq "" "$OUT" "next <lane> prints nothing for a decision card"
bd add L1 DN-2 "a task" >/dev/null
t_assert_eq DN-2 "$(bd next)" "next skips the decision and returns the task"
t_assert_eq DN-2 "$(bd next L1)" "next <lane> skips the decision and returns the task"

# ---- a card depending on an open decision waits
new_board decwaits
bd add L1 DW-1 "choice" --type decision >/dev/null
bd add L1 DW-2 "depends on the choice" --deps DW-1 >/dev/null
run bd move DW-2 planning
t_assert_eq 1 "$RC" "a card with an open decision dep cannot move forward"
t_assert_contains "$OUT" "unfinished deps" "refusal names the deps"
RC=0
OUT="$("$B" --board-dir "$BD" next 2>/dev/null)" || RC=$?
t_assert_eq 3 "$RC" "the dependent card is unready, the decision is never next"
bd render >/dev/null
md="$(cat "$BD/BOARD.md")"
t_assert_contains "$md" "DW-2 depends on the choice (waits)" "dependent card rendered with (waits)"
t_assert_contains "$md" "DW-1 choice" "decision card is rendered in its lane"
bd move DW-1 done --note "owner answered" >/dev/null
t_assert_eq DW-2 "$(bd next)" "dependent card is next once the decision is done"
run bd move DW-2 planning
t_assert_eq 0 "$RC" "dependent card moves once the decision is done"
bd render >/dev/null
t_assert_not_contains "$(cat "$BD/BOARD.md")" "(waits)" "no waits marker after the decision is done"

# ---- list column order is unchanged
new_board listcols
bd add Lane9 LC-1 "column check" --type decision --set project=shop >/dev/null
t_assert_eq "Lane9      LC-1           new             column check" "$(bd list)" "list columns: lane id status title"

# ---- front matter cannot be forged through a body or a value
new_board forge
printf 'Goal text\nstatus: done\n---\nid: other\n' >"$work/forge.md"
run bd add L1 FG-1 "forged body" --body-file "$work/forge.md"
t_assert_eq 0 "$RC" "a body with front-matter lookalikes is accepted as text"
t_assert_eq 1 "$(sed -n '2,/^---$/p' "$BD/cards/FG-1.md" | grep -c '^status: ')" "front matter has a single status line before the body"
t_assert_eq 1 "$(sed -n '2,/^---$/p' "$BD/cards/FG-1.md" | grep -c '^status: new$')" "that status line is status: new"
t_assert_eq 1 "$(bd list | grep -c 'FG-1')" "the forged body does not duplicate the card"
t_assert_eq "new" "$(bd list | awk '$2 == "FG-1" { print $3 }')" "the card is still new"

# ---- usage
run "$B"
t_assert_eq 2 "$RC" "no command is a usage error"
run bd frobnicate
t_assert_eq 2 "$RC" "unknown command"
run "$B" --board-dir
t_assert_eq 2 "$RC" "--board-dir without a value"

t_summary
