#!/usr/bin/env bash
# Tests for plugins/harness/lib/retro-efficiency.sh through the real entry (harness-retro collect efficiency --out <dir>)
# from a scratch copy of the plugin tree. The module is the real file, never a stub, and cases 1 to 11 execute its
# single Python block. Fixtures live under fixtures/retro/efficiency (usage-base.json plus a home tree); directories
# whose runtime name starts with a dot are stored as dot-* and renamed after the copy. Sealed (zstd) streams, FIFOs,
# secret-looking names and every edited copy are created at runtime only. Every run of the tool goes through
# h_timeout; a FIFO opened by mistake would otherwise hang the suite. No network and no model call is made.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/retro/efficiency"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-efficiency.sh"
PRICES="$here/fixtures/retro/usage/prices.json"
USAGE_BASE="$FX/usage-base.json"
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
UA_REL="Projects/proja/.tasks/job-a/execution/unattended"
NIGHT_REL="Projects/proja/.night/2026-12-12"
PLAN_DIR_REL="Projects/proja/.tasks/plan-proj/plan"
KEYS17='["cache_read_ratio","constants","cost_per_card_size","critic_iterations","deferred","discarded_work","inputs","labels","large_outputs","opus_roles","prefix_cost","prefix_misses","repeated_reads","schema","tier_share","unreadable","usage_limit_idle"]'
FIGS='("cache_read_ratio","cost_per_card_size","critic_iterations","discarded_work","large_outputs","opus_roles","prefix_cost","prefix_misses","repeated_reads","tier_share","usage_limit_idle")'
CRIT_MSG='{"haiku":0,"opus":1,"other":0,"sonnet":1}'
CRIT_TOK='{"haiku":0,"opus":100,"other":0,"sonnet":200}'

# ---------------------------------------------------------------- helpers

# rename_dots <dir>: renames every dot-* entry below dir to .*.
rename_dots() {
  local p b
  find "$1" -depth -name 'dot-*' | while IFS= read -r p; do
    b="${p##*/}"
    mv "$p" "${p%/*}/.${b#dot-}"
  done
}

# build_home <dir>: copies the fixture home and renames dot-* entries.
build_home() {
  mkdir -p "$1"
  cp -R "$FX/home/." "$1/"
  rename_dots "$1"
}

# copy_reverse <src> <dst>: copies a tree creating the entries in reverse name order.
copy_reverse() {
  local p
  mkdir -p "$2"
  find "$1" -mindepth 1 -maxdepth 1 -print | LC_ALL=C sort -r | while IFS= read -r p; do
    if [ -d "$p" ]; then
      copy_reverse "$p" "$2/${p##*/}"
    else
      cp "$p" "$2/${p##*/}"
    fi
  done
}

