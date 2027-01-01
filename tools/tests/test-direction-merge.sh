#!/usr/bin/env bash
# Test of bin/harness-merge in a project with direction pages: the refusal of uncommitted page files, the page merge
# by entry during the rebase, the direction check after it, the planted-link refusals, strict card mode with a
# swapped <worktree>/.git and the night runner. Everything happens in scratch repositories.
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

unset HARNESS_MAIN_BRANCH HARNESS_PRE_VERIFY_CMD HARNESS_MERGE_INNER HARNESS_MERGE_LOCK_TIMEOUT \
  HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
export HARNESS_LOCK_POLL=0.1 HARNESS_LOCK_WARN=0

PBIN="$root/plugins/harness/bin"
MERGE="$PBIN/harness-merge"
DIRECTION="$PBIN/harness-direction"
FX="$here/fixtures/direction/merge"
NOT_APPLICABLE='direction-check: not applicable (no approved page)'
ATTRIBUTES='docs/direction/*.md merge=harness-page'
scratch="$(t_tmpdir)"
printf '%s\n' "$ATTRIBUTES" >"$scratch/attributes.want"

# ---------------------------------------------------------------- helpers

# L is the label of the running case; every assertion message starts with it.
L="" TD="" WT="" MRC=0 MOUT="" MPATH=""

