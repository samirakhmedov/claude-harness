#!/usr/bin/env bash
# Tests for plugins/harness/lib/retro-quality.sh through the real entry
# (harness-retro collect quality --out <dir>) from a scratch copy of the plugin tree. The module is the real
# file, never a stub, so its only Python block runs in every case. Fixtures live under fixtures/retro/quality;
# directories whose runtime name starts with a dot are stored as dot-* (the repository ignores .tasks/) and
# renamed after the copy. Secret-named files and FIFOs are created at runtime only, with names assembled from
# variables. Every run of the tool goes through h_timeout; a FIFO opened by mistake would otherwise hang the
# suite. All mutations apply to scratch copies. No network and no model call is made.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/retro/quality"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-quality.sh"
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

unset HARNESS_FAKE_NOW || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0

NOW_A=1797069600 # 2026-12-12T10:00:00Z

# ---------------------------------------------------------------- helpers

# build_home <dir> <fixture-subdir>: copies the fixture home and renames dot-* entries.
build_home() {
  local d="$1" sub="$2" p b
  mkdir -p "$d"
  cp -R "$FX/$sub/." "$d/"
  find "$d" -depth -name 'dot-*' | while IFS= read -r p; do
    b="${p##*/}"
    mv "$p" "${p%/*}/.${b#dot-}"
  done
}

# make_plugin <dir>: scratch plugin tree with the real entry, the shared helpers and the real module.
make_plugin() {
  local d="$1" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$PLUG_SRC/bin/harness-retro" "$d/bin/harness-retro"
  for f in portable.sh capabilities.sh retro-common.sh retro-quality.sh; do
    cp "$PLUG_SRC/lib/$f" "$d/lib/$f"
  done
  chmod +x "$d/bin/harness-retro"
}

T_HOME=""
T_HH=""
RR_RC=0
RR_OUT=""
RR_ERR=""

# run_retro <plugin-dir> [VAR=value ...] -- [args ...]: runs the entry under h_timeout with explicit HOME and
# HARNESS_HOME (T_HOME, T_HH). Extra VAR=value words override the defaults. Sets RR_RC, RR_OUT, RR_ERR.
run_retro() {
  local plug="$1" envs=()
  shift
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  if [ $# -gt 0 ]; then shift; fi
  RR_RC=0
  h_timeout "${RR_LIMIT:-60}" env \
    HOME="$T_HOME" HARNESS_HOME="$T_HH" HARNESS_FAKE_NOW="$NOW_A" \
    ${envs[@]+"${envs[@]}"} \
    "$BASH_BIN" "$plug/bin/harness-retro" "$@" >"$work/rr.out" 2>"$work/rr.err" </dev/null || RR_RC=$?
  RR_OUT="$(cat "$work/rr.out")"
  RR_ERR="$(cat "$work/rr.err")"
}

# run_q <plugin-dir> <out-dir> [VAR=value ...]: the quality collector through the real entry.
run_q() {
  local plug="$1" out="$2"
  shift 2
  run_retro "$plug" ${@+"$@"} -- collect quality --out "$out"
}

# snapshot <path...>: entry names plus a digest per regular file.
snapshot() {
  local r f
  for r in "$@"; do
    if [ ! -e "$r" ]; then
      echo "absent $r"
      continue
    fi
    find "$r" -print | LC_ALL=C sort
    find "$r" -type f -print | LC_ALL=C sort | while IFS= read -r f; do
      shasum "$f"
    done
  done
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

# pyjson <file> <python expression over d>: prints the value of the expression as compact sorted JSON.
pyjson() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
print(json.dumps(eval(sys.argv[2]), sort_keys=True, separators=(",", ":")))' "$1" "$2"
}

# rj <num> <den> <rate>: the compact sorted JSON of a rate object; the word null gives a null rate.
rj() {
  if [ "$3" = null ]; then
    printf '{"den":%s,"num":%s,"rate":null}' "$2" "$1"
  else
    printf '{"den":%s,"num":%s,"rate":"%s"}' "$2" "$1" "$3"
  fi
}

# q <text>: a JSON string literal of a plain text.
q() {
  printf '"%s"' "$1"
}

# pexpr <project|overall> <dotted.key>: the python expression selecting that value of the fragment.
pexpr() {
  local expr rest part
  if [ "$1" = overall ]; then
    expr='d["overall"]'
  else
    expr="[p for p in d[\"projects\"] if p[\"project\"] == \"$1\"][0]"
  fi
  rest="$2"
  while :; do
    part="${rest%%.*}"
    expr="${expr}[\"$part\"]"
    [ "$part" != "$rest" ] || break
    rest="${rest#*.}"
  done
  printf '%s' "$expr"
}

# pj <fragment> <project|overall> <dotted.key>: that value as compact sorted JSON.
pj() {
  pyjson "$1" "$(pexpr "$2" "$3")"
}

# pk <fragment> <project|overall> <dotted.key>: the sorted keys of that object as compact JSON.
pk() {
  pyjson "$1" "sorted($(pexpr "$2" "$3"))"
}

# chk <fragment> <project|overall> <dotted.key> <expected-json> [prefix]: one fixed-text assertion.
chk() {
  local pre="${5:+$5 }"
  t_assert_eq "$4" "$(pj "$1" "$2" "$3")" "$pre$2 $3"
}

# edit_file <file> <from> <to>: replaces the first occurrence with bash expansion; fails when absent.
edit_file() {
  local f="$1" from="$2" to="$3" c
  c="$(cat "$f")"
  case "$c" in
    *"$from"*) ;;
    *)
      echo "edit_file: [$from] is absent from $f" >&2
      return 1
      ;;
  esac
  printf '%s\n' "${c/$from/$to}" >"$f"
}

