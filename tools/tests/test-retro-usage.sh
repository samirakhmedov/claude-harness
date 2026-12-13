#!/usr/bin/env bash
# Tests for plugins/harness/lib/retro-usage.sh through the real entry (harness-retro collect usage --out <dir>)
# from a scratch copy of the plugin tree. The module is the real file, never a stub, and cases 1 to 11 execute
# its single Python block. Fixtures live under fixtures/retro/usage; directories whose runtime name starts with
# a dot are stored as dot-* (the repository ignores .tasks/) and renamed after the copy. Sealed (zstd) streams,
# secret-named files and FIFOs are created at runtime only. Every run of the tool goes through h_timeout; a FIFO
# opened by mistake would otherwise hang the suite. No network and no model call is made.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/retro/usage"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-usage.sh"
PRICES="$FX/prices.json"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"

tool_missing=0
for tool in mkfifo python3 git shasum zstd; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT HARNESS_RETRO_PRICES || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0

NOW_A=1797069600 # 2026-12-12T10:00:00Z
STREAM_REL=".tasks/job-r/execution/unattended"
PLAN_REL="Projects/proja/.tasks/job-a/execution/unattended/plan.stdout.jsonl"

LEDGER_BASE_A="0.824429802345679019"
SONNET_STEP='["plan","claude-sonnet-4-5",1,3,120,4000]'
HAIKU_STEP='["researcher","claude-haiku-4-5",1,5,0,10]'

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
  for f in portable.sh capabilities.sh retro-common.sh retro-usage.sh; do
    cp "$PLUG_SRC/lib/$f" "$d/lib/$f"
  done
  chmod +x "$d/bin/harness-retro"
}

# put_stream <home> <project> <task> <name> <source-file> <plain|zst>: one stage stream below the project.
put_stream() {
  local dir="$1/Projects/$2/.tasks/$3/execution/unattended"
  mkdir -p "$dir"
  if [ "$6" = zst ]; then
    zstd -q -c "$5" >"$dir/$4"
  else
    cp "$5" "$dir/$4"
  fi
}

# put_resumed <home> <project> <plain|zst>: the two launch files of the resumed stage build of task job-r.
put_resumed() {
  if [ "$3" = zst ]; then
    put_stream "$1" "$2" job-r build.001.stdout.jsonl.zst "$FX/launch/resume-1.jsonl" zst
    put_stream "$1" "$2" job-r build.002.stdout.jsonl.zst "$FX/launch/resume-2.jsonl" zst
  else
    put_stream "$1" "$2" job-r build.001.stdout.jsonl "$FX/launch/resume-1.jsonl" plain
    put_stream "$1" "$2" job-r build.002.stdout.jsonl "$FX/launch/resume-2.jsonl" plain
  fi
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

# run_usage <plugin-dir> <out-dir> [VAR=value ...]: the usage collector through the real entry. The fixture
# price file is the default; a later HARNESS_RETRO_PRICES word overrides it.
run_usage() {
  local plug="$1" out="$2"
  shift 2
  run_retro "$plug" HARNESS_RETRO_PRICES="$PRICES" ${@+"$@"} -- collect usage --out "$out"
}

# new_home <tag>: sets T_HOME and T_HH to fresh scratch directories (T_HOME holds an empty Projects).
new_home() {
  T_HOME="$work/home-$1"
  T_HH="$work/hh-$1"
  mkdir -p "$T_HOME/Projects" "$T_HH"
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

# pyjson <file> <python expression over d>: prints the value as compact sorted JSON. A missing or broken
# fragment prints nothing and never aborts the test, so every assertion still runs and records its failure.
pyjson() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
print(json.dumps(eval(sys.argv[2]), sort_keys=True, separators=(",", ":")))' "$1" "$2" 2>/dev/null || true
}

# pyval <file> <python expression over d>: like pyjson, but a string is printed raw.
pyval() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
v = eval(sys.argv[2])
print(v if isinstance(v, str) else json.dumps(v, sort_keys=True, separators=(",", ":")))' "$1" "$2" 2>/dev/null || true
}

# proj_f <fragment> <project> <subscript>: a value of the project entry, for example '["ledger_total"]["total"]'.
proj_f() {
  pyval "$1" "[p for p in d[\"projects\"] if p[\"project\"]==\"$2\"][0]$3"
}

# stage_f <fragment> <project> <stage> <key>: a field of the stage row.
stage_f() {
  pyval "$1" "[s for s in d[\"stages\"] if s[\"project\"]==\"$2\" and s[\"stage\"]==\"$3\"][0][\"$4\"]"
}

# steps_of <fragment> <project> <stage>: role, model, messages and the three input-side counts, as JSON.
steps_of() {
  pyjson "$1" "[[r[\"role\"],r[\"model\"],r[\"messages\"],r[\"input_tokens\"],r[\"cache_creation_tokens\"],r[\"cache_read_tokens\"]] for r in d[\"steps\"] if r[\"project\"]==\"$2\" and r[\"stage\"]==\"$3\"]"
}

