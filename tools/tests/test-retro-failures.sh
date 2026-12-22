#!/usr/bin/env bash
# Tests for the failures collector of plugins/harness/bin/harness-retro (plugins/harness/lib/retro-failures.sh).
# The real entry runs from a scratch copy of the plugin tree that holds the real module, so the embedded Python
# block is executed by every run. Fixtures live under fixtures/retro/failures; directories whose runtime name
# starts with a dot are stored as dot-* (the repository ignores .tasks/) and renamed after the copy. Secret-named
# files, FIFOs and symbolic links are created at runtime only. Expected counts and citations come from the
# hand-derived oracle files in the fixture root, never from the collector.
# Every run of the tool goes through h_timeout; a FIFO opened by mistake would otherwise hang the suite.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/retro/failures"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-failures.sh"
SELF="$here/test-retro-failures.sh"
ORACLE="$FX/expected.tsv"
ORACLE_X="$FX/expected-extra.tsv"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"

tool_missing=0
for tool in mkfifo python3 git shasum jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0

NOW_A=1797069600 # 2026-12-12T10:00:00Z

CLASS_IDS="preflight-exit-10 preflight-exit-12 preflight-exit-other unregistered-agent critic-cap-reached
identical-revision-loop plan-defect replan-threshold park-reason network-host-block usage-limit-wait stuck-kill
result-linger-kill stage-timeout retry-exhaustion smoke-red-merge permission-denial deferred-gate
owner-defect-after-done device-tool-contention scope-violation tests-touched-to-pass usd-cap-stop auth-expired
card-failed session-preflight-refused turn-ended-work-running owner-gate-park already-merged
result-linger-unfinished"

# ---------------------------------------------------------------- helpers

# build_home <dir>: copies the fixture home and renames dot-* directories.
build_home() {
  local d="$1" p b
  mkdir -p "$d"
  cp -R "$FX/home/." "$d/"
  find "$d" -depth -name 'dot-*' | while IFS= read -r p; do
    b="${p##*/}"
    mv "$p" "${p%/*}/.${b#dot-}"
  done
}

# seed_hh <dir>: a scratch HARNESS_HOME with the fixture state.
seed_hh() {
  mkdir -p "$1"
  cp -R "$FX/harness-home/." "$1/"
}