# make_plugin <dir>: scratch plugin tree with the real entry, the shared helpers and the real module.
make_plugin() {
  local d="$1" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$PLUG_SRC/bin/harness-retro" "$d/bin/harness-retro"
  for f in portable.sh capabilities.sh retro-common.sh retro-efficiency.sh; do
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

# run_eff <plugin-dir> <out-dir> <usage-file|none> [VAR=value ...]: the efficiency collector through the real
# entry. The fixture price file is the default; a later HARNESS_RETRO_PRICES word overrides it.
run_eff() {
  local plug="$1" out="$2" usage="$3"
  shift 3
  mkdir -p "$out"
  if [ "$usage" != none ]; then cp "$usage" "$out/usage.json"; fi
  run_retro "$plug" HARNESS_RETRO_PRICES="$PRICES" ${@+"$@"} -- collect efficiency --out "$out"
}

# new_home <tag>: sets T_HOME and T_HH to fresh scratch directories (T_HOME holds an empty Projects).
new_home() {
  T_HOME="$work/home-$1"
  T_HH="$work/hh-$1"
  mkdir -p "$T_HOME/Projects" "$T_HH"
}

# use_home1: switches back to the untouched fixture home of case 1.
use_home1() {
  T_HOME="$HOME_1"
  T_HH="$work/hh-1"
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

# fig <fragment> <python expression over d>: a value of the fragment (alias of pyval).
fig() {
  pyval "$1" "$2"
}

# prow <fragment> <figure> <project> <subscript>: a value of the project row, for example '["ratio"]'.
prow() {
  pyval "$1" "[p for p in d['$2']['projects'] if p['project']=='$3'][0]$4"
}

# orow <fragment> <figure> <subscript>: a value of the overall row.
orow() {
  pyval "$1" "d['$2']['overall']$3"
}

# srow <fragment> <project> <stage> <subscript>: a value of the prefix_cost stage row.
srow() {
  pyval "$1" "[s for s in d['prefix_cost']['stages'] if s['project']=='$2' and s['stage']=='$3'][0]$4"
}

# figs_json <fragment>: the eleven figure objects as one JSON text.
figs_json() {
  pyjson "$1" "[d[k] for k in $FIGS]"
}

# jedit <source> <target> <python statements over d>: writes an edited copy of a JSON file.
jedit() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
exec(sys.argv[3])
with open(sys.argv[2], "w", encoding="utf-8") as out:
    json.dump(d, out, sort_keys=True)' "$1" "$2" "$3"
}

# dec_diff <a> <b>: a minus b as an exact decimal, computed outside the module.
dec_diff() {
  python3 -I -c 'import sys
from decimal import Decimal, getcontext
getcontext().prec = 60
print(format(Decimal(sys.argv[1]) - Decimal(sys.argv[2]), "f"))' "$1" "$2"
}

# dec_same <a> <b>: 1 when both parse as decimals and are numerically equal, else 0.
dec_same() {
  python3 -I -c 'import sys
from decimal import Decimal, getcontext
getcontext().prec = 60
try:
    print(1 if Decimal(sys.argv[1]) == Decimal(sys.argv[2]) else 0)
except ArithmeticError:
    print(0)' "$1" "$2" 2>/dev/null || echo 0
}

# t_dec_eq <expected> <actual> <message>: numeric equality (3.5 equals 3.500000).
t_dec_eq() {
  t_assert_eq 1 "$(dec_same "$1" "$2")" "$3: expected [$1] got [$2]"
}

# exp_ratio <usage.json> <project|all> [nocc]: the cache-read ratio from the steps rows, computed outside the module.
exp_ratio() {
  python3 -I -c 'import json, sys
from decimal import Decimal, getcontext, ROUND_HALF_UP
getcontext().prec = 60
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
i = cc = cr = 0
for s in d["steps"]:
    if sys.argv[2] != "all" and s["project"] != sys.argv[2]:
        continue
    i += s["input_tokens"]
    cc += s["cache_creation_tokens"]
    cr += s["cache_read_tokens"]
den = i + cr if len(sys.argv) > 3 else i + cc + cr
if den == 0:
    print("null")
else:
    print(format((Decimal(cr) / Decimal(den)).quantize(Decimal("0.000001"), rounding=ROUND_HALF_UP), "f"))' "$@"
}

# exp_sizes <usage.json> <plan dir> <project>: per size "name cards total mean" from the ledger groups joined to
# the plan files, computed outside the module.
exp_sizes() {
  python3 -I -c 'import json, os, sys
from decimal import Decimal, getcontext, ROUND_HALF_UP
getcontext().prec = 60
with open(sys.argv[1], encoding="utf-8") as fh:
    usage = json.load(fh)
with open(os.path.join(sys.argv[2], "decomposition.json"), encoding="utf-8") as fh:
    dec = json.load(fh)
with open(os.path.join(sys.argv[2], "materialized.json"), encoding="utf-8") as fh:
    mat = json.load(fh)
size_of_dec = {c["id"]: c.get("size") for c in dec["cards"]}
size_of_board = {}
for did, bid in mat["cards"].items():
    sz = size_of_dec.get(did)
    size_of_board[bid] = sz if sz in ("S", "M", "L") else "unsized"
order = ("S", "M", "L", "unsized")
tot = {k: Decimal(0) for k in order}
ids = {k: set() for k in order}
for g in usage["ledger_groups"]:
    if g["project"] != sys.argv[3] or g["source"] != "spent.tsv" or g["stage"] != "run-card":
        continue
    k = size_of_board.get(g["task"], "unsized")
    tot[k] += Decimal(g["total"])
    ids[k].add(g["task"])
for k in order:
    n = len(ids[k])
    mean = format((tot[k] / n).quantize(Decimal("0.000001"), rounding=ROUND_HALF_UP), "f") if n else "null"
    print(k, n, format(tot[k], "f"), mean)' "$@"
}

# size_field <exp_sizes output> <size> <column>: one column (2 cards, 3 total, 4 mean) of a size line.
size_field() {
  printf '%s\n' "$1" | awk -v s="$2" -v i="$3" '$1 == s { print $i }'
}

# exp_idle <driver.log...>: the summed max(0, resume - line time) of the usage-limit waits, computed outside the module.
exp_idle() {
  python3 -I -c 'import calendar, re, sys, time
fmt = "%Y-%m-%dT%H:%M:%SZ"
total = 0
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            m = re.search(r"waiting for usage limit until (\S+)", line)
            if not m or not line.split():
                continue
            try:
                at = calendar.timegm(time.strptime(line.split()[0], fmt))
                until = calendar.timegm(time.strptime(m.group(1), fmt))
            except ValueError:
                continue
            total += max(0, until - at)
print(total)' "$@"
}

# dup_line <file> <fixed needle>: inserts a byte-identical copy of the first line containing the needle right after it.
dup_line() {
  python3 -I -c 'import sys
with open(sys.argv[1], encoding="utf-8") as fh:
    lines = fh.readlines()
out = []
done = False
for line in lines:
    out.append(line)
    if not done and sys.argv[2] in line:
        out.append(line)
        done = True
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    fh.writelines(out)' "$1" "$2"
}

# mk_large <file> <extra 0|1>: a stream with four Read results of text lengths 39999, 40000, 40001 and 40000 (two
# items), plus one unmatched 40000 character result when extra is 1. Written at runtime, never stored.
mk_large() {
  python3 -I -c 'import json, sys
def asst(mid, content):
    return {"type": "assistant", "message": {"id": mid, "model": "claude-sonnet-4-5", "content": content,
            "usage": {"input_tokens": 10, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 90}},
            "parent_tool_use_id": None}
uses = [{"type": "tool_use", "id": "L%d" % n, "name": "Read", "input": {"file_path": "/work/l%d.txt" % n}} for n in (1, 2, 3, 4)]
results = [
    {"type": "tool_result", "tool_use_id": "L1", "content": "x" * 39999},
    {"type": "tool_result", "tool_use_id": "L2", "content": "x" * 40000},
    {"type": "tool_result", "tool_use_id": "L3", "content": "x" * 40001},
    {"type": "tool_result", "tool_use_id": "L4", "content": [{"type": "text", "text": "y" * 20000}, {"type": "text", "text": "y" * 20000}]},
]
if sys.argv[2] == "1":
    results.append({"type": "tool_result", "tool_use_id": "L9", "content": "z" * 40000})
rows = [asst("ml1", uses), {"type": "user", "message": {"content": results}, "parent_tool_use_id": None},
        {"type": "result", "subtype": "success", "is_error": False, "session_id": "sl1", "modelUsage": {}}]
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    for r in rows:
        fh.write(json.dumps(r, separators=(",", ":")) + "\n")' "$1" "$2"
}

P_REAL="$work/plug-real"
make_plugin "$P_REAL"

# ---------------------------------------------------------------- case 1: base run, contract, constants

new_home 1
build_home "$T_HOME"
HOME_1="$T_HOME"
out1="$work/out1"
run_eff "$P_REAL" "$out1" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "base: exit 0: $RR_ERR"
t_assert_eq "" "$RR_ERR" "base: no stderr text"
frag1="$out1/efficiency.json"
t_assert_eq 1 "$(test -s "$frag1" && echo 1 || echo 0)" "base: efficiency.json written"
t_assert_eq "$KEYS17" "$(pyjson "$frag1" 'sorted(d.keys())')" "base: the seventeen top-level keys"
t_assert_eq 1 "$(fig "$frag1" 'd["schema"]')" "base: schema 1"
t_assert_eq ok "$(fig "$frag1" 'd["inputs"]["usage_fragment"]["state"]')" "base: usage fragment state"
t_assert_eq ok "$(fig "$frag1" 'd["inputs"]["prices"]["state"]')" "base: prices state"
t_assert_eq 2026-12-11 "$(fig "$frag1" 'd["inputs"]["prices"]["retrieved"]')" "base: prices retrieved"
t_assert_eq 1.00 "$(fig "$frag1" 'd["constants"]["S"]["usd"]')" "constants: S"
t_assert_eq 3.00 "$(fig "$frag1" 'd["constants"]["M"]["usd"]')" "constants: M"
t_assert_eq 8.00 "$(fig "$frag1" 'd["constants"]["L"]["usd"]')" "constants: L"
t_assert_eq plugins/harness/bin/harness-project:1053 "$(fig "$frag1" 'd["constants"]["S"]["source"]')" "constants: source"
line1053="$(sed -n '1053p' "$PLUG_SRC/bin/harness-project")"
for c in '"1.00"' '"3.00"' '"8.00"'; do
  t_assert_contains "$line1053" "$c" "constants: line 1053 of harness-project holds $c"
done
t_assert_eq 11 "$(fig "$frag1" "len([k for k in d['labels'] if k in $FIGS and d['labels'][k]])")" "labels: one definition per figure"

# ---------------------------------------------------------------- case 1 (cont.): cache-read ratio

t_assert_eq '[355,650,1945,2950]' "$(pyjson "$frag1" "[[p['input_tokens'],p['cache_creation_tokens'],p['cache_read_tokens'],p['denominator']] for p in d['cache_read_ratio']['projects'] if p['project']=='proja'][0]")" "ratio: proja counts and denominator"
t_assert_eq 0.659322 "$(prow "$frag1" cache_read_ratio proja '["ratio"]')" "ratio: proja pinned"
t_assert_eq "$(exp_ratio "$USAGE_BASE" proja)" "$(prow "$frag1" cache_read_ratio proja '["ratio"]')" "ratio: proja equals the independent oracle"
t_assert_eq 0.667213 "$(orow "$frag1" cache_read_ratio '["ratio"]')" "ratio: overall pinned"
t_assert_eq "$(exp_ratio "$USAGE_BASE" all)" "$(orow "$frag1" cache_read_ratio '["ratio"]')" "ratio: overall equals the independent oracle"
t_assert_eq 0.659322 "$(exp_ratio "$USAGE_BASE" proja)" "ratio: the oracle itself gives the pinned value"

# perturbed usage copies: the ratio follows the data
jedit "$USAGE_BASE" "$work/usage-p1.json" '[s for s in d["steps"] if s["project"] == "proja"][0]["cache_read_tokens"] += 100'
jedit "$USAGE_BASE" "$work/usage-p2.json" '[s for s in d["steps"] if s["project"] == "proja"][0]["input_tokens"] += 50'
for n in 1 2; do
  run_eff "$P_REAL" "$work/out1p$n" "$work/usage-p$n.json"
  t_assert_eq 0 "$RR_RC" "ratio perturbed $n: exit 0: $RR_ERR"
  got="$(prow "$work/out1p$n/efficiency.json" cache_read_ratio proja '["ratio"]')"
  t_assert_eq "$(exp_ratio "$work/usage-p$n.json" proja)" "$got" "ratio perturbed $n: equals the oracle for the copy"
  t_assert_eq 1 "$([ "$got" != 0.659322 ] && echo 1 || echo 0)" "ratio perturbed $n: differs from the base ratio"
  t_assert_eq 1 "$([ "$(exp_ratio "$work/usage-p$n.json" proja)" != 0.659322 ] && echo 1 || echo 0)" "negative control: the oracle moves with the perturbation $n"
done

# negative control: the value without cache creation in the denominator
t_assert_eq 0.845652 "$(exp_ratio "$USAGE_BASE" proja nocc)" "negative control: the wrong-denominator oracle value"
t_assert_eq 1 "$([ "$(prow "$frag1" cache_read_ratio proja '["ratio"]')" != 0.845652 ] && echo 1 || echo 0)" "ratio: not the value without cache creation in the denominator"

# ---------------------------------------------------------------- case 2: cost per card size

PLAN_DIR="$HOME_1/$PLAN_DIR_REL"
sizes="$(exp_sizes "$USAGE_BASE" "$PLAN_DIR" proja)"
t_assert_eq 4 "$(printf '%s\n' "$sizes" | wc -l | tr -d ' ')" "sizes: the oracle prints four lines"
cs() { prow "$frag1" cost_per_card_size proja "[\"sizes\"][\"$1\"]$2"; }
t_assert_eq 2 "$(cs S '["cards"]')" "sizes: S cards"
t_dec_eq 0.900000 "$(cs S '["total"]')" "sizes: S total"
t_dec_eq "$(size_field "$sizes" S 3)" "$(cs S '["total"]')" "sizes: S total equals the oracle"
t_assert_eq "$(size_field "$sizes" S 2)" "$(cs S '["cards"]')" "sizes: S cards equal the oracle"
t_assert_eq 0.450000 "$(cs S '["mean"]')" "sizes: S mean"
t_assert_eq "$(size_field "$sizes" S 4)" "$(cs S '["mean"]')" "sizes: S mean equals the oracle"
t_assert_eq 1.00 "$(cs S '["constant"]')" "sizes: S constant"
t_assert_eq -0.550000 "$(cs S '["difference"]')" "sizes: S difference"
t_assert_eq 1 "$(cs M '["cards"]')" "sizes: M cards"
t_dec_eq 2.600000 "$(cs M '["total"]')" "sizes: M total"
t_dec_eq "$(size_field "$sizes" M 3)" "$(cs M '["total"]')" "sizes: M total equals the oracle"
t_assert_eq 2.600000 "$(cs M '["mean"]')" "sizes: M mean"
t_assert_eq 3.00 "$(cs M '["constant"]')" "sizes: M constant"
t_assert_eq -0.400000 "$(cs M '["difference"]')" "sizes: M difference"
t_assert_eq 0 "$(cs L '["cards"]')" "sizes: L cards"
t_dec_eq 0 "$(cs L '["total"]')" "sizes: L total"
t_assert_eq null "$(cs L '["mean"]')" "sizes: L mean is null, never zero"
t_assert_eq 8.00 "$(cs L '["constant"]')" "sizes: L constant"
t_assert_eq 1 "$(cs unsized '["cards"]')" "sizes: unsized cards"
t_dec_eq 0.250000 "$(cs unsized '["total"]')" "sizes: unsized total"
t_assert_eq "$(size_field "$sizes" unsized 2)" "$(cs unsized '["cards"]')" "sizes: unsized cards equal the oracle"
t_assert_eq '[]' "$(prow "$frag1" cost_per_card_size proja '["cards_without_cost"]')" "sizes: proja cards_without_cost is an empty list"
t_assert_eq '[]' "$(prow "$frag1" cost_per_card_size projb '["cards_without_cost"]')" "sizes: projb cards_without_cost is an empty list"
t_assert_eq '[]' "$(orow "$frag1" cost_per_card_size '["cards_without_cost"]')" "sizes: overall cards_without_cost is an empty list"
t_assert_eq '[4,"3.750000"]' "$(pyjson "$frag1" "[sum(v['cards'] for v in d['cost_per_card_size']['overall']['sizes'].values()), format(sum(__import__('decimal').Decimal(v['total']) for v in d['cost_per_card_size']['overall']['sizes'].values()), '.6f')]")" "sizes: the usage.tsv group is not counted anywhere"

# planted rows
jedit "$USAGE_BASE" "$work/usage-s1.json" 'g = [g for g in d["ledger_groups"] if g["task"] == "b-small"][0]; g["total"] = format(__import__("decimal").Decimal(g["total"]) + __import__("decimal").Decimal("0.125"), "f")'
run_eff "$P_REAL" "$work/out2a" "$work/usage-s1.json"
t_assert_eq 0 "$RR_RC" "planted total: exit 0: $RR_ERR"
fragsa="$work/out2a/efficiency.json"
t_dec_eq 0.125 "$(dec_diff "$(prow "$fragsa" cost_per_card_size proja '["sizes"]["S"]["total"]')" "$(cs S '["total"]')")" "planted total: the S total rises by exactly 0.125"
t_dec_eq 2.6 "$(prow "$fragsa" cost_per_card_size proja '["sizes"]["M"]["total"]')" "planted total: M is unchanged"
sizes_a="$(exp_sizes "$work/usage-s1.json" "$PLAN_DIR" proja)"
t_dec_eq "$(size_field "$sizes_a" S 3)" "$(prow "$fragsa" cost_per_card_size proja '["sizes"]["S"]["total"]')" "planted total: S equals the oracle for the copy"
t_assert_eq 1 "$([ "$(size_field "$sizes_a" S 3)" != "$(size_field "$sizes" S 3)" ] && echo 1 || echo 0)" "negative control: the oracle sees the planted total"

jedit "$USAGE_BASE" "$work/usage-g1.json" 'd["ledger_groups"].append({"project": "proja", "rows": 1, "source": "spent.tsv", "stage": "run-card", "step": "run-card", "task": "b-ghost", "total": "0.300000"})'
run_eff "$P_REAL" "$work/out2b" "$work/usage-g1.json"
t_assert_eq 0 "$RR_RC" "planted ghost card: exit 0: $RR_ERR"
fragsb="$work/out2b/efficiency.json"
t_assert_eq 2 "$(prow "$fragsb" cost_per_card_size proja '["sizes"]["unsized"]["cards"]')" "planted ghost card: it lands in unsized"
t_dec_eq 0.550000 "$(prow "$fragsb" cost_per_card_size proja '["sizes"]["unsized"]["total"]')" "planted ghost card: unsized total"
t_assert_eq 2 "$(prow "$fragsb" cost_per_card_size proja '["sizes"]["S"]["cards"]')" "planted ghost card: S cards unchanged"

# runtime stream: a card stream without a ledger group
new_home 2c
build_home "$T_HOME"
cp "$T_HOME/$NIGHT_REL/card-b-nosize.stdout.jsonl" "$T_HOME/$NIGHT_REL/card-b-nocost.stdout.jsonl"
run_eff "$P_REAL" "$work/out2c" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "no-cost card: exit 0: $RR_ERR"
fragsc="$work/out2c/efficiency.json"
t_assert_eq '["b-nocost"]' "$(prow "$fragsc" cost_per_card_size proja '["cards_without_cost"]')" "no-cost card: proja lists the card id"
t_assert_eq '["b-nocost"]' "$(orow "$fragsc" cost_per_card_size '["cards_without_cost"]')" "no-cost card: overall lists the card id"
t_assert_eq '[]' "$(prow "$fragsc" cost_per_card_size projb '["cards_without_cost"]')" "no-cost card: projb stays an empty list"
for s in S M L unsized; do
  t_assert_eq "$(pyjson "$frag1" "d['cost_per_card_size']['projects'][0]['sizes']['$s']")" "$(pyjson "$fragsc" "d['cost_per_card_size']['projects'][0]['sizes']['$s']")" "no-cost card: the $s figures do not change"
done

# ---------------------------------------------------------------- case 3: prefix misses and prefix cost

t_assert_eq '[8,3,1,"0.500000"]' "$(pyjson "$frag1" "[[p['launches'],p['cold_first'],p['breaks'],p['miss_rate']] for p in d['prefix_misses']['projects'] if p['project']=='proja'][0]")" "prefix misses: proja launches, cold_first, breaks, miss_rate"
t_assert_eq '[9,"0.444444"]' "$(pyjson "$frag1" "[d['prefix_misses']['overall']['launches'], d['prefix_misses']['overall']['miss_rate']]")" "prefix misses: overall launches and miss_rate"
t_assert_eq '[8,1500,50,500,"187.500000"]' "$(pyjson "$frag1" "[[p['launches'],p['tokens_total'],p['tokens_min'],p['tokens_max'],p['tokens_mean']] for p in d['prefix_cost']['projects'] if p['project']=='proja'][0]")" "prefix cost: proja tokens"
t_assert_eq 0.002844500 "$(prow "$frag1" prefix_cost proja '["cost_usd"]')" "prefix cost: proja cost_usd"
t_assert_eq 0.000355563 "$(prow "$frag1" prefix_cost proja '["cost_usd_mean"]')" "prefix cost: proja cost_usd_mean"
t_assert_eq null "$(prow "$frag1" prefix_cost proja '["cost_reason"]')" "prefix cost: proja cost_reason is null"
t_assert_eq 0.002863500 "$(orow "$frag1" prefix_cost '["cost_usd"]')" "prefix cost: overall cost_usd"
t_assert_eq 177.777778 "$(orow "$frag1" prefix_cost '["tokens_mean"]')" "prefix cost: overall tokens_mean"
t_assert_eq 1 "$(srow "$frag1" proja plan '["launches"]')" "prefix cost: plan stage launches"
t_assert_eq 500 "$(srow "$frag1" proja plan '["tokens_total"]')" "prefix cost: plan stage tokens"
t_assert_eq '[2,[100,200]]' "$(pyjson "$frag1" "[[s['launches'],[s['tokens_min'],s['tokens_max']]] for s in d['prefix_cost']['stages'] if s['project']=='proja' and s['stage']=='build'][0]")" "prefix cost: build stage launches, min and max"
t_assert_eq '[1,50]' "$(pyjson "$frag1" "[[s['launches'],s['tokens_total']] for s in d['prefix_cost']['stages'] if s['project']=='proja' and s['stage']=='critique'][0]")" "prefix cost: critique stage"
t_assert_eq '[4,650]' "$(pyjson "$frag1" "[[s['launches'],s['tokens_total']] for s in d['prefix_cost']['stages'] if s['project']=='proja' and s['stage']=='run-card'][0]")" "prefix cost: run-card stage"

# prices absent and invalid: tokens stay, USD fields are null
use_home1
run_eff "$P_REAL" "$work/out3a" "$USAGE_BASE" HARNESS_RETRO_PRICES=
t_assert_eq 0 "$RR_RC" "prices absent: exit 0: $RR_ERR"
printf '{"schema":2}\n' >"$work/prices-bad-schema.json"
run_eff "$P_REAL" "$work/out3b" "$USAGE_BASE" HARNESS_RETRO_PRICES="$work/prices-bad-schema.json"
t_assert_eq 0 "$RR_RC" "prices invalid: exit 0: $RR_ERR"
for pair in "a:absent:prices-absent" "b:invalid:prices-invalid"; do
  k="${pair%%:*}"
  rest="${pair#*:}"
  st="${rest%%:*}"
  rs="${rest#*:}"
  f="$work/out3$k/efficiency.json"
  t_assert_eq "$st" "$(fig "$f" 'd["inputs"]["prices"]["state"]')" "prices $st: inputs.prices.state"
  t_assert_eq '[8,1500,"187.500000"]' "$(pyjson "$f" "[[p['launches'],p['tokens_total'],p['tokens_mean']] for p in d['prefix_cost']['projects'] if p['project']=='proja'][0]")" "prices $st: token fields unchanged"
  t_assert_eq null "$(prow "$f" prefix_cost proja '["cost_usd"]')" "prices $st: proja cost_usd is null"
  t_assert_eq null "$(orow "$f" prefix_cost '["cost_usd"]')" "prices $st: overall cost_usd is null"
  t_assert_eq "$rs" "$(prow "$f" prefix_cost proja '["cost_reason"]')" "prices $st: cost_reason"
done

# a repeated message id of the same stage is skipped also in a later launch
new_home 3d
build_home "$T_HOME"
cp "$T_HOME/$UA_REL/build.001.stdout.jsonl" "$T_HOME/$UA_REL/build.003.stdout.jsonl"
run_eff "$P_REAL" "$work/out3d" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "duplicate message id: later launch: exit 0: $RR_ERR"
frag3d="$work/out3d/efficiency.json"
t_assert_eq 8 "$(prow "$frag3d" prefix_misses proja '["launches"]')" "duplicate message id: a later launch repeating m4 and m5 adds no prefix_misses launch"
t_assert_eq '[8,1500]' "$(pyjson "$frag3d" "[[p['launches'],p['tokens_total']] for p in d['prefix_cost']['projects'] if p['project']=='proja'][0]")" "duplicate message id: a later launch adds no prefix_cost launch or tokens"

# ---------------------------------------------------------------- case 4: tiers and roles

tsh() { prow "$frag1" tier_share proja "$1"; }
t_dec_eq 3.5 "$(tsh '["tiers"]["sonnet"]["cost"]')" "tiers: sonnet cost"
t_dec_eq 1.5 "$(tsh '["tiers"]["opus"]["cost"]')" "tiers: opus cost"
t_dec_eq 3.75 "$(tsh '["tiers"]["haiku"]["cost"]')" "tiers: haiku cost"
t_dec_eq 8.75 "$(tsh '["cost_total"]')" "tiers: cost total"
t_assert_eq priced "$(tsh '["cost_state"]')" "tiers: cost_state priced"
t_assert_eq 0.400000 "$(tsh '["tiers"]["sonnet"]["cost_share"]')" "tiers: sonnet cost share"
t_assert_eq 0.171429 "$(tsh '["tiers"]["opus"]["cost_share"]')" "tiers: opus cost share"
t_assert_eq 0.428571 "$(tsh '["tiers"]["haiku"]["cost_share"]')" "tiers: haiku cost share"
t_assert_eq '[1700,400,850]' "$(pyjson "$frag1" "[[t['input_side_tokens'] for t in (p['tiers']['sonnet'], p['tiers']['opus'], p['tiers']['haiku'])] for p in d['tier_share']['projects'] if p['project']=='proja'][0]")" "tiers: input-side tokens"
t_assert_eq 2950 "$(tsh '["token_total"]')" "tiers: token total"
t_assert_eq 0.576271 "$(tsh '["tiers"]["sonnet"]["token_share"]')" "tiers: sonnet token share"
t_assert_eq 0.135593 "$(tsh '["tiers"]["opus"]["token_share"]')" "tiers: opus token share"
t_assert_eq 0.288136 "$(tsh '["tiers"]["haiku"]["token_share"]')" "tiers: haiku token share"
t_dec_eq 0 "$(tsh '["tiers"]["other"]["cost"]')" "tiers: other cost"
t_assert_eq 0.000000 "$(tsh '["tiers"]["other"]["cost_share"]')" "tiers: other cost share"

# an unpriced opus row: cost fields go null, token shares stay
use_home1
jedit "$USAGE_BASE" "$work/usage-np.json" '[m.__setitem__("cost", None) for m in d["models"] if "opus" in m["model"]]'
run_eff "$P_REAL" "$work/out4b" "$work/usage-np.json"
t_assert_eq 0 "$RR_RC" "unpriced opus: exit 0: $RR_ERR"
frag4b="$work/out4b/efficiency.json"
t_assert_eq unpriced "$(prow "$frag4b" tier_share proja '["cost_state"]')" "unpriced opus: cost_state"
t_assert_eq '[null,null,null,null]' "$(pyjson "$frag4b" "[[p['tiers'][t]['cost_share'] for t in ('sonnet','opus','haiku','other')] for p in d['tier_share']['projects'] if p['project']=='proja'][0]")" "unpriced opus: cost shares are null"
t_assert_eq "$(pyjson "$frag1" "[[p['tiers'][t]['token_share'] for t in ('sonnet','opus','haiku','other')] for p in d['tier_share']['projects'] if p['project']=='proja'][0]")" "$(pyjson "$frag4b" "[[p['tiers'][t]['token_share'] for t in ('sonnet','opus','haiku','other')] for p in d['tier_share']['projects'] if p['project']=='proja'][0]")" "unpriced opus: token shares unchanged"

# opus in critics and decomposer
orl() { prow "$frag1" opus_roles proja "$1"; }
t_assert_eq "$CRIT_MSG" "$(orl '["critics"]["messages"]')" "roles: critics messages"
t_assert_eq "$CRIT_TOK" "$(orl '["critics"]["input_side_tokens"]')" "roles: critics input-side tokens"
t_assert_eq 0.500000 "$(orl '["critics"]["opus_share_messages"]')" "roles: critics opus share of messages"
t_assert_eq 0.333333 "$(orl '["critics"]["opus_share_tokens"]')" "roles: critics opus share of tokens"
t_assert_eq 1.000000 "$(orl '["decomposer"]["opus_share_messages"]')" "roles: decomposer opus share of messages"
t_assert_eq 1.000000 "$(orl '["decomposer"]["opus_share_tokens"]')" "roles: decomposer opus share of tokens"
t_assert_eq '["fl-decomposer","harness:wf-critique"]' "$(orl '["spellings"]')" "roles: spellings"
for g in critics decomposer; do
  t_assert_eq no-role-messages "$(prow "$frag1" opus_roles projb "[\"$g\"][\"state\"]")" "roles: projb $g state"
  t_assert_eq '[null,null]' "$(pyjson "$frag1" "[[p['$g']['opus_share_messages'],p['$g']['opus_share_tokens']] for p in d['opus_roles']['projects'] if p['project']=='projb'][0]")" "roles: projb $g shares are null, never made up"
done

# runtime stream: an unknown role spelling
new_home 4c
build_home "$T_HOME"
sed 's/harness:wf-critique/other:unknown-agent/' "$HOME_1/$UA_REL/critique.001.stdout.jsonl" >"$T_HOME/$UA_REL/critique.001.stdout.jsonl"
t_assert_eq 0 "$(grep -c 'harness:wf-critique' "$T_HOME/$UA_REL/critique.001.stdout.jsonl" || true)" "roles: the spelling was rewritten in the copy"
run_eff "$P_REAL" "$work/out4c" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "unknown role: exit 0: $RR_ERR"
t_assert_eq no-role-messages "$(prow "$work/out4c/efficiency.json" opus_roles proja '["critics"]["state"]')" "unknown role: the critics group has no role messages"
t_assert_eq null "$(prow "$work/out4c/efficiency.json" opus_roles proja '["critics"]["opus_share_messages"]')" "unknown role: no made-up share"

# duplicate message id inside one stream
new_home 4d
build_home "$T_HOME"
dup_line "$T_HOME/$UA_REL/critique.001.stdout.jsonl" '"id":"m8"'
t_assert_eq 2 "$(grep -cF '"id":"m8"' "$T_HOME/$UA_REL/critique.001.stdout.jsonl")" "duplicate message id: the copy holds the repeated m8 line twice"
run_eff "$P_REAL" "$work/out4d" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "duplicate message id: critics: exit 0: $RR_ERR"
frag4d="$work/out4d/efficiency.json"
t_assert_eq "$CRIT_MSG" "$(prow "$frag4d" opus_roles proja '["critics"]["messages"]')" "duplicate message id: critics messages stay opus 1, sonnet 1"
t_assert_eq "$CRIT_TOK" "$(prow "$frag4d" opus_roles proja '["critics"]["input_side_tokens"]')" "duplicate message id: critics tokens stay opus 100, sonnet 200"
t_assert_eq 0.500000 "$(prow "$frag4d" opus_roles proja '["critics"]["opus_share_messages"]')" "duplicate message id: critics message share stays 0.500000"
t_assert_eq 0.333333 "$(prow "$frag4d" opus_roles proja '["critics"]["opus_share_tokens"]')" "duplicate message id: critics token share stays 0.333333"

# ---------------------------------------------------------------- case 5: critic iterations

t_assert_eq '[3,5,2,5,"2.500000"]' "$(pyjson "$frag1" "[[p['tasks'],p['critique_files'],p['pass_count'],p['rounds'],p['iterations_per_pass']] for p in d['critic_iterations']['projects'] if p['project']=='proja'][0]")" "critics: proja tasks, files, pass count, rounds, ratio"
t_assert_eq 0 "$(prow "$frag1" critic_iterations projb '["tasks"]')" "critics: projb tasks"
t_assert_eq null "$(prow "$frag1" critic_iterations projb '["iterations_per_pass"]')" "critics: projb ratio is null"
t_assert_eq 2.500000 "$(orow "$frag1" critic_iterations '["iterations_per_pass"]')" "critics: overall ratio"

new_home 5b
mkdir -p "$T_HOME/Projects/projf/.tasks/job-f/critique"
printf '# Critique\n\nVerdict: FAIL\n' >"$T_HOME/Projects/projf/.tasks/job-f/critique/critique.md"
run_eff "$P_REAL" "$work/out5b" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "critics without a pass: exit 0: $RR_ERR"
frag5b="$work/out5b/efficiency.json"
t_assert_eq '[1,1,0,1]' "$(pyjson "$frag5b" "[[p['tasks'],p['critique_files'],p['pass_count'],p['rounds']] for p in d['critic_iterations']['projects'] if p['project']=='projf'][0]")" "critics without a pass: the counts"
t_assert_eq null "$(prow "$frag5b" critic_iterations projf '["iterations_per_pass"]')" "critics without a pass: the ratio is null, never 0"
t_assert_eq null "$(orow "$frag5b" critic_iterations '["iterations_per_pass"]')" "critics without a pass: the overall ratio is null"

# ---------------------------------------------------------------- case 6: discarded work

dw() { prow "$frag1" discarded_work proja "$1"; }
t_assert_eq 1 "$(dw '["reverted_cards"]["cards"]')" "discarded: reverted cards (the b-mid card with a failed revert is not counted)"
t_assert_eq 2 "$(dw '["reverted_cards"]["messages"]')" "discarded: reverted messages"
t_assert_eq 400 "$(dw '["reverted_cards"]["input_side_tokens"]')" "discarded: reverted tokens"
t_assert_eq 0.500000 "$(dw '["reverted_cards"]["ledger_cost"]')" "discarded: reverted ledger cost"
t_assert_eq 1 "$(dw '["failed_launches"]["launches"]')" "discarded: failed launches (the reverted card launch is counted once, as reverted)"
t_assert_eq 1 "$(dw '["failed_launches"]["messages"]')" "discarded: failed messages"
t_assert_eq 200 "$(dw '["failed_launches"]["input_side_tokens"]')" "discarded: failed tokens"
t_assert_eq 600 "$(dw '["input_side_tokens_total"]')" "discarded: total tokens"
t_assert_eq 600 "$(orow "$frag1" discarded_work '["input_side_tokens_total"]')" "discarded: overall total tokens"

# duplicate message id inside the reverted card stream
new_home 6b
build_home "$T_HOME"
dup_line "$T_HOME/$NIGHT_REL/card-b-rev.stdout.jsonl" '"id":"m14"'
t_assert_eq 2 "$(grep -cF '"id":"m14"' "$T_HOME/$NIGHT_REL/card-b-rev.stdout.jsonl")" "duplicate message id: the copy holds the repeated m14 line twice"
run_eff "$P_REAL" "$work/out6b" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "duplicate message id: reverted card: exit 0: $RR_ERR"
frag6b="$work/out6b/efficiency.json"
t_assert_eq '[1,2,400,"0.500000"]' "$(pyjson "$frag6b" "[[r['cards'],r['messages'],r['input_side_tokens'],r['ledger_cost']] for r in [[p for p in d['discarded_work']['projects'] if p['project']=='proja'][0]['reverted_cards']]][0]")" "duplicate message id: reverted cards stay 1 card, 2 messages, 400 tokens, ledger 0.500000"
t_assert_eq '[1,1,200]' "$(pyjson "$frag6b" "[[r['launches'],r['messages'],r['input_side_tokens']] for r in [[p for p in d['discarded_work']['projects'] if p['project']=='proja'][0]['failed_launches']]][0]")" "duplicate message id: failed launches stay 1 launch, 1 message, 200 tokens"
t_assert_eq 600 "$(prow "$frag6b" discarded_work proja '["input_side_tokens_total"]')" "duplicate message id: the total stays 600"

# a launch without a result line is failed
new_home 6c
build_home "$T_HOME"
grep -v '"type":"result"' "$HOME_1/$NIGHT_REL/card-b-small.stdout.jsonl" >"$T_HOME/$NIGHT_REL/card-b-small.stdout.jsonl" || true
t_assert_eq 0 "$(grep -c '"type":"result"' "$T_HOME/$NIGHT_REL/card-b-small.stdout.jsonl" || true)" "no result line: the copy lost its result line"
run_eff "$P_REAL" "$work/out6c" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "no result line: exit 0: $RR_ERR"
frag6c="$work/out6c/efficiency.json"
t_assert_eq 2 "$(prow "$frag6c" discarded_work proja '["failed_launches"]["launches"]')" "no result line: failed launches"
t_assert_eq 300 "$(prow "$frag6c" discarded_work proja '["failed_launches"]["input_side_tokens"]')" "no result line: failed tokens"

# no usable usage.json: the ledger cost is null, tokens stay
use_home1
run_eff "$P_REAL" "$work/out6d" none
t_assert_eq 0 "$RR_RC" "no usage.json: exit 0: $RR_ERR"
t_assert_eq null "$(prow "$work/out6d/efficiency.json" discarded_work proja '["reverted_cards"]["ledger_cost"]')" "no usage.json: ledger_cost is null"
t_assert_eq '[400,200,600]' "$(pyjson "$work/out6d/efficiency.json" "[[p['reverted_cards']['input_side_tokens'],p['failed_launches']['input_side_tokens'],p['input_side_tokens_total']] for p in d['discarded_work']['projects'] if p['project']=='proja'][0]")" "no usage.json: token figures unchanged"

# ---------------------------------------------------------------- case 7: large outputs (runtime streams)

new_home 7
mkdir -p "$T_HOME/Projects/projl/.tasks/job-l/execution/unattended"
mk_large "$T_HOME/Projects/projl/.tasks/job-l/execution/unattended/build.stdout.jsonl" 0
run_eff "$P_REAL" "$work/out7a" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "large outputs: exit 0: $RR_ERR"
frag7a="$work/out7a/efficiency.json"
t_assert_eq 40000 "$(fig "$frag7a" 'd["large_outputs"]["threshold_chars"]')" "large outputs: threshold"
t_assert_eq '[4,3,120001,{"Read":3}]' "$(pyjson "$frag7a" "[[p['results'],p['large'],p['large_chars'],p['by_tool']] for p in d['large_outputs']['projects'] if p['project']=='projl'][0]")" "large outputs: results, large, large_chars, by_tool (39999 is below, 40000 and 40001 at or above, two items of 20000 count as one)"
t_assert_eq 1 "$([ "$(wc -c <"$frag7a" | tr -d ' ')" -lt 20000 ] && echo 1 || echo 0)" "large outputs: the fragment stores no tool output text"
mk_large "$T_HOME/Projects/projl/.tasks/job-l/execution/unattended/build.stdout.jsonl" 1
run_eff "$P_REAL" "$work/out7b" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "large outputs with an unmatched result: exit 0: $RR_ERR"
t_assert_eq '[5,4,160001,{"Read":3,"unknown":1}]' "$(pyjson "$work/out7b/efficiency.json" "[[p['results'],p['large'],p['large_chars'],p['by_tool']] for p in d['large_outputs']['projects'] if p['project']=='projl'][0]")" "large outputs: an unmatched result counts as unknown"

# ---------------------------------------------------------------- case 8: repeated reads and a secret-looking path

t_assert_eq '[4,1,1]' "$(pyjson "$frag1" "[[p['reads'],p['files_repeated'],p['extra_reads']] for p in d['repeated_reads']['projects'] if p['project']=='proja'][0]")" "reads: proja reads, files_repeated, extra_reads (the reads of /work/a.txt in two launches do not repeat each other)"

SEC_A="sec"
SEC_B="rets"
SEC_C="canary"
SEC_D=".pem"
new_home 8
build_home "$T_HOME"
mkdir -p "$T_HOME/Projects/projs/$SEC_A$SEC_B" "$T_HOME/Projects/projs/.tasks/job-s/execution/unattended"
fifo="$T_HOME/Projects/projs/$SEC_A$SEC_B/$SEC_C$SEC_D"
mkfifo "$fifo"
python3 -I -c 'import json, sys
rows = [{"type": "assistant", "message": {"id": "ms1", "model": "claude-sonnet-4-5",
         "content": [{"type": "tool_use", "id": "S1", "name": "Read", "input": {"file_path": sys.argv[2]}}],
         "usage": {"input_tokens": 10, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 90}},
         "parent_tool_use_id": None},
        {"type": "result", "subtype": "success", "is_error": False, "session_id": "ss1", "modelUsage": {}}]
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    for r in rows:
        fh.write(json.dumps(r, separators=(",", ":")) + "\n")' "$T_HOME/Projects/projs/.tasks/job-s/execution/unattended/build.stdout.jsonl" "$fifo"
t_assert_eq 1 "$(grep -c "$SEC_C" "$T_HOME/Projects/projs/.tasks/job-s/execution/unattended/build.stdout.jsonl")" "negative control: the stream names the FIFO path"
snap8_before="$(snapshot "$T_HOME")"
t_assert_contains "$snap8_before" "$SEC_C$SEC_D" "negative control: the snapshot lists the FIFO"
RR_LIMIT=30 run_eff "$P_REAL" "$work/out8" "$USAGE_BASE"
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "run over a FIFO path finished"
fi
t_assert_eq 0 "$RR_RC" "FIFO path: exit 0: $RR_ERR"
frag8="$work/out8/efficiency.json"
t_assert_eq 1 "$(prow "$frag8" repeated_reads projs '["reads"]')" "FIFO path: the read is counted"
t_assert_eq 5 "$(orow "$frag8" repeated_reads '["reads"]')" "FIFO path: overall reads"
t_assert_eq 0 "$(leak_count "$work/out8" "$SEC_C")" "FIFO path: no path text in the output tree"
t_assert_eq 0 "$(leak_count "$work/out8" /work/a.txt)" "FIFO path: no file_path text in the output tree"
t_assert_not_contains "$RR_OUT$RR_ERR" "$SEC_C" "FIFO path: no path text in stdout or stderr"
snap8_after="$(snapshot "$T_HOME")"
t_assert_eq "$snap8_before" "$snap8_after" "FIFO path: the scratch home is unchanged"
mkdir -p "$work/leak-control"
printf '/work/a.txt\n' >"$work/leak-control/in.txt"
t_assert_eq 1 "$(leak_count "$work/leak-control" /work/a.txt)" "negative control: leak_count finds a planted path"

# ---------------------------------------------------------------- case 9: usage-limit idle time

t_assert_eq '[4,1890]' "$(pyjson "$frag1" "[[p['waits'],p['seconds']] for p in d['usage_limit_idle']['projects'] if p['project']=='proja'][0]")" "idle: proja waits and seconds"
t_assert_eq "$(exp_idle "$HOME_1/$UA_REL/driver.log" "$HOME_1/$NIGHT_REL/driver.log")" "$(prow "$frag1" usage_limit_idle proja '["seconds"]')" "idle: proja seconds equal the oracle"
t_assert_eq '[0,0]' "$(pyjson "$frag1" "[[p['waits'],p['seconds']] for p in d['usage_limit_idle']['projects'] if p['project']=='projb'][0]")" "idle: projb waits and seconds"
t_assert_eq 1890 "$(orow "$frag1" usage_limit_idle '["seconds"]')" "idle: overall seconds"

new_home 9
build_home "$T_HOME"
LOG9="$T_HOME/$UA_REL/driver.log"
printf '%s\n' '2026-12-12T04:00:00Z waiting for usage limit until 2026-12-12T04:10:00Z' \
  '2026-12-12T04:05:00Z waiting for usage limit until 2026-12-12T04:15:00Z' >>"$LOG9"
run_eff "$P_REAL" "$work/out9a" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "idle overlap: exit 0: $RR_ERR"
t_assert_eq '[6,3090]' "$(pyjson "$work/out9a/efficiency.json" "[[p['waits'],p['seconds']] for p in d['usage_limit_idle']['projects'] if p['project']=='proja'][0]")" "idle overlap: two overlapping waits add 600 and 600 (no merging)"
t_assert_eq "$(exp_idle "$LOG9" "$T_HOME/$NIGHT_REL/driver.log")" "$(prow "$work/out9a/efficiency.json" usage_limit_idle proja '["seconds"]')" "idle overlap: seconds equal the oracle"
printf '%s\n' '2026-12-12T05:00:00Z waiting for usage limit until tomorrow-ish' >>"$LOG9"
run_eff "$P_REAL" "$work/out9b" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "idle unparsable: exit 0: $RR_ERR"
t_assert_eq '[6,3090]' "$(pyjson "$work/out9b/efficiency.json" "[[p['waits'],p['seconds']] for p in d['usage_limit_idle']['projects'] if p['project']=='proja'][0]")" "idle unparsable: an unparsable resume token adds no wait"

# ---------------------------------------------------------------- case 10: robustness

# a sealed stream gives the same figures as the plain one
new_home 10
build_home "$T_HOME"
zstd -q -c "$T_HOME/$UA_REL/build.001.stdout.jsonl" >"$T_HOME/$UA_REL/build.001.stdout.jsonl.zst"
rm "$T_HOME/$UA_REL/build.001.stdout.jsonl"
HOME_10="$T_HOME"
run_eff "$P_REAL" "$work/out10a" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "sealed stream: exit 0: $RR_ERR"
t_assert_eq "$(figs_json "$frag1")" "$(figs_json "$work/out10a/efficiency.json")" "sealed stream: the figures equal the plain run"
t_assert_eq 1 "$([ "$(figs_json "$frag1")" != "" ] && echo 1 || echo 0)" "negative control: the compared figures are not empty"
t_assert_eq '[]' "$(fig "$work/out10a/efficiency.json" 'd["deferred"]')" "sealed stream: nothing deferred"

# zstd absent: the launch is skipped and the rest is unchanged
mkdir -p "$work/nozstd"
for t in bash dirname basename cat mkdir pwd uname date sed grep tr head env; do
  src="$(command -v "$t" || true)"
  [ -n "$src" ] || continue
  ln -sf "$src" "$work/nozstd/$t"
done
ln -sf "$(command -v python3)" "$work/nozstd/python3"
ln -sf "$(command -v git)" "$work/nozstd/git"
T_HOME="$HOME_10"
run_eff "$P_REAL" "$work/out10b" "$USAGE_BASE" PATH="$work/nozstd"
t_assert_eq 0 "$RR_RC" "zstd absent: exit 0: $RR_ERR"
frag10b="$work/out10b/efficiency.json"
t_assert_eq '["DEFERRED (tool-absent:zstd): zstd -dc projects/proja/.tasks/job-a/execution/unattended/build.001.stdout.jsonl.zst"]' "$(fig "$frag10b" 'd["deferred"]')" "zstd absent: the deferred line names the sealed launch"
t_assert_eq '[7,3,1,"0.571429"]' "$(pyjson "$frag10b" "[[p['launches'],p['cold_first'],p['breaks'],p['miss_rate']] for p in d['prefix_misses']['projects'] if p['project']=='proja'][0]")" "zstd absent: proja prefix misses"
t_assert_eq '[8,"0.500000"]' "$(pyjson "$frag10b" "[d['prefix_misses']['overall']['launches'], d['prefix_misses']['overall']['miss_rate']]")" "zstd absent: overall prefix misses"
t_assert_eq '[7,1400,"200.000000"]' "$(pyjson "$frag10b" "[[p['launches'],p['tokens_total'],p['tokens_mean']] for p in d['prefix_cost']['projects'] if p['project']=='proja'][0]")" "zstd absent: proja prefix cost"
t_assert_eq 1500 "$(orow "$frag10b" prefix_cost '["tokens_total"]')" "zstd absent: overall prefix cost tokens"
t_assert_eq '[3,1,1]' "$(pyjson "$frag10b" "[[p['reads'],p['files_repeated'],p['extra_reads']] for p in d['repeated_reads']['projects'] if p['project']=='proja'][0]")" "zstd absent: proja repeated reads"
t_assert_eq 3 "$(prow "$frag10b" large_outputs proja '["results"]')" "zstd absent: proja large-output results"
t_assert_eq 0.659322 "$(prow "$frag10b" cache_read_ratio proja '["ratio"]')" "zstd absent: the usage-based ratio is unchanged"
t_assert_eq 1 "$(prow "$frag10b" discarded_work proja '["failed_launches"]["launches"]')" "zstd absent: failed launches are unchanged"
t_assert_eq 1890 "$(prow "$frag10b" usage_limit_idle proja '["seconds"]')" "zstd absent: idle seconds are unchanged"

# missing, unparsable and non-schema-1 usage.json
new_home 10c
build_home "$T_HOME"
printf 'this is not json' >"$work/usage-bad.json"
printf '{"schema":2}\n' >"$work/usage-s2.json"
for triple in "none:absent:none" "bad:unreadable:$work/usage-bad.json" "s2:schema-mismatch:$work/usage-s2.json"; do
  tag="${triple%%:*}"
  rest="${triple#*:}"
  want="${rest%%:*}"
  src="${rest#*:}"
  run_eff "$P_REAL" "$work/out10c-$tag" "$src"
  t_assert_eq 0 "$RR_RC" "usage $want: exit 0: $RR_ERR"
  f="$work/out10c-$tag/efficiency.json"
  t_assert_eq 1 "$(test -s "$f" && echo 1 || echo 0)" "usage $want: the fragment is written"
  t_assert_eq "$want" "$(fig "$f" 'd["inputs"]["usage_fragment"]["state"]')" "usage $want: inputs.usage_fragment.state"
  for k in tier_share cache_read_ratio cost_per_card_size; do
    t_assert_eq no-usage-fragment "$(fig "$f" "d['$k']['state']")" "usage $want: $k state"
    t_assert_eq null "$(fig "$f" "d['$k']['overall']")" "usage $want: $k overall is null"
  done
  t_assert_eq "$(fig "$frag1" 'd["prefix_misses"]')" "$(fig "$f" 'd["prefix_misses"]')" "usage $want: prefix_misses keeps its base value"
  t_assert_eq "$(fig "$frag1" 'd["usage_limit_idle"]')" "$(fig "$f" 'd["usage_limit_idle"]')" "usage $want: usage_limit_idle keeps its base value"
done

# ---------------------------------------------------------------- case 11: determinism and read-only

new_home 11
build_home "$T_HOME"
snap_before="$(snapshot "$T_HOME")"
t_assert_contains "$snap_before" "/Projects/proja/.night/2026-12-12/spent.tsv" "negative control: the snapshot lists a fixture file"
out11a="$work/out11a"
run_eff "$P_REAL" "$out11a" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "determinism: first run exits 0: $RR_ERR"
snap_after="$(snapshot "$T_HOME")"
t_assert_eq "$snap_before" "$snap_after" "the scratch home is unchanged after a run"
run_eff "$P_REAL" "$work/out11b" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "determinism: second run exits 0: $RR_ERR"
run_eff "$P_REAL" "$work/out11c" "$USAGE_BASE" PYTHONHASHSEED=0
t_assert_eq 0 "$RR_RC" "determinism: PYTHONHASHSEED=0 run exits 0: $RR_ERR"
run_eff "$P_REAL" "$work/out11d" "$USAGE_BASE" PYTHONHASHSEED=1
t_assert_eq 0 "$RR_RC" "determinism: PYTHONHASHSEED=1 run exits 0: $RR_ERR"
snap_after="$(snapshot "$T_HOME")"
t_assert_eq "$snap_before" "$snap_after" "the scratch home is unchanged after four runs"
for n in b c d; do
  cmp_rc=0
  cmp -s "$out11a/efficiency.json" "$work/out11$n/efficiency.json" || cmp_rc=$?
  t_assert_eq 0 "$cmp_rc" "efficiency.json is byte-identical (run $n)"
done
t_assert_eq 1 "$(test -s "$out11a/efficiency.json" && echo 1 || echo 0)" "negative control: the compared file is not empty"
cp "$out11a/efficiency.json" "$work/efficiency-changed.json"
printf ' ' >>"$work/efficiency-changed.json"
cmp_rc=0
cmp -s "$out11a/efficiency.json" "$work/efficiency-changed.json" || cmp_rc=$?
t_assert_eq 1 "$cmp_rc" "negative control: cmp reports a changed file"

# the same fixtures created in reverse order give the same bytes
T_HOME="$work/home-11r"
T_HH="$work/hh-11r"
mkdir -p "$T_HH"
copy_reverse "$FX/home" "$T_HOME"
rename_dots "$T_HOME"
run_eff "$P_REAL" "$work/out11r" "$USAGE_BASE"
t_assert_eq 0 "$RR_RC" "reverse creation order: exit 0: $RR_ERR"
cmp_rc=0
cmp -s "$out11a/efficiency.json" "$work/out11r/efficiency.json" || cmp_rc=$?
t_assert_eq 0 "$cmp_rc" "reverse creation order: efficiency.json is byte-identical"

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
t_assert_eq 0 "$(grep -c -E -e "$m1$m2" "$here/test-retro-efficiency.sh" || true)" "static scan: no task-id marker in this test"
t_assert_eq "" "$(grep -rlE -e "$m1$m2" "$FX" || true)" "static scan: no task-id marker below the fixtures directory"
printf 'x %s-123 y\n' "$m1" >"$work/planted-marker.txt"
t_assert_eq 1 "$(grep -c -E -e "$m1$m2" "$work/planted-marker.txt" || true)" "negative control: the marker scan reports a planted marker"
mkdir -p "$work/planted-fx"
cp "$work/planted-marker.txt" "$work/planted-fx/f.json"
t_assert_eq 1 "$(grep -rlE -e "$m1$m2" "$work/planted-fx" | wc -l | tr -d ' ')" "negative control: the recursive marker scan reports a planted marker"

t_summary