# models_of <fragment> <project> <stage>: model, input, output, cache read, cache creation and cost, as JSON.
models_of() {
  pyjson "$1" "[[m[\"model\"],m[\"input_tokens\"],m[\"output_tokens\"],m[\"cache_read_tokens\"],m[\"cache_creation_tokens\"],m[\"cost\"]] for m in d[\"models\"] if m[\"project\"]==\"$2\" and m[\"stage\"]==\"$3\"]"
}

# bare <fragment> <project>: stages, steps and models of one project without the project field, as sorted JSON.
bare() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
out = {}
for key in ("stages", "steps", "models"):
    out[key] = [{k: v for k, v in r.items() if k != "project"} for r in d[key] if r["project"] == sys.argv[2]]
print(json.dumps(out, sort_keys=True, separators=(",", ":")))' "$1" "$2" 2>/dev/null || true
}

# dec_diff <a> <b>: a minus b as an exact decimal, computed outside the module.
dec_diff() {
  python3 -I -c 'import sys
from decimal import Decimal, getcontext
getcontext().prec = 60
print(format(Decimal(sys.argv[1]) - Decimal(sys.argv[2]), "f"))' "$1" "$2"
}

# ledger_sum <usage.tsv> <spent.tsv>: an independent exact sum of the non-run-card usage rows and all spent rows.
ledger_sum() {
  python3 -I -c 'import sys
from decimal import Decimal, getcontext
getcontext().prec = 60
total = Decimal(0)
with open(sys.argv[1], encoding="utf-8") as fh:
    for line in fh:
        c = line.rstrip("\n").split("\t")
        if len(c) < 5 or c[2] == "run-card":
            continue
        try:
            total += Decimal(c[4])
        except ArithmeticError:
            continue
with open(sys.argv[2], encoding="utf-8") as fh:
    for line in fh:
        c = line.rstrip("\n").split("\t")
        if len(c) < 2:
            continue
        total += Decimal(c[1])
print(format(total, "f"))' "$1" "$2"
}

P_REAL="$work/plug-real"
make_plugin "$P_REAL"

# ---------------------------------------------------------------- case 1: base run

new_home 1
build_home "$T_HOME" home
out1="$work/out1"
run_usage "$P_REAL" "$out1"
t_assert_eq 0 "$RR_RC" "base: exit 0: $RR_ERR"
frag1="$out1/usage.json"
t_assert_eq 1 "$(test -s "$frag1" && echo 1 || echo 0)" "base: usage.json written"
t_assert_eq 1 "$(pyval "$frag1" 'd["schema"]')" "base: schema 1"
t_assert_eq '["proja","projb"]' "$(pyjson "$frag1" '[p["project"] for p in d["projects"]]')" "base: project names"

t_assert_eq "$LEDGER_BASE_A" "$(proj_f "$frag1" proja '["ledger_total"]["total"]')" "proja: ledger total"
t_assert_eq 3 "$(proj_f "$frag1" proja '["ledger_total"]["usage_rows_counted"]')" "proja: usage rows counted"
t_assert_eq 1 "$(proj_f "$frag1" proja '["ledger_total"]["usage_rows_excluded_run_card"]')" "proja: run-card rows excluded"
t_assert_eq 2 "$(proj_f "$frag1" proja '["ledger_total"]["spent_rows"]')" "proja: spent rows"
t_assert_eq 0 "$(proj_f "$frag1" proja '["ledger_total"]["rejected"]')" "proja: nothing rejected"
t_assert_eq complete "$(proj_f "$frag1" proja '["recomputed_stage_cost"]["state"]')" "proja: figure 2 complete"
t_assert_eq 0.003127 "$(proj_f "$frag1" proja '["recomputed_stage_cost"]["total"]')" "proja: figure 2 total"
t_assert_eq null "$(proj_f "$frag1" proja '["recomputed_stage_cost"]["reason"]')" "proja: figure 2 has no reason"
t_assert_eq 1 "$(proj_f "$frag1" proja '["recomputed_stage_cost"]["stages_priced"]')" "proja: one stage priced"
t_assert_eq 0 "$(proj_f "$frag1" proja '["recomputed_stage_cost"]["stages_unpriced"]')" "proja: no stage unpriced"

t_assert_eq 0.25 "$(proj_f "$frag1" projb '["ledger_total"]["total"]')" "projb: ledger total"
t_assert_eq 2 "$(proj_f "$frag1" projb '["ledger_total"]["usage_rows_counted"]')" "projb: usage rows counted"
t_assert_eq 1 "$(proj_f "$frag1" projb '["ledger_total"]["rejected"]')" "projb: the n/a value is rejected"
t_assert_eq 0 "$(proj_f "$frag1" projb '["ledger_total"]["spent_rows"]')" "projb: no spent rows"
t_assert_eq none "$(proj_f "$frag1" projb '["recomputed_stage_cost"]["state"]')" "projb: figure 2 none"
t_assert_eq null "$(proj_f "$frag1" projb '["recomputed_stage_cost"]["total"]')" "projb: figure 2 total is null"

t_assert_eq true "$(pyjson "$frag1" 'len(d["projects"]) == 2 and d["labels"]["ledger_total"] != "" and d["labels"]["recomputed_stage_cost"] != "" and d["labels"]["ledger_total"] != d["labels"]["recomputed_stage_cost"]')" \
  "labels: both non-empty and different"
