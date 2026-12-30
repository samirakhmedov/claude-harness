#!/usr/bin/env bash
# Test of bin/harness-direction: registration, usage errors, module dispatch, the python3 floor and applicable.
# Behaviour cases run on scratch copies of the plugin without lib/direction-*.sh, so real modules never change them.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
# shellcheck disable=SC1091
. "$here/fixtures/direction/kit/kit.sh"

unset HARNESS_DIRECTION_SELF_ROOT
kit_repo
# The real interpreter, resolved before any python3 stub goes on PATH.
real_py="$(command -v python3)"

# ---- Scratch plugin copies, captured output, scratch tree
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
io="$w/io"
mkdir -p "$io"
plug="$w/plug"
plug2="$w/plug2"
for p in "$plug" "$plug2"; do
  mkdir -p "$p/bin" "$p/lib"
  cp -p "$root/plugins/harness/bin/harness-direction" "$p/bin/"
  for f in "$root"/plugins/harness/lib/*.sh; do
    case "${f##*/}" in
      direction-*.sh) continue ;;
    esac
    cp -p "$f" "$p/lib/"
  done
done
entry="$plug/bin/harness-direction"
entry2="$plug2/bin/harness-direction"
tree="$KIT_REPO/tree dir"
mkdir -p "$tree"

# run_entry <PATH value> <entry> [args...]: sets RC, OUT and ERR.
run_entry() {
  local path="$1" script="$2"
  shift 2
  RC=0
  env PATH="$path" "$BASH" "$script" "$@" </dev/null >"$io/out" 2>"$io/err" || RC=$?
  OUT="$(cat "$io/out")"
  ERR="$(cat "$io/err")"
}

# snap: names and checksums of the scratch project, home, data directory and both plugin copies.
snap() {
  local d
  for d in "${KIT_REPO%/*}" "$plug" "$plug2"; do
    find "$d" | sort
    find "$d" -type f -exec cksum {} + | sort
  done
}

