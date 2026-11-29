#!/usr/bin/env bash
# Owner-run status watcher (macOS host). It reads the first line of
# execution/unattended/STATUS.md and checks the NEEDS-OWNER marker, prints the
# state, and on macOS shows a notification with FIXED text only; on any other
# OS the same fixed text goes to stdout. File content is never interpolated
# into a notification or a command line.
set -euo pipefail

usage() {
  echo "usage: watch-status.sh <task-dir> [--once]" >&2
}

[ $# -ge 1 ] || { usage; exit 2; }
task_dir="$1"
shift
once=0
while [ $# -gt 0 ]; do
  case "$1" in
    --once)
      once=1
      shift
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage
      exit 2
      ;;
  esac
done
[ -d "$task_dir" ] || { echo "task directory not found" >&2; exit 2; }

unattended="$task_dir/execution/unattended"
status_re='^STATE: (RUNNING|WAITING-USAGE-LIMIT|AUTH-EXPIRED|PARKED|DONE|FAILED)$'

can_notify=0
if [ "$(uname -s)" = "Darwin" ] && command -v osascript >/dev/null 2>&1; then
  can_notify=1
fi

notify_owner() {
  # Fixed text only: no argument, no file content.
  if [ "$can_notify" -ne 1 ]; then
    printf '%s\n' 'The sandbox run needs you. Check the run status.'
    return 0
  fi
  osascript -e 'display notification "The sandbox run needs you. Check the run status." with title "Claude sandbox"' >/dev/null 2>&1 || true
}

last=""
while true; do
  if [ -f "$unattended/STATUS.md" ]; then
    first=$(head -n 1 "$unattended/STATUS.md" 2>/dev/null || true)
    if [[ "$first" =~ $status_re ]]; then
      state="${BASH_REMATCH[1]}"
    else
      state="UNRECOGNISED"
    fi
  else
    state="NO-STATUS"
  fi

  owner="no"
  if [ -e "$unattended/NEEDS-OWNER" ]; then
    owner="yes"
  fi

  if [ "$state" != "$last" ]; then
    printf 'STATE: %s  NEEDS-OWNER: %s  (%s)\n' "$state" "$owner" "$(date -u +%H:%M:%SZ)"
    case "$state" in
      PARKED|AUTH-EXPIRED) notify_owner ;;
    esac
    last="$state"
  fi

  case "$state" in
    DONE|FAILED) exit 0 ;;
  esac
  if [ "$once" -eq 1 ]; then
    exit 0
  fi
  sleep 30
done
