# Needs list

Written to `$TASK_DIR/research/needs.md` (conventions section 14). It lists what the task needs in order to work. CLI tools come first. The owner approves the list; the flow installs nothing on the host.

## Preamble

On sbx the needs list is the input to the owner's network policy and to the in-VM provisioning manifest. Every host row becomes one `sbx policy allow network <host>` line that the owner runs on the host (for a port on the host, `sbx policy allow network localhost:<port>`). Every tool row names the manifest file it goes into (`resources/sbx/provision/apt-packages.txt` or `resources/sbx/provision/tools.lock`). No row asks the owner to run `sudo`.

Baseline hosts that are already allowed and must not be requested again: `api.anthropic.com`, `claude.ai`, `claude.com`, `platform.claude.com`.

Owner steps: the owner runs each `sbx command` line on the host, after reading `resources/sbx/OWNER-RUNBOOK.md`. Agents never run host commands.

Rows marked `provisional` could not be verified from documentation or from the VM; `flow-research` verifies them and records any change in `research/needs-delta.md`.

## Needs table

| item | kind (cli/host/permission) | why | link | pros | cons | sbx command |
|---|---|---|---|---|---|---|
| `<tool or host>` | cli | <why the task needs it> | <official source link> | <pros, neutral> | <cons, neutral> | `apt-packages.txt: <pkg>` |
| `<host>` | host | <why the task needs it> | <official source link> | <pros, neutral> | <cons, neutral> | `sbx policy allow network <host>` |

## Legacy macOS path only

Not used on sbx. Kept for the legacy owner-side path (`flow-init --legacy-macos`).

- The legacy profile is a KEY=VALUE file for `agent-sandbox.sh`, with only these twelve keys: `TASK_SUMMARY`, `TOOLS_BREW`, `TOOLS_NPM`, `TOOLS_PIP`, `ALLOW_DOMAINS`, `INSTALL_DOMAINS`, `ALLOW_BROWSER`, `ALLOW_SIMULATOR`, `ALLOW_GUI`, `STRICT_DNS`, `STRICT_TRUSTD`, `EXTRA_LOCAL_PORTS` (alias `AGENT_LOCAL_PORTS`).
- Limits that the parser enforces: the profile file is at most 4096 bytes, at most 64 lines, and each list key holds at most 32 items.
- Legacy owner consent: the owner creates the sandbox with the legacy host tooling and types the sandbox name. Agents never run elevated commands.
- Legacy needs table column: `profile line`, holding a line of the profile above.
