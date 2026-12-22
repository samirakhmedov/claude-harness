#!/usr/bin/env bash
# Test of `harness-direction applicable`: the default answer, the merge base and the branch choice, a task in place,
# the kinds of tree, the configured pages directory and its refused values, the project and board lookup, the
# arguments, the three flags, links and permissions, read and git failures, and missing tools. All work is on
# scratch trees and repositories, and a python3 stub that reports 3.10 must record no call.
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

unset HARNESS_MAIN_BRANCH HARNESS_DIRECTION_SELF_ROOT
kit_repo
entry="$root/plugins/harness/bin/harness-direction"
fx="$here/fixtures/direction/applicable"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"

# ---- python3 stub. It goes on PATH after kit_repo, which needs the real interpreter.
pylog="$w/python.log"
mkdir -p "$w/py"
: >"$pylog"
cat >"$w/py/python3" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$pylog'
if [ "\$*" = "-I -V" ]; then echo 'Python 3.10.12'; exit 0; fi
exit 1
EOF
chmod +x "$w/py/python3"
export PATH="$w/py:$PATH"
t_assert_eq "$w/py/python3" "$(command -v python3)" "the python3 stub is first on PATH"
t_assert_eq "Python 3.10.12" "$(python3 -I -V)" "the python3 stub reports an old version"
t_assert_eq "-I -V" "$(cat "$pylog")" "the python3 stub records its calls"
: >"$pylog"

# ---- Helpers that run the entry and assert on the result
# run_cmd <cmd...>: sets RC, OUT (stdout with its newlines) and ERR.
run_cmd() {
  RC=0
  "$@" </dev/null >"$w/out" 2>"$w/err" || RC=$?
  OUT="$(cat "$w/out" && printf .)"
  OUT="${OUT%.}"
  ERR="$(cat "$w/err")"
}

run_app() { run_cmd "$BASH" "$entry" applicable "$@"; }

# check <label> <exit code> <stdout without its last newline, empty for no output>
check() {
  local label="$1" code="$2" want="$3"
  [ -z "$want" ] || want="$want"$'\n'
  t_assert_eq "$code" "$RC" "$label: exit (stderr: $ERR)"
  t_assert_eq "$want" "$OUT" "$label: stdout"
}

# assert_out <label> <stdout> <args...>
assert_out() {
  local label="$1" want="$2"
  shift 2
  run_app "$@"
  check "$label" 0 "$want"
}

# assert_refused <label> <stderr text> <args...>
assert_refused() {
  local label="$1" text="$2"
  shift 2
  run_app "$@"
  t_assert_eq 2 "$RC" "$label: exit"
  t_assert_eq "" "$OUT" "$label: stdout is empty"
  t_assert_contains "$ERR" "$text" "$label: stderr"
}

# ---- Helpers that build scratch trees
# new_repo <dir> [branch]: a repository with one commit on the branch.
new_repo() {
  local dir="$1" branch="${2:-main}"
  mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" symbolic-ref HEAD "refs/heads/$branch"
  printf 'base\n' >"$dir/base.txt"
  git -C "$dir" add -- base.txt
  git -C "$dir" commit -q -m initial
}

# put_page <tree> <pages dir> <file name without .md> <fixture name>
put_page() {
  mkdir -p "$1/$2"
  cp "$fx/pages/$4.md" "$1/$2/$3.md"
}

# write_config <project dir> <json text>
write_config() {
  mkdir -p "$1"
  printf '%s\n' "$2" >"$1/flow-config.json"
}

# commit_path <repository> <path>: stages one named path and commits it.
commit_path() {
  git -C "$1" add -- "$2"
  git -C "$1" commit -q -m "add $2"
}

# side_removes <repository> <path>: a side branch whose commit removes the path.
side_removes() {
  git -C "$1" checkout -q -b side
  git -C "$1" rm -q -- "$2"
  git -C "$1" commit -q -m "remove $2"
}

page=docs/direction/a.md
noconfig="$w/noconfig"
mkdir -p "$noconfig"

# ---- Default mode, one repository per case
r="$w/d-none"
new_repo "$r"
assert_out "no pages directory" no --tree "$r" --project-dir "$noconfig"

