#!/usr/bin/env bash
# Portability lint: fails on GNU-only and bash-4-only constructs in shell scripts, and checks the
# shebang and strict-mode header of executables.
# Usage: tools/check-portability.sh [paths...]
#   Default paths: plugins/*/bin plugins/*/lib plugins/*/drivers tools (fixtures directories and this
#   script are skipped). Paths given explicitly are scanned as given, fixtures included.
# Output: one line per finding, "<file>:<line>: [<label>] <text>"; exit 1 when anything was found.
# Exemption: a line ending in "# portable-ok: <reason>" is exempt, but only in plugins/*/lib/portable.sh
# (the portable layer and its vendored copies). Everywhere else the marker has no effect.
# Header rule: every file directly under plugins/*/bin and every *.sh under tools (fixtures excluded)
# starts with "#!/usr/bin/env bash" and has "set -euo pipefail" within its first 15 lines.
# Full-line comments are not scanned.
set -euo pipefail

# Command position: line start, after a separator, or after a shell keyword.
CP='(^[[:space:]]*|[;&|({`][[:space:]]*|[[:space:]](then|do|else|elif|if|exec|while|until)[[:space:]]+|![[:space:]]+)'
# A word that is not part of a longer name or path.
LB='(^|[^A-Za-z0-9_./-])'
# Optional arguments between a command and its option.
OPT='([^|;&#]*[[:space:]])?'

