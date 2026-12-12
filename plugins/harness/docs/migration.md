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