for name in draft not-applicable no-front-matter; do
  r="$w/d-$name"
  new_repo "$r"
  put_page "$r" docs/direction a "$name"
  assert_out "only a page from $name" no --tree "$r" --project-dir "$noconfig"
done

r="$w/d-record"
new_repo "$r"
put_page "$r" docs/direction/decisions a-key approved
assert_out "only a decision record" no --tree "$r" --project-dir "$noconfig"

r="$w/d-hidden"
new_repo "$r"
put_page "$r" docs/direction .a approved
assert_out "only a hidden page" no --tree "$r" --project-dir "$noconfig"

r="$w/d-open"
new_repo "$r"
mkdir -p "$r/docs/direction"
printf -- '---\naspect: a\napproval: approved\n' >"$r/$page"
assert_out "a head without its closing line" no --tree "$r" --project-dir "$noconfig"

r="$w/d-approved"
new_repo "$r"
put_page "$r" docs/direction a approved
assert_out "an approved page" yes --tree "$r" --project-dir "$noconfig"

r="$w/d-crlf"
new_repo "$r"
mkdir -p "$r/docs/direction"
printf -- '---\r\naspect: a\r\napproval: approved\r\n---\r\nbody\r\n' >"$r/$page"
assert_out "an approved page with CRLF line ends" yes --tree "$r" --project-dir "$noconfig"

# ---- Merge base
r="$w/m-removed"
new_repo "$r"
put_page "$r" docs/direction a approved
commit_path "$r" "$page"
side_removes "$r" "$page"
assert_out "the branch removed the approved page" yes --tree "$r" --project-dir "$noconfig"

r="$w/m-uncommitted"
new_repo "$r"
put_page "$r" docs/direction a approved
commit_path "$r" "$page"
rm "$r/$page"
assert_out "removal not committed on main" yes --tree "$r" --project-dir "$noconfig"

r="$w/m-later"
new_repo "$r"
git -C "$r" checkout -q -b side
git -C "$r" checkout -q main
put_page "$r" docs/direction a approved
commit_path "$r" "$page"
git -C "$r" checkout -q side
assert_out "page approved on main after the branch started" no --tree "$r" --project-dir "$noconfig"

r="$w/m-orphan"
new_repo "$r"
put_page "$r" docs/direction a approved
commit_path "$r" "$page"
git -C "$r" checkout -q --orphan lone
git -C "$r" rm -q --cached -- "$page"
rm "$r/$page"
git -C "$r" commit -q -m lone
t_assert_exit 1 git -C "$r" merge-base HEAD refs/heads/main
assert_out "no common ancestor" no --tree "$r" --project-dir "$noconfig"

# A record and a hidden page at the merge base are no pages either.
r="$w/m-not-pages"
new_repo "$r"
put_page "$r" docs/direction/decisions a-key approved
put_page "$r" docs/direction .a approved
put_page "$r" docs/direction b draft
commit_path "$r" docs/direction
side_removes "$r" docs/direction/.a.md
git -C "$r" rm -q -- docs/direction/decisions/a-key.md
git -C "$r" commit -q -m "remove the record"
assert_out "only a record and a hidden page at the merge base" no --tree "$r" --project-dir "$noconfig"

# ---- Branch choice
r="$w/b-master"
new_repo "$r" master
put_page "$r" docs/direction a approved
commit_path "$r" "$page"
side_removes "$r" "$page"
assert_out "master is the main branch" yes --tree "$r" --project-dir "$noconfig"

r="$w/b-trunk"
new_repo "$r" trunk
put_page "$r" docs/direction a approved
commit_path "$r" "$page"
side_removes "$r" "$page"
assert_out "trunk without the variable" no --tree "$r" --project-dir "$noconfig"
export HARNESS_MAIN_BRANCH=trunk
assert_out "trunk named by HARNESS_MAIN_BRANCH" yes --tree "$r" --project-dir "$noconfig"
unset HARNESS_MAIN_BRANCH

