#!/usr/bin/env bash
# Command lint for plugin command files.
# Usage: tools/check-commands.sh <command-files...>
# Fails (exit 1, one "<file>:<line>: [<label>] <text>" line per finding) on:
#   - a frontmatter key outside: description, allowed-tools, model, argument-hint, arguments,
#     disable-model-invocation, context, agent, hooks
#   - the retired canon directory, the generic-agent subagent_type literal, and the profile words
#     (sandbox marker, the sandbox CLI, the elevation word, the container host alias, the network
#     barrier word, the HTTP status 403)
#   - a markdown table row that begins with a backticked dotted step id (prose step tables)
#   - a line that starts with the injection marker (an exclamation mark followed by a backtick) and
#     contains the all-arguments placeholder, a positional placeholder $1..$9 or the --task option:
#     user text and task ids never enter an injection line
# Exit 2 on usage errors. Banned words are spelled in bracket form so this source never contains them.
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: check-commands.sh <command-files...>" >&2
  exit 2
fi

ALLOWED=" description allowed-tools model argument-hint arguments disable-model-invocation context agent hooks "

LB='(^|[^A-Za-z0-9_])'
RB='([^A-Za-z0-9_]|$)'
LABELS=()
PATS=()
add() {
  LABELS[${#LABELS[@]}]="$1"
  PATS[${#PATS[@]}]="$2"
}
add canon-dir '[.]agents/'
add generic-agent 'subagent_type:[[:space:]]*"general-purpose"'
add profile-marker 'IS_SAND[B]OX'
add profile-cli "${LB}[s]bx${RB}"
add profile-elevation "${LB}su[d]o${RB}"
add profile-host-alias 'host[.]docker[.]internal'
add profile-barrier "${LB}[f]irewall${RB}"
add profile-403 "${LB}[4]03${RB}"
# Body-wide patterns that are not word bans.
add step-table '^[|][[:space:]]*`[a-z][a-z0-9-]*[.][a-z0-9.-]+`'
# Injection lines: marker at line start, then a forbidden token anywhere on the same line.
add injection-user-text '^!`.*([$]ARGUMENTS|[$][1-9]|--task)'

found=0
report() { # file line label text
  printf '%s:%s: [%s] %s\n' "$1" "$2" "$3" "$4"
  found=$((found + 1))
}

for f in "$@"; do
  if [ ! -f "$f" ]; then
    echo "check-commands: not a file: $f" >&2
    exit 2
  fi

  # Frontmatter is optional for commands; when present it spans the first two --- lines.
  first="$(head -n 1 "$f")"
  if [ "$first" = "---" ]; then
    close="$(awk 'NR > 1 && /^---[[:space:]]*$/ { print NR; exit }' "$f")"
    if [ -z "$close" ]; then
      report "$f" 1 frontmatter "frontmatter is not closed by a second --- line"
    else
      n=0
      while IFS= read -r line; do
        n=$((n + 1))
        [ "$n" -gt 1 ] || continue
        [ "$n" -lt "$close" ] || break
        case "$line" in
          [A-Za-z]*:*) ;;
          *) continue ;;
        esac
        key="${line%%:*}"
        case "$ALLOWED" in
          *" $key "*) ;;
          *) report "$f" "$n" bad-field "frontmatter field $key is not allowed" ;;
        esac
      done <"$f"
    fi
  fi

  i=0
  while [ "$i" -lt "${#PATS[@]}" ]; do
    hits="$(grep -nEi -- "${PATS[$i]}" "$f" || true)"
    if [ -n "$hits" ]; then
      while IFS= read -r h; do
        report "$f" "${h%%:*}" "${LABELS[$i]}" "${h#*:}"
      done <<EOF
$hits
EOF
    fi
    i=$((i + 1))
  done
done

if [ "$found" -gt 0 ]; then
  echo "check-commands: $found finding(s)" >&2
  exit 1
fi
echo "check-commands: $# file(s) clean"