# fresh <name>: a new scratch home built from the rich fixture; sets T_HOME and T_HH.
fresh() {
  T_HOME="$work/home-$1"
  T_HH="$work/hh-$1"
  build_home "$T_HOME" home
  mkdir -p "$T_HH"
}

# bare <name>: a new scratch home without any fixture content; sets T_HOME and T_HH.
bare() {
  T_HOME="$work/home-$1"
  T_HH="$work/hh-$1"
  mkdir -p "$T_HOME" "$T_HH"
}

PA="$work/home-case1/Projects/proja"
P_REAL="$work/plug"
make_plugin "$P_REAL"

# ---------------------------------------------------------------- case 1: the rich home

T_HOME="$work/home-case1"
T_HH="$work/hh-case1"
build_home "$T_HOME" home
mkdir -p "$T_HH"
out1="$work/out1"
run_q "$P_REAL" "$out1"
t_assert_eq 0 "$RR_RC" "rich home: exit 0: $RR_ERR"
f1="$out1/quality.json"
t_assert_eq 1 "$(pyjson "$f1" 'd["schema"]')" "rich home: schema"
t_assert_eq '[]' "$(pyjson "$f1" 'd["deferred"]')" "rich home: deferred is empty"
t_assert_eq '[]' "$(pyjson "$f1" 'd["unreadable"]')" "rich home: unreadable is empty"
t_assert_eq '["critic","deferred","owner_found_defects","plan_defects","rework","smoke","verifier"]' \
  "$(pyjson "$f1" 'sorted(d["definitions"])')" "rich home: the seven definitions"
t_assert_eq '["proja","projb"]' "$(pyjson "$f1" '[p["project"] for p in d["projects"]]')" "rich home: project names"
t_assert_eq 1 "$(grep -c 'Round 2' "$PA/.tasks/job-b/verification/verification.md")" \
  "negative control: the fixture holds the Round 2 report"
t_assert_eq 1 "$(test -d "$PA/.tasks" && echo 1 || echo 0)" "negative control: the dot rename happened"

CIT_A="projects/proja/.night/2026-12-10/report.md"
CIT_B="projects/projb/.night/2026-12-09/report.md"

