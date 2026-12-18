#!/usr/bin/env bash
# Tests for the manifest module of plugins/harness/bin/harness-retro (plugins/harness/lib/retro-manifest.sh):
# the input-manifest.jsonl written by `run` and the `compare` subcommand. The real entry, the real shared helper
# and the real manifest module run from a scratch copy of the plugin tree; the seven collectors and the report are
# small stub modules written here, so the test never depends on which other retro modules exist and both embedded
# Python blocks of the manifest module are executed by the runs below. Fixtures live under fixtures/retro/manifest;
# directories whose runtime name starts with a dot are stored as dot-* and renamed after the copy. FIFOs, secret
# names and hostile names (a tab, a newline) are created at runtime only. Every run of the tool goes through
# h_timeout; a FIFO opened by mistake would otherwise hang the suite.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/retro-common.sh"

FX="$here/fixtures/retro/manifest"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-manifest.sh"
ENTRY="$PLUG_SRC/bin/harness-retro"
SELF="$here/test-retro-manifest.sh"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"

tool_missing=0
for tool in mkfifo python3 git touch cmp; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT HARNESS_RETRO_PRICES PYTHONHASHSEED || true
export TZ=UTC
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid

NOW_A=1797069600 # 2026-12-12T10:00:00Z
DATE=2026-12-12
FIXED_NS=1577836800000000000 # 2020-01-01T00:00:00Z in nanoseconds
CANARY=CANARY_MANIFEST_SECRET_6e1d

# ---------------------------------------------------------------- helpers

# copy_reversed <src> <dst>: copies a tree creating the entries in reverse name order.
copy_reversed() {
  local src="$1" dst="$2" e i items=()
  mkdir -p "$dst"
  for e in "$src"/* "$src"/.[!.]*; do
    if [ -e "$e" ] || [ -L "$e" ]; then items+=("$e"); fi
  done
  i=${#items[@]}
  while [ "$i" -gt 0 ]; do
    i=$((i - 1))
    e="${items[$i]}"
    if [ -d "$e" ]; then
      copy_reversed "$e" "$dst/${e##*/}"
    else
      cp "$e" "$dst/${e##*/}"
    fi
  done
}

# normalize <dir>: every entry gets the same modification time (2020-01-01T00:00:00Z).
normalize() {
  find "$1" -exec touch -t 202001010000 {} +
}

# build_home <dir> [reverse]: copies the fixture home, renames dot-* directories, fixes every mtime.
build_home() {
  local d="$1" mode="${2:-plain}" p b
  mkdir -p "$d"
  if [ "$mode" = reverse ]; then
    copy_reversed "$FX/home" "$d"
  else
    cp -R "$FX/home/." "$d/"
  fi
  find "$d" -depth -name 'dot-*' | while IFS= read -r p; do
    b="${p##*/}"
    mv "$p" "${p%/*}/.${b#dot-}"
  done
  normalize "$d"
}

# seed_hh <dir>: a scratch HARNESS_HOME with the fixture state.
seed_hh() {
  mkdir -p "$1"
  cp -R "$FX/harness-home/." "$1/"
  normalize "$1"
}

# write_stubs <lib-dir>: seven collector stubs and a report stub; the stubs print no file content.
write_stubs() {
  local d="$1" name
  for name in coverage usage failures quality git permissions efficiency; do
    sed "s/@NAME@/$name/g" >"$d/retro-$name.sh" <<'STUBEOF'
retro_collect_@NAME@() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
out = sys.argv[1]
counts = {}
for label, root in roots_from_env():
    if os.path.isdir(root):
        files, _skipped = walk(root)
        counts[label] = len(files)
write_fragment(out, "@NAME@", {"files": counts})
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF
  done
  cat >"$d/retro-report.sh" <<'STUBEOF'
retro_report() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
frag = sys.argv[1]
out = os.environ["HARNESS_RETRO_OUT"]
fh = open_ro(os.path.join(frag, "coverage.json"))
try:
    cov = json.loads(fh.read().decode("utf-8"))
finally:
    fh.close()
files = cov["files"]
total = sum(files.values())
write_json(os.path.join(out, "retro-metrics.json"), {"files": files, "total": total})
write_text(os.path.join(out, "retro.md"), "# Retro\n\ntotal files: %d\n" % total)
PYEOF
  retro_py "$PY" "$1"
}
STUBEOF
}

