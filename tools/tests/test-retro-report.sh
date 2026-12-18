#!/usr/bin/env bash
# Tests for the report module of plugins/harness/bin/harness-retro (plugins/harness/lib/retro-report.sh).
# The real entry runs from a scratch copy of the plugin tree that holds the real entry, the seven real collector
# modules and the real report module, so every embedded Python block is executed by the runs below. Fixtures live
# under fixtures/retro/report; directories whose runtime name starts with a dot are stored as dot-* and renamed after
# the copy. Hostile names, FIFOs and git repositories are created at runtime only. Expected classes, counts,
# citations, the ranking and the noise total come from hand-derived oracle files, never from the module.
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

FX="$here/fixtures/retro/report"
RECS="$FX/recs"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-report.sh"
ENTRY="$PLUG_SRC/bin/harness-retro"
SELF="$here/test-retro-report.sh"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"

tool_missing=0
for tool in mkfifo python3 git shasum jq cmp; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT HARNESS_RETRO_PRICES PYTHONHASHSEED || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid

NOW_A=1797069600 # 2026-12-12T10:00:00Z
DATE=2026-12-12
MARK_B='<!-- retro:narrative:begin -->'
MARK_E='<!-- retro:narrative:end -->'
FRAG_NAMES="coverage usage failures quality git permissions efficiency"
HEADINGS="## Findings
## Coverage
## Ranked problems
## Cost breakdown
## Recommendations
## Narrative"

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

# copy_reversed <src> <dst>: copies a tree recursively and creates the entries of every directory level in the
# reverse of the sorted listing. The collectors sort their listings, so this proves insensitivity to creation order.
copy_reversed() {
  local src="$1" dst="$2" name
  mkdir -p "$dst"
  find "$src" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | awk '{a[NR]=$0} END {for (i = NR; i > 0; i--) print a[i]}' | while IFS= read -r name; do
    name="${name##*/}"
    if [ -d "$src/$name" ] && [ ! -L "$src/$name" ]; then
      copy_reversed "$src/$name" "$dst/$name"
    else
      cp -p "$src/$name" "$dst/$name"
    fi
  done
}

# build_home_rev <dir>: the fixture home created in reverse order, then the dot-* renames.
build_home_rev() {
  local d="$1" p b
  mkdir -p "$d"
  copy_reversed "$FX/home" "$d"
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

# write_prices <file>: a small list-price table in the format the usage and efficiency collectors read.
write_prices() {
  printf '%s\n' '{"schema":1,"retrieved":"2026-12-11","unit":"usd-per-million-tokens","models":{"claude-sonnet-4-5":{"input":"2","output":"10","cache_read":"0.5","cache_write":"4"},"claude-haiku-4-5":{"input":"1","output":"5","cache_read":"0.1","cache_write":"1.25"}}}' >"$1"
}

# make_plugin <dir>: scratch plugin tree with the real entry and every real module the entry loads.
make_plugin() {
  local d="$1" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$ENTRY" "$d/bin/harness-retro"
  for f in portable.sh capabilities.sh retro-common.sh retro-coverage.sh retro-usage.sh retro-failures.sh \
    retro-quality.sh retro-git.sh retro-permissions.sh retro-efficiency.sh retro-report.sh retro-manifest.sh; do
    cp "$PLUG_SRC/lib/$f" "$d/lib/$f"
  done
  chmod +x "$d/bin/harness-retro"
}

T_HOME=""
T_HH=""
PRICES=""
WORLD_BASE="$work"
RR_RC=0
RR_ERR=""

# new_world <tag> [rev]: a fresh home, harness home and price file under $WORLD_BASE/<tag>.
new_world() {
  local d="$WORLD_BASE/$1"
  mkdir -p "$d"
  T_HOME="$d/home"
  T_HH="$d/hh"
  PRICES="$d/prices.json"
  if [ "${2:-}" = rev ]; then build_home_rev "$T_HOME"; else build_home "$T_HOME"; fi
  seed_hh "$T_HH"
  write_prices "$PRICES"
}

# run_retro <plugin-dir> [VAR=value ...] -- [args ...]: runs the entry under h_timeout with explicit HOME,
# HARNESS_HOME, HARNESS_FAKE_NOW, HARNESS_RETRO_PRICES and the projects root of the scratch home. The entry
# assigns HARNESS_RETRO_ROOT_PROJECTS from $HOME/Projects itself, so the value given here equals what it exports.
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
    HARNESS_RETRO_XCODE_ROOT="$T_HOME/Xcode/DerivedData" HARNESS_RETRO_PRICES="$PRICES" \
    HARNESS_RETRO_ROOT_PROJECTS="$T_HOME/Projects" \
    ${envs[@]+"${envs[@]}"} \
    "$BASH_BIN" "$plug/bin/harness-retro" "$@" >"$work/rr.out" 2>"$work/rr.err" </dev/null || RR_RC=$?
  RR_ERR="$(cat "$work/rr.err")"
}

# outd: the dated output directory of the current world.
outd() { printf '%s\n' "$T_HH/retro/$DATE"; }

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

# jv <json-file> <filter> [jq args...]: the raw value of the filter.
jv() {
  local j="$1" f="$2"
  shift 2
  jq -r "$@" "$f" "$j"
}

# leak_count <dir-or-file> <needle>: number of files below the path that contain the fixed string.
leak_count() {
  local out
  out="$(grep -rlF -e "$2" "$1" || true)"
  if [ -z "$out" ]; then
    echo 0
  else
    printf '%s\n' "$out" | wc -l | tr -d ' '
  fi
}

# keep <tag>: copies the outputs of the current world for later comparison.
keep() {
  local k="$work/keep/$1" o
  o="$(outd)"
  mkdir -p "$k"
  cp "$o/retro-metrics.json" "$o/retro.md" "$k/"
  if [ -d "$o/fragments" ]; then cp -R "$o/fragments" "$k/fragments"; fi
}

# strip_narrative <md>: prints the file without the lines from the begin marker line through the end marker line,
# both inclusive. Exits non-zero with a message on stderr when a marker is missing, occurs more than once or the
# end marker precedes the begin marker, so a missing end marker never strips to the end of the file.
strip_narrative() {
  local f="$1" nb ne bl el
  nb="$(grep -cxF -- "$MARK_B" "$f" || true)"
  ne="$(grep -cxF -- "$MARK_E" "$f" || true)"
  if [ "$nb" != 1 ]; then
    echo "strip_narrative: begin marker occurs $nb times in $f" >&2
    return 1
  fi
  if [ "$ne" != 1 ]; then
    echo "strip_narrative: end marker occurs $ne times in $f" >&2
    return 1
  fi
  bl="$(grep -nxF -- "$MARK_B" "$f" | cut -d: -f1)"
  el="$(grep -nxF -- "$MARK_E" "$f" | cut -d: -f1)"
  if [ "$bl" -ge "$el" ]; then
    echo "strip_narrative: end marker does not follow the begin marker in $f" >&2
    return 1
  fi
  awk -v b="$bl" -v e="$el" 'NR < b || NR > e' "$f"
}

ran_diff=0
ran_cite=0