t_assert_eq true "$(pyjson "$frag1" 'len(d["projects"]) == 2 and all(p["ledger_total"]["label"] == d["labels"]["ledger_total"] and p["recomputed_stage_cost"]["label"] == d["labels"]["recomputed_stage_cost"] for p in d["projects"])')" \
  "labels: every project repeats the top-level labels"
t_assert_contains "$(pyval "$frag1" 'd["labels"]["ledger_total"]')" "ledger total" "label of figure 1 names it"
t_assert_contains "$(pyval "$frag1" 'd["labels"]["recomputed_stage_cost"]')" "recomputed stage cost" "label of figure 2 names it"
t_assert_eq ok "$(pyval "$frag1" 'd["prices"]["state"]')" "prices: state ok"
t_assert_eq 2026-12-11 "$(pyval "$frag1" 'd["prices"]["retrieved"]')" "prices: retrieved date copied"
t_assert_eq usd-per-million-tokens "$(pyval "$frag1" 'd["prices"]["unit"]')" "prices: unit copied"
t_assert_eq null "$(pyval "$frag1" 'd["prices"]["reason"]')" "prices: no reason when ok"
t_assert_eq HARNESS_RETRO_PRICES "$(pyval "$frag1" 'd["prices"]["source"]')" "prices: source variable named"
t_assert_eq '[]' "$(pyjson "$frag1" 'd["deferred"]')" "base: nothing deferred"
t_assert_eq '[]' "$(pyjson "$frag1" 'd["unreadable"]')" "base: nothing unreadable"
t_assert_eq plan "$(stage_f "$frag1" proja plan step)" "base: step equals stage"

# negative control: a float sum of the same strings differs from the exact total
float_sum="$(python3 -I -c 'import sys
print(repr(sum(float(a) for a in sys.argv[1:])))' 0.017639679999999998 0.123456789012345678 0.1 0.333333333333333333 0.25000000000000001)"
t_assert_eq 1 "$([ "$float_sum" != "$LEDGER_BASE_A" ] && echo 1 || echo 0)" \
  "negative control: float arithmetic renders $float_sum, not the exact total"

# ---------------------------------------------------------------- case 2: a repeated message id counts once

t_assert_eq "[$SONNET_STEP,$HAIKU_STEP]" "$(steps_of "$frag1" proja plan)" "dedup: steps of proja plan, role of the subagent kept"
t_assert_eq '[["claude-haiku-4-5",5,7,10,0,"0.000041"],["claude-sonnet-4-5",3,60,4000,120,"0.003086"]]' \
  "$(models_of "$frag1" proja plan)" "dedup: models of proja plan with their costs"
t_assert_eq 0.003127 "$(stage_f "$frag1" proja plan cost)" "dedup: stage cost"
t_assert_eq priced "$(stage_f "$frag1" proja plan state)" "dedup: stage priced"
t_assert_eq job-a "$(stage_f "$frag1" proja plan task)" "dedup: task of the stream"
t_assert_eq 3 "$(pyval "$frag1" '[r["input_tokens"] for r in d["steps"] if r["project"]=="proja" and r["model"]=="claude-sonnet-4-5"][0]')" \
  "dedup: step input of the sonnet model is 3"
t_assert_eq 3 "$(pyval "$frag1" '[m["input_tokens"] for m in d["models"] if m["project"]=="proja" and m["model"]=="claude-sonnet-4-5"][0]')" \
  "dedup: model input of the sonnet model is 3"
# the fixture really repeats the id: counting every assistant event gives 14 in total and 9 for sonnet
every_event="$(python3 -I -c 'import json, sys
total = sonnet = 0
with open(sys.argv[1], encoding="utf-8") as fh:
    for line in fh:
        ev = json.loads(line)
        if ev.get("type") != "assistant":
            continue
        n = ev["message"]["usage"]["input_tokens"]
        total += n
        if ev["message"]["model"] == "claude-sonnet-4-5":
            sonnet += n
print(total, sonnet)' "$T_HOME/$PLAN_REL")"
t_assert_eq "14 9" "$every_event" "dedup: counting every event would give 14 in total and 9 for sonnet"

# mutation: distinct ids on the first two assistant events give 9, 360 and 12000
new_home 2
build_home "$T_HOME" home
sed -e '2s/msg_d1/msg_d1x/' -e '3s/msg_d1/msg_d1y/' "$FX/home/Projects/proja/dot-tasks/job-a/execution/unattended/plan.stdout.jsonl" \
  >"$T_HOME/$PLAN_REL"
t_assert_eq 2 "$(grep -c -e 'msg_d1x' -e 'msg_d1y' "$T_HOME/$PLAN_REL")" "dedup mutation: the ids were changed in the scratch copy"
out2="$work/out2"
run_usage "$P_REAL" "$out2"
t_assert_eq 0 "$RR_RC" "dedup mutation: exit 0: $RR_ERR"
frag2="$out2/usage.json"
t_assert_eq '["plan","claude-sonnet-4-5",3,9,360,12000]' \
  "$(pyjson "$frag2" '[[r["role"],r["model"],r["messages"],r["input_tokens"],r["cache_creation_tokens"],r["cache_read_tokens"]] for r in d["steps"] if r["project"]=="proja" and r["model"]=="claude-sonnet-4-5"][0]')" \
  "dedup mutation: distinct ids count every message"