# make_plugin <dir> [nomanifest]: scratch plugin tree with the real entry, helper and manifest module.
make_plugin() {
  local d="$1" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$ENTRY" "$d/bin/harness-retro"
  for f in portable.sh capabilities.sh retro-common.sh; do
    cp "$PLUG_SRC/lib/$f" "$d/lib/$f"
  done
  if [ "${2:-}" != nomanifest ]; then
    cp "$MODULE" "$d/lib/retro-manifest.sh"
  fi
  chmod +x "$d/bin/harness-retro"
  write_stubs "$d/lib"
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

# new_world <name> [reverse]: a fresh scratch HOME and HARNESS_HOME named after the scenario.
new_world() {
  T_HOME="$work/home-$1"
  T_HH="$work/hh-$1"
  build_home "$T_HOME" "${2:-plain}"
  seed_hh "$T_HH"
}

# first_line <text>: the first line of a text.
first_line() {
  printf '%s\n' "${1%%$'\n'*}"
}

# count_lines <text> <prefix>: number of lines of the text that start with the prefix.
count_lines() {
  printf '%s\n' "$1" | grep -c -F -e "$2" || true
}

# first_run <label> [VAR=value ...]: run 1 of a pair; keeps a copy of the output directory next to it.
first_run() {
  local label="$1"
  shift
  run_retro "$P" "$@" -- run
  t_assert_eq 0 "$RR_RC" "$label: run 1 exits 0: $RR_ERR"
  cp -R "$T_HH/retro/$DATE" "$T_HH/retro/$DATE-run1"
}

# rerun_compare <label> [VAR=value ...]: run 2 on the same home, then compare the saved run 1 with it.
rerun_compare() {
  local label="$1"
  shift
  run_retro "$P" "$@" -- run
  t_assert_eq 0 "$RR_RC" "$label: run 2 exits 0: $RR_ERR"
  run_retro "$P" -- compare "$T_HH/retro/$DATE-run1" "$T_HH/retro/$DATE"
}

# manifest_check <file>: "ok <rows>" when every line is a four-element JSON list and the file ends in one newline.
manifest_check() {
  python3 -I -c 'import json, sys
with open(sys.argv[1], "rb") as fh:
    data = fh.read()
text = data.decode("ascii")
ok = text == "" or (text.endswith("\n") and not text.endswith("\n\n"))
rows = text.split("\n")[:-1] if text else []
for line in rows:
    row = json.loads(line)
    if not (isinstance(row, list) and len(row) == 4):
        ok = False
print("ok" if ok else "bad", len(rows))' "$1"
}

# secret_rows <manifest>: the number of rows whose relative path is a secret path (shared secret_path).
secret_rows() {
  retro_py 'n = 0
with open(sys.argv[1], encoding="utf-8") as fh:
    for line in fh.read().split("\n"):
        if line:
            row = json.loads(line)
            if secret_path(row[1]):
                n += 1
print(n)' "$1"
}

# plant_total <metrics file>: adds one to the total value in place.
plant_total() {
  python3 -I -c 'import re, sys
path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    text = fh.read()
new, n = re.subn(r"(total.:)([0-9]+)", lambda m: m.group(1) + str(int(m.group(2)) + 1), text, count=1)
if n != 1:
    sys.exit(3)
with open(path, "w", encoding="utf-8", newline="") as fh:
    fh.write(new)' "$1"
}

rows_of() {
  wc -l <"$1" | tr -d ' '
}

# hits_f / hits_e <pattern> <file>: number of lines matching a fixed string / an extended regular expression.
hits_f() {
  grep -c -F -e "$1" "$2" || true
}
hits_e() {
  grep -c -E -e "$1" "$2" || true
}

P="$work/plug"
make_plugin "$P"
P_NOMAN="$work/plug-nomanifest"
make_plugin "$P_NOMAN" nomanifest

# oracle for the number of listed files: regular files of the fixtures, counted without the module
n_fx="$(find "$FX/home" "$FX/harness-home" -type f | wc -l | tr -d ' ')"
t_assert_eq 9 "$n_fx" "oracle: the fixture tree holds nine regular files"

# ---------------------------------------------------------------- S1: two runs, byte-identical manifests, equal

new_world s1
run_retro "$P" -- run
t_assert_eq 0 "$RR_RC" "S1: run 1 exits 0: $RR_ERR"
OUT1="$T_HH/retro/$DATE"
cp -R "$T_HH/retro/2026-12-12" "$T_HH/retro/2026-12-12-run1"
run_retro "$P" -- run
t_assert_eq 0 "$RR_RC" "S1: run 2 exits 0: $RR_ERR"
M1="$T_HH/retro/2026-12-12-run1/input-manifest.jsonl"
M2="$OUT1/input-manifest.jsonl"
t_assert_eq present "$(state_of "$M1")" "S1: run 1 holds input-manifest.jsonl"
t_assert_eq present "$(state_of "$M2")" "S1: run 2 holds input-manifest.jsonl"
t_assert_eq present "$(state_of "$OUT1/retro.md")" "S1: retro.md sits next to the manifest"
t_assert_eq present "$(state_of "$OUT1/fragments")" "S1: fragments sits next to the manifest"
t_assert_eq present "$(state_of "$OUT1/retro-metrics.json")" "S1: retro-metrics.json sits next to the manifest"
if cmp -s "$M1" "$M2"; then
  t_assert_eq ok ok "S1: the two manifests are byte-identical"
else
  t_assert_eq identical different "S1: the two manifests are byte-identical"
fi
t_assert_eq "$n_fx" "$(rows_of "$M2")" "S1: the manifest holds one row per fixture file (oracle count)"
t_assert_eq "ok $n_fx" "$(manifest_check "$M2")" "S1: every line is a four-element JSON list and the file ends in one newline"
t_assert_eq 0 "$(count_lines "$(cat "$M2")" '["prices"')" "S1: no prices row (variable unset)"
t_assert_eq 0 "$(count_lines "$(cat "$M2")" '["fragments"')" "S1: no fragments row (no verdict file)"
t_assert_eq 0 "$(count_lines "$(cat "$M2")" '["harness","retro/')" "S1: neither run 1's output nor its copy enters the manifest"
t_assert_eq 1 "$(count_lines "$(cat "$M2")" '["harness","state/ledger.tsv"')" "S1: the harness-home file is listed once"
if LC_ALL=C sort "$M2" | cmp -s - "$M2"; then
  t_assert_eq ok ok "S1: the manifest is sorted bytewise (LC_ALL=C sort equals the file)"
else
  t_assert_eq sorted unsorted "S1: the manifest is sorted bytewise (LC_ALL=C sort equals the file)"
fi
t_assert_eq 0 "$(hits_f "$work" "$M2")" "S1: no absolute scratch path in the manifest"
t_assert_eq 0 "$(hits_f "$T_HOME" "$M2")" "S1: no home path in the manifest"
readme_size="$(wc -c <"$FX/home/Projects/alpha/README.md" | tr -d ' ')"
if grep -qxF -e "[\"projects\",\"alpha/README.md\",$readme_size,$FIXED_NS]" "$M2"; then
  t_assert_eq ok ok "S1: the README row holds label, relative path, size from wc -c and the fixed mtime"
else
  t_assert_eq "row present" "row absent" "S1: the README row holds label, relative path, size from wc -c and the fixed mtime"
fi
for pair in 'claude:.claude/projects' 'gradle:.gradle' 'android:.android' 'xcode:Xcode'; do
  t_assert_eq 1 "$(count_lines "$(cat "$M2")" "[\"${pair%%:*}\",")" "S1: exactly one row for the ${pair%%:*} root"
done
t_assert_eq 4 "$(count_lines "$(cat "$M2")" '["projects",')" "S1: four rows for the projects root"
t_assert_contains "$(cat "$M2")" '"alpha/docs/space name.txt"' "S1: a name with a space is listed verbatim"
t_assert_contains "$(cat "$OUT1/retro-metrics.json")" "\"total\":$n_fx" "S1: the stub report counts the same files as the oracle"

run_retro "$P" -- compare "$T_HH/retro/2026-12-12-run1" "$T_HH/retro/2026-12-12"
t_assert_eq 0 "$RR_RC" "S1: compare of two identical runs exits 0: $RR_ERR"
case "$(first_line "$RR_OUT")" in
  equal:*) t_assert_eq ok ok "S1: compare prints an equal verdict first" ;;
  *) t_assert_eq "equal:" "$(first_line "$RR_OUT")" "S1: compare prints an equal verdict first" ;;
