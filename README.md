# claude-harness

A host-first agent workflow harness for Claude Code, published as one marketplace with two plugins that install independently.

| Plugin | Install id | What it gives you |
|---|---|---|
| `harness` | `harness@samirakhmedov-harness` | The core: a staged task flow (prepare, research, spec, plan, build, release), a step ledger that detects skipped steps, host capability setup and doctor, preflight, an owner inbox, a task board, an unattended driver, status, guards for destructive git and secrets, and hard rules. It works with no testing plugin installed. |
| `harness-testing` | `harness-testing@samirakhmedov-harness` | A device pool (lease, FIFO queue, TTL and heartbeat, build lock), a documented driver interface, drivers for Android, iOS (macOS only), Web and a `loopback` driver for CI, the driver conformance suite, and the `device-tester` agent. |

The marketplace is `samirakhmedov-harness`; its source is the GitHub repo `samirakhmedov/claude-harness` (private). The default profile is `host` (your Mac or Linux machine). The `sbx` profile (a sandbox VM) is optional and is detected by the doctor, never chosen by hand.

## Requirements

- Required: `claude` (Claude Code), `git`, `bash` (3.2 or newer, so the stock macOS shell works), `python3`, `jq`.
- Optional: `node` (Web driver), Xcode (iOS driver, macOS only), the Android SDK with `adb` (Android driver), `docker` (Linux test leg), `gh` (private repo login).
- Supported: macOS and Linux. Windows is not supported; use WSL2.

## Install

```bash
claude plugin marketplace add samirakhmedov/claude-harness
claude plugin install harness@samirakhmedov-harness
claude plugin install harness-testing@samirakhmedov-harness   # optional
```

Install only `harness` if you do not need devices. Both plugins are enabled per user by default; add `--scope project` to an install to enable a plugin for one project only. To try a branch before it is merged, add the marketplace as `samirakhmedov/claude-harness#<branch>`.

In scripts and CI set `CLAUDE_CODE_SYNC_PLUGIN_INSTALL=1` so the install finishes before the session continues:

```bash
CLAUDE_CODE_SYNC_PLUGIN_INSTALL=1 claude plugin install harness@samirakhmedov-harness
```

## Private repo access

The repo is private, so Claude Code needs git credentials that work without a prompt:

1. `gh auth login` (HTTPS), then `gh auth setup-git` so git uses the GitHub CLI as its credential helper.
2. Or an SSH agent with a key that can read the repo.
3. To force HTTPS clones when you use a token helper, set `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1`.

A bare `GITHUB_TOKEN` in the environment does not authenticate plugin installs by itself. Background auto-update of marketplaces runs without a terminal, so it needs a credential helper that answers without prompting (the `gh auth setup-git` helper does). `/harness:setup` checks git access and prints these commands when the check fails.

## Update and versions

```bash
claude plugin marketplace update samirakhmedov-harness
claude plugin update harness@samirakhmedov-harness
claude plugin update harness-testing@samirakhmedov-harness
```

Then restart the session, or run `/reload-plugins` inside it. Each plugin carries an explicit `version` in its manifest (first release `0.1.0`) and releases are tagged `vX.Y.Z`, so an update happens only when the version changes.

## First run

Run this once per machine, in any project:

```text
/harness:setup
```

It measures the host (tools, Xcode, Android SDK, Docker, drivers, network and git access), writes the capability file that every stage command reads, creates the data directory and the project folder `.tasks/_harness`, and shows what it proposes. It asks for consent for each item on its own: each install line (user-space installs only; lines that need administrator rights are printed for you to run yourself), the change to your user settings, the change to the project `.claude/settings.json`, and an optional pointer block in the project `CLAUDE.md`. A declined or unanswered question means nothing is done. Settings files are backed up with a timestamp before any write.

Afterwards `/harness:doctor` prints the capability file as JSON and changes nothing. Every stage command aborts with a clear message when the capability file is missing, stale or from another host: run `/harness:setup` again.

Anything the host cannot do (no Xcode, no Playwright, no Docker daemon) is recorded as DEFERRED with the exact command to run later. It is never a silent pass and never a failure.

## Commands

Core plugin `harness`:

| Command | What it does |
|---|---|
| `/harness:setup` | Measure the host, write the capability file, propose installs and settings changes, apply only what you approve. |
| `/harness:doctor` | Read-only: print the capability file as JSON. |
| `/harness:task "<brief>"` | Prepare, research, spec, plan and critique a task. Profiles `light` (default) and `full`; `--profile light\|full`, `--mode full\|lean`, `--skip ids`, `--unattended`, `--critic-cap N`, `--in-place`, `--task ID` to resume. |
| `/harness:project "<brief>"` | Turn one large brief into a prepared board: research, spec, a critiqued card graph, owner questions, access sweep and a readiness check; after your approval it creates the board and prints the launch line. Flags `--project ID` (resume), `--lane-prefix P`, `--max-cards N`. It prepares a board and never starts the run. |
| `/harness:build <TASK_ID>` | Run the approved plan wave by wave through executors, with pre-verify, optional device test, verifiers and owner checks. Resumable (`--from-wave N`). |
| `/harness:release <TASK_ID>` | End-to-end checks, acceptance testing, retrospective and the closing sequence. This is the only place a task becomes done. |
| `/harness:run <TASK_ID>` | Start the unattended driver: one fresh `claude` process per stage, with status files, a spending cap (`--max-usd N`), park and auth handling. A dry run is always shown first. |
| `/harness:run-card <ID>` | Run one board card end to end in the light profile; started by the card loop of the driver. |
| `/harness:inbox <TASK_ID>` | Pair your answers with the questions that unattended runs parked, and apply them. |
| `/harness:status` | Read-only one-screen view of tasks, stage, heartbeat, parked items, inbox and device pool. |
| `/harness:plan-summary`, `/harness:review-diff`, `/harness:web-research`, `/harness:worktree-open`, `/harness:caveman`, `/harness:security` | Utility commands. |

