#!/usr/bin/env bash
# Tests for the git collector of plugins/harness/bin/harness-retro (plugins/harness/lib/retro-git.sh).
# The entry runs from a scratch copy of the plugin tree with the real collector module. Repositories are built
# at runtime with fixed dates, names and contents (so commit hashes are deterministic); the fixtures under
# fixtures/retro/git hold only file contents and state templates. Every run of the collector goes through
# h_timeout; a hung git process would otherwise block the suite.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/retro/git"
PLUG_SRC="$repo_root/plugins/harness"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"

tool_missing=0
for tool in mkfifo python3 git shasum sed; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid

NOW_A=1797069600 # 2026-12-12T10:00:00Z

# ---------------------------------------------------------------- helpers

# make_plugin <dir>: scratch plugin tree with the real entry and the real git collector.
make_plugin() {
  local d="$1" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$PLUG_SRC/bin/harness-retro" "$d/bin/harness-retro"
  for f in portable.sh capabilities.sh retro-common.sh retro-git.sh; do
    cp "$PLUG_SRC/lib/$f" "$d/lib/$f"
  done
  chmod +x "$d/bin/harness-retro"
}

T_HOME=""
T_HH=""
RR_RC=0
RR_OUT=""
RR_ERR=""

# run_collect <plugin-dir> <out-dir> [VAR=value ...]: runs "collect git --out" under h_timeout with explicit
# HOME and HARNESS_HOME (T_HOME, T_HH). Extra VAR=value words come after the defaults and override them.
# Sets RR_RC, RR_OUT, RR_ERR.
run_collect() {
  local plug="$1" out="$2" envs=()
  shift 2
  if [ $# -gt 0 ]; then envs=("$@"); fi
  RR_RC=0
  h_timeout "${RR_LIMIT:-60}" env \
    HOME="$T_HOME" HARNESS_HOME="$T_HH" HARNESS_FAKE_NOW="$NOW_A" \
    ${envs[@]+"${envs[@]}"} \
    "$BASH_BIN" "$plug/bin/harness-retro" collect git --out "$out" >"$work/rc.out" 2>"$work/rc.err" </dev/null || RR_RC=$?
  RR_OUT="$(cat "$work/rc.out")"
  RR_ERR="$(cat "$work/rc.err")"
}

# pyjson <file> <python expression over d>: prints the value of the expression.
pyjson() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
print(eval(sys.argv[2]))' "$1" "$2"
}

# leak_count <dir> <needle>: number of files below dir that contain the fixed string.
leak_count() {
  local out
  out="$(grep -rlF -e "$2" "$1" || true)"
  if [ -z "$out" ]; then
    echo 0
  else
    printf '%s\n' "$out" | wc -l | tr -d ' '
  fi
}

# git_at <repo> <iso-date> <git args...>: runs git in the repository with author and committer date fixed.
git_at() {
  local repo="$1" when="$2"
  shift 2
  env GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git -C "$repo" "$@"
}

# commit_at <repo> <iso-date> <subject>: one commit of the staged changes, both dates fixed.
commit_at() {
  git_at "$1" "$2" commit -q -m "$3"
}

# head_sha <repo>: the hash of HEAD.
head_sha() {
  git -C "$1" rev-parse HEAD
}