esac
run_retro "$P" -- compare "$OUT1" "$OUT1"
t_assert_eq 0 "$RR_RC" "S1: compare of a run directory with itself exits 0: $RR_ERR"
t_assert_contains "$(first_line "$RR_OUT")" "equal:" "S1: compare of a directory with itself says equal"
cp -R "$OUT1" "$work/runA"

# ---------------------------------------------------------------- S2: one touched file is named

new_world s2
first_run S2
TZ=UTC touch -t 202006150000 "$T_HOME/Projects/alpha/README.md"
rerun_compare S2
t_assert_eq 1 "$RR_RC" "S2: compare after a touched input exits 1"
t_assert_eq "no verdict: input manifests differ" "$(first_line "$RR_OUT")" "S2: the first line is the no-verdict line"
t_assert_contains "$RR_OUT" "changed: projects/alpha/README.md" "S2: the touched file is named with its root label"
t_assert_eq 1 "$(count_lines "$RR_OUT" 'changed:')" "S2: exactly one changed line"
t_assert_not_contains "$RR_OUT" "equal:" "S2: no equal verdict"
t_assert_not_contains "$RR_OUT" "metrics differ" "S2: no metrics verdict"
t_assert_not_contains "$RR_OUT$RR_ERR" "Traceback" "S2: no traceback"

# a new file between the runs
new_world s2new
first_run "S2 new file"
printf 'new\n' >"$T_HOME/Projects/alpha/new.txt"
rerun_compare "S2 new file"
t_assert_eq 1 "$RR_RC" "S2 new file: compare exits 1"
t_assert_eq "no verdict: input manifests differ" "$(first_line "$RR_OUT")" "S2 new file: no-verdict line"
t_assert_contains "$RR_OUT" "only-in-B: projects/alpha/new.txt" "S2 new file: the new file is only in B"
t_assert_eq 0 "$(count_lines "$RR_OUT" 'changed:')" "S2 new file: no changed line"

# a deleted file between the runs
new_world s2del
first_run "S2 deleted file"
rm "$T_HOME/Projects/beta/notes.txt"
rerun_compare "S2 deleted file"
t_assert_eq 1 "$RR_RC" "S2 deleted file: compare exits 1"
t_assert_contains "$RR_OUT" "only-in-A: projects/beta/notes.txt" "S2 deleted file: the removed file is only in A"
t_assert_not_contains "$RR_OUT" "only-in-B" "S2 deleted file: nothing is only in B"

# hostile names: one JSON line per row
new_world s2host
touch "$T_HOME/Projects/alpha/$(printf 'tab\there.txt')" "$T_HOME/Projects/alpha/$(printf 'nl\nhere.txt')"
run_retro "$P" -- run
t_assert_eq 0 "$RR_RC" "S2 hostile names: run exits 0: $RR_ERR"
MH="$T_HH/retro/$DATE/input-manifest.jsonl"
t_assert_eq "$((n_fx + 2))" "$(rows_of "$MH")" "S2 hostile names: the line count equals the row count"
t_assert_eq "ok $((n_fx + 2))" "$(manifest_check "$MH")" "S2 hostile names: every line is one JSON list"
t_assert_eq 1 "$(hits_f 'alpha/tab\there.txt' "$MH")" "S2 hostile names: the tab is escaped inside one line"
t_assert_eq 1 "$(hits_f 'alpha/nl\nhere.txt' "$MH")" "S2 hostile names: the newline is escaped inside one line"

