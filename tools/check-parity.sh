#!/usr/bin/env bash
# Parity checker for the migration from the legacy workflow to the harness plugin.
# Usage: tools/check-parity.sh [--no-legacy] [--migration FILE] [--tsv FILE] [--legacy-root DIR]
#   (a) every id of the legacy step table (legacy-step-table.tsv) exists in ladder.json;
#   (b) every legacy command (<legacy-root>/commands/*.md) and script (<legacy-root>/bin/*.sh) is listed in
#       the "Command mapping" or "Script mapping" table of migration.md (skipped with --no-legacy, which
#       instead requires a plausible number of mapping rows);
#   (c) every disposition row C1..C18 is present exactly once, row S1 is present, and the check command of
#       each row exits 0. The command is the LAST backticked span of the row; every escaped pipe in it is
#       turned back into a pipe before it runs from the repository root, with a scratch HOME;
#   (d) the parity table "legacy id -> ladder id -> command" is written to stdout.
# Without --no-legacy the legacy root must exist; after the cutover it is gone and the flag is required.
# Defaults: migration.md and the step table of the plugin in this repository, legacy root ".agents".
# Exit codes: 0 parity holds, 1 a check failed (one line per problem on stderr), 2 usage or missing input.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
root="$(cd "$here/.." && pwd -P)"
plugin="$root/plugins/harness"

no_legacy=0
migration="$plugin/docs/migration.md"
tsv="$plugin/ladder/legacy-step-table.tsv"
ladder="$plugin/ladder/ladder.json"
legacy_root="$root/.agents"

usage() {
  echo "usage: check-parity.sh [--no-legacy] [--migration FILE] [--tsv FILE] [--legacy-root DIR]" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --no-legacy) no_legacy=1; shift ;;
    --migration) [ $# -ge 2 ] || usage; migration="$2"; shift 2 ;;
    --tsv) [ $# -ge 2 ] || usage; tsv="$2"; shift 2 ;;
    --legacy-root) [ $# -ge 2 ] || usage; legacy_root="$2"; shift 2 ;;
    *) usage ;;
  esac
done

for f in "$migration" "$tsv" "$ladder"; do
  [ -f "$f" ] || { echo "check-parity: missing input $f" >&2; exit 2; }
done
command -v jq >/dev/null 2>&1 || { echo "check-parity: jq is required" >&2; exit 2; }
if [ "$no_legacy" -eq 0 ] && [ ! -d "$legacy_root/commands" ]; then
  echo "check-parity: legacy tree $legacy_root/commands is absent; run with --no-legacy" >&2
  exit 2
fi

problems=0
problem() {
  echo "PROBLEM: $*" >&2
  problems=$((problems + 1))
}

work="$(mktemp -d "${TMPDIR:-/tmp}/harness-parity.XXXXXX")"
cleanup() {
  case "${work##*/}" in
    harness-parity.??????*) [ -d "$work" ] && [ ! -L "$work" ] && rm -rf "$work" ;;
  esac
}
trap cleanup EXIT