Testing plugin `harness-testing`:

| Command | What it does |
|---|---|
| `/harness-testing:pool` | Actions: `drivers`, `board`, `capacity`, `release <task>`, `register`, `check <driver_dir>`. With no action it lists drivers and the lease board. |

The same logic is available as plain scripts under each plugin's `bin/` (for example `harness-doctor`, `harness-status`, `harness-board`, `harness-inbox`, `harness-lease`), so nothing depends on a chat session.

### Unattended runs, inbox and board

`/harness:run <TASK_ID> --max-usd N` runs the stages in the background and writes `execution/unattended/STATUS.md` in the task folder (first line `STATE: ...`). When a run cannot decide something it parks the question in the task inbox and stops with a `NEEDS-OWNER` marker; a desktop notification tells you. Answer with `/harness:inbox <TASK_ID>`, then restart the run. Without a spending cap a run refuses to start unless you pass `--allow-unbudgeted`. An empty file named `STOP` in `execution/unattended/` ends a run at the next check. `harness-board` keeps an optional file-based board of cards (one markdown file per card) for the card loop. `/harness:project` prepares such a board from one large brief and prints the `harness-run --cards` line to start it by hand; the stages, the readiness block and the estimate rules are in `plugins/harness/docs/project-flow.md`.

## Testing plugin: pool and drivers

The pool hands out devices through drivers and knows nothing about any platform. Bundled drivers:

| Driver | Reaches | Needs |
|---|---|---|
| `android` | emulators and attached devices | `adb` (Android SDK) |
| `ios` | iOS simulators (`xcrun simctl`) | macOS with Xcode |
| `web` | a browser through Playwright | `node` and Playwright |
| `loopback` | a fake device for CI and tests | nothing |

An unusable driver is DEFERRED, never a failure. On a fresh Mac, the Web driver reports unusable until Playwright is installed, which is an owner action:

```bash
npm i -D playwright && npx playwright install chromium
```

The harness never boots, installs into or kills a device or emulator you did not ask it to; live device checks are DEFERRED for you to run.

Drivers are discovered by name in this order: `$HARNESS_DRIVER_DIRS`, the project's `.harness/drivers/*/`, `$HARNESS_HOME/drivers/*/`, then the registry written by `register`. To add a device kind (a real phone, another emulator, a remote farm, a manual device) write a driver directory with `driver.json` and an executable `driver`; no core or pool change is needed. The recipe is `plugins/harness-testing/docs/driver-authoring.md` (see also `driver-interface.md` in the same folder). Check a driver, including one kept in your own project, with the conformance suite shipped in the plugin:

```bash
harness-driver-check <driver_dir> [--stubs DIR] --expect-usable
```

`--stubs DIR` puts fake tools first on `PATH` so the run touches no hardware; `--expect-usable` makes an unusable `detect` fail instead of passing vacuously. From a session, `/harness-testing:pool check <driver_dir>` runs the same suite.

## Development

Work on the plugins in a checkout of this repo:

```bash
claude --plugin-dir ./plugins/harness
claude --plugin-dir ./plugins/harness-testing    # in a second session, or add it as another --plugin-dir
```

Inside the session `/reload-plugins` picks up edits without a restart. Repo checks (they make no model call):

```bash
bash tools/check-plugins.sh        # manifests, JSON, component paths, claude plugin validate
bash tools/check-portability.sh    # bash 3.2 and macOS/Linux portability lint
bash tools/tests/run.sh            # the test suite; HARNESS_TEST_ONLY=<prefix> runs a subset
bash tools/sync-shared.sh --check  # the shared libraries vendored into the testing plugin are in sync
```

Scripts target `/bin/bash` 3.2 on macOS and GNU bash on Linux. The Linux leg runs the same tests inside a locally built GNU userland image; it needs network for the build and a running Docker daemon:

```bash
docker build -t harness-test-linux:local -f tools/docker/linux-test.Dockerfile tools/docker
bash tools/docker-leg.sh
```

`tools/docker-leg.sh` never pulls or builds. When Docker, its daemon or the image is missing it prints a single DEFERRED line with the command to run and exits 0.

## Owner-only actions

These are never done by the plugins or by an agent:

- Pushing, tagging (`vX.Y.Z`) and merging this repo.
- Installing the plugins into your real Claude configuration and running `/harness:setup` and `/harness:doctor` in a second project to confirm the install.
- Logging in to GitHub (`gh auth login`, `gh auth setup-git`).
- Installing Playwright, starting emulators or simulators, running live device checks, building the Docker image (all DEFERRED until you run them).
- Any install line that needs administrator rights.

## Unsupported

Windows is not supported (use WSL2). Claude Code versions older than the minimum that `/harness:setup` reports are not supported. If you used the earlier single-directory workflow, see `plugins/harness/docs/migration.md` for the mapping to the new commands.
