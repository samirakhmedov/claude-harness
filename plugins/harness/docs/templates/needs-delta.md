# Needs delta

Written to `$TASK_DIR/research/needs-delta.md` (conventions section 14). It lists every host, package or tool that the task turned out to need and that the active environment does not provide. The flow never works around a block: no request is retried through another host, proxy or mirror, and nothing is installed by an agent. The owner acts on each row, and the column `owner action` depends on the active profile (`harness-doctor --profile`).

## Table

| host | reason | profile | owner action |
|---|---|---|---|
| `<host>` | <why the task needs it; the failed request, HTTP status or timeout> | host | allow host `<host>` in your network/proxy policy |
| `<host>` | <why the task needs it; the failed request, HTTP status or timeout> | sbx | `sbx policy allow network <host>` |

Rules:

- One row per host. The `profile` cell is the profile that produced the row; write only the row for the active profile.
- A host that reports `Approval required` is reviewed by the owner on the machine that runs the sandbox before any allow line applies.
- A package or tool row uses the package name in `host` and the install action of the active profile pack in `owner action`; an agent never installs it.
- In an unattended run each row is also appended to `execution/unattended/PARKED.md`, and the dependent part is marked `blocked-network`.