# make_py <dir> <major> <minor> <patch>: a python3 that reports that version, runs -c code against it
# and logs every call to $io/<dir name>.log.
make_py() {
  mkdir -p "$1"
  : >"$io/${1##*/}.log"
  cat >"$1/python3" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$io/${1##*/}.log'
if [ "\$*" = "-I -V" ]; then echo 'Python $2.$3.$4'; exit 0; fi
if [ "\$1" = "-I" ] && [ "\$2" = "-c" ]; then
  exec '$real_py' -I -c 'import sys; sys.version_info = ($2, $3, 0); exec(sys.argv[1])' "\$3"
fi
exit 1
EOF
  chmod +x "$1/python3"
}

make_py "$w/py39" 3 9 6
make_py "$w/py310" 3 10 12
make_py "$w/py311" 3 11 0
path310="$w/py310:$PATH"
path311="$w/py311:$PATH"

mkdir -p "$w/nopy"
for t in bash dirname basename cat env uname sed grep; do
  src="$(command -v "$t" || true)"
  case "$src" in
    /*) ln -s "$src" "$w/nopy/$t" ;;
  esac
done
t_assert_exit 1 env PATH="$w/nopy" "$BASH" -c 'command -v python3'

# Subcommand words and the module that serves them (applicable is served by the entry).
map='page write:page
record:page
promote:page
merge-page:page
report:page
context:context
cite-check:context
check:check
aspects:aspects
census:census
bootstrap:bootstrap
review:review
conformance:specialist
generate:specialist
trial:trial
trial-record:specialist
trial-current:specialist'

sigs='applicable --tree DIR (--task-dir DIR | --project-dir DIR) [--drafts | --uncommitted | --pages-dir]
page write --tree DIR [--task-dir DIR | --project-dir DIR] <candidate>...
record --tree DIR --task-dir DIR
promote --tree DIR --task-dir DIR
merge-page <base> <main> <card>
report --tree DIR [--task-dir DIR | --project-dir DIR] [--diffs FILE]
context --tree DIR (--task-dir DIR | --project-dir DIR) <path>...
cite-check --tree DIR (--task-dir DIR | --project-dir DIR) [--open-points] <file>...
check --tree DIR [--task-dir DIR [--pending] | --project-dir DIR]
aspects
census --tree DIR
bootstrap --tree DIR [--project-dir DIR]
review --tree DIR [--project-dir DIR] (collect | apply <proposals file>)
conformance <package dir>
generate --out DIR <package dir>...
trial <package dir>
trial-record <package dir> <critique file>
trial-current <package dir>'

# ---- Executable bit and registration
t_assert_exit 0 test -x "$root/plugins/harness/bin/harness-direction"
run_entry "$path311" "$entry" --help
t_assert_eq 0 "$RC" "--help: exit"
t_assert_eq "" "$ERR" "--help: stderr"
n=0
while IFS= read -r sig; do
  n=$((n + 1))
  t_assert_contains "$OUT"$'\n' "harness-direction $sig"$'\n' "--help lists: $sig"
done <<EOF
$sigs
EOF
t_assert_eq 18 "$n" "signatures checked"
t_assert_eq 18 "$(grep -c 'harness-direction ' "$io/out")" "--help lists no further signature"
help_out="$OUT"
run_entry "$path311" "$entry" -h
t_assert_eq 0 "$RC" "-h: exit"
t_assert_eq "$help_out" "$OUT" "-h prints the usage"

# ---- Usage errors
# assert_usage <label> <PATH value> [args...]
assert_usage() {
  local label="$1" path="$2"
  shift 2
  run_entry "$path" "$entry" "$@"
  t_assert_eq 2 "$RC" "$label: exit"
  t_assert_eq "" "$OUT" "$label: stdout"
  t_assert_contains "$ERR" "usage:" "$label: usage on stderr"
  t_assert_contains "$ERR" "harness-direction trial-current <package dir>" "$label: full usage on stderr"
}
assert_usage "no argument" "$path311"
assert_usage "unknown word" "$path311" no-such-word
t_assert_contains "$ERR" "harness-direction: unknown subcommand: no-such-word" "unknown word is named"
assert_usage "page alone" "$path311" page
assert_usage "page lint" "$path311" page lint
assert_usage "unknown word without python3" "$w/nopy" no-such-word
t_assert_contains "$ERR" "harness-direction: unknown subcommand: no-such-word" "unknown word needs no python3"

# ---- A module that is not built
before="$(snap)"
n=0
while IFS=: read -r sub mod; do
  n=$((n + 1))
  read -r s1 s2 <<EOS
$sub
EOS
  run_entry "$path311" "$entry" "$s1" ${s2:+"$s2"} --tree "$tree"
  t_assert_eq 1 "$RC" "$sub not built: exit"
  t_assert_eq "" "$OUT" "$sub not built: stdout"
  t_assert_eq "harness-direction: module '$mod' not built (lib/direction-$mod.sh is missing)" "$ERR" "$sub not built: stderr"
done <<EOF
$map
EOF
t_assert_eq 17 "$n" "module subcommands checked"
t_assert_eq "$before" "$(snap)" "a missing module writes nothing"

# ---- Planted modules
export PLANT_REC="$io/record"
export PLANT_MARK="$io/marker"
unset PLANT_RC
# plant <name>: a module that records its name, the exported root and its arguments.
plant() {
  cat >"$plug2/lib/direction-$1.sh" <<EOF
direction_$1() {
  {
    printf '%s\n' '$1'
    "\$BASH" -c 'printf %s "\$HARNESS_DIRECTION_SELF_ROOT"'
    printf '\n'
    printf '%s\n' "\$@"
  } >"\$PLANT_REC"
  return "\${PLANT_RC:-0}"
}
EOF
}
for name in aspects census page context check bootstrap review specialist trial; do
  plant "$name"
done

record() { cat "$PLANT_REC" 2>/dev/null || true; }

n=0
while IFS=: read -r sub mod; do
  n=$((n + 1))
  read -r s1 s2 <<EOS
$sub
EOS
  rm -f "$PLANT_REC"
  run_entry "$path311" "$entry2" "$s1" ${s2:+"$s2"} --tree "$tree" "" '*' --open-points
  t_assert_eq 0 "$RC" "$sub planted: exit"
  t_assert_eq "" "$ERR" "$sub planted: stderr"
  want="$(printf '%s\n' "$mod" "$plug2" "$s1" ${s2:+"$s2"} --tree "$tree" "" '*' --open-points)"
  t_assert_eq "$want" "$(record)" "$sub planted: module, root and arguments"
done <<EOF
$map
EOF
t_assert_eq 17 "$n" "planted subcommands checked"

for code in 0 1 2; do
  export PLANT_RC="$code"
  rm -f "$PLANT_REC"
  run_entry "$path311" "$entry2" census --tree "$tree"
  t_assert_eq "$code" "$RC" "module code $code passes through"
  t_assert_exit 0 test -f "$PLANT_REC"
done
unset PLANT_RC

cat >"$plug2/lib/direction-census.sh" <<'EOF'
direction_census() {
  false
  : >"$PLANT_MARK"
  return 0
}
EOF
run_entry "$path311" "$entry2" census --tree "$tree"
t_assert_eq 1 "$RC" "a failing command inside a module ends the run"
t_assert_exit 1 test -e "$PLANT_MARK"

printf '# a module without its function\n' >"$plug2/lib/direction-census.sh"
run_entry "$path311" "$entry2" census --tree "$tree"
t_assert_eq 1 "$RC" "module without the function: exit"
t_assert_eq "harness-direction: module 'census' defines no direction_census (lib/direction-census.sh)" "$ERR" \
  "module without the function: stderr"
plant census

# ---- Python floor
# assert_floor <label> <stub name> <version> <entry> [args...]
assert_floor() {
  local label="$1" stub="$2" version="$3" script="$4" snapped
  shift 4
  rm -f "$PLANT_REC"
  snapped="$(snap)"
  run_entry "$w/$stub:$PATH" "$script" "$@"
  t_assert_eq 2 "$RC" "$label: exit"
  t_assert_eq "" "$OUT" "$label: stdout"
  t_assert_eq "harness-direction: python3 3.11 or later is required, found $version at $w/$stub/python3" "$ERR" \
    "$label: stderr"
  t_assert_exit 1 test -e "$PLANT_REC"
  t_assert_eq "$snapped" "$(snap)" "$label: nothing written"
}
assert_floor "3.10, module present" py310 3.10.12 "$entry2" census --tree "$tree"
assert_floor "3.10, module missing" py310 3.10.12 "$entry" census --tree "$tree"
assert_floor "3.9 census" py39 3.9.6 "$entry2" census --tree "$tree"
assert_floor "3.10 trial-current" py310 3.10.12 "$entry2" trial-current "$tree"
assert_floor "3.10 merge-page" py310 3.10.12 "$entry2" merge-page base main card
assert_floor "3.10 page write" py310 3.10.12 "$entry2" page write --tree "$tree" candidate
t_assert_exit 0 test -s "$io/py310.log"

# assert_accepted <label> [args...]: under 3.11.0 the planted module runs.
assert_accepted() {
  local label="$1"
  shift
  rm -f "$PLANT_REC"
  run_entry "$path311" "$entry2" "$@"
  t_assert_eq 0 "$RC" "3.11.0 $label: exit"
  t_assert_exit 0 test -f "$PLANT_REC"
}
assert_accepted census census --tree "$tree"
assert_accepted trial-current trial-current "$tree"
assert_accepted merge-page merge-page base main card
assert_accepted "page write" page write --tree "$tree" candidate

# ---- No python3 at all
deferred="DEFERRED (tool-absent:python3): harness-direction$(printf ' %q' census --tree "$tree")"
for script in "$entry2" "$entry"; do
  rm -f "$PLANT_REC"
  before="$(snap)"
  run_entry "$w/nopy" "$script" census --tree "$tree"
  t_assert_eq 1 "$RC" "no python3, $script: exit"
  t_assert_eq "$deferred" "$OUT" "no python3, $script: stdout"
  t_assert_not_contains "$OUT" "PASS" "no python3, $script: no PASS on stdout"
  t_assert_not_contains "$ERR" "PASS" "no python3, $script: no PASS on stderr"
  t_assert_not_contains "$ERR" "not built" "no python3, $script: the floor runs before the module check"
  t_assert_exit 1 test -e "$PLANT_REC"
  t_assert_eq "$before" "$(snap)" "no python3, $script: nothing written"
done

# ---- applicable needs no python3
for path in "$path310" "$w/nopy"; do
  : >"$io/py310.log"
  before="$(snap)"
  run_entry "$path" "$entry" applicable --tree "$tree" --project-dir "$tree"
  t_assert_exit 1 test -s "$io/py310.log"
  for stream in "$OUT" "$ERR"; do
    t_assert_not_contains "$stream" "3.11 or later" "applicable: no floor message"
    t_assert_not_contains "$stream" "tool-absent:python3" "applicable: no DEFERRED line for python3"
  done
  verdict=ok
  if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then verdict=silent-success; fi
  t_assert_eq ok "$verdict" "applicable never exits 0 with empty stdout"
  t_assert_eq "$before" "$(snap)" "applicable writes nothing"
done

t_summary