# place_state <repo> <task> <template-file> [from-sha to-sha]: writes <repo>/.tasks/<task>/state.json, with the
# merge placeholders substituted when both hashes are given.
place_state() {
  local repo="$1" task="$2" tpl="$3"
  mkdir -p "$repo/.tasks/$task"
  if [ $# -ge 5 ]; then
    sed -e "s/MERGE_FROM_SHA/$4/" -e "s/MERGE_TO_SHA/$5/" <"$tpl" >"$repo/.tasks/$task/state.json"
  else
    cp "$tpl" "$repo/.tasks/$task/state.json"
  fi
}

SHA_BASE=""
SHA_TYPO=""
SHA_MERGE=""
SHA_REVERT=""
SHA_FIX=""
SHA_FIXOTHER=""
SHA_UPDATE=""

# build_shop <repo-dir>: repository with a feature branch merged without fast-forward, the merge reverted, then
# a fix touching the merged file, a fix touching another file and a commit that is not a fix. Hashes land in
# the SHA_* globals. The .tasks directory is written by the caller afterwards, so it stays untracked.
build_shop() {
  local repo="$1"
  mkdir -p "$repo"
  git -c init.defaultBranch=main init -q "$repo"
  cp "$FX/shop/app.txt" "$FX/shop/other.txt" "$repo/"
  git -C "$repo" add app.txt other.txt
  commit_at "$repo" 2026-01-01T10:00:00+0000 "Add base files"
  SHA_BASE="$(head_sha "$repo")"
  git -C "$repo" checkout -q -b feature-a
  printf 'app: changed\n' >>"$repo/app.txt"
  git -C "$repo" add app.txt
  commit_at "$repo" 2026-01-01T11:00:00+0000 "Change app text"
  printf 'app: typo fixed\n' >>"$repo/app.txt"
  git -C "$repo" add app.txt
  commit_at "$repo" 2026-01-01T11:30:00+0000 "Fix typo in app text"
  SHA_TYPO="$(head_sha "$repo")"
  git -C "$repo" checkout -q main
  git_at "$repo" 2026-01-01T12:00:00+0000 merge -q --no-ff --no-edit feature-a >/dev/null
  SHA_MERGE="$(head_sha "$repo")"
  git_at "$repo" 2026-01-01T13:00:00+0000 revert -m 1 --no-edit "$SHA_MERGE" >/dev/null 2>&1
  SHA_REVERT="$(head_sha "$repo")"
  printf 'app: fixed after release\n' >>"$repo/app.txt"
  git -C "$repo" add app.txt
  commit_at "$repo" 2026-01-01T14:00:00+0000 "Fix app text after release"
  SHA_FIX="$(head_sha "$repo")"
  printf 'other: fixed\n' >>"$repo/other.txt"
  git -C "$repo" add other.txt
  commit_at "$repo" 2026-01-01T15:00:00+0000 "Fix other text"
  SHA_FIXOTHER="$(head_sha "$repo")"
  printf 'app: updated\n' >>"$repo/app.txt"
  git -C "$repo" add app.txt
  commit_at "$repo" 2026-01-01T16:00:00+0000 "Update app text"
  SHA_UPDATE="$(head_sha "$repo")"
}

# build_clock <repo-dir>: four commits on one day, used with a state that closes at 11:00.
build_clock() {
  local repo="$1"
  mkdir -p "$repo"
  git -c init.defaultBranch=main init -q "$repo"
  cp "$FX/clock/greeting.txt" "$repo/"
  git -C "$repo" add greeting.txt
  commit_at "$repo" 2026-01-01T10:00:00+0000 "Add greeting"
  printf 'greeting: early\n' >>"$repo/greeting.txt"
  git -C "$repo" add greeting.txt
  commit_at "$repo" 2026-01-01T10:30:00+0000 "Fix early bug"
  printf 'greeting: wording\n' >>"$repo/greeting.txt"
  git -C "$repo" add greeting.txt
  commit_at "$repo" 2026-01-01T12:00:00+0000 "Fix greeting wording"
  printf 'greeting: farewell\n' >>"$repo/greeting.txt"
  git -C "$repo" add greeting.txt
  commit_at "$repo" 2026-01-01T12:30:00+0000 "Add farewell"
}

# build_extras <home>: the odd repositories and directories under <home>/Projects.
build_extras() {
  local p="$1/Projects"
  mkdir -p "$p"
  build_clock "$p/clock"
  place_state "$p/clock" job-t "$FX/state/clock-job-t.json"
  mkdir -p "$p/empty"
  git -C "$p/empty" init -q
  mkdir -p "$p/plain"
  printf 'plain: file\n' >"$p/plain/notes.txt"
  mkdir -p "$p/linked"
  git init -q --separate-git-dir "$work/sep-linked" "$p/linked"
  printf 'linked: base\n' >"$p/linked/linked.txt"
  git -C "$p/linked" add linked.txt
  commit_at "$p/linked" 2026-01-01T10:00:00+0000 "Add linked file"
  mkdir -p "$p/stray"
  printf 'gitdir: ../nowhere\n' >"$p/stray/.git"
  ln -s clock "$p/aliased"
  mkdir -p "$p/secrets"
  printf 'secrets: none\n' >"$p/secrets/readme.txt"
}

# new_home <name>: fresh T_HOME with a Projects directory and a fresh T_HH.
new_home() {
  T_HOME="$work/$1"
  T_HH="$work/hh-$1"
  mkdir -p "$T_HOME/Projects" "$T_HH"
}

# shop_states <repo>: the four task states of the main scenario.
shop_states() {
  place_state "$1" job-a "$FX/state/shop-job-a.json" "$SHA_BASE" "$SHA_MERGE"
  place_state "$1" job-b "$FX/state/shop-job-b.json" "$SHA_BASE" "$SHA_MERGE"
  place_state "$1" job-c "$FX/state/shop-job-c.json"
  mkdir -p "$1/.tasks/job-bad"
  cp "$FX/state/shop-job-bad.txt" "$1/.tasks/job-bad/state.json"
}

SHOP="d['projects']['shop']"

# ---------------------------------------------------------------- T1: acceptance counts

new_home homeA
build_shop "$T_HOME/Projects/shop"
shop_states "$T_HOME/Projects/shop"
make_plugin "$work/plugA"
OUT_A="$work/outA"
run_collect "$work/plugA" "$OUT_A"
J="$OUT_A/git.json"
T1_STDOUT="$RR_OUT"

t_assert_eq 0 "$RR_RC" "T1 exit code"
t_assert_eq "" "$RR_ERR" "T1 stderr is empty"
t_assert_eq 1 "$(pyjson "$J" "d['totals']['merges']")" "T1 totals.merges"
t_assert_eq 1 "$(pyjson "$J" "d['totals']['reverts']")" "T1 totals.reverts"
t_assert_eq 1 "$(pyjson "$J" "d['totals']['fix_after_done']")" "T1 totals.fix_after_done"
t_assert_eq 1 "$(pyjson "$J" "d['totals']['projects']")" "T1 totals.projects"
t_assert_eq 1 "$(pyjson "$J" "d['totals']['repos']")" "T1 totals.repos"
t_assert_eq present "$(pyjson "$J" "d['root']")" "T1 root"
t_assert_eq ok "$(pyjson "$J" "${SHOP}['status']")" "T1 status"

t_assert_eq "$SHA_MERGE" "$(pyjson "$J" "${SHOP}['merges']['items'][0]['commit']")" "T1 merge commit"
t_assert_eq 1767268800 "$(pyjson "$J" "${SHOP}['merges']['items'][0]['time']")" "T1 merge time"
t_assert_eq "Merge branch 'feature-a'" "$(pyjson "$J" "${SHOP}['merges']['items'][0]['subject']")" "T1 merge subject"
t_assert_eq "projects/shop@$SHA_MERGE" "$(pyjson "$J" "${SHOP}['merges']['items'][0]['cite']")" "T1 merge cite"

t_assert_eq "$SHA_REVERT" "$(pyjson "$J" "${SHOP}['reverts']['items'][0]['commit']")" "T1 revert commit"
t_assert_eq "$SHA_MERGE" "$(pyjson "$J" "${SHOP}['reverts']['items'][0]['reverted']")" "T1 revert target"
t_assert_eq job-a "$(pyjson "$J" "${SHOP}['reverts']['items'][0]['reverted_task']")" "T1 revert task"
t_assert_eq 1767272400 "$(pyjson "$J" "${SHOP}['reverts']['items'][0]['time']")" "T1 revert time"

t_assert_eq "$SHA_FIX" "$(pyjson "$J" "${SHOP}['fix_after_done']['items'][0]['commit']")" "T1 fix commit"
t_assert_eq "['job-a']" "$(pyjson "$J" "${SHOP}['fix_after_done']['items'][0]['tasks']")" "T1 fix tasks"
t_assert_eq 1767276000 "$(pyjson "$J" "${SHOP}['fix_after_done']['items'][0]['time']")" "T1 fix time"
t_assert_eq "['job-a', 'job-c']" "$(pyjson "$J" "[t['task'] for t in ${SHOP}['tasks']]")" "T1 task list"
t_assert_eq merge "$(pyjson "$J" "[t['anchor'] for t in ${SHOP}['tasks'] if t['task'] == 'job-a'][0]")" "T1 job-a anchor"
t_assert_eq "$SHA_MERGE" "$(pyjson "$J" "[t['anchor_commit'] for t in ${SHOP}['tasks'] if t['task'] == 'job-a'][0]")" "T1 job-a anchor commit"
t_assert_eq none "$(pyjson "$J" "[t['anchor'] for t in ${SHOP}['tasks'] if t['task'] == 'job-c'][0]")" "T1 job-c anchor"
t_assert_eq None "$(pyjson "$J" "[t['anchor_commit'] for t in ${SHOP}['tasks'] if t['task'] == 'job-c'][0]")" "T1 job-c anchor commit"

# Evidence resolves: each commit cite names a commit of the repository, the task cite names a line of the state.
for kind in merges reverts fix_after_done; do
  cite="$(pyjson "$J" "${SHOP}['$kind']['items'][0]['cite']")"
  t_assert_eq "projects/shop" "${cite%@*}" "T1 $kind cite prefix"
  t_assert_exit 0 git -C "$T_HOME/Projects/shop" cat-file -e "${cite##*@}^{commit}"
done
tcite="$(pyjson "$J" "[t['cite'] for t in ${SHOP}['tasks'] if t['task'] == 'job-a'][0]")"
t_assert_eq "projects/shop/.tasks/job-a/state.json" "${tcite%:*}" "T1 task cite path"
state_file="$T_HOME/Projects/shop/.tasks/job-a/state.json"
want_line="$(grep -n '"merge"' "$state_file" | head -n 1 | cut -d: -f1)"
t_assert_eq "$want_line" "${tcite##*:}" "T1 task cite line"
t_assert_contains "$(sed -n "${tcite##*:}p" "$state_file")" '"merge"' "T1 cited line holds the key"

# ---------------------------------------------------------------- T2: negatives and mutation controls

FIXES="[i['commit'] for i in ${SHOP}['fix_after_done']['items']]"
t_assert_eq True "$(pyjson "$J" "'$SHA_FIX' in $FIXES")" "T2 control: the real fix is counted"
t_assert_eq False "$(pyjson "$J" "'$SHA_TYPO' in $FIXES")" "T2 fix before done is not counted"
t_assert_eq False "$(pyjson "$J" "'$SHA_FIXOTHER' in $FIXES")" "T2 fix of an unrelated file is not counted"
t_assert_eq False "$(pyjson "$J" "'$SHA_UPDATE' in $FIXES")" "T2 a commit that is not a fix is not counted"
t_assert_eq False "$(pyjson "$J" "'$SHA_REVERT' in $FIXES")" "T2 a revert is never a fix"
t_assert_eq False "$(pyjson "$J" "'$SHA_MERGE' in $FIXES")" "T2 a merge is never a fix"
TASKS="[t['task'] for t in ${SHOP}['tasks']]"
t_assert_eq True "$(pyjson "$J" "'job-a' in $TASKS")" "T2 control: a done task is listed"
t_assert_eq False "$(pyjson "$J" "'job-b' in $TASKS")" "T2 a task that is not done is not listed"
t_assert_eq False "$(pyjson "$J" "'job-bad' in $TASKS")" "T2 a malformed state is not listed"

# (a) the same history with job-a no longer done: nothing is attributed.
new_home homeV1
build_shop "$T_HOME/Projects/shop"
place_state "$T_HOME/Projects/shop" job-a "$FX/state/shop-job-a.json" "$SHA_BASE" "$SHA_MERGE"
sed 's/"status": "done"/"status": "running"/' <"$T_HOME/Projects/shop/.tasks/job-a/state.json" >"$work/v1-state.json"
mv "$work/v1-state.json" "$T_HOME/Projects/shop/.tasks/job-a/state.json"
run_collect "$work/plugA" "$work/outV1"
t_assert_eq 0 "$RR_RC" "T2a exit code"
t_assert_eq 0 "$(pyjson "$work/outV1/git.json" "${SHOP}['fix_after_done']['count']")" "T2a no fix without a done task"
t_assert_eq False "$(pyjson "$work/outV1/git.json" "'job-a' in $TASKS")" "T2a the running task is not listed"

# (b) a task anchored by time alone ignores file overlap: three fixes follow the close instant, whereas the
# ancestry anchor of the main scenario yields one.
new_home homeV2
build_shop "$T_HOME/Projects/shop"
place_state "$T_HOME/Projects/shop" job-t "$FX/state/clock-job-t.json"
run_collect "$work/plugA" "$work/outV2"
t_assert_eq 0 "$RR_RC" "T2b exit code"
t_assert_eq time "$(pyjson "$work/outV2/git.json" "[t['anchor'] for t in ${SHOP}['tasks'] if t['task'] == 'job-t'][0]")" "T2b anchor"
t_assert_eq None "$(pyjson "$work/outV2/git.json" "[t['anchor_commit'] for t in ${SHOP}['tasks'] if t['task'] == 'job-t'][0]")" "T2b anchor commit"
t_assert_eq 3 "$(pyjson "$work/outV2/git.json" "${SHOP}['fix_after_done']['count']")" "T2b fix count"
t_assert_eq "['Fix typo in app text', 'Fix app text after release', 'Fix other text']" \
  "$(pyjson "$work/outV2/git.json" "[i['subject'] for i in ${SHOP}['fix_after_done']['items']]")" "T2b fix subjects"

# (c) a commit whose subject only starts with the letters of a fix keyword is not a fix (word boundary).
new_home homeV3
build_shop "$T_HOME/Projects/shop"
printf 'app: fixture\n' >>"$T_HOME/Projects/shop/app.txt"
git -C "$T_HOME/Projects/shop" add app.txt
commit_at "$T_HOME/Projects/shop" 2026-01-01T17:00:00+0000 "Fixture update"
shop_states "$T_HOME/Projects/shop"
run_collect "$work/plugA" "$work/outV3"
t_assert_eq 0 "$RR_RC" "T2c exit code"
t_assert_eq 1 "$(pyjson "$work/outV3/git.json" "${SHOP}['fix_after_done']['count']")" "T2c Fixture update is not a fix"
t_assert_eq "['Fix app text after release']" \
  "$(pyjson "$work/outV3/git.json" "[i['subject'] for i in ${SHOP}['fix_after_done']['items']]")" "T2c fix subjects"

# ---------------------------------------------------------------- T8: the real entry

# Every assertion above ran through the real entry "harness-retro collect git --out", which executes the only
# Python block of retro-git.sh; nothing here imports or stubs it. The collector prints nothing on success.
t_assert_eq "" "$T1_STDOUT" "T8 stdout of the main run is empty on success"

# ---------------------------------------------------------------- T9: output layout

t_assert_eq "git.json" "$(ls "$OUT_A")" "T9 the out directory holds only git.json"
t_assert_eq True "$(python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    text = fh.read()
print(text == json.dumps(json.loads(text), sort_keys=True, separators=(",", ":")) + "\n")' "$J")" "T9 canonical sorted compact JSON"

T_HOME="$work/homeNone"
T_HH="$work/hh-homeNone"
mkdir -p "$T_HOME" "$T_HH"
run_collect "$work/plugA" "$work/outNone"
t_assert_eq 0 "$RR_RC" "T9 absent root exit code"
t_assert_eq absent "$(pyjson "$work/outNone/git.json" "d['root']")" "T9 absent root"
t_assert_eq 0 "$(pyjson "$work/outNone/git.json" "d['totals']['projects']")" "T9 absent root projects"
t_assert_eq "{}" "$(pyjson "$work/outNone/git.json" "d['projects']")" "T9 absent root project map"
t_assert_eq "git.json" "$(ls "$work/outNone")" "T9 absent root writes only git.json"

# ---------------------------------------------------------------- T10: gitlink, symlink, empty and broken

new_home homeB
build_extras "$T_HOME"
run_collect "$work/plugA" "$work/outB"
JB="$work/outB/git.json"
PB="d['projects']"
t_assert_eq 0 "$RR_RC" "T10 exit code"
t_assert_eq "['clock', 'empty', 'linked', 'stray']" "$(pyjson "$JB" "sorted($PB)")" "T10 project keys"
t_assert_eq ok "$(pyjson "$JB" "${PB}['clock']['status']")" "T10 clock status"
t_assert_eq time "$(pyjson "$JB" "[t['anchor'] for t in ${PB}['clock']['tasks'] if t['task'] == 'job-t'][0]")" "T10 clock anchor"
t_assert_eq 1 "$(pyjson "$JB" "${PB}['clock']['fix_after_done']['count']")" "T10 clock fix count"
t_assert_eq "Fix greeting wording" "$(pyjson "$JB" "${PB}['clock']['fix_after_done']['items'][0]['subject']")" "T10 clock fix subject"
t_assert_eq 1767268800 "$(pyjson "$JB" "${PB}['clock']['fix_after_done']['items'][0]['time']")" "T10 clock fix time"
t_assert_eq ok "$(pyjson "$JB" "${PB}['linked']['status']")" "T10 separate git directory is readable"
t_assert_eq 0 "$(pyjson "$JB" "${PB}['linked']['merges']['count']")" "T10 linked merges"

REASONS="|no commits|ownership refused|not a git repository|git refused|"
empty_status="$(pyjson "$JB" "${PB}['empty']['status']")"
case "$empty_status" in
  empty | unreadable) t_assert_eq ok ok "T10 empty status" ;;
  *) t_assert_eq "empty or unreadable" "$empty_status" "T10 empty status" ;;
