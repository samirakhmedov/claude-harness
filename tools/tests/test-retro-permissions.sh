#!/usr/bin/env bash
# Tests for plugins/harness/lib/retro-permissions.sh through the real entry
# (harness-retro collect permissions --out <dir>) from a scratch copy of the plugin tree. The module is the
# real file, never a stub, so its only Python block runs in every case. Fixtures live under
# fixtures/retro/permissions; directories whose runtime name starts with a dot are stored as dot-* (the
# repository ignores .tasks/) and renamed after the copy. Sealed (zstd) streams, secret-named files and FIFOs
# are created at runtime only. Every run of the tool goes through h_timeout; a FIFO opened by mistake would
# otherwise hang the suite. No network and no model call is made.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/retro/permissions"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-permissions.sh"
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

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0

NOW_A=1797069600 # 2026-12-12T10:00:00Z
PAIR_PLAIN="$FX/pair/Projects/pairplain/dot-tasks/job-p/execution/unattended/build.stdout.jsonl"
STREAM_REL=".tasks/job-p/execution/unattended"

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
  for f in portable.sh capabilities.sh retro-common.sh retro-permissions.sh; do
    cp "$PLUG_SRC/lib/$f" "$d/lib/$f"
  done
  chmod +x "$d/bin/harness-retro"
}

# put_stream <home> <project> <name> <source-file> <plain|zst>: one stage stream below the project.
put_stream() {
  local dir="$1/Projects/$2/$STREAM_REL"
  mkdir -p "$dir"
  if [ "$5" = zst ]; then
    zstd -q -c "$4" >"$dir/$3"
  else
    cp "$4" "$dir/$3"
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

# run_perm <plugin-dir> <out-dir> [VAR=value ...]: the permissions collector through the real entry.
run_perm() {
  local plug="$1" out="$2"
  shift 2
  run_retro "$plug" ${@+"$@"} -- collect permissions --out "$out"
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

# row_of <fragment> <family>: project, role, count, reason types, auto values and unconfirmed of the rows.
row_of() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
rows = [[r["project"], r["role"], r["count"], r["decision_reason_types"], r["auto_mode_unchecked"],
         r["unconfirmed"]] for r in d["rows"] if r["family"] == sys.argv[2]]
print(json.dumps(rows, separators=(",", ":")))' "$1" "$2"
}

# label_of <fragment> <family>: the label of the family.
label_of() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
print(",".join(f["label"] for f in d["families"] if f["family"] == sys.argv[2]))' "$1" "$2"
}

# cit_of <fragment> <host> <project> <kind>: the citation of the host row.
cit_of() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
print(",".join(h["citation"] for h in d["hosts"]
               if (h["host"], h["project"], h["kind"]) == (sys.argv[2], sys.argv[3], sys.argv[4])))' "$1" "$2" "$3" "$4"
}

# host_count <fragment> <host> <project> <kind>: the count of the host row.
host_count() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
print(",".join(str(h["count"]) for h in d["hosts"]
               if (h["host"], h["project"], h["kind"]) == (sys.argv[2], sys.argv[3], sys.argv[4])))' "$1" "$2" "$3" "$4"
}

# rows_bare <fragment> <project>: the rows of one project without project and citation, as sorted JSON.
rows_bare() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
rows = [{k: v for k, v in r.items() if k not in ("project", "citation")}
        for r in d["rows"] if r["project"] == sys.argv[2]]
print(json.dumps(rows, sort_keys=True, separators=(",", ":")))' "$1" "$2"
}

P_REAL="$work/plug-real"
make_plugin "$P_REAL"

# ---------------------------------------------------------------- case 1: rich home