# new_repo [fixture...]: a scratch project whose main holds the named pages.
new_repo() {
  local f
  kit_repo
  [ $# -gt 0 ] || return 0
  mkdir -p "$KIT_REPO/docs/direction"
  for f in "$@"; do cp "$FX/$f" "$KIT_REPO/docs/direction/$f"; done
  git -C "$KIT_REPO" add docs
  git -C "$KIT_REPO" commit -q -m pages
}

# mktask ID: task directory, branch and worktree of the scratch project; sets TD and WT.
mktask() {
  TD="$KIT_REPO/.tasks/$1"
  WT="$KIT_REPO/.worktrees/$1"
  mkdir -p "$TD"
  git -C "$KIT_REPO" worktree add -q -b "$1" "$WT"
  "$PBIN/harness-state" init "$TD" --task-id "$1" --isolation worktree --branch "$1" --worktree "$WT" >/dev/null
}

# commit_in DIR FILE TEXT: writes one line into a file and commits it.
commit_in() {
  mkdir -p "$(dirname "$1/$2")"
  printf '%s\n' "$3" >"$1/$2"
  git -C "$1" add "$2"
  git -C "$1" commit -q -m "add $2"
}

# one_task [fixture...]: a new project with one task that has a committed file.
one_task() {
  new_repo "$@"
  mktask ABC-101-first
  commit_in "$WT" feature.txt one
}

head_of() { git -C "$KIT_REPO" rev-parse "$1"; }
yes_no() { if "$@"; then echo yes; else echo no; fi; }
# shellcheck disable=SC2329 # called through yes_no
present() { [ -e "$1" ] || [ -L "$1" ]; }

# run_ok WHAT CMD...: the command succeeds. It never ends the test.
run_ok() {
  local what="$1" rc=0
  shift
  "$@" >/dev/null 2>&1 || rc=$?
  t_assert_eq 0 "$rc" "$L: $what"
}

# domerge ID [args]: harness-merge on a task; sets MRC and MOUT. MPATH replaces PATH for the call.
domerge() {
  local id="$1"
  shift
  MRC=0
  MOUT="$(env -u NIGHT_RUN -u HARNESS_NIGHT_PID PATH="${MPATH:-$PATH}" "$MERGE" "$KIT_REPO/.tasks/$id" "$@" 2>&1)" ||
    MRC=$?
}

# want CODE WHAT: the exit code of the last merge; its output is shown when it differs.
want() {
  t_assert_eq "$1" "$MRC" "$L: $2"
  [ "$1" = "$MRC" ] || printf '%s\n' "$MOUT" >&2
}

# unchanged SHA [BRANCH]: the main branch holds the commit it held before.
unchanged() { t_assert_eq "$1" "$(head_of "${2:-main}")" "$L: main is unchanged"; }

# record_choice ID POINT RULE: records one agent choice into the pages of the task's worktree and commits it.
record_choice() {
  local id="$1" point="$2" rule="$3" task="$KIT_REPO/.tasks/$1" wt="$KIT_REPO/.worktrees/$1"
  mkdir -p "$task/execution"
  cat >"$task/execution/aspect-decisions.md" <<EOF
# Aspect decisions

### $point
- what: Planted choice of $id
- why: The test needs a recorded choice
- option: Planted - unverified
- where: app/main.py
- rule: $rule
EOF
  run_ok "record of $id" "$DIRECTION" record --tree "$wt" --task-dir "$task"
  git -C "$wt" add docs
  git -C "$wt" commit -q -m "record a choice" || true
}

# pair: a new project with a code-style page and two tasks made before any merge.
pair() {
  new_repo code-style.md
  run_ok "the base pages pass the check" "$DIRECTION" check --tree "$KIT_REPO"
  mktask ABC-101-first
  mktask ABC-102-second
}

# plant_rule DIR: appends a rule with an unknown enforcer to the code-style page of DIR.
plant_rule() { printf '\n### extra-rule\n- check: a-check\n' >>"$1/docs/direction/code-style.md"; }

# drop_page DIR PAGE: removes a page and commits.
drop_page() {
  git -C "$1" rm -q "docs/direction/$2"
  git -C "$1" commit -q -m "remove a page"
}

# ---------------------------------------------------------------- page merge by entry

L='1: two choices'
pair
record_choice ABC-101-first 'code-style#import-order' 'Imports are sorted by name.'
record_choice ABC-102-second 'code-style#line-endings' 'Lines end with a line feed.'
config_before="$(cksum "$KIT_REPO/.git/config" "$GIT_CONFIG_GLOBAL")"
domerge ABC-101-first
want 0 "first merge"
rc=0
git -C "$WT" rebase main >/dev/null 2>&1 || rc=$?
t_assert_eq no "$(yes_no test "$rc" = 0)" "$L: control: a plain rebase conflicts"
git -C "$WT" rebase --abort >/dev/null 2>&1 || true
domerge ABC-102-second
want 0 "second merge"
page="$(git -C "$KIT_REPO" show main:docs/direction/code-style.md 2>/dev/null || true)"
t_assert_contains "$page" '### import-order' "$L: the first entry is on main"
t_assert_contains "$page" '### line-endings' "$L: the second entry is on main"
run_ok "the first record file is on main" git -C "$KIT_REPO" cat-file -e \
  main:docs/direction/decisions/code-style-ABC-101-first-import-order.md
run_ok "the second record file is on main" git -C "$KIT_REPO" cat-file -e \
  main:docs/direction/decisions/code-style-ABC-102-second-line-endings.md
t_assert_eq "$config_before" "$(cksum "$KIT_REPO/.git/config" "$GIT_CONFIG_GLOBAL")" "$L: no git configuration changed"
t_assert_eq "" "$(find "$KIT_REPO" -name .gitattributes)" "$L: no .gitattributes file"
t_assert_eq no "$(yes_no present "$KIT_REPO/.git/info/attributes")" "$L: no info/attributes file"
run_ok "the attributes file holds exactly its line" cmp "$scratch/attributes.want" "$TD/execution/merge-attributes"

L='2: two values'
pair
record_choice ABC-101-first 'code-style#formatting' 'Two spaces.'
record_choice ABC-102-second 'code-style#formatting' 'Four spaces.'
domerge ABC-101-first
want 0 "first merge"
before="$(head_of main)"
tip_before="$(head_of ABC-102-second)"
domerge ABC-102-second
want 3 "second merge"
t_assert_contains "$MOUT" CONFLICT "$L: git names the conflict"
t_assert_contains "$MOUT" 'harness-direction: merge-page: code-style#formatting' "$L: the driver names the entry"
unchanged "$before"
t_assert_eq "$tip_before" "$(head_of ABC-102-second)" "$L: the branch tip is unchanged"
gitdir="$(git -C "$WT" rev-parse --absolute-git-dir)"
t_assert_eq no "$(yes_no present "$gitdir/rebase-merge")" "$L: no rebase is left in progress"

L='3: one choice'
pair
record_choice ABC-101-first 'code-style#formatting' 'Two spaces.'
record_choice ABC-102-second 'code-style#formatting' 'Two spaces.'
domerge ABC-101-first
want 0 "first merge"
domerge ABC-102-second
want 0 "second merge"

# ---------------------------------------------------------------- the direction check after the rebase

L='4: size limit'
pair
for spec in ABC-101-first:big-a ABC-102-second:big-b; do
  dir="$KIT_REPO/.worktrees/${spec%:*}"
  awk -v id="${spec#*:}" '$0 == "## Rules" {
      print "### " id
      print "- state: open"
      for (i = 1; i <= 300; i++) print "Line " i " of " id "."
      print ""
    }
    { print }' "$dir/docs/direction/code-style.md" >"$scratch/big.md"
  cp "$scratch/big.md" "$dir/docs/direction/code-style.md"
  git -C "$dir" add docs
  git -C "$dir" commit -q -m "a long entry"