esac
t_assert_contains "$REASONS" "|$(pyjson "$JB" "${PB}['empty']['reason']")|" "T10 empty reason"
t_assert_eq unreadable "$(pyjson "$JB" "${PB}['stray']['status']")" "T10 stray status"
t_assert_contains "|not a git repository|git refused|" "|$(pyjson "$JB" "${PB}['stray']['reason']")|" "T10 stray reason"
t_assert_eq 4 "$(pyjson "$JB" "d['totals']['projects']")" "T10 totals.projects"
t_assert_eq 2 "$(pyjson "$JB" "d['totals']['repos']")" "T10 totals.repos"
want_unreadable=1
if [ "$empty_status" = unreadable ]; then want_unreadable=2; fi
t_assert_eq "$want_unreadable" "$(pyjson "$JB" "d['totals']['unreadable']")" "T10 totals.unreadable"
t_assert_eq 0 "$(leak_count "$work/outB" "$T_HOME")" "T10 output holds no home path"
t_assert_eq 0 "$(leak_count "$work/outB" "$work")" "T10 output holds no scratch path"
t_assert_eq 0 "$(leak_count "$work/outB" "$(cd "$T_HOME" && pwd -P)")" "T10 output holds no physical home path"

# build_t1_home <name>: a fresh home holding the main scenario (the shop repository and its four states).
build_t1_home() {
  new_home "$1"
  build_shop "$T_HOME/Projects/shop"
  shop_states "$T_HOME/Projects/shop"
}