t_assert_eq 3 "$(pyval "$frag2" '[m["input_tokens"] for m in d["models"] if m["project"]=="proja" and m["model"]=="claude-sonnet-4-5"][0]')" \
  "dedup mutation: models come from the result event and stay at 3"

# ---------------------------------------------------------------- case 3: a planted ledger row

new_home 3
build_home "$T_HOME" home
printf '\n%s\t%s\t%s\t%s\t%s\n' 2026-12-12T12:00:00Z job-a build 00000000-0000-4000-8000-00000000d099 0.029999999999999999 \
  >>"$T_HOME/Projects/proja/.harness/usage.tsv"
out3="$work/out3"
run_usage "$P_REAL" "$out3"
t_assert_eq 0 "$RR_RC" "planted row: exit 0: $RR_ERR"
frag3="$out3/usage.json"
total_new="$(proj_f "$frag3" proja '["ledger_total"]["total"]')"
total_old="$(proj_f "$frag1" proja '["ledger_total"]["total"]')"
t_assert_eq 0.029999999999999999 "$(dec_diff "${total_new:-0}" "$total_old")" "planted row: the total moves by exactly the planted string"
t_assert_eq 0.854429802345679018 "$total_new" "planted row: the new total"
t_assert_eq "$(ledger_sum "$T_HOME/Projects/proja/.harness/usage.tsv" "$T_HOME/Projects/proja/.night/2026-12-12/spent.tsv")" \
  "$total_new" "planted row: equals an independent decimal sum of the scratch files"
t_assert_eq 4 "$(proj_f "$frag3" proja '["ledger_total"]["usage_rows_counted"]')" "planted row: counted rows rise from 3 to 4"
t_assert_eq 2 "$(pyval "$frag3" '[g["rows"] for g in d["ledger_groups"] if g["project"]=="proja" and g["source"]=="usage.tsv" and g["stage"]=="build"][0]')" \
  "planted row: the build group holds the original and the planted row"

# ---------------------------------------------------------------- case 4: run-card rows and spent rows count once

t_assert_eq 0 "$(pyval "$frag1" 'len([g for g in d["ledger_groups"] if g["project"]=="proja" and g["source"]=="usage.tsv" and g["stage"]=="run-card"])')" \
  "run-card: no usage.tsv group for the run-card stage"
t_assert_eq '[["card-1",1,"0.333333333333333333"]]' \
  "$(pyjson "$frag1" '[[g["task"],g["rows"],g["total"]] for g in d["ledger_groups"] if g["project"]=="proja" and g["source"]=="spent.tsv" and g["task"]=="card-1"]')" \
  "run-card: exactly one spent.tsv group for card-1"

new_home 4a
build_home "$T_HOME" home
grep -v -F "$(printf '\trun-card\t')" "$T_HOME/Projects/proja/.harness/usage.tsv" >"$work/usage-norc.tsv" || true
t_assert_eq 4 "$(wc -l <"$work/usage-norc.tsv" | tr -d ' ')" "run-card mutation: the run-card row is gone from the scratch copy"
cp "$work/usage-norc.tsv" "$T_HOME/Projects/proja/.harness/usage.tsv"
out4a="$work/out4a"
run_usage "$P_REAL" "$out4a"
t_assert_eq 0 "$RR_RC" "run-card mutation: exit 0: $RR_ERR"
t_assert_eq "$LEDGER_BASE_A" "$(proj_f "$out4a/usage.json" proja '["ledger_total"]["total"]')" "run-card mutation: total unchanged"
t_assert_eq 0 "$(proj_f "$out4a/usage.json" proja '["ledger_total"]["usage_rows_excluded_run_card"]')" "run-card mutation: nothing excluded any more"

new_home 4b
build_home "$T_HOME" home
spent4="$T_HOME/Projects/proja/.night/2026-12-12/spent.tsv"
grep -v '^card-1' "$spent4" >"$work/spent-no1.tsv" || true
t_assert_eq 1 "$(wc -l <"$work/spent-no1.tsv" | tr -d ' ')" "spent mutation: the card-1 line is gone from the scratch copy"
cp "$work/spent-no1.tsv" "$spent4"
out4b="$work/out4b"
run_usage "$P_REAL" "$out4b"
t_assert_eq 0 "$RR_RC" "spent mutation: exit 0: $RR_ERR"
t_assert_eq 0.491096469012345686 "$(proj_f "$out4b/usage.json" proja '["ledger_total"]["total"]')" \
  "spent mutation: the total drops by the card cost, so it was counted once"
t_assert_eq 1 "$(proj_f "$out4b/usage.json" proja '["ledger_total"]["spent_rows"]')" "spent mutation: one spent row left"

# ---------------------------------------------------------------- case 5: a resumed stage with two sealed launches