# proja
t_assert_eq "$(rj 2 3 0.6667)" "$(pj "$f1" proja verifier.tasks)" "proja verifier.tasks"
t_assert_eq "$(rj 1 5 0.2000)" "$(pj "$f1" proja verifier.rounds)" "proja verifier.rounds"
chk "$f1" proja critic.plan "$(rj 1 3 0.3333)"
chk "$f1" proja critic.spec "$(rj 0 1 0.0000)"
t_assert_eq '["plan","spec"]' "$(pk "$f1" proja critic)" "proja critic keys"
chk "$f1" proja plan_defects.tasks "$(rj 1 2 0.5000)"
chk "$f1" proja plan_defects.defects 1
chk "$f1" proja plan_defects.decisions 2
chk "$f1" proja smoke.merges 3
chk "$f1" proja smoke.smoke_runs 4
chk "$f1" proja smoke.smoke_red 1
chk "$f1" proja smoke.reverts 1
chk "$f1" proja smoke.revert_unfinished 0
chk "$f1" proja smoke.smoke_red_rate "$(rj 1 4 0.2500)"
chk "$f1" proja smoke.revert_rate "$(rj 1 3 0.3333)"
chk "$f1" proja smoke.citations.smoke_runs "$(q "$CIT_A:2")"
chk "$f1" proja smoke.citations.smoke_red "$(q "$CIT_A:3")"
chk "$f1" proja smoke.citations.reverts "$(q "$CIT_A:4")"
chk "$f1" proja smoke.citations.revert_unfinished null
chk "$f1" proja owner_found_defects.count 1
chk "$f1" proja owner_found_defects.ids '["c-bug1"]'
chk "$f1" proja deferred.per_task '[{"count":0,"task":"job-a"},{"count":0,"task":"job-b"},{"count":2,"task":"job-c"}]'
chk "$f1" proja deferred.total 2
chk "$f1" proja rework.typed 1
chk "$f1" proja rework.stepped_back 1
chk "$f1" proja rework.ids '["c-back1","c-rw1"]'

# projb
chk "$f1" projb verifier.tasks "$(rj 1 2 0.5000)"
chk "$f1" projb verifier.rounds "$(rj 3 4 0.7500)"
t_assert_eq '["build","plan"]' "$(pk "$f1" projb critic)" "projb critic keys"
chk "$f1" projb critic.build "$(rj 1 2 0.5000)"
chk "$f1" projb critic.plan "$(rj 0 1 0.0000)"
chk "$f1" projb plan_defects.tasks "$(rj 1 2 0.5000)"
chk "$f1" projb plan_defects.defects 2
chk "$f1" projb plan_defects.decisions 0
chk "$f1" projb smoke.merges 1
chk "$f1" projb smoke.smoke_runs 2
chk "$f1" projb smoke.smoke_red 1
chk "$f1" projb smoke.reverts 0
chk "$f1" projb smoke.revert_unfinished 1
chk "$f1" projb smoke.smoke_red_rate "$(rj 1 2 0.5000)"
chk "$f1" projb smoke.revert_rate "$(rj 0 1 0.0000)"
chk "$f1" projb smoke.citations.revert_unfinished "$(q "$CIT_B:4")"
chk "$f1" projb owner_found_defects.count 0
chk "$f1" projb owner_found_defects.ids '[]'
chk "$f1" projb deferred.per_task '[{"count":0,"task":"job-x"},{"count":1,"task":"job-y"}]'
chk "$f1" projb deferred.total 1
chk "$f1" projb rework.typed 0
chk "$f1" projb rework.stepped_back 0
chk "$f1" projb rework.ids '[]'

# overall
chk "$f1" overall verifier.tasks "$(rj 3 5 0.6000)"
chk "$f1" overall verifier.rounds "$(rj 4 9 0.4444)"
chk "$f1" overall critic.plan "$(rj 1 4 0.2500)"
chk "$f1" overall critic.spec "$(rj 0 1 0.0000)"
chk "$f1" overall critic.build "$(rj 1 2 0.5000)"
chk "$f1" overall plan_defects.tasks "$(rj 2 4 0.5000)"
chk "$f1" overall plan_defects.defects 3
chk "$f1" overall plan_defects.decisions 2
chk "$f1" overall smoke.merges 4
chk "$f1" overall smoke.smoke_runs 6
chk "$f1" overall smoke.smoke_red 2
chk "$f1" overall smoke.reverts 1
chk "$f1" overall smoke.revert_unfinished 1
chk "$f1" overall smoke.smoke_red_rate "$(rj 2 6 0.3333)"
chk "$f1" overall smoke.revert_rate "$(rj 1 4 0.2500)"
chk "$f1" overall smoke.citations.smoke_runs "$(q "$CIT_A:2")"
chk "$f1" overall smoke.citations.revert_unfinished "$(q "$CIT_B:4")"
chk "$f1" overall owner_found_defects.count 1
chk "$f1" overall deferred.total 3
chk "$f1" overall rework.typed 1
chk "$f1" overall rework.stepped_back 1

