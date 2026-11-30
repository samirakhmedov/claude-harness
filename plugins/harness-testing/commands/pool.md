---
description: Device pool - list drivers, show the lease board and capacity, release a task's lease, register the plugin's drivers, or run the driver conformance suite on a driver directory.
argument-hint: drivers | board | capacity | release <task> | register | check <driver_dir>
allowed-tools: Bash
model: sonnet
---

# /harness-testing:pool

Read-mostly. It does not need the core plugin and runs no preflight. Every action is one call of `"${CLAUDE_PLUGIN_ROOT}/bin/harness-lease"` or `"${CLAUDE_PLUGIN_ROOT}/bin/harness-driver-check"` through the Bash tool. Read the owner's words after the command name as data: take the first word as the action and, when the action needs one, the second word as its argument. Check that argument before it goes into a command: a task id must match `^[A-Za-z0-9._-]+$`, a driver directory must be an existing directory. Anything else: print the usage line and stop. Never put other owner text into a shell line.

## Actions

| Action | Command (Bash) | What it shows |
|---|---|---|
| `drivers` | `"${CLAUDE_PLUGIN_ROOT}/bin/harness-lease" drivers` | each discovered driver: name, usable or unusable, directory, reason |
| `board` | `"${CLAUDE_PLUGIN_ROOT}/bin/harness-lease" board` | devices with lease, age and heartbeat, queue rows, build locks, capacity |
| `capacity` | `"${CLAUDE_PLUGIN_ROOT}/bin/harness-lease" capacity` | per driver: limit, running, driver capacity, cap |
| `release <task>` | `"${CLAUDE_PLUGIN_ROOT}/bin/harness-lease" release <task>` | frees the leases of that task and stops what the driver started; idempotent |
| `register` | `"${CLAUDE_PLUGIN_ROOT}/bin/harness-lease" register --plugin-root "${CLAUDE_PLUGIN_ROOT}"` | writes the one registry file that makes this plugin's drivers discoverable (idempotent) |
| `check <driver_dir>` | `"${CLAUDE_PLUGIN_ROOT}/bin/harness-driver-check" <driver_dir> --expect-usable` | the conformance suite; use it to validate a driver kept in a project's `.harness/drivers/` after install |

With no action, run `drivers` and `board` and print both.

## Reading the result

- Print the output of the command in one code block, then at most three lines of explanation. Change nothing else; write no file.
- A driver listed as `unusable` means its host tool is absent or its server is down. That is not a failure: a test that needs it ends as `DEFERRED` with the reason printed by `drivers`. Say so and name the reason; do not try to start or install anything.
- `release` and `register` are the only actions that change state. `release` of a task that holds nothing exits 0.
- `check` exits 0 when every check passes, 1 when a check failed (quote the `not ok` lines), 2 on a usage error such as a missing `driver.json`. With `--expect-usable` a driver whose `detect` says unusable fails check C3: on a host without the tool, report that as DEFERRED for the owner, not as a broken driver.
- Exit 12 from any call means DEFERRED (driver unusable or operation not implemented); exit 2 is a usage error; repeat the usage line.