T_HOME="$work/home1"
T_HH="$work/hh1"
build_home "$T_HOME" home
mkdir -p "$T_HH"
out1="$work/out1"
run_perm "$P_REAL" "$out1"
t_assert_eq 0 "$RR_RC" "rich home: exit 0: $RR_ERR"
frag1="$out1/permissions.json"
t_assert_eq 1 "$(test -s "$frag1" && echo 1 || echo 0)" "rich home: permissions.json written"
t_assert_eq 1 "$(pyjson "$frag1" 'd["schema"]')" "rich home: schema 1"
t_assert_eq 6 "$(pyjson "$frag1" 'd["totals"]["denials"]')" "rich home: six denials (a duplicate id counts once)"
t_assert_eq 1 "$(pyjson "$frag1" 'd["totals"]["unconfirmed"]')" "rich home: one unconfirmed denial"
t_assert_eq '{"no_check_in_session":1,"no_verdict":1}' "$(pyjson "$frag1" 'd["totals"]["auto_mode_unchecked"]')" \
  "rich home: auto mode tally"
t_assert_eq '{"proja":3,"projb":3}' "$(pyjson "$frag1" '{r["project"]: r["count"] for r in d["by_project"]}')" \
  "rich home: by_project"
t_assert_eq '{"build":2,"card":1,"general-purpose":1,"reviewer":2}' \
  "$(pyjson "$frag1" '{r["role"]: r["count"] for r in d["by_role"]}')" "rich home: by_role"
t_assert_eq '[]' "$(pyjson "$frag1" 'd["deferred"]')" "rich home: nothing deferred"
t_assert_eq '[]' "$(pyjson "$frag1" 'd["unreadable"]')" "rich home: nothing unreadable"
t_assert_eq 6 "$(pyjson "$frag1" 'len(d["rows"])')" "rich home: six rows"

# rows (the Write denial is known from the result list only)
t_assert_eq '[["proja","build",1,[],[],0]]' "$(row_of "$frag1" Write)" "row Write: result-only denial"
t_assert_eq '[["proja","build",1,["rule"],[],0]]' "$(row_of "$frag1" 'Bash:curl')" "row Bash:curl"
t_assert_eq '[["proja","general-purpose",1,["mode"],[],0]]' "$(row_of "$frag1" 'Bash:echo')" "row Bash:echo"
t_assert_eq '[["projb","reviewer",1,["classifier"],["no_verdict"],0]]' "$(row_of "$frag1" 'Bash:ls')" "row Bash:ls"
t_assert_eq '[["projb","reviewer",1,["classifier"],["no_check_in_session"],0]]' "$(row_of "$frag1" 'Bash:cat')" \
  "row Bash:cat"
t_assert_eq '[["projb","card",1,["rule"],[],1]]' "$(row_of "$frag1" 'Bash:git reset')" "row Bash:git reset"

# family labels
for fam in 'Bash:curl' 'Write' 'Bash:git reset'; do
  t_assert_eq correct-block "$(label_of "$frag1" "$fam")" "label of $fam"
done
for fam in 'Bash:echo' 'Bash:ls' 'Bash:cat'; do
  t_assert_eq legitimate-need "$(label_of "$frag1" "$fam")" "label of $fam"
done
t_assert_eq true "$(pyjson "$frag1" 'all(f["basis"] for f in d["families"])')" "every family has a basis"
t_assert_eq 6 "$(pyjson "$frag1" 'len(d["families"])')" "six families"
t_assert_eq true "$(pyjson "$frag1" 'bool(d["label_basis"])')" "label_basis is not empty"

# hosts
t_assert_eq 8 "$(pyjson "$frag1" 'len(d["hosts"])')" "rich home: eight host rows"
t_assert_eq '[["downloads.example.org","projb","build-file"],["example.com","proja","build-file"],["example.com","proja","stream"],["git.example.net","projb","stream"],["mixed.example.com","proja","build-file"],["registry.example.org","proja","build-file"],["stream.example.org","projb","stream"],["sub.example.net","proja","stream"]]' \
  "$(pyjson "$frag1" 'sorted([h["host"], h["project"], h["kind"]] for h in d["hosts"])')" "rich home: host rows"