# ---- Task in place
r="$w/i-tree"
new_repo "$r"
put_page "$r" docs/direction a approved
commit_path "$r" "$page"
side_removes "$r" "$page"
task="$KIT_REPO/.tasks/ABC-007-in-place"
mkdir -p "$task"
cp "$fx/task/state-in-place.json" "$task/state.json"
assert_out "a task in place reads HEAD" no --tree "$r" --task-dir "$task"
printf '{"isolation": "worktree"}\n' >"$task/state.json"
assert_out "a worktree task reads the merge base" yes --tree "$r" --task-dir "$task"
cp "$fx/task/state-in-place.json" "$task/state.json"
assert_out "a project directory reads the merge base" yes --tree "$r" --project-dir "$task"

# ---- Kinds of tree
t="$w/plain"
mkdir -p "$t"
t_assert_exit 128 git -C "$t" rev-parse --git-dir
assert_out "not a checkout, no page" no --tree "$t" --project-dir "$noconfig"
put_page "$t" docs/direction a approved
assert_out "not a checkout, approved page" yes --tree "$t" --project-dir "$noconfig"
assert_out "not a checkout, uncommitted" "$page" --tree "$t" --project-dir "$noconfig" --uncommitted

r="$w/unborn"
mkdir -p "$r"
git -C "$r" init -q
git -C "$r" symbolic-ref HEAD refs/heads/main
assert_out "no commit, no page" no --tree "$r" --project-dir "$noconfig"
put_page "$r" docs/direction a approved
assert_out "no commit, approved page" yes --tree "$r" --project-dir "$noconfig"
assert_out "no commit, uncommitted" "$page" --tree "$r" --project-dir "$noconfig" --uncommitted

r="$w/linked"
new_repo "$r"
git -C "$r" worktree add -q -b side "$w/linked-side"
put_page "$w/linked-side" docs/direction a approved
assert_out "linked worktree with an approved page" yes --tree "$w/linked-side" --project-dir "$noconfig"
assert_out "main checkout of that worktree" no --tree "$r" --project-dir "$noconfig"

t="$w/broken"
mkdir -p "$t"
printf 'gitdir: /nonexistent\n' >"$t/.git"
assert_refused "a .git file that points nowhere" "git failed" --tree "$t" --project-dir "$noconfig"

# ---- Configured pages directory
shop="$KIT_REPO/.tasks/ABC-900-shop"
mkdir -p "$shop"
cp "$fx/project/flow-config.json" "$shop/flow-config.json"
mkdir -p "$HARNESS_BOARD_DIR/cards"
cp "$fx/cards/with-project.md" "$HARNESS_BOARD_DIR/cards/ABC-001-add-cart.md"
cart="$KIT_REPO/.tasks/ABC-001-add-cart"
mkdir -p "$cart"

r="$w/c-approved"
new_repo "$r"
put_page "$r" design/pages a approved
assert_out "configured, approved, project directory" yes --tree "$r" --project-dir "$shop"
assert_out "configured, approved, task directory" yes --tree "$r" --task-dir "$cart"

r="$w/c-drafts"
new_repo "$r"
put_page "$r" design/pages a draft
assert_out "configured, drafts only, project directory" no --tree "$r" --project-dir "$shop"
assert_out "configured, drafts only, task directory" no --tree "$r" --task-dir "$cart"

r="$w/c-base"
new_repo "$r"
put_page "$r" design/pages a approved
put_page "$r" design/pages b draft
commit_path "$r" design/pages
side_removes "$r" design/pages/a.md
assert_out "configured, merge base only, project directory" yes --tree "$r" --project-dir "$shop"
assert_out "configured, merge base only, task directory" yes --tree "$r" --task-dir "$cart"
assert_out "configured, the draft page is still in the tree" b --tree "$r" --task-dir "$cart" --drafts

assert_out "configured --pages-dir, project directory" design/pages --tree "$r" --project-dir "$shop" --pages-dir
assert_out "configured --pages-dir, task directory" design/pages --tree "$r" --task-dir "$cart" --pages-dir

pv="$w/p-values"
for value in ./design/pages/ .//design/pages ././/design/pages//; do
  write_config "$pv" "{\"pages_dir\": \"$value\"}"
  assert_out "value $value is printed relative" design/pages --tree "$r" --project-dir "$pv" --pages-dir
done
write_config "$pv" '{"pages_dir": ".//no/such"}'
assert_refused "a missing directory behind ./ and slashes" "pages directory not found in the tree: no/such" \
  --tree "$r" --project-dir "$pv" --pages-dir
