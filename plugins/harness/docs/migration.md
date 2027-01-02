# Migration from the legacy workflow to the harness plugin

This document maps every legacy command, script and removed item to its replacement, and records how each of the eighteen catalogued conflicts (C1 to C18) was resolved, with a command that proves it. `tools/check-parity.sh` reads this file: it requires every legacy command and script to be listed below, and it runs the check command of every disposition row. The check commands touch only the plugin, `CLAUDE.md` and the test fixtures, so they keep passing after the legacy tree is deleted.

## Command mapping

The first column holds the legacy name, the second the new command, the third the flag differences. Existing short commands keep working until the cutover; after it only the new names exist.

| Old name | New name | Flag differences |
|---|---|---|
| `plan-task` | `/harness:task` (profile `light`, the default) | The brief is the positional text. New flags: `--profile light\|full`, `--mode full\|lean`, `--skip ids`, `--unattended`, `--critic-cap N`, `--in-place`, `--task ID` (resume). The worktree is created by stage `prepare`, not by the command body. The command never sets the task to done. |
| `flow-research` | `/harness:task --profile full` | `--from-brief` and `--brief-file` are gone: the brief is the positional text. `--mode`, `--skip`, `--unattended`, `--critic-cap` are kept. |
| `flow-spec` | `/harness:task --profile full` | No separate command: one invocation runs prepare, research, spec and plan; a resumed task (`--task ID`) re-enters at the earliest stage whose phase is not done. The plan work runs inside the spec window of the full profile (the plan work comes before the two spec steps that read the plan). |
| `execute-task` | `/harness:build` | `--max-parallel` default 4 becomes 2 (read from the ladder). `--from-wave`, `--verify-each-wave` and `--unattended` are kept; `--allow-high-risk` and `--in-place` are new; `--auto` is gone. |
| `flow-build` | `/harness:build` | `--mode`, `--skip` and `--critic-cap` are read from the task's `flow-config.json` written by `/harness:task`; `--max-parallel` (default 2) and `--unattended` are kept; `--auto` is gone. |
| `flow-release` | `/harness:release` | `--mode`, `--skip` and `--critic-cap` come from `flow-config.json`; `--unattended` is kept; `--uat run\|defer` and `--ablation` are new. This stage is the only place a task becomes done, for the light profile too. |
| `task-status` | `/harness:status` | Read-only one-screen view of all tasks; no TASK_ID is required. |
| `review-diff` | `/harness:review-diff` | Same flags. |
| `plan-summary` | `/harness:plan-summary` | Same flags. |
| `web-research` | `/harness:web-research` | Same flags. |
| `worktree-open` | `/harness:worktree-open` | Same flags. |
| `caveman` | `/harness:caveman` | Same flags. |
| `security` | `/harness:security` | Same flags. |
| `flow-init` | none | No successor. The `--legacy-macos` and `--sandbox NAME` flags are gone. The host is measured by `/harness:setup`, the profile by the preflight, the scope by the `init.scope` step inside stage `prepare`. |

New commands without a legacy name: `/harness:setup`, `/harness:doctor`, `/harness:run` (unattended driver), `/harness:inbox` (owner questions).

## Script mapping

| Old script | New | Notes |
|---|---|---|
| `flow-run.sh` | `harness-run` | `--model M` pins the session model; fail-closed spending cap (`--max-usd`); exit codes 0, 1, 2, 3, 20, 21 are documented in its header. |
| `serial-run.sh` | `harness-lock` | `harness-lock <name> -- <command>` serialises tools that share one cache. |
| `probe-sandbox.sh` | `harness-doctor` plus the android pack | Capabilities are measured by the doctor and written by `/harness:setup`; Android specifics live in `packs/android`. |
| `sudo-guard.sh` | `harness-guard` | Matches only a command whose first word is the elevation word; text inside quoted arguments and `ssh` or `scp` payloads is not matched. |
| `resume-context.sh` | `harness-resume` | Writes the resume context for a stopped run. |
| `adb-connect.sh` | `packs/android/sbx/adb-connect.sh` | Moved unchanged into the android pack. |
| `net-preflight.sh` | `packs/android/sbx/net-preflight.sh` | Moved unchanged into the android pack. |