# ---------------------------------------------------------------- T3: the run leaves repositories untouched

# repo_snapshot <repo>: everything that a read could disturb. The status call keeps optional locks off so that
# taking the snapshot never refreshes the index.
repo_snapshot() {
  local repo="$1"
  env GIT_OPTIONAL_LOCKS=0 git -C "$repo" status --porcelain
  shasum "$repo/.git/index"
  git -C "$repo" for-each-ref
  shasum "$repo/.git/HEAD"
  if [ -f "$repo/.git/packed-refs" ]; then shasum "$repo/.git/packed-refs"; fi
  find "$repo" -type f -exec shasum {} + | LC_ALL=C sort
}

build_t1_home homeR
R_REPO="$T_HOME/Projects/shop"
printf 'app: uncommitted edit\n' >>"$R_REPO/app.txt"
t_assert_eq " M app.txt" "$(env GIT_OPTIONAL_LOCKS=0 git -C "$R_REPO" status --porcelain --untracked-files=no)" "T3 the work tree is dirty before the run"
SNAP_1="$(repo_snapshot "$R_REPO")"
SNAP_2="$(repo_snapshot "$R_REPO")"
t_assert_eq "$SNAP_1" "$SNAP_2" "T3 taking a snapshot does not change the repository"
run_collect "$work/plugA" "$work/outR" GIT_OPTIONAL_LOCKS=1
t_assert_eq 0 "$RR_RC" "T3 exit code"
SNAP_3="$(repo_snapshot "$R_REPO")"
t_assert_eq "$SNAP_1" "$SNAP_3" "T3 status, index, refs and every file are unchanged by the run"