# make_plugin <dir>: scratch plugin tree with the real entry and the real modules the entry needs.
make_plugin() {
  local d="$1" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$PLUG_SRC/bin/harness-retro" "$d/bin/harness-retro"
  for f in portable.sh capabilities.sh retro-common.sh retro-failures.sh; do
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
  h_timeout "${RR_LIMIT:-60}" env -u GIT_OPTIONAL_LOCKS \
    HOME="$T_HOME" HARNESS_HOME="$T_HH" HARNESS_FAKE_NOW="$NOW_A" \
    HARNESS_RETRO_XCODE_ROOT="$T_HOME/Xcode/DerivedData" \
    ${envs[@]+"${envs[@]}"} \
    "$BASH_BIN" "$plug/bin/harness-retro" "$@" >"$work/rr.out" 2>"$work/rr.err" </dev/null || RR_RC=$?
  RR_OUT="$(cat "$work/rr.out")"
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

state_of() {
  if [ -e "$1" ] || [ -L "$1" ]; then echo present; else echo absent; fi
}

# jq_val <json> <filter> [jq args...]: prints the raw value of the filter.
jq_val() {
  local j="$1" f="$2"
  shift 2
  jq -r "$@" "$f" "$j"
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

# oracle_field <class> <column>: first oracle value of a class (column 2 is the count).
oracle_field() {
  awk -F'\t' -v c="$1" -v n="$2" '$1 == c { print $n; exit }' "$ORACLE"
}

# extra_value <dotted path>: the value of one expected-extra row.
extra_value() {
  awk -F'\t' -v p="$1" '$1 == p { print $2; exit }' "$ORACLE_X"
}

ran_cite=0
ran_oracle=0
ran_extra=0

# cite_check <failures.json> <projects root>: exit 0 when every citation is projects/<rel>:<n> and resolves to a
# line of a regular file below the root; otherwise exit 1 with a one-line reason on stderr.
cite_check() {
  ran_cite=1
  python3 -I - "$1" "$2" <<'PYEOF'
import json
import os
import stat
import sys

doc_path = sys.argv[1]
root = sys.argv[2]


def fail(msg):
    sys.stderr.write(msg + "\n")
    sys.exit(1)


try:
    with open(doc_path, encoding="utf-8") as fh:
        doc = json.load(fh)
except (OSError, ValueError) as exc:
    fail("unreadable output: %s" % exc)
classes = doc.get("classes") if isinstance(doc, dict) else None
if not isinstance(classes, dict):
    fail("no classes object")
for cid in sorted(classes):
    cites = classes[cid].get("citations")
    if not isinstance(cites, list):
        fail("%s: citations is not a list" % cid)
    for cite in cites:
        if not isinstance(cite, str):
            fail("%s: citation is not a string" % cid)
        if cite.startswith("/"):
            fail("%s: absolute path: %s" % (cid, cite))
        if ".." in cite:
            fail("%s: parent segment: %s" % (cid, cite))
        head, sep, num = cite.rpartition(":")
        if not sep or not num.isdigit():
            fail("%s: no line number: %s" % (cid, cite))
        if not head.startswith("projects/") or len(head) == len("projects/"):
            fail("%s: not below the projects label: %s" % (cid, cite))
        line = int(num)
        path = os.path.join(root, head[len("projects/"):])
        try:
            st = os.lstat(path)
        except OSError:
            fail("%s: missing file: %s" % (cid, cite))
        if not stat.S_ISREG(st.st_mode):
            fail("%s: not a regular file: %s" % (cid, cite))
        if line < 1:
            fail("%s: line below 1: %s" % (cid, cite))
        with open(path, "rb") as fh:
            data = fh.read()
        parts = data.decode("utf-8", "replace").split("\n")
        if parts and parts[-1] == "":
            parts.pop()
        if line > len(parts):
            fail("%s: line past the end (%d lines): %s" % (cid, len(parts), cite))
PYEOF
}

# oracle_check <failures.json>: writes one line per mismatch against expected.tsv to $work/oracle.out.
# The flag is set here, in the parent shell, because a command substitution would lose it.
oracle_check() {
  ran_oracle=1
  python3 -I - "$ORACLE" "$1" >"$work/oracle.out" <<'PYEOF'
import json
import sys

want = {}
with open(sys.argv[1], encoding="utf-8") as fh:
    for raw in fh.read().split("\n"):
        if not raw or raw.startswith("#"):
            continue
        cols = raw.split("\t")
        if len(cols) != 3:
            print("bad oracle row: %r" % raw)
            continue
        ent = want.setdefault(cols[0], [int(cols[1]), []])
        if ent[0] != int(cols[1]):
            print("oracle count differs between rows of %s" % cols[0])
        ent[1].append(cols[2])
with open(sys.argv[2], encoding="utf-8") as fh:
    doc = json.load(fh)
classes = doc.get("classes", {})
for cid in sorted(set(want) | set(classes)):
    exp = want.get(cid, [0, []])
    got = classes.get(cid)
    if got is None:
        print("class %s missing from the output" % cid)
        continue
    if got.get("count") != exp[0]:
        print("count of %s: expected %r got %r" % (cid, exp[0], got.get("count")))
    if got.get("citations") != exp[1]:
        print("citations of %s: expected %r got %r" % (cid, exp[1], got.get("citations")))
PYEOF
}

# extra_check <failures.json>: writes one line per mismatch against expected-extra.tsv to $work/extra.out.
extra_check() {
  ran_extra=1
  python3 -I - "$ORACLE_X" "$1" >"$work/extra.out" <<'PYEOF'
import json
import sys
from decimal import Decimal, InvalidOperation

with open(sys.argv[2], encoding="utf-8") as fh:
    doc = json.load(fh)
with open(sys.argv[1], encoding="utf-8") as fh:
    rows = fh.read().split("\n")
for raw in rows:
    if not raw or raw.startswith("#"):
        continue
    path, sep, val = raw.partition("\t")
    if not sep:
        print("bad oracle row: %r" % raw)
        continue
    node = doc
    found = True
    for key in path.split("."):
        if isinstance(node, dict) and key in node:
            node = node[key]
        else:
            found = False
            break
    if not found:
        print("missing path: %r" % path)
        continue
    if path == "projects":
        same = isinstance(node, list) and ",".join(node) == val
    elif path.endswith(".cost.usd"):
        try:
            same = isinstance(node, str) and Decimal(node) == Decimal(val)
        except InvalidOperation:
            same = False
    else:
        same = isinstance(node, int) and not isinstance(node, bool) and str(node) == val
    if not same:
        print("value of %r: expected %r got %r" % (path, val, node))
PYEOF
}

# ---------------------------------------------------------------- scratch plugin tree and the clean run

P_REAL="$work/plug"
make_plugin "$P_REAL"
T_HOME="$work/home1"
T_HH="$work/hh1"
build_home "$T_HOME"
seed_hh "$T_HH"
PROJ="$T_HOME/Projects"
OUT1="$work/out1"
J1="$OUT1/failures.json"

snap_before="$(snapshot "$T_HOME" "$T_HH")"
run_retro "$P_REAL" -- collect failures --out "$OUT1"
t_assert_eq 0 "$RR_RC" "collect failures over the fixture home exits 0: $RR_ERR"
t_assert_eq present "$(state_of "$J1")" "collect writes failures.json"
snap_after="$(snapshot "$T_HOME" "$T_HH")"
t_assert_eq "$snap_before" "$snap_after" "scanned roots are byte-identical after a run"
t_assert_contains "$snap_before" "/Projects/job-alpha/.tasks/job-a/state.json" "snapshot lists fixture files (negative control: the comparison can see them)"
printf 'x\n' >"$PROJ/job-alpha/planted-after.txt"
snap_planted="$(snapshot "$T_HOME" "$T_HH")"
if [ "$snap_planted" != "$snap_after" ]; then
  t_assert_eq ok ok "negative control: the snapshot sees a planted file"
else
  t_assert_eq changed same "negative control: the snapshot sees a planted file"
fi
rm -f "$PROJ/job-alpha/planted-after.txt"
t_assert_eq 0 "$(jq_val "$J1" '.sources.refused')" "clean fixture run refuses no source"

# ---------------------------------------------------------------- citation comparator and its negative controls

t_assert_exit 0 cite_check "$J1" "$PROJ"

jq '.classes["preflight-exit-10"].citations += ["projects/job-alpha/no/such/file.md:1"]' "$J1" >"$work/bad-missing.json"
t_assert_exit 1 cite_check "$work/bad-missing.json" "$PROJ"

DRV="$PROJ/job-alpha/.night/2026-12-12/driver.log"
DRV_LINES="$(awk 'END { print NR }' "$DRV")"
LAST_OK="projects/job-alpha/.night/2026-12-12/driver.log:$DRV_LINES"
PAST_END="projects/job-alpha/.night/2026-12-12/driver.log:$((DRV_LINES + 1))"
jq --arg c "$LAST_OK" '.classes["preflight-exit-10"].citations += [$c]' "$J1" >"$work/ok-last.json"
t_assert_exit 0 cite_check "$work/ok-last.json" "$PROJ"
jq --arg c "$PAST_END" '.classes["preflight-exit-10"].citations += [$c]' "$J1" >"$work/bad-past.json"
t_assert_exit 1 cite_check "$work/bad-past.json" "$PROJ"
jq '.classes["preflight-exit-10"].citations += ["projects/job-alpha/.night/2026-12-12/driver.log:0"]' "$J1" >"$work/bad-zero.json"
t_assert_exit 1 cite_check "$work/bad-zero.json" "$PROJ"
jq '.classes["preflight-exit-10"].citations += ["projects/job-alpha/../job-alpha/.night/2026-12-12/driver.log:1"]' "$J1" >"$work/bad-parent.json"
t_assert_exit 1 cite_check "$work/bad-parent.json" "$PROJ"
jq --arg c "$DRV:1" '.classes["preflight-exit-10"].citations += [$c]' "$J1" >"$work/bad-abs.json"
t_assert_exit 1 cite_check "$work/bad-abs.json" "$PROJ"
jq '.classes["preflight-exit-10"].citations += ["projects/job-alpha/.night/2026-12-12:1"]' "$J1" >"$work/bad-dir.json"
t_assert_exit 1 cite_check "$work/bad-dir.json" "$PROJ"
t_assert_exit 1 cite_check "$work/no-such-output.json" "$PROJ"

# ---------------------------------------------------------------- per-class oracle

oracle_check "$J1"
t_assert_eq "" "$(cat "$work/oracle.out")" "every class matches the hand-derived counts and citations"
t_assert_eq 1 "$(jq_val "$J1" '.classes["session-preflight-refused"].count')" "newclass: a refused session preflight is counted once"
t_assert_eq 2 "$(jq_val "$J1" '.classes["turn-ended-work-running"].count')" "newclass: a resume and the exhausted failure are two counts"
t_assert_eq 1 "$(jq_val "$J1" '.classes["owner-gate-park"].count')" "newclass: an owner gate park is counted once"
t_assert_eq 1 "$(jq_val "$J1" '.classes["already-merged"].count')" "newclass: an already merged card is counted once"
t_assert_eq 1 "$(jq_val "$J1" '.classes["result-linger-unfinished"].count')" "newclass: an unfinished lingering card is counted once"

jq '.classes["stuck-kill"].count = 99' "$J1" >"$work/mut-count.json"
oracle_check "$work/mut-count.json"
t_assert_contains "$(cat "$work/oracle.out")" "count of stuck-kill" "negative control: the oracle comparison reports a changed count"
jq '.classes["stuck-kill"].citations |= reverse' "$J1" >"$work/mut-order.json"
oracle_check "$work/mut-order.json"
t_assert_contains "$(cat "$work/oracle.out")" "citations of stuck-kill" "negative control: the oracle comparison reports a changed citation order"
jq 'del(.classes["auth-expired"])' "$J1" >"$work/mut-class.json"
oracle_check "$work/mut-class.json"
t_assert_contains "$(cat "$work/oracle.out")" "class auth-expired missing" "negative control: the oracle comparison reports a missing class"

# three exact citation strings, written here so the oracle file is not the only source
J1_TEXT="$(cat "$J1")"
has_cite() { # <class> <citation>
  K="$1" C="$2" jq_val "$J1" '.classes[env.K].citations | index(env.C) != null'
}
t_assert_contains "$J1_TEXT" '"projects/job-alpha/.night/2026-12-12/driver.log:22"' "exact citation: linger kill in the night log"
t_assert_eq true "$(has_cite result-linger-kill 'projects/job-alpha/.night/2026-12-12/driver.log:22')" "linger kill cites its night log line"
t_assert_contains "$J1_TEXT" '"projects/job-alpha/.tasks/job-a/state.json:8"' "exact citation: deferred gate in the state file"
t_assert_eq true "$(has_cite deferred-gate 'projects/job-alpha/.tasks/job-a/state.json:8')" "deferred gate cites the state file line"
t_assert_contains "$J1_TEXT" '"projects/job-beta/.night/2026-12-12/driver.log:1"' "exact citation: preflight refusal in the second project"
t_assert_eq true "$(has_cite preflight-exit-10 'projects/job-beta/.night/2026-12-12/driver.log:1')" "preflight exit 10 cites the second project"

want_ids="$(printf '%s\n' "$CLASS_IDS" | tr ' ' '\n' | grep -v '^$' | LC_ALL=C sort)"
t_assert_eq "$want_ids" "$(jq_val "$J1" '.classes | keys[]')" "the class key set is the 30 ids"
t_assert_eq 30 "$(jq_val "$J1" '.classes | length')" "thirty classes are present"
t_assert_eq 0 "$(jq_val "$J1" '[.classes | to_entries[] | select((.value | keys) != ["by","citations","cost","count","outcome","root_cause"])] | length')" "every class has the six keys"
t_assert_eq 0 "$(jq_val "$J1" '[.classes | to_entries[] | select((.value.cost | keys) != ["events","owner_events","rounds","seconds","usd"])] | length')" "every class has the five cost keys"
t_assert_eq 0 "$(jq_val "$J1" '[.classes[] | select(.outcome.kind | IN("requirement","lesson","no-action") | not)] | length')" "every outcome kind is requirement, lesson or no-action"
t_assert_eq 0 "$(jq_val "$J1" '[.classes[] | select((.root_cause | type) != "string" or (.root_cause | length) == 0 or (.outcome.reason | length) == 0)] | length')" "every class has static root cause and outcome text"
t_assert_eq 0 "$(jq_val "$J1" '[.classes[] | select(.count == 0 and (.citations | length) > 0)] | length')" "a class with count 0 has no citation"
t_assert_eq 0 "$(jq_val "$J1" '[.classes[] | select(.count > 0 and ((.citations | length) < 1 or (.citations | length) > 5))] | length')" "a class with a count has one to five citations"
t_assert_eq 0 "$(jq_val "$J1" '[.classes[].by[] | select(. <= 0)] | length')" "no by bucket holds a zero count"

linger_count="$(oracle_field result-linger-kill 2)"
t_assert_eq "$linger_count" "$(jq_val "$J1" '.classes["result-linger-kill"].count')" "linger kill count equals the oracle count"
t_assert_eq 5 "$(jq_val "$J1" '.classes["result-linger-kill"].citations | length')" "linger kill is capped at five citations"
t_assert_eq "$(extra_value classes.result-linger-kill.by.ok)" "$(jq_val "$J1" '.classes["result-linger-kill"].by.ok')" "linger kill by.ok equals the oracle row"
t_assert_eq "$(extra_value classes.result-linger-kill.by.failed)" "$(jq_val "$J1" '.classes["result-linger-kill"].by.failed')" "linger kill by.failed equals the oracle row"

cf_keys=0
while IFS= read -r cf_key; do
  cf_keys=$((cf_keys + 1))
  t_assert_eq true "$(K="$cf_key" jq_val "$J1" '.classes["card-failed"].by | has(env.K)')" "card-failed by key [$cf_key]"
done <<EOF
$(awk -F'\t' 'index($1, "classes.card-failed.by.") == 1 { print substr($1, 24) }' "$ORACLE_X")
EOF
t_assert_eq 3 "$cf_keys" "the oracle holds three card-failed by keys"
t_assert_eq 3 "$(jq_val "$J1" '.classes["card-failed"].by | length')" "card-failed holds exactly three by keys"

# ---------------------------------------------------------------- extra values and decoys

extra_check "$J1"
t_assert_eq "" "$(cat "$work/extra.out")" "every extra value matches the oracle"
jq '.classes["usage-limit-wait"].cost.seconds = 1801' "$J1" >"$work/mut-extra.json"
extra_check "$work/mut-extra.json"
t_assert_contains "$(cat "$work/extra.out")" "usage-limit-wait.cost.seconds" "negative control: the extra comparison reports a changed value"
jq '.classes["usd-cap-stop"].cost.usd = "9.5"' "$J1" >"$work/mut-usd.json"
extra_check "$work/mut-usd.json"
t_assert_contains "$(cat "$work/extra.out")" "usd-cap-stop.cost.usd" "negative control: the extra comparison reports a changed decimal"
jq '.projects = ["job-alpha"]' "$J1" >"$work/mut-projects.json"
extra_check "$work/mut-projects.json"
t_assert_contains "$(cat "$work/extra.out")" "value of 'projects'" "negative control: the extra comparison reports a changed project list"
t_assert_eq 1800 "$(jq_val "$J1" '.classes["usage-limit-wait"].cost.seconds')" "usage limit wait is 1800 seconds"
t_assert_eq 1 "$(jq_val "$J1" '.rejected')" "one rejected spent row"

all_cites="$(jq_val "$J1" '[.classes[].citations[]] | .[]')"
for decoy in '/scratch/' '/mutation.' 'report.md'; do
  t_assert_not_contains "$all_cites" "$decoy" "no citation points into [$decoy]"
done
t_assert_contains "$(find "$PROJ" -name 'report.md' -print)" "report.md" "the report.md decoy exists in the fixture"
t_assert_contains "$(find "$PROJ" -type d -name 'mutation.x' -print)" "mutation.x" "the mutation decoy exists in the fixture"

# ---------------------------------------------------------------- determinism and shape

OUT2="$work/out2"
run_retro "$P_REAL" -- collect failures --out "$OUT2"
t_assert_eq 0 "$RR_RC" "second collect exits 0: $RR_ERR"
cmp_rc=0
cmp -s "$J1" "$OUT2/failures.json" || cmp_rc=$?
t_assert_eq 0 "$cmp_rc" "two runs write byte-identical failures.json"
t_assert_eq True "$(python3 -I -c 'import sys
data = open(sys.argv[1], "rb").read()
print(data.endswith(b"\n") and not data.endswith(b"\n\n"))' "$J1")" "failures.json ends with exactly one newline"
t_assert_exit 0 python3 -I -c 'import json, sys; json.load(open(sys.argv[1]))' "$J1"
t_assert_eq "" "$(find "$OUT1" -name '*.tmp' -print)" "no temporary file is left in the output directory"

T_HOME="$work/home-empty"
T_HH="$work/hh-empty"
mkdir -p "$T_HOME/Projects" "$T_HH"
run_retro "$P_REAL" -- collect failures --out "$work/out-empty"
t_assert_eq 0 "$RR_RC" "an empty projects root exits 0: $RR_ERR"
JE="$work/out-empty/failures.json"
t_assert_eq 30 "$(jq_val "$JE" '.classes | length')" "an empty projects root still lists 30 classes"
t_assert_eq 0 "$(jq_val "$JE" '[.classes[] | select(.count != 0 or (.citations | length) != 0)] | length')" "an empty projects root has every count 0 and no citation"
t_assert_exit 0 cite_check "$JE" "$T_HOME/Projects"

nohome_rc=0
h_timeout 30 env -u HOME HARNESS_HOME="$work/hh-nohome" "$BASH_BIN" "$P_REAL/bin/harness-retro" collect failures --out "$work/out-nohome" >/dev/null 2>&1 </dev/null || nohome_rc=$?
t_assert_eq 2 "$nohome_rc" "the entry exits 2 when HOME is unset"
t_assert_eq absent "$(state_of "$work/out-nohome/failures.json")" "no output without HOME"

# ---------------------------------------------------------------- no network, no model call

T_HOME="$work/home-net"
T_HH="$work/hh-net"
build_home "$T_HOME"
seed_hh "$T_HH"
mkdir -p "$work/bin"
for name in claude curl wget nc; do
  printf '#!/bin/sh\necho %s >>%s\nexit 1\n' "$name" "$work/stub.log" >"$work/bin/$name"
  chmod +x "$work/bin/$name"
done
port="$(python3 -I -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()')"
run_retro "$P_REAL" PATH="$work/bin:$PATH" http_proxy="http://127.0.0.1:$port" https_proxy="http://127.0.0.1:$port" \
  HTTP_PROXY="http://127.0.0.1:$port" HTTPS_PROXY="http://127.0.0.1:$port" -- collect failures --out "$work/out-net"
t_assert_eq 0 "$RR_RC" "collect with stubbed network tools exits 0: $RR_ERR"
if [ -s "$work/stub.log" ]; then
  t_assert_eq "" "$(cat "$work/stub.log")" "a network or model tool was called"
else
  t_assert_eq ok ok "no network or model tool was called"
fi
cmp_rc=0
cmp -s "$J1" "$work/out-net/failures.json" || cmp_rc=$?
t_assert_eq 0 "$cmp_rc" "the output does not depend on the PATH stubs or proxy variables"

NET_RE='curl|wget|socket|urllib|http\.client|requests|ftplib|smtplib|telnetlib|xmlrpc|import ssl|(^|[^A-Za-z0-9_])ssl\.|(^|[^A-Za-z0-9_])nc([^A-Za-z0-9_]|$)'
CLAUDE_RE='(^|[;&|(`])[[:space:]]*claude([[:space:]]|$)'
scan_out="$(grep -nE "$NET_RE" "$MODULE" || true)"
t_assert_eq "" "$scan_out" "static scan: no network tool or module in the collector module"
scan_out="$(grep -nE "$CLAUDE_RE" "$MODULE" || true)"
t_assert_eq "" "$scan_out" "static scan: claude is never invoked by the collector module"
printf 'import urllib.request\n' >"$work/planted-net.txt"
scan_out="$(grep -nE "$NET_RE" "$work/planted-net.txt" || true)"
if [ -n "$scan_out" ]; then
  t_assert_eq ok ok "negative control: the scan reports a planted network import"
else
  t_assert_eq hit none "negative control: the scan reports a planted network import"
fi
printf 'x; claude -p hi\n' >"$work/planted-claude.txt"
scan_out="$(grep -nE "$CLAUDE_RE" "$work/planted-claude.txt" || true)"
if [ -n "$scan_out" ]; then
  t_assert_eq ok ok "negative control: the scan reports a planted claude call"
else
  t_assert_eq hit none "negative control: the scan reports a planted claude call"
fi

# marker sweeps: the task-id pattern and the stricter generic pattern over the module and this file
scan_out="$(grep -nE 'HRN-[0-9]+' "$MODULE" "$SELF" || true)"
t_assert_eq "" "$scan_out" "marker sweep: no task id in the module or this test"
scan_out="$(grep -nE '[A-Z]{2,}-[0-9]{3}' "$MODULE" "$SELF" || true)"
t_assert_eq "" "$scan_out" "marker sweep: no generic marker in the module or this test"
printf '%s%s-%s\n' HR N 123 >"$work/planted-id.txt"
scan_out="$(grep -nE 'HRN-[0-9]+' "$work/planted-id.txt" || true)"
if [ -n "$scan_out" ]; then
  t_assert_eq ok ok "negative control: the task id sweep reports a planted id"
else
  t_assert_eq hit none "negative control: the task id sweep reports a planted id"
fi
printf '%s-%s\n' QQ 123 >"$work/planted-marker.txt"
scan_out="$(grep -nE '[A-Z]{2,}-[0-9]{3}' "$work/planted-marker.txt" || true)"
if [ -n "$scan_out" ]; then
  t_assert_eq ok ok "negative control: the generic sweep reports a planted marker"
else
  t_assert_eq hit none "negative control: the generic sweep reports a planted marker"
fi

# ---------------------------------------------------------------- secrets, FIFOs and links (runtime only)

SEC_ENV=".env"
SEC_RSA="id_rsa"
SEC_KEYS=".keys"
T_HOME="$work/home-hostile"
T_HH="$work/hh-hostile"
build_home "$T_HOME"
seed_hh "$T_HH"
HP="$T_HOME/Projects/job-hostile"
mkdir -p "$HP/$SEC_KEYS" "$HP/.tasks/card-fifo/execution/unattended" "$HP/.tasks/card-link/execution/unattended"
printf '%s\n' SECRET_CANARY_REGULAR >"$HP/$SEC_ENV"
printf '%s\n' SECRET_CANARY_REGULAR >"$HP/$SEC_RSA"
mkfifo "$HP/$SEC_KEYS/x"
mkfifo "$HP/.tasks/card-fifo/execution/unattended/PARKED.md"
ln -s "$T_HOME/Projects/job-alpha/.tasks/job-a/execution/unattended/PARKED.md" "$HP/.tasks/card-link/execution/unattended/PARKED.md"
t_assert_eq true "$([ -p "$HP/.tasks/card-fifo/execution/unattended/PARKED.md" ] && echo true || echo false)" "the hostile layout holds a FIFO PARKED.md"
t_assert_eq true "$([ -L "$HP/.tasks/card-link/execution/unattended/PARKED.md" ] && echo true || echo false)" "the hostile layout holds a symbolic link PARKED.md"

OUTH="$work/out-hostile"
RR_LIMIT=30 run_retro "$P_REAL" -- collect failures --out "$OUTH"
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "run over FIFOs finished"
fi
t_assert_eq 0 "$RR_RC" "run over secret files, FIFOs and links exits 0: $RR_ERR"
JH="$OUTH/failures.json"
t_assert_eq present "$(state_of "$JH")" "the hostile run wrote failures.json"
refused="$(jq_val "$JH" '.sources.refused')"
t_assert_eq true "$([ "$refused" -ge 2 ] && echo true || echo false)" "FIFO and link sources are refused (counted $refused)"
t_assert_eq "$(jq -S -c '.classes' "$J1")" "$(jq -S -c '.classes' "$JH")" "the hostile entries change no class"
t_assert_eq 0 "$(jq_val "$JH" '[.classes[].citations[] | select(contains("/card-link/") or contains("/card-fifo/") or contains("job-hostile"))] | length')" "no citation goes through a link, a FIFO or the secret project"
t_assert_exit 0 cite_check "$JH" "$T_HOME/Projects"
t_assert_eq 0 "$(leak_count "$OUTH" CANARY-NOT-IN-OUTPUT)" "the fixture canary is absent from every output file"
t_assert_eq 0 "$(leak_count "$OUTH" SECRET_CANARY_REGULAR)" "secret file content is absent from every output file"
t_assert_not_contains "$RR_OUT$RR_ERR" SECRET_CANARY_REGULAR "secret file content is absent from the console"
for needle in "$SEC_ENV" "$SEC_RSA" "$SEC_KEYS"; do
  t_assert_eq 0 "$(leak_count "$OUTH" "$needle")" "no output file mentions [$needle]"
done

# ---------------------------------------------------------------- embedded Python blocks

t_assert_eq 1 "$(grep -c '^PYEOF' "$MODULE" || true)" "the module holds one embedded Python block (executed by every run above)"
t_assert_eq 3 "$(grep -c '^PYEOF' "$SELF" || true)" "this test holds three embedded Python blocks"
t_assert_eq "$(grep -c '^PYEOF' "$SELF" || true)" "$((ran_cite + ran_oracle + ran_extra))" "every embedded Python block of this test was executed"

# ---------------------------------------------------------------- Python 3.9 leg

if [ -x /usr/bin/python3 ]; then
  echo "python3.9 leg: $(/usr/bin/python3 -V 2>&1)"
  mkdir -p "$work/py39"
  ln -sf /usr/bin/python3 "$work/py39/python3"
  t_assert_eq "$(/usr/bin/python3 -V 2>&1)" "$(PATH="$work/py39:$PATH" python3 -V 2>&1)" "the shim directory resolves python3 to /usr/bin/python3"
  T_HOME="$work/home-py39"
  T_HH="$work/hh-py39"
  build_home "$T_HOME"
  seed_hh "$T_HH"
  run_retro "$P_REAL" PATH="$work/py39:$PATH" -- collect failures --out "$work/out-py39"
  t_assert_eq 0 "$RR_RC" "collect with the system interpreter exits 0: $RR_ERR"
  cmp_rc=0
  cmp -s "$J1" "$work/out-py39/failures.json" || cmp_rc=$?
  t_assert_eq 0 "$cmp_rc" "the system interpreter writes byte-identical failures.json"
else
  echo "DEFERRED (tool-absent:python3.9): command -v /usr/bin/python3"
fi

t_summary
