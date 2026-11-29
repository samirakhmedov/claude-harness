#!/usr/bin/env bash
# Owner-run preflight printer (macOS host). It prints the sbx network-policy
# lines for the flow and a few setup notes. It never runs sbx, and it prints
# file content only as validated host names.
set -euo pipefail

usage() {
  echo "usage: preflight.sh [--task-dir DIR]" >&2
}

task_dir="${TASK_DIR:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --task-dir)
      [ $# -ge 2 ] || { usage; exit 2; }
      task_dir="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage
      exit 2
      ;;
  esac
done
[ -n "$task_dir" ] || { echo "--task-dir DIR is required" >&2; usage; exit 2; }

valid_re='^[A-Za-z0-9.-]+(:[0-9]{1,5})?$'
capture_re='sbx[[:space:]]policy[[:space:]]allow[[:space:]]network[[:space:]]([A-Za-z0-9.-]+(:[0-9]{1,5})?)'
needs="$task_dir/research/needs-delta.md"

# Newline-separated list of unique, validated host names.
hosts=""
if [ -f "$needs" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ $capture_re ]]; then
      h="${BASH_REMATCH[1]}"
      if [[ "$h" =~ $valid_re ]]; then
        case $'\n'"$hosts" in
          *$'\n'"$h"$'\n'*) : ;;
          *) hosts="$hosts$h"$'\n' ;;
        esac
      fi
    fi
  done < "$needs"
else
  echo "no research/needs-delta.md yet: no host lines" >&2
fi

printf '%s\n' 'Network policy lines (review, then run each one on the host yourself):'
printf '%s\n' 'sbx policy allow network localhost:5555'
while IFS= read -r h; do
  [ -n "$h" ] || continue
  printf 'sbx policy allow network %s\n' "$h"
done <<< "$hosts"

printf '\n%s\n' 'Notes (owner, on the host):'
printf '%s\n' '- Keep the Mac awake during long runs: caffeinate -dimsu (confirm the flags with: man caffeinate).'
printf '%s\n' '- Subscription login: sbx exec -it <name> claude, then type /login inside the VM.'
printf '%s\n' '- Telemetry: SBX_NO_TELEMETRY=1 is the switch for telemetry off, if you want it.'
printf '%s\n' '- Sandbox creation: set DOCKER_SANDBOXES_ROOT_SIZE=40g before creating the sandbox.'