# negative control: one new file inside the repository must change the snapshot.
touch "$R_REPO/.git/probe-file"
SNAP_4="$(repo_snapshot "$R_REPO")"
rm -f "$R_REPO/.git/probe-file"
probe_state=same
if [ "$SNAP_3" != "$SNAP_4" ]; then probe_state=differs; fi
t_assert_eq differs "$probe_state" "T3 negative control: a planted file changes the snapshot"

# ---------------------------------------------------------------- T4: static scan of the collector

NET_RE='curl|wget|socket|urllib|http\.client|requests|ftplib|smtplib|telnetlib|xmlrpc|import ssl|(^|[^A-Za-z0-9_])ssl\.|(^|[^A-Za-z0-9_])nc([^A-Za-z0-9_]|$)'
CLAUDE_RE='(^|[;&|(`])[[:space:]]*claude([[:space:]]|$)'
VERB_RE='(^|[^A-Za-z0-9_])git +(status|commit|checkout|reset|clean|fetch|pull|push|add|config|gc|worktree|rev-parse|diff|merge|revert|stash|rebase|tag|branch)([^A-Za-z0-9_-]|$)'

# scan_git_file <file>: prints one line per finding; nothing when the file is clean. Every grep ends in
# "|| true" so a clean file prints nothing and returns 0.
scan_git_file() {
  local f="$1" calls literal
  calls="$(grep -oE 'git_run\(' "$f" | wc -l | tr -d ' ' || true)"
  literal="$(grep -oE 'git_run\([A-Za-z_]+, *"(log|rev-list|show)"' "$f" | wc -l | tr -d ' ' || true)"
  if [ "$calls" != "$literal" ]; then
    echo "git_run calls $calls, literal log/rev-list/show calls $literal"
    grep -nE 'git_run\(' "$f" | grep -vE 'git_run\([A-Za-z_]+, *"(log|rev-list|show)"' || true
  fi
  grep -nE "$VERB_RE" "$f" || true
  grep -nE 'subprocess|os\.system|Popen|eval\(|exec\(' "$f" || true
  grep -nE "$NET_RE" "$f" || true
  grep -nE 'http' "$f" || true
  grep -nE "$CLAUDE_RE" "$f" || true
  grep -nE '(^|[^A-Za-z0-9_])[fF]["'"'"']' "$f" || true
  grep -nE '^[[:space:]]*match ' "$f" || true
  grep -nE -- '-> ' "$f" || true
}