# ---------------------------------------------------------------- S3: one metrics number changed

cp -R "$work/runA" "$work/runC"
cp -R "$work/runA" "$work/runA2"
plant_total "$work/runC/retro-metrics.json"
if cmp -s "$work/runA/retro-metrics.json" "$work/runC/retro-metrics.json"; then
  t_assert_eq differ same "S3: the planted copy differs from the original"
else
  t_assert_eq ok ok "S3: the planted copy differs from the original"
fi
t_assert_eq "$(( $(wc -c <"$work/runA/retro-metrics.json" | tr -d ' ') + 1 ))" "$(wc -c <"$work/runC/retro-metrics.json" | tr -d ' ')" "S3: the planted edit changes the total from 9 to 10 and nothing else"
cmp -s "$work/runA/input-manifest.jsonl" "$work/runC/input-manifest.jsonl" && same_manifest=same || same_manifest=differ
t_assert_eq same "$same_manifest" "S3: the manifests of the two copies stay identical"
run_retro "$P" -- compare "$work/runA" "$work/runC"
t_assert_eq 1 "$RR_RC" "S3: compare after a changed metrics number exits 1"
case "$(first_line "$RR_OUT")" in
  "metrics differ:"*) t_assert_eq ok ok "S3: the first line starts with metrics differ:" ;;
  *) t_assert_eq "metrics differ:" "$(first_line "$RR_OUT")" "S3: the first line starts with metrics differ:" ;;
esac
t_assert_contains "$RR_OUT" "differs: retro-metrics.json" "S3: the metrics file is named"
t_assert_not_contains "$RR_OUT" "equal:" "S3: no equal verdict"
t_assert_not_contains "$RR_OUT" "changed:" "S3: no input is blamed"
# negative control: an untouched copy is equal
run_retro "$P" -- compare "$work/runA" "$work/runA2"
t_assert_eq 0 "$RR_RC" "S3 negative control: an untouched copy compares equal: $RR_ERR"
t_assert_contains "$(first_line "$RR_OUT")" "equal:" "S3 negative control: the verdict is equal"

# ---------------------------------------------------------------- S4: secret FIFOs and regular secret files

SEC_ENV=".env"
SEC_RSA="id_rsa"
SEC_KEYS=".keys"
new_world s4
mkfifo "$T_HOME/Projects/alpha/$SEC_ENV" "$T_HOME/Projects/alpha/$SEC_RSA"
mkdir "$T_HOME/Projects/alpha/$SEC_KEYS"
mkfifo "$T_HOME/Projects/alpha/$SEC_KEYS/token"
mkfifo "$T_HOME/.gradle/$SEC_ENV"
mkfifo "$T_HOME/Projects/alpha/notes.pipe"
RR_LIMIT=30 run_retro "$P" -- run
if [ "$RR_RC" = 124 ]; then
  t_assert_eq "within the 30 second time limit" "time limit hit" "S4: run over FIFOs finished"
fi
t_assert_eq 0 "$RR_RC" "S4: run over FIFOs exits 0: $RR_ERR"
M4="$T_HH/retro/$DATE/input-manifest.jsonl"
t_assert_eq "ok $n_fx" "$(manifest_check "$M4")" "S4: the manifest still holds only the fixture files"
for needle in "$SEC_ENV" "$SEC_RSA" "$SEC_KEYS" token notes.pipe; do
  t_assert_eq 0 "$(hits_f "$needle" "$M4")" "S4: no row mentions [$needle]"
done
t_assert_eq 0 "$(secret_rows "$M4")" "S4: shared secret_path is true for no row"
printf '%s\n' '["projects",".env",1,2]' '["projects","alpha/ok.txt",1,2]' >"$work/planted-manifest.jsonl"
t_assert_eq 1 "$(secret_rows "$work/planted-manifest.jsonl")" "S4 negative control: the secret_path count sees a planted secret row"

new_world s4b
mkdir -p "$T_HOME/Projects/alpha/$SEC_KEYS" "$T_HOME/Projects/alpha/.config/gh"
for f in "$T_HOME/Projects/alpha/$SEC_ENV" "$T_HOME/Projects/alpha/$SEC_RSA" "$T_HOME/Projects/alpha/$SEC_KEYS/token" \
  "$T_HOME/Projects/alpha/.config/gh/hosts.yml" "$T_HOME/Projects/alpha/server.pem" "$T_HOME/.gradle/server.pem"; do
  printf '%s\n' "$CANARY" >"$f"
done
run_retro "$P" -- run
t_assert_eq 0 "$RR_RC" "S4: run over regular secret files exits 0: $RR_ERR"
M4B="$T_HH/retro/$DATE/input-manifest.jsonl"
t_assert_eq 0 "$(secret_rows "$M4B")" "S4: shared secret_path is true for no row of the regular-file run"
t_assert_eq "ok $n_fx" "$(manifest_check "$M4B")" "S4: the regular-file run lists only the fixture files"
t_assert_eq 0 "$(leak_count "$T_HH/retro" "$CANARY")" "S4: the canary is in no output file"
t_assert_not_contains "$RR_OUT" "$CANARY" "S4: the canary is not on stdout"
t_assert_not_contains "$RR_ERR" "$CANARY" "S4: the canary is not on stderr"
for needle in "$SEC_ENV" "$SEC_RSA" "$SEC_KEYS" token server.pem hosts.yml .config; do
  t_assert_eq 0 "$(hits_f "$needle" "$M4B")" "S4: no row mentions [$needle] in the regular-file run"