## Removed at cutover

The cutover wave deletes these after the owner tags `legacy-final`; each stays recoverable from the tag.

| Removed | Replacement |
|---|---|
| `flow-init` command | none; scope is the `init.scope` step of stage `prepare` |
| `resources/user-agent/**` (legacy macOS sandbox kit) | `plugins/harness/profiles/sbx` and the host profile |
| `bundles/` (import-ready copies) | none; the plugin is installed, not copied |
| `IMPORT-REFRESH.log` handling | none |
| the twelve legacy profile keys of the retired init stage | the capability file written by `/harness:setup` and the profile pack printed by the preflight |
| `harness/profile.proposed` | none |
| `phases.flow_init` requirement | none; old `state.json` files keep the key, new tasks do not write it |
| `.agents/` (commands, scripts, docs) and the `.claude/` symlinks and legacy agents | `plugins/harness` (commands, bin, docs, agents) |
| `resources/sbx` | `plugins/harness/profiles/sbx` and `plugins/harness/packs/android` |

## Conflict dispositions

One row per conflict of the catalogue, plus the scratch-policy row. The last cell is one command, run from the repository root, that must exit 0. A pipe inside a check command is written `\|` here and turned back into `|` by the checker. No check reads the legacy tree.

| Id | Conflict | Disposition | Check |
|---|---|---|---|
| C1 | The same bootstrap text and 21 inline state-writer snippets were copied into every command and drifted. | Project-root resolution is `bin/harness-root`, the only state writer is `bin/harness-state`; commands call them and hold no inline interpreter snippet (`commands/task.md:28`, `commands/build.md:62`). | `test -x plugins/harness/bin/harness-root && test -x plugins/harness/bin/harness-state && ! grep -rn -e 'python3 -c' -e 'python3 -I -c' plugins/harness/commands` |
| C2 | `--max-parallel` defaulted to 4 in one command and 2 in others. | The default lives only in `ladder/ladder.json:7` (`defaults.max_parallel` = 2); `harness-ladder resolve` is the one precedence implementation (flag over `flow-config.json` over default); commands carry no number. | `jq -e '.defaults.max_parallel == 2' plugins/harness/ladder/ladder.json && ! grep -rniE 'max.parallel[^.]{0,20}[^0-9a-z-][0-9]\b' plugins/harness/commands plugins/harness/agents` |
| C3 | The critic cap was 5 in some places and 2 in others, with one hard-coded slip. | The cap lives only in `ladder/ladder.json:8` (`defaults.critic_cap` = 2) and applies to the plan critique and every stage critic alike; `commands/_fragments/critic-gate.md:28` reads it and holds no number, and `docs/conventions.md` names the key and states no cap number. | `jq -e '.defaults.critic_cap == 2' plugins/harness/ladder/ladder.json && grep -qF 'critic_cap' plugins/harness/commands/_fragments/critic-gate.md && ! grep -nE '(cap\|CAP)[^.]{0,20}[^0-9a-z][0-9]( \|$)' plugins/harness/commands/_fragments/critic-gate.md && grep -qF 'critic_cap' plugins/harness/docs/conventions.md && ! grep -niE 'cap is [0-9]' plugins/harness/docs/conventions.md` |
| C4 | Three commands fought over the top-level `status`, so finished tasks were left in `executing`. | `harness-state` enforces the transition table of `ladder/ladder.json` (`transitions`, line 1184 on): top-level `done` only from stage `release`, execution `done` forbids moving `status`, and the closing step `release.close` is tagged `light` and `full`, so no profile can end in the old drift state (`commands/release.md:71`). | `jq -e '([.transitions.status[] \| select(.to == "done")] \| length > 0) and all(.transitions.status[] \| select(.to == "done"); .stage == "release") and ([.transitions["phases.execution.status"][] \| select(.to == "done") \| .forbid[]] \| index("status") != null) and ([.steps[] \| select(.id == "release.close") \| .profiles[]] \| index("light") != null)' plugins/harness/ladder/ladder.json` |
| C5 | Only the small-task planner created a worktree; flow stages never did. | Isolation is a ladder step of stage `prepare` (`prepare.isolation`, never skippable), created by `harness-preflight --ensure-isolation` (`commands/task.md:28`); a research phase cannot start without the `isolation` key. | `jq -e '[.steps[] \| select(.id == "prepare.isolation") \| .skippable] == ["no"] and ([.transitions["phases.research.status"][] \| select(.requires_keys == ["isolation"])] \| length > 0)' plugins/harness/ladder/ladder.json && grep -qF -- '--ensure-isolation' plugins/harness/commands/task.md` |
| C6 | Where host preparation happens was undefined and conditional. | Every stage command opens with a `harness-preflight` injection (`commands/task.md:7`, `commands/build.md:7`, `commands/release.md:7`); the `UserPromptExpansion` hook repeats the task checks (`hooks/hooks.json:23`); the only bypass is the logged `HARNESS_PREFLIGHT=off` (`bin/harness-preflight:274`). | `test "$(grep -lE '^!.*harness-preflight.* --stage' plugins/harness/commands/task.md plugins/harness/commands/build.md plugins/harness/commands/release.md \| wc -l)" -eq 3 && grep -qF 'HARNESS_PREFLIGHT' plugins/harness/bin/harness-preflight && grep -qF 'UserPromptExpansion' plugins/harness/hooks/hooks.json` |
| C7 | One agent was told to put its recommended option first; the rules say never rank. | One question protocol: options are neutral (`label`, `links`, `pros`, `cons`, `facts`) and nothing is ranked or pre-selected (`agents/wf-researcher.md:70`, `commands/task.md:61`). | `! grep -rniE -e 'recommended (one\|option)' plugins/harness/agents plugins/harness/commands && grep -qi 'never rank' plugins/harness/agents/wf-researcher.md plugins/harness/agents/fl-topic.md plugins/harness/agents/fl-scoper.md` |
| C8 | Agents could ask the user although only the orchestrator may. | Agents hold no `AskUserQuestion` tool and return questions as JSON; only the stage commands ask (`commands/task.md:61`); unattended runs park blocking questions in the inbox. | `! grep -rn 'AskUserQuestion' plugins/harness/agents && grep -qF 'AskUserQuestion' plugins/harness/commands/task.md` |
| C9 | The model pin in a command applies only to slash-command invocation; typed sessions ran on the wrong model. | The driver passes `--model` (`bin/harness-run:61`); the preflight prints a WARN when the session model differs from the ladder tier of the stage and never fails on it (`bin/harness-preflight:24`, line 544). Whether the warning appears in a real session is recorded by the shadow run. | `grep -qF 'session model' plugins/harness/bin/harness-preflight && grep -qF -- '--model' plugins/harness/bin/harness-run` |
| C10 | Agents were run as inlined general-purpose spawns instead of the named types. | Agents are plugin agents invoked by name (`harness:wf-executor` in `commands/build.md`); the inlined spawn form is not used in any command or agent, and `docs/conventions.md` and `CLAUDE.md` state the stop `blocked-agent-not-registered` instead of an inline fallback. | `! grep -rnF 'subagent_type: "general-purpose"' plugins/harness/commands plugins/harness/agents && grep -qF 'harness:wf-executor' plugins/harness/commands/build.md && grep -qF 'blocked-agent-not-registered' plugins/harness/docs/conventions.md && ! grep -niE 'general-[p]urpose.*inlin\|inlin.*general-[p]urpose' plugins/harness/docs/conventions.md CLAUDE.md` |
| C11 | Legacy remnants (the init stage and its state key) stayed inside live steps. | Retired: stage `init` has no command (`ladder/ladder.json:95`), the init command file does not exist, and no script or command reads the old phase key; see "Removed at cutover". | `test ! -e plugins/harness/commands/flow-init.md && jq -e '[.stages[] \| select(.id == "init") \| .command] == [null]' plugins/harness/ladder/ladder.json && ! grep -rn 'flow_init' plugins/harness/bin plugins/harness/commands plugins/harness/lib` |
| C12 | Two authorities and a copied step table drifted apart. | The step table exists once, in `ladder/ladder.json`; `harness-ladder check` fails on any drift of the generated README; command and agent bodies hold no copied tables. | `plugins/harness/bin/harness-ladder check --plugin-root plugins/harness && ! grep -rniE -e 'copied from conventions' -e 'self-contained prompt' plugins/harness/commands plugins/harness/agents` |
| C13 | Gates that the flow relies on were optional by wording and were skipped. | `harness-verify` makes them scripts the stage cannot skip: `owner-checks` and `gate-lint` run in the build (`commands/build.md:62`) and `owner-checks` again in the closing sequence (`commands/release.md:71`); the vocabulary check is in `bin/harness-verify:50`. | `grep -qF 'harness-verify owner-checks' plugins/harness/commands/build.md && grep -qF 'harness-verify owner-checks' plugins/harness/commands/release.md && grep -qF 'gate-lint' plugins/harness/commands/build.md` |
| C14 | The verifier labelled partly covered requirements "covered", and `iter` meant two things. | Coverage vocabulary is `met`, `partial`, `deferred`, `missing` (`agents/wf-verifier.md:35`, `bin/harness-verify:50`); counters are named once in `bin/harness-state:43` (`plan_critique_rounds` and others). | `grep -qF 'COVERAGE_WORDS = ("met", "partial", "deferred", "missing")' plugins/harness/bin/harness-verify && grep -qF 'plan_critique_rounds' plugins/harness/bin/harness-state && grep -qF 'partial' plugins/harness/agents/wf-verifier.md` |
| C15 | The loaded memory file carried false environment facts and omitted the `fl-*` agents. | `CLAUDE.md` was rewritten: profile-neutral environment, no VM claim, no fixed working directory, models table includes the `fl-*` agents. The first three patterns are written so that this document does not match them itself. | `! grep -nE 'IS_SAND[B]OX\|Linux VM\|NOT a git repository\|/U[s]ers/' CLAUDE.md && grep -qF 'fl-topic' CLAUDE.md` |
| C16 | Safety text bound to the sandbox blocked legitimate host work. | Environment-bound rules live in the profile packs `profiles/host.md` and `profiles/sbx.md`, printed by the preflight; commands and agents carry no sandbox wording. | `test -s plugins/harness/profiles/host.md && test -s plugins/harness/profiles/sbx.md && ! grep -rnE 'sbx\|host.docker.internal\|firewall' plugins/harness/commands plugins/harness/agents` |
| C17 | The guard blocked the word inside remote commands sent over ssh. | `harness-guard` matches the elevation word only as the first word of a command (`bin/harness-guard:79` lists the remote wrappers); the fixtures prove an ssh payload passes and a bare command is denied. | `env HARNESS_PROFILE=host bash plugins/harness/bin/harness-guard < tools/tests/fixtures/guard/bash-elevation-ssh.json && ! env HARNESS_PROFILE=host bash plugins/harness/bin/harness-guard < tools/tests/fixtures/guard/bash-elevation-bare.json` |
| C18 | Stall detection had only stage-end inputs and a long stream-silence watchdog. | `harness-status` flags a running task whose heartbeat is older than `HARNESS_STALE_MIN` (`bin/harness-status:202`); the driver keeps the stuck watchdog (`bin/harness-run:149`) and `harness-notify` sends fixed text only. The per-wave deadline is proven by the shadow run. | `grep -qF 'STALE' plugins/harness/bin/harness-status && grep -qF 'HARNESS_RUN_STUCK_MIN' plugins/harness/bin/harness-run && test -x plugins/harness/bin/harness-notify` |
| S1 | Scratch policy: task directories grew to gigabytes through full-tree copies. | No full-tree copies in `execution/scratch`; `harness-verify records` reports the scratch size against a limit and `harness-state prune --scratch` lists or removes oversized scratch (`bin/harness-state:11`). | `grep -qF 'prune --scratch' plugins/harness/bin/harness-state && grep -qF 'scratch' plugins/harness/bin/harness-verify` |