# metrics_diff <a> <b>: prints one line per differing JSON path and exits 1 when any exists.
metrics_diff() {
  ran_diff=1
  python3 -I - "$1" "$2" <<'PYEOF'
import json
import sys

diffs = []


def show(value):
    text = json.dumps(value, sort_keys=True, ensure_ascii=True)
    return text if len(text) <= 80 else text[:77] + "..."


def walk(a, b, path):
    if isinstance(a, dict) and isinstance(b, dict):
        for key in sorted(set(a) | set(b)):
            sub = path + "." + key
            if key not in a:
                diffs.append("differs at %s: <missing> <> %s" % (sub, show(b[key])))
            elif key not in b:
                diffs.append("differs at %s: %s <> <missing>" % (sub, show(a[key])))
            else:
                walk(a[key], b[key], sub)
    elif isinstance(a, list) and isinstance(b, list):
        for i in range(max(len(a), len(b))):
            sub = "%s[%d]" % (path, i)
            if i >= len(a):
                diffs.append("differs at %s: <missing> <> %s" % (sub, show(b[i])))
            elif i >= len(b):
                diffs.append("differs at %s: %s <> <missing>" % (sub, show(a[i])))
            else:
                walk(a[i], b[i], sub)
    elif type(a) is not type(b) or a != b:
        diffs.append("differs at %s: %s <> %s" % (path, show(a), show(b)))


docs = []
for p in sys.argv[1:3]:
    try:
        with open(p, encoding="utf-8") as fh:
            docs.append(json.load(fh))
    except (OSError, ValueError) as exc:
        sys.stderr.write("unreadable input %s: %s\n" % (p, exc))
        sys.exit(2)
walk(docs[0], docs[1], "$")
for line in diffs:
    print(line)
sys.exit(1 if diffs else 0)
PYEOF
}

# cite_check <metrics.json> <label=root> ...: exit 0 when every string found under a key named citation or
# citations, at any depth, has the form <label>/<relative path>:<line> and resolves to an existing line of a
# regular file below the root of its label; otherwise exit 1 with a one-line reason on stderr.
cite_check() {
  ran_cite=1
  python3 -I - "$@" <<'PYEOF'
import json
import os
import stat
import sys

LABELS = ("android", "claude", "gradle", "harness", "projects", "xcode")
roots = {}
for arg in sys.argv[2:]:
    label, _sep, path = arg.partition("=")
    roots[label] = path


def fail(msg):
    sys.stderr.write(msg + "\n")
    sys.exit(1)


try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        doc = json.load(fh)
except (OSError, ValueError) as exc:
    fail("unreadable metrics: %s" % exc)

found = [0]


def check(cite):
    found[0] += 1
    if cite.startswith("/"):
        fail("absolute path: %s" % cite)
    head, sep, num = cite.rpartition(":")
    if not sep or not num.isdigit():
        fail("no line number: %s" % cite)
    segs = head.split("/")
    if ".." in segs:
        fail("parent segment: %s" % cite)
    label = segs[0]
    if label not in LABELS or label not in roots or len(segs) < 2 or not all(segs[1:]):
        fail("not <label>/<relative path>: %s" % cite)
    line = int(num)
    path = os.path.join(roots[label], *segs[1:])
    try:
        st = os.lstat(path)
    except OSError:
        fail("missing file: %s" % cite)
    if not stat.S_ISREG(st.st_mode):
        fail("not a regular file: %s" % cite)
    if line < 1:
        fail("line below 1: %s" % cite)
    with open(path, "rb") as fh:
        data = fh.read()
    parts = data.decode("utf-8", "replace").split("\n")
    if parts and parts[-1] == "":
        parts.pop()
    if line > len(parts):
        fail("line past the end (%d lines): %s" % (len(parts), cite))


def walk(node, under):
    if isinstance(node, dict):
        for key in sorted(node):
            walk(node[key], under or key in ("citation", "citations"))
    elif isinstance(node, list):
        for item in node:
            walk(item, under)
    elif isinstance(node, str) and under:
        check(node)


walk(doc, False)
if found[0] == 0:
    fail("no citation found")
PYEOF
}

# cite_world <metrics.json>: cite_check with the roots of the current world, one root per label.
cite_world() {
  local hh
  hh="$(h_realpath "$T_HH")"
  cite_check "$1" "projects=$T_HOME/Projects" "claude=$T_HOME/.claude/projects" "gradle=$T_HOME/.gradle" \
    "android=$T_HOME/.android" "xcode=$T_HOME/Xcode/DerivedData" "harness=$hh"
}

# md_escape <text>: the replacements md_text of the module applies to the plain strings checked here.
md_escape() {
  local t="$1"
  t="${t//|/\\|}"
  t="${t//\`/\'}"
  t="${t//</&lt;}"
  printf '%s' "$t"
}

# section <md> <heading line>: the lines of one level-two section, without the heading.
section() {
  awk -v h="$2" '$0 == h { f = 1; next } /^## / { f = 0 } f' "$1"
}

# table_rows <md> <heading line>: number of table lines of the section.
table_rows() {
  section "$1" "$2" | grep -c '^|' || true
}

# compare_runs <tagA> <tagB> <label>: metrics byte-equal, stripped retro.md equal, every fragment byte-equal.
compare_runs() {
  local a="$work/keep/$1" b="$work/keep/$2" label="$3" rc detail f
  rc=0
  cmp -s "$a/retro-metrics.json" "$b/retro-metrics.json" || rc=$?
  detail=""
  if [ "$rc" != 0 ]; then
    detail="$(metrics_diff "$a/retro-metrics.json" "$b/retro-metrics.json" 2>&1 | head -n 3 | tr '\n' ' ' || true)"
  fi
  t_assert_eq 0 "$rc" "perturb: $label: retro-metrics.json is byte-equal ($detail)"
  rc=0
  strip_narrative "$a/retro.md" >"$work/strip-a.md" 2>"$work/strip.err" || rc=$?
  t_assert_eq 0 "$rc" "perturb: $label: run $1 retro.md strips cleanly"
  rc=0
  strip_narrative "$b/retro.md" >"$work/strip-b.md" 2>"$work/strip.err" || rc=$?
  t_assert_eq 0 "$rc" "perturb: $label: run $2 retro.md strips cleanly"
  rc=0
  cmp -s "$work/strip-a.md" "$work/strip-b.md" || rc=$?
  t_assert_eq 0 "$rc" "perturb: $label: retro.md is equal outside the narrative markers"
  for f in $FRAG_NAMES; do
    rc=0
    cmp -s "$a/fragments/$f.json" "$b/fragments/$f.json" || rc=$?
    t_assert_eq 0 "$rc" "perturb: $label: fragments/$f.json is byte-equal"
  done
}

# git_at <repo> <iso-date> <git args...>: runs git with both dates fixed.
git_at() {
  local repo="$1" when="$2"
  shift 2
  env GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git -C "$repo" "$@"
}