done
t_assert_eq 1 "$(hits_f '"alpha/README.md"' "$M4B")" "S4: the non-secret README row is still present"
mkdir -p "$work/leakctl"
printf '%s\n' "$CANARY" >"$work/leakctl/f.txt"
t_assert_eq 1 "$(leak_count "$work/leakctl" "$CANARY")" "S4 negative control: the leak count sees a planted canary"

# ---------------------------------------------------------------- S8: the two explicit inputs

printf '{"price":"benign"}\n' >"$work/prices.json"
new_world s8a
first_run "S8 prices" HARNESS_RETRO_PRICES="$work/prices.json"
MP1="$T_HH/retro/$DATE-run1/input-manifest.jsonl"
t_assert_eq 1 "$(count_lines "$(cat "$MP1")" '["prices",')" "S8 prices: exactly one prices row"
t_assert_eq 1 "$(hits_f "$work/prices.json" "$MP1")" "S8 prices: the row names the value verbatim"
TZ=UTC touch -t 202006150000 "$work/prices.json"
rerun_compare "S8 prices" HARNESS_RETRO_PRICES="$work/prices.json"
t_assert_eq 1 "$RR_RC" "S8 prices: compare after a touched price file exits 1"
case "$(first_line "$RR_OUT")" in
  "no verdict:"*) t_assert_eq ok ok "S8 prices: the first line is a no-verdict line" ;;
  *) t_assert_eq "no verdict:" "$(first_line "$RR_OUT")" "S8 prices: the first line is a no-verdict line" ;;
esac
t_assert_contains "$RR_OUT" "changed: prices/" "S8 prices: the price row is reported as changed"
t_assert_contains "$RR_OUT" "$work/prices.json" "S8 prices: the price path is named"
t_assert_not_contains "$RR_OUT" "equal:" "S8 prices: no equal verdict"
t_assert_not_contains "$RR_OUT" "metrics differ" "S8 prices: no metrics verdict"
t_assert_eq 1 "$(count_lines "$(cat "$T_HH/retro/$DATE/input-manifest.jsonl")" '["prices",')" "S8 prices: run 2 holds exactly one prices row"
# negative control: an unchanged price file between two further runs is equal
cp -R "$T_HH/retro/$DATE" "$T_HH/retro/$DATE-run2"
run_retro "$P" HARNESS_RETRO_PRICES="$work/prices.json" -- run
t_assert_eq 0 "$RR_RC" "S8 prices: run 3 exits 0: $RR_ERR"
run_retro "$P" -- compare "$T_HH/retro/$DATE-run2" "$T_HH/retro/$DATE"
t_assert_eq 0 "$RR_RC" "S8 prices negative control: an unchanged price file compares equal: $RR_ERR"
t_assert_contains "$(first_line "$RR_OUT")" "equal:" "S8 prices negative control: the verdict is equal"

new_world s8b
first_run "S8 verdicts"
printf '{}\n' >"$T_HH/retro/$DATE/fragments/replay-verdicts.json"
rerun_compare "S8 verdicts"
t_assert_eq 1 "$RR_RC" "S8 verdicts: compare after a new verdict file exits 1"
t_assert_eq "no verdict: input manifests differ" "$(first_line "$RR_OUT")" "S8 verdicts: the first line is the no-verdict line"
t_assert_contains "$RR_OUT" "only-in-B: fragments/replay-verdicts.json" "S8 verdicts: the verdict file is only in B"
t_assert_eq 1 "$(count_lines "$(cat "$T_HH/retro/$DATE/input-manifest.jsonl")" '["fragments","replay-verdicts.json"')" "S8 verdicts: run 2 holds one fragments row"
cp -R "$T_HH/retro/$DATE" "$T_HH/retro/$DATE-run2"
TZ=UTC touch -t 202006150000 "$T_HH/retro/$DATE/fragments/replay-verdicts.json"
run_retro "$P" -- run
t_assert_eq 0 "$RR_RC" "S8 verdicts: run 3 exits 0: $RR_ERR"
run_retro "$P" -- compare "$T_HH/retro/$DATE-run2" "$T_HH/retro/$DATE"
t_assert_eq 1 "$RR_RC" "S8 verdicts: compare after a touched verdict file exits 1"
t_assert_contains "$RR_OUT" "changed: fragments/replay-verdicts.json" "S8 verdicts: the touched verdict file is reported as changed"
t_assert_not_contains "$RR_OUT" "equal:" "S8 verdicts: no equal verdict"