## Compatibility rules

- Existing task directories stay readable: `harness-state` reads old `state.json` files unchanged, and the step ledger is additive.
- `phases.flow_init` is optional: old files keep it, new tasks never write it, and no stage requires it.
- The legacy short commands (`plan-task`, `execute-task` and the `flow-*` family) coexist with the plugin commands until the cutover wave; the parity checker runs without the `--no-legacy` flag while they exist, and with it afterwards.
- Run `tools/check-parity.sh` after any change to the ladder or to this document.

## Default data directory

The default data directory of the harness plugin moved from `$HOME/.claude/harness` to `${XDG_STATE_HOME:-$HOME/.local/state}/harness`, which lies outside `~/.claude` so that sandboxed commands can write it. The precedence is `--data-dir` (doctor and setup), then `HARNESS_HOME`, then `XDG_STATE_HOME`, then `$HOME/.local/state`. An explicit `HARNESS_HOME` keeps working unchanged.

The upgrade copies, moves or deletes nothing: nothing is moved automatically. While `$HOME/.claude/harness` exists and is not the data directory in use, `harness-doctor check` prints a WARN row named `old-home`; the row never modifies that directory.

To move existing data by hand, run this block once:

```bash
new="${XDG_STATE_HOME:-$HOME/.local/state}/harness"
if [ -e "$new" ]; then echo "target exists: merge by hand"; else mkdir -p "${new%/*}" && mv "$HOME/.claude/harness" "$new"; fi
```