# build_repo <dir>: repository with fixed dates and contents: a feature branch merged without fast-forward, the
# merge reverted, a fix commit afterwards and a commit that is not a fix.
build_repo() {
  local repo="$1" sha
  mkdir -p "$repo"
  git -c init.defaultBranch=main init -q "$repo"
  printf 'app: base\n' >"$repo/app.txt"
  git -C "$repo" add app.txt
  git_at "$repo" 2026-01-01T10:00:00+0000 commit -q -m "Add base file"
  git -C "$repo" checkout -q -b feature-a
  printf 'app: changed\n' >>"$repo/app.txt"
  git -C "$repo" add app.txt
  git_at "$repo" 2026-01-01T11:00:00+0000 commit -q -m "Change app text"
  git -C "$repo" checkout -q main
  git_at "$repo" 2026-01-01T12:00:00+0000 merge -q --no-ff --no-edit feature-a >/dev/null
  sha="$(git -C "$repo" rev-parse HEAD)"
  git_at "$repo" 2026-01-01T13:00:00+0000 revert -m 1 --no-edit "$sha" >/dev/null 2>&1
  printf 'app: fixed after release\n' >>"$repo/app.txt"
  git -C "$repo" add app.txt
  git_at "$repo" 2026-01-01T14:00:00+0000 commit -q -m "Fix app text after release"
  printf 'app: updated\n' >>"$repo/app.txt"
  git -C "$repo" add app.txt
  git_at "$repo" 2026-01-01T16:00:00+0000 commit -q -m "Update app text"
}

P_REAL="$work/plug"
make_plugin "$P_REAL"

# ---------------------------------------------------------------- baseline run: outputs, location, read-only

new_world base
PROJ="$T_HOME/Projects"
snap_before="$(snapshot "$T_HOME" "$T_HH")"
run_retro "$P_REAL" -- run
t_assert_eq 0 "$RR_RC" "run over the fixture home exits 0: $RR_ERR"
OUT_BASE="$(outd)"
t_assert_eq present "$(state_of "$OUT_BASE/retro-metrics.json")" "run writes retro-metrics.json at HARNESS_HOME/retro/$DATE"
t_assert_eq present "$(state_of "$OUT_BASE/retro.md")" "run writes retro.md at HARNESS_HOME/retro/$DATE"
t_assert_exit 0 jq empty "$OUT_BASE/retro-metrics.json"
t_assert_eq "" "$(find "$OUT_BASE" -name '*.tmp*' -print)" "no temporary file is left in the output directory"
snap_after="$(snapshot "$T_HOME" "$T_HH")"
t_assert_eq "$snap_before" "$snap_after" "scanned roots are byte-identical after a run"
t_assert_contains "$snap_before" "/Projects/alpha/.night/2026-12-12/driver.log" "snapshot lists fixture files (negative control: the comparison can see them)"
printf 'x\n' >"$PROJ/alpha/planted-after.txt"
snap_planted="$(snapshot "$T_HOME" "$T_HH")"
if [ "$snap_planted" != "$snap_after" ]; then
  t_assert_eq ok ok "negative control: the snapshot sees a planted file"
else
  t_assert_eq changed same "negative control: the snapshot sees a planted file"
fi
rm -f "$PROJ/alpha/planted-after.txt"
keep base
M_BASE="$work/keep/base/retro-metrics.json"
MD_BASE="$work/keep/base/retro.md"

# report --fragments over the fragments of the run above, in a fresh world
new_world rep
run_retro "$P_REAL" -- report --fragments "$work/keep/base/fragments"
t_assert_eq 0 "$RR_RC" "report --fragments exits 0: $RR_ERR"
t_assert_eq present "$(state_of "$(outd)/retro-metrics.json")" "report writes retro-metrics.json at HARNESS_HOME/retro/$DATE"
t_assert_eq present "$(state_of "$(outd)/retro.md")" "report writes retro.md at HARNESS_HOME/retro/$DATE"
t_assert_exit 0 jq empty "$(outd)/retro-metrics.json"
rc=0
cmp -s "$(outd)/retro-metrics.json" "$M_BASE" || rc=$?
t_assert_eq 0 "$rc" "report over the saved fragments writes the same metrics as run"

# refusal: HARNESS_HOME inside a git work tree (a runtime repository with fixed dates)
mkdir -p "$work/refuse"
git -c init.defaultBranch=main init -q "$work/refuse"
printf 'x\n' >"$work/refuse/f.txt"
git -C "$work/refuse" add f.txt
git_at "$work/refuse" 2026-01-01T10:00:00+0000 commit -q -m "Add file"
new_world refuse-home
T_HH="$work/refuse/hh"
run_retro "$P_REAL" -- report --fragments "$work/keep/base/fragments"
t_assert_eq 1 "$RR_RC" "report with HARNESS_HOME inside a git work tree exits 1"
t_assert_eq 0 "$(find "$work/refuse" -path "$work/refuse/.git" -prune -o -type f -name 'retro*' -print | wc -l | tr -d ' ')" "the refusal writes no output file"
t_assert_eq absent "$(state_of "$work/refuse/hh/retro/$DATE/retro.md")" "the refusal creates no retro.md"
run_retro "$P_REAL" -- run
t_assert_eq 1 "$RR_RC" "run with HARNESS_HOME inside a git work tree exits 1"
t_assert_eq absent "$(state_of "$work/refuse/hh/retro/$DATE")" "the run refusal creates no output directory"

# ---------------------------------------------------------------- comparator self-test

T_HOME="$work/base/home"
T_HH="$work/base/hh"
mdrc=0
metrics_diff "$M_BASE" "$M_BASE" >"$work/diff.out" 2>&1 || mdrc=$?
t_assert_eq 0 "$mdrc" "metrics_diff exits 0 on identical files"
t_assert_eq "" "$(cat "$work/diff.out")" "metrics_diff prints nothing on identical files"
jq '.classes["plan-defect"].count += 1' "$M_BASE" >"$work/mut-metrics.json"
mdrc=0
metrics_diff "$M_BASE" "$work/mut-metrics.json" >"$work/diff.out" 2>&1 || mdrc=$?
t_assert_eq 1 "$mdrc" "metrics_diff exits 1 on a one-number difference"
t_assert_contains "$(cat "$work/diff.out")" 'differs at $.classes.plan-defect.count: 2 <> 3' "metrics_diff names the path and both values of the changed number"
t_assert_eq 1 "$(wc -l <"$work/diff.out" | tr -d ' ')" "metrics_diff prints one line for one difference"
cmprc=0
cmp -s "$M_BASE" "$work/mut-metrics.json" || cmprc=$?
t_assert_eq 1 "$cmprc" "cmp also fails on the one-number difference"
jq 'del(.classes["auth-expired"])' "$M_BASE" >"$work/mut-metrics2.json"
mdrc=0
metrics_diff "$M_BASE" "$work/mut-metrics2.json" >"$work/diff.out" 2>&1 || mdrc=$?
t_assert_eq 1 "$mdrc" "metrics_diff exits 1 on a missing key"
t_assert_contains "$(cat "$work/diff.out")" '$.classes.auth-expired: ' "metrics_diff names the missing key"

# ---------------------------------------------------------------- citation comparator and its negative controls

t_assert_exit 0 cite_world "$M_BASE"
n_cites="$(jq '[.. | objects | to_entries[] | select(.key == "citations" or .key == "citation") | .value | .. | strings] | length' "$M_BASE")"
t_assert_eq true "$([ "$n_cites" -ge 10 ] && echo true || echo false)" "the fixture metrics hold at least ten citations ($n_cites)"

