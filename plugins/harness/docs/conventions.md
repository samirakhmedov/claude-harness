# Workflow conventions

Contracts only; step order is `ladder/ladder.json`. This is the single source of truth for every shared contract of the task workflow (planning, execution, verification, diff review). Agents and commands cite sections of this document by number instead of copying them. When a command or agent disagrees with this document, this document wins. Section numbers are stable: a number that is not listed below is retired, never reused.

## 1. Language

English only: chat replies, every artifact (`task.md`, `spec.md`, plan parts, critique, verification, review files), commit messages and code comments. There is no language parameter. Quote user text verbatim only when needed, and never translate identifiers.

## 2. Project root

The project root is the value printed by `harness-root` (the resolution order and the refusal of `$HOME` and `/` are its contract). Compute it once at the start of a command and pass it down to agents as `project_root`. Prompts, commands and agent bodies never contain absolute user paths: every path is built from `$PROJECT_ROOT`, `$TASK_DIR` or `$WORKTREE`.

## 3. TASK_ID

Format: `<PREFIX>-<NNN>-<EN_SLUG>`, validated by the regex `^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$`.

Rules:

1. If the owner's arguments contain a token matching `^[A-Z]{2,10}-[0-9]+`, use it as `<PREFIX>-<NNN>` (zero-pad the number to at least 3 digits).
2. Otherwise `PREFIX=PERS` and `NNN` = (highest number among existing `.tasks/PERS-*` directories) + 1, zero-padded to 3 digits. With no existing directories, `NNN=001`.
3. `EN_SLUG` = 1 to 4 English kebab-case words chosen by the meaning of the brief (lowercase letters, digits, hyphens only).
4. Create `.tasks/<TASK_ID>/` with plain `mkdir` (no `-p` on the leaf), which is atomic. If it fails because the directory exists, increment `NNN` and retry. Never reuse or overwrite an existing task directory.
5. `TASK_BRANCH = TASK_ID`.
6. After assembling the id, validate it against the regex; if it fails, stop and report.

## 4. Directory layout

```
.tasks/<TASK_ID>/   task.md (brief, verbatim), state.json (section 5), plan-summary.md (optional),
                    research/ (spec.md, notes-<slug>.md), plan/ (index.md, 00-overview.md, NN-<title>.md,
                    waves.json, _open_issues.md), critique/critique.md (overwritten each iteration),
                    execution/ (executor-log.md, aspect-decisions.md, snapshots/ in-place only, wave reports),
                    verification/verification.md
.tasks/_reviews/<slug>/   review.diff, review.md (section 11)
.worktrees/<name>/        git worktrees only (never committed)
```

Scratch files live inside `.tasks/`. `execution/snapshots/` may be pruned after a task is complete.

## 5. state.json

Each task directory holds one `state.json`. Phase fields are only present once the phase has started. Allowed values are listed with `|` in the example below; real files contain exactly one value per field (`branch` and `worktree` are `null` in in-place mode).

```json
{
  "task_id": "ABC-001-add-backup-script",
  "created": "2026-10-27T10:00:00Z",
  "status": "planning|planned|executing|done|failed",
  "isolation": "worktree|in-place",
  "branch": null,
  "worktree": null,
  "phases": {
    "research":     {"status": "in_progress|done|failed", "iter": 1, "spec_path": "..."},
    "planning":     {"status": "in_progress|done|failed", "iter": 1, "plan_index": "..."},
    "critique":     {"status": "in_progress|pass|fail", "iter": 1},
    "execution":    {"status": "in_progress|done|failed", "waves_total": 3, "waves_done": 1},
    "verification": {"status": "in_progress|pass|pass_with_deferred|fail", "iter": 1}
  }
}
```

Write rule: `state.json` is written only by `harness-state`, which takes every value as an argument and loads and dumps the file with a JSON library. No agent, command or script edits it by hand, interpolates shell values into program source or builds JSON by string concatenation. Transitions come from `ladder.json`; an illegal transition exits 4.

## 6. Isolation

Auto-detection at the start of a task:

- If `git rev-parse HEAD` succeeds (a repository with at least one commit), isolation is `worktree`: the task runs in `.worktrees/<TASK_ID>` on branch `<TASK_ID>`, created through the `worktree` fragment (section 10). `WORKTREE` is that path.
- Otherwise isolation is `in-place`: `WORKTREE=$PROJECT_ROOT`, no branch is created, and the final report lists changed files instead of a `git diff --stat`.

