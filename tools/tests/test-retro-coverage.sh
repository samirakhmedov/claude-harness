#!/usr/bin/env bash
# Tests for the coverage collector plugins/harness/lib/retro-coverage.sh, run through the entry
# plugins/harness/bin/harness-retro from a scratch copy of the plugin tree that holds the REAL module.
# Fixtures live under fixtures/retro/coverage; directories whose runtime name starts with a dot are
# stored as dot-* (the repository ignores .tasks/) and renamed after the copy. Git repositories and the
# transcript directory are created at runtime. Every run of the tool goes through h_timeout.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/retro/coverage"
PLUG_SRC="$repo_root/plugins/harness"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"

tool_missing=0
for tool in mkfifo python3 git shasum; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT GIT_DIR GIT_WORK_TREE || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid

NOW_A=1797069600 # 2026-12-12T10:00:00Z

# The 15 source names in the fixed order of the fragment.
SRC_LIST=(
  'state.json'
  'critique/*.md'
  'execution/decisions.md'
  'execution/unattended/'
  'verification/wave-*.md'
  'handoff/*.md'
  'release/retro.md'
  'research/needs-delta.md'
  'inbox files'
  '.harness/usage.tsv'
  '.harness/logs/'
  '.night/<date>/'
  'board card logs'
  'git history'
  'Claude Code transcripts'
)

# Sources that exist once per task or once per inbox directory: one removal gives partial, all give absent.
MULTI_SRCS=(
  'state.json'
  'critique/*.md'
  'execution/decisions.md'
  'execution/unattended/'
  'verification/wave-*.md'
  'handoff/*.md'
  'release/retro.md'
  'research/needs-delta.md'
  'inbox files'
)

# Sources with a single instance: one removal gives absent.
SINGLE_SRCS=(
  '.harness/usage.tsv'
  '.harness/logs/'
  '.night/<date>/'
  'board card logs'
  'git history'
  'Claude Code transcripts'
)

# ---------------------------------------------------------------- helpers

# make_plugin <dir>: scratch plugin tree holding the real coverage module.
make_plugin() {
  local d="$1" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$PLUG_SRC/bin/harness-retro" "$d/bin/harness-retro"
  for f in portable.sh capabilities.sh retro-common.sh retro-coverage.sh; do
    cp "$PLUG_SRC/lib/$f" "$d/lib/$f"
  done
  chmod +x "$d/bin/harness-retro"
}

T_HOME=""
T_HH=""
RR_RC=0
RR_ERR=""

# run_retro <plugin-dir> [VAR=value ...] -- [args ...]: runs the entry under h_timeout with explicit HOME and
# HARNESS_HOME (T_HOME, T_HH). Extra VAR=value words override the defaults. Sets RR_RC and RR_ERR.
run_retro() {
  local plug="$1" envs=()
  shift
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  if [ $# -gt 0 ]; then shift; fi
  RR_RC=0
  h_timeout "${RR_LIMIT:-60}" env -u GIT_OPTIONAL_LOCKS \
    HOME="$T_HOME" HARNESS_HOME="$T_HH" HARNESS_FAKE_NOW="$NOW_A" \
    HARNESS_RETRO_XCODE_ROOT="$T_HOME/Xcode/DerivedData" \
    ${envs[@]+"${envs[@]}"} \
    "$BASH_BIN" "$plug/bin/harness-retro" "$@" >"$work/rr.out" 2>"$work/rr.err" </dev/null || RR_RC=$?
  RR_ERR="$(cat "$work/rr.err")"
}

# snapshot <path...>: entry names plus a digest per regular file; the retro output of T_HH is skipped.
snapshot() {
  local r f
  for r in "$@"; do
    if [ ! -e "$r" ]; then
      echo "absent $r"
      continue
    fi
    find "$r" -path "$T_HH/retro" -prune -o -print | LC_ALL=C sort
    find "$r" -path "$T_HH/retro" -prune -o -type f -print | LC_ALL=C sort | while IFS= read -r f; do
      shasum "$f"
    done
  done
}

porcelain() {
  GIT_OPTIONAL_LOCKS=0 git -C "$1" status --porcelain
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

# pyjson <file> <python expression over d>: prints the value of the expression.
pyjson() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
print(eval(sys.argv[2]))' "$1" "$2"
}

# rmr <path>: removes a scratch path below the work directory; refuses anything else.
rmr() {
  case "$1" in
    "$work"/*) chmod -R u+w "$1" && rm -r "$1" ;;
    *) echo "rmr: refusing to remove $1" >&2; return 1 ;;
  esac
}

# enc_of <dir>: the directory name Claude Code uses for transcripts of a project path.
enc_of() {
  printf '%s' "$(cd "$1" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g'
}

# build_world <dir> <fixture-home-dir>: copies the fixture home, renames dot-* directories depth-first and
# creates the runtime items (git repositories, transcript directory of the project "full").
build_world() {
  local d="$1" fixture="$2" p b enc
  mkdir -p "$d"
  cp -R "$fixture/." "$d/"
  find "$d" -depth -name 'dot-*' | while IFS= read -r p; do
    b="${p##*/}"
    mv "$p" "${p%/*}/.${b#dot-}"
  done
  if [ -d "$d/Projects/full" ]; then
    git -C "$d/Projects/full" init -q
    git -C "$d/Projects/full" add -A
    git -C "$d/Projects/full" commit -q -m seed
    enc="$(enc_of "$d/Projects/full")"
    mkdir -p "$d/.claude/projects/$enc"
    printf '{"type":"summary"}\n' >"$d/.claude/projects/$enc/session.jsonl"
  fi
  if [ -d "$d/Projects/partial" ]; then
    git -C "$d/Projects/partial" init -q
  fi
}