BASE_PLAN="$(pj "$f1" proja critic.plan)"
BASE_OWNER="$(pj "$f1" proja owner_found_defects)"
BASE_OVERALL="$(pyjson "$f1" 'd["overall"]')"
BASE_PROJECTS="$(pyjson "$f1" 'd["projects"]')"

# ---------------------------------------------------------------- case 2: acceptance mutations

# (a) the critic FAIL task is removed
fresh mut-a
rm -f "$T_HOME/Projects/proja/.tasks/job-b/critique/critique.md" \
  "$T_HOME/Projects/proja/.tasks/job-b/critique/critique-round1.md"
out2a="$work/out2a"
run_q "$P_REAL" "$out2a"
t_assert_eq 0 "$RR_RC" "mutation a: exit 0: $RR_ERR"
f2a="$out2a/quality.json"
chk "$f2a" proja critic.plan "$(rj 0 1 0.0000)" "mutation a"
if [ "$(pj "$f2a" proja critic.plan)" != "$BASE_PLAN" ]; then
  t_assert_eq ok ok "mutation a: the proja critic.plan rate differs from the rich home"
else
  t_assert_eq differs same "mutation a: the proja critic.plan rate differs from the rich home"
fi
chk "$f2a" overall critic.plan "$(rj 0 2 0.0000)" "mutation a"
chk "$f2a" proja critic.spec "$(rj 0 1 0.0000)" "mutation a"
chk "$f2a" proja owner_found_defects "$BASE_OWNER" "mutation a unrelated"

# (b) PASS becomes FAIL in the job-a critique
fresh mut-b
if ! edit_file "$T_HOME/Projects/proja/.tasks/job-a/critique/critique.md" PASS FAIL; then
  t_assert_eq edited "edit failed" "mutation b: the PASS verdict is present"
fi
out2b="$work/out2b"
run_q "$P_REAL" "$out2b"
t_assert_eq 0 "$RR_RC" "mutation b: exit 0: $RR_ERR"
f2b="$out2b/quality.json"
chk "$f2b" proja critic.plan "$(rj 2 3 0.6667)" "mutation b"
chk "$f2b" proja owner_found_defects "$BASE_OWNER" "mutation b unrelated"

# (c) Round 2 becomes Round 1 in the job-b verification
fresh mut-c
if ! edit_file "$T_HOME/Projects/proja/.tasks/job-b/verification/verification.md" 'Round 2' 'Round 1'; then
  t_assert_eq edited "edit failed" "mutation c: the Round 2 header is present"
fi
out2c="$work/out2c"
run_q "$P_REAL" "$out2c"
t_assert_eq 0 "$RR_RC" "mutation c: exit 0: $RR_ERR"
f2c="$out2c/quality.json"
chk "$f2c" proja verifier.tasks "$(rj 3 3 1.0000)" "mutation c"
chk "$f2c" proja owner_found_defects "$BASE_OWNER" "mutation c unrelated"

# (d) the REVERT card-b line is removed from the first proja report
fresh mut-d
rep_d="$T_HOME/Projects/proja/.night/2026-12-10/report.md"
grep -v 'REVERT card-b' "$rep_d" >"$work/report-d.tmp" || true
mv "$work/report-d.tmp" "$rep_d"
t_assert_eq 0 "$(grep -c 'REVERT card-b' "$rep_d" || true)" "mutation d: the REVERT card-b line is gone"
out2d="$work/out2d"
run_q "$P_REAL" "$out2d"
t_assert_eq 0 "$RR_RC" "mutation d: exit 0: $RR_ERR"
f2d="$out2d/quality.json"
chk "$f2d" proja smoke.reverts 0 "mutation d"
chk "$f2d" proja smoke.revert_rate "$(rj 0 3 0.0000)" "mutation d"
chk "$f2d" proja smoke.citations.reverts null "mutation d"
chk "$f2d" proja owner_found_defects "$BASE_OWNER" "mutation d unrelated"

