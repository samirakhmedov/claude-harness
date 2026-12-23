#!/usr/bin/env bash
# Tests of the direction gates of plugins/harness/bin/harness-project: the citation findings of lint and
# readiness, the draft-page and open-point findings of readiness, its commit owner action, the commands that
# run no gate, and the refusal when the sibling harness-direction or a tool gives no usable result.
# Exit 0 when every assertion passes, 1 otherwise. A missing jq or git prints one DEFERRED line.
# It never touches the real checkout, home, board or run directory and makes no network or model call: the
# git projects and the plugin copy with planted faults live in scratch directories.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
. "$here/fixtures/direction/kit/kit.sh"

for tool in jq git; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    t_defer "direction project gates" "bash tools/tests/test-direction-project-gates.sh" "$tool"
    t_summary
  fi
done

unset HARNESS_PROJECT_MAX_CARDS
P="$root/plugins/harness/bin/harness-project"
STATE_BIN="$root/plugins/harness/bin/harness-state"
FX="$here/fixtures/direction/project-gates"
PAGES="$here/fixtures/direction/cite-check/pages"
ACTION='OWNER-ACTION: commit the direction pages under'
scratch="$(t_tmpdir)"
# The interpreter behind the old-python stub, resolved before any stub goes on PATH.
real_py="$(command -v python3)"

# Called directly: its exports must reach this shell.
kit_repo

# new_project: a fresh $KIT_REPO/.tasks/ABC-001-shop (in proj) from the fixtures, with no page under docs.
proj=""
new_project() {
  proj="${KIT_REPO:?}/.tasks/ABC-001-shop"
  rm -rf "$proj" "${KIT_REPO:?}/docs"
  mkdir -p "$proj/plan" "$proj/research"
  cp "$FX/decomposition.json" "$proj/plan/decomposition.json"
  cp "$FX/features.json" "$proj/features.json"
  cp "$FX/spec.md" "$proj/research/spec.md"
}

# page <name> [directory in the tree]: copies a cite-check page into the scratch tree.
page() {
  local d="$KIT_REPO/${2:-docs/direction}"
  mkdir -p "$d"
  cp "$PAGES/$1.md" "$d/$1.md"
}

# edit <jq arguments>: rewrites the decomposition copy.
edit() {
  jq "$@" "$proj/plan/decomposition.json" >"$scratch/decomposition.json"
  cp "$scratch/decomposition.json" "$proj/plan/decomposition.json"
}

# cite <entry>: the goal of the card store cites the entry of the page app.
cite() {
  # shellcheck disable=SC2016 # $g is a jq variable of the literal filter
  edit --arg g "Store the list (app#$1)." '(.cards[] | select(.id == "store") | .goal) = $g'
}

# run_on <PATH> <harness-project arguments>: RC, OUT (stdout) and ERR (stderr) of one call of $P.
RC=0
OUT=""
ERR=""
run_on() {
  local path="$1"
  shift
  RC=0
  OUT="$(env PATH="$path" "$P" "$@" 2>"$scratch/stderr")" || RC=$?
  ERR="$(cat "$scratch/stderr")"
}
run() { run_on "$PATH" "$@"; }
lint() { run lint --project-dir "$proj"; }
readiness() { run readiness --project-dir "$proj" "$@"; }

# has_line <line>: yes or no for a whole line of $OUT.
has_line() {
  if printf '%s\n' "$OUT" | grep -F -x -- "$1" >/dev/null; then echo yes; else echo no; fi
}
last_line() { printf '%s\n' "$OUT" | tail -n 1; }

# ---- no direction: both commands behave as before
new_project
lint
t_assert_eq 0 "$RC" "no direction: lint exit"
t_assert_eq "lint: 0 finding(s)" "$OUT" "no direction: lint output"
readiness
t_assert_eq 0 "$RC" "no direction: readiness exit"
t_assert_contains "$OUT" "CARD store READY" "no direction: the report is printed"
t_assert_not_contains "$OUT" "LINT cite" "no direction: readiness"
t_assert_not_contains "$OUT" "LINT draft-page" "no direction: readiness"
t_assert_not_contains "$OUT" "OWNER-ACTION:" "no direction: readiness"

# ---- drafts only: lint passes, readiness stops on the draft page
new_project
page draft
lint
t_assert_eq 0 "$RC" "drafts only: lint exit"
t_assert_eq "lint: 0 finding(s)" "$OUT" "drafts only: lint output"
for flag in "" --require-ready; do
  readiness ${flag:+"$flag"}
  t_assert_eq 1 "$RC" "drafts only: readiness $flag exit"
  t_assert_eq yes "$(has_line "LINT draft-page draft")" "drafts only: readiness $flag names the page"
  t_assert_not_contains "$OUT" "READINESS" "drafts only: readiness $flag prints no report"
  t_assert_not_contains "$OUT" "CARD " "drafts only: readiness $flag prints no card"