new_home 5
build_home "$T_HOME" home
put_resumed "$T_HOME" projr zst
out5="$work/out5"
run_usage "$P_REAL" "$out5"
t_assert_eq 0 "$RR_RC" "resumed: exit 0: $RR_ERR"
frag5="$out5/usage.json"
t_assert_eq priced "$(stage_f "$frag5" projr build state)" "resumed: build stage priced"
cost5="$(stage_f "$frag5" projr build cost)"
t_assert_eq 0.014100 "$cost5" "resumed: cost is tokens times prices"
t_assert_eq 2 "$(stage_f "$frag5" projr build launches)" "resumed: two launches"
t_assert_eq 1 "$(stage_f "$frag5" projr build sessions)" "resumed: one session"
t_assert_eq '[["claude-sonnet-4-5",1500,800,3000,400,"0.014100"]]' "$(models_of "$frag5" projr build)" "resumed: models row"
t_assert_eq 1 "$([ "$cost5" != "0.100000" ] && [ "$cost5" != "0.050000" ] && echo 1 || echo 0)" \
  "resumed: not the sum of both total_cost_usd and not the last one"
t_assert_eq job-r "$(stage_f "$frag5" projr build task)" "resumed: task of the stream"
t_assert_eq '[]' "$(pyjson "$frag5" 'd["deferred"]')" "resumed: nothing deferred"
t_assert_eq '[]' "$(pyjson "$frag5" 'd["unreadable"]')" "resumed: nothing unreadable"

# cross-check against rc_stage_cost over plain copies named like the launch files of the stage
mkdir -p "$work/xc"
cp "$FX/launch/resume-1.jsonl" "$work/xc/build.001.stdout.jsonl"
cp "$FX/launch/resume-2.jsonl" "$work/xc/build.002.stdout.jsonl"
# shellcheck disable=SC1091 # sourced inside the substitution only, so no function or option leaks
got="$( . "$PLUG_SRC/lib/portable.sh"; . "$PLUG_SRC/lib/run-common.sh"; rc_stage_cost "$work/xc/build" "$PRICES" )" \
  || got="rc_stage_cost failed"
t_assert_eq "$cost5" "$got" "cross-check: the collector equals rc_stage_cost"
t_assert_eq 0.014100 "$got" "cross-check: rc_stage_cost value"

# a second price table proves the prices are read from the file
sed 's/"output":"10"/"output":"20"/' "$PRICES" >"$work/prices-20.json"
t_assert_eq 1 "$(grep -c '"output":"20"' "$work/prices-20.json")" "price table: the scratch table changed one price"
run_usage "$P_REAL" "$work/out5b" HARNESS_RETRO_PRICES="$work/prices-20.json"
t_assert_eq 0 "$RR_RC" "price table: exit 0: $RR_ERR"
t_assert_eq 0.022100 "$(stage_f "$work/out5b/usage.json" projr build cost)" "price table: collector cost with sonnet output 20"
# shellcheck disable=SC1091 # sourced inside the substitution only, so no function or option leaks
got20="$( . "$PLUG_SRC/lib/portable.sh"; . "$PLUG_SRC/lib/run-common.sh"; rc_stage_cost "$work/xc/build" "$work/prices-20.json" )" \
  || got20="rc_stage_cost failed"
t_assert_eq 0.022100 "$got20" "price table: rc_stage_cost cost with sonnet output 20"

# ---------------------------------------------------------------- case 6: zstd absent

mkdir -p "$work/nozstd"
for t in bash dirname basename cat mkdir pwd uname date sed grep tr head env; do
  src="$(command -v "$t" || true)"
  [ -n "$src" ] || continue
  ln -sf "$src" "$work/nozstd/$t"
done
ln -sf "$(command -v python3)" "$work/nozstd/python3"
ln -sf "$(command -v git)" "$work/nozstd/git"
out6="$work/out6"
T_HOME="$work/home-5"
T_HH="$work/hh-6"
mkdir -p "$T_HH"
run_usage "$P_REAL" "$out6" PATH="$work/nozstd"
t_assert_eq 0 "$RR_RC" "zstd absent: exit 0: $RR_ERR"
frag6="$out6/usage.json"
D_LINE='DEFERRED (tool-absent:zstd): zstd -dc projects/projr/.tasks/job-r/execution/unattended/build.00'
t_assert_eq "[\"${D_LINE}1.stdout.jsonl.zst\",\"${D_LINE}2.stdout.jsonl.zst\"]" "$(pyjson "$frag6" 'd["deferred"]')" \
  "zstd absent: one deferred line per launch"
t_assert_eq deferred-zstd "$(stage_f "$frag6" projr build state)" "zstd absent: the build stage is deferred"
t_assert_eq null "$(stage_f "$frag6" projr build cost)" "zstd absent: the cost is null"
t_assert_eq 0 "$(pyval "$frag6" 'len([s for s in d["stages"] if s["project"]=="projr" and s["cost"] in ("0", "0.000000", "0.0", 0)])')" \
  "zstd absent: no zero-cost stage row"
t_assert_eq '[]' "$(pyjson "$frag6" '[m for m in d["models"] if m["project"]=="projr"]')" "zstd absent: no models row for the sealed project"
t_assert_eq unpriced "$(proj_f "$frag6" projr '["recomputed_stage_cost"]["state"]')" "zstd absent: figure 2 of the sealed project is unpriced"
t_assert_eq null "$(proj_f "$frag6" projr '["recomputed_stage_cost"]["total"]')" "zstd absent: figure 2 total is null"
t_assert_eq priced "$(stage_f "$frag6" proja plan state)" "zstd absent: the plain project is still priced"
t_assert_eq 0.003127 "$(stage_f "$frag6" proja plan cost)" "zstd absent: plain project cost unchanged"
t_assert_eq "$LEDGER_BASE_A" "$(proj_f "$frag6" proja '["ledger_total"]["total"]')" "zstd absent: ledger totals unchanged"
t_assert_eq '[]' "$(pyjson "$frag6" 'd["unreadable"]')" "zstd absent: nothing unreadable"

