#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-retro and plugins/harness/lib/retro-common.sh. The entry runs from a
# scratch copy of the plugin tree with stub modules written here, so every Python block of the shared helper
# is executed and the test never depends on which real retro modules exist. Fixtures live under
# fixtures/retro/core; directories whose runtime name starts with a dot are stored as dot-* (the repository
# ignores .tasks/) and renamed after the copy. Secret-named files and FIFOs are created at runtime only.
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

FX="$here/fixtures/retro/core"
PLUG_SRC="$repo_root/plugins/harness"
GUARD="$PLUG_SRC/bin/harness-guard"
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

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT STUB_ORDER_LOG || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid

NOW_A=1797069600 # 2026-12-12T10:00:00Z
NOW_B=1797119999 # 2026-12-12T23:59:59Z
NOW_C=1797120000 # 2026-12-13T00:00:00Z

# ---------------------------------------------------------------- stubs

# write_stubs <lib-dir>: eight stub modules that call the shared Python helpers and print no file content.
write_stubs() {
  local d="$1"

  cat >"$d/retro-coverage.sh" <<'STUBEOF'
retro_collect_coverage() {
  local PY
  [ -z "${STUB_ORDER_LOG:-}" ] || echo coverage >>"$STUB_ORDER_LOG"
  IFS= read -r -d '' PY <<'PYEOF' || true
import time
out = sys.argv[1]
files = {}
skipped = {}
for label, root in roots_from_env():
    if not os.path.isdir(root):
        continue
    found, sk = walk(root)
    rows = []
    for rel, size in found:
        if rel == ".git" or rel.startswith(".git/") or "/.git/" in rel:
            continue
        fh = open_ro(os.path.join(root, rel))
        try:
            n = len(fh.read())
        finally:
            fh.close()
        rows.append([rel, size, n])
    files[label] = rows
    skipped[label] = sk
locale = {"lc_all": os.environ["LC_ALL"], "tz": os.environ["TZ"], "tzname": time.tzname[0]}
write_fragment(out, "coverage", {"files": files, "locale": locale, "skipped": skipped})
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF

  cat >"$d/retro-usage.sh" <<'STUBEOF'
retro_collect_usage() {
  local PY
  [ -z "${STUB_ORDER_LOG:-}" ] || echo usage >>"$STUB_ORDER_LOG"
  IFS= read -r -d '' PY <<'PYEOF' || true
out = sys.argv[1]
path = os.path.join(os.environ["HARNESS_RETRO_ROOT_PROJECTS"], "alpha", ".harness", "ledger.tsv")
text = read_text(path)
vals = []
for line in text.splitlines()[1:]:
    cols = line.split("\t")
    if len(cols) >= 2:
        vals.append(cols[1])
total, rejected = decimal_sum(vals)
write_fragment(out, "usage", {"rejected": rejected, "total": decimal_text(total)})
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF

  cat >"$d/retro-efficiency.sh" <<'STUBEOF'
retro_collect_efficiency() {
  local PY
  [ -z "${STUB_ORDER_LOG:-}" ] || echo efficiency >>"$STUB_ORDER_LOG"
  if [ ! -f "$1/usage.json" ]; then
    return 1
  fi
  IFS= read -r -d '' PY <<'PYEOF' || true
out = sys.argv[1]
fh = open_ro(os.path.join(out, "usage.json"))
try:
    usage = json.loads(fh.read().decode("utf-8"))
finally:
    fh.close()
write_fragment(out, "efficiency", {"based_on": usage["total"]})
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF

  cat >"$d/retro-quality.sh" <<'STUBEOF'
retro_collect_quality() {
  local PY
  [ -z "${STUB_ORDER_LOG:-}" ] || echo quality >>"$STUB_ORDER_LOG"
  IFS= read -r -d '' PY <<'PYEOF' || true
write_fragment(sys.argv[1], "quality", {"b": 1, "a": {"z": 1, "y": 2}})
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF

  cat >"$d/retro-permissions.sh" <<'STUBEOF'
retro_collect_permissions() {
  local PY
  [ -z "${STUB_ORDER_LOG:-}" ] || echo permissions >>"$STUB_ORDER_LOG"
  IFS= read -r -d '' PY <<'PYEOF' || true
write_fragment(sys.argv[1], "permissions", {"b": 1, "a": {"z": 1, "y": 2}})
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF

  cat >"$d/retro-failures.sh" <<'STUBEOF'
retro_collect_failures() {
  local PY
  [ -z "${STUB_ORDER_LOG:-}" ] || echo failures >>"$STUB_ORDER_LOG"
  IFS= read -r -d '' PY <<'PYEOF' || true
write_fragment(sys.argv[1], "failures", {"b": 1, "a": {"z": 1, "y": 2}, "evidence": short("x\x01y\t" + "z" * 200)})
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF

  cat >"$d/retro-git.sh" <<'STUBEOF'
retro_collect_git() {
  local PY
  [ -z "${STUB_ORDER_LOG:-}" ] || echo git >>"$STUB_ORDER_LOG"
  IFS= read -r -d '' PY <<'PYEOF' || true
base = os.environ["HARNESS_RETRO_ROOT_PROJECTS"]


def refused(repo, verb, *args):
    try:
        git_run(repo, verb, *args)
    except RetroRefused:
        return True
    return False


counts = {}
refusals = {}
for name in ("alpha", "beta"):
    repo = os.path.join(base, name)
    counts[name] = {
        "log": len(git_run(repo, "log", "--format=%H").splitlines()),
        "rev-list": len(git_run(repo, "rev-list", "--all").splitlines()),
        "show": len(git_run(repo, "show", "--stat", "--format=%s", "HEAD").splitlines()),
    }
    refusals[name] = {
        "status": refused(repo, "status"),
        "commit": refused(repo, "commit", "-m", "x"),
        "output": refused(repo, "log", "--output=x"),
    }
write_fragment(sys.argv[1], "git", {"counts": counts, "refusals": refusals})
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF

  cat >"$d/retro-report.sh" <<'STUBEOF'
retro_report() {
  local PY
  [ -z "${STUB_ORDER_LOG:-}" ] || echo report >>"$STUB_ORDER_LOG"
  IFS= read -r -d '' PY <<'PYEOF' || true
frag = sys.argv[1]
out = os.environ["HARNESS_RETRO_OUT"]
data = {}
for name in sorted(os.listdir(frag)):
    if not name.endswith(".json"):
        continue
    fh = open_ro(os.path.join(frag, name))
    try:
        data[name[:-5]] = json.loads(fh.read().decode("utf-8"))
    finally:
        fh.close()
write_json(os.path.join(out, "retro-metrics.json"), data)
lines = ["# Retro", ""] + ["- " + key for key in sorted(data)]
write_text(os.path.join(out, "retro.md"), "\n".join(lines) + "\n")
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF

  cat >"$d/retro-narrate.sh" <<'STUBEOF'
retro_narrate() {
  [ -z "${STUB_ORDER_LOG:-}" ] || echo narrate >>"$STUB_ORDER_LOG"
  echo "narrate-line"
}
STUBEOF
}

# ---------------------------------------------------------------- helpers

# build_home <dir>: copies the fixture home, renames dot-* directories, seeds two git repositories.
build_home() {
  local d="$1" p b
  mkdir -p "$d"
  cp -R "$FX/home/." "$d/"
  find "$d" -depth -name 'dot-*' | while IFS= read -r p; do
    b="${p##*/}"
    mv "$p" "${p%/*}/.${b#dot-}"
  done
  for p in alpha beta; do
    git -C "$d/Projects/$p" init -q
    git -C "$d/Projects/$p" add -A
    git -C "$d/Projects/$p" commit -q -m seed
  done
}

# seed_hh <dir>: a scratch HARNESS_HOME with the fixture state.
seed_hh() {
  mkdir -p "$1"
  cp -R "$FX/harness-home/." "$1/"
}

# make_plugin <dir> <yes|no>: scratch plugin tree; the second argument asks for the stub modules.
make_plugin() {
  local d="$1" stubs="$2" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$PLUG_SRC/bin/harness-retro" "$d/bin/harness-retro"
  for f in portable.sh capabilities.sh retro-common.sh retro-manifest.sh; do
    cp "$PLUG_SRC/lib/$f" "$d/lib/$f"
  done
  chmod +x "$d/bin/harness-retro"
  if [ "$stubs" = yes ]; then write_stubs "$d/lib"; fi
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

porcelain() {
  GIT_OPTIONAL_LOCKS=0 git -C "$1" status --porcelain
}

# tree_list <dir>: every entry below dir except .git, sorted.
tree_list() {
  find "$1" -path '*/.git' -prune -o -print | LC_ALL=C sort
}

state_of() {
  if [ -e "$1" ] || [ -L "$1" ]; then echo present; else echo absent; fi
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

# py_common <limit-secs> <python-text> [args...]: runs the text with the shared helper loaded.
cat >"$work/py-common.sh" <<'SNIPPET_EOF'
# shellcheck source=/dev/null
. "$1"
shift
retro_py "$@"
SNIPPET_EOF

py_common() {
  local lim="$1" txt="$2"
  shift 2
  h_timeout "$lim" "$BASH_BIN" "$work/py-common.sh" "$PLUG_SRC/lib/retro-common.sh" "$txt" "$@"
}

guard_py() {
  sed -n "/<<'PYEOF'/,/^PYEOF\$/p" "$GUARD" | sed '1d;$d'
}

# common_py <common.sh>: the shared Python text of a copy of the helper.
common_py() {
  # shellcheck source=/dev/null
  ( . "$1"; retro_common_py )
}

PAR_RC=0
# parity <guard-python-file> <common-python-file>: exit 0 equal, 1 difference, 3 missing node.
parity() {
  PAR_RC=0
  python3 -I - "$1" "$2" >"$work/parity.out" 2>"$work/parity.err" <<'PARITY_EOF' || PAR_RC=$?
import ast
import sys

VECTORS = [
    ("secrets/a.txt", True),
    ("x/.keys/k", True),
    ("/home/u/.ssh/config", True),
    (".aws/credentials", True),
    (".kube/config", True),
    (".gnupg/pubring", True),
    (".config/gh/hosts.yml", True),
    ("a/.env", True),
    ("a/.env.local", True),
    ("id_rsa", True),
    ("a/id_rsa.pub", True),
    ("cert.pem", True),
    ("KEY.PEM", True),
    ("a/b/store.jks", True),
    ("a/server.key", True),
    ("./secrets/../x", True),
    ("src/app.js", False),
    ("README.md", False),
    (".config/other/x", False),
    (".config", False),
    ("gh/hosts", False),
    ("environment.txt", False),
    ("a/keys/readme", False),
    ("ssh/config", False),
    ("x.pem.txt", False),
    ("", False),
    (None, False),
]
NAMES = ("SECRET_DIRS", "SECRET_EXT", "secret_path")


def load(path):
    with open(path, encoding="utf-8") as fh:
        tree = ast.parse(fh.read())
    nodes = {}
    for n in tree.body:
        if isinstance(n, ast.Assign):
            for t in n.targets:
                if isinstance(t, ast.Name) and t.id in ("SECRET_DIRS", "SECRET_EXT"):
                    nodes[t.id] = n
        elif isinstance(n, ast.FunctionDef) and n.name == "secret_path":
            nodes["secret_path"] = n
    return nodes


left = load(sys.argv[1])
right = load(sys.argv[2])
for label, nodes in (("guard", left), ("common", right)):
    for nm in NAMES:
        if nm not in nodes:
            sys.stderr.write("missing node %s in %s text\n" % (nm, label))
            sys.exit(3)
for nm in NAMES:
    if ast.dump(left[nm]) != ast.dump(right[nm]):
        sys.stderr.write("definition differs: %s\n" % nm)
        sys.exit(1)
fns = []
for nodes in (left, right):
    mod = ast.Module(body=[nodes[nm] for nm in NAMES], type_ignores=[])
    ns = {}
    exec(compile(mod, "<parity>", "exec"), ns)
    fns.append(ns["secret_path"])
bad = 0
for path, want in VECTORS:
    for idx, fn in enumerate(fns):
        if bool(fn(path)) != want:
            sys.stderr.write("vector %r: definition %d says %r, expected %r\n" % (path, idx, bool(fn(path)), want))
            bad += 1
if bad:
    sys.exit(1)
PARITY_EOF
}

# ---------------------------------------------------------------- scratch plugin trees

P_STUB="$work/plug"
P_BARE="$work/bare"
make_plugin "$P_STUB" yes
make_plugin "$P_BARE" no
T_HOME="$work/home0"
T_HH="$work/hh0"
mkdir -p "$T_HOME" "$T_HH"

# ---------------------------------------------------------------- usage and exit codes

usage_case() { # <label> <args...>
  local label="$1"
  shift
  run_retro "$P_STUB" -- "$@"
  t_assert_eq 2 "$RR_RC" "usage exit code: $label"
}
usage_case "no argument"
usage_case "bogus" bogus
usage_case "replay" replay
usage_case "collect alone" collect
usage_case "collect without out" collect coverage
usage_case "collect unknown collector" collect nosuch --out "$work/d-usage"
usage_case "report alone" report
usage_case "run with extra argument" run extra
run_retro "$P_STUB" HARNESS_FAKE_NOW=abc -- run
t_assert_eq 2 "$RR_RC" "usage exit code: bad HARNESS_FAKE_NOW"
t_assert_eq absent "$(state_of "$T_HH/retro")" "bad clock creates nothing"

run_retro "$P_STUB" -- --help
t_assert_eq 0 "$RR_RC" "help exits 0"
for needle in 'collect <collector> --out <dir>' 'report --fragments <dir>' 'run' 'narrate' 'Exit codes'; do
  t_assert_contains "$RR_OUT" "$needle" "help text mentions $needle"
done
t_assert_contains "$(sed -n '1,30p' "$PLUG_SRC/bin/harness-retro")" 'Exit codes:' "entry header documents the exit codes"

# ---------------------------------------------------------------- missing module (bare tree, no stubs)

T_HOME="$work/home6"
T_HH="$work/hh6"
mkdir -p "$T_HOME" "$T_HH"
miss_case() { # <label> <args...>
  local label="$1" before after
  shift
  before="$(find "$T_HH" | LC_ALL=C sort)"
  run_retro "$P_BARE" -- "$@"
  after="$(find "$T_HH" | LC_ALL=C sort)"
  t_assert_eq 1 "$RR_RC" "missing module exit code: $label"
  t_assert_contains "$RR_ERR" "not built" "missing module message: $label"
  t_assert_eq "$before" "$after" "missing module writes nothing under the data dir: $label"
  t_assert_eq absent "$(state_of "$T_HH/retro")" "missing module creates no retro directory: $label"
  t_assert_eq absent "$(state_of "$work/d-miss")" "missing module creates no output directory: $label"
}
miss_case "collect" collect coverage --out "$work/d-miss"
miss_case "report" report --fragments "$work/d-miss"
miss_case "narrate" narrate
miss_case "run" run

P_NOQ="$work/plug-noquality"
make_plugin "$P_NOQ" yes
rm -f "$P_NOQ/lib/retro-quality.sh"
run_retro "$P_NOQ" -- run
t_assert_eq 1 "$RR_RC" "run without the quality module exits 1"
t_assert_contains "$RR_ERR" "quality" "message names the missing quality module"
t_assert_eq absent "$(state_of "$T_HH/retro")" "all modules are checked before anything is created"

# ---------------------------------------------------------------- roots unchanged

T_HOME="$work/home7"
T_HH="$work/hh7"
build_home "$T_HOME"
seed_hh "$T_HH"
snap_before="$(snapshot "$T_HOME" "$T_HH")"
por_alpha_before="$(porcelain "$T_HOME/Projects/alpha")"
por_beta_before="$(porcelain "$T_HOME/Projects/beta")"
run_retro "$P_STUB" -- run
t_assert_eq 0 "$RR_RC" "run over the fixture home exits 0: $RR_ERR"
snap_after="$(snapshot "$T_HOME" "$T_HH")"
por_alpha_after="$(porcelain "$T_HOME/Projects/alpha")"
por_beta_after="$(porcelain "$T_HOME/Projects/beta")"
t_assert_eq "$snap_before" "$snap_after" "scanned roots are byte-identical after a run"
t_assert_eq "" "$por_alpha_before" "alpha repository is clean before"
t_assert_eq "" "$por_alpha_after" "alpha repository is clean after"
t_assert_eq "" "$por_beta_before" "beta repository is clean before"
t_assert_eq "" "$por_beta_after" "beta repository is clean after"
t_assert_eq present "$(state_of "$T_HH/retro/2026-12-12/retro.md")" "the run produced a report"
t_assert_eq 0 "$(printf '%s\n' "$snap_before" | grep -c 'retro/2026' || true)" "snapshot skips the retro output"
t_assert_contains "$snap_before" "/Projects/alpha/src/main.txt" "snapshot lists fixture files (negative control: the comparison can see them)"

# ---------------------------------------------------------------- no network, no model call

T_HOME="$work/home8"
T_HH="$work/hh8"
build_home "$T_HOME"
seed_hh "$T_HH"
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
run_retro "$P_STUB" PATH="$work/bin:$PATH" http_proxy="http://127.0.0.1:$port" https_proxy="http://127.0.0.1:$port" \
  HTTP_PROXY="http://127.0.0.1:$port" HTTPS_PROXY="http://127.0.0.1:$port" -- run
t_assert_eq 0 "$RR_RC" "run with stubbed network tools exits 0: $RR_ERR"
if [ -s "$work/stub.log" ]; then
  t_assert_eq "" "$(cat "$work/stub.log")" "a network or model tool was called"
else
  t_assert_eq ok ok "no network or model tool was called"
fi

NET_RE='curl|wget|socket|urllib|http\.client|requests|ftplib|smtplib|telnetlib|xmlrpc|import ssl|(^|[^A-Za-z0-9_])ssl\.|(^|[^A-Za-z0-9_])nc([^A-Za-z0-9_]|$)'
CLAUDE_RE='(^|[;&|(`])[[:space:]]*claude([[:space:]]|$)'
scan_out="$(grep -nE "$NET_RE" "$PLUG_SRC/bin/harness-retro" "$PLUG_SRC/lib/retro-common.sh" || true)"
t_assert_eq "" "$scan_out" "static scan: no network tool or module in the entry and the helper"
scan_out="$(grep -nE "$CLAUDE_RE" "$PLUG_SRC/bin/harness-retro" "$PLUG_SRC/lib/retro-common.sh" || true)"
t_assert_eq "" "$scan_out" "static scan: claude is never invoked"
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

# ---------------------------------------------------------------- secret FIFOs and regular secret files

SEC_ENV=".env"
SEC_RSA="id_rsa"
SEC_KEYS=".keys"
T_HOME="$work/home9"
T_HH="$work/hh9"
build_home "$T_HOME"
seed_hh "$T_HH"
mkfifo "$T_HOME/Projects/alpha/$SEC_ENV" "$T_HOME/Projects/alpha/$SEC_RSA"
mkdir "$T_HOME/Projects/alpha/$SEC_KEYS"
mkfifo "$T_HOME/Projects/alpha/$SEC_KEYS/token"
mkfifo "$T_HOME/.gradle/$SEC_ENV"
mkfifo "$T_HOME/Projects/alpha/notes.pipe"
RR_LIMIT=30 run_retro "$P_STUB" -- run
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "run over FIFOs finished"
fi
t_assert_eq 0 "$RR_RC" "run over FIFOs exits 0: $RR_ERR"
out9="$T_HH/retro/2026-12-12"
for needle in CANARY_ALPHA_SRC_41d2 CANARY_ALPHA_TASK_77be CANARY_ALPHA_NIGHT_08c1 CANARY_BETA_SRC_5a90 \
  CANARY_PLAIN_DATA_e3b7 CANARY_CLAUDE_SESSION_2c64 CANARY_GRADLE_LOG_b81f "$SEC_ENV" "$SEC_RSA" "$SEC_KEYS" token; do
  t_assert_eq 0 "$(leak_count "$T_HH/retro" "$needle")" "FIFO run: [$needle] absent from retro.md, metrics and fragments"
  t_assert_not_contains "$RR_OUT" "$needle" "FIFO run: [$needle] absent from stdout"
  t_assert_not_contains "$RR_ERR" "$needle" "FIFO run: [$needle] absent from stderr"
done
cov9="$out9/fragments/coverage.json"
t_assert_eq 1 "$(pyjson "$cov9" 'd["skipped"]["projects"]')" "non-secret FIFO counted as skipped"
t_assert_eq 0 "$(pyjson "$cov9" 'd["skipped"]["gradle"]')" "secret FIFO under .gradle is filtered, not counted"
t_assert_eq False "$(pyjson "$cov9" 'any(r[0].endswith("notes.pipe") for rows in d["files"].values() for r in rows)')" "FIFO never listed as a file"

# direct helper checks: open_ro refuses both FIFOs within the time limit
fifo_res="$(py_common 20 'res = []
for p in sys.argv[1:]:
    try:
        open_ro(p)
        res.append("opened")
    except RetroRefused:
        res.append("refused")
print(",".join(res))' "$T_HOME/Projects/alpha/$SEC_ENV" "$T_HOME/Projects/alpha/notes.pipe" || echo "failed")"
t_assert_eq "refused,refused" "$fifo_res" "open_ro refuses the secret FIFO and the non-secret FIFO"

# second scenario: regular secret files
T_HOME="$work/home9b"
T_HH="$work/hh9b"
build_home "$T_HOME"
seed_hh "$T_HH"
mkdir -p "$T_HOME/Projects/alpha/$SEC_KEYS" "$T_HOME/Projects/alpha/.config/gh"
printf '%s\n' SECRET_CANARY_REGULAR >"$T_HOME/Projects/alpha/$SEC_ENV"
printf '%s\n' SECRET_CANARY_REGULAR >"$T_HOME/Projects/alpha/$SEC_RSA"
printf '%s\n' SECRET_CANARY_REGULAR >"$T_HOME/Projects/alpha/$SEC_KEYS/token"
printf '%s\n' SECRET_CANARY_REGULAR >"$T_HOME/.gradle/server.pem"
printf '%s\n' SECRET_CANARY_REGULAR >"$T_HOME/Projects/alpha/.config/gh/hosts.yml"
run_retro "$P_STUB" -- run
t_assert_eq 0 "$RR_RC" "run over regular secret files exits 0: $RR_ERR"
t_assert_eq 0 "$(leak_count "$T_HH/retro" SECRET_CANARY_REGULAR)" "regular secret content absent from every output file"
t_assert_not_contains "$RR_OUT" SECRET_CANARY_REGULAR "regular secret content absent from stdout"
t_assert_not_contains "$RR_ERR" SECRET_CANARY_REGULAR "regular secret content absent from stderr"
cov9b="$T_HH/retro/2026-12-12/fragments/coverage.json"
cov_text="$(cat "$cov9b")"
for needle in "$SEC_ENV" "$SEC_RSA" "$SEC_KEYS" token server.pem hosts.yml .config; do
  t_assert_not_contains "$cov_text" "$needle" "coverage fragment omits [$needle]"
done
t_assert_contains "$cov_text" '"alpha/README.md"' "coverage fragment lists README.md"
t_assert_contains "$cov_text" '"alpha/src/main.txt"' "coverage fragment lists src/main.txt"
for needle in .config hosts.yml server.pem; do
  t_assert_eq 0 "$(leak_count "$T_HH/retro" "$needle")" "no output file mentions [$needle]"
  t_assert_not_contains "$RR_OUT$RR_ERR" "$needle" "console output omits [$needle]"
done

walk_res="$(py_common 20 'files, sk = walk(sys.argv[1])
bad = [r for r, s in files if r.startswith(".config/gh") or r.endswith("hosts.yml")]
keep = [r for r, s in files if r in ("README.md", "src/main.txt")]
try:
    walk(os.path.join(sys.argv[1], ".config", "gh"))
    refused = "walked"
except RetroRefused:
    refused = "refused"
print(len(bad), len(keep), refused)' "$T_HOME/Projects/alpha" || echo "failed")"
t_assert_eq "0 2 refused" "$walk_res" "walk drops .config/gh entries and refuses a secret root"

# ---------------------------------------------------------------- secret list parity with the guard

guard_file="$work/guard-py.txt"
common_file="$work/common-py.txt"
guard_py >"$guard_file"
common_py "$PLUG_SRC/lib/retro-common.sh" >"$common_file"
t_assert_eq present "$([ -s "$guard_file" ] && echo present || echo absent)" "guard Python text extracted through the PYEOF delimiter"
parity "$guard_file" "$common_file"
t_assert_eq 0 "$PAR_RC" "secret list parity with the guard: $(cat "$work/parity.err")"

: >"$work/empty-py.txt"
parity "$work/empty-py.txt" "$common_file"
t_assert_eq 3 "$PAR_RC" "parity helper exits 3 when a node is missing"

sed 's/"\.gnupg"/"\.gnupg", "extra"/' "$PLUG_SRC/lib/retro-common.sh" >"$work/common-extra.sh"
sed 's/segs\[k + 1\] == "gh"/segs[k + 1] == "gx"/' "$PLUG_SRC/lib/retro-common.sh" >"$work/common-gx.sh"
for plant in extra gx; do
  cmp_rc=0
  cmp -s "$PLUG_SRC/lib/retro-common.sh" "$work/common-$plant.sh" || cmp_rc=$?
  t_assert_eq 1 "$cmp_rc" "plant [$plant] changed the helper copy"
  common_py "$work/common-$plant.sh" >"$work/common-$plant-py.txt"
  parity "$guard_file" "$work/common-$plant-py.txt"
  t_assert_eq 1 "$PAR_RC" "parity helper reports a difference for plant [$plant]"
  t_assert_not_contains "$(cat "$work/parity.err")" Traceback "parity helper stays clean for plant [$plant]"
done

# ---------------------------------------------------------------- dated output and refusal

T_HOME="$work/home11"
build_home "$T_HOME"
have_jq=0
if command -v jq >/dev/null 2>&1; then have_jq=1; fi
date_case() { # <epoch> <expected-date> <hh-name>
  T_HH="$work/$3"
  seed_hh "$T_HH"
  run_retro "$P_STUB" HARNESS_FAKE_NOW="$1" TZ=Pacific/Kiritimati LC_ALL=en_US.UTF-8 -- run
  t_assert_eq 0 "$RR_RC" "dated run $1 exits 0: $RR_ERR"
  t_assert_eq present "$(state_of "$T_HH/retro/$2/retro.md")" "retro.md for $1 sits under $2"
  t_assert_eq present "$(state_of "$T_HH/retro/$2/retro-metrics.json")" "retro-metrics.json for $1 sits under $2"
  if [ "$have_jq" -eq 1 ]; then
    t_assert_eq 0 "$(jq empty "$T_HH/retro/$2/retro-metrics.json" >/dev/null 2>&1 && echo 0 || echo 1)" "retro-metrics.json for $1 is valid JSON"
  else
    echo "DEFERRED (tool-absent:jq): jq empty $T_HH/retro/$2/retro-metrics.json"
    t_assert_eq "jq available" "jq absent" "jq validates retro-metrics.json"
  fi
}
date_case "$NOW_A" 2026-12-12 hh11a
date_case "$NOW_B" 2026-12-12 hh11b
date_case "$NOW_C" 2026-12-13 hh11c
t_assert_eq absent "$(state_of "$work/hh11b/retro/2026-12-13")" "last second of the day stays on the same date"

# refusal_case <label> <repo-dir> <hh-path> [args...]: exit 1, refusal text, nothing written below repo-dir.
refusal_case() {
  local label="$1" repo="$2" hh="$3" before after
  shift 3
  T_HH="$hh"
  before="$(tree_list "$repo")"
  if [ $# -eq 0 ]; then set -- run; fi
  run_retro "$P_STUB" -- "$@"
  after="$(tree_list "$repo")"
  t_assert_eq 1 "$RR_RC" "refusal exit code: $label"
  t_assert_contains "$RR_ERR" "refus" "refusal message: $label"
  t_assert_eq "$before" "$after" "refusal leaves the tree unchanged: $label"
  t_assert_eq "" "$(find "$repo" -path '*/.git' -prune -o -name retro -print)" "no retro directory created: $label"
}
refusal_case "inside a fixture git repository" "$T_HOME/Projects/alpha" "$T_HOME/Projects/alpha/hh"
mkdir -p "$work/repo2"
git -C "$work/repo2" init -q
refusal_case "inside a fresh repository" "$work/repo2" "$work/repo2/hh"
ln -s "$work/repo2/hh" "$work/link"
refusal_case "through a symbolic link" "$work/repo2" "$work/link"
refusal_case "inside a project root without a repository" "$T_HOME/Projects/plain" "$T_HOME/Projects/plain/hh"
refusal_case "inside the gradle root" "$T_HOME/.gradle" "$T_HOME/.gradle/hh"
mkdir -p "$work/fakegit"
printf 'gitdir: nowhere\n' >"$work/fakegit/.git"
refusal_case "below an unreadable git marker" "$work/fakegit" "$work/fakegit/hh"
mkdir -p "$work/fr-refuse"
refusal_case "report inside a repository" "$work/repo2" "$work/repo2/hh" report --fragments "$work/fr-refuse"
refusal_case "narrate inside a repository" "$work/repo2" "$work/repo2/hh" narrate

# ---------------------------------------------------------------- dispatch and order

T_HOME="$work/home12"
T_HH="$work/hh12"
build_home "$T_HOME"
seed_hh "$T_HH"
order="$work/order.log"
: >"$order"
run_retro "$P_STUB" STUB_ORDER_LOG="$order" -- run
t_assert_eq 0 "$RR_RC" "run with stubs exits 0: $RR_ERR"
t_assert_eq "coverage usage failures quality git permissions efficiency report" "$(tr '\n' ' ' <"$order" | sed 's/ $//')" "run calls the modules in the fixed order and never narrate"
fr12="$T_HH/retro/2026-12-12/fragments"
for c in coverage usage failures quality git permissions efficiency; do
  t_assert_eq present "$(state_of "$fr12/$c.json")" "fragment $c.json written"
done
t_assert_eq '{"a":{"y":2,"z":1},"b":1}' "$(cat "$fr12/quality.json")" "quality fragment has sorted keys"
for f in "$fr12"/*.json; do
  ends="$(python3 -I -c 'import sys
data = open(sys.argv[1], "rb").read()
print(data.endswith(b"\n") and not data.endswith(b"\n\n"))' "$f")"
  t_assert_eq True "$ends" "fragment ends with exactly one newline: ${f##*/}"
done
t_assert_eq "" "$(find "$T_HH" -name '*.tmp' -print)" "no temporary file left in the output tree"
t_assert_eq "0 0" "$(pyjson "$fr12/git.json" 'sum(1 for n in d["counts"] for v in d["counts"][n].values() if v == 0), sum(1 for n in d["refusals"] for v in d["refusals"][n].values() if not v)' | tr -d '(),')" "git wrapper accepted log, rev-list and show and refused status, commit and --output"

for needle in '"usage":' '"coverage":'; do
  t_assert_contains "$(cat "$T_HH/retro/2026-12-12/retro-metrics.json")" "$needle" "metrics hold the collector key $needle"
done

: >"$order"
run_retro "$P_STUB" STUB_ORDER_LOG="$order" -- collect coverage --out "$work/c12"
t_assert_eq 0 "$RR_RC" "collect coverage exits 0: $RR_ERR"
t_assert_eq present "$(state_of "$work/c12/coverage.json")" "collect writes <collector>.json"
t_assert_eq "coverage" "$(tr '\n' ' ' <"$order" | sed 's/ $//')" "collect calls only its own module"
run_retro "$P_STUB" -- collect quality --out "$work/c12"
t_assert_eq 0 "$RR_RC" "collect quality exits 0: $RR_ERR"

T_HH="$work/hh12b"
seed_hh "$T_HH"
run_retro "$P_STUB" -- report --fragments "$work/c12"
t_assert_eq 0 "$RR_RC" "report exits 0: $RR_ERR"
t_assert_eq present "$(state_of "$T_HH/retro/2026-12-12/retro.md")" "report writes retro.md"
t_assert_eq present "$(state_of "$T_HH/retro/2026-12-12/retro-metrics.json")" "report writes retro-metrics.json"
t_assert_contains "$(cat "$T_HH/retro/2026-12-12/retro-metrics.json")" '"quality":' "report merged the quality fragment"
t_assert_contains "$(cat "$T_HH/retro/2026-12-12/retro-metrics.json")" '"coverage":' "report merged the coverage fragment"
run_retro "$P_STUB" -- report --fragments "$work/no-such-fragments"
t_assert_eq 1 "$RR_RC" "report on a missing fragments directory exits 1"

: >"$order"
run_retro "$P_STUB" STUB_ORDER_LOG="$order" -- narrate
t_assert_eq 0 "$RR_RC" "narrate exits 0: $RR_ERR"
t_assert_contains "$RR_OUT" "narrate-line" "narrate prints its line"
t_assert_eq "narrate" "$(tr '\n' ' ' <"$order" | sed 's/ $//')" "narrate calls only the narrate module"

mkdir -p "$work/e12"
run_retro "$P_STUB" -- collect efficiency --out "$work/e12"
t_assert_eq 1 "$RR_RC" "a module that returns non-zero makes the entry exit 1"
t_assert_contains "$RR_ERR" "failed" "failed module is named on stderr"

# ---------------------------------------------------------------- embedded Python executed

t_assert_contains "$(cat "$fr12/usage.json")" '"total":"1.767639679999999998"' "decimal total of the fixture ledger"
frac_total() { # <decimal strings...>: independent total through fractions
  python3 -I -c 'import sys
from fractions import Fraction
q = sum(Fraction(a) for a in sys.argv[1:])
n = int(q * 10**18)
print("%d.%018d" % divmod(n, 10**18))' "$@"
}
t_assert_eq "1.767639679999999998" "$(frac_total 0.017639679999999998 0.5 1.25)" "independent total of the fixture rows"

T_HOME="$work/home13"
T_HH="$work/hh13"
build_home "$T_HOME"
seed_hh "$T_HH"
printf 'run-card\t0.000000000000000002\nrun-card\tn/a\nrun-card\t1e3\nrun-card\t-1\n' >>"$T_HOME/Projects/alpha/.harness/ledger.tsv"
run_retro "$P_STUB" -- run
t_assert_eq 0 "$RR_RC" "run with planted ledger rows exits 0: $RR_ERR"
use13="$T_HH/retro/2026-12-12/fragments/usage.json"
t_assert_eq "$(frac_total 0.017639679999999998 0.5 1.25 0.000000000000000002)" "$(pyjson "$use13" 'd["total"]')" "decimal total with the planted row"
t_assert_eq "1.767639680000000000" "$(pyjson "$use13" 'd["total"]')" "decimal total keeps eighteen places"
t_assert_eq 3 "$(pyjson "$use13" 'd["rejected"]')" "invalid ledger tokens are rejected and counted"

fail13="$T_HH/retro/2026-12-12/fragments/failures.json"
t_assert_eq 160 "$(pyjson "$fail13" 'len(d["evidence"])')" "evidence is capped at 160 characters"
t_assert_eq True "$(pyjson "$fail13" 'all(ord(c) >= 32 for c in d["evidence"])')" "evidence holds no control character"
t_assert_eq True "$(pyjson "$fail13" 'd["evidence"].startswith("x y ")')" "control characters became spaces in the evidence"

cov13a="$work/cov13a.json"
cp "$T_HH/retro/2026-12-12/fragments/coverage.json" "$cov13a"
run_retro "$P_STUB" -- run
t_assert_eq 0 "$RR_RC" "second run over the same data dir exits 0: $RR_ERR"
cmp_rc=0
cmp -s "$cov13a" "$T_HH/retro/2026-12-12/fragments/coverage.json" || cmp_rc=$?
t_assert_eq 0 "$cmp_rc" "second run does not read the first run output"
t_assert_eq False "$(pyjson "$cov13a" 'any(r[0].startswith("retro/") for rows in d["files"].values() for r in rows)')" "coverage lists no path below retro/"
t_assert_eq True "$(pyjson "$cov13a" 'any(r[0] == "state/marker.txt" for r in d["files"]["harness"])')" "harness root files are listed"
t_assert_eq True "$(pyjson "$cov13a" 'any(r[0] == "alpha/.tasks/job-a/task.md" for r in d["files"]["projects"])')" "dot directories are renamed and walked"
t_assert_eq True "$(pyjson "$cov13a" 'd["files"]["projects"] == sorted(d["files"]["projects"])')" "listing is sorted"

# git verbs seen through a shim first on PATH
mkdir -p "$work/shim"
real_git="$(command -v git)"
cat >"$work/shim/git" <<'SHIM_EOF'
#!/bin/sh
printf '%s %s\n' "$GIT_OPTIONAL_LOCKS" "$*" >>"$GIT_SHIM_LOG"
exec "$REAL_GIT" "$@"
SHIM_EOF
chmod +x "$work/shim/git"
: >"$work/git.log"
T_HH="$work/hh13b"
seed_hh "$T_HH"
run_retro "$P_STUB" PATH="$work/shim:$PATH" GIT_SHIM_LOG="$work/git.log" REAL_GIT="$real_git" -- run
t_assert_eq 0 "$RR_RC" "run through the git shim exits 0: $RR_ERR"
shim_res="$(python3 -I -c 'import sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
verbs = set()
bad = 0
for ln in lines:
    if not ln.startswith("0 "):
        bad += 1
    if any(w in ln for w in ("status", "commit", "--output")):
        bad += 1
    toks = ln.split(" ")[1:]
    i = 0
    while i < len(toks):
        if toks[i] == "--no-pager":
            i += 1
        elif toks[i] in ("-c", "-C"):
            i += 2
        else:
            break
    verbs.add(toks[i] if i < len(toks) else "")
print(bad, ",".join(sorted(verbs)))' "$work/git.log")"
t_assert_eq "0 log,rev-list,rev-parse,show" "$shim_res" "git sees only log, rev-list, show and rev-parse with optional locks off"

# ---------------------------------------------------------------- determinism

T_HOME="$work/home14"
build_home "$T_HOME"
T_HH="$work/hh14a"
seed_hh "$T_HH"
run_retro "$P_STUB" -- run
t_assert_eq 0 "$RR_RC" "determinism run one exits 0: $RR_ERR"
T_HH="$work/hh14b"
seed_hh "$T_HH"
run_retro "$P_STUB" -- run
t_assert_eq 0 "$RR_RC" "determinism run two exits 0: $RR_ERR"
T_HH="$work/hh14c"
seed_hh "$T_HH"
run_retro "$P_STUB" LC_ALL=en_US.UTF-8 TZ=Pacific/Kiritimati -- run
t_assert_eq 0 "$RR_RC" "determinism run three exits 0: $RR_ERR"
for n in b c; do
  cmp_rc=0
  cmp -s "$work/hh14a/retro/2026-12-12/retro-metrics.json" "$work/hh14$n/retro/2026-12-12/retro-metrics.json" || cmp_rc=$?
  t_assert_eq 0 "$cmp_rc" "retro-metrics.json is byte-identical (run $n)"
done
cov14="$work/hh14c/retro/2026-12-12/fragments/coverage.json"
t_assert_contains "$(cat "$cov14")" '"lc_all":"C"' "modules see LC_ALL=C"
t_assert_contains "$(cat "$cov14")" '"tz":"UTC"' "modules see TZ=UTC"
t_assert_contains "$(cat "$cov14")" '"tzname":"UTC"' "the Python child runs in UTC"

# ---------------------------------------------------------------- absent tool

mkdir -p "$work/nopy" "$work/nogit"
for t in bash dirname basename cat mkdir pwd uname date sed grep tr head env; do
  src="$(command -v "$t" || true)"
  [ -n "$src" ] || continue
  ln -sf "$src" "$work/nopy/$t"
  ln -sf "$src" "$work/nogit/$t"
done
ln -sf "$(command -v git)" "$work/nopy/git"
ln -sf "$(command -v python3)" "$work/nogit/python3"
T_HOME="$work/home15"
T_HH="$work/hh15"
mkdir -p "$T_HOME" "$T_HH"
run_retro "$P_STUB" PATH="$work/nopy" -- run
if [ "$RR_RC" -eq 0 ]; then
  t_assert_eq nonzero 0 "run without python3 never exits 0"
else
  t_assert_eq ok ok "run without python3 never exits 0"
fi
t_assert_contains "$RR_OUT" "DEFERRED (tool-absent:python3): " "absent python3 is reported as deferred"
t_assert_eq "" "$(find "$T_HH" -mindepth 1 -print)" "absent python3 writes nothing under the data dir"
run_retro "$P_STUB" PATH="$work/nogit" -- run
if [ "$RR_RC" -eq 0 ]; then
  t_assert_eq nonzero 0 "run without git never exits 0"
else
  t_assert_eq ok ok "run without git never exits 0"
fi
t_assert_contains "$RR_OUT" "DEFERRED (tool-absent:git): " "absent git is reported as deferred"
t_assert_eq "" "$(find "$T_HH" -mindepth 1 -print)" "absent git writes nothing under the data dir"

t_summary