plug="$work/plugin"
make_plugin "$plug"
COV_N=0

# collect_cov <home> <outdir> [VAR=value ...]: runs the collector; the exit code lands in RR_RC.
collect_cov() {
  local home="$1" out="$2"
  shift 2
  COV_N=$((COV_N + 1))
  T_HOME="$home"
  T_HH="$work/hh-$COV_N"
  mkdir -p "$T_HH"
  run_retro "$plug" ${@+"$@"} -- collect coverage --out "$out"
}

# cov <json> <expr>: value of a Python expression over the fragment d.
cov() {
  pyjson "$1" "$2"
}

# fresh_world <label>: builds a new world from the complete fixture and prints its path.
fresh_world() {
  local w="$work/w-$1"
  build_world "$w" "$FX/home"
  printf '%s\n' "$w"
}

# diff_rows <base.json> <mut.json> <source> <expected>: prints ok when only the project "full" changed and only
# the key <source> of its sources differs, to <expected> (partial or absent); one diagnostic line otherwise.
diff_rows() {
  python3 -I -c 'import json, sys


def load(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def verdict(text):
    print(text)
    sys.exit(0)


base, mut = load(sys.argv[1]), load(sys.argv[2])
src, want = sys.argv[3], sys.argv[4]
bp, mp = base["projects"], mut["projects"]
if sorted(bp) != sorted(mp):
    verdict("project set changed")
for name in sorted(bp):
    if name != "full" and bp[name] != mp[name]:
        verdict("row of another project changed: " + name)
bs, ms = bp["full"]["sources"], mp["full"]["sources"]
if sorted(bs) != sorted(ms):
    verdict("source key set of full changed")
for key in sorted(bs):
    if key != src and bs[key] != ms[key]:
        verdict("other source changed: " + key + " " + bs[key] + " -> " + ms[key])
got = ms[src]
if got not in ("partial", "absent"):
    verdict("removed source has value " + got)
if got != want:
    verdict("removed source " + src + " is " + got + ", expected " + want)
verdict("ok")' "$1" "$2" "$3" "$4"
}

# part_check <json> <source> <part> <source-value>: prints ok when the source of the project "full" has the
# given value, the part is absent and every other part of that source is present.
part_check() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
row = d["projects"]["full"]
src, part, want = sys.argv[2], sys.argv[3], sys.argv[4]
parts = row["parts"][src]
if row["sources"][src] != want:
    print("source value " + row["sources"][src] + ", expected " + want)
elif parts.get(part) != "absent":
    print("part " + part + " is " + str(parts.get(part)))
else:
    others = sorted(k for k in parts if k != part and parts[k] != "present")
    print("ok" if not others else "other parts not present: " + ",".join(others))' "$1" "$2" "$3" "$4"
}