write_config "$pv" '{"pages_dir": null}'
assert_out "a null value is the default" docs/direction --tree "$r" --project-dir "$pv" --pages-dir

# ---- Configured directory that is not in the tree
t="$w/no-dir"
mkdir -p "$t"
write_config "$w/p-design" '{"pages_dir": "design/pages"}'
write_config "$w/p-default" '{"pages_dir": "docs/direction"}'
missing="pages directory not found in the tree"
assert_refused "configured directory absent" "$missing" --tree "$t" --project-dir "$w/p-design"
for flag in --drafts --uncommitted --pages-dir; do
  assert_refused "configured directory absent with $flag" "$missing" --tree "$t" --project-dir "$w/p-design" "$flag"
done
assert_refused "configured default directory absent" "$missing" --tree "$t" --project-dir "$w/p-default"
mkdir -p "$t/design"
printf 'not a directory\n' >"$t/design/pages"
assert_refused "configured value is a regular file" "$missing" --tree "$t" --project-dir "$w/p-design"
mkdir -p "$t/docs/direction"
assert_out "configured default directory present" docs/direction --tree "$t" --project-dir "$w/p-default" --pages-dir

# ---- Refused values: <JSON literal>|<reason>
t="$w/values"
for d in design/pages config/gh design/env design/keys.d design/id-rsa design/a.pem.d design/my.secrets; do
  mkdir -p "$t/$d"
done
rows=0
while IFS='|' read -r literal reason; do
  rows=$((rows + 1))
  write_config "$pv" "{\"pages_dir\": $literal}"
  assert_refused "pages_dir $literal" "refused pages_dir value: $reason" --tree "$t" --project-dir "$pv"
done <<'VALUES'
"/abs"|absolute
".."|parent segment
"a/../b"|parent segment
"a b"|whitespace or control character
"docs\n"|whitespace or control character
"a\tb"|whitespace or control character
"a*"|wildcard character
"a?"|wildcard character
"a[1"|wildcard character
5|not a string
false|not a string
[]|not a string
""|empty
"./"|empty
".//"|empty
".env"|secret path
"docs/.env.local"|secret path
"secrets"|secret path
"a/secrets/b"|secret path
".keys"|secret path
".ssh"|secret path
".aws"|secret path
".kube"|secret path
".gnupg"|secret path
"x/.config/gh"|secret path
"id_rsa_old"|secret path
"a.pem"|secret path
"a.Key"|secret path
"b.JKS"|secret path
VALUES
t_assert_eq 29 "$rows" "every refused value was tried"

# Controls: names close to a refused one are accepted.
for value in design/pages config/gh design/env design/keys.d design/id-rsa design/a.pem.d design/my.secrets; do
  write_config "$pv" "{\"pages_dir\": \"$value\"}"
  assert_out "accepted value $value" "$value" --tree "$t" --project-dir "$pv" --pages-dir
done

: >"$pv/flow-config.json"
assert_refused "empty flow-config.json" "not one JSON object" --tree "$t" --project-dir "$pv"
for text in '{' '[]' '{} {}'; do
  write_config "$pv" "$text"
  assert_refused "flow-config.json holding $text" "not one JSON object" --tree "$t" --project-dir "$pv"
done

# ---- Project lookup, on a tree that holds design/pages
t="$w/lookup"
mkdir -p "$t/design/pages"

# task_of <task id>: creates the task directory and sets task.
task_of() {
  task="$KIT_REPO/.tasks/$1"
  mkdir -p "$task"
}

# put_card <fixture name>: files the card under its own id and creates that task directory.
put_card() {
  local id
  id="$(sed -n 's/^id: //p' "$fx/cards/$1.md")"
  cp "$fx/cards/$1.md" "$HARNESS_BOARD_DIR/cards/$id.md"
  task_of "$id"
}

put_card without-project
assert_out "card without a project" docs/direction --tree "$t" --task-dir "$task" --pages-dir
cp "$fx/project/flow-config-profile.json" "$task/flow-config.json"
assert_out "card without a project, own project profile" design/pages --tree "$t" --task-dir "$task" --pages-dir

task_of ABC-003-no-card
cp "$fx/task/task.md" "$task/task.md"
assert_refused "project task without its card file" HARNESS_BOARD_DIR --tree "$t" --task-dir "$task" --pages-dir