# not listed, no hang: a secret-named price file, a FIFO, a missing path, the variable unset
printf '%s\n' "$CANARY" >"$work/prices.pem"
mkfifo "$work/prices.fifo"
for pcase in pem fifo missing unset; do
  new_world "s8c-$pcase"
  case "$pcase" in
    pem) RR_LIMIT=30 run_retro "$P" HARNESS_RETRO_PRICES="$work/prices.pem" -- run ;;
    fifo) RR_LIMIT=30 run_retro "$P" HARNESS_RETRO_PRICES="$work/prices.fifo" -- run ;;
    missing) RR_LIMIT=30 run_retro "$P" HARNESS_RETRO_PRICES="$work/prices-missing.json" -- run ;;
    unset) RR_LIMIT=30 run_retro "$P" -- run ;;
  esac
  if [ "$RR_RC" = 124 ]; then
    t_assert_eq "within the 30 second time limit" "time limit hit" "S8 prices $pcase: run finished"
  fi
  t_assert_eq 0 "$RR_RC" "S8 prices $pcase: run exits 0: $RR_ERR"
  MC="$T_HH/retro/$DATE/input-manifest.jsonl"
  t_assert_eq 0 "$(count_lines "$(cat "$MC")" '["prices"')" "S8 prices $pcase: no prices row"
  t_assert_eq 0 "$(leak_count "$T_HH/retro" "$CANARY")" "S8 prices $pcase: the canary is in no output file"
  t_assert_not_contains "$RR_OUT" "$CANARY" "S8 prices $pcase: the canary is not on stdout"
  t_assert_not_contains "$RR_ERR" "$CANARY" "S8 prices $pcase: the canary is not on stderr"
done

# a verdict path that is a directory or a FIFO is not listed either
for fcase in dir fifo; do
  new_world "s8d-$fcase"
  mkdir -p "$T_HH/retro/$DATE/fragments"
  if [ "$fcase" = dir ]; then
    mkdir "$T_HH/retro/$DATE/fragments/replay-verdicts.json"
  else
    mkfifo "$T_HH/retro/$DATE/fragments/replay-verdicts.json"
  fi
  RR_LIMIT=30 run_retro "$P" -- run
  if [ "$RR_RC" = 124 ]; then
    t_assert_eq "within the 30 second time limit" "time limit hit" "S8 verdicts $fcase: run finished"
  fi
  t_assert_eq 0 "$RR_RC" "S8 verdicts $fcase: run exits 0: $RR_ERR"
  t_assert_eq 0 "$(count_lines "$(cat "$T_HH/retro/$DATE/input-manifest.jsonl")" '["fragments"')" "S8 verdicts $fcase: no fragments row"
done

# ---------------------------------------------------------------- S5: usage and failures

run_retro "$P" -- compare
t_assert_eq 2 "$RR_RC" "S5: compare with no argument exits 2"
t_assert_contains "$RR_ERR" "usage:" "S5: compare with no argument prints usage on stderr"
run_retro "$P" -- compare "$work/runA"
t_assert_eq 2 "$RR_RC" "S5: compare with one argument exits 2"
t_assert_contains "$RR_ERR" "usage:" "S5: compare with one argument prints usage on stderr"
run_retro "$P" -- compare "$work/runA" "$work/runA2" "$work/runC"
t_assert_eq 2 "$RR_RC" "S5: compare with three arguments exits 2"
t_assert_contains "$RR_ERR" "usage:" "S5: compare with three arguments prints usage on stderr"

run_retro "$P" -- compare "$work/no-such-run" "$work/runA"
t_assert_eq 1 "$RR_RC" "S5: a missing run directory exits 1"
t_assert_contains "$RR_ERR" "retro-manifest:" "S5: a missing run directory is reported by the module"
t_assert_not_contains "$RR_ERR$RR_OUT" "Traceback" "S5: a missing run directory gives no traceback"

mkdir "$work/empty-run"
run_retro "$P" -- compare "$work/empty-run" "$work/runA"
t_assert_eq 1 "$RR_RC" "S5: a directory without a manifest exits 1"
t_assert_contains "$RR_ERR" "retro-manifest:" "S5: a directory without a manifest is reported by the module"
t_assert_contains "$RR_ERR" "input-manifest.jsonl" "S5: the missing manifest is named"
t_assert_not_contains "$RR_ERR$RR_OUT" "Traceback" "S5: a directory without a manifest gives no traceback"

mkdir "$work/nometrics-run"
cp "$work/runA/input-manifest.jsonl" "$work/nometrics-run/input-manifest.jsonl"
run_retro "$P" -- compare "$work/runA" "$work/nometrics-run"
t_assert_eq 1 "$RR_RC" "S5: a directory without retro-metrics.json exits 1"
t_assert_contains "$RR_ERR" "retro-manifest:" "S5: a directory without retro-metrics.json is reported by the module"
t_assert_contains "$RR_ERR" "retro-metrics.json" "S5: the missing metrics file is named"
t_assert_not_contains "$RR_ERR$RR_OUT" "Traceback" "S5: a directory without retro-metrics.json gives no traceback"

cp -R "$work/runA" "$work/run-badjson"
printf 'this is not json\n' >"$work/run-badjson/input-manifest.jsonl"
run_retro "$P" -- compare "$work/runA" "$work/run-badjson"
t_assert_eq 1 "$RR_RC" "S5: a manifest line that is not JSON exits 1"
t_assert_contains "$RR_ERR" "retro-manifest:" "S5: a manifest line that is not JSON is reported by the module"
t_assert_not_contains "$RR_ERR$RR_OUT" "Traceback" "S5: a manifest line that is not JSON gives no traceback"
t_assert_not_contains "$RR_OUT" "equal:" "S5: a malformed manifest gives no equal verdict"
cp -R "$work/runA" "$work/run-badshape"
printf '["projects","a.txt",1]\n' >"$work/run-badshape/input-manifest.jsonl"
run_retro "$P" -- compare "$work/runA" "$work/run-badshape"
t_assert_eq 1 "$RR_RC" "S5: a manifest row with three elements exits 1"
t_assert_contains "$RR_ERR" "retro-manifest:" "S5: a manifest row with three elements is reported by the module"
t_assert_not_contains "$RR_ERR$RR_OUT" "Traceback" "S5: a manifest row with three elements gives no traceback"