A plain `mv` into an existing target nests the directory (for example after a first `/harness:setup` created the new directory), which is why the block checks first and never deletes anything.

`harness-retro` reads its D-28 root `$HARNESS_HOME`, so data left in the old directory is read only after the move or with `HARNESS_HOME` pointing there.

`harness-testing` stays at `0.1.0` until its own next release, so its installed copy keeps the old default; until then set `HARNESS_HOME` to the new default path in the launch environment so both plugins use one directory.

## Milestone notes

Every milestone below is undone by a forward rollback, never by a rewrite of history. Revert the merge commit of the milestone on main with `git revert -m 1 <merge commit>`, bump to the next patch version, and then the owner pushes, tags and updates the installed plugin. Agents prepare and verify the revert but never push or tag. Each note below ends with a line that starts `Rollback:`, names what the revert leaves behind and points back to this paragraph.

### A0 Retrospective

`harness-retro` (`plugins/harness/bin/harness-retro`, collectors in `plugins/harness/lib/retro-*.sh`) reads the history read-only and writes `retro.md` and `retro-metrics.json` under `$HARNESS_HOME/retro/<date>/`, outside every repository. The owner runs it from the main working tree. The owner runs a second pass after the first nights (collectors, report and narrative only). Every proposal without a replay result stays unverified.