# ---- (a) legacy step ids exist in the ladder; (d) parity table
steps_map="$work/steps.tsv"
jq -r '(.stages | map({key: .id, value: .command}) | from_entries) as $c
  | .steps[] | [.id, ($c[.stage] // "")] | @tsv' "$ladder" >"$steps_map"

echo "legacy id -> ladder id -> command"
nrows=0
while IFS="$(printf '\t')" read -r lid _rest || [ -n "${lid:-}" ]; do
  [ -n "$lid" ] || continue
  nrows=$((nrows + 1))
  hit="$(awk -F'\t' -v id="$lid" '$1 == id { print "found:" $2; exit }' "$steps_map")"
  if [ -z "$hit" ]; then
    problem "legacy step id $lid has no step in ladder.json"
    echo "$lid -> (missing) -> (missing)"
    continue
  fi
  cmd="${hit#found:}"
  if [ -n "$cmd" ]; then
    echo "$lid -> $lid -> /harness:$cmd"
  else
    echo "$lid -> $lid -> retired (no command)"
  fi
done <"$tsv"
[ "$nrows" -gt 0 ] || problem "the legacy step table $tsv has no rows"

# ---- (b) command and script mapping
# section_names <heading>: first-column names (inside backticks) of the table rows under "## <heading>".
section_names() {
  awk -v h="## $1" '
    $0 == h { on = 1; next }
    /^## / { on = 0 }
    on && /^\| `/ {
      s = $0
      sub(/^\| `/, "", s)
      sub(/`.*$/, "", s)
      print s
    }' "$migration"
}
# section_rows_with_empty_new <heading>: names whose second column is empty.
section_empty_new() {
  awk -F'|' -v h="## $1" '
    $0 == h { on = 1; next }
    /^## / { on = 0 }
    on && /^\| `/ {
      n = $2; v = $3
      gsub(/^ +| +$/, "", n); gsub(/^ +| +$/, "", v)
      if (v == "") print n
    }' "$migration"
}

cmd_names="$(section_names "Command mapping")"
script_names="$(section_names "Script mapping")"
cmd_empty="$(section_empty_new "Command mapping")"
script_empty="$(section_empty_new "Script mapping")"
[ -z "$cmd_empty" ] || problem "command mapping rows without a new name: $cmd_empty"
[ -z "$script_empty" ] || problem "script mapping rows without a new name: $script_empty"

has_name() { # has_name <list> <name>
  # no pipe: grep -q leaves at the first match, and a writer that is cut off fails the pipeline under pipefail
  grep -qxF -- "$2" <<<"$1"
}

if [ "$no_legacy" -eq 0 ]; then
  for f in "$legacy_root"/commands/*.md; do
    [ -f "$f" ] || continue
    n="${f##*/}"
    n="${n%.md}"
    has_name "$cmd_names" "$n" || problem "legacy command $n is not in the Command mapping table"
  done
  if [ -d "$legacy_root/bin" ]; then
    for f in "$legacy_root"/bin/*.sh; do
      [ -f "$f" ] || continue
      n="${f##*/}"
      has_name "$script_names" "$n" || problem "legacy script $n is not in the Script mapping table"
    done
  fi
else
  ncmd="$(printf '%s\n' "$cmd_names" | grep -c . || true)"
  nscr="$(printf '%s\n' "$script_names" | grep -c . || true)"
  [ "$ncmd" -ge 14 ] || problem "Command mapping lists $ncmd commands, expected at least 14"
  [ "$nscr" -ge 5 ] || problem "Script mapping lists $nscr scripts, expected at least 5"
fi

# ---- (c) disposition rows
scratch_home="$work/home"
mkdir -p "$scratch_home"

# row_command <line>: the last backticked span of a table row, with escaped pipes restored.
row_command() {
  local s="$1"
  s="${s% |}"
  s="${s%\`}"
  s="${s##*\`}"
  printf '%s' "${s//\\|/|}"
}

run_row() { # run_row <id>
  local id="$1" count line cmd rc out
  count="$(grep -c -- "^| $id |" "$migration" || true)"
  if [ "$count" -ne 1 ]; then
    problem "disposition row $id appears $count times (expected exactly once)"
    return 0
  fi
  line="$(grep -- "^| $id |" "$migration")"
  cmd="$(row_command "$line")"
  if [ -z "$cmd" ]; then
    problem "disposition row $id has no check command"
    return 0
  fi
  rc=0
  out="$(cd "$root" && env HOME="$scratch_home" HARNESS_HOME="$scratch_home/h" bash -c "$cmd" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    problem "check of $id exited $rc: $cmd"
    printf '%s\n' "$out" | head -n 5 | sed 's/^/    /' >&2
  else
    echo "check $id: ok"
  fi
}

i=1
while [ "$i" -le 18 ]; do
  run_row "C$i"
  i=$((i + 1))
done
run_row "S1"

# any other row of the form C<n> or S<n> is a defect: ids outside the catalogue
extra="$(grep -E '^\| (C[0-9]+|S[0-9]+) \|' "$migration" | sed -e 's/^| \([A-Z][0-9]*\) |.*/\1/' | grep -vxE -e 'C([1-9]|1[0-8])' -e 'S1' || true)"
[ -z "$extra" ] || problem "unexpected disposition rows: $(printf '%s' "$extra" | tr '\n' ' ')"

if [ "$problems" -gt 0 ]; then
  echo "check-parity: $problems problem(s)" >&2
  exit 1
fi
echo "parity ok: $nrows legacy step ids mapped, dispositions C1-C18 and S1 pass"