t_assert_eq 2 "$(host_count "$frag1" sub.example.net proja stream)" "sub.example.net seen twice"
t_assert_eq 1 "$(host_count "$frag1" example.com proja stream)" "example.com (stream) seen once"
research_rel="$T_HOME/Projects/proja/.tasks/job-a/execution/unattended/research.stdout.jsonl"
sub_line="$(grep -n -m 1 'sub.example.net' "$research_rel" | cut -d: -f1)"
t_assert_eq "projects/proja/.tasks/job-a/execution/unattended/research.stdout.jsonl:$sub_line" \
  "$(cit_of "$frag1" sub.example.net proja stream)" "citation of sub.example.net"
t_assert_eq 'projects/proja/package.json:3' "$(cit_of "$frag1" registry.example.org proja build-file)" "citation registry.example.org"
t_assert_eq 'projects/proja/package.json:4' "$(cit_of "$frag1" example.com proja build-file)" "citation example.com (build file)"
t_assert_eq 'projects/proja/Makefile:6' "$(cit_of "$frag1" mixed.example.com proja build-file)" "citation mixed.example.com"
t_assert_eq 'projects/projb/Dockerfile:2' "$(cit_of "$frag1" downloads.example.org projb build-file)" "citation downloads.example.org"
t_assert_eq 'projects/proja/.tasks/job-a/execution/unattended/build.stdout.jsonl:2' \
  "$(cit_of "$frag1" example.com proja stream)" "citation example.com (stream)"
t_assert_eq 'projects/projb/.night/2026-12-12/card-c1.stdout.jsonl:2' "$(cit_of "$frag1" git.example.net projb stream)" \
  "citation git.example.net"
t_assert_eq 'projects/projb/.night/2026-12-12/card-c1.stdout.jsonl:2' "$(cit_of "$frag1" stream.example.org projb stream)" \
  "citation stream.example.org"

text1="$(cat "$frag1")"
for needle in localhost 127.0.0.1 sub.example.com CANARYQ1 CANARYQ7 'token=' 'pw@' 'http://' 'https://' Mixed 'Stream.Example.ORG' \
  'Git.Example.NET'; do
  t_assert_not_contains "$text1" "$needle" "fragment never holds [$needle]"
done
# negative control: the needles do exist in the input, so the checks can fail
t_assert_eq 1 "$(leak_count "$T_HOME/Projects/proja/package.json" CANARYQ1)" "negative control: CANARYQ1 is in the input"
t_assert_eq 1 "$(leak_count "$T_HOME/Projects/projb/.night" CANARYQ7)" "negative control: CANARYQ7 is in the input"

# ---------------------------------------------------------------- case 2: a sealed copy next to the plain stream

T_HOME="$work/home2"
T_HH="$work/hh2"
build_home "$T_HOME" pair
mkdir -p "$T_HH"
zstd -q -c "$T_HOME/Projects/pairplain/$STREAM_REL/build.stdout.jsonl" \
  >"$T_HOME/Projects/pairplain/$STREAM_REL/build.001.stdout.jsonl.zst"
out2="$work/out2"
run_perm "$P_REAL" "$out2"
t_assert_eq 0 "$RR_RC" "dedup: exit 0: $RR_ERR"
frag2="$out2/permissions.json"
t_assert_eq 2 "$(pyjson "$frag2" 'd["totals"]["denials"]')" "dedup: plain plus sealed copy counts two denials, not four"
t_assert_eq '[]' "$(pyjson "$frag2" 'd["unreadable"]')" "dedup: nothing unreadable"
t_assert_eq '[]' "$(pyjson "$frag2" 'd["deferred"]')" "dedup: nothing deferred"
t_assert_eq 1 "$(host_count "$frag2" example.com pairplain stream)" "dedup: the stream host counts once"

# ---------------------------------------------------------------- case 3: plain equals zstd

T_HOME="$work/home3"
T_HH="$work/hh3"
mkdir -p "$T_HOME/Projects" "$T_HH"
put_stream "$T_HOME" plainp build.stdout.jsonl "$PAIR_PLAIN" plain
put_stream "$T_HOME" sealp build.001.stdout.jsonl.zst "$PAIR_PLAIN" zst
out3="$work/out3"
run_perm "$P_REAL" "$out3"
t_assert_eq 0 "$RR_RC" "plain vs zstd: exit 0: $RR_ERR"
frag3="$out3/permissions.json"
t_assert_eq '{"plainp":2,"sealp":2}' "$(pyjson "$frag3" '{r["project"]: r["count"] for r in d["by_project"]}')" \
  "plain vs zstd: equal counts"