task_of ABC-005-own-profile
cp "$fx/project/flow-config-profile.json" "$task/flow-config.json"
assert_out "no card, own project profile" design/pages --tree "$t" --task-dir "$task" --pages-dir

task_of ABC-006-other-profile
cp "$fx/project/flow-config-other-profile.json" "$task/flow-config.json"
assert_out "no card, another profile" docs/direction --tree "$t" --task-dir "$task" --pages-dir
printf '{\n' >"$task/flow-config.json"
assert_refused "invalid own flow-config.json" "not one JSON object" --tree "$t" --task-dir "$task" --pages-dir

put_card bad-project
assert_refused "card with a bad project value" "names an invalid project" --tree "$t" --task-dir "$task" --pages-dir

task_of ABC-008-no-head
printf 'project: ABC-900-shop\n' >"$HARNESS_BOARD_DIR/cards/ABC-008-no-head.md"
assert_refused "card without a head" "card file has no head" --tree "$t" --task-dir "$task" --pages-dir

# ---- Board choice. This card is filed in the second board only.
mkdir -p "$w/board2/cards"
cp "$fx/cards/with-project.md" "$w/board2/cards/ABC-010-other-board.md"
task_of ABC-010-other-board
board="$HARNESS_BOARD_DIR"
export HARNESS_BOARD_DIR="$w/board2"
assert_out "card in the named board" design/pages --tree "$t" --task-dir "$task" --pages-dir
export HARNESS_BOARD_DIR="$board"
run_cmd env -u HARNESS_BOARD_DIR "$BASH" "$entry" applicable --tree "$t" --task-dir "$task" --pages-dir
check "card of another board without the variable" 0 docs/direction
run_cmd env -u HARNESS_BOARD_DIR "$BASH" "$entry" applicable --tree "$t" --task-dir "$cart" --pages-dir
check "card in the default board without the variable" 0 design/pages

mkdir -p "$w/loose/ABC-001-add-cart" "$KIT_REPO/.tasks/not-a-task"
assert_refused "task directory outside .tasks" "not a task directory" \
  --tree "$t" --task-dir "$w/loose/ABC-001-add-cart"
assert_refused "task directory with a bad name" "not a task directory" \
  --tree "$t" --task-dir "$KIT_REPO/.tasks/not-a-task"

# ---- Arguments
t="$w/args"
mkdir -p "$t"
assert_out "the arguments of the refused calls are valid alone" no --tree "$t" --project-dir "$noconfig"
assert_refused "no directory argument" usage: --tree "$t"
assert_refused "both directory arguments" usage: --tree "$t" --task-dir "$cart" --project-dir "$noconfig"
assert_refused "drafts and uncommitted" usage: --tree "$t" --project-dir "$noconfig" --drafts --uncommitted
assert_refused "drafts and pages-dir" usage: --tree "$t" --project-dir "$noconfig" --drafts --pages-dir
assert_refused "uncommitted and pages-dir" usage: --tree "$t" --project-dir "$noconfig" --uncommitted --pages-dir
assert_refused "one flag twice" usage: --tree "$t" --project-dir "$noconfig" --drafts --drafts
assert_refused "no --tree" usage: --project-dir "$noconfig"
assert_refused "--tree as the last word" usage: --project-dir "$noconfig" --tree
assert_refused "an empty value" usage: --tree "" --project-dir "$noconfig"
assert_refused "an unknown argument" usage: --tree "$t" --project-dir "$noconfig" --bogus
assert_refused "a positional word" usage: --tree "$t" --project-dir "$noconfig" extra
assert_refused "--tree twice" usage: --tree "$t" --tree "$t" --project-dir "$noconfig"
assert_refused "a missing tree" "not a directory" --tree "$w/absent" --project-dir "$noconfig"
assert_refused "a missing project directory" "not a directory" --tree "$t" --project-dir "$w/absent"

# ---- Flags
t="$w/f-drafts"
put_page "$t" docs/direction aa-bb draft
put_page "$t" docs/direction aa draft
put_page "$t" docs/direction ok approved
put_page "$t" docs/direction na not-applicable
assert_out "drafts are sorted by id" $'aa\naa-bb' --tree "$t" --project-dir "$noconfig" --drafts
t="$w/f-no-drafts"
put_page "$t" docs/direction ok approved
assert_out "no draft page" "" --tree "$t" --project-dir "$noconfig" --drafts

