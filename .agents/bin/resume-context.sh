#!/usr/bin/env bash
# SessionStart (compact) hook: re-inject the unattended run context after compaction.
# Prints RESUME.md of the current task when FLOW_TASK_DIR and the file exist; otherwise nothing.
set -euo pipefail

f="${FLOW_TASK_DIR:-}/execution/unattended/RESUME.md"
if [ -n "${FLOW_TASK_DIR:-}" ] && [ -f "$f" ]; then
  cat -- "$f"
fi
exit 0