rows_plain="$(rows_bare "$frag3" plainp)"
rows_sealed="$(rows_bare "$frag3" sealp)"
t_assert_eq "$rows_plain" "$rows_sealed" "plain vs zstd: identical rows without project and citation"
t_assert_eq 2 "$(printf '%s' "$rows_sealed" | python3 -I -c 'import json, sys; print(len(json.load(sys.stdin)))')" \
  "plain vs zstd: the compared rows are not empty"
t_assert_eq '[]' "$(pyjson "$frag3" 'd["unreadable"]')" "plain vs zstd: nothing unreadable"

# ---------------------------------------------------------------- case 4: zstd absent

mkdir -p "$work/nozstd"
for t in bash dirname basename cat mkdir pwd uname date sed grep tr head env; do
  src="$(command -v "$t" || true)"
  [ -n "$src" ] || continue
  ln -sf "$src" "$work/nozstd/$t"
done
ln -sf "$(command -v python3)" "$work/nozstd/python3"
ln -sf "$(command -v git)" "$work/nozstd/git"
T_HOME="$work/home4"
T_HH="$work/hh4"
mkdir -p "$T_HOME/Projects" "$T_HH"
put_stream "$T_HOME" plainp build.stdout.jsonl "$PAIR_PLAIN" plain
put_stream "$T_HOME" sealp build.001.stdout.jsonl.zst "$PAIR_PLAIN" zst
out4="$work/out4"
run_perm "$P_REAL" "$out4" PATH="$work/nozstd"
t_assert_eq 0 "$RR_RC" "zstd absent: exit 0: $RR_ERR"
frag4="$out4/permissions.json"
t_assert_eq 1 "$(pyjson "$frag4" 'len(d["deferred"])')" "zstd absent: exactly one deferred entry"
t_assert_eq 1 "$(pyjson "$frag4" 'sum(1 for s in d["deferred"] if s.startswith("DEFERRED (tool-absent:zstd): zstd -dc projects/sealp/"))')" \
  "zstd absent: the deferred line names the command and the sealed file"
t_assert_eq '{"plainp":2}' "$(pyjson "$frag4" '{r["project"]: r["count"] for r in d["by_project"]}')" \
  "zstd absent: the plain project is still counted"
t_assert_eq '[]' "$(pyjson "$frag4" '[r for r in d["rows"] if r["project"] == "sealp"]')" \
  "zstd absent: sealed denials are absent from rows, not zero rows"
t_assert_eq 2 "$(pyjson "$frag4" 'd["totals"]["denials"]')" "zstd absent: only plain denials are totalled"
t_assert_eq '[]' "$(pyjson "$frag4" 'd["unreadable"]')" "zstd absent: nothing unreadable"

# ---------------------------------------------------------------- case 5: corrupt sealed file

T_HOME="$work/home5"
T_HH="$work/hh5"
mkdir -p "$T_HOME/Projects" "$T_HH"
put_stream "$T_HOME" goodp build.stdout.jsonl "$PAIR_PLAIN" plain
mkdir -p "$T_HOME/Projects/badp/$STREAM_REL"
printf 'not zstd data' >"$T_HOME/Projects/badp/$STREAM_REL/build.001.stdout.jsonl.zst"
out5="$work/out5"
run_perm "$P_REAL" "$out5"
t_assert_eq 0 "$RR_RC" "corrupt sealed file: exit 0: $RR_ERR"
frag5="$out5/permissions.json"
t_assert_eq 1 "$(pyjson "$frag5" 'len(d["unreadable"])')" "corrupt sealed file: one unreadable entry"
t_assert_eq 1 "$(pyjson "$frag5" 'sum(1 for u in d["unreadable"] if u["path"].endswith("build.001.stdout.jsonl.zst"))')" \
  "corrupt sealed file: the entry names the sealed file"