r="$w/f-uncommitted"
new_repo "$r"
put_page "$r" docs/direction a approved
put_page "$r" docs/direction d draft
assert_out "untracked approved page" "$page" --tree "$r" --project-dir "$noconfig" --uncommitted
git -C "$r" add -- "$page"
assert_out "staged approved page" "$page" --tree "$r" --project-dir "$noconfig" --uncommitted
git -C "$r" commit -q -m "add the page"
assert_out "committed approved page" "" --tree "$r" --project-dir "$noconfig" --uncommitted
printf 'one more line\n' >>"$r/$page"
# snap: names and checksums of the whole repository.
snap() {
  find "$r" | sort
  find "$r" -type f -exec cksum {} + | sort
}
before="$(snap)"
assert_out "changed approved page" "$page" --tree "$r" --project-dir "$noconfig" --uncommitted
t_assert_eq "$before" "$(snap)" "--uncommitted writes nothing"
commit_path "$r" "$page"
assert_out "committed change" "" --tree "$r" --project-dir "$noconfig" --uncommitted
rm "$r/$page"
assert_out "deleted page" "" --tree "$r" --project-dir "$noconfig" --uncommitted
put_page "$r" docs/direction aa approved
put_page "$r" docs/direction Zz approved
assert_out "two untracked pages in C-locale order" $'docs/direction/Zz.md\ndocs/direction/aa.md' \
  --tree "$r" --project-dir "$noconfig" --uncommitted

t="$w/f-absent"
mkdir -p "$t"
assert_out "--pages-dir of an absent default directory" docs/direction \
  --tree "$t" --project-dir "$noconfig" --pages-dir

# ---- Links and permissions
link="page is a symbolic link"
r="$w/l-tree"
new_repo "$r"
put_page "$r" docs/direction a approved
ln -s ../../base.txt "$r/docs/direction/l.md"
assert_refused "a linked page" "$link" --tree "$r" --project-dir "$noconfig"
assert_refused "a linked page with --drafts" "$link" --tree "$r" --project-dir "$noconfig" --drafts

r="$w/l-dangling"
new_repo "$r"
put_page "$r" docs/direction a approved
ln -s nowhere "$r/docs/direction/l.md"
assert_refused "a dangling link" "$link" --tree "$r" --project-dir "$noconfig"
assert_refused "a dangling link with --drafts" "$link" --tree "$r" --project-dir "$noconfig" --drafts

r="$w/l-base"
new_repo "$r"
put_page "$r" docs/direction b draft
ln -s ../../base.txt "$r/docs/direction/l.md"
commit_path "$r" docs/direction
side_removes "$r" docs/direction/l.md
assert_refused "a linked page at the merge base only" "$link at the merge base" --tree "$r" --project-dir "$noconfig"

t="$w/perm"
put_page "$t" docs/direction a approved
assert_out "readable page" yes --tree "$t" --project-dir "$noconfig"
chmod 000 "$t/$page"
if [ -r "$t/$page" ]; then
  t_defer "unreadable page needs a non-root user" \
    "HARNESS_TEST_ONLY=test-direction-applicable bash tools/tests/run.sh"
else
  assert_refused "unreadable page" "unreadable page: $page" --tree "$t" --project-dir "$noconfig"
fi
chmod 644 "$t/$page"
chmod 000 "$t/docs/direction"
if [ -r "$t/docs/direction" ]; then
  t_defer "unreadable pages directory needs a non-root user" \
    "HARNESS_TEST_ONLY=test-direction-applicable bash tools/tests/run.sh"
else
  assert_refused "unreadable pages directory" "unreadable pages directory" --tree "$t" --project-dir "$noconfig"
fi
chmod 755 "$t/docs/direction"

# ---- A read or git failure is exit 2, never `no`. Every damage is undone right after its call.
# refused_locked <mode> <file or directory> <label> <stderr text> <args...>: the path has the mode for this one
# call. A user that permissions do not bind (root) gets a deferral instead.
refused_locked() {
  local mode="$1" path="$2" label="$3" text="$4" restore=644 probe=-r
  shift 4
  if [ -d "$path" ]; then
    restore=755
    probe=-x
  fi
  chmod "$mode" "$path"
  if test "$probe" "$path"; then
    t_defer "$label needs a non-root user" "HARNESS_TEST_ONLY=test-direction-applicable bash tools/tests/run.sh"
  else
    assert_refused "$label" "$text" "$@"
  fi
  chmod "$restore" "$path"
}