t_assert_eq "" "$(scan_git_file "$PLUG_SRC/lib/retro-git.sh")" "static scan: collector uses only log, rev-list, show"

# negative controls: each planted violation is reported.
mkdir -p "$work/planted"
printf 'out = git_run(repo, "status")\n' >"$work/planted/verb-status.txt"
printf 'out = git_run(repo, verb_var)\n' >"$work/planted/verb-var.txt"
printf '# git status\n' >"$work/planted/comment.txt"
printf 'subprocess.run(x)\n' >"$work/planted/subprocess.txt"
printf 'import urllib.request\n' >"$work/planted/net.txt"
printf 'x = f"a"\n' >"$work/planted/fstring.txt"
for planted in verb-status verb-var comment subprocess net fstring; do
  planted_out="$(scan_git_file "$work/planted/$planted.txt")"
  planted_state=missed
  if [ -n "$planted_out" ]; then planted_state=reported; fi
  t_assert_eq reported "$planted_state" "T4 negative control: the scan reports the planted $planted"
done

# ---------------------------------------------------------------- T5: git sees isolated, read-only calls

mkdir -p "$work/shim"
cat >"$work/shim/git" <<'SHIM_EOF'
#!/bin/sh
printf '%s\n' "${GIT_OPTIONAL_LOCKS-unset}|${GIT_CONFIG_GLOBAL-unset}|${GIT_CONFIG_NOSYSTEM-unset}|${GIT_CONFIG_PARAMETERS-unset}|${GIT_CONFIG_COUNT-unset}|${GIT_PAGER-unset}|$*" >>"$GIT_SHIM_LOG"
exec "$REAL_GIT" "$@"
SHIM_EOF
chmod +x "$work/shim/git"
printf '[core]\n\tpager = false\n[log]\n\tshowSignature = true\n[i18n]\n\tlogOutputEncoding = ISO-8859-1\n' >"$work/hostile-gitconfig"
REAL_GIT_PATH="$(command -v git)"
: >"$work/s5.log"
build_t1_home homeS5
run_collect "$work/plugA" "$work/outS5" PATH="$work/shim:$PATH" GIT_SHIM_LOG="$work/s5.log" REAL_GIT="$REAL_GIT_PATH" \
  GIT_CONFIG_GLOBAL="$work/hostile-gitconfig" GIT_CONFIG_PARAMETERS="'core.quotepath'='false'" GIT_CONFIG_COUNT=1 \
  GIT_CONFIG_KEY_0=log.showSignature GIT_CONFIG_VALUE_0=true GIT_PAGER=false GIT_DIR="$work/not-a-git-dir" \
  GIT_OPTIONAL_LOCKS=1 GIT_CONFIG_NOSYSTEM=0