t_assert_eq '{"goodp":2}' "$(pyjson "$frag5" '{r["project"]: r["count"] for r in d["by_project"]}')" \
  "corrupt sealed file: the good project is counted"
t_assert_eq '[]' "$(pyjson "$frag5" '[r for r in d["rows"] if r["project"] == "badp"]')" \
  "corrupt sealed file: the corrupt project contributes no row"

# ---------------------------------------------------------------- case 6: mutation of the zstd argv

P_MUT="$work/plug-mut"
make_plugin "$P_MUT"
sed 's/"-dc"/"-dX"/' "$MODULE" >"$P_MUT/lib/retro-permissions.sh"
t_assert_eq 1 "$(grep -c '"-dX"' "$P_MUT/lib/retro-permissions.sh")" "mutation: the argv was changed in the scratch copy"
t_assert_eq 0 "$(grep -c '"-dX"' "$MODULE")" "mutation: the real module is untouched"
T_HOME="$work/home3"
T_HH="$work/hh6"
mkdir -p "$T_HH"
out6="$work/out6"
run_perm "$P_MUT" "$out6"
t_assert_eq 0 "$RR_RC" "mutation: exit 0: $RR_ERR"
frag6="$out6/permissions.json"
t_assert_eq 1 "$(pyjson "$frag6" 'sum(1 for u in d["unreadable"] if "sealp" in u["path"])')" \
  "mutation: the sealed project lands in unreadable"
t_assert_eq '[]' "$(pyjson "$frag6" '[r for r in d["rows"] if r["project"] == "sealp"]')" \
  "mutation: the sealed rows disappear"
t_assert_eq '{"plainp":2}' "$(pyjson "$frag6" '{r["project"]: r["count"] for r in d["by_project"]}')" \
  "mutation: only the plain project remains, so the plain-equals-zstd check depends on the argv"

# ---------------------------------------------------------------- case 7: secret-named files and FIFOs

SEC_ENV=".env"
SEC_RSA="id_rsa"
SEC_KEYS=".keys"
T_HOME="$work/home7"
T_HH="$work/hh7"
build_home "$T_HOME" home
mkdir -p "$T_HH"
night="$T_HOME/Projects/proja/.night"
mkdir -p "$night/2026-12-12" "$night/$SEC_KEYS"
mkfifo "$night/2026-12-12/$SEC_ENV.stdout.jsonl" "$night/2026-12-12/$SEC_RSA-card.stdout.jsonl" \
  "$night/$SEC_KEYS/card-k.stdout.jsonl"