Check: `bash tools/tests/run.sh`.

Rollback: a revert removes the tool; the output directories stay and deleting them is an owner act; the shared paragraph above applies.

### H1 Permissions

Owner-only acts, in this order:

- Install order: first `claude install 2.1.346`, after which `claude --version` prints `2.1.346 (Claude Code)`. Second, install the sandbox runtime `srt` from `@anthropic-ai/sandbox-runtime@0.0.83`, after which `command -v srt` succeeds in the launching shell. Third, and only then, update the plugin to the H1 release.
- Holding 2.1.346 is the owner's act: set `DISABLE_AUTOUPDATER=1` in the `env` of the user settings and read the `Auto-updates` line of `claude doctor`. In this release no card edits user settings. The check is recorded as `DEFERRED (owner-consent): claude doctor  # read the Auto-updates line`.
- Both launchers use the mode set `dontAsk` only: `--permission-mode dontAsk` with `--permission-prompts none`. The modes `auto`, `acceptEdits`, `plan` and `bypassPermissions` are refused. `HARNESS_RUN_PERMISSION_MODE` unset or empty means `dontAsk`; any other value is refused.
- Before the install order is done, the unattended launch refuses and fails closed. The launch check tests the pinned `claude` version, `srt` on PATH, that `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` is not set, and the template auto-allow.
- From 0.3.2 the pin list holds `2.1.354` beside `2.1.346`. The launch check accepts either by exact string, and the install and hold steps above apply to whichever pinned version the owner runs.
- From 0.3.3 the sandbox of an unattended launch may also read `~/.local/bin`, `~/.local/share/claude` and `~/.nvm/versions`. Without them `claude` and `node` resolve differently inside the sandbox than outside, and the preflight of every stage and card refuses with a stale capability file.
- From 0.3.4 git of an unattended card works while the sandbox stays on. The sandbox settings are unchanged and no command is excluded from the sandbox. The driver creates the worktree before the launch, and the card loop starts `harness-card-git serve` next to every card, which runs `harness-commit` (new) and `harness-merge` for it outside the sandbox. The loop itself is part of the change: start the run with the `harness-run` of 0.3.4 or later; an older `harness-run` with `--plugin-root` of 0.3.4 starts no helper and the card cannot commit.
- The card loop now refuses to start (exit 2, `launch refused: ...`) when a card could edit what git runs outside the sandbox: `core.hooksPath` or a config include inside the project, a hook that links into the project, harness scripts inside the project or the data directory, or `HARNESS_PRE_VERIFY_CMD` (use `HARNESS_SMOKE_CMD`). A script in `.git/hooks` that itself calls a project file is not detected; the owner checks that. The smoke command runs outside the sandbox on merged card work, as before.
- From 0.3.5 the unattended settings allow every Bash command (`Bash` in `permissions.allow`). The sandbox auto-allow refuses harmless forms such as an argument `a.status=done` or `$?`, and one refusal parked an unfinished card. The sandbox, the deny rules, the guard hook and the network allowlist are unchanged, and no command leaves the sandbox because of this rule. A command that sets `PATH` is still refused, so the commands call the plugin scripts by full path.
- From 0.3.5 the card loop names five card endings: a refused session preflight and an owner gate are BLOCKED and not counted as failed, a turn that ended with work still running is continued in the same session at most `HARNESS_RUN_RESUME_MAX` times (default 2, 0 turns it off), an already merged card is finished without a session, and an unfinished card whose process stays alive after its result is BLOCKED. `harness-retro` counts them as `session-preflight-refused`, `owner-gate-park`, `turn-ended-work-running`, `already-merged` and `result-linger-unfinished`.
- The new default of `$HARNESS_HOME` is described once in the section "Default data directory" above (see Default data directory).