done
domerge ABC-101-first
want 0 "first merge"
before="$(head_of main)"
domerge ABC-102-second
want 1 "second merge"
t_assert_contains "$MOUT" page-size "$L: the merged page is over its limit"
unchanged "$before"

L='5: uncommitted'
one_task code-style.md
before="$(head_of main)"
# refused_pages WHAT: the merge refuses the planted change and merges nothing.
refused_pages() {
  domerge ABC-101-first
  want 2 "$1: exit"
  t_assert_contains "$MOUT" 'page files' "$L: $1: reason"
  unchanged "$before"
}
printf 'A line more.\n' >>"$WT/docs/direction/code-style.md"
refused_pages "a changed page"
git -C "$WT" checkout -q -- docs/direction/code-style.md
printf 'extra\n' >"$WT/docs/direction/extra.md"
refused_pages "an untracked page"
rm -f "$WT/docs/direction/extra.md"
mkdir -p "$WT/docs/direction/decisions"
printf 'loose\n' >"$WT/docs/direction/decisions/loose.md"
refused_pages "an untracked record"
rm -f "$WT/docs/direction/decisions/loose.md"
git -C "$KIT_REPO" config status.showUntrackedFiles no
printf 'extra\n' >"$WT/docs/direction/extra.md"
refused_pages "an untracked page that status hides"
rm -f "$WT/docs/direction/extra.md"
# status_is_empty WHAT: the control of an ignored file, which git status does not list.
status_is_empty() {
  t_assert_eq "" "$(git -C "$WT" status --porcelain --untracked-files=all)" "$L: control: status hides $1"
}
printf '.gitignore\nhidden.md\n' >"$WT/docs/direction/.gitignore"
printf 'extra\n' >"$WT/docs/direction/hidden.md"
status_is_empty "a page behind a self-hiding .gitignore"
refused_pages "a page behind a self-hiding .gitignore"
rm -f "$WT/docs/direction/.gitignore" "$WT/docs/direction/hidden.md"
mkdir -p "$KIT_REPO/.git/info"
printf 'docs/direction/decisions/hidden.md\n.DS_Store\n' >>"$KIT_REPO/.git/info/exclude"
printf 'extra\n' >"$WT/docs/direction/decisions/hidden.md"
status_is_empty "a record that info/exclude names"
refused_pages "a record that info/exclude names"
rm -f "$WT/docs/direction/decisions/hidden.md"
printf 'finder\n' >"$WT/docs/direction/.DS_Store"
printf 'finder\n' >"$WT/docs/direction/decisions/.DS_Store"
status_is_empty "an ignored .DS_Store"
domerge ABC-101-first
want 0 "without the planted changes, and with an ignored .DS_Store, the branch merges"