t_assert_eq 0 "$RR_RC" "T5 exit code through the shim: $RR_ERR"
s5_res="$(python3 -I -c 'import sys
with open(sys.argv[1], encoding="utf-8") as fh:
    lines = fh.read().splitlines()
verbs = set()
problems = []
for ln in lines:
    fields = ln.split("|", 6)
    if len(fields) != 7:
        problems.append("shape: " + ln)
        continue
    if fields[0] != "0":
        problems.append("optional locks: " + fields[0])
    if fields[1] != "/dev/null":
        problems.append("global config: " + fields[1])
    if fields[2] != "1":
        problems.append("nosystem: " + fields[2])
    for pos in (3, 4, 5):
        if fields[pos] != "unset":
            problems.append("field %d: %s" % (pos + 1, fields[pos]))
    toks = fields[6].split(" ")
    kept = []
    i = 0
    while i < len(toks):
        if toks[i] == "--no-pager":
            i += 1
        elif toks[i] in ("-c", "-C"):
            i += 2
        else:
            kept = toks[i:]
            break
    verb = kept[0] if kept else ""
    verbs.add(verb)
    rest = " ".join(toks)
    if "--output" in rest or verb in ("status", "commit"):
        problems.append("forbidden: " + ln)
if not lines:
    problems.append("empty log")
if not verbs or not verbs <= set(("log", "rev-list", "show")) or "log" not in verbs:
    problems.append("verbs: " + ",".join(sorted(verbs)))
print("ok" if not problems else "; ".join(problems[:5]))' "$work/s5.log")"
t_assert_eq ok "$s5_res" "T5 every git call is read-only and isolated"

build_t1_home homeS5ctl
run_collect "$work/plugA" "$work/outS5ctl"
t_assert_eq 0 "$RR_RC" "T5 control exit code"
t_assert_exit 0 cmp -s "$work/outS5/git.json" "$work/outS5ctl/git.json"

# config isolation: a global config that re-encodes log output must not change the result.
new_home homeS5b
build_s5b_repo="$T_HOME/Projects/clock"
mkdir -p "$build_s5b_repo"
git -c init.defaultBranch=main init -q "$build_s5b_repo"
cp "$FX/clock/greeting.txt" "$build_s5b_repo/"
git -C "$build_s5b_repo" add greeting.txt
commit_at "$build_s5b_repo" 2026-01-01T10:00:00+0000 "Add greeting"
printf 'greeting: spelling\n' >>"$build_s5b_repo/greeting.txt"
git -C "$build_s5b_repo" add greeting.txt
commit_at "$build_s5b_repo" 2026-01-01T12:00:00+0000 "$(printf 'Fix caf\303\251 spelling')"
place_state "$build_s5b_repo" job-t "$FX/state/clock-job-t.json"
printf '[i18n]\n\tlogOutputEncoding = ISO-8859-1\n' >"$T_HOME/.gitconfig"
run_collect "$work/plugA" "$work/outS5b1"
t_assert_eq 0 "$RR_RC" "T5 encoding control exit code"
run_collect "$work/plugA" "$work/outS5b2" GIT_CONFIG_GLOBAL="$T_HOME/.gitconfig"
t_assert_eq 0 "$RR_RC" "T5 encoding hostile config exit code"
t_assert_exit 0 cmp -s "$work/outS5b1/git.json" "$work/outS5b2/git.json"
t_assert_eq True "$(pyjson "$work/outS5b2/git.json" "d['projects']['clock']['fix_after_done']['items'][0]['subject'] == 'Fix caf\u00e9 spelling'")" "T5 the subject is read as UTF-8 despite the configured encoding"