# damaged_ref <ref file> <label> <args...>: the ref emptied, holding garbage and at mode 000.
damaged_ref() {
  local file="$1" label="$2" saved
  shift 2
  t_assert_exit 0 test -f "$file"
  saved="$(cat "$file")"
  : >"$file"
  assert_refused "$label emptied" "git failed" "$@"
  printf 'garbage\n' >"$file"
  assert_refused "$label holding garbage" "git failed" "$@"
  printf '%s\n' "$saved" >"$file"
  refused_locked 000 "$file" "$label at mode 000" "git failed" "$@"
}

# removed_on_side <repository>: the approved page is committed on main and removed on the branch side.
removed_on_side() {
  new_repo "$1"
  put_page "$1" docs/direction a approved
  commit_path "$1" "$page"
  side_removes "$1" "$page"
}

# A directory without search permission above an approved page.
unreadable="unreadable pages directory"
r="$w/u-docs"
new_repo "$r"
assert_out "absent docs with --drafts" "" --tree "$r" --project-dir "$noconfig" --drafts
assert_out "absent docs with --uncommitted" "" --tree "$r" --project-dir "$noconfig" --uncommitted
put_page "$r" docs/direction a approved
assert_out "approved page below docs" yes --tree "$r" --project-dir "$noconfig"
for mode in 000 600; do
  for flag in "" --drafts --uncommitted; do
    refused_locked "$mode" "$r/docs" "docs at mode $mode $flag" "$unreadable" \
      --tree "$r" --project-dir "$noconfig" ${flag:+"$flag"}
  done
done
assert_out "docs readable again" yes --tree "$r" --project-dir "$noconfig"

# The pages directory as a link: into a locked directory, below a locked parent, and to itself.
vault="$w/u-vault"
put_page "$vault" inner/pages a approved
t="$w/u-link"
mkdir -p "$t/docs"
ln -s "$vault/inner/pages" "$t/docs/direction"
assert_out "pages directory behind a link" yes --tree "$t" --project-dir "$noconfig"
assert_out "pages directory behind a link, uncommitted" "$page" --tree "$t" --project-dir "$noconfig" --uncommitted
for flag in "" --uncommitted; do
  refused_locked 000 "$vault/inner/pages" "link into a locked directory $flag" "$unreadable" \
    --tree "$t" --project-dir "$noconfig" ${flag:+"$flag"}
  refused_locked 000 "$vault" "link below a locked parent $flag" "$unreadable" \
    --tree "$t" --project-dir "$noconfig" ${flag:+"$flag"}
done

t="$w/u-loop"
mkdir -p "$t/docs"
ln -s direction "$t/docs/direction"
for flag in "" --drafts --uncommitted; do
  assert_refused "pages link to itself $flag" "$unreadable" --tree "$t" --project-dir "$noconfig" ${flag:+"$flag"}
done

# The ref of the current branch, on a branch that removed the approved page. --uncommitted asks git only when the
# tree holds an approved page.
r="$w/u-current"
removed_on_side "$r"
assert_out "current ref before the damage" yes --tree "$r" --project-dir "$noconfig"
damaged_ref "$r/.git/refs/heads/side" "current ref" --tree "$r" --project-dir "$noconfig"
assert_out "current ref restored" yes --tree "$r" --project-dir "$noconfig"
put_page "$r" docs/direction a approved
assert_out "current ref before the damage, uncommitted" "$page" \
  --tree "$r" --project-dir "$noconfig" --uncommitted
damaged_ref "$r/.git/refs/heads/side" "current ref, uncommitted" --tree "$r" --project-dir "$noconfig" --uncommitted
assert_out "current ref restored, uncommitted" "$page" --tree "$r" --project-dir "$noconfig" --uncommitted