# ---------------------------------------------------------------- case 7: plain equals zstd

new_home 7
put_resumed "$T_HOME" plainr plain
put_resumed "$T_HOME" sealr zst
out7="$work/out7"
run_usage "$P_REAL" "$out7"
t_assert_eq 0 "$RR_RC" "plain vs zstd: exit 0: $RR_ERR"
frag7="$out7/usage.json"
bare_plain="$(bare "$frag7" plainr)"
bare_sealed="$(bare "$frag7" sealr)"
t_assert_eq "$bare_plain" "$bare_sealed" "plain vs zstd: identical rows without the project name"
t_assert_eq 1 "$(printf '%s' "$bare_sealed" | python3 -I -c 'import json, sys
d = json.load(sys.stdin)
print(1 if len(d["stages"]) == 1 and len(d["models"]) == 1 and len(d["steps"]) == 0 else 0)')" "plain vs zstd: the compared rows are not empty"
t_assert_eq 0.014100 "$(stage_f "$frag7" sealr build cost)" "plain vs zstd: the sealed project cost"
t_assert_eq 0.014100 "$(stage_f "$frag7" plainr build cost)" "plain vs zstd: the plain project cost"

# ---------------------------------------------------------------- case 8: mutation of the zstd argv

P_MUT="$work/plug-mut"
make_plugin "$P_MUT"
sed 's/"-dc"/"-dX"/' "$MODULE" >"$P_MUT/lib/retro-usage.sh"
t_assert_eq 1 "$(grep -c '"-dX"' "$P_MUT/lib/retro-usage.sh")" "mutation: the argv was changed in the scratch copy"
t_assert_eq 0 "$(grep -c '"-dX"' "$MODULE" || true)" "mutation: the real module is untouched"
T_HOME="$work/home-5"
T_HH="$work/hh-8"
mkdir -p "$T_HH"
out8="$work/out8"
run_usage "$P_MUT" "$out8"
t_assert_eq 0 "$RR_RC" "mutation: exit 0: $RR_ERR"
frag8="$out8/usage.json"
t_assert_eq 2 "$(pyval "$frag8" 'len([u for u in d["unreadable"] if "projr" in u["path"] and (u["path"].endswith("build.001.stdout.jsonl.zst") or u["path"].endswith("build.002.stdout.jsonl.zst"))])')" \
  "mutation: both sealed launches land in unreadable"
t_assert_eq unreadable "$(stage_f "$frag8" projr build state)" "mutation: the build stage is unreadable"
t_assert_eq null "$(stage_f "$frag8" projr build cost)" "mutation: the build stage has no cost"
t_assert_eq priced "$(stage_f "$frag8" proja plan state)" "mutation: the plain project is still priced"

# ---------------------------------------------------------------- case 9: corrupt, secret-named and FIFO streams

new_home 9
build_home "$T_HOME" home
mkdir -p "$T_HOME/Projects/badr/$STREAM_REL"
printf 'garbage' >"$T_HOME/Projects/badr/$STREAM_REL/build.001.stdout.jsonl.zst"
out9="$work/out9"
run_usage "$P_REAL" "$out9"
t_assert_eq 0 "$RR_RC" "corrupt sealed file: exit 0: $RR_ERR"
frag9="$out9/usage.json"
t_assert_eq 1 "$(pyval "$frag9" 'len(d["unreadable"])')" "corrupt sealed file: one unreadable entry"
t_assert_eq 1 "$(pyval "$frag9" 'len([u for u in d["unreadable"] if u["path"] == "projects/badr/.tasks/job-r/execution/unattended/build.001.stdout.jsonl.zst"])')" \
  "corrupt sealed file: the entry names the sealed file"
t_assert_eq unreadable "$(stage_f "$frag9" badr build state)" "corrupt sealed file: the stage is unreadable"
t_assert_eq null "$(stage_f "$frag9" badr build cost)" "corrupt sealed file: no cost"
t_assert_eq 0.003127 "$(stage_f "$frag9" proja plan cost)" "corrupt sealed file: the other project is still counted"

SEC_ENV=".env"
SEC_RSA="id_rsa"
SEC_KEYS=".keys"
new_home 9b
build_home "$T_HOME" home
night="$T_HOME/Projects/proja/.night"
mkdir -p "$night/2026-12-12" "$night/$SEC_KEYS"
mkfifo "$night/2026-12-12/$SEC_ENV.stdout.jsonl" "$night/2026-12-12/$SEC_RSA-card.stdout.jsonl" \
  "$night/$SEC_KEYS/card-k.stdout.jsonl" "$night/2026-12-12/card-fifo.stdout.jsonl"