DRV="$PROJ/alpha/.night/2026-12-12/driver.log"
DRV_LINES="$(awk 'END { print NR }' "$DRV")"
CLS=preflight-exit-10
mutate_cite() { # <name> <citation>
  CLS="$CLS" C="$2" jq '.classes[env.CLS].citations += [env.C]' "$M_BASE" >"$work/cite-$1.json"
}
mutate_cite last "projects/alpha/.night/2026-12-12/driver.log:$DRV_LINES"
t_assert_exit 0 cite_world "$work/cite-last.json"
mutate_cite missing "projects/alpha/no/such/file.md:1"
t_assert_exit 1 cite_world "$work/cite-missing.json"
mutate_cite past "projects/alpha/.night/2026-12-12/driver.log:$((DRV_LINES + 1))"
t_assert_exit 1 cite_world "$work/cite-past.json"
mutate_cite zero "projects/alpha/.night/2026-12-12/driver.log:0"
t_assert_exit 1 cite_world "$work/cite-zero.json"
mutate_cite abs "$DRV:1"
t_assert_exit 1 cite_world "$work/cite-abs.json"
mutate_cite parent "projects/alpha/../alpha/.night/2026-12-12/driver.log:1"
t_assert_exit 1 cite_world "$work/cite-parent.json"
mutate_cite dir "projects/alpha/.night/2026-12-12:1"
t_assert_exit 1 cite_world "$work/cite-dir.json"
mutate_cite label "nowhere/alpha/.night/2026-12-12/driver.log:1"
t_assert_exit 1 cite_world "$work/cite-label.json"
t_assert_exit 1 cite_world "$work/no-such-metrics.json"

# ---------------------------------------------------------------- class oracle (hand-derived expected-classes.tsv)

ORACLE="$FX/expected-classes.tsv"
oracle_classes="$(awk -F'\t' '!/^#/ && NF == 3 { print $1 }' "$ORACLE" | LC_ALL=C sort -u)"
t_assert_eq true "$([ "$(printf '%s\n' "$oracle_classes" | wc -l | tr -d ' ')" -ge 10 ] && echo true || echo false)" "the oracle lists at least ten classes"
for c in $oracle_classes; do
  want_n="$(awk -F'\t' -v c="$c" '!/^#/ && $1 == c { print $2; exit }' "$ORACLE")"
  t_assert_eq "$want_n" "$(K="$c" jv "$M_BASE" '.classes[env.K].count')" "class $c: metrics count equals the oracle count"
  awk -F'\t' -v c="$c" '!/^#/ && $1 == c { print $3 }' "$ORACLE" | LC_ALL=C sort >"$work/want-cites.txt"
  K="$c" jq -r '.classes[env.K].citations[]' "$M_BASE" | LC_ALL=C sort >"$work/got-cites.txt"
  missing="$(LC_ALL=C comm -23 "$work/want-cites.txt" "$work/got-cites.txt" | tr '\n' ' ')"
  t_assert_eq "" "$missing" "class $c: every oracle citation is cited"
  if [ "$(wc -l <"$work/want-cites.txt" | tr -d ' ')" -lt 5 ]; then
    t_assert_eq "$(cat "$work/want-cites.txt")" "$(cat "$work/got-cites.txt")" "class $c: the citations equal the oracle citations"
  fi
done
# a class outside the oracle has count 0 in this home
t_assert_eq 0 "$(jq --arg ids "$oracle_classes" '[.classes | to_entries[] | select(((.key) as $k | ($ids | split("\n") | index($k))) == null and .value.count != 0)] | length' "$M_BASE")" "every class outside the oracle has count 0"
t_assert_eq 0 "$(jq '[.ranking[] as $c | select((.classes[$c].citations | length) < 1) | $c] | length' "$M_BASE")" "every ranked class has at least one citation"
t_assert_eq "$(printf '%s\n' "$oracle_classes" | wc -l | tr -d ' ')" "$(jv "$M_BASE" '.ranking | length')" "the ranking holds exactly the oracle classes"
t_assert_eq 25 "$(jv "$M_BASE" '.classes | length')" "metrics keep all 25 classes"
# negative control: an oracle comparison that cannot fail would pass here
t_assert_eq false "$([ "$(jv "$work/mut-metrics.json" '.classes["plan-defect"].count')" = "$(awk -F'\t' '$1 == "plan-defect" { print $2; exit }' "$ORACLE")" ] && echo true || echo false)" "negative control: a changed count differs from the oracle count"

# ---------------------------------------------------------------- noise total, ranking in the fixture, outcome text

expected_noise="$(cat "$FX/expected-noise.txt")"
beta_total() { jq -r '.usage.projects[] | select(.project == "beta") | .ledger_total.total' "$1"; }
t_assert_eq "$expected_noise" "$(beta_total "$M_BASE")" "the beta ledger total equals the independent decimal sum"

# ---------------------------------------------------------------- report content on the fixture run (10a)

T_HOME="$work/base/home"
T_HH="$work/base/hh"
t_assert_eq "$HEADINGS" "$(grep '^## ' "$MD_BASE")" "retro.md holds the six headings in order"
for h in "## Findings" "## Coverage" "## Ranked problems" "## Cost breakdown" "## Recommendations" "## Narrative"; do
  t_assert_eq 1 "$(grep -cxF -- "$h" "$MD_BASE" || true)" "retro.md holds the heading [$h] once"
done
t_assert_eq 1 "$(grep -cxF -- "$MARK_B" "$MD_BASE" || true)" "retro.md holds the begin marker exactly once"
t_assert_eq 1 "$(grep -cxF -- "$MARK_E" "$MD_BASE" || true)" "retro.md holds the end marker exactly once"
bl="$(grep -nxF -- "$MARK_B" "$MD_BASE" | cut -d: -f1)"
el="$(grep -nxF -- "$MARK_E" "$MD_BASE" | cut -d: -f1)"
t_assert_eq true "$([ "$bl" -lt "$el" ] && echo true || echo false)" "the begin marker precedes the end marker"
t_assert_eq "$((bl + 1))" "$el" "no line lies between the markers (the narrative is empty)"
t_assert_eq "$MARK_E" "$(tail -n 1 "$MD_BASE")" "the end marker closes the file"

stmt_frag="$(jv "$work/keep/base/fragments/coverage.json" '.transcript_limit.statement')"
stmt_metrics="$(jv "$M_BASE" '.coverage.transcript_limit.statement')"
t_assert_eq "$stmt_frag" "$stmt_metrics" "the transcript limit statement of the metrics equals the coverage fragment"
t_assert_eq true "$([ -n "$stmt_frag" ] && echo true || echo false)" "the transcript limit statement is not empty"
if grep -qF -- "$stmt_frag" "$MD_BASE"; then
  t_assert_eq ok ok "retro.md shows the transcript limit statement"
else
  t_assert_eq shown missing "retro.md shows the transcript limit statement"
fi

ranked_md="$(section "$MD_BASE" "## Ranked problems")"
while IFS= read -r cid; do
  [ -n "$cid" ] || continue
  oc="$(K="$cid" jv "$M_BASE" '.classes[env.K].outcome_text')"
  case "$oc" in
    "brief requirement" | "proposed lesson for docs/lessons.md" | "no action: "*) t_assert_eq ok ok "class $cid: outcome text is a known form" ;;
    *) t_assert_eq "a known outcome form" "$oc" "class $cid: outcome text is a known form" ;;
  esac
  line="$(printf '%s\n' "$ranked_md" | grep -F -- "| $cid |" || true)"
  t_assert_eq 1 "$(printf '%s\n' "$line" | grep -c . || true)" "class $cid: one line of retro.md names the class in Ranked problems"
  t_assert_contains "$line" "$(md_escape "$oc")" "class $cid: its retro.md line shows the outcome text"