In-place rules:

1. Before each wave, archive the union of that wave's `Files touched` (only those that already exist) into `execution/snapshots/wave-N.tar` with `tar`. This is the manual rollback path.
2. Any overlap between the `Files touched` of two parts, or between a part's `Files touched` and another part's `Inputs` that it modifies, forces those parts into separate waves.
3. Agents receive `worktree: none` in in-place mode and treat it as `$PROJECT_ROOT`. Git rules in this document apply only when a repository exists.

Worktree mode: `.worktrees/` and `.tasks/` are added to `.git/info/exclude`. Removal is `git worktree remove <path>` without `--force`. Unattended sessions run in the sandbox, which denies every write under `.git/worktrees`. The driver therefore creates the worktree before it starts the session, and the card loop runs the commits and the merge of a card itself: `harness-commit` and `harness-merge` hand a request to `harness-card-git serve`, which the loop starts outside the sandbox for one card. A request carries a message and file names, never a command. A card cannot commit or merge files that later sessions load or run (`.claude/settings.json`, `.claude/agents`, `.claude/commands`, `.claude/skills`, `.claude/hooks`, `.mcp.json`, `.gitmodules`, `.vscode`, `.idea`) or submodules; those changes are owner actions.

## 7. Discovered gates

The stack is never assumed. The researcher builds a project profile using Glob, Grep and Read only (no installs, no network):

- Manifests and build files (`package.json`, `pyproject.toml`, `requirements*.txt`, `Cargo.toml`, `go.mod`, `pom.xml`, `build.gradle*`, `pubspec.yaml`, `Gemfile`, `Makefile`, `justfile`, `Dockerfile`, `*.sh`) and lint, format and type configuration (`.eslintrc*`, `ruff.toml`, `.golangci.*`, `analysis_options.yaml`, `.editorconfig`, `.pre-commit-config.yaml`).
- CI definition files, used only as a hint for canonical commands, never as a service to call.
- Convention documents: `CLAUDE.md`, `AGENTS.md`, `README*`, `CONTRIBUTING*`, `docs/*.md`.

The spec records the result as a table with the columns `check`, `command`, `source file:line` and `available` (the output of `command -v <tool>`: yes or no).

Rules:

1. The planner takes gate commands ONLY from this table or from the builtin list below.
2. A gate whose tool is unavailable is marked `skip-if-unavailable`; the verifier reports it as DEFERRED with the exact command. Tools are never installed automatically.
3. Builtin fallback gates (used when nothing is discovered): `test -f`, `test -s`, `bash -n`, `python3 -m py_compile`, `jq empty`, `node --check`, `grep -q`, and a YAML parse when the `yaml` module exists. `shellcheck` is used only if present.
4. Every gate is a single deterministic command whose exit code decides pass or fail, run as one `bash -euo pipefail` script.
5. `docs_paths` handed to agents lists only files that exist.
6. **Fail closed.** A gate line may print DEFERRED only when its tool is absent (`command -v <tool>` fails) or when the host capabilities (rule 7) record what it needs as absent. An environment opt-in that skips by default (for example a `RUN_GRADLE=1` switch that makes Gradle lines run) is forbidden: where the tool exists, the line runs. The verifier FAILs any DEFERRED line whose tool is present. The DEFERRED line format is `DEFERRED (<class>[:<tool>]): <exact command>` (report lines add `# <id>`). Classes: `tool-absent:<tool>`, `daemon-down:<tool>` (only `docker` is probed) and `login:<tool>` are legal only as the branch of a probe (`if command -v ...`, `if docker info ...`), never unconditional; `owner-consent`, `owner-install`, `hardware` and `sbx-vm` may be unconditional.
7. **Re-measure on the build host.** The `available` column describes the host where the spec was written. The execute command re-measures every row with `harness-doctor --snapshot <task_dir>`, which writes `$TASK_DIR/execution/host-capabilities.md` from the capability file of the host that runs the gates. Executors and verifiers use that file, not the spec column.
8. **Shell pitfalls under `bash -euo pipefail`.** A bare `! cmd` line and an `a && b` check are exempt from `set -e` and never fail the script; `producer | grep -q .` can die of SIGPIPE and pass. Write negative checks as `if grep -qE '<pattern>' <file>; then echo "forbidden: <pattern>"; exit 1; fi`, or capture first: `out=$(producer || true); if [ -n "$out" ]; then echo "$out"; exit 1; fi`.
9. **Shared-cache tools run one at a time.** Commands that share a cache, daemon or device across parallel executors (Gradle and its wrapper, the emulator and `adb`, package managers writing one store) run through `harness-lock <name> -- <command>`. Exit 75 means the lock was never obtained; the executor copies any lock-wait warning into its status line.
10. **Scope in parallel waves.** The gate of a part that shares its wave checks only that part's files or modules; repository-wide checks (root lint or format tasks, repository-wide greps) belong to single-part waves or to the per-wave verifier. A gate line asserting a global fact that a later part legitimately changes (a count, "not present yet") ends with `# valid until part NN`; after part NN has run, verifiers skip that line and say so.

