# Flow guide

The flow is the large-task path next to `plan-task` and `execute-task`. Shared contracts live in `.agents/docs/workflow-conventions.md` (section 14 for the stages, section 17 for modes and unattended runs); that document wins on any disagreement. Everything is in English.

The flow runs inside a Docker AI Sandboxes microVM (`sbx`). The macOS sandbox of the earlier design is legacy and kept; see "Legacy macOS sandbox".

## Stages

| # | Stage | Command | Output |
|---|---|---|---|
| 0 | init (optional, legacy owner-side) | `flow-init` | legacy macOS path only: `research/00-scope.md`, `research/04-harness.md`, `answers.md`, `needs.md`, `harness/profile.proposed`, `handoff/init.md`, `bundles/<TASK_ID>/` |
| 1 | research (first command on sbx) | `flow-research` | `research/NN-<topic>.md`, `research/raw/`, `needs-delta.md`, `handoff/research.md` |
| 2 | spec | `flow-spec` | `specs/`, `research/spec.md`, `plan/agile.md`, `handoff/spec.md` |
| 3 | build | `flow-build` | executed plan, `verification/`, `handoff/build.md` |
| 4 | release | `flow-release` | `release/` reports, `handoff/release.md` |

On sbx, stage 1 is the first command. `flow-research` runs inside the sbx VM and bootstraps the init stage itself, so no owner-side command precedes it. Each stage ends with the critic gate and a handoff file, unless its critic step is skipped (conventions section 17). Web requests, downloads and resource extraction happen only inside the VM, on hosts allowed by `sbx policy`.

Lean mode (the default inside the VM) skips the steps marked skippable in conventions section 17, for example the extra specs, the Agile map and the stage critics. `--mode full` runs them all.

## Session rule

One session per stage. A stage starts only from the previous handoff file plus the artefacts it names; chat history is never an input. The harness cannot force a fresh session, so this is a convention: after a stage prints its continue instruction, open a new session. The unattended driver `.agents/bin/flow-run.sh` starts a fresh `claude -p` process per stage, so the rule holds without a person (conventions section 17).

## Question and answer format

Questions put to the owner are neutral:

- each question has options; each option carries `label`, `links`, `pros`, `cons` and `facts`;
- at most 4 questions per call;
- the agent states no preference: no marked option, no preferred-first ordering, no advice wording of any kind.

In unattended runs no question is asked: a blocking question is parked in `execution/unattended/PARKED.md` and a non-blocking one becomes a recorded assumption (conventions section 17).

## Needs list

`research/needs.md` lists what the task needs (tools, hosts, ports, access) on the legacy path. CLI tools come first: prefer an existing command-line tool over a library or a service when both meet the need. The research stages install nothing; the owner decides what to provide. In the build stage the orchestrator installs only recorded packages (conventions section 17).

## Where each stage runs

- All four stages run inside the sbx VM, in the project directory, which is mounted directly into the VM. The task directory is the one copy: there is no bundle, export or import step.
- Interactive use: start Claude in the project directory with `sbx run`, then run each stage command with the TASK_ID. Each stage's session check (conventions section 14, item 5) stops when the session root or the named agents are wrong.
- Unattended use: the driver always runs stages unattended, each as a fresh process, for example `bash .agents/bin/flow-run.sh --mode lean --brief-file <file> <TASK_ID>`, started inside the VM as the owner runbook describes.
- Watch progress from the host by reading `.tasks/<TASK_ID>/execution/unattended/STATUS.md`; its first line is the state.
- Host-side acts (create the sandbox, network policy, host emulator, login, `caffeinate`) are owner-only. Agents never perform them.

## Container wording

The sbx sandbox is a Docker AI Sandboxes microVM. The VM is the boundary. Inside it `sudo` is allowed only for package installs recorded in `resources/sbx/provision/`, enforced by the `sudo-guard.sh` hook (conventions section 14, sandbox rule). The earlier macOS dedicated-user sandbox is legacy; see "Legacy macOS sandbox".

## Owner steps

The owner steps are kept in one place: `resources/sbx/OWNER-RUNBOOK.md`. Read it before the first run; it lists every host command, the probes D1 to D18 and the recovery steps. In short:

1. Read `resources/sbx/OWNER-RUNBOOK.md` and follow its section for creating the sandbox, the network policy and the host emulator.
2. Start the run from the project directory, interactively with `sbx run`, or unattended with the driver command in "Where each stage runs".
3. Watch `.tasks/<TASK_ID>/execution/unattended/STATUS.md`. On `STATE: PARKED` or `STATE: AUTH-EXPIRED` (marker `NEEDS-OWNER` present) read `PARKED.md` and follow the runbook.
4. Nothing needs exporting on sbx: the project directory is the working copy.

## DEFERRED

These cannot be verified on the Linux authoring host and are reported with their exact command:

- sbx host and VM probes: listed with their exact commands in `resources/sbx/OWNER-RUNBOOK.md` (D1 to D18).
- shell lint: `shellcheck -S warning .agents/bin/*.sh resources/sbx/host/*.sh` on the owner's host (D12); `shellcheck` is absent on the authoring VM.
- macOS sandbox behaviour: see "Legacy macOS sandbox".

## Troubleshooting