done <<EOF
$(jv "$M_BASE" '.ranking[]')
EOF
t_assert_eq "$(jv "$M_BASE" '.ranking | length')" "$(table_rows "$MD_BASE" "## Ranked problems" | awk '{ print $1 - 2 }')" "Ranked problems holds one table row per ranked class"
t_assert_contains "$(section "$MD_BASE" "## Cost breakdown")" "$expected_noise" "retro.md shows the exact ledger total of the noise project"

# ---------------------------------------------------------------- strip_narrative negative controls (10b)

t_assert_exit 0 strip_narrative "$MD_BASE"
strip_narrative "$MD_BASE" >"$work/strip-base.md"
t_assert_eq 0 "$(grep -cF 'retro:narrative' "$work/strip-base.md" || true)" "strip_narrative negative control: the stripped text holds no marker"
awk -v b="$MARK_B" '{ print } $0 == b { print "inserted narrative text between the markers" }' "$MD_BASE" >"$work/md-inserted.md"
t_assert_eq 1 "$(grep -c 'inserted narrative text' "$work/md-inserted.md" || true)" "strip_narrative negative control: the insertion is present in the copy"
strip_narrative "$work/md-inserted.md" >"$work/strip-inserted.md"
rc=0
cmp -s "$work/strip-base.md" "$work/strip-inserted.md" || rc=$?
t_assert_eq 0 "$rc" "strip_narrative negative control: text between the markers still compares equal"
awk 'NR == 1 { sub(/Retro report/, "Retro reporT") } { print }' "$MD_BASE" >"$work/md-changed.md"
strip_narrative "$work/md-changed.md" >"$work/strip-changed.md"
rc=0
cmp -s "$work/strip-base.md" "$work/strip-changed.md" || rc=$?
t_assert_eq 1 "$rc" "strip_narrative negative control: one changed character outside the markers compares unequal"
grep -vxF -- "$MARK_E" "$MD_BASE" >"$work/md-no-end.md" || true
rc=0
strip_narrative "$work/md-no-end.md" >/dev/null 2>"$work/strip.err" || rc=$?
t_assert_eq 1 "$rc" "strip_narrative negative control: a missing end marker exits non-zero"
t_assert_contains "$(cat "$work/strip.err")" "end marker" "strip_narrative negative control: the missing end marker is named on stderr"
grep -vxF -- "$MARK_B" "$MD_BASE" >"$work/md-no-begin.md" || true
rc=0
strip_narrative "$work/md-no-begin.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "strip_narrative negative control: a missing begin marker exits non-zero"
awk -v b="$MARK_B" '{ print } $0 == b { print b }' "$MD_BASE" >"$work/md-dup-begin.md"
rc=0
strip_narrative "$work/md-dup-begin.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "strip_narrative negative control: a duplicated begin marker exits non-zero"
awk -v e="$MARK_E" '{ print } $0 == e { print e }' "$MD_BASE" >"$work/md-dup-end.md"
rc=0
strip_narrative "$work/md-dup-end.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "strip_narrative negative control: a duplicated end marker exits non-zero"
printf '%s\n%s\n' "$MARK_E" "$MARK_B" >"$work/md-swapped.md"
rc=0
strip_narrative "$work/md-swapped.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "strip_narrative negative control: an end marker before the begin marker exits non-zero"

# ---------------------------------------------------------------- perturbation matrix

# reversed listing order
new_world rev rev
run_retro "$P_REAL" -- run
t_assert_eq 0 "$RR_RC" "perturb: reversed creation order: run exits 0: $RR_ERR"
keep rev
compare_runs base rev "reversed creation order"

# PYTHONHASHSEED 0 versus 1. retro_py runs python3 -I (plugins/harness/lib/retro-common.sh:257), and -I ignores
# PYTHONHASHSEED, so the byte-equality below is meaningful only because every interpreter run gets its own random
# hash seed; the non-vacuity assertions below prove that this is true on this host.
t_assert_eq 1 "$(PYTHONHASHSEED=0 python3 -I -c 'import sys; print(sys.flags.hash_randomization)')" "perturb: python3 -I keeps hash_randomization on under PYTHONHASHSEED=0"
for seed in 0 1; do
  h1="$(PYTHONHASHSEED=$seed python3 -I -c 'print(hash("retro"))')"
  h2="$(PYTHONHASHSEED=$seed python3 -I -c 'print(hash("retro"))')"
  if [ "$h1" != "$h2" ]; then
    t_assert_eq ok ok "perturb: PYTHONHASHSEED=$seed under python3 -I still gives a different string hash per process"
  else
    t_assert_eq different same "perturb: PYTHONHASHSEED=$seed under python3 -I still gives a different string hash per process"
  fi
done
new_world seed0
run_retro "$P_REAL" PYTHONHASHSEED=0 -- run
t_assert_eq 0 "$RR_RC" "perturb: PYTHONHASHSEED=0: run exits 0: $RR_ERR"
keep seed0
new_world seed1
run_retro "$P_REAL" PYTHONHASHSEED=1 -- run
t_assert_eq 0 "$RR_RC" "perturb: PYTHONHASHSEED=1: run exits 0: $RR_ERR"
keep seed1
compare_runs seed0 seed1 "PYTHONHASHSEED 0 versus 1"
compare_runs base seed0 "PYTHONHASHSEED 0 against the baseline"

# locale and time zone of run 2
t_assert_eq 1 "$(grep -c 'export LC_ALL=C TZ=UTC' "$ENTRY" || true)" "perturb: the entry still exports LC_ALL=C and TZ=UTC"
new_world locale
run_retro "$P_REAL" LC_ALL=en_US.UTF-8 TZ=Pacific/Kiritimati -- run
t_assert_eq 0 "$RR_RC" "perturb: LC_ALL and TZ: run exits 0: $RR_ERR"
keep locale
compare_runs base locale "LC_ALL=en_US.UTF-8 and TZ=Pacific/Kiritimati"

# float-noise cost rows: run 2 reverses the line order of the ledger
new_world noise
SPENT="$T_HOME/Projects/beta/.night/2026-12-12/spent.tsv"
awk '{a[NR]=$0} END {for (i = NR; i > 0; i--) print a[i]}' "$SPENT" >"$work/spent-rev.tsv"
t_assert_eq "$(wc -l <"$SPENT" | tr -d ' ')" "$(wc -l <"$work/spent-rev.tsv" | tr -d ' ')" "perturb: the reversed ledger has as many rows"
t_assert_eq true "$([ "$(cmp -s "$SPENT" "$work/spent-rev.tsv" && echo same || echo different)" = different ] && echo true || echo false)" "perturb: the reversed ledger really differs in order"
cp "$work/spent-rev.tsv" "$SPENT"
run_retro "$P_REAL" -- run
t_assert_eq 0 "$RR_RC" "perturb: float noise rows: run exits 0: $RR_ERR"
keep noise
t_assert_eq "$expected_noise" "$(jq -r '.usage.projects[] | select(.project == "beta") | .ledger_total.total' "$M_BASE")" "perturb: float noise rows: run 1 ledger_total.total equals the independent decimal sum"
t_assert_eq "$expected_noise" "$(jq -r '.usage.projects[] | select(.project == "beta") | .ledger_total.total' "$work/keep/noise/retro-metrics.json")" "perturb: float noise rows: run 2 ledger_total.total equals the independent decimal sum"
compare_runs base noise "float noise rows in reversed order"