## 8. Commit safety

Commits are made only when the user asks. No command in this set pushes; pushing happens only on an explicit user request outside these commands. Guards:

1. Subject is an English imperative sentence of at most 72 characters; no attribution trailers and no task-id markers unless the user asks.
2. Stage with specific paths only (`git add <path>`); never `git add -A` or `git add .`. `harness-commit <task_dir> --message SUBJECT -- PATH...` stages and commits named files with these guards; a card uses nothing else.
3. Never use `--no-verify`, `--force`, `-f` on push, `reset --hard`, `branch -D`, or `git clean -f`.
4. Do not commit on `main`, `master` or `release/*` without an explicit user request; create a branch first.
5. Refuse to commit when any staged path matches `.env*`, `.keys/`, `*.pem` or `id_rsa*`, or when more than 50 files are staged. Report the offending paths and stop.
6. Never write secrets or tokens to logs, artifacts or chat.

## 9. Agent input contracts

Orchestrators pass inputs as named values in the prompt. Agents read only what is listed; every path is absolute at runtime but derived from `$PROJECT_ROOT`.

- `wf-researcher`: `task_dir`, `brief_path`, `iteration`, `critique_path` (optional; present when `iteration` > 1), `project_root`, `worktree` (path or `none`). Output: `research/spec.md` (ten sections, including the discovered project profile, reuse audit and contracts inventory); touches only `research/`.
- `wf-planner`: `task_dir`, `spec_path`, `brief`, `docs_paths`, `iteration`, `critique_path`. Output under `plan/`: `index.md`, `00-overview.md`, `NN-<title>.md` parts, `waves.json`, `_open_issues.md`.
- `wf-critique`: `task_dir`, `plan_path`, `spec_path`, `brief`, `docs_paths`, `iteration`. Output: `critique/critique.md` with verdict PASS or FAIL and concrete per-part revisions.
- `wf-executor`: `task_dir`, `part_path`, `spec_path`, `worktree` (path or `none`), `project_root`, `wave_id`, `docs_paths` (existing files only), `iteration` (1 for a first attempt; 2 or more after a verifier FAIL with a fix brief). Output: the part's `Files touched` only, plus one status line appended to `execution/executor-log.md` (a decision request adds its `option:` lines) and the rows appended to `execution/aspect-decisions.md` (section 16). Reply: part id, PASS or FAIL, the status line (a decision request adds its `option:` lines), files changed, one-sentence summary.
- `wf-verifier`: `task_dir`, `plan_path`, `spec_path`, `worktree`, `iteration`; optional `brief_path` (defaults to `$task_dir/task.md`), `docs_paths`, `project_root`, `scope` (`wave N`: verify only that wave's parts and write `verification/wave-N.md`), `lint_report_path` (absolute path of the `fl-linter` JSON `verification/wave-N-lint.json`; when absent the verifier records "linter skipped: no rules file"). Output: `verification/verification.md` with verdict PASS, PASS-WITH-DEFERRED or FAIL; read-only on implementation files.
- `review-lens`: `DIFF_PATH` (unified diff file), `REPO_PATH` (working tree or worktree at the reviewed ref), `CHANGED_FILES`, `BRIEF` (optional), `CRITERION` (one of section 11). Output: a JSON array of findings (section 11), at most 5.
- `review-synth`: `FINDINGS` (array of lens outputs), `DIFF_PATH`, `OUT_PATH`, `BRIEF` (optional). Output: the file at `OUT_PATH` in the `review.md` format (section 11), at most 10 findings.

The `fl-*` agents of the flow stages (`fl-scoper`, `fl-topic`, `fl-spec`, `fl-linter`, `fl-release`, `fl-critic`) have their input contracts in section 14; fl-decomposer has its inputs in its agent file.

## 10. Fragment contracts

Fragments live in `commands/_fragments/`.

- `worktree`: inputs `NAME`, `BASE`, `MODE`; outputs `WORKTREE`, `BRANCH`, `ISOLATION`. `MODE` is `new-branch` (`git worktree add -b <NAME> .worktrees/<NAME> <BASE>`), `existing-branch` (`git worktree add .worktrees/<NAME> <NAME>`, chosen automatically when `git show-ref --verify refs/heads/<NAME>` succeeds) or `detached` (`git worktree add --detach .worktrees/<NAME> <BASE>`). If the current checkout already is the requested branch, or no repository with a commit exists, it returns `ISOLATION=in-place` with `WORKTREE=$PROJECT_ROOT`. A dirty tree is reported, never discarded.
- `resolve-diff-target`: flags `--staged`, `--base <ref>`, `--range A..B`, `--commit <sha>`, `--files <paths>`; default is staged plus unstaged changes versus `HEAD`. Outputs `DIFF_PATH`, `CHANGED_FILES`, `REPO_PATH`, `BASE_REF`, `HEAD_REF`, `SLUG`. When the target ref is not checked out, `REPO_PATH` is a detached worktree from the `worktree` fragment; otherwise `$PROJECT_ROOT`. Without a repository or commit, positional paths or `--files` switch to whole-file review (a synthetic diff of each file against `/dev/null`, with an explicit message); with no paths, stop and ask the user. Never invent a file set.
- `critic-gate`: inputs `STAGE`, `ARTEFACT_PATHS`, `PRODUCER`, `RUBRIC_PATH`; outputs `VERDICT` (PASS or FAIL), `ITER`. The critic is `fl-critic` (model in section 13); its report is `critique/<stage>.md`, overwritten each iteration. On FAIL, re-run `PRODUCER` with `critique_path` set to that file and an incremented `iteration`, then spawn the critic again. The cap is the ladder key `critic_cap`, read with `harness-ladder resolve` (default in `ladder/ladder.json`, overridable in `flow-config.json`); no cap number is hard-coded here. At the cap the orchestrator stops and asks the user how to proceed; it never passes a failed stage silently.

## 11. Review artifacts

Output directory: `.tasks/_reviews/<slug>/` containing `review.diff` and `review.md`.

Criteria: `correctness`, `design`, `conventions`, `security`, `resilience`, `tests-and-other`.

Lens finding JSON schema (one array per lens call; empty array if nothing found):

```json
[{"id": "correctness-1", "file": "path/relative/to/repo.ext", "new_line": 42, "old_line": null,
  "side": "new", "severity": "major", "criterion": "correctness",
  "comment": "Concrete observation or question about the code.", "rationale": "Short diagnostic reasoning."}]
```

Field rules: `side` is `new` or `old`; the referenced line must exist inside a hunk of the diff; `severity` is `critical`, `major`, `minor` or `nit`; comments never mention lenses, subagents or AI.

Caps: at most 5 findings per lens, at most 10 after synthesis. Synthesis verifies hunks, deduplicates, ranks by severity then criterion, and writes in a collegial tone.

`review.md` format (one `## Finding N` block per finding, each followed by a `---` line):

```markdown
# Review: <title or slug>
<!-- Edit this file: set Decision to keep or drop for each finding, then say "done". -->

## Finding 1
**File:** path/to/file.ext:42
**Severity:** major
**Criterion:** design
**Comment:** Collegial question or remark about the code.
**Decision:** keep | drop
<details><summary>Rationale (diagnostic only)</summary>Short explanation.</details>
```

The review command waits for the user to reply "done" (no output of kept findings before that), then prints the findings whose Decision is `keep`. Nothing is posted anywhere.

## 12. Generic lessons

1. Reuse audit: before creating any file, function or widget, grep the repository for an existing equivalent. The spec carries a mandatory "Reuse audit" section; plans cite it and duplicates are defects.
2. Contracts inventory: identifiers, keys, names and formats that an external source requires verbatim (config keys, schema fields, environment variables, file formats, event names) are listed in the spec before planning. Executors and verifiers enforce "none invented, none omitted".
3. Follow the patterns found in the repository rather than generic best practice.
4. No task-id markers (such as `ABC-001`) in production code, TODO comments or test ids. This check is on by default; the spec may disable it explicitly.
5. UI or visual tasks get a dedicated verification part containing an element checklist. Without screenshot tooling the check is reported as DEFERRED together with the checklist, never as "check manually".

## 13. Models and fallback

| Model | Roles |
|---|---|
| sonnet | wf-researcher, wf-planner, wf-verifier, review-lens, review-diff orchestrator, fl-scoper, fl-topic, fl-spec, fl-release |
| opus | wf-critique, review-synth, fl-critic, fl-decomposer |
| haiku | fl-linter, wf-executor (sonnet for judgement-heavy rewrites) |

Step-level tiers: `ladder.json`.

A stage command spawns the NAMED plugin agent (for example `harness:wf-executor`). If the named agent is not registered, the command stops with `FAIL - blocked-agent-not-registered` and tells the owner to install or enable the plugin; there is no inline fallback. Agent files cite this document only for shared contracts.

## 14. Flow stages

The flow is the large-task path next to the small-task path. Its stages and steps are the ladder (`ladder/ladder.json`); this section holds only the file and agent contracts around it. Every stage starts from `$TASK_DIR/handoff/<previous-stage>.md` plus the artefacts it names, never from chat history, and ends with the critic gate (section 10) and a handoff written from `${CLAUDE_PLUGIN_ROOT}/docs/templates/handoff.md`.

### Task directories and files added by the flow

- `research/`: extra `NN-<topic>.md` per research topic with fixed numbers (01 sources, 02 stack, 03 resources, 05 planning-approach, 06 specialists, 07 testing), `00-scope.md`, `answers.md` (user answers), `needs-delta.md` (hosts, packages or tools found missing; template `needs-delta.md`), `raw/<name>/` (untrusted downloads) and `spec.md` assembled by the spec stage.
- `specs/`: six spec documents (`code-style.md`, `architecture.md`, `design.md` when applicable, `maintenance.md`, `testing.md`, `requirements.md`) plus `lint-rules.md` (template `lint-rules.md`).
- `plan/agile.md`: Agile map (epics, sprints, stories, UAT, retrospective).
- `handoff/` (`research.md`, `spec.md`, `build.md`, `release.md`), `critique/<stage>.md` (stage critic reports of `fl-critic`) and `release/` (`e2e.md`, `uat.md` from template `uat-checklist.md`, `feedback.md`, `fixes.md`, `retro.md`).
- `verification/wave-N.md` and `verification/wave-N-lint.json`: per-wave reports (`wf-verifier` with `scope`, `fl-linter` output). The linter JSON exists only when `specs/lint-rules.md` exists.
- `execution/host-capabilities.md` (section 7, rule 7), `execution/decisions.md` (section 16), `execution/aspect-decisions.md` (section 16), `execution/live-budget.json` (section 15), `execution/owner-checks.md` (owner-decided reviews and checks).
- `flow-config.json` (task root): stage flags, section 17. `execution/unattended/*` (`STATUS.md`, `RESUME.md`, `PARKED.md`, `STOP`, `NEEDS-OWNER`, `driver.log`): unattended run state, section 17.

### state.json extension

Additive keys (section 5 write rule applies):

- `phases.flow_research`, `phases.flow_spec`, `phases.flow_build`, `phases.flow_release`, each `{"status": "in_progress|done|failed", "iter": N}`. Old task files may carry `phases.flow_init`; it is optional and never required.
- `steps.<id>` = `{status: done|skipped|deferred, reason, stage, at}`, written only by `harness-state step` and checked by `harness-ladder audit`.

Top-level `status` lifecycle (values are the section 5 set only): research and spec keep `planning`; plan sets `planned` when the plan critique passes; build sets `executing` and leaves it there after the verifier PASS; the step `release.close` is the only writer of `done`.

### Agent input contracts (flow agents)

Names follow section 9 conventions. Questions are asked only by the orchestrator, never by an agent directly.

- `fl-scoper`: `task_dir`, `brief_path`, `project_root`, `iteration`, `answers_path` (optional). Decides depth tier, reasoning level and which topics are needed. Runs inside the `prepare` stage and makes no network request.
- `fl-topic`: `task_dir`, `topic_path`, `project_root`, `iteration`, `depth_tier`, `number` (optional output number), `answers_path` (optional). Downloads follow the active profile pack. Returns its questions as JSON. Each question has `question`, `blocking` and an `options` array. Each item of `options` carries `label`, `links`, `pros`, `cons` and `facts`.
- `fl-spec`: `task_dir`, `topic_path`, `project_root`, `iteration`, `mode` (`spec` or `agile-map`).
- `fl-linter`: `task_dir`, `rules_path`, `paths`, `project_root`. Output: a JSON array of the section 11 finding schema plus a `rule_id` field.
- `fl-release`: `task_dir`, `project_root`, `iteration`, `mode` (`e2e`, `uat` or `retro`).
- `fl-critic`: `task_dir`, `stage` (`research`, `direction`, `spec`, `decompose`, `build` or `release`), `rubric_path`, `artefact_paths`, `iteration`. Verdict PASS or FAIL, written to `critique/<stage>.md`.

Question rules:

- The orchestrator batches questions to the user, at most 4 per `AskUserQuestion` call.
- Options are neutral. An agent never ranks, prefers, pre-selects or labels an option as better, and never orders options by its own preference. There is no agent opinion field in any question.
- An unanswered non-blocking question becomes a recorded assumption in `answers.md` and in the handoff. A blocking question stays open until the user answers it.

## 15. Live-call budget

Some tasks allow a few real requests to a third-party service (a live smoke). The budget is the owner's decision; it is enforced, not only described.

1. Before any live request, the plan part that makes them writes `$TASK_DIR/execution/live-budget.json`: `{"hosts": {"<host>": <allowed requests>}, "attempts_allowed": 1, "attempts_used": 0, "source": "<answer numbers>"}`. The numbers come from `research/answers.md`, never from the planner or the orchestrator.
2. Every live-call script increments `attempts_used` before an attempt and decrements the host counter before each request (`harness-verify budget-take`); it refuses (exit non-zero, no request sent) when a counter would go below zero or `attempts_used` would exceed `attempts_allowed`.
3. An offline rehearsal (the same script with the network path pointed at a dead proxy or a stub) passes before attempt 1; its log is kept next to the budget file.
4. A further attempt needs a fresh owner answer recorded in `research/answers.md` that names the extra requests; only then does the orchestrator raise the counters. A standing instruction such as "go --auto" or "don't stop for my approval" never covers spending live budget.
5. Verifiers and the build critic compare the actual requests (the script's own log) with the budget. An overrun is a FAIL and is reported in the handoff, even after the code was fixed.

## 16. Plan defects and orchestrator edits

1. Executor statuses besides PASS: `FAIL - judgement-required` (a step needs a judgement that is not an owner choice; escalate to sonnet), `FAIL - plan-defect` (the part cannot be done as written: a file outside `Files touched` must change, a dependency or concrete value is missing, or a gate contradicts another part), `FAIL - blocked-<resource>` (a host, tool, capability or owner action is missing; the status names it) and `FAIL - blocked-decision <aspect-id>#<entry-id>` (an open choice for the owner: the level of its aspect is `ask`, or it spends money, adds an external service or contradicts a direction statement; the status line carries the aspect, the point, what it blocks and the option labels, each with its evidence, and one `option: <label>|<links>|<pros>|<cons>|<facts>` line per option follows it).
2. The orchestrator answers `plan-defect` with an entry in `$TASK_DIR/execution/decisions.md` (`D-<n>`: date, part, problem, decision, files, valid until) and an amendment to the plan part itself (`Files touched`, steps or gate lines), each amended line marked `<!-- amended D-<n> -->`. An executor then re-runs the amended part. A plan-defect decision never settles an owner choice; such a case is handled as a blocked-decision. `blocked-<resource>` goes to the owner through `AskUserQuestion`; the flow never works around the block. `blocked-decision` is not a resource block: the stage files it with `harness-inbox ask --blocking`, in an attended run too, the card becomes `blocked`, and neither `AskUserQuestion` nor the orchestrator answers it.
3. The orchestrator never edits files under any part's `Files touched` or in the app tree itself; every such change is an executor fix pass, so it is logged, snapshotted and verified. The orchestrator writes only `.tasks/<TASK_ID>/` bookkeeping and the helper scripts a decision names under `$TASK_DIR/execution/`.
4. Re-plan threshold: after 10 decisions in one stage, or one decision that amends 3 or more parts, stop the wave loop and propose a delta to the owner: re-enter the spec stage for the affected parts, or record the owner's acceptance of the amendments in `research/answers.md`.
5. Agent decisions: every choice an executor takes in a `decide-and-report` aspect, and every choice it takes on an owner answer, is appended to `$TASK_DIR/execution/aspect-decisions.md` as one block: `### <aspect-id>#<entry-id>`, then `- what:`, `- why:`, one `- option: <label> - <source>` per option looked at, `- where:`, the value as `- rule:`, or `- field:` with `- value:`, or both, in the entry notation of the header of `lib/direction-page.sh`, `- question:` and `- label:` when it relies on an owner answer, and `- owner-only: yes` for a money, external service or direction statement choice. Blocks are only appended and the last block of an id holds; executors write no direction page.

## 17. Flow modes and unattended runs

Applies to the flow stages of section 14. Names in this section are fixed: every command, agent and script cites them verbatim. Step ids, skippability, lean defaults and the defaults of the keys below are data in `ladder.json`, not text here.

### Flags and precedence

| Flag | Meaning |
|---|---|
| `--mode full\|lean` | `full` runs every step; `lean` skips the steps `ladder.json` marks skippable for it. |
| `--skip <id,id>` | Skips the listed step ids. Never-skip ids and `skippable: no` rows are refused. |
| `--unattended` | No question reaches the user; the park-don't-ask rules apply. |
| `--critic-cap N` | Iteration cap of the critic gate (section 10). |

Precedence: flag > `$TASK_DIR/flow-config.json` > `ladder.json` defaults.

`flow-config.json` keys (exact names): `mode`, `skip`, `unattended`, `critic_cap`, `max_parallel`, `allow_high_risk`, `uat`, `usage_limit_max_wait_hours`, `pages_dir`.

A `--skip` that names a never-skip id, or any `skippable: no` row, is refused with an error that names the id; the stage does not start. An accepted skip writes one line to `$TASK_DIR/handoff/<stage>.md`: `Skipped: <id> (<reason>)`, so the next stage and the critic see it.

### Park, don't ask (unattended)

In `--unattended` mode:
1. A blocking question is appended to `execution/unattended/PARKED.md`. The stage continues with independent work inside the same wave, or with other research and spec work. If nothing independent remains, the stage ends and the driver exits 20. In the build stage, a parked `risk: high` wave stops the wave loop: later waves do not run.
2. A non-blocking question becomes an assumption, recorded in `research/answers.md` and in the handoff.
3. A `risk: high` wave is parked unless `flow-config.json` sets `allow_high_risk: true`.
4. A network block (HTTP 403 or timeout) is recorded in `research/needs-delta.md` and in `PARKED.md`. The dependent part is marked `blocked-network`; other parts continue.
5. A critic cap reached, a re-plan threshold (section 16), repeated identical required revisions, or a live-budget overrun parks the stage.
6. No new `state.json` value is introduced. "Parked" is a file (`PARKED.md`) plus exit code 20, and the phase stays `in_progress`. The driver classifies a stage as `parked` when the phase is not `done` and `PARKED.md` has grown since launch.

### Unattended files

All live in `$TASK_DIR/execution/unattended/`:

| File | Content |
|---|---|
| `STATUS.md` | First line `STATE: <RUNNING\|WAITING-USAGE-LIMIT\|AUTH-EXPIRED\|PARKED\|DONE\|FAILED>`, then a UTC timestamp, the stage, `resume_after` (when waiting) and a one-line cause. |
| `RESUME.md` | Current stage, step id, next action and blocked items. |
| `PARKED.md` | Append-only list of parked items. |
| `STOP` | Empty file. When it exists the driver stops. |
| `NEEDS-OWNER` | Empty marker. It exists exactly in the states `AUTH-EXPIRED` and `PARKED`. |
| `driver.log` | Driver log. |

The driver `harness-run` starts one fresh `claude -p` process per stage. Driver exit codes: `20` means the run needs the owner (parked); `21` means the login expired (auth expired).

State, exit and marker table (binding):

| Outcome | `STATUS.md` first line | Exit | `NEEDS-OWNER` | Retry budget |
|---|---|---|---|---|
| all stages done | `STATE: DONE` | 0 | absent | - |
| parked | `STATE: PARKED` | 20 | present | not spent |
| auth expired | `STATE: AUTH-EXPIRED` | 21 | present | not spent |
| failed (budget exhausted) | `STATE: FAILED` | 1 | absent | spent |
| waiting for a usage limit, or running | `STATE: WAITING-USAGE-LIMIT` or `STATE: RUNNING` | none (still running) | absent | not spent |