# ---------------------------------------------------------------- case 3: tolerance

fresh tol
tasks3="$T_HOME/Projects/proja/.tasks"
mkdir -p "$tasks3/job-bad" "$tasks3/job-arr" "$tasks3/job-big/critique"
printf '{not json' >"$tasks3/job-bad/state.json"
printf '[1,2]' >"$tasks3/job-arr/state.json"
{
  printf '# Critique Report - Round 1\n\n## Verdict\nPASS\n'
  dd if=/dev/zero bs=1024 count=1025 2>/dev/null | tr '\0' 'x'
} >"$tasks3/job-big/critique/critique.md"
out3="$work/out3"
run_q "$P_REAL" "$out3"
t_assert_eq 0 "$RR_RC" "tolerance: exit 0: $RR_ERR"
f3="$out3/quality.json"
t_assert_eq 3 "$(pyjson "$f3" 'len(d["unreadable"])')" "tolerance: three unreadable entries"
t_assert_eq '[{"path":"projects/proja/.tasks/job-arr/state.json","reason":"not a JSON object"},{"path":"projects/proja/.tasks/job-bad/state.json","reason":"not valid JSON"},{"path":"projects/proja/.tasks/job-big/critique/critique.md","reason":"size cap reached"}]' \
  "$(pyjson "$f3" 'd["unreadable"]')" "tolerance: unreadable paths and reasons"
t_assert_eq "$BASE_OVERALL" "$(pyjson "$f3" 'd["overall"]')" "tolerance: overall equals the rich home"
t_assert_eq "$BASE_PROJECTS" "$(pyjson "$f3" 'd["projects"]')" "tolerance: projects equal the rich home"

# ---------------------------------------------------------------- case 4: empty and missing roots

bare empty
mkdir -p "$T_HOME/Projects"
out4a="$work/out4a"
run_q "$P_REAL" "$out4a"
t_assert_eq 0 "$RR_RC" "empty root: exit 0: $RR_ERR"
f4a="$out4a/quality.json"
t_assert_eq '[]' "$(pyjson "$f4a" 'd["projects"]')" "empty root: no projects"
t_assert_eq '[]' "$(pyjson "$f4a" 'd["unreadable"]')" "empty root: nothing unreadable"
chk "$f4a" overall verifier.tasks "$(rj 0 0 null)" "empty root"
chk "$f4a" overall smoke.smoke_red_rate "$(rj 0 0 null)" "empty root"

bare noroot
out4n="$work/out4n"
run_q "$P_REAL" "$out4n"
t_assert_eq 0 "$RR_RC" "missing root: exit 0: $RR_ERR"
f4n="$out4n/quality.json"
t_assert_eq '[]' "$(pyjson "$f4n" 'd["projects"]')" "missing root: no projects"
t_assert_eq '[]' "$(pyjson "$f4n" 'd["unreadable"]')" "missing root: nothing unreadable"
chk "$f4n" overall verifier.tasks "$(rj 0 0 null)" "missing root"
chk "$f4n" overall smoke.smoke_red_rate "$(rj 0 0 null)" "missing root"

# (b) a project with one merged task and no night directory
STATE_T1='{"task_id":"t1","status":"done","merge":{"from":"t1","to":"main","main":"main"}}'
bare nonight
mkdir -p "$T_HOME/Projects/projc/.tasks/t1"
printf '%s\n' "$STATE_T1" >"$T_HOME/Projects/projc/.tasks/t1/state.json"
out4b="$work/out4b"
run_q "$P_REAL" "$out4b"
t_assert_eq 0 "$RR_RC" "no night: exit 0: $RR_ERR"
f4b="$out4b/quality.json"
chk "$f4b" projc smoke.merges 1 "no night"
chk "$f4b" projc smoke.smoke_runs 0 "no night"
chk "$f4b" projc smoke.smoke_red_rate "$(rj 0 0 null)" "no night"
chk "$f4b" projc smoke.revert_rate "$(rj 0 1 0.0000)" "no night"
chk "$f4b" projc smoke.citations '{"revert_unfinished":null,"reverts":null,"smoke_red":null,"smoke_runs":null}' "no night"