# run twice into the same HARNESS_HOME: the second run (output of run 1 present) against a run from a clean home
new_world twice
run_retro "$P_REAL" -- run
t_assert_eq 0 "$RR_RC" "perturb: second run in the same harness home: first run exits 0: $RR_ERR"
run_retro "$P_REAL" -- run
t_assert_eq 0 "$RR_RC" "perturb: second run in the same harness home: second run exits 0: $RR_ERR"
keep twice
compare_runs base twice "run 1 output present in the same harness home"

# fixed git dates and isolated config: two worlds with runtime repositories built with the same dates
for tag in gitA gitB; do
  new_world "$tag"
  build_repo "$T_HOME/Projects/gitproj"
  run_retro "$P_REAL" -- run
  t_assert_eq 0 "$RR_RC" "perturb: runtime git repositories: run $tag exits 0: $RR_ERR"
  keep "$tag"
  gf="$work/keep/$tag/fragments/git.json"
  t_assert_eq true "$([ "$(jq -r '.totals.merges' "$gf")" -ge 1 ] && echo true || echo false)" "perturb: runtime git repositories: $tag git fragment records a merge"
  t_assert_eq true "$([ "$(jq -r '.totals.reverts' "$gf")" -ge 1 ] && echo true || echo false)" "perturb: runtime git repositories: $tag git fragment records a revert"
  t_assert_eq true "$([ "$(jq -r '.git.totals.merges' "$work/keep/$tag/retro-metrics.json")" -ge 1 ] && echo true || echo false)" "perturb: runtime git repositories: $tag metrics carry the merge"
done
compare_runs gitA gitB "runtime git repositories with fixed dates"

# different scratch roots: the whole home and the harness home rebuilt under another scratch directory
WORLD_BASE="$(t_tmpdir)"
new_world alt
run_retro "$P_REAL" -- run
t_assert_eq 0 "$RR_RC" "perturb: different scratch roots: run exits 0: $RR_ERR"
keep alt
WORLD_BASE="$work"
compare_runs base alt "different scratch roots"
t_assert_eq 0 "$(leak_count "$work/keep/alt" "$WORLD_BASE/alt")" "perturb: different scratch roots: no scratch path leaks into the outputs"

# ---------------------------------------------------------------- ranking oracle

ORACLE_RANK="$FX/expected-rank.tsv"
new_world rank
mkdir -p "$work/rank/frags"
cp "$FX/fragments-rank/failures.json" "$work/rank/frags/failures.json"
run_retro "$P_REAL" -- report --fragments "$work/rank/frags"
t_assert_eq 0 "$RR_RC" "report over the rank fragment exits 0: $RR_ERR"
MR="$(outd)/retro-metrics.json"
want_rank="$(awk -F'\t' '!/^#/ && NF == 4 { print $2 }' "$ORACLE_RANK")"
t_assert_eq "$want_rank" "$(jv "$MR" '.ranking[]')" "ranking order equals expected-rank.tsv"
while IFS="$(printf '\t')" read -r rk cid sc cn; do
  case "$rk" in '#'* | '') continue ;; esac
  t_assert_eq "$sc" "$(K="$cid" jv "$MR" '.classes[env.K].score')" "rank oracle: score of $cid"
  t_assert_eq "$cn" "$(K="$cid" jv "$MR" '.classes[env.K].count')" "rank oracle: count of $cid"
  t_assert_eq "$rk" "$(K="$cid" jv "$MR" '.classes[env.K].rank')" "rank oracle: rank of $cid"
done <"$ORACLE_RANK"
n_ranked="$(printf '%s\n' "$want_rank" | wc -l | tr -d ' ')"
t_assert_eq 25 "$(jv "$MR" '.classes | length')" "the rank run keeps all 25 classes"
t_assert_eq "$((25 - n_ranked))" "$(jv "$MR" '[.classes[] | select(.count == 0)] | length')" "zero-count classes are present"
t_assert_eq 0 "$(jv "$MR" '[.classes[] | select(.count == 0 and (.rank != null or .score != null))] | length')" "zero-count classes have rank null and score null"
t_assert_eq "$n_ranked" "$(jv "$MR" '.ranking | length')" "the ranking holds only classes with a count"
t_assert_eq "$(jq -c '[.classes | to_entries | sort_by(.key)[] | [.key, .value.outcome.kind, .value.root_cause]]' "$FX/fragments-rank/failures.json")" \
  "$(jq -c '[.classes | to_entries | sort_by(.key)[] | [.key, .value.outcome.kind, .value.root_cause]]' "$MR")" "outcome kind and root cause of every class equal the fragment values"
t_assert_exit 0 cite_world "$MR"

# negative control 1: a count change flips a tie. preflight-exit-10 with count 9 ties park-reason on 0.500000,
# the larger count wins, so the expected order becomes stuck-kill, card-failed, preflight-exit-10, park-reason,
# plan-defect, critic-cap-reached, network-host-block.
jq '.classes["preflight-exit-10"].count = 9' "$FX/fragments-rank/failures.json" >"$work/rank/frags/failures.json"
run_retro "$P_REAL" -- report --fragments "$work/rank/frags"
t_assert_eq 0 "$RR_RC" "report over the raised-count rank fragment exits 0: $RR_ERR"
t_assert_eq "stuck-kill card-failed preflight-exit-10 park-reason plan-defect critic-cap-reached network-host-block" "$(jv "$MR" '.ranking | join(" ")')" "negative control: a raised count flips the tie as the hand calculation predicts"
t_assert_eq false "$([ "$(jv "$MR" '.ranking | join(" ")')" = "$(printf '%s\n' "$want_rank" | tr '\n' ' ' | sed 's/ $//')" ] && echo true || echo false)" "negative control: the raised count changed the order"
# negative control 2: card-failed cost.usd 4.00 to 9.00 raises the usd total to 17. card-failed scores
# 9/17 + 0.3 = 0.529412 + 0.300000 = 0.829412 and moves first; plan-defect falls to 6/17 = 0.352941, critic-cap-reached
# to 2/17 = 0.117647; the pair park-reason and preflight-exit-10 stays at 0.500000.
jq '.classes["card-failed"].cost.usd = "9.00"' "$FX/fragments-rank/failures.json" >"$work/rank/frags/failures.json"
run_retro "$P_REAL" -- report --fragments "$work/rank/frags"
t_assert_eq 0 "$RR_RC" "report over the raised-cost rank fragment exits 0: $RR_ERR"
t_assert_eq "card-failed stuck-kill park-reason preflight-exit-10 plan-defect critic-cap-reached network-host-block" "$(jv "$MR" '.ranking | join(" ")')" "negative control: a raised cost.usd reorders the ranking as the hand calculation predicts"
t_assert_eq 0.829412 "$(jv "$MR" '.classes["card-failed"].score')" "negative control: the raised card-failed score is 0.829412"
t_assert_eq 0.352941 "$(jv "$MR" '.classes["plan-defect"].score')" "negative control: the plan-defect score falls to 0.352941"
t_assert_eq 0.117647 "$(jv "$MR" '.classes["critic-cap-reached"].score')" "negative control: the critic-cap-reached score falls to 0.117647"