cat >"$night/2026-12-12/$SEC_ENV-card.stdout.jsonl" <<'SECEOF'
{"type":"assistant","message":{"id":"msg_secretcanary","model":"claude-sonnet-4-5","content":[],"usage":{"input_tokens":777,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}},"parent_tool_use_id":null}
{"type":"result","subtype":"success","session_id":"secretcanary-session","total_cost_usd":9.99,"modelUsage":{"claude-sonnet-4-5":{"inputTokens":777000,"outputTokens":0,"cacheReadInputTokens":0,"cacheCreationInputTokens":0}}}
SECEOF
out9b="$work/out9b"
RR_LIMIT=30 run_usage "$P_REAL" "$out9b"
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "run over FIFOs finished"
fi
t_assert_eq 0 "$RR_RC" "secrets: exit 0: $RR_ERR"
frag9b="$out9b/usage.json"
t_assert_eq '["plan"]' "$(pyjson "$frag9b" '[s["stage"] for s in d["stages"] if s["project"]=="proja"]')" "secrets: no stage was added for the skipped names"
t_assert_eq "$LEDGER_BASE_A" "$(proj_f "$frag9b" proja '["ledger_total"]["total"]')" "secrets: the ledger total is unchanged"
t_assert_eq '[]' "$(pyjson "$frag9b" 'd["unreadable"]')" "secrets: skipped names are not reported as unreadable"
for needle in secretcanary-session msg_secretcanary 777000; do
  t_assert_eq 0 "$(leak_count "$out9b" "$needle")" "secrets: [$needle] absent from the output tree"
  t_assert_not_contains "$RR_OUT" "$needle" "secrets: [$needle] absent from stdout"
  t_assert_not_contains "$RR_ERR" "$needle" "secrets: [$needle] absent from stderr"
done
t_assert_eq 2 "$(grep -c 'secretcanary' "$night/2026-12-12/$SEC_ENV-card.stdout.jsonl")" "negative control: the canary file exists in the input"
mkdir -p "$work/canary-only"
cp "$night/2026-12-12/$SEC_ENV-card.stdout.jsonl" "$work/canary-only/canary.txt"
t_assert_eq 1 "$(leak_count "$work/canary-only" 'secretcanary-session')" "negative control: leak_count finds the canary in a copy of the input"

# ---------------------------------------------------------------- case 10: price states and stage states