# The directory of the branch refs.
r="$w/u-heads"
removed_on_side "$r"
refused_locked 000 "$r/.git/refs/heads" "branch refs at mode 000" "git failed" --tree "$r" --project-dir "$noconfig"
assert_out "branch refs readable again" yes --tree "$r" --project-dir "$noconfig"
put_page "$r" docs/direction a approved
refused_locked 000 "$r/.git/refs/heads" "branch refs at mode 000, uncommitted" "git failed" \
  --tree "$r" --project-dir "$noconfig" --uncommitted

# The ref of the main branch. The master and trunk repositories above keep their answers.
r="$w/u-main"
removed_on_side "$r"
assert_out "main ref before the damage" yes --tree "$r" --project-dir "$noconfig"
damaged_ref "$r/.git/refs/heads/main" "main ref" --tree "$r" --project-dir "$noconfig"
assert_out "main ref restored" yes --tree "$r" --project-dir "$noconfig"

# A repository inside another one: with a damaged HEAD of its own, git answers from the enclosing repository.
outer="$w/u-outer"
new_repo "$outer"
r="$outer/inner"
removed_on_side "$r"
assert_out "repository inside another one" yes --tree "$r" --project-dir "$noconfig"
saved="$(cat "$r/.git/HEAD")"
for damage in "" garbage; do
  printf '%s' "$damage" >"$r/.git/HEAD"
  t_assert_eq "$outer" "$(git -C "$r" rev-parse --show-toplevel)" "git passes over the HEAD [$damage]"
  assert_refused "inner HEAD [$damage]" "git failed" --tree "$r" --project-dir "$noconfig"
  put_page "$r" docs/direction a approved
  assert_refused "inner HEAD [$damage], uncommitted" "git failed" \
    --tree "$r" --project-dir "$noconfig" --uncommitted
  rm "$r/$page"
done
printf '%s\n' "$saved" >"$r/.git/HEAD"
assert_out "inner HEAD restored" yes --tree "$r" --project-dir "$noconfig"

# The project directory and the board of a task whose project configures the pages directory.
r="$w/u-project"
new_repo "$r"
put_page "$r" design/pages a approved
assert_out "configured page before the lock" yes --tree "$r" --task-dir "$cart"
t_assert_exit 1 test -e "$cart/task.md"
for flag in "" --uncommitted; do
  refused_locked 000 "$shop" "project directory at mode 000 $flag" "unreadable project directory" \
    --tree "$r" --task-dir "$cart" ${flag:+"$flag"}
  refused_locked 000 "$HARNESS_BOARD_DIR/cards" "board cards at mode 000 $flag" "unreadable board directory" \
    --tree "$r" --task-dir "$cart" ${flag:+"$flag"}
done
assert_out "configured page after the locks" yes --tree "$r" --task-dir "$cart"

# ---- Missing tools
mkdir -p "$w/notools"
for tool in bash dirname basename cat env uname sed grep; do
  src="$(command -v "$tool" || true)"
  case "$src" in
    /*) ln -s "$src" "$w/notools/$tool" ;;
  esac
done
t_assert_exit 1 env PATH="$w/notools" "$BASH" -c 'command -v jq'
t_assert_exit 1 env PATH="$w/notools" "$BASH" -c 'command -v git'

# run_notools <args...>: applicable without jq and git on PATH.
run_notools() { run_cmd env PATH="$w/notools" "$BASH" "$entry" applicable "$@"; }

# deferred <tool> <args...>: the expected line for the same arguments.
deferred() {
  local tool="$1"
  shift
  printf 'DEFERRED (tool-absent:%s): harness-direction' "$tool"
  printf ' %q' applicable "$@"
}

t="$w/tool tree"
new_repo "$t"
run_notools --tree "$t" --project-dir "$w/p-design"
check "jq is absent" 1 "$(deferred jq --tree "$t" --project-dir "$w/p-design")"
run_notools --tree "$t" --project-dir "$noconfig"
check "git is absent" 1 "$(deferred git --tree "$t" --project-dir "$noconfig")"
run_notools --tree "$t" --project-dir "$noconfig" --pages-dir
check "--pages-dir needs no tool" 0 docs/direction
put_page "$t" docs/direction a approved
run_notools --tree "$t" --project-dir "$noconfig"
check "an approved page needs no tool" 0 yes

t_assert_exit 1 test -s "$pylog"
t_summary