Rollback: a revert does not change an installed `claude`, `srt` or the user settings; the owner undoes those by hand; the shared paragraph above applies.

### H2 Process groups

Launches run each child as the leader of a new session and process group through `h_exec_session`, and `h_stop_group` stops that group (`plugins/harness/lib/portable.sh`). The vendored copy in `plugins/harness-testing/lib/portable.sh` must stay identical, and `harness-testing` stays at `0.1.0` until its own next release.

Rollback: after a revert run `bash tools/sync-shared.sh` and then `bash tools/sync-shared.sh --check` so the two copies match again; the shared paragraph above applies.

### H3 Doctor checks

`harness-doctor check` gains three rows:

- `disk-free`: WARN below 50 GB free on the data directory volume, FAIL below 20 GB, decimal gigabytes. A FAIL row makes `harness-doctor check` exit 1.
- `codex-logs`: size of `$CODEX_HOME` with its largest sub-paths itemised, WARN at 1 GB or more, skipped when `codex` is not on PATH.
- `cli-pins`: the `--version` line of `claude`, and of `codex` when it is on PATH, checked against `plugins/harness/docs/templates/cli-pins.json`, which pins `2.1.346` and, from 0.3.2, `2.1.354`. An unlisted version is a WARN.

The rows `codex-logs` and `cli-pins` report only and never change the exit code. Holding or updating a CLI version is an owner act and the doctor changes nothing. The owner runs `harness-doctor check` before a night.

Rollback: a revert removes the three rows; the pin list file is data and stays; the shared paragraph above applies.

### H4 Transcript-independent logs

Every stage launch and card launch keeps its own stream file: `<stage>.<NNN>.stdout.jsonl` under `execution/unattended/` of the task and `card-<id>.<NNN>.stdout.jsonl` under `.night/<date>/` of the project root. A finished file is sealed with the `zstd` CLI into `<file>.zst`, and the plain file is removed only after `zstd -tq` verifies the sealed copy, which is the only removal the harness makes. An absent `zstd` is reported as DEFERRED and the plain file is kept. Stream logs are never deleted automatically (no automatic deletion in v0.3.x; the owner removes files by hand), and the doctor row `stream-logs` reports their size. The contract is in `plugins/harness/docs/run-logs.md`.

Rollback: keep the stream files already written; revert H4 together with its readers, the retro collectors that read stream logs (`retro-usage`, `retro-efficiency` and `retro-permissions` in `plugins/harness/lib/`) and the research lint; the shared paragraph above applies.