L='6: pages_dir'
one_task code-style.md
before="$(head_of main)"
printf '{"profile":"project","pages_dir":"docs/nowhere"}\n' >"$TD/flow-config.json"
domerge ABC-101-first
want 2 "a missing directory: exit"
t_assert_contains "$MOUT" 'pages directory' "$L: a missing directory: reason"
unchanged "$before"
printf '{"profile":"project","pages_dir":"../x"}\n' >"$TD/flow-config.json"
domerge ABC-101-first
want 2 "a bad value: exit"
t_assert_contains "$MOUT" 'refused pages_dir' "$L: a bad value: reason"
unchanged "$before"

L='7: no direction'
one_task
domerge ABC-101-first
want 0 "merge"
t_assert_contains "$MOUT" "$NOT_APPLICABLE" "$L: the not-applicable line"
t_assert_eq no "$(yes_no present "$TD/execution/merge-attributes")" "$L: no attributes file"

# A python3 that only fails the version floor; every other call goes to the real interpreter.
real_py="$(command -v python3)"
stub="$(t_tmpdir)"
cat >"$stub/python3" <<EOF
#!/bin/sh
if [ "\$*" = "-I -V" ]; then echo 'Python 3.9.6'; exit 0; fi
if [ "\$1" = "-I" ] && [ "\$2" = "-c" ]; then
  case "\$3" in *'version_info >= (3, 11)'*) exit 1 ;; esac
fi
exec '$real_py' "\$@"
EOF
chmod +x "$stub/python3"
one_task
rc=0
out="$(env PATH="$stub:$PATH" "$DIRECTION" check --tree "$KIT_REPO" 2>&1)" || rc=$?
t_assert_eq 2 "$rc" "$L: the stub stops the check"
t_assert_contains "$out" 'python3 3.11 or later is required' "$L: the stub is an old python3"
MPATH="$stub:$PATH"
domerge ABC-101-first
MPATH=""
want 0 "merge with an old python3"
t_assert_contains "$MOUT" "$NOT_APPLICABLE" "$L: the not-applicable line with an old python3"
t_assert_eq no "$(yes_no present "$TD/execution/merge-attributes")" "$L: no attributes file with an old python3"

L='8: gate'
new_repo code-style.md
mktask ABC-101-first
plant_rule "$WT"
git -C "$WT" add docs
git -C "$WT" commit -q -m "an unknown enforcer"
before="$(head_of main)"
domerge ABC-101-first --pre-verify true
want 1 "a finding: exit"
t_assert_contains "$MOUT" 'direction check' "$L: a finding: the step is named"
t_assert_contains "$MOUT" 'unknown enforcer' "$L: a finding: the finding is shown"
unchanged "$before"
mktask ABC-102-second
drop_page "$WT" code-style.md
before="$(head_of main)"
domerge ABC-102-second --pre-verify true
want 1 "a removed page: exit"
unchanged "$before"

L='9: page on main'
one_task
mkdir -p "$KIT_REPO/docs/direction"
cp "$FX/code-style.md" "$KIT_REPO/docs/direction/code-style.md"
plant_rule "$KIT_REPO"
git -C "$KIT_REPO" add docs
git -C "$KIT_REPO" commit -q -m "a page after the branch started"
before="$(head_of main)"
domerge ABC-101-first
want 1 "exit"
t_assert_not_contains "$MOUT" 'not applicable' "$L: the check ran"
t_assert_eq no "$(yes_no present "$TD/execution/merge-attributes")" "$L: no attributes file"
unchanged "$before"

