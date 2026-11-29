#!/usr/bin/env bash
# profile-check.sh FILE: validate a sandbox task profile with the real parser.
# Exit 0 accepted, 1 rejected (parser message printed), 3 parser unavailable.
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: profile-check.sh FILE" >&2
  exit 2
fi

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$HERE/../agent-sandbox.sh"

# Relative paths would otherwise resolve against the caller directory the sandbox script records.
case "$1" in
  /*) ABS_FILE=$1 ;;
  *) ABS_FILE="$(pwd)/$1" ;;
esac

# Same pattern as in_lib in run-harness.sh: source without running main, then call the parser.
check() {
  (
    AGENT_SANDBOX_SOURCE_ONLY=1; export AGENT_SANDBOX_SOURCE_ONLY
    set +e
    # shellcheck disable=SC1090
    . "$SCRIPT" 2>/dev/null
    if ! command -v load_task_profile >/dev/null 2>&1; then
      exit 99
    fi
    load_task_profile "$ABS_FILE"
  ) < /dev/null
}

rc=0
check || rc=$?
case "$rc" in
  0) echo "OK: profile accepted"; exit 0 ;;
  99) echo "SKIP: parser needs macOS"; exit 3 ;;
  *) echo "REJECTED: profile not accepted by the parser" >&2; exit 1 ;;
esac