# ---------------------------------------------------------------- replay rule (recommendations)

new_world recs
mkdir -p "$work/recs/frags"
cp "$work/keep/base/fragments/"*.json "$work/recs/frags/"
cp "$RECS/efficiency.json" "$work/recs/frags/efficiency.json"
rm -f "$work/recs/frags/replay-verdicts.json"
run_retro "$P_REAL" -- report --fragments "$work/recs/frags"
t_assert_eq 0 "$RR_RC" "report with the recommendation fixture exits 0: $RR_ERR"
MREC="$(outd)/retro-metrics.json"
MDREC="$(outd)/retro.md"
t_assert_eq true "$([ "$(jv "$MREC" '.recommendations | length')" -ge 2 ] && echo true || echo false)" "at least two recommendation rules fire on the fixture"
t_assert_eq "cache-stable-prefix executor-tier-mix fewer-opus-critic-rounds" "$(jv "$MREC" '[.recommendations[].id] | join(" ")')" "the firing rules are the expected three, sorted by id"
t_assert_eq 0 "$(jv "$MREC" '[.recommendations[] | select(.id == "log-truncation" or .id == "wave-sizing" or .id == "parallelism-vs-contention")] | length')" "silent rules produce no recommendation"
t_assert_eq 0 "$(jv "$MREC" '[.recommendations[] | select(has("status") | not)] | length')" "no recommendation lacks a status"
t_assert_eq 0 "$(jv "$MREC" '[.recommendations[] | select(.status != "unverified")] | length')" "with no verdict file every recommendation is unverified"
t_assert_eq "$(jv "$MREC" '[.recommendations[].id] | join(" ")')" "$(jv "$MREC" '[.recommendations[].id] | unique | join(" ")')" "recommendation ids are unique and sorted"
while IFS= read -r rid; do
  t_assert_contains "$(grep -F -- "| $rid |" "$MDREC" || true)" "| unverified |" "recommendation $rid is shown as unverified in retro.md"
done <<EOF
$(jv "$MREC" '.recommendations[].id')
EOF

cp "$RECS/verdicts/accepted-one.json" "$work/recs/frags/replay-verdicts.json"
run_retro "$P_REAL" -- report --fragments "$work/recs/frags"
t_assert_eq 0 "$RR_RC" "report with the accepted verdict exits 0: $RR_ERR"
t_assert_eq "cache-stable-prefix" "$(jv "$MREC" '[.recommendations[] | select(.status == "accepted") | .id] | join(" ")')" "exactly the named recommendation is accepted"
t_assert_eq "executor-tier-mix fewer-opus-critic-rounds" "$(jv "$MREC" '[.recommendations[] | select(.status == "unverified") | .id] | join(" ")')" "all other recommendations stay unverified"
t_assert_eq 0 "$(jv "$MREC" '[.recommendations[] | select(has("status") | not)] | length')" "no recommendation lacks a status with a verdict file"
while IFS= read -r rid; do
  st="$(K="$rid" jv "$MREC" '.recommendations[] | select(.id == env.K) | .status')"
  t_assert_contains "$(grep -F -- "| $rid |" "$MDREC" || true)" "| $st |" "recommendation $rid shows its status $st in retro.md"
done <<EOF
$(jv "$MREC" '.recommendations[].id')
EOF
t_assert_contains "$(grep -F -- "| cache-stable-prefix |" "$MDREC" || true)" "| accepted |" "the accepted status is shown as accepted"

for v in other-string malformed unknown-id; do
  cp "$RECS/verdicts/$v.json" "$work/recs/frags/replay-verdicts.json"
  run_retro "$P_REAL" -- report --fragments "$work/recs/frags"
  t_assert_eq 0 "$RR_RC" "report with the $v verdict file exits 0: $RR_ERR"
  t_assert_eq 3 "$(jv "$MREC" '[.recommendations[] | select(.status == "unverified")] | length')" "$v verdict file leaves every recommendation unverified"
  t_assert_eq 0 "$(jv "$MREC" '[.recommendations[] | select(.status == "accepted")] | length')" "$v verdict file accepts nothing"
done
rm -f "$work/recs/frags/replay-verdicts.json"

# the recommendation fixture must stay a valid and a hostile-free input: the efficiency fixture carries schema 1
t_assert_eq 1 "$(jv "$RECS/efficiency.json" '.schema')" "the recommendation fixture carries the integer schema 1"

# ---------------------------------------------------------------- marker and hostile names

HOST_BASE_ROWS="$(table_rows "$MD_BASE" "## Ranked problems")"
new_world hostile
PROJ="$T_HOME/Projects"
H_MARK="x${MARK_B}|\`tick\`"
H_END="y${MARK_E}"
H_CTL="$(printf 'ctl\001name')"
H_NL="$(printf 'nl\nforged\n## Forged heading')"
hostile_names=("$H_MARK" "$H_END" "$H_CTL")
if mkdir -p "$PROJ/$H_NL" 2>/dev/null; then
  hostile_names+=("$H_NL")
else
  # a filesystem that refuses a newline in a name: fall back to a carriage return and say so
  echo "note: this filesystem refuses a newline in a directory name; using a carriage return instead"
  H_NL="$(printf 'cr\rforged')"
  mkdir -p "$PROJ/$H_NL"
  hostile_names+=("$H_NL")
fi
for hn in "${hostile_names[@]}"; do
  mkdir -p "$PROJ/$hn/.night/2026-12-12"
  cp "$FX/home/Projects/alpha/dot-night/2026-12-12/driver.log" "$PROJ/$hn/.night/2026-12-12/driver.log"
done
run_retro "$P_REAL" -- run
t_assert_eq 0 "$RR_RC" "run over hostile project names exits 0: $RR_ERR"
MDH="$(outd)/retro.md"
MH="$(outd)/retro-metrics.json"
t_assert_eq 1 "$(grep -cxF -- "$MARK_B" "$MDH" || true)" "hostile names: the begin marker occurs once as a line"
t_assert_eq 1 "$(grep -cxF -- "$MARK_E" "$MDH" || true)" "hostile names: the end marker occurs once as a line"
t_assert_eq 1 "$(grep -cF -- "$MARK_B" "$MDH" || true)" "hostile names: the begin marker text occurs once in the whole file"
t_assert_eq 1 "$(grep -cF -- "$MARK_E" "$MDH" || true)" "hostile names: the end marker text occurs once in the whole file"
bl="$(grep -nxF -- "$MARK_B" "$MDH" | cut -d: -f1)"
el="$(grep -nxF -- "$MARK_E" "$MDH" | cut -d: -f1)"
t_assert_eq "$((bl + 1))" "$el" "hostile names: no line lies between the markers"
t_assert_eq "$HEADINGS" "$(grep '^## ' "$MDH")" "hostile names: no heading was forged"
t_assert_eq "$HOST_BASE_ROWS" "$(table_rows "$MDH" "## Ranked problems")" "hostile names: the Ranked problems table keeps its row count"
t_assert_eq 0 "$(grep -cE '^(forged|## Forged)' "$MDH" || true)" "hostile names: no output line starts with the forged text"
t_assert_exit 0 jq empty "$MH"
t_assert_eq 0 "$(strip_narrative "$MDH" | grep -cF '<!-- retro:narrative' || true)" "hostile names: the stripped report holds no raw marker text"
t_assert_eq "$(jv "$M_BASE" '.ranking | sort | join(" ")')" "$(jv "$MH" '.ranking | sort | join(" ")')" "hostile names: the set of ranked classes is unchanged"
if grep -qF -- '&lt;!-- retro:narrative:begin -->' "$MDH"; then
  t_assert_eq ok ok "hostile names: the marker-shaped name reaches retro.md only in escaped form"