# oracle control: the planted config would change git's own output if it were read.
oracle_cfg="$(GIT_CONFIG_GLOBAL="$T_HOME/.gitconfig" git -C "$build_s5b_repo" log -1 --format=%s HEAD | od -An -tx1)"
oracle_off="$(GIT_CONFIG_GLOBAL=/dev/null git -C "$build_s5b_repo" log -1 --format=%s HEAD | od -An -tx1)"
oracle_state=same
if [ "$oracle_cfg" != "$oracle_off" ]; then oracle_state=differs; fi
t_assert_eq differs "$oracle_state" "T5 oracle control: the planted config changes the plain git output (needs git 2.32 or newer)"

# ---------------------------------------------------------------- T6: secrets and hostile input

build_t1_home homeS6
S6_REPO="$T_HOME/Projects/shop"
mkfifo "$T_HOME/Projects/.env" "$T_HOME/Projects/id_rsa"
mkdir -p "$S6_REPO/.tasks/x"
mkfifo "$S6_REPO/.tasks/x/state.json"
mkdir -p "$T_HOME/Projects/secrets"
git -c init.defaultBranch=main init -q "$T_HOME/Projects/secrets"
printf 'secrets: none\n' >"$T_HOME/Projects/secrets/readme.txt"
git -C "$T_HOME/Projects/secrets" add readme.txt
commit_at "$T_HOME/Projects/secrets" 2026-01-01T10:00:00+0000 "Add readme CANARY_SECRET_REPO_31ab"
printf 'app: hostile\n' >>"$S6_REPO/app.txt"
git -C "$S6_REPO" add app.txt
commit_at "$S6_REPO" 2026-01-01T17:00:00+0000 "Fix"$'\033\007\t '"$(cat "$FX/messages/hostile-subject.txt")"
S6_HOSTILE="$(head_sha "$S6_REPO")"
mkdir -p "$work/stubbin"
printf '#!/bin/sh\necho "$@" >>"%s/claude.log"\nexit 1\n' "$work" >"$work/stubbin/claude"
chmod +x "$work/stubbin/claude"
: >"$work/claude.log"
RR_LIMIT=30 run_collect "$work/plugA" "$work/outS6" PATH="$work/stubbin:$PATH"
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "run over FIFOs finished within the limit"
fi
t_assert_eq 0 "$RR_RC" "T6 exit code: $RR_ERR"
J6="$work/outS6/git.json"
t_assert_eq "['shop']" "$(pyjson "$J6" "sorted(d['projects'])")" "T6 only the shop project is listed"
t_assert_eq False "$(pyjson "$J6" "'x' in [t['task'] for t in d['projects']['shop']['tasks']]")" "T6 the FIFO task is absent"
for needle in CANARY_SECRET_REPO_31ab id_rsa .env; do
  t_assert_eq 0 "$(leak_count "$work/outS6" "$needle")" "T6 [$needle] absent from the output files"
  t_assert_not_contains "$RR_OUT" "$needle" "T6 [$needle] absent from stdout"
  t_assert_not_contains "$RR_ERR" "$needle" "T6 [$needle] absent from stderr"
done
t_assert_eq "" "$(cat "$work/claude.log")" "T6 claude is never called"
t_assert_eq True "$(pyjson "$J6" "(lambda s: len(s) <= 120 and all(ord(c) >= 32 and ord(c) != 127 for c in s) and s.startswith('Fix'))([i['subject'] for i in d['projects']['shop']['fix_after_done']['items'] if i['commit'] == '$S6_HOSTILE'][0])")" "T6 the hostile subject is counted as a fix and stored as short plain text"
t_assert_eq "git.json" "$(ls "$work/outS6")" "T6 the out directory holds only git.json"

# ---------------------------------------------------------------- T7: determinism

build_t1_home homeD1
run_collect "$work/plugA" "$work/outD1"
t_assert_eq 0 "$RR_RC" "T7 first run exit code"
build_t1_home homeD2
run_collect "$work/plugA" "$work/outD2"
t_assert_eq 0 "$RR_RC" "T7 second run exit code"
build_t1_home homeD3
D3_HOME="$T_HOME"
run_collect "$work/plugA" "$work/outD3" HARNESS_FAKE_NOW=1797119999
t_assert_eq 0 "$RR_RC" "T7 third run exit code"
t_assert_exit 0 cmp -s "$work/outD1/git.json" "$work/outD2/git.json"
t_assert_exit 0 cmp -s "$work/outD1/git.json" "$work/outD3/git.json"
for d in outD1 outD2 outD3; do
  t_assert_eq ok "$(pyjson "$work/$d/git.json" "'ok'")" "T7 $d parses as JSON"
done
D1_TEXT="$(cat "$work/outD1/git.json")"
t_assert_not_contains "$D1_TEXT" "$work" "T7 the output holds no scratch path"
t_assert_not_contains "$D1_TEXT" "$D3_HOME" "T7 the output holds no home path"
t_assert_not_contains "$D1_TEXT" "2026-12" "T7 the output holds no current date"

# part 04 inserts its groups above this line
t_summary
