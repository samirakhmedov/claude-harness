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
| `/harness:direction <bootstrap\|check\|report> [--project ID]` | Owner command for the project direction: `bootstrap` drafts pages and runs one approval sweep, `check` compares the whole tree with the approved pages, `report` prints the report text. It commits nothing. |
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

## Retrospective: harness-retro

`plugins/harness/bin/harness-retro` scans the history of your own work (projects, Claude sessions, build caches) and writes a report of what it found: coverage, usage, failures, quality, git activity, permissions and efficiency. It only reads the history it scans, makes no network call and makes no model call except in `narrate`, and it skips secret paths (`.env*`, `id_rsa*`, `secrets`, `.keys`, `.ssh`, `.aws`, `.kube`, `.gnupg`, `.config/gh`, `*.pem`, `*.key`, `*.jks`). It needs `python3` and `git`; when one is absent it prints a DEFERRED line and exits 1. Sealed `.zst` streams also need `zstd`; without it the affected input is reported as `DEFERRED (tool-absent:zstd)`.

| Subcommand | What it does |
|---|---|
| `harness-retro collect <collector> --out <dir>` | Runs one collector and writes its fragment into `--out`, creating the directory with `mkdir -p`. Collectors: `coverage usage failures quality git permissions efficiency`. |
| `harness-retro report --fragments <dir>` | Builds the report from a fragments directory, which must already exist (else exit 1). Writes `retro.md` and `retro-metrics.json`. |
| `harness-retro run` | Runs the seven collectors in the order above, then the report, then writes the input manifest. It never calls `narrate`. |
| `harness-retro compare <runA> <runB>` | Read-only comparison of two run directories: exit 0 when equal, exit 1 on a difference. |
| `harness-retro narrate` | Adds the model-written narrative to the report. Takes no argument. |

Exit codes: 0 success, 1 refusal, missing module, failed module or absent tool, 2 usage or bad environment.

The roots it reads are `$HOME/Projects`, `$HOME/.claude/projects`, `$HOME/.gradle`, `$HOME/.android` and the Xcode root given by `HARNESS_RETRO_XCODE_ROOT` (an absolute path; unset means no Xcode root); the harness data directory is also read under its own label. Gradle, Android and Xcode are read for sizes and log names only, and coverage lists names and sizes and never reads project file content.

The output directory is `$HARNESS_HOME/retro/<date>/`, where the date is UTC and an unset `HARNESS_HOME` falls back to `${XDG_STATE_HOME:-$HOME/.local/state}/harness`. It holds `retro.md` (findings, coverage, ranked problems, cost breakdown, recommendations and the narrative) and `retro-metrics.json` (the machine-readable baseline); `run` also writes `fragments/` and `input-manifest.jsonl`. `report`, `run` and `narrate` refuse with exit 1 and write nothing when the output tree is inside a git work tree or inside a scanned root. `collect` is not covered by that check and writes wherever `--out` points, and `compare` writes nothing. The tool's own `$HARNESS_HOME/retro` tree is excluded from every walk and from the manifest. Optionally `HARNESS_RETRO_PRICES` names a price file; when it is absent or invalid, costs stay null with a reason and are never zero.

`narrate` is the only step that calls a model. It needs `run` to have written `retro.md` and `retro-metrics.json` first, and `HARNESS_RETRO_TASK_DIR` naming a task directory that holds `execution/live-budget.json`. Each call is metered with the `p45` key, and the narrative is capped at 3 USD per project, API-equivalent, counted cumulatively across runs.

To check that a run is reproducible, run `harness-retro run` twice and compare. A second run on the same UTC date overwrites the first output directory, so copy the first one aside in between:

```bash
harness-retro run
cp -R "$HARNESS_HOME/retro/<date>" "$HARNESS_HOME/retro/<date>-run1"
harness-retro run
harness-retro compare "$HARNESS_HOME/retro/<date>-run1" "$HARNESS_HOME/retro/<date>"
```

`compare` has three outcomes. Equal: exit 0. The manifests are identical but `retro-metrics.json` differs: exit 1 with `differs: retro-metrics.json`. The manifests differ: exit 1, the changed or only-in paths are listed, there is no verdict and the metrics are not compared. `input-manifest.jsonl` holds one `[label, relative_path, size, mtime_ns]` row per input file, plus the price file and `fragments/replay-verdicts.json` when they exist. The global git config is a known unlisted input, so an equal manifest means equal listed inputs and not a proof of a byte-identical world. The check is a manual two-step, not automatic.

Replay is not a `harness-retro` subcommand. It is the separate script `tools/e2e/retro-replay.sh`, which you run live. It replays exactly 5 distinct task ids under an old and a new settings file and writes one results file:

```bash
TASK_DIR=<task dir> bash tools/e2e/retro-replay.sh --proposal <id> --old-settings <file> --new-settings <file> --set-dir <dir> [--out <dir>] <id1> <id2> <id3> <id4> <id5>
```