# (a) the price file variable is empty
new_home 10
build_home "$T_HOME" home
out10a="$work/out10a"
run_usage "$P_REAL" "$out10a" HARNESS_RETRO_PRICES=
t_assert_eq 0 "$RR_RC" "prices absent: exit 0: $RR_ERR"
frag10a="$out10a/usage.json"
t_assert_eq absent "$(pyval "$frag10a" 'd["prices"]["state"]')" "prices absent: state"
t_assert_eq 'HARNESS_RETRO_PRICES is unset or empty' "$(pyval "$frag10a" 'd["prices"]["reason"]')" "prices absent: reason"
t_assert_eq '[]' "$(pyjson "$frag10a" 'd["deferred"]')" "prices absent: no deferred line"
t_assert_eq 0 "$(pyval "$frag10a" 'len([s for s in d["deferred"] if s.startswith("DEFERRED (price-file")])')" "prices absent: no price-file line"
t_assert_eq price-missing "$(stage_f "$frag10a" proja plan state)" "prices absent: stage state"
t_assert_eq null "$(stage_f "$frag10a" proja plan cost)" "prices absent: stage cost null"
t_assert_eq true "$(pyjson "$frag10a" 'len(d["models"]) > 0 and all(m["cost"] is None for m in d["models"])')" "prices absent: every model cost is null"
t_assert_eq unpriced "$(proj_f "$frag10a" proja '["recomputed_stage_cost"]["state"]')" "prices absent: figure 2 unpriced"
t_assert_eq null "$(proj_f "$frag10a" proja '["recomputed_stage_cost"]["total"]')" "prices absent: figure 2 total null"
t_assert_eq price-missing "$(proj_f "$frag10a" proja '["recomputed_stage_cost"]["reason"]')" "prices absent: figure 2 reason"
t_assert_eq "$LEDGER_BASE_A" "$(proj_f "$frag10a" proja '["ledger_total"]["total"]')" "prices absent: ledger total unchanged"

# (b) a price file without the haiku model
python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    table = json.load(fh)
del table["models"]["claude-haiku-4-5"]
with open(sys.argv[2], "w", encoding="utf-8") as out:
    json.dump(table, out)' "$PRICES" "$work/prices-nohaiku.json"
out10b="$work/out10b"
run_usage "$P_REAL" "$out10b" HARNESS_RETRO_PRICES="$work/prices-nohaiku.json"
t_assert_eq 0 "$RR_RC" "model unpriced: exit 0: $RR_ERR"
frag10b="$out10b/usage.json"
t_assert_eq model-unpriced "$(stage_f "$frag10b" proja plan state)" "model unpriced: stage state"
t_assert_eq null "$(stage_f "$frag10b" proja plan cost)" "model unpriced: stage cost null"
t_assert_eq 2 "$(pyval "$frag10b" 'len([m for m in d["models"] if m["project"]=="proja"])')" "model unpriced: models rows still present"
t_assert_eq true "$(pyjson "$frag10b" 'all(m["cost"] is None for m in d["models"])')" "model unpriced: model costs null"

# (c) a price file that is not JSON
printf 'this is not json' >"$work/prices-bad.json"
out10c="$work/out10c"
run_usage "$P_REAL" "$out10c" HARNESS_RETRO_PRICES="$work/prices-bad.json"
t_assert_eq 0 "$RR_RC" "prices invalid: exit 0: $RR_ERR"
frag10c="$out10c/usage.json"
t_assert_eq invalid "$(pyval "$frag10c" 'd["prices"]["state"]')" "prices invalid: state"
t_assert_eq 'price file unreadable or invalid' "$(pyval "$frag10c" 'd["prices"]["reason"]')" "prices invalid: reason"
t_assert_eq 1 "$(pyval "$frag10c" 'len([u for u in d["unreadable"] if u["path"] == "prices"])')" "prices invalid: an unreadable entry named prices"
t_assert_eq price-missing "$(stage_f "$frag10c" proja plan state)" "prices invalid: stage state"
t_assert_eq 0 "$(pyval "$frag10c" 'len([s for s in d["deferred"] if s.startswith("DEFERRED (price-file")])')" "prices invalid: no price-file line"

# (d) a stream with an init line only
mkdir -p "$T_HOME/Projects/initonly/.tasks/job-i/execution/unattended"
printf '%s\n' '{"type":"system","subtype":"init","session_id":"00000000-0000-4000-8000-00000000a001"}' \
  >"$T_HOME/Projects/initonly/.tasks/job-i/execution/unattended/build.stdout.jsonl"
out10d="$work/out10d"
run_usage "$P_REAL" "$out10d"
t_assert_eq 0 "$RR_RC" "no model usage: exit 0: $RR_ERR"
frag10d="$out10d/usage.json"
t_assert_eq no-model-usage "$(stage_f "$frag10d" initonly build state)" "no model usage: stage state"
t_assert_eq null "$(stage_f "$frag10d" initonly build cost)" "no model usage: no cost"
t_assert_eq 1 "$(proj_f "$frag10d" projb '["ledger_total"]["rejected"]')" "rejected ledger value: counted in rejected, never as zero"
t_assert_eq 0.25 "$(proj_f "$frag10d" projb '["ledger_total"]["total"]')" "rejected ledger value: the total holds only the valid row"

# ---------------------------------------------------------------- case 11: read-only and determinism

new_home 11
build_home "$T_HOME" home
put_resumed "$T_HOME" projr zst
snap_before="$(snapshot "$T_HOME")"
t_assert_contains "$snap_before" "/Projects/proja/.harness/usage.tsv" "negative control: the snapshot lists a fixture file"
out11a="$work/out11a"
out11b="$work/out11b"
out11c="$work/out11c"
out11d="$work/out11d"
run_usage "$P_REAL" "$out11a"
t_assert_eq 0 "$RR_RC" "determinism: first run exits 0: $RR_ERR"
snap_after="$(snapshot "$T_HOME")"
t_assert_eq "$snap_before" "$snap_after" "the scratch home is unchanged after a run"
run_usage "$P_REAL" "$out11b"
t_assert_eq 0 "$RR_RC" "determinism: second run exits 0: $RR_ERR"
run_usage "$P_REAL" "$out11c" PYTHONHASHSEED=0
t_assert_eq 0 "$RR_RC" "determinism: PYTHONHASHSEED=0 run exits 0: $RR_ERR"
run_usage "$P_REAL" "$out11d" PYTHONHASHSEED=1
t_assert_eq 0 "$RR_RC" "determinism: PYTHONHASHSEED=1 run exits 0: $RR_ERR"
for n in b c d; do
  cmp_rc=0
  cmp -s "$out11a/usage.json" "$work/out11$n/usage.json" || cmp_rc=$?
  t_assert_eq 0 "$cmp_rc" "usage.json is byte-identical (run $n)"
done
t_assert_eq 1 "$(test -s "$out11a/usage.json" && echo 1 || echo 0)" "negative control: the compared file is not empty"
cp "$out11a/usage.json" "$work/usage-changed.json"
printf ' ' >>"$work/usage-changed.json"
cmp_rc=0
cmp -s "$out11a/usage.json" "$work/usage-changed.json" || cmp_rc=$?
t_assert_eq 1 "$cmp_rc" "negative control: cmp reports a changed file"

# ---------------------------------------------------------------- case 12: static scan of the module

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
for pat in 'shell=True' 'os.system' 'eval(' 'exec(' 'zstandard' 'pyzstd' 'compression.zstd'; do
  t_assert_eq 0 "$(grep -c -F -e "$pat" "$MODULE" || true)" "static scan: no [$pat] in the collector"
done
t_assert_eq 1 "$(grep -c -F -e '["zstd", "-dc"]' "$MODULE" || true)" "static scan: the zstd argument list is present once"
m1='HRN'
m2='-[0-9]+'
t_assert_eq 0 "$(grep -c -E -e "$m1$m2" "$MODULE" || true)" "static scan: no task-id marker in the collector"
printf 'x %s-123 y\n' "$m1" >"$work/planted-marker.txt"
t_assert_eq 1 "$(grep -c -E -e "$m1$m2" "$work/planted-marker.txt" || true)" "negative control: the marker scan reports a planted marker"

t_summary