done

# ---- a page that is a draft at lint and approved later
new_project
mkdir -p "$KIT_REPO/docs/direction"
awk '$0 == "approval: approved" { print "approval: draft"; next } { print }' "$PAGES/app.md" \
  >"$KIT_REPO/docs/direction/app.md"
lint
t_assert_eq 0 "$RC" "draft app page: lint exit"
readiness
t_assert_eq 1 "$RC" "draft app page: readiness exit"
t_assert_eq yes "$(has_line "LINT draft-page app")" "draft app page: readiness names the page"

page app
lint
t_assert_eq 1 "$RC" "approved later: lint exit"
t_assert_contains "$OUT" "LINT cite store app:" "approved later: lint"
t_assert_not_contains "$OUT" "LINT cite notes" "approved later: lint spares the card outside the page"
t_assert_eq "lint: 1 finding(s)" "$(last_line)" "approved later: lint count"
readiness
t_assert_eq 1 "$RC" "approved later: readiness exit"
t_assert_contains "$OUT" "LINT cite store app:" "approved later: readiness"
t_assert_not_contains "$OUT" "LINT cite notes" "approved later: readiness spares the card outside the page"
t_assert_not_contains "$OUT" "LINT draft-page" "approved later: no draft is left"
t_assert_not_contains "$OUT" "READINESS" "approved later: no report"
t_assert_eq yes "$(has_line "$ACTION docs/direction")" "approved later: the uncommitted page is named with the findings"

# ---- one draft and one approved page
new_project
page draft
page app
readiness
t_assert_eq 1 "$RC" "draft and approved: readiness exit"
t_assert_eq yes "$(has_line "LINT draft-page draft")" "draft and approved: the draft page"
t_assert_contains "$OUT" "LINT cite store app:" "draft and approved: the citation"
t_assert_eq "lint: 2 finding(s)" "$(last_line)" "draft and approved: count"

# ---- the commit owner action follows the state of the page against HEAD
new_project
page app
cite app-shape
readiness
t_assert_eq 0 "$RC" "untracked page: readiness exit"
t_assert_eq yes "$(has_line "$ACTION docs/direction")" "untracked page: owner action"
git -C "$KIT_REPO" add docs
git -C "$KIT_REPO" commit -q -m pages
readiness
t_assert_eq 0 "$RC" "committed page: readiness exit"
t_assert_contains "$OUT" "CARD store READY" "committed page: the report is printed"
t_assert_not_contains "$OUT" "OWNER-ACTION:" "committed page: no owner action"
printf 'One more line.\n' >>"$KIT_REPO/docs/direction/app.md"
readiness
t_assert_eq 0 "$RC" "edited page: readiness exit"
t_assert_eq yes "$(has_line "$ACTION docs/direction")" "edited page: the owner action is back"

# ---- a configured pages directory names itself in the action
new_project
printf '{"pages_dir":"design/pages"}\n' >"$proj/flow-config.json"
page app design/pages
cite app-shape
readiness
t_assert_eq 0 "$RC" "configured directory: readiness exit"
t_assert_eq yes "$(has_line "$ACTION design/pages")" "configured directory: owner action"

# ---- a cited open ask point with nothing filed
new_project
page app
cite data-store
readiness
t_assert_eq 1 "$RC" "open point: readiness exit"
t_assert_contains "$OUT" "LINT open-point store app#data-store:" "open point: readiness"
t_assert_not_contains "$OUT" "READINESS" "open point: no report"
lint
t_assert_eq 0 "$RC" "open point: lint exit"
t_assert_eq "lint: 0 finding(s)" "$OUT" "open point: lint output"

# ---- the same project once the decision is filed
run decide add --project-dir "$proj" --id d1 --title "app#data-store: pick the store" --blocks store
t_assert_eq 0 "$RC" "filed decision: decide add exit"
t_assert_not_contains "$OUT$ERR" "LINT cite" "filed decision: decide add"
readiness
t_assert_eq 0 "$RC" "filed decision: readiness exit"
t_assert_contains "$OUT" "CARD store NEEDS-ANSWER" "filed decision: the citing card waits"
t_assert_contains "$OUT" "CARD notes READY" "filed decision: the other card is ready"