# Patterns: label and ERE kept in parallel arrays; labels never spell the construct itself.
LABELS=()
PATS=()
add() {
  LABELS[${#LABELS[@]}]="$1"
  PATS[${#PATS[@]}]="$2"
}
TAIL_C="-c([[:space:]%\"']|\$)"
TAIL_I="(-[A-Za-z]*i[A-Za-z]*|--in-place)([[:space:]\"'=.]|\$)"
add date-d "${LB}date[[:space:]]+${OPT}(-d|--date)([[:space:]=]|\$)"
add stat-c "${LB}stat[[:space:]]+${OPT}${TAIL_C}"
add sed-i "${LB}sed[[:space:]]+${OPT}${TAIL_I}"
add readlink-f "${LB}readlink[[:space:]]+${OPT}-[A-Za-z]*f([[:space:]]|\$)"
add grep-P "${LB}grep[[:space:]]+${OPT}-[A-Za-z]*P[A-Za-z]*([[:space:]]|\$)"
add xargs-r "${LB}xargs[[:space:]]+((-[^[:space:]]+|[0-9]+|\\{\\})[[:space:]]+)*(-[A-Za-z0-9]*r[A-Za-z0-9]*|--no-run-if-empty)([[:space:]]|\$)"
add declare-A '(declare|local|typeset|readonly)[[:space:]]+-[A-Za-z]*A'
add mapfile "${LB}mapfile([[:space:]]|\$)"
add readarray "${LB}readarray([[:space:]]|\$)"
add case-expansion '\$\{[A-Za-z_][A-Za-z0-9_]*(,,?|\^\^?)[^}]*\}'
add flock "${CP}flock([[:space:]]|\$)"
add gsed "${CP}gsed([[:space:]]|\$)"
add base64-w "${LB}base64[[:space:]]+${OPT}-w"
add bare-timeout "${CP}g?timeout[[:space:]]+[^[:space:]]"

EXEMPT_FILE='^plugins/[^/]+/lib/portable\.sh$'
MARKER='#[[:space:]]*portable-ok:[[:space:]]*[^[:space:]]'
SET_RE='^[[:space:]]*set[[:space:]]+-[A-Za-z]*e[A-Za-z]*u[A-Za-z]*o[[:space:]]+pipefail'

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
self="$(cd "$here" && pwd -P)/${BASH_SOURCE[0]##*/}"

found=0
nfiles=0

report() { # file line label text
  printf '%s:%s: [%s] %s\n' "$1" "$2" "$3" "$4"
  found=$((found + 1))
}

rel_of() {
  local p="$1"
  p="${p#./}"
  p="${p#"$PWD"/}"
  echo "$p"
}

# True when the file is a shell script to scan for constructs.
is_shell() { # file rel
  local f="$1" rel="$2" first
  case "${rel##*/}" in
    *.sh) return 0 ;;
    *.json | *.js | *.md | *.list | *.py | *.txt | *.yml | *.yaml | *.path | *.Dockerfile | Dockerfile) return 1 ;;
  esac
  first="$(head -n 1 "$f" 2>/dev/null || true)"
  case "$first" in
    '#!'*bash* | '#!'*/sh | '#!'*' sh') return 0 ;;
    '#!'*) return 1 ;;
  esac
  case "$rel" in
    plugins/*/bin/*) return 0 ;;
  esac
  return 1
}

# True when the shebang and strict-mode header rule applies to the file.
needs_header() { # rel
  local rel="$1"
  case "$rel" in
    */fixtures/*) return 1 ;;
    *.json | *.js | *.md | *.list | *.py | *.txt | *.yml | *.yaml | *.path | *.Dockerfile | Dockerfile) return 1 ;;
  esac
  if [[ $rel =~ ^plugins/[^/]+/bin/[^/]+$ ]]; then return 0; fi
  if [[ $rel =~ ^tools/.*\.sh$ ]]; then return 0; fi
  return 1
}

scan_file() { # file
  local f="$1" rel exempt=0 i label pat hits first line
  rel="$(rel_of "$f")"
  is_shell "$f" "$rel" || return 0
  nfiles=$((nfiles + 1))
  if [[ $rel =~ $EXEMPT_FILE ]]; then exempt=1; fi
  if needs_header "$rel"; then
    first="$(head -n 1 "$f" || true)"
    if [ "$first" != '#!/usr/bin/env bash' ]; then
      report "$rel" 1 shebang "first line must be #!/usr/bin/env bash"
    fi
    if ! head -n 15 "$f" | grep -E "$SET_RE" >/dev/null; then
      report "$rel" 1 strict-mode "set -euo pipefail must appear within the first 15 lines"
    fi
  fi
  i=0
  while [ "$i" -lt "${#LABELS[@]}" ]; do
    label="${LABELS[$i]}"
    pat="${PATS[$i]}"
    i=$((i + 1))
    hits="$(grep -nE -- "$pat" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
    if [ "$exempt" = 1 ] && [ -n "$hits" ]; then
      hits="$(printf '%s\n' "$hits" | grep -vE "$MARKER" || true)"
    fi
    [ -n "$hits" ] || continue
    while IFS= read -r line; do
      report "$rel" "${line%%:*}" "$label" "${line#*:}"
    done <<EOF
$hits
EOF
  done
}

collect_default() {
  local d
  for d in plugins/*/bin plugins/*/lib plugins/*/drivers tools; do
    [ -d "$d" ] || continue
    find "$d" -type f
  done
}

# Reads file paths on stdin; $1 = yes to skip fixtures directories and this script.
scan_list() {
  local skip="$1" f abs
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ "$skip" = yes ]; then
      case "$f" in
        */fixtures/*) continue ;;
      esac
      abs="$(cd "${f%/*}" 2>/dev/null && pwd -P)/${f##*/}"
      if [ "$abs" = "$self" ]; then continue; fi
    fi
    scan_file "$f"
  done
}

if [ $# -eq 0 ]; then
  list="$(collect_default | sort)"
  scan_list yes <<EOF
$list
EOF
else
  for p in "$@"; do
    if [ -d "$p" ]; then
      list="$(find "$p" -type f | sort)"
    elif [ -f "$p" ]; then
      list="$p"
    else
      echo "check-portability: not found: $p" >&2
      exit 2
    fi
    scan_list no <<EOF
$list
EOF
  done
fi

if [ "$found" -gt 0 ]; then
  echo "FAIL portability: $found finding(s) in $nfiles file(s)"
  exit 1
fi
echo "PASS portability: $nfiles file(s) clean"
