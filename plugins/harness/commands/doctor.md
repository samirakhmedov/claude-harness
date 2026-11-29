---
description: Read-only - print the host capability file as JSON (harness-doctor --json). Changes nothing.
allowed-tools: Bash
model: sonnet
---

# /harness:doctor

Read-only. This command carries no preflight: it must work on a host that has not been set up yet.

Run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-doctor" --json --plugin-root "${CLAUDE_PLUGIN_ROOT}"` through the Bash tool and print its stdout verbatim in one code block. Do not summarise, reformat or edit it, and write nothing.

If it exits with 10, the capability file is absent: say "run /harness:setup" and stop. For any other non-zero exit, report the exit code and the stderr text.