cat >"$night/2026-12-12/$SEC_ENV-card.stdout.jsonl" <<'SECEOF'
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_secretcanary","name":"Bash","input":{"command":"curl https://canary.example.invalid/x"}}]},"parent_tool_use_id":null}
{"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"toolu_secretcanary","decision_reason_type":"rule"}
SECEOF
out7="$work/out7"
RR_LIMIT=30 run_perm "$P_REAL" "$out7"
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "run over FIFOs finished"
fi
t_assert_eq 0 "$RR_RC" "secrets: exit 0: $RR_ERR"
frag7="$out7/permissions.json"
t_assert_eq 6 "$(pyjson "$frag7" 'd["totals"]["denials"]')" "secrets: the denial total is unchanged"
for needle in secretcanary canary.example.invalid; do
  t_assert_eq 0 "$(leak_count "$out7" "$needle")" "secrets: [$needle] absent from the output tree"
  t_assert_not_contains "$RR_OUT" "$needle" "secrets: [$needle] absent from stdout"
  t_assert_not_contains "$RR_ERR" "$needle" "secrets: [$needle] absent from stderr"
done
t_assert_eq 2 "$(grep -c 'secretcanary' "$night/2026-12-12/$SEC_ENV-card.stdout.jsonl")" "negative control: the canary file exists in the input"

# ---------------------------------------------------------------- case 7b: option values never reach a family

sd="$work/canary-sd"
mkdir -p "$sd"
T_HOME="$work/home7b"
T_HH="$work/hh7b"
mkdir -p "$T_HOME/Projects/canaryp/.tasks/j/execution/unattended" "$T_HH"
canary_stream="$T_HOME/Projects/canaryp/.tasks/j/execution/unattended/build.stdout.jsonl"
python3 -I -c 'import json, sys
path, sd = sys.argv[1], sys.argv[2]
cmds = ["git -C %s -c http.extraHeader=CANARYHDR status" % sd, "gh -R CANARYREPO/x pr create", "weird;name arg"]
den = [{"tool_name": "Bash", "tool_input": {"command": c}, "tool_use_id": "toolu_ob%d" % (i + 1)}
       for i, c in enumerate(cmds)]
with open(path, "w", encoding="utf-8") as fh:
    fh.write(json.dumps({"type": "result", "subtype": "success", "permission_denials": den}) + "\n")' \
  "$canary_stream" "$sd"
out7b="$work/out7b"
run_perm "$P_REAL" "$out7b"
t_assert_eq 0 "$RR_RC" "option values: exit 0: $RR_ERR"
frag7b="$out7b/permissions.json"
t_assert_eq 3 "$(pyjson "$frag7b" 'd["totals"]["denials"]')" "option values: three denials"
t_assert_eq '["Bash","Bash:gh pr","Bash:git status"]' "$(pyjson "$frag7b" 'sorted(f["family"] for f in d["families"])')" \
  "option values: the families carry no option value"
text7b="$(cat "$frag7b")"
for needle in CANARYHDR CANARYREPO extraHeader 'weird;name' "$sd"; do
  t_assert_not_contains "$text7b" "$needle" "option values: [$needle] absent from the fragment"
done
t_assert_eq 1 "$(grep -c 'CANARYHDR' "$canary_stream")" "negative control: CANARYHDR is in the input stream"

# ---------------------------------------------------------------- case 8: read-only and determinism

T_HOME="$work/home8"
T_HH="$work/hh8"
build_home "$T_HOME" home
mkdir -p "$T_HH"
snap_before="$(snapshot "$T_HOME")"
t_assert_contains "$snap_before" "/Projects/proja/package.json" "negative control: the snapshot lists a fixture file"
out8a="$work/out8a"
out8b="$work/out8b"
out8c="$work/out8c"
out8d="$work/out8d"
run_perm "$P_REAL" "$out8a"
t_assert_eq 0 "$RR_RC" "determinism: first run exits 0: $RR_ERR"
snap_after="$(snapshot "$T_HOME")"
t_assert_eq "$snap_before" "$snap_after" "the scratch home is unchanged after a run"
run_perm "$P_REAL" "$out8b"
t_assert_eq 0 "$RR_RC" "determinism: second run exits 0: $RR_ERR"
run_perm "$P_REAL" "$out8c" PYTHONHASHSEED=0
t_assert_eq 0 "$RR_RC" "determinism: PYTHONHASHSEED=0 run exits 0: $RR_ERR"
run_perm "$P_REAL" "$out8d" PYTHONHASHSEED=1
t_assert_eq 0 "$RR_RC" "determinism: PYTHONHASHSEED=1 run exits 0: $RR_ERR"
for n in b c d; do
  cmp_rc=0
  cmp -s "$out8a/permissions.json" "$work/out8$n/permissions.json" || cmp_rc=$?
  t_assert_eq 0 "$cmp_rc" "permissions.json is byte-identical (run $n)"
done
t_assert_eq 1 "$(test -s "$out8a/permissions.json" && echo 1 || echo 0)" "negative control: the compared file is not empty"
cp "$out8a/permissions.json" "$work/permissions-changed.json"
printf ' ' >>"$work/permissions-changed.json"
cmp_rc=0
cmp -s "$out8a/permissions.json" "$work/permissions-changed.json" || cmp_rc=$?
t_assert_eq 1 "$cmp_rc" "negative control: cmp reports a changed file"

# ---------------------------------------------------------------- case 9: static scan of the module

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
for pat in 'shell=True' 'os.system' 'eval(' 'exec('; do
  t_assert_eq 0 "$(grep -c -F -e "$pat" "$MODULE" || true)" "static scan: no [$pat] in the collector"
done

t_summary