L='10: main option'
new_repo code-style.md
git -C "$KIT_REPO" branch -m main trunk
mktask ABC-101-first
drop_page "$WT" code-style.md
before="$(head_of trunk)"
domerge ABC-101-first --main trunk --pre-verify true
want 1 "a removed page: exit"
unchanged "$before" trunk

# ---------------------------------------------------------------- planted links

L='11: planted link'
one_task code-style.md
printf 'keep\n' >"$scratch/target"
mkdir -p "$TD/execution"
ln -s "$scratch/target" "$TD/execution/merge-attributes"
domerge ABC-101-first
want 0 "a linked attributes file: merge"
t_assert_eq keep "$(cat "$scratch/target" 2>/dev/null || true)" "$L: the file behind the link is unchanged"
t_assert_eq no "$(yes_no test -L "$TD/execution/merge-attributes")" "$L: the link is replaced"
one_task code-style.md
empty="$(t_tmpdir)"
[ ! -e "$TD/execution" ] || mv "$TD/execution" "$TD/execution.old"
ln -s "$empty" "$TD/execution"
before="$(head_of main)"
domerge ABC-101-first
want 2 "a linked execution directory: exit"
t_assert_contains "$MOUT" 'symbolic link' "$L: a linked execution directory: reason"
unchanged "$before"
t_assert_eq "" "$(ls -A "$empty")" "$L: nothing is written through the link"

# ---------------------------------------------------------------- strict card mode

CARD=ABC-120-card
# strict_merge: replaces <worktree>/.git with a git directory that runs a monitor command, proves that the trap works
# against plain git and runs the merge as the card loop does.
strict_merge() {
  local evil marker before
  evil="$(t_tmpdir)/evil"
  marker="${evil%/*}/ran"
  git init -q --bare "$evil"
  git --git-dir="$evil" config core.bare false
  printf '#!/bin/sh\n: >"%s"\n' "$marker" >"$evil/monitor"
  chmod +x "$evil/monitor"
  git --git-dir="$evil" config core.fsmonitor "$evil/monitor"
  printf 'gitdir: %s\n' "$evil" >"$WT/.git"
  git -C "$WT" status >/dev/null 2>&1 || true
  t_assert_eq yes "$(yes_no test -e "$marker")" "$L: the trap works against plain git"
  rm -f "$marker"
  before="$(head_of main)"
  MRC=0
  MOUT="$(env -u NIGHT_RUN -u HARNESS_NIGHT_PID HARNESS_CARD_ROOT="$KIT_REPO" HARNESS_CARD_ID="$CARD" \
    "$MERGE" "$TD" 2>&1)" || MRC=$?
  want 1 exit
  unchanged "$before"
  t_assert_eq no "$(yes_no test -e "$marker")" "$L: the planted monitor did not run"
}

L='12a: strict removal'
new_repo code-style.md
mktask "$CARD"
drop_page "$WT" code-style.md
strict_merge

L='12b: strict census'
new_repo architecture-and-stack.md
run_ok "the base pages pass the check" "$DIRECTION" check --tree "$KIT_REPO"
mktask "$CARD"
commit_in "$WT" app/tool.py 'print(1)'
strict_merge

L='12c: strict base page'
new_repo code-style.md
mktask "$CARD"
plant_rule "$WT"
git -C "$WT" add docs
git -C "$WT" commit -q -m "an unknown enforcer"
strict_merge

# ---------------------------------------------------------------- the night runner

L='13: night refusal'
one_task code-style.md
printf 'extra\n' >"$WT/docs/direction/extra.md"
MRC=0
MOUT="$(env NIGHT_RUN=1 HARNESS_NIGHT_PID="$$" "$MERGE" "$TD" 2>&1)" || MRC=$?
want 2 "exit"
t_assert_eq no "$(yes_no present "$KIT_REPO/.git/harness/locks/merge.lock")" "$L: no merge lock is left"

t_summary