`--set-dir` holds one brief `<id>.md` per task id. Preconditions: the tools `claude`, `jq`, `python3` and `git`; `$TASK_DIR/execution/live-budget.json`; a `LIVE-CLAUDE-CALLS:` line with `p46=<n>`, n above 0, in `research/answers.md` under `$TASK_DIR`; and a results file that does not exist yet, because a replay is never repeated. One budget take with the `p46` key precedes each model call. The runner caps spending at 50 USD for both arms together and 5 USD per call.

The runner never runs the accept step. The results file it writes is read by the acceptance step in `plugins/harness/lib/retro-accept.sh`, which accepts a signal when the new value stays within a relative 10 percent margin of the old one (higher-is-better: new at least 0.9 times old; lower-is-better: new at most 1.1 times old; the boundaries are accepted) for every signal present, and when old plus new `total_cost_usd` is at most 50 USD for both arms (exactly 50 is accepted). It writes `replay-verdicts.json`, which maps each proposal id to `accepted` or `unverified`, into the fragments directory. `report` marks a recommendation accepted only on the exact string `accepted`; every other recommendation stays unverified.

Owner steps for the first real pass: run `harness-retro` from the main working tree of the repository, outside the card loop (this is your procedure, no code enforces it), read the first report, pick the 5 replay tasks from it and record the five ids in the project answers, then run `tools/e2e/retro-replay.sh` live with `execution/live-budget.json` present in `$TASK_DIR`.

## Project direction: harness-direction

`plugins/harness/bin/harness-direction` handles the direction pages of a project, one page per aspect (architecture, testing and so on) in `docs/direction/`, or in the directory named by the key `pages_dir` in the `flow-config.json` of the project directory; `page write`, `record` and `merge-page` write pages, and `record` also writes the decision records; no other subcommand writes either. The step `release.direction-promote` runs `record`, and `harness-merge` runs `merge-page`.

| Subcommand | What it does |
|---|---|
| `harness-direction applicable --tree DIR (--task-dir DIR \| --project-dir DIR) [--drafts \| --uncommitted \| --pages-dir]` | prints `yes` or `no`, whether the tree has a direction (an approved page, now or at the merge base); a flag instead lists draft pages, uncommitted approved pages or the pages directory; needs bash, jq and git, no python3 |
| `harness-direction page write --tree DIR [--task-dir DIR \| --project-dir DIR] <candidate>...` | lints every candidate and writes the pages; any finding leaves every page unchanged; silent on success |
| `harness-direction record --tree DIR --task-dir DIR` | writes the choices of a task (rows of `execution/aspect-decisions.md` and owner answers of the inbox archives) into the pages of the tree, with one decision record each below `<pages dir>/decisions/`; a choice that needs an owner answer and has none, a secret or a lint finding leaves every file unchanged and exits 1; silent on success |
| `harness-direction merge-page <base> <main> <card>` | three-way merge of one page by entry, which `harness-merge` passes to git as the merge driver; `<main>` is replaced only on exit 0; a conflict exits 1 |
| `harness-direction report --tree DIR [--task-dir DIR \| --project-dir DIR] [--diffs FILE]` | prints the direction block of a night report: agent decisions, waiting decision requests, rules with no check and the diffs file; writes no file and prints nothing when the tree holds no approved page |
| `harness-direction aspects` | prints the merged core and pack aspect data as JSON |
| `harness-direction census --tree DIR` | prints one JSON object describing the tracked files and manifests of a git checkout; runs no build tool and makes no network request |
| `harness-direction context --tree DIR (--task-dir DIR \| --project-dir DIR) <path>...` | prints the approved pages that govern the paths (`**` selects all), without superseded entries |
| `harness-direction cite-check --tree DIR (--task-dir DIR \| --project-dir DIR) [--open-points] <file>...` | checks the `<aspect-id>#<entry-id>` citations of plan parts and decomposition files; findings are `cite` and `open-point` lines and the exit code is 1 |
| `harness-direction check --tree DIR [--task-dir DIR [--pending] \| --project-dir DIR]` | compares the tree with the approved pages (page lint, removed pages, structure, recorded facts, rule tools and imports, governed documents); writes no page; with `--task-dir` appends its findings to `execution/direction-findings.jsonl`; `--pending` needs `--task-dir` and lists covered findings as `pending`; a `blocked` finding exits 1; runs no project build code |

Every subcommand except `applicable` needs python3 3.11 or later: an older one exits 2, and an absent one prints a DEFERRED line and exits 1. Exit codes are 0 for clean, 1 for findings or refusal, and 2 for usage or missing input.

The usage text lists further subcommands that are not built yet; they exit 1.

- `/harness:direction bootstrap` drafts pages from the history of the project and asks you to approve each draft page, change it or mark it as not applying.
- `/harness:direction check` compares the whole tree with the approved pages and fixes nothing.
- `/harness:direction report` prints the report text of `harness-direction report`.

`--project ID` selects that project's pages directory and answers, and the command commits nothing.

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