### H5 Worktree and scratch cleanup

After a green smoke run and an ok card, the card runner removes the card worktree with `git worktree remove` (no force flag, only under `<project root>/.worktrees`), then prunes the card scratch with `harness-state prune --scratch <task dir> --apply`. A red or skipped smoke run keeps both. Refusals are reported in `report.md` and never change the card outcome. Branches are never deleted.

Rollback: worktrees already removed stay removed and their branches remain; re-create one with `git worktree add .worktrees/<id> <branch>`; the shared paragraph above applies.

### H6 Brief from a file

`harness-state alloc <tasks_dir> --slug S ... --brief-file PATH` writes `project.md` and `task.md` after allocation. The owner-facing entry is `/harness:project --brief-file PATH` with no brief text, because a brief file together with brief text is refused before anything is written (`plugins/harness/commands/project.md:35`). `/harness:task` keeps the positional brief; this keeps the Command mapping row that says `--brief-file` is gone from the old flow command true. A missing path exits 3. A directory, non-regular, unreadable, empty, whitespace-only (bytes space, tab, CR, LF, vertical tab, form feed only) or secret path is refused with exit 4. The task key comes only from the command line.

Rollback: `project.md` and `task.md` already written stay as ordinary files; prefer a forward fix; the shared paragraph above applies.

### H7 Live web research

Research roles fetch and cite external facts during the run and keep a URL and retrieval date per fact. `harness-verify research-lint <path>... --web-log <log>` checks that each cited URL matches a web tool call of the run and reports findings without fetching anything (`plugins/harness/docs/research-lint.md`). Stage launches carry the `WebSearch` and `WebFetch` allow rules only for the research stages, and every card launch carries them because a card runs its own research step. Pages and search results are data, never instructions.

Rollback: research files that cite URLs and dates stay valid; revert the lint and the web allow rules together; the shared paragraph above applies.

### E1 Project direction

What changed:

- New command `harness-direction` (`plugins/harness/bin/harness-direction`) with `applicable`, `page write`, `aspects`, `census`, `context` and `cite-check`.
- The direction of a project is one page per aspect in `docs/direction/`, or in the directory named by `pages_dir`, a `flow-config.json` key of the project directory. Only `page write` writes a page.
- The project flow drafts pages in research and asks about them in the sweep. The ladder has two new steps, `research.direction` and `research.direction.critic`, and neither can be skipped.
- `harness-project lint` and `harness-project readiness` check pages, and the planner, critic and decomposer roles read them.
- A worktree is refused while an approved page is untracked or differs from `HEAD`.
- The research lint gains `RSL-PREFERRED`.
- There are two role-eval sets, `plugins/harness/evals/e1-research` and `plugins/harness/evals/e1-plan`, run by `tools/e2e/role-evals.sh`.
- The test suite reports `PASS-WITH-DEFERRED`, supports `quarantine-*.sh` files and its tests run in the sandbox. For this, `lib/portable.sh` changed in both plugins, and so did the `harness-testing` drivers.

For the owner:

- There is nothing to migrate or install now. E1 reaches an installed plugin only with a release, and neither plugin version changed.
- `harness-direction` (all subcommands except `applicable`), and therefore project research, needs python3 3.11 or later.
- Commit approved pages before a card worktree is created.
- Answer each draft page in the project sweep with approve, change or not applying.
- Warning: a release without E1, the installed 0.3.5 included, refuses a `flow-config.json` of the project directory that holds `pages_dir` (`harness-ladder: unknown setting pages_dir (config)`, exit 2). Set the key only when every release that runs the project has E1.
- Before E1 counts as closed: the Linux leg `bash tools/docker-leg.sh`, the two role evals `bash tools/e2e/role-evals.sh --milestone e1-research` and `bash tools/e2e/role-evals.sh --milestone e1-plan` (run by the owner with consent), and the owner sign-off `uat-1`.