# a plugin tree without the manifest module
new_world s5nomod
run_retro "$P_NOMAN" -- run
t_assert_eq 1 "$RR_RC" "S5: run without the manifest module exits 1"
t_assert_contains "$RR_ERR" "not built" "S5: run without the manifest module says not built"
t_assert_eq absent "$(state_of "$T_HH/retro")" "S5: run without the manifest module creates no retro directory"
run_retro "$P_NOMAN" -- compare "$work/runA" "$work/runA2"
t_assert_eq 1 "$RR_RC" "S5: compare without the manifest module exits 1"
t_assert_contains "$RR_ERR" "not built" "S5: compare without the manifest module says not built"

# the output directory check of the manifest writer (direct call of the function)
rc=0
direct_err="$(
  # shellcheck source=/dev/null
  . "$MODULE"
  retro_manifest "$work/no-such-out-dir" 2>&1 >/dev/null
)" || rc=$?
t_assert_eq 1 "$rc" "S5: retro_manifest on a missing output directory returns 1"
t_assert_contains "$direct_err" "retro-manifest: output directory missing" "S5: retro_manifest names the missing output directory"
t_assert_not_contains "$direct_err" "Traceback" "S5: retro_manifest on a missing output directory gives no traceback"

# ---------------------------------------------------------------- S6: perturbations of the manifest

t_assert_eq 1 "$(hits_f 'export LC_ALL=C TZ=UTC' "$ENTRY")" "S6: the entry exports LC_ALL=C and TZ=UTC"
new_world base
run_retro "$P" -- run
t_assert_eq 0 "$RR_RC" "S6: baseline run exits 0: $RR_ERR"
M_BASE="$T_HH/retro/$DATE/input-manifest.jsonl"
new_world rev reverse
run_retro "$P" -- run
t_assert_eq 0 "$RR_RC" "S6: reversed creation order: run exits 0: $RR_ERR"
M_REV="$T_HH/retro/$DATE/input-manifest.jsonl"
new_world loc
run_retro "$P" LC_ALL=en_US.UTF-8 TZ=Pacific/Kiritimati PYTHONHASHSEED=1 -- run
t_assert_eq 0 "$RR_RC" "S6: LC_ALL, TZ and PYTHONHASHSEED=1: run exits 0: $RR_ERR"
M_LOC="$T_HH/retro/$DATE/input-manifest.jsonl"
new_world seed0
run_retro "$P" PYTHONHASHSEED=0 -- run
t_assert_eq 0 "$RR_RC" "S6: PYTHONHASHSEED=0: run exits 0: $RR_ERR"
M_SEED0="$T_HH/retro/$DATE/input-manifest.jsonl"
for pair in "rev:$M_REV:reversed creation order" "loc:$M_LOC:LC_ALL, TZ and PYTHONHASHSEED=1" "seed0:$M_SEED0:PYTHONHASHSEED=0"; do
  rest="${pair#*:}"
  mfile="${rest%%:*}"
  what="${rest#*:}"
  if cmp -s "$M_BASE" "$mfile"; then
    t_assert_eq ok ok "S6: the manifest is byte-identical to the baseline under $what"
  else
    t_assert_eq identical different "S6: the manifest is byte-identical to the baseline under $what"
  fi
done
t_assert_eq "ok $n_fx" "$(manifest_check "$M_BASE")" "S6: the baseline manifest is not empty"
# negative control: the byte comparison can fail
printf 'x\n' >"$work/perturb-ctl.jsonl"
if cmp -s "$M_BASE" "$work/perturb-ctl.jsonl"; then
  t_assert_eq different same "S6 negative control: the byte comparison sees a different file"
else
  t_assert_eq ok ok "S6 negative control: the byte comparison sees a different file"
fi

# ---------------------------------------------------------------- S7: no network, no model call

new_world s7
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
run_retro "$P" PATH="$work/bin:$PATH" http_proxy="http://127.0.0.1:$port" https_proxy="http://127.0.0.1:$port" \
  HTTP_PROXY="http://127.0.0.1:$port" HTTPS_PROXY="http://127.0.0.1:$port" -- run
t_assert_eq 0 "$RR_RC" "S7: run with stubbed network tools exits 0: $RR_ERR"
cp -R "$T_HH/retro/$DATE" "$T_HH/retro/$DATE-run1"
run_retro "$P" PATH="$work/bin:$PATH" http_proxy="http://127.0.0.1:$port" https_proxy="http://127.0.0.1:$port" \
  HTTP_PROXY="http://127.0.0.1:$port" HTTPS_PROXY="http://127.0.0.1:$port" -- compare "$T_HH/retro/$DATE-run1" "$T_HH/retro/$DATE"
t_assert_eq 0 "$RR_RC" "S7: compare with stubbed network tools exits 0: $RR_ERR"
if [ -s "$work/stub.log" ]; then
  t_assert_eq "" "$(cat "$work/stub.log")" "S7: a network or model tool was called"
else
  t_assert_eq ok ok "S7: no network or model tool was called"