| Situation | Action |
|---|---|
| A stage failed its critic gate | Re-run the same stage command with the TASK_ID; it resumes from the last iteration. |
| Research needs a fresh start | Re-run `flow-research` in the sbx VM with the TASK_ID and ask for a new iteration; earlier answers stay in `research/answers.md`. |
| A host is blocked in the sandbox | Read `research/needs-delta.md`, then run the listed `sbx policy allow network <host>` on the host. If sbx reports `Approval required`, the owner runs `sbx policy approval ls`, then `sbx policy approval respond <approval-id> --option <option-id>`. |
| Run parked (`STATE: PARKED`, exit 20) | Read `execution/unattended/PARKED.md`, record the answer in `research/answers.md`, remove `execution/unattended/NEEDS-OWNER`, then re-run `flow-run.sh <TASK_ID>`; it resumes from the stage in `state.json`. |
| Login expired (`STATE: AUTH-EXPIRED`, exit 21) | On the host run `sbx exec -it <name> claude` and type `/login` inside the VM, then remove `NEEDS-OWNER` and re-run `flow-run.sh <TASK_ID>`. |
| Usage limit (`STATE: WAITING-USAGE-LIMIT`) | Nothing to do: the driver resumes at `resume_after` shown in `STATUS.md`. To stop the run, create `execution/unattended/STOP`. |
| Verification fails during build | The fix loop re-enters `flow-build` for the failing wave. |
| A spec gap is found in build or release | The fix loop re-enters `flow-spec`, then `flow-build` again. |
| Release finds defects | Fixes go to `release/fixes.md`, then re-run `flow-build`, then `flow-release`. |

## Legacy macOS sandbox

Legacy and kept (open question OQ-7; deletion is a later owner decision): `resources/user-agent/**`, `flow-init`, `flow-bundle.sh`, `bundles/<TASK_ID>/`, `harness/profile.proposed`, the twelve profile keys and `IMPORT-REFRESH.log`. The sbx path above does not use them. Nothing in them is edited by this guide.

Profile (legacy): the whitelist has exactly twelve keys: `TASK_SUMMARY`, `TOOLS_BREW`, `TOOLS_NPM`, `TOOLS_PIP`, `ALLOW_DOMAINS`, `INSTALL_DOMAINS`, `ALLOW_BROWSER`, `ALLOW_SIMULATOR`, `ALLOW_GUI`, `STRICT_DNS`, `STRICT_TRUSTD`, `EXTRA_LOCAL_PORTS` (alias `AGENT_LOCAL_PORTS`). Limits: 4096 bytes, 64 lines, 32 items. Flags take `0` or `1`; hosts are exact with no leading dot; no duplicate keys, no symlink, printable bytes only. The sandbox name matches `^[a-z][a-z0-9-]{0,19}$`. Baseline hosts, always open: `api.anthropic.com`, `claude.ai`, `claude.com`, `platform.claude.com`. Details: `.agents/docs/flow/topics/research-harness.md`. Optional pre-check: `resources/user-agent/tests/profile-check.sh FILE` (exit 0 accepted, 1 rejected, 3 parser unavailable).

Owner consent (legacy): the owner reviews the proposal and runs `sudo ./agent-sandbox.sh create NAME --profile FILE`, typing the sandbox name at the consent prompt. The owner then runs `sudo ./agent-sandbox.sh audit NAME`.

Legacy owner steps:

1. Run `flow-init "<brief>"` (or with a TASK_ID). It ends with `flow-bundle.sh`. Review `harness/profile.proposed`.
2. Create: `sudo ./agent-sandbox.sh create NAME --profile FILE`, then `sudo ./agent-sandbox.sh audit NAME`.
3. Import the bundle: `sudo ./agent-sandbox.sh import NAME bundles/TASK_ID` (the path must be inside your home and not hidden).
4. Run `sudo ./agent-sandbox.sh lock NAME`.
5. Start `sudo ./agent-sandbox.sh run NAME`, which starts Claude in the import holding `.claude/agents`. Run `/flow-research TASK_ID`, then `/flow-spec`, `/flow-build`, `/flow-release` in fresh sessions. Watch with `sudo ./agent-sandbox.sh watch NAME`.
6. Owner-side edits after the import reach it with `sudo ./agent-sandbox.sh refresh NAME <project root> <PATH>...`. For Android tasks on macOS, `resources/user-agent/bootstrap/android-macos.sh` installs and probes the toolchain (`resources/user-agent/toolchains/android-macos.md`).
7. Export results: `sudo ./agent-sandbox.sh export NAME`, then reconcile `state.json` owner-side.

Legacy stage details: `flow-init` runs owner-side on this Linux VM (scoper and harness topic, documentation pages only). `flow-bundle.sh` copies the canon, the task directory, the empty stage directories, a sandbox `CLAUDE.md` and `BUNDLE-MANIFEST.txt`, refuses symlinks, secret-looking files and token patterns, and never copies `agent-sandbox.sh`. Stages then run inside the sandbox user after the import, and results return with `export`.

Other legacy subcommands: `attach`, `url`, `token`, `allow`, `unlock`, `update`, `setpw`, `stop`, `status`, `destroy`, `list`.

Container wording (legacy): the sandbox is a dedicated macOS user. For untrusted code a Tart VM is the stronger option noted in the sandbox escalation plan. Docker or Apple `container` as a second backend would be a separate task.

Legacy DEFERRED items: macOS sandbox behaviour (`sudo ./agent-sandbox.sh audit NAME` and the manual rows of the sandbox test checklist); tmux (`tmux -V`; the macOS run and watch need tmux 3.3 or newer); `import` of the bundle on macOS (`sudo ./agent-sandbox.sh import NAME bundles/TASK_ID`).