else
  t_assert_eq "an escaped name in retro.md" "no escaped name" "hostile names: the marker-shaped name reaches retro.md only in escaped form (non-vacuity)"
fi
case "$H_NL" in
  nl*)
    # control characters of the newline name are replaced by spaces, so the name stays inside its table cell
    t_assert_eq true "$(grep -qF -- 'projects/nl forged ## Forged heading/' "$MDH" && echo true || echo false)" "hostile names: the newline name reaches retro.md as one flattened line (non-vacuity)"
    ;;
esac

# ---------------------------------------------------------------- offline, read-only, secrets

new_world net
mkdir -p "$work/bin"
for name in claude curl wget; do
  printf '#!/bin/sh\necho %s >>%s\nexit 1\n' "$name" "$work/stub.log" >"$work/bin/$name"
  chmod +x "$work/bin/$name"
done
port="$(python3 -I -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()')"
run_retro "$P_REAL" PATH="$work/bin:$PATH" http_proxy="http://127.0.0.1:$port" https_proxy="http://127.0.0.1:$port" \
  HTTP_PROXY="http://127.0.0.1:$port" HTTPS_PROXY="http://127.0.0.1:$port" -- run
t_assert_eq 0 "$RR_RC" "run with stubbed network tools exits 0: $RR_ERR"
if [ -s "$work/stub.log" ]; then
  t_assert_eq "" "$(cat "$work/stub.log")" "a network or model tool was called"
else
  t_assert_eq ok ok "no network or model tool was called"
fi
keep net
compare_runs base net "stubbed network tools and proxy variables"

NET_RE='curl|wget|socket|urllib|http\.client|requests|ftplib|smtplib|telnetlib|xmlrpc|import ssl|(^|[^A-Za-z0-9_])ssl\.|(^|[^A-Za-z0-9_])nc([^A-Za-z0-9_]|$)'
CLAUDE_RE='(^|[;&|(`])[[:space:]]*claude([[:space:]]|$)'
scan_out="$(grep -nE "$NET_RE" "$MODULE" || true)"
t_assert_eq "" "$scan_out" "static scan: no network tool or module in the report module"
scan_out="$(grep -nE "$CLAUDE_RE" "$MODULE" || true)"
t_assert_eq "" "$scan_out" "static scan: claude is never invoked by the report module"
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

# secret-named FIFOs, created at runtime only
new_world secret
HP="$T_HOME/Projects/alpha"
mkfifo "$HP/.env"
mkfifo "$HP/id_rsa"
mkdir -p "$HP/.keys"
mkfifo "$HP/.keys/token"
RR_LIMIT=30 run_retro "$P_REAL" -- run
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "run over secret-named FIFOs finished"
fi
t_assert_eq 0 "$RR_RC" "run over secret-named FIFOs exits 0 without hanging: $RR_ERR"
for needle in ".env" "id_rsa" ".keys"; do
  t_assert_eq 0 "$(leak_count "$(outd)/retro.md" "$needle")" "no retro.md mention of [$needle]"
  t_assert_eq 0 "$(leak_count "$(outd)/retro-metrics.json" "$needle")" "no retro-metrics.json mention of [$needle]"
done

# ---------------------------------------------------------------- failure policy and Python execution

new_world fail
mkdir -p "$work/fail/corrupt" "$work/fail/empty" "$work/fail/only"
printf '{"classes": {"auth-expired": ' >"$work/fail/corrupt/failures.json"
run_retro "$P_REAL" -- report --fragments "$work/fail/corrupt"
t_assert_eq true "$([ "$RR_RC" != 0 ] && echo true || echo false)" "a corrupt failures.json makes report exit non-zero (exit $RR_RC)"
t_assert_eq 0 "$(find "$(outd)" -type f | wc -l | tr -d ' ')" "a corrupt fragment leaves no output file"
cp "$work/keep/base/fragments/coverage.json" "$work/fail/corrupt/coverage.json"
printf '{"schema":2,"transcript_limit":{}}\n' >"$work/fail/corrupt/coverage.json"
printf '{"classes":{}}\n' >"$work/fail/corrupt/failures.json"
run_retro "$P_REAL" -- report --fragments "$work/fail/corrupt"
t_assert_eq true "$([ "$RR_RC" != 0 ] && echo true || echo false)" "a fragment with schema 2 makes report exit non-zero (exit $RR_RC)"
t_assert_eq 0 "$(find "$(outd)" -type f | wc -l | tr -d ' ')" "a rejected schema leaves no output file"
run_retro "$P_REAL" -- report --fragments "$work/fail/empty"
t_assert_eq true "$([ "$RR_RC" != 0 ] && echo true || echo false)" "an empty fragments directory makes report exit non-zero (exit $RR_RC)"
t_assert_eq 0 "$(find "$(outd)" -type f | wc -l | tr -d ' ')" "an empty fragments directory leaves no output file"
cp "$FX/fragments-rank/failures.json" "$work/fail/only/failures.json"
run_retro "$P_REAL" -- report --fragments "$work/fail/only"
t_assert_eq 0 "$RR_RC" "a directory with only failures.json succeeds: $RR_ERR"
MF="$(outd)/retro-metrics.json"
t_assert_eq 6 "$(jv "$MF" '[.fragments[] | select(. == "absent")] | length')" "the six other fragments are recorded as absent"
t_assert_eq present "$(jv "$MF" '.fragments["failures.json"]')" "failures.json is recorded as present"
t_assert_eq present "$(state_of "$(outd)/retro.md")" "retro.md is written when fragments are absent"
t_assert_contains "$(cat "$(outd)/retro.md")" "fragments absent: " "retro.md names the absent fragments"

t_assert_eq 1 "$(grep -c '^PYEOF' "$MODULE" || true)" "the report module holds one embedded Python block (executed by every report run above)"
t_assert_eq "" "$(grep -nE '^[[:space:]]*match [^=]*:[[:space:]]*$' "$MODULE" || true)" "static scan: the module has no match statement"
printf '    match value:\n' >"$work/planted-match.txt"
if grep -qE '^[[:space:]]*match [^=]*:[[:space:]]*$' "$work/planted-match.txt"; then
  t_assert_eq ok ok "negative control: the scan reports a planted match statement"
else
  t_assert_eq hit none "negative control: the scan reports a planted match statement"
fi
bad_imports="$(grep -E '^[[:space:]]*(import|from)[[:space:]]+[A-Za-z_]' "$MODULE" | grep -vE '^[[:space:]]*(import|from)[[:space:]]+(decimal|json|os|re|sys|datetime)([[:space:]]|\.|$)' || true)"
t_assert_eq "" "$bad_imports" "static scan: the module imports only the standard library"
t_assert_eq 2 "$(grep -c '^PYEOF' "$SELF" || true)" "this test holds two embedded Python blocks"
t_assert_eq "$(grep -c '^PYEOF' "$SELF" || true)" "$((ran_diff + ran_cite))" "every embedded Python block of this test was executed"

t_summary