fi
NET_RE='curl|wget|socket|urllib|http\.client|requests|ftplib|smtplib|telnetlib|xmlrpc|import ssl|(^|[^A-Za-z0-9_])ssl\.|(^|[^A-Za-z0-9_])nc([^A-Za-z0-9_]|$)'
CLAUDE_RE='(^|[;&|(`])[[:space:]]*claude([[:space:]]|$)'
t_assert_eq 0 "$(hits_e "$NET_RE" "$MODULE")" "S7: static scan: no network tool or module in the manifest module"
t_assert_eq 0 "$(hits_e "$CLAUDE_RE" "$MODULE")" "S7: static scan: claude is never invoked by the manifest module"
printf 'import urllib.request\n' >"$work/planted-net.txt"
t_assert_eq 1 "$(hits_e "$NET_RE" "$work/planted-net.txt")" "S7 negative control: the scan reports a planted network import"
printf 'x; claude -p hi\n' >"$work/planted-claude.txt"
t_assert_eq 1 "$(hits_e "$CLAUDE_RE" "$work/planted-claude.txt")" "S7 negative control: the scan reports a planted claude call"

# ---------------------------------------------------------------- static scans of the module and this test

t_assert_eq 1 "$(grep -c '^retro_manifest() {' "$MODULE" || true)" "static scan: one retro_manifest definition"
t_assert_eq 1 "$(grep -c '^retro_compare() {' "$MODULE" || true)" "static scan: one retro_compare definition"
t_assert_eq 2 "$(grep -c "<<'PYEOF'" "$MODULE" || true)" "static scan: exactly two embedded Python blocks (both executed above)"
printf "  IFS= read -r -d '' PY <<'PYEOF' || true\n" >"$work/planted-block.txt"
t_assert_eq 1 "$(grep -c "<<'PYEOF'" "$work/planted-block.txt" || true)" "negative control: the block count sees a planted block"

for pat in removeprefix removesuffix 'shell=True' os.system 'eval(' 'exec(' zstd '|='; do
  t_assert_eq 0 "$(hits_f "$pat" "$MODULE")" "static scan: no [$pat] in the module"
  printf 'x %s y\n' "$pat" >"$work/planted-pat.txt"
  t_assert_eq 1 "$(hits_f "$pat" "$work/planted-pat.txt")" "negative control: the scan reports a planted [$pat]"
done

MATCH_RE='^[[:space:]]*match [^=]*:[[:space:]]*$'
t_assert_eq 0 "$(hits_e "$MATCH_RE" "$MODULE")" "static scan: no match statement in the module"
printf '    match value:\n' >"$work/planted-match.txt"
t_assert_eq 1 "$(hits_e "$MATCH_RE" "$work/planted-match.txt")" "negative control: the scan reports a planted match statement"

IMPORT_RE='^[[:space:]]*(import|from)[[:space:]]+[A-Za-z_]'
t_assert_eq 0 "$(hits_e "$IMPORT_RE" "$MODULE")" "static scan: no import line in the module"
printf '    import os\n' >"$work/planted-import.txt"
t_assert_eq 1 "$(hits_e "$IMPORT_RE" "$work/planted-import.txt")" "negative control: the scan reports a planted import line"

# python3 outside a comment line: the module runs Python only through retro_py
t_assert_eq 0 "$(grep -vE '^[[:space:]]*#' "$MODULE" | grep -c 'python3 ' || true)" "static scan: no python3 call outside a comment in the module"
printf '    python3 -c x\n' >"$work/planted-py.txt"
t_assert_eq 1 "$(grep -vE '^[[:space:]]*#' "$work/planted-py.txt" | grep -c 'python3 ' || true)" "negative control: the scan reports a planted python3 call"
printf '# python3 note\n' >"$work/planted-pycomment.txt"
t_assert_eq 0 "$(grep -vE '^[[:space:]]*#' "$work/planted-pycomment.txt" | grep -c 'python3 ' || true)" "negative control: a comment line is not reported"

# English only: the test file holds no byte outside printable ASCII and whitespace
t_assert_eq 0 "$(LC_ALL=C grep -c '[^ -~[:space:]]' "$SELF" || true)" "static scan: this test file is ASCII only"
printf 'caf\303\251\n' >"$work/planted-nonascii.txt"
t_assert_eq 1 "$(LC_ALL=C grep -c '[^ -~[:space:]]' "$work/planted-nonascii.txt" || true)" "negative control: the ASCII scan reports a planted non-ASCII byte"

# no task-id marker in the module, the entry, this test and the fixtures (the pattern is built from two parts)
m1='HRN'
m2='-[0-9]+'
t_assert_eq 0 "$(hits_e "$m1$m2" "$MODULE")" "static scan: no task-id marker in the manifest module"
t_assert_eq 0 "$(hits_e "$m1$m2" "$ENTRY")" "static scan: no task-id marker in the entry"
t_assert_eq 0 "$(hits_e "$m1$m2" "$SELF")" "static scan: no task-id marker in this test"
t_assert_eq "" "$(grep -rlE -e "$m1$m2" "$FX" || true)" "static scan: no task-id marker below the fixtures directory"
printf 'x %s-123 y\n' "$m1" >"$work/planted-marker.txt"
t_assert_eq 1 "$(hits_e "$m1$m2" "$work/planted-marker.txt")" "negative control: the marker scan reports a planted marker"
mkdir -p "$work/planted-fx"
cp "$work/planted-marker.txt" "$work/planted-fx/f.json"
t_assert_eq 1 "$(grep -rlE -e "$m1$m2" "$work/planted-fx" | wc -l | tr -d ' ')" "negative control: the recursive marker scan reports a planted marker"

t_summary