# (c) a project with a red smoke run whose revert did not finish
bare unfinished
mkdir -p "$T_HOME/Projects/projd/.tasks/t1" "$T_HOME/Projects/projd/.night/2026-12-12"
printf '%s\n' "$STATE_T1" >"$T_HOME/Projects/projd/.tasks/t1/state.json"
cat >"$T_HOME/Projects/projd/.night/2026-12-12/report.md" <<'REPEOF'
# Night report 2026-12-12
SMOKE card-z: RED (exit 1, log smoke-card-z.log); reverting exactly the merge 4444444
REVERT card-z: FAILED, the owner must revert 4444444 by hand (rollback tag: night-start-x)
REPEOF
out4c="$work/out4c"
run_q "$P_REAL" "$out4c"
t_assert_eq 0 "$RR_RC" "unfinished revert: exit 0: $RR_ERR"
f4c="$out4c/quality.json"
chk "$f4c" projd smoke.smoke_runs 1 "unfinished revert"
chk "$f4c" projd smoke.smoke_red 1 "unfinished revert"
chk "$f4c" projd smoke.smoke_red_rate "$(rj 1 1 1.0000)" "unfinished revert"
chk "$f4c" projd smoke.reverts 0 "unfinished revert"
chk "$f4c" projd smoke.revert_unfinished 1 "unfinished revert"
chk "$f4c" projd smoke.revert_rate "$(rj 0 1 0.0000)" "unfinished revert"

# ---------------------------------------------------------------- case 5: secret-named files and FIFOs

SEC_ENV=".env"
SEC_RSA="id_rsa"
SEC_KEYS=".keys"
SEC_DIR="secrets"
fresh sec
tasks5="$T_HOME/Projects/proja/.tasks"
mkfifo "$tasks5/job-a/critique/$SEC_ENV" "$tasks5/job-a/critique/$SEC_RSA"
mkdir -p "$tasks5/$SEC_KEYS" "$tasks5/$SEC_DIR/verification" "$tasks5/job-fifo/critique"
printf '# Verification Report - Round 5\n\nVerdict: FAIL\n\nCANARYSECRET\n' \
  >"$tasks5/$SEC_DIR/verification/verification.md"
mkfifo "$tasks5/job-fifo/critique/critique.md"
out5="$work/out5"
RR_LIMIT=30 run_q "$P_REAL" "$out5"
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "run over FIFOs finished"
fi
t_assert_eq 0 "$RR_RC" "secrets: exit 0: $RR_ERR"
f5="$out5/quality.json"
t_assert_eq "$(pj "$f1" overall verifier.tasks)" "$(pj "$f5" overall verifier.tasks)" \
  "secrets: the secrets directory is not read, overall verifier.tasks is unchanged"
t_assert_eq 0 "$(leak_count "$out5" CANARYSECRET)" "secrets: the canary is absent from the output tree"
t_assert_not_contains "$RR_OUT" CANARYSECRET "secrets: the canary is absent from stdout"
t_assert_not_contains "$RR_ERR" CANARYSECRET "secrets: the canary is absent from stderr"
t_assert_eq '[{"path":"projects/proja/.tasks/job-fifo/critique/critique.md","reason":"not a regular file"}]' \
  "$(pyjson "$f5" 'd["unreadable"]')" "secrets: only the FIFO critique is unreadable"
unr5="$(pyjson "$f5" 'd["unreadable"]')"
for needle in "$SEC_ENV" "$SEC_RSA" "$SEC_KEYS" "$SEC_DIR"; do
  t_assert_not_contains "$unr5" "$needle" "secrets: [$needle] absent from unreadable"
  t_assert_not_contains "$RR_OUT$RR_ERR" "$needle" "secrets: [$needle] absent from stdout and stderr"
done
t_assert_eq 1 "$(grep -c CANARYSECRET "$tasks5/$SEC_DIR/verification/verification.md")" \
  "negative control: the canary file exists in the input"