# ---- decide and materialize run no gate
new_project
page app
run decide add --project-dir "$proj" --id d1 --title "Pick the store" --blocks store
t_assert_eq 0 "$RC" "no gate: decide add exit"
t_assert_not_contains "$OUT$ERR" "LINT cite" "no gate: decide add"
"$STATE_BIN" init "$proj" --task-id ABC-001-shop --isolation in-place >/dev/null
"$STATE_BIN" set "$proj" "project.lane_prefix=" >/dev/null
run materialize --project-dir "$proj" --preview
t_assert_eq 0 "$RC" "no gate: materialize --preview exit"
t_assert_not_contains "$OUT$ERR" "LINT cite" "no gate: materialize --preview"
lint
t_assert_eq 1 "$RC" "no gate: lint of the same project exit"
t_assert_contains "$OUT" "LINT cite store app:" "no gate: lint of the same project"

# ---- a configured directory that is missing
new_project
printf '{"pages_dir":"no-such-dir"}\n' >"$proj/flow-config.json"
readiness
t_assert_eq 2 "$RC" "missing directory: readiness exit"
t_assert_contains "$ERR" "pages directory not found" "missing directory: readiness error"
t_assert_not_contains "$OUT" "READINESS" "missing directory: no report"
lint
t_assert_eq 2 "$RC" "missing directory: lint exit"
t_assert_contains "$ERR" "pages directory not found" "missing directory: lint error"
t_assert_not_contains "$OUT" "lint: 0 finding(s)" "missing directory: no clean result"

# ---- an old python3 matters only to a project with a direction
# A second repository: the page committed above stays at the merge base of the first one, which therefore
# keeps its direction.
first_repo="$KIT_REPO"
kit_repo
if [ "$KIT_REPO" != "$first_repo" ]; then t__pass; else t__fail "old python: no second repository"; fi
new_project
old="$scratch/py39"
mkdir -p "$old"
cat >"$old/python3" <<EOF
#!/bin/sh
if [ "\$1" = "-I" ] && [ "\$2" = "-c" ]; then
  case "\$3" in *version_info*) exit 1 ;; esac
fi
if [ "\$*" = "-I -V" ]; then echo 'Python 3.9.6'; exit 0; fi
exec '$real_py' "\$@"
EOF
chmod +x "$old/python3"
run_on "$old:$PATH" lint --project-dir "$proj"
t_assert_eq 0 "$RC" "old python, no direction: lint exit"
t_assert_eq "lint: 0 finding(s)" "$OUT" "old python, no direction: lint output"
run_on "$old:$PATH" readiness --project-dir "$proj"
t_assert_eq 0 "$RC" "old python, no direction: readiness exit"
t_assert_contains "$OUT" "CARD store READY" "old python, no direction: the report is printed"
page app
run_on "$old:$PATH" lint --project-dir "$proj"
t_assert_eq 2 "$RC" "old python, approved page: lint exit"
t_assert_contains "$ERR" "found 3.9.6" "old python, approved page: the refusal names the version"
t_assert_not_contains "$OUT" "lint: 0 finding(s)" "old python, approved page: no clean result"

# ---- planted faults of the sibling in a copied plugin
plug="$scratch/plugin"
mkdir -p "$plug/bin" "$plug/lib"
cp -p "$root/plugins/harness/bin/harness-project" "$root/plugins/harness/bin/harness-direction" "$plug/bin/"
cp -p "$root"/plugins/harness/lib/*.sh "$plug/lib/"
P="$plug/bin/harness-project"
new_project
lint
t_assert_eq 0 "$RC" "unchanged plugin copy: lint exit"
readiness
t_assert_eq 0 "$RC" "unchanged plugin copy: readiness exit"

# unusable <label>: both commands exit 2 and print no clean result.
unusable() {
  lint
  t_assert_eq 2 "$RC" "$1: lint exit"
  t_assert_contains "$ERR" "harness-direction" "$1: lint error names the sibling"
  t_assert_not_contains "$OUT" "lint: 0 finding(s)" "$1: lint prints no clean result"
  readiness
  t_assert_eq 2 "$RC" "$1: readiness exit"
  t_assert_contains "$ERR" "harness-direction" "$1: readiness error names the sibling"
  t_assert_not_contains "$OUT" "READINESS" "$1: readiness prints no report"
}

rm "$plug/bin/harness-direction"
unusable "sibling missing"
printf '#!/bin/sh\nexit 0\n' >"$plug/bin/harness-direction"
chmod +x "$plug/bin/harness-direction"
unusable "silent sibling"

# The line stays in variables and in the stub: printed, it would read as a deferral of this test.
relayed='DEFERRED (tool-absent:jq): harness-direction applicable'
printf '#!/bin/sh\necho "%s"\nexit 1\n' "$relayed" >"$plug/bin/harness-direction"
lint
t_assert_eq 1 "$RC" "relayed deferral: lint exit"
t_assert_eq "$relayed" "$OUT" "relayed deferral: lint output"
readiness
t_assert_eq 1 "$RC" "relayed deferral: readiness exit"
t_assert_eq "$relayed" "$OUT" "relayed deferral: readiness output"

t_summary
