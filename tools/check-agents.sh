#!/usr/bin/env bash
# Agent lint for plugin agent files.
# Usage: tools/check-agents.sh <agent-files...>
# Fails (exit 1, one "<file>:<line>: [<label>] <text>" line per finding) on:
#   - a frontmatter key outside the supported list (name, description, model, effort, maxTurns,
#     autoCompactWindow, tools, disallowedTools, skills, memory, background, omitClaudeMd, isolation, color);
#     the keys permissionMode, hooks, mcpServers and initialPrompt are ignored by plugin agents and are
#     reported under their own label
#   - a missing name, or a name that differs from the file name
#   - a banned literal anywhere in the file: the ask-the-user tool name, the generic-agent subagent_type
#     literal, the retired canon directory, and the profile words (sandbox marker, the sandbox CLI,
#     the elevation word, the container host alias, the network barrier word, the HTTP status 403)
# Exit 2 on usage errors. Banned words are spelled in bracket form so this source never contains them.
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: check-agents.sh <agent-files...>" >&2
  exit 2
fi

SUPPORTED=" name description model effort maxTurns autoCompactWindow tools disallowedTools skills memory background omitClaudeMd isolation color "
IGNORED=" permissionMode hooks mcpServers initialPrompt "

# A word not embedded in a longer alphanumeric run.
LB='(^|[^A-Za-z0-9_])'
RB='([^A-Za-z0-9_]|$)'
LABELS=()
PATS=()
add() {
  LABELS[${#LABELS[@]}]="$1"
  PATS[${#PATS[@]}]="$2"
}
add ask-user 'Ask[U]serQuestion'
add generic-agent 'subagent_type:[[:space:]]*"general-purpose"'
add canon-dir '[.]agents/'
add profile-marker 'IS_SAND[B]OX'
add profile-cli "${LB}[s]bx${RB}"
add profile-elevation "${LB}su[d]o${RB}"
add profile-host-alias 'host[.]docker[.]internal'
add profile-barrier "${LB}[f]irewall${RB}"
add profile-403 "${LB}[4]03${RB}"

found=0
report() { # file line label text
  printf '%s:%s: [%s] %s\n' "$1" "$2" "$3" "$4"
  found=$((found + 1))
}

for f in "$@"; do
  if [ ! -f "$f" ]; then
    echo "check-agents: not a file: $f" >&2
    exit 2
  fi
  base="${f##*/}"
  base="${base%.md}"

  first="$(head -n 1 "$f")"
  if [ "$first" != "---" ]; then
    report "$f" 1 frontmatter "file does not start with a --- line"
    continue
  fi
  close="$(awk 'NR > 1 && /^---[[:space:]]*$/ { print NR; exit }' "$f")"
  if [ -z "$close" ]; then
    report "$f" 1 frontmatter "frontmatter is not closed by a second --- line"
    continue
  fi

  have_name=""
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
    val="${line#*:}"
    val="${val# }"
    case "$IGNORED" in
      *" $key "*)
        report "$f" "$n" ignored-field "frontmatter field $key is ignored by plugin agents"
        continue
        ;;
    esac
    case "$SUPPORTED" in
      *" $key "*) ;;
      *) report "$f" "$n" bad-field "frontmatter field $key is not supported" ;;
    esac
    if [ "$key" = "name" ]; then
      have_name=1
      if [ "$val" != "$base" ]; then
        report "$f" "$n" name-mismatch "name [$val] differs from the file name [$base]"
      fi
    fi
  done <"$f"
  if [ -z "$have_name" ]; then
    report "$f" 1 name-missing "frontmatter has no name"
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
  echo "check-agents: $found finding(s)" >&2
  exit 1
fi
echo "check-agents: $# file(s) clean"