# remove_source <home> <source> <scope>: removes one source from the project "full"; scope one touches only the
# task job-two, scope all touches both tasks (and board/inbox for the inbox files).
remove_source() {
  local home="$1" src="$2" scope="$3" proj="$1/Projects/full" tasks t d found
  if [ "$scope" = all ]; then
    tasks=(job-one job-two)
  else
    tasks=(job-two)
  fi
  case "$src" in
    'state.json')
      for t in "${tasks[@]}"; do rm "$proj/.tasks/$t/state.json"; done ;;
    'critique/*.md')
      for t in "${tasks[@]}"; do rm "$proj/.tasks/$t/critique/critique.md"; done ;;
    'execution/decisions.md')
      for t in "${tasks[@]}"; do rm "$proj/.tasks/$t/execution/decisions.md"; done ;;
    'execution/unattended/')
      for t in "${tasks[@]}"; do rmr "$proj/.tasks/$t/execution/unattended"; done ;;
    'verification/wave-*.md')
      for t in "${tasks[@]}"; do rm "$proj/.tasks/$t/verification/wave-1.md"; done ;;
    'handoff/*.md')
      for t in "${tasks[@]}"; do rm "$proj/.tasks/$t/handoff/build.md"; done ;;
    'release/retro.md')
      for t in "${tasks[@]}"; do rm "$proj/.tasks/$t/release/retro.md"; done ;;
    'research/needs-delta.md')
      for t in "${tasks[@]}"; do rm "$proj/.tasks/$t/research/needs-delta.md"; done ;;
    'inbox files')
      for t in "${tasks[@]}"; do rmr "$proj/.tasks/$t/inbox"; done
      if [ "$scope" = all ]; then rmr "$proj/board/inbox"; fi ;;
    '.harness/usage.tsv')
      rm "$proj/.harness/usage.tsv" ;;
    '.harness/logs/')
      rmr "$proj/.harness/logs" ;;
    '.night/<date>/')
      rmr "$proj/.night/2026-12-12" ;;
    'board card logs')
      rmr "$proj/board/cards" ;;
    'git history')
      rmr "$proj/.git" ;;
    'Claude Code transcripts')
      found=0
      for d in "$home"/.claude/projects/*-Projects-full; do
        [ -d "$d" ] || continue
        rmr "$d"
        found=1
      done
      if [ "$found" -ne 1 ]; then echo "remove_source: transcript directory not found" >&2; return 1; fi ;;
    *)
      echo "remove_source: unknown source $src" >&2
      return 1 ;;
  esac
}

# ---------------------------------------------------------------- baseline

home0="$(fresh_world base)"
out0="$work/out-base"
before_snap="$(snapshot "$home0/Projects")"
before_porc="$(porcelain "$home0/Projects/full")"
collect_cov "$home0" "$out0"
BASE="$out0/coverage.json"
t_assert_eq 0 "$RR_RC" "baseline run exit code: $RR_ERR"
t_assert_eq "$before_snap" "$(snapshot "$home0/Projects")" "baseline run leaves the projects unchanged"
t_assert_eq "$before_porc" "$(porcelain "$home0/Projects/full")" "baseline run leaves the git state unchanged"
t_assert_eq 0 "$(leak_count "$out0" "$home0")" "fragment holds no scratch home path"
t_assert_eq 0 "$(leak_count "$out0" "$(cd "$home0" && pwd -P)")" "fragment holds no real scratch home path"

t_assert_eq "<class 'dict'>" "$(cov "$BASE" 'type(d)')" "fragment parses as one JSON object"
t_assert_eq 1 "$(wc -l <"$BASE" | tr -d ' ')" "fragment has exactly one newline"
t_assert_eq "1" "$(tail -c1 "$BASE" | wc -l | tr -d ' ')" "fragment ends with a newline"
t_assert_eq 1 "$(cov "$BASE" 'd["schema"]')" "schema"
t_assert_eq "['present', 'partial', 'absent']" "$(cov "$BASE" 'd["values"]')" "values"
t_assert_eq "['full', 'none', 'partial']" "$(cov "$BASE" 'sorted(d["projects"])')" "projects"

printf '%s\n' "${SRC_LIST[@]}" >"$work/src-list.txt"
keys_verdict="$(python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
with open(sys.argv[2], encoding="utf-8") as fh:
    want = [line for line in fh.read().split("\n") if line]
bad = []
if d["sources"] != want:
    bad.append("sources list")
for name in sorted(d["projects"]):
    if sorted(d["projects"][name]["sources"]) != sorted(want):
        bad.append(name)
print("ok" if not bad else "bad: " + ",".join(bad))' "$BASE" "$work/src-list.txt")"
t_assert_eq ok "$keys_verdict" "every row names the 15 sources"
t_assert_eq 15 "${#SRC_LIST[@]}" "the source list holds 15 names"

t_assert_eq "['Claude Code transcripts']" \
  "$(cov "$BASE" '[k for k, v in sorted(d["projects"]["full"]["sources"].items()) if v != "present"]')" \
  "full: every source present except the transcripts"
t_assert_eq partial "$(cov "$BASE" 'd["projects"]["full"]["sources"]["Claude Code transcripts"]')" "full: transcripts partial"
t_assert_eq "['present']" \
  "$(cov "$BASE" 'sorted(set(v for p in d["projects"]["full"]["parts"].values() for v in p.values()))')" \
  "full: every composite part present"
t_assert_eq "['.night/<date>/', 'execution/unattended/', 'inbox files']" \
  "$(cov "$BASE" 'sorted(d["projects"]["full"]["parts"])')" "full: composite sources"

partial_expect='{"state.json": "present", "critique/*.md": "partial", "execution/decisions.md": "absent", "execution/unattended/": "partial", "verification/wave-*.md": "absent", "handoff/*.md": "absent", "release/retro.md": "absent", "research/needs-delta.md": "absent", "inbox files": "absent", ".harness/usage.tsv": "partial", ".harness/logs/": "absent", ".night/<date>/": "partial", "board card logs": "absent", "git history": "partial", "Claude Code transcripts": "absent"}'
t_assert_eq True "$(cov "$BASE" 'd["projects"]["partial"]["sources"] == '"$partial_expect")" "partial row is exact"
t_assert_eq "['absent']" "$(cov "$BASE" 'sorted(set(d["projects"]["none"]["sources"].values()))')" "none row is all absent"
t_assert_eq 15 "$(cov "$BASE" 'len(d["projects"]["none"]["sources"])')" "none row names all 15 sources"

# ---------------------------------------------------------------- removal scenario

# The oracle must be able to fail: a mutated fragment in which another source changed, or in which the
# removed source did not change, is not reported as ok.
python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
d["projects"]["full"]["sources"]["state.json"] = "absent"
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    json.dump(d, fh)' "$BASE" "$work/neg-other.json"
neg_other="$(diff_rows "$BASE" "$work/neg-other.json" 'handoff/*.md' absent)"
if [ "$neg_other" = ok ]; then neg_state=ok; else neg_state=flagged; fi
t_assert_eq flagged "$neg_state" "oracle flags a change of another source: $neg_other"
neg_same="$(diff_rows "$BASE" "$BASE" 'state.json' absent)"
if [ "$neg_same" = ok ]; then neg_state=ok; else neg_state=flagged; fi
t_assert_eq flagged "$neg_state" "oracle flags an unchanged removed source: $neg_same"
python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
d["projects"]["none"]["sources"]["git history"] = "present"
d["projects"]["full"]["sources"]["state.json"] = "absent"
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    json.dump(d, fh)' "$BASE" "$work/neg-row.json"
neg_row="$(diff_rows "$BASE" "$work/neg-row.json" 'state.json' absent)"
if [ "$neg_row" = ok ]; then neg_state=ok; else neg_state=flagged; fi
t_assert_eq flagged "$neg_state" "oracle flags a change of another project: $neg_row"

# run_removal <source> <scope> <expected>: fresh world, one removal, one collector run, oracle verdict.
run_removal() {
  local src="$1" scope="$2" want="$3" w o
  w="$(fresh_world "rm-$COV_N")"
  o="$work/out-rm-$COV_N"
  remove_source "$w" "$src" "$scope"
  collect_cov "$w" "$o"
  t_assert_eq 0 "$RR_RC" "removal run exit code ($scope $src): $RR_ERR"
  t_assert_eq ok "$(diff_rows "$BASE" "$o/coverage.json" "$src" "$want")" "removal $scope of $src gives $want"
  rmr "$w"
}

for s in "${MULTI_SRCS[@]}"; do
  run_removal "$s" one partial
  run_removal "$s" all absent
done
for s in "${SINGLE_SRCS[@]}"; do
  run_removal "$s" one absent
done

# ---------------------------------------------------------------- composite part removal

# composite_case <label> <source> <part> <relative path below the project full>...: removes the files and
# expects the source partial, the named part absent and the other parts present.
composite_case() {
  local label="$1" src="$2" part="$3" rel w o
  shift 3
  w="$(fresh_world "part-$COV_N")"
  o="$work/out-part-$COV_N"
  for rel in "$@"; do
    rm "$w/Projects/full/$rel"
  done
  collect_cov "$w" "$o"
  t_assert_eq 0 "$RR_RC" "part run exit code ($label): $RR_ERR"
  t_assert_eq ok "$(part_check "$o/coverage.json" "$src" "$part" partial)" "$label"
  rmr "$w"
}

composite_case "removing PARKED.md leaves unattended partial" 'execution/unattended/' 'PARKED.md' \
  .tasks/job-one/execution/unattended/PARKED.md .tasks/job-two/execution/unattended/PARKED.md
composite_case "removing the stage streams leaves unattended partial" 'execution/unattended/' 'stage streams' \
  .tasks/job-one/execution/unattended/build.001.stdout.jsonl.zst \
  .tasks/job-two/execution/unattended/build.001.stdout.jsonl.zst
composite_case "removing spent.tsv leaves the night directory partial" '.night/<date>/' 'spent.tsv' \
  .night/2026-12-12/spent.tsv
composite_case "removing the smoke log leaves the night directory partial" '.night/<date>/' 'smoke logs' \
  .night/2026-12-12/smoke-card-a.log
composite_case "removing the card stream leaves the night directory partial" '.night/<date>/' 'card streams' \
  .night/2026-12-12/card-card-a.001.stdout.jsonl.zst
composite_case "removing archive.md leaves the inbox files partial" 'inbox files' 'archive.md' \
  .tasks/job-one/inbox/archive.md .tasks/job-two/inbox/archive.md board/inbox/archive.md

# ---------------------------------------------------------------- roots

root_home="$(fresh_world roots)"
mkdir -p "$root_home/Xcode"
collect_cov "$root_home" "$work/out-roots-empty" HARNESS_RETRO_XCODE_ROOT=
t_assert_eq 0 "$RR_RC" "roots run with an empty Xcode root: $RR_ERR"
t_assert_eq absent "$(cov "$work/out-roots-empty/coverage.json" 'd["roots"]["xcode"]')" "an empty Xcode root is absent"
t_assert_eq present "$(cov "$work/out-roots-empty/coverage.json" 'd["roots"]["projects"]')" "the projects root is present"

collect_cov "$root_home" "$work/out-roots-missing"
t_assert_eq absent "$(cov "$work/out-roots-missing/coverage.json" 'd["roots"]["xcode"]')" "a missing Xcode directory is absent"
mkdir -p "$root_home/Xcode/DerivedData"
collect_cov "$root_home" "$work/out-roots-set"
t_assert_eq present "$(cov "$work/out-roots-set/coverage.json" 'd["roots"]["xcode"]')" "an existing Xcode directory is present"

noproj_home="$(fresh_world noproj)"
rmr "$noproj_home/Projects"
collect_cov "$noproj_home" "$work/out-noproj"
t_assert_eq 0 "$RR_RC" "run without a Projects directory: $RR_ERR"
t_assert_eq True "$(cov "$work/out-noproj/coverage.json" 'd["projects"] == {}')" "no Projects directory gives no projects"
t_assert_eq absent "$(cov "$work/out-noproj/coverage.json" 'd["roots"]["projects"]')" "the projects root is absent"

# ---------------------------------------------------------------- transcript limit

t_assert_eq 1 "$(cov "$BASE" 'd["transcript_limit"]["days"]')" "transcript limit days"
t_assert_eq cleanupPeriodDays "$(cov "$BASE" 'd["transcript_limit"]["setting"]')" "transcript limit setting"
t_assert_eq '.claude/settings.json:7' "$(cov "$BASE" 'd["transcript_limit"]["source"]')" "transcript limit source"
statement="$(cov "$BASE" 'd["transcript_limit"]["statement"]')"
t_assert_contains "$statement" 'cleanupPeriodDays 1' "statement names the setting and its value"
t_assert_contains "$statement" '.claude/settings.json:7' "statement names the settings line"

# committed_settings_check <tree>: line 7 of the COMMITTED .claude/settings.json of the tree. The working copy is
# not read: a skip-worktree copy may hold another value. Without the committed file nothing is counted.
committed_settings_check() {
  local blob
  if ! blob="$(git -C "$1" show HEAD:.claude/settings.json 2>/dev/null)"; then
    echo 'DEFERRED (owner-consent): HARNESS_TEST_ONLY=test-retro-coverage bash tools/tests/run.sh # committed settings not readable'
    return 0
  fi
  t_assert_eq '  "cleanupPeriodDays": 1,' "$(printf '%s\n' "$blob" | sed -n 7p)" \
    "the settings line the statement cites still holds the setting"
}

# probe_settings_check <tree>: the check on its own counters; prints its output, then "<passed> <failed>".
probe_settings_check() {
  (
    T_PASS=0 T_FAIL=0
    committed_settings_check "$1"
    echo "$T_PASS $T_FAIL"
  ) 2>&1
}

# write_settings <tree> <days>: a scratch settings file whose line 7 holds the value.
write_settings() {
  mkdir -p "$1/.claude"
  printf '{\n  "a": 1,\n  "b": 2,\n  "c": 3,\n  "d": 4,\n  "e": 5,\n  "cleanupPeriodDays": %s,\n  "f": 6\n}\n' \
    "$2" >"$1/.claude/settings.json"
}

# commit_settings <tree>: the per-user excludes file applies even without a global config, so it is turned off.
commit_settings() {
  git -C "$1" -c core.excludesFile=/dev/null add .claude/settings.json
  git -C "$1" commit -q -m settings
}

committed_settings_check "$repo_root"

write_settings "$work/cs-other" 1
git -C "$work/cs-other" init -q
commit_settings "$work/cs-other"
write_settings "$work/cs-other" 30
t_assert_eq '1 0' "$(probe_settings_check "$work/cs-other")" \
  "another value in the working copy does not change the comparison"

write_settings "$work/cs-changed" 30
git -C "$work/cs-changed" init -q
commit_settings "$work/cs-changed"
write_settings "$work/cs-changed" 1
out="$(probe_settings_check "$work/cs-changed")"
t_assert_eq '0 1' "${out##*$'\n'}" "a changed committed line fails the comparison"

write_settings "$work/cs-nogit" 1
printf 'gitdir: %s\n' "$work/absent-git-dir" >"$work/cs-nogit/.git"
t_assert_eq $'DEFERRED (owner-consent): HARNESS_TEST_ONLY=test-retro-coverage bash tools/tests/run.sh # committed settings not readable\n0 0' \
  "$(probe_settings_check "$work/cs-nogit")" \
  "without a readable git directory the comparison is deferred and not counted"

# Transcripts are never present: a directory with only a note is absent, one with a session is partial.
tr_home="$(fresh_world transcripts)"
tr_dir="$tr_home/.claude/projects/$(enc_of "$tr_home/Projects/none")"
mkdir -p "$tr_dir"
printf 'note\n' >"$tr_dir/notes.txt"
collect_cov "$tr_home" "$work/out-tr-note"
t_assert_eq absent "$(cov "$work/out-tr-note/coverage.json" 'd["projects"]["none"]["sources"]["Claude Code transcripts"]')" \
  "a transcript directory without a session file is absent"
printf '{"type":"summary"}\n' >"$tr_dir/session.jsonl"
collect_cov "$tr_home" "$work/out-tr-session"
t_assert_eq partial "$(cov "$work/out-tr-session/coverage.json" 'd["projects"]["none"]["sources"]["Claude Code transcripts"]')" \
  "a transcript directory with a session file is partial"
t_assert_eq "[]" "$(cov "$work/out-tr-session/coverage.json" '[k for k, p in d["projects"].items() if p["sources"]["Claude Code transcripts"] == "present"]')" \
  "no project reports transcripts as present"

# ---------------------------------------------------------------- omitted-name check

CK_OUT=""
CK_RC=0

# check_file <json>: runs retro_coverage_check through the scratch plugin tree; stdout and stderr land in CK_OUT,
# the exit code in CK_RC.
check_file() {
  CK_RC=0
  CK_OUT="$(h_timeout 30 "$BASH_BIN" -c ". \"\$1\"; . \"\$2\"; retro_coverage_check \"\$3\"" _ \
    "$plug/lib/retro-common.sh" "$plug/lib/retro-coverage.sh" "$1" 2>&1)" || CK_RC=$?
}

# mutate <in.json> <out.json> <wrap 0|1> <op none|delete|set> <project> <source> <value>: copies the fragment with
# one source key deleted or set to a value, optionally wrapped under the key "coverage".
mutate() {
  python3 -I -c 'import json, sys
src, dst, wrap, op, proj, name, val = sys.argv[1:8]
with open(src, encoding="utf-8") as fh:
    d = json.load(fh)
if op == "delete":
    del d["projects"][proj]["sources"][name]
elif op == "set":
    d["projects"][proj]["sources"][name] = val
if wrap == "1":
    d = {"coverage": d}
with open(dst, "w", encoding="utf-8") as fh:
    json.dump(d, fh)' "$@"
}

check_file "$BASE"
t_assert_eq 0 "$CK_RC" "check accepts the real fragment: $CK_OUT"
mutate "$BASE" "$work/ck-wrapped.json" 1 none full state.json x
check_file "$work/ck-wrapped.json"
t_assert_eq 0 "$CK_RC" "check accepts a retro-metrics.json shaped file: $CK_OUT"

for name in "${SRC_LIST[@]}"; do
  mutate "$BASE" "$work/ck-del.json" 0 delete partial "$name" x
  check_file "$work/ck-del.json"
  t_assert_eq 1 "$CK_RC" "check fails when the row partial omits $name"
  t_assert_contains "$CK_OUT" "partial: missing source $name" "check names the omitted source $name"
  t_assert_not_contains "$CK_OUT" "Traceback" "check does not crash on the omitted source $name"
  t_assert_not_contains "$CK_OUT" "bad value for" "an omitted source $name is not reported as a bad value"
done

mutate "$BASE" "$work/ck-del-wrapped.json" 1 delete full 'git history' x
check_file "$work/ck-del-wrapped.json"
t_assert_eq 1 "$CK_RC" "check fails on a wrapped file with an omitted source"
t_assert_contains "$CK_OUT" "missing source" "check reports the omitted source of a wrapped file"

mutate "$BASE" "$work/ck-bad.json" 0 set none state.json maybe
check_file "$work/ck-bad.json"
t_assert_eq 1 "$CK_RC" "check fails on a value outside the vocabulary"
t_assert_contains "$CK_OUT" "bad value for" "check names the bad value"

printf 'not json CANARY-COVFX-91c4 {\n' >"$work/ck-invalid.json"
check_file "$work/ck-invalid.json"
t_assert_eq 1 "$CK_RC" "check fails on invalid JSON"
t_assert_not_contains "$CK_OUT" 'CANARY-COVFX-91c4' "a failing check never echoes file content"
check_file "$work/ck-does-not-exist.json"
t_assert_eq 1 "$CK_RC" "check fails on a missing file"
printf '[]\n' >"$work/ck-array.json"
check_file "$work/ck-array.json"
t_assert_eq 1 "$CK_RC" "check fails on a top-level array"
printf '{"projects":[]}\n' >"$work/ck-projects-list.json"
check_file "$work/ck-projects-list.json"
t_assert_eq 1 "$CK_RC" "check fails when projects is not an object"
mkfifo "$work/ck.fifo"
check_file "$work/ck.fifo"
t_assert_eq 1 "$CK_RC" "check fails on a FIFO without hanging"

# ---------------------------------------------------------------- stream name families

st_home="$work/w-streams"
build_world "$st_home" "$FX/streams/home"
collect_cov "$st_home" "$work/out-streams"
SJ="$work/out-streams/coverage.json"
t_assert_eq 0 "$RR_RC" "streams run exit code: $RR_ERR"
t_assert_eq present "$(cov "$SJ" 'd["projects"]["onlystreams"]["parts"]["execution/unattended/"]["stage streams"]')" \
  "a sealed stage stream alone is a present stage stream"
t_assert_eq present "$(cov "$SJ" 'd["projects"]["onlystreams"]["parts"][".night/<date>/"]["card streams"]')" \
  "a sealed card stream alone is a present card stream"
t_assert_eq partial "$(cov "$SJ" 'd["projects"]["onlystreams"]["sources"]["execution/unattended/"]')" \
  "streams only: unattended is partial"
t_assert_eq partial "$(cov "$SJ" 'd["projects"]["onlystreams"]["sources"][".night/<date>/"]')" \
  "streams only: night directory is partial"
t_assert_eq 13 "$(cov "$SJ" 'sum(1 for k, v in d["projects"]["onlystreams"]["sources"].items() if v == "absent")')" \
  "streams only: the other 13 sources are absent"
t_assert_eq absent "$(cov "$SJ" 'd["projects"]["onlystreams"]["sources"]["Claude Code transcripts"]')" \
  "streams only: transcripts are absent"

# fam_case <stage|card> <name> <present|absent> [file|empty|link|dir]: one tiny world with a single planted name.
fam_case() {
  local kind="$1" name="$2" want="$3" mode="${4:-file}" w="$work/w-fam" dir expr
  if [ -e "$w" ]; then rmr "$w"; fi
  if [ -e "$work/out-fam" ]; then rmr "$work/out-fam"; fi
  mkdir -p "$w/Projects/p/.tasks/t/execution/unattended" "$w/Projects/p/.night/2026-12-12"
  if [ "$kind" = stage ]; then
    dir="$w/Projects/p/.tasks/t/execution/unattended"
    expr='d["projects"]["p"]["parts"]["execution/unattended/"]["stage streams"]'
  else
    dir="$w/Projects/p/.night/2026-12-12"
    expr='d["projects"]["p"]["parts"][".night/<date>/"]["card streams"]'
  fi
  case "$mode" in
    file) printf 'x\n' >"$dir/$name" ;;
    empty) : >"$dir/$name" ;;
    link)
      printf 'x\n' >"$w/target.txt"
      ln -s "$w/target.txt" "$dir/$name" ;;
    dir) mkdir "$dir/$name" ;;
  esac
  collect_cov "$w" "$work/out-fam"
  t_assert_eq 0 "$RR_RC" "name family run exit code ($kind $name $mode): $RR_ERR"
  t_assert_eq "$want" "$(cov "$work/out-fam/coverage.json" "$expr")" "$kind stream name $name ($mode) is $want"
}

fam_case stage 'build.stdout.jsonl' present
fam_case stage 'build.002.stdout.jsonl' present
fam_case stage 'build.001.stdout.jsonl.zst' present
fam_case stage 'build.stderr.txt' absent
fam_case stage 'build.stdout.jsonl.bak' absent
fam_case stage 'notes.stdout.jsonl.zst.tmp' absent
fam_case stage 'card-x.stdout.jsonl' absent
fam_case stage 'build.01.stdout.jsonl' absent
fam_case card 'card-x.stdout.jsonl' present
fam_case card 'card-x.002.stdout.jsonl.zst' present
fam_case card 'card-id.with.dots.003.stdout.jsonl.zst' present
fam_case card 'card-x.004.stdout.jsonl' present
fam_case card 'card-x.stdout.jsonl.bak' absent
fam_case card 'card-x.stderr.txt' absent
fam_case card 'build.stdout.jsonl' absent
fam_case stage 'build.stdout.jsonl' partial empty
fam_case stage 'build.stdout.jsonl' absent link
fam_case stage 'build.002.stdout.jsonl' absent dir

# ---------------------------------------------------------------- FIFO and secret safety, read-only proof

sf_home="$(fresh_world safety)"
sf_proj="$sf_home/Projects/full"
mkfifo "$sf_proj/.env" "$sf_proj/id_rsa"
rm "$sf_proj/.tasks/job-two/state.json"
mkfifo "$sf_proj/.tasks/job-two/state.json"
rm "$sf_proj/.night/2026-12-12/report.md"
mkfifo "$sf_proj/.night/2026-12-12/report.md"
mkfifo "$sf_proj/.tasks/job-one/critique/x.md"
sf_snap="$(snapshot "$sf_home/Projects")"
sf_porc="$(porcelain "$sf_proj")"
sf_out="$work/out-safety"
RR_LIMIT=20
collect_cov "$sf_home" "$sf_out"
RR_LIMIT=60
SF="$sf_out/coverage.json"
t_assert_eq 0 "$RR_RC" "run over FIFOs exits 0 without hanging: $RR_ERR"
t_assert_eq partial "$(cov "$SF" 'd["projects"]["full"]["sources"]["state.json"]')" "a FIFO state.json counts as absent for that task"
t_assert_eq absent "$(cov "$SF" 'd["projects"]["full"]["parts"][".night/<date>/"]["report.md"]')" "a FIFO report.md is absent"
t_assert_eq partial "$(cov "$SF" 'd["projects"]["full"]["sources"][".night/<date>/"]')" "a FIFO report.md leaves the night directory partial"
t_assert_eq present "$(cov "$SF" 'd["projects"]["full"]["sources"]["critique/*.md"]')" "a FIFO next to critique.md changes nothing"
t_assert_eq "$sf_snap" "$(snapshot "$sf_home/Projects")" "the run over FIFOs leaves the projects unchanged"
t_assert_eq "$sf_porc" "$(porcelain "$sf_proj")" "the run over FIFOs leaves the git state unchanged"
t_assert_eq 0 "$(leak_count "$sf_out" 'CANARY-COVFX-91c4')" "the fragment holds no file content"
t_assert_eq 0 "$(leak_count "$sf_out" "$T_HOME")" "the fragment holds no home path"
t_assert_eq 0 "$(leak_count "$sf_out" "$work")" "the fragment holds no scratch path"

# ---------------------------------------------------------------- determinism

collect_cov "$home0" "$work/out-det1"
collect_cov "$home0" "$work/out-det2"
if cmp -s "$work/out-det1/coverage.json" "$work/out-det2/coverage.json"; then det_state=same; else det_state=differ; fi
t_assert_eq same "$det_state" "two runs give byte-identical fragments"
if cmp -s "$BASE" "$work/out-det1/coverage.json"; then det_state=same; else det_state=differ; fi
t_assert_eq same "$det_state" "a repeated run equals the baseline fragment"

det3="$work/out-det3"
mkdir -p "$det3"
det3_rc=0
h_timeout 60 env LC_ALL=en_US.UTF-8 TZ=Pacific/Kiritimati PYTHONHASHSEED=1 HOME="$home0" \
  HARNESS_RETRO_ROOT_PROJECTS="$home0/Projects" HARNESS_RETRO_ROOT_CLAUDE="$home0/.claude/projects" \
  HARNESS_RETRO_HOME="$T_HH" \
  "$BASH_BIN" -c ". \"\$1\"; . \"\$2\"; retro_collect_coverage \"\$3\"" _ \
  "$plug/lib/retro-common.sh" "$plug/lib/retro-coverage.sh" "$det3" >"$work/det3.out" 2>"$work/det3.err" </dev/null || det3_rc=$?
t_assert_eq 0 "$det3_rc" "direct module run under another locale, zone and hash seed: $(cat "$work/det3.err")"
if cmp -s "$work/out-det1/coverage.json" "$det3/coverage.json"; then det_state=same; else det_state=differ; fi
t_assert_eq same "$det_state" "a run under another locale, zone and hash seed is byte-identical"

collect_cov "$home0" "$work/out-det-later" HARNESS_FAKE_NOW="$((NOW_A + 86400))"
t_assert_eq 0 "$RR_RC" "run with a later clock: $RR_ERR"
if cmp -s "$work/out-det1/coverage.json" "$work/out-det-later/coverage.json"; then det_state=same; else det_state=differ; fi
t_assert_eq same "$det_state" "a different clock gives the same bytes"

# ---------------------------------------------------------------- entry integration and failure path

collect_cov "$home0" "$work/out-fresh/nested/dir"
t_assert_eq 0 "$RR_RC" "the entry creates a missing output directory: $RR_ERR"
t_assert_eq 1 "$([ -f "$work/out-fresh/nested/dir/coverage.json" ] && echo 1 || echo 0)" "coverage.json exists in the created directory"
t_assert_eq coverage.json "$(ls -A "$work/out-fresh/nested/dir")" "the output directory holds exactly one file"

mkdir -p "$work/out-file-parent"
printf 'plain\n' >"$work/out-file-parent/plainfile"
collect_cov "$home0" "$work/out-file-parent/plainfile"
if [ "$RR_RC" -ne 0 ]; then rc_state=nonzero; else rc_state=zero; fi
t_assert_eq nonzero "$rc_state" "an output path that is a regular file fails"
t_assert_eq plainfile "$(ls -A "$work/out-file-parent")" "no coverage.json is produced next to the file"
t_assert_eq plain "$(cat "$work/out-file-parent/plainfile")" "the regular file is left untouched"

# ---------------------------------------------------------------- no network or model call

stubdir="$work/netstubs"
mkdir -p "$stubdir"
for tool in claude curl wget; do
  printf '#!/bin/sh\necho %s >>"%s"\nexit 1\n' "$tool" "$work/net.log" >"$stubdir/$tool"
  chmod +x "$stubdir/$tool"
done
collect_cov "$home0" "$work/out-net" "PATH=$stubdir:$PATH"
t_assert_eq 0 "$RR_RC" "run with stubbed network and model tools exits 0: $RR_ERR"
if [ -s "$work/net.log" ]; then
  t_assert_eq "" "$(cat "$work/net.log")" "a network or model tool was called"
else
  t_assert_eq ok ok "no network or model tool was called"
fi

# ---------------------------------------------------------------- static guard

# static_violations <module-file>: lines that read content or decompress, plus every use of open_ro beyond the one
# allowed line (the check reads its own input file).
static_violations() {
  local f="$1" n a b
  n="$(grep -cE 'read_text|zstd|os\.open|(^|[^A-Za-z0-9_])open\(' "$f" || true)"
  a="$(grep -c 'open_ro' "$f" || true)"
  b=$((a - 1))
  if [ "$b" -lt 0 ]; then b=0; fi
  echo $((n + b))
}

MOD="$PLUG_SRC/lib/retro-coverage.sh"
t_assert_eq 0 "$(static_violations "$MOD")" "static guard: the module never reads project content"
cp "$MOD" "$work/mod-read.sh"
printf 'x = read_text(p)\n' >>"$work/mod-read.sh"
if [ "$(static_violations "$work/mod-read.sh")" -gt 0 ]; then guard_state=flagged; else guard_state=missed; fi
t_assert_eq flagged "$guard_state" "negative control: the guard flags an injected content read"
cp "$MOD" "$work/mod-open.sh"
printf 'fh2 = open_ro(p)\n' >>"$work/mod-open.sh"
if [ "$(static_violations "$work/mod-open.sh")" -gt 0 ]; then guard_state=flagged; else guard_state=missed; fi
t_assert_eq flagged "$guard_state" "negative control: the guard flags a second open_ro use"

t_assert_eq 1 "$(grep -c "<<'PYEOF'" "$MOD")" "the module holds exactly one Python heredoc"
if sed -n "/<<'PYEOF'/,/^PYEOF\$/p" "$MOD" | sed '1d;$d' | python3 -I -c 'import ast, sys; ast.parse(sys.stdin.read())'; then
  py_state=parses
else
  py_state=broken
fi
t_assert_eq parses "$py_state" "the Python of the module parses"

t_summary