# ---------------------------------------------------------------- case 6: read-only and determinism

fresh det
snap_before="$(snapshot "$T_HOME")"
t_assert_contains "$snap_before" "/Projects/proja/.tasks/job-a/state.json" \
  "negative control: the snapshot lists a fixture file"
out6a="$work/out6a"
out6b="$work/out6b"
out6c="$work/out6c"
out6d="$work/out6d"
run_q "$P_REAL" "$out6a"
t_assert_eq 0 "$RR_RC" "determinism: first run exits 0: $RR_ERR"
snap_after="$(snapshot "$T_HOME")"
t_assert_eq "$snap_before" "$snap_after" "the scratch home is unchanged after a run"
run_q "$P_REAL" "$out6b"
t_assert_eq 0 "$RR_RC" "determinism: second run exits 0: $RR_ERR"
run_q "$P_REAL" "$out6c" PYTHONHASHSEED=0
t_assert_eq 0 "$RR_RC" "determinism: PYTHONHASHSEED=0 run exits 0: $RR_ERR"
run_q "$P_REAL" "$out6d" PYTHONHASHSEED=1
t_assert_eq 0 "$RR_RC" "determinism: PYTHONHASHSEED=1 run exits 0: $RR_ERR"
for n in b c d; do
  cmp_rc=0
  cmp -s "$out6a/quality.json" "$work/out6$n/quality.json" || cmp_rc=$?
  t_assert_eq 0 "$cmp_rc" "quality.json is byte-identical (run $n)"
done
t_assert_eq 1 "$(test -s "$out6a/quality.json" && echo 1 || echo 0)" "negative control: the compared file is not empty"
cp "$out6a/quality.json" "$work/quality-changed.json"
printf ' ' >>"$work/quality-changed.json"
cmp_rc=0
cmp -s "$out6a/quality.json" "$work/quality-changed.json" || cmp_rc=$?
t_assert_eq 1 "$cmp_rc" "negative control: cmp reports a changed file"

# ---------------------------------------------------------------- case 7: static scan of the module

NET_RE='curl|wget|socket|urllib|http\.client|requests|ftplib|smtplib|telnetlib|xmlrpc|import ssl|(^|[^A-Za-z0-9_])ssl\.|(^|[^A-Za-z0-9_])nc([^A-Za-z0-9_]|$)'
scan_out="$(grep -nE "$NET_RE" "$MODULE" || true)"
t_assert_eq "" "$scan_out" "static scan: no network tool or module in the collector"
printf 'import urllib.request\n' >"$work/planted-net.txt"
scan_out="$(grep -nE "$NET_RE" "$work/planted-net.txt" || true)"
if [ -n "$scan_out" ]; then
  t_assert_eq ok ok "negative control: the scan reports a planted network import"
else
  t_assert_eq hit none "negative control: the scan reports a planted network import"
fi
t_assert_eq 1 "$(grep -c "<<'PYEOF'" "$MODULE")" "static scan: exactly one Python block"
for pat in 'shell=True' 'os.system' 'eval(' 'exec(' 'subprocess' 'git_run'; do
  t_assert_eq 0 "$(grep -c -F -e "$pat" "$MODULE" || true)" "static scan: no [$pat] in the collector"
done

# the task-id marker pattern is assembled from two variables so that this file does not contain it
pfx_a="HR"
pfx_b="N"
marker_re="${pfx_a}${pfx_b}-[0-9]+"
hits="$(grep -nE -- "$marker_re" "$MODULE" "$here/test-retro-quality.sh" || true)"
t_assert_eq "" "$hits" "static scan: no task-id marker in the module or this test"
hits="$(grep -rnE -- "$marker_re" "$FX" || true)"
t_assert_eq "" "$hits" "static scan: no task-id marker in the fixtures"
printf 'x %s-123 y\n' "${pfx_a}${pfx_b}" >"$work/planted-marker.txt"
hits="$(grep -nE -- "$marker_re" "$work/planted-marker.txt" || true)"
if [ -n "$hits" ]; then
  t_assert_eq ok ok "negative control: the marker scan reports a planted marker"
else
  t_assert_eq hit none "negative control: the marker scan reports a planted marker"
fi

t_summary