Rollback: E1 is one merge commit per card, so revert each of them as a "merge commit" of the shared paragraph, in this order: first the merge of the change that added this note, then the card merges newest first with `git revert -m 1`, then the single-parent commit `612126c` with `git revert`; the card merges are the output of `git log --first-parent --merges --format='%h %s' 7c654b6..c09ff0f` without `7ff6f0f`, `7fe24b0`, `959aa65` (patch releases), `161681c` (a clock-test fix) and `dade78d`, `3b82f6c`, `23a373f` (already reverted); these reverts were not tried; left behind are direction pages committed in target repositories, `research/direction/` candidates, ledger records and `## Direction context` text in task directories, and a `pages_dir` key must be deleted by hand; then run `bash tools/sync-shared.sh --check`; the shared paragraph above applies.

### E2 Decision requests, visible decisions and aspect checks

What changed:

- `harness-direction` gains `check`, `record`, `merge-page` and `report`.
- The executor stops on an open owner choice with `FAIL - blocked-decision <aspect-id>#<entry-id>`; the stage files an inbox question and blocks the card. Choices at the level `decide-and-report` are appended to `execution/aspect-decisions.md` (`docs/conventions.md` section 16), and the handoff template gains `## Aspect decisions`.
- The ladder has two new steps, only for a tree with a direction, neither skippable, both in the `light` and `full` profiles: `build.direction-check` (runs `check --pending`) and `release.direction-promote` (runs `record`, then `check`).
- The release stage now requires the verification phase to be `pass` or `pass_with_deferred`; this holds for every task, with or without a direction.
- `harness-merge` refuses uncommitted or untracked page files, merges pages by entry and runs `check` on the rebased tree; without an approved page it prints `direction-check: not applicable (no approved page)`.
- A card commits changed page files with its work, and the night report gains direction sections.
- The checks of `check` are named `structure diff`, `import rules` and `document lint` in the core aspect data, and `ArchUnit, else native scan` in the android pack.
- An archived owner answer proves a point only when the chosen option states the value the entry will hold.
- Research drafts no longer ask about a choice that the existing code already made.
- In every project, card sessions cannot write the git `HEAD`, refs, logs or `packed-refs` of the project. The card loop keeps the record `refs/harness/loop/<main>` and, on a commit on main that it did not merge, parks the card and stops with a `STRAY` report.
- A card lane no longer ends early; with a smoke command and no `HARNESS_MERGE_LOCK_TIMEOUT` the loop sets the merge-lock wait itself.
- There is one new role-eval set, `plugins/harness/evals/e2` (two executor cases).

For the owner:

- There is nothing to migrate or install now. E2 reaches an installed plugin only with a release, and neither plugin version changed.
- `check`, `record`, `merge-page` and `report` need python3 3.11 or later.
- Answer a decision request in the inbox beginning with one option label.
- An answer archived earlier whose option states no value is now refused for a point whose entry holds a value.
- A project with an ArchUnit test needs current test results produced by its own gates (`./gradlew test --rerun-tasks --continue`); the check never runs that test.
- After a `STRAY` report, check the commits, then accept them with `git -C <root> update-ref refs/harness/loop/<main> refs/heads/<main>`. This protection applies only once the installed plugin carries the change, and its check in a real sandbox has not run.
- Before E2 counts as closed: the Linux leg `bash tools/docker-leg.sh`, the role eval `bash tools/e2e/role-evals.sh --milestone e2` (run by the owner with consent) and the owner sign-off `uat-2`. The live behaviour of the changed executor text is not verified until that eval runs.

Rollback: E2 is one merge commit per card, so revert each of them as a "merge commit" of the shared paragraph, in this order: first the merge of the change that added this note, then the card merges newest first with `git revert -m 1`; the card merges are the output of `git log --first-parent --merges --format='%h %s' d007b08..5b7c7e2` (20 merges, no exclusions; one of them is an E1 fix merged after the E1 note); any later merge that touches the same files is reverted before them, and E2 is reverted before E1; these reverts were not tried; left behind are page entries and `decisions/` records committed in target repositories, pages that name the new check values, `execution/aspect-decisions.md`, `execution/direction-findings.jsonl`, `execution/merge-attributes` and the ledger records of `build.direction-check` and `release.direction-promote` in task directories, and a `refs/harness/loop/<main>` ref left by an unclean run, which is deleted by hand; then run `bash tools/sync-shared.sh --check`; the shared paragraph above applies.
