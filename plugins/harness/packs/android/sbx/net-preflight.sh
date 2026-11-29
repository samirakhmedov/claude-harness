#!/usr/bin/env bash
# VM-side network preflight. It measures which hosts answer over HTTPS so the
# owner can open the rest with sbx policy before a run. Hosts come only from
# arguments or from --hosts-file (for example research/needs-delta.md); they are
# never guessed. A 403 is reported as blocked and never retried around.
set -euo pipefail

usage() {
  echo "usage: net-preflight.sh [--hosts-file FILE] [--list-only] [host ...]" >&2
}

valid_re='^[A-Za-z0-9.-]+(:[0-9]{1,5})?$'
capture_re='sbx policy allow network ([A-Za-z0-9.-]+(:[0-9]{1,5})?)'

# Newline-separated list of unique, validated host names.
candidates=""

add_host() {
  local h="$1"
  if [[ "$h" =~ $valid_re ]]; then
    case $'\n'"$candidates" in
      *$'\n'"$h"$'\n'*) return 0 ;;
    esac
    candidates="$candidates$h"$'\n'
  fi
}

# A line yields a host through the sbx policy capture (table cell or backticks),
# or, when it has neither a pipe nor the policy text, as a bare host.
process_line() {
  local line="$1" trimmed
  if [[ "$line" =~ $capture_re ]]; then
    add_host "${BASH_REMATCH[1]}"
  elif [[ "$line" != *'|'* && "$line" != *'sbx policy allow network'* ]]; then
    trimmed="${line#"${line%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    add_host "$trimmed"
  fi
}

hosts_file=""
list_only=0

while [ $# -gt 0 ]; do
  case "$1" in
    --hosts-file)
      [ $# -ge 2 ] || { usage; exit 2; }
      hosts_file="$2"
      shift 2
      ;;
    --list-only)
      list_only=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "unknown option: $1" >&2
      usage
      exit 2
      ;;
    *)
      process_line "$1"
      shift
      ;;
  esac
done

if [ -n "$hosts_file" ]; then
  [ -f "$hosts_file" ] || { echo "hosts file not found" >&2; exit 2; }
  while IFS= read -r line || [ -n "$line" ]; do
    process_line "$line"
  done < "$hosts_file"
fi

if [ "$list_only" -eq 1 ]; then
  printf '%s' "$candidates"
  exit 0
fi

if [ -z "$candidates" ]; then
  echo "no valid host given" >&2
  usage
  exit 2
fi

command -v curl >/dev/null 2>&1 || { echo "curl not found" >&2; exit 1; }

while IFS= read -r h; do
  [ -n "$h" ] || continue
  code=$(curl -sS -o /dev/null -m 10 -w '%{http_code}' "https://$h" 2>/dev/null || true)
  case "$code" in
    403) status="blocked(403)" ;;
    [1-9][0-9][0-9]) status="allowed" ;;
    *) status="unreachable" ;;
  esac
  printf '%s %s (HTTP %s)\n' "$h" "$status" "${code:-000}"
done <<< "$candidates"
