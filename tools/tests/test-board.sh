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

# ---- usage
run "$B"
t_assert_eq 2 "$RC" "no command is a usage error"
run bd frobnicate
t_assert_eq 2 "$RC" "unknown command"
run "$B" --board-dir
t_assert_eq 2 "$RC" "--board-dir without a value"

t_summary
