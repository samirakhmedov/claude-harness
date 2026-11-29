# Workflow conventions

Single source of truth for every shared contract of the task workflow (planning, execution, verification, diff review). Agents and commands cite sections of this document by number instead of copying them. When a command or agent disagrees with this document, this document wins.

## 1. Language

English only: chat replies, every artifact (`task.md`, `spec.md`, plan parts, critique, verification, review files), commit messages and code comments. There is no language parameter. Quote user text verbatim only when needed, and never translate identifiers.

## 2. PROJECT_ROOT

`PROJECT_ROOT` is the nearest ancestor of `$PWD` (inclusive) that contains a `.claude/` directory; if none exists it is `$PWD`. Compute it once at the start of a command and pass it down to agents as `project_root`. Prompts, commands and agent bodies never contain absolute user paths: every path is built from `$PROJECT_ROOT`, `$TASK_DIR` or `$WORKTREE`.

## 3. TASK_ID

Format: `<PREFIX>-<NNN>-<EN_SLUG>`, validated by the regex `^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$`.

Rules:

1. If `$ARGUMENTS` contains a token matching `^[A-Z]{2,10}-[0-9]+`, use it as `<PREFIX>-<NNN>` (zero-pad the number to at least 3 digits).
2. Otherwise `PREFIX=PERS` and `NNN` = (highest number among existing `.tasks/PERS-*` directories) + 1, zero-padded to 3 digits. With no existing directories, `NNN=001`.
3. `EN_SLUG` = 1 to 4 English kebab-case words chosen by the meaning of the brief (lowercase letters, digits, hyphens only).
4. Create `.tasks/<TASK_ID>/` with plain `mkdir` (no `-p` on the leaf), which is atomic. If it fails because the directory exists, increment `NNN` and retry. Never reuse or overwrite an existing task directory.
5. `TASK_BRANCH = TASK_ID`.
6. After assembling the id, validate it against the regex; if it fails, stop and report.

## 4. Directory layout

```
.tasks/<TASK_ID>/
  task.md              original brief, verbatim
  state.json           machine-readable status (section 5)
  plan-summary.md      optional, written by the plan-summary command
  research/            spec.md and optional notes-<slug>.md
  plan/                index.md, 00-overview.md, NN-<title>.md, waves.json, _open_issues.md
  critique/            critique.md (overwritten each iteration)
  execution/           executor-log.md, snapshots/ (in-place mode only), wave reports
  verification/        verification.md
.tasks/_reviews/<slug>/
  review.diff          the reviewed diff
  review.md            synthesized findings (section 11)
.worktrees/<name>/     git worktrees only (never committed)
```

Scratch files live inside `.tasks/`. `execution/snapshots/` may be pruned after a task is complete.

## 5. state.json

Each task directory holds one `state.json`. Phase fields are only present once the phase has started. Allowed values are listed with `|` in the example below; real files contain exactly one value per field (`branch` and `worktree` are `null` in in-place mode).

```json
{
  "task_id": "PERS-002-add-backup-script",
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

Write rule: always update `state.json` with `python3`, passing every value through environment variables (read with `os.environ`) and loading/dumping the file with the `json` module. Never interpolate shell values into Python source or build JSON by string concatenation. The orchestrator command owns this file; agents never modify it.

## 6. Isolation

Auto-detection at the start of a task:

- If `git rev-parse HEAD` succeeds (a repository with at least one commit), isolation is `worktree`: the task runs in `.worktrees/<TASK_ID>` on branch `<TASK_ID>`, created through `_workflow-worktree` (section 10). `WORKTREE` is that path.
- Otherwise isolation is `in-place`: `WORKTREE=$PROJECT_ROOT`, no branch is created, and the final report lists changed files instead of a `git diff --stat`.

In-place rules:

1. Before each wave, archive the union of that wave's `Files touched` (only those that already exist) into `execution/snapshots/wave-N.tar` with `tar`. This is the manual rollback path.
2. Any overlap between the `Files touched` of two parts, or between a part's `Files touched` and another part's `Inputs` that it modifies, forces those parts into separate waves.
3. Agents receive `worktree: none` in in-place mode and treat it as `$PROJECT_ROOT`. Git rules in this document apply only when a repository exists.

Worktree mode: `.worktrees/` and `.tasks/` are added to `.git/info/exclude`. Removal is `git worktree remove <path>` without `--force`.

## 7. Discovered gates

The stack is never assumed. The researcher builds a project profile using Glob, Grep and Read only (no installs, no network):

- Manifests and build files: `package.json`, `pyproject.toml`, `requirements*.txt`, `Cargo.toml`, `go.mod`, `pom.xml`, `build.gradle*`, `pubspec.yaml`, `Gemfile`, `Makefile`, `justfile`, `Dockerfile`, `*.sh`.
- Lint, format and type configuration: `.eslintrc*`, `ruff.toml`, `.golangci.*`, `analysis_options.yaml`, `.editorconfig`, `.pre-commit-config.yaml`.
- CI definition files, used only as a hint for canonical commands, never as a service to call.
- Convention documents: `CLAUDE.md`, `AGENTS.md`, `README*`, `CONTRIBUTING*`, `docs/*.md`.

The spec records the result as a table:

| check | command | source file:line | available |
|---|---|---|---|
| (for example) lint | the exact command | where it was found | output of `command -v <tool>` (yes or no) |

Rules:

1. The planner takes gate commands ONLY from this table or from the builtin list below.
2. A gate whose tool is unavailable is marked `skip-if-unavailable`; the verifier reports it as DEFERRED with the exact command. Tools are never installed automatically, except recorded sbx-VM installs under section 17.
3. Builtin fallback gates (used when nothing is discovered): `test -f`, `test -s`, `bash -n`, `python3 -m py_compile`, `jq empty`, `node --check`, `grep -q`, and a YAML parse when the `yaml` module exists. `shellcheck` is used only if present.
4. Every gate is a single deterministic command whose exit code decides pass or fail, run as one `bash -euo pipefail` script.
5. `docs_paths` handed to agents lists only files that exist.
6. **Fail closed.** A gate line may print DEFERRED only when its tool is absent (`command -v <tool>` fails) or when the host capabilities (rule 7) record what it needs as absent. An environment opt-in that skips by default (for example a `RUN_GRADLE=1` switch that makes Gradle lines run) is forbidden: where the tool exists, the line runs. The verifier FAILs any DEFERRED line whose tool is present.
7. **Re-measure on the build host.** The `available` column describes the host where the spec was written. `execute-task` (Step 0.3) re-measures every row with `command -v` on the host that runs the gates, merges `$PROJECT_ROOT/HOST-CAPABILITIES.json` when it exists (written by `.agents/bin/probe-sandbox.sh` in the sbx VM; the legacy macOS writer is `resources/user-agent/bootstrap/android-macos.sh`), and writes `$TASK_DIR/execution/host-capabilities.md`. Executors and verifiers use that file, not the spec column.
8. **Shell pitfalls under `bash -euo pipefail`.** A bare `! cmd` line and an `a && b` check are exempt from `set -e` and never fail the script; `producer | grep -q .` can die of SIGPIPE and pass. Write negative checks as `if grep -qE '<pattern>' <file>; then echo "forbidden: <pattern>"; exit 1; fi`, or capture first: `out=$(producer || true); if [ -n "$out" ]; then echo "$out"; exit 1; fi`.
9. **Shared-cache tools run one at a time.** Commands that share a cache, daemon or device across parallel executors (Gradle and its wrapper, the emulator and `adb`, package managers writing one store) run through `bash "$PROJECT_ROOT/.agents/bin/serial-run.sh" <tool> -- <command>`. It reports wait and run time on stderr and warns when a run exceeds 10 minutes; the executor copies such a warning into its status line.
10. **Scope in parallel waves.** The gate of a part that shares its wave checks only that part's files or modules; repository-wide checks (root lint or format tasks, repository-wide greps) belong to single-part waves or to the per-wave verifier. A gate line asserting a global fact that a later part legitimately changes (a count, "not present yet") ends with `# valid until part NN`; after part NN has run, verifiers skip that line and say so.

## 8. Commit safety

Commits are made only when the user asks. No command in this set pushes; pushing happens only on an explicit user request outside these commands. Guards:

1. Subject is an English imperative sentence of at most 72 characters; no attribution trailers and no task-id markers unless the user asks.
2. Stage with specific paths only (`git add <path>`); never `git add -A` or `git add .`.
3. Never use `--no-verify`, `--force`, `-f` on push, `reset --hard`, `branch -D`, or `git clean -f`.
4. Do not commit on `main`, `master` or `release/*` without an explicit user request; create a branch first.
5. Refuse to commit when any staged path matches `.env*`, `.keys/`, `*.pem` or `id_rsa*`, or when more than 50 files are staged. Report the offending paths and stop.
6. Never write secrets or tokens to logs, artifacts or chat.

## 9. Agent input contracts

Orchestrators pass inputs as named values in the prompt. Agents read only what is listed; every path is absolute at runtime but derived from `$PROJECT_ROOT`.

### wf-researcher

- Inputs: `task_dir`, `brief_path`, `iteration`, `critique_path` (optional; present when `iteration` > 1), `project_root`, `worktree` (path or `none`).
- Output: `research/spec.md` (ten sections, including the discovered project profile, reuse audit and contracts inventory). Touches only `research/`.

### wf-planner

- Inputs: `task_dir`, `spec_path`, `brief`, `docs_paths`, `iteration`, `critique_path`.
- Output under `plan/`: `index.md`, `00-overview.md`, `NN-<title>.md` parts, `waves.json`, `_open_issues.md`.

### wf-critique

- Inputs: `task_dir`, `plan_path`, `spec_path`, `brief`, `docs_paths`, `iteration`.
- Output: `critique/critique.md` with verdict PASS or FAIL and concrete per-part revisions.

### wf-executor

- Inputs: `task_dir`, `part_path`, `spec_path`, `worktree` (path or `none`), `project_root`, `wave_id`, `docs_paths` (existing files only), `iteration` (1 for a first attempt; 2 or more after a verifier FAIL with a fix brief).
- Output: the part's `Files touched` only, plus one status line appended to `execution/executor-log.md`. Reply: part id, PASS or FAIL, the status line, files changed, one-sentence summary.

### wf-verifier

- Inputs: `task_dir`, `plan_path`, `spec_path`, `worktree`, `iteration`; optional: `brief_path` (defaults to `$task_dir/task.md`), `docs_paths`, `project_root`.
- Output: `verification/verification.md` with verdict PASS, PASS-WITH-DEFERRED or FAIL. Read-only on implementation files.
- Optional `scope`: `wave N`. When set, verify only that wave's parts and write `verification/wave-N.md` instead of `verification/verification.md`.
- Optional `lint_report_path`: absolute path of the `fl-linter` JSON for that wave (`verification/wave-N-lint.json`). When absent, the verifier records "linter skipped: no rules file".

### review-lens

- Inputs: `DIFF_PATH` (unified diff file), `REPO_PATH` (working tree or worktree at the reviewed ref), `CHANGED_FILES`, `BRIEF` (optional), `CRITERION` (one of the criteria in section 11).
- Output: a JSON array of findings (section 11), at most 5.

### review-synth

- Inputs: `FINDINGS` (array of lens outputs), `DIFF_PATH`, `OUT_PATH`, `BRIEF` (optional).
- Output: the file at `OUT_PATH` in the `review.md` format (section 11), at most 10 findings.

The `fl-*` agents of the flow stages (`fl-scoper`, `fl-topic`, `fl-spec`, `fl-linter`, `fl-release`, `fl-critic`) have their input contracts in section 14.

## 10. Fragment contracts

### _workflow-worktree

- Inputs: `NAME`, `BASE`, `MODE`.
- Outputs: `WORKTREE`, `BRANCH`, `ISOLATION`.
- `MODE` values:
  - `new-branch`: `git worktree add -b <NAME> .worktrees/<NAME> <BASE>`.
  - `existing-branch`: `git worktree add .worktrees/<NAME> <NAME>`. Chosen automatically when `git show-ref --verify refs/heads/<NAME>` succeeds.
  - `detached`: `git worktree add --detach .worktrees/<NAME> <BASE>`.
- If the current checkout already is the requested branch, or no repository with a commit exists, the fragment returns `ISOLATION=in-place` with `WORKTREE=$PROJECT_ROOT`. A dirty tree is reported, never discarded.

### _workflow-resolve-diff-target

- Flags: `--staged`; `--base <ref>`; `--range A..B`; `--commit <sha>`; `--files <paths>`. Default (no flag): staged plus unstaged changes versus `HEAD`.
- Outputs: `DIFF_PATH`, `CHANGED_FILES`, `REPO_PATH`, `BASE_REF`, `HEAD_REF`, `SLUG`.
- When the target ref is not checked out, `REPO_PATH` is a detached worktree from `_workflow-worktree`; otherwise it is `$PROJECT_ROOT`.
- No-git behaviour: if there is no repository or no commit, positional paths or `--files` switch to whole-file review, producing a synthetic diff of each file against `/dev/null` and printing an explicit message that the review covers whole files. With no paths in that situation, stop and ask the user for paths. Never invent a file set.

### _workflow-critic-gate

- Inputs: `STAGE`, `ARTEFACT_PATHS`, `PRODUCER`, `RUBRIC_PATH`.
- Outputs: `VERDICT` (PASS or FAIL), `ITER`.
- The critic is `fl-critic` (model in section 13). Its report is written to `critique/<stage>.md` and overwritten each iteration.
- Loop: spawn the critic on `ARTEFACT_PATHS` with `RUBRIC_PATH`. On FAIL, re-run `PRODUCER` with `critique_path` set to `critique/<stage>.md` and an incremented `iteration`, then spawn the critic again. The loop has a cap of 5 iterations. At the cap the orchestrator stops and asks the user how to proceed; it never passes a failed stage silently.

## 11. Review artifacts

Output directory: `.tasks/_reviews/<slug>/` containing `review.diff` and `review.md`.

Criteria: `correctness`, `design`, `conventions`, `security`, `resilience`, `tests-and-other`.

Lens finding JSON schema (one array per lens call; empty array if nothing found):

```json
[
  {
    "id": "correctness-1",
    "file": "path/relative/to/repo.ext",
    "new_line": 42,
    "old_line": null,
    "side": "new",
    "severity": "major",
    "criterion": "correctness",
    "comment": "Concrete observation or question about the code.",
    "rationale": "Short diagnostic reasoning."
  }
]
```

Field rules: `side` is `new` or `old`; the referenced line must exist inside a hunk of the diff; `severity` is `critical`, `major`, `minor` or `nit`; comments never mention lenses, subagents or AI.

Caps: at most 5 findings per lens, at most 10 after synthesis. Synthesis verifies hunks, deduplicates, ranks by severity then criterion, and writes in a collegial tone.

`review.md` format:

```markdown
# Review: <title or slug>
<!-- Edit this file: set Decision to keep or drop for each finding, then say "done". -->

---

## Finding 1
**File:** path/to/file.ext:42
**Severity:** major
**Criterion:** design

**Comment:**
Collegial question or remark about the code.

**Decision:** keep | drop

<details>
<summary>Rationale (diagnostic only)</summary>
Short explanation.
</details>

---
```

The review command waits for the user to reply "done" (no output of kept findings before that), then prints the findings whose Decision is `keep`. Nothing is posted anywhere.

## 12. Generic lessons

1. Reuse audit: before creating any file, function or widget, grep the repository for an existing equivalent. The spec carries a mandatory "Reuse audit" section; plans cite it and duplicates are defects.
2. Contracts inventory: identifiers, keys, names and formats that an external source requires verbatim (config keys, schema fields, environment variables, file formats, event names) are listed in the spec before planning. Executors and verifiers enforce "none invented, none omitted".
3. Follow the patterns found in the repository rather than generic best practice.
4. No task-id markers (such as `PERS-NNN`) in production code, TODO comments or test ids. This check is on by default; the spec may disable it explicitly.
5. UI or visual tasks get a dedicated verification part containing an element checklist. Without screenshot tooling the check is reported as DEFERRED together with the checklist, never as "check manually".

## 13. Models and fallback

| Role | Model |
|---|---|
| wf-researcher | sonnet |
| wf-planner | sonnet |
| wf-verifier | sonnet |
| wf-critique | opus |
| review-synth | opus |
| wf-executor | haiku (sonnet for judgement-heavy rewrites) |
| review-lens | sonnet |
| review-diff orchestrator | sonnet |
| fl-scoper | sonnet |
| fl-topic | sonnet |
| fl-spec | sonnet |
| fl-linter | haiku |
| fl-release | sonnet |
| fl-critic | opus |

Model pins in a command's frontmatter (`model: sonnet`) apply only when the command runs as a slash command in a session whose root holds the command file; a command name typed as plain text runs in the session's own model. The stage session check (section 14, item 5) catches the usual cause, a session started outside `PROJECT_ROOT`.

If a named agent type is not available at runtime, the orchestrator falls back to a `general-purpose` agent whose prompt contains the full agent body inlined plus the same named inputs. Agent files are therefore self-contained and cite this document only for shared contracts.

## 14. Flow stages

The flow is the "large task" path next to the "small task" path (`plan-task` then `execute-task`, which stay valid and unchanged). It runs in five stages: one small owner-side stage, then four stages that run inside the agent sandbox.

### Chain and sessions

1. Chain: `flow-research -> flow-spec -> flow-build -> flow-release`. Every stage runs inside the one sbx microVM on the mounted project directory, started with `sbx run` or `sbx exec` in the project directory. Web fetches, downloads and resource extraction happen only inside the sbx VM, on hosts allowed by sbx policy (sandbox rule below). The optional `flow-init` is legacy: it runs owner-side on the Linux VM (initial research of scope and harness only), then `resources/user-agent/flow-bundle.sh` copies all context into an import-ready directory `bundles/<TASK_ID>/` for the legacy macOS import. On sbx no copy or import is needed. The unattended driver `.agents/bin/flow-run.sh` starts a fresh `claude -p` process per stage (section 17), which satisfies the fresh-session rule of item 3; interactive use keeps that rule as a convention only.
2. One session per stage. Each stage starts only from `$TASK_DIR/handoff/<previous-stage>.md` plus the artefacts that handoff names. Chat history is never an input.
3. Each stage ends with the critic gate (`_workflow-critic-gate`, section 10, cap of 5 iterations). It then writes `$TASK_DIR/handoff/<stage>.md` (template `.agents/docs/flow/templates/handoff.md`) and prints an instruction to continue in a fresh session. In interactive use the harness cannot force a fresh session; this is a convention only. The unattended driver starts a fresh process per stage (section 17).
4. Every stage command validates `TASK_ID` against `^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$` (section 3) before any path is built from it.
5. Session check (every stage's Step 0). Stop with "restart Claude in `<PROJECT_ROOT>`; in the sbx sandbox, `sbx run` or `sbx exec` in the project directory starts there" when `$PROJECT_ROOT/.claude/agents/wf-executor.md` is missing, or when the agent types `wf-executor`, `wf-verifier` and `fl-critic` are not in the session's list of available agents (all agents would run as inlined `general-purpose` fallbacks and command model pins would not apply). Record the session model, its start directory and the `measured_utc` of `$PROJECT_ROOT/HOST-CAPABILITIES.json` (when present) in the stage handoff. When `$PROJECT_ROOT/IMPORT-REFRESH.log` exists (legacy macOS import only; sbx never writes it), read its last entry and list its `kept` files (owner copies waiting as `<file>.owner`) in the handoff as open items.

### Task directories and files added by the flow

The `flow-init` outputs (`research/needs.md`, `harness/profile.proposed`, `bundles/<TASK_ID>/`) and the owner/sandbox split are legacy-optional: the sbx path creates none of them.

- `research/`: extra `NN-<topic>.md` per research topic with fixed numbers (01 sources, 02 stack, 03 resources, 04 harness, 05 planning-approach, 06 specialists, 07 testing), `00-scope.md`, `answers.md` (user answers), `needs.md` (needs list written by `flow-init`, template `needs.md`), `needs-delta.md` (written by `flow-research` in the sandbox), `raw/<name>/` (untrusted downloads made in the sandbox), and `spec.md` assembled by `flow-spec`.
- `harness/profile.proposed` (legacy-optional): sandbox profile proposal for the macOS path (see the sandbox rule below); sbx runs do not create it.
- `specs/`: six spec documents (`code-style.md`, `architecture.md`, `design.md` when applicable, `maintenance.md`, `testing.md`, `requirements.md`) plus `lint-rules.md` (template `lint-rules.md`).
- `plan/agile.md`: Agile map (epics, sprints, stories, UAT, retrospective), written by `flow-spec`.
- `handoff/`: `init.md`, `research.md`, `spec.md`, `build.md`, `release.md`.
- `verification/wave-N.md` and `verification/wave-N-lint.json`: per-wave reports of `execute-task --verify-each-wave` (`wf-verifier` with `scope`, `fl-linter` output). The linter JSON exists only when `specs/lint-rules.md` exists.
- `critique/<stage>.md`: stage critic reports (`fl-critic`), stages `init`, `research`, `spec`, `build`, `release`.
- `bundles/<TASK_ID>/` (legacy-optional, macOS import only): the import-ready copy of the canon and the task made by `flow-bundle.sh` (real directories only, no symlinks, no secrets, no `agent-sandbox.sh`), with `CLAUDE.md` for the sandbox and `BUNDLE-MANIFEST.txt`.
- `release/`: `e2e.md`, `uat.md` (template `uat-checklist.md`), `feedback.md`, `fixes.md`, `retro.md`.
- `execution/host-capabilities.md` (section 7, rule 7), `execution/decisions.md` (section 16), `execution/live-budget.json` (section 15), `execution/owner-checks.md` (owner-decided reviews and checks, `flow-build` Step 2).
- `flow-config.json` (task root): stage flags and defaults, see section 17.
- `execution/unattended/*` (`STATUS.md`, `RESUME.md`, `PARKED.md`, `STOP`, `NEEDS-OWNER`, `driver.log`): unattended run state, see section 17.
- Written at the project root by the sandbox tooling and read by the flows: `HOST-CAPABILITIES.json` (`.agents/bin/probe-sandbox.sh` in the sbx VM; `resources/user-agent/bootstrap/android-macos.sh` is the legacy writer) and, legacy only, `IMPORT-REFRESH.log` (`agent-sandbox.sh refresh`).

### state.json extension

Additive keys under `phases` (section 5 write rule applies; the orchestrator command owns the writes):

- `phases.flow_init`, `phases.flow_research`, `phases.flow_spec`, `phases.flow_build`, `phases.flow_release`, each `{"status": "in_progress|done|failed", "iter": N}`.

Top-level `status` lifecycle (values are the section 5 set only):

| Stage | Top-level `status` written |
|---|---|
| `flow-init` | keeps `planning` |
| `flow-research` | keeps `planning` |
| `flow-spec` | keeps `planning`; sets `planned` when its critic gate passes |
| `flow-build` | sets `executing` at start; `execute-task` then sets `done` after verifier PASS (`execute-task.md` Step 3); `flow-build` sets `status` back to `executing` and `phases.flow_build.status` to `done` once `execute-task` returns |
| `flow-release` | sets `done` |

`done` written by `execute-task` is an intermediate value that `flow-build` reverts to `executing`. Consequently, only `flow-release` sets `done` for the task as a whole.

### Fixed file map

The file map below is the single list of names that all flow parts use. Paths are relative to `$PROJECT_ROOT`.

- Conventions: `.agents/docs/workflow-conventions.md` (new section 14 "Flow stages", additive rows in sections 9 and 13).
- Flow doc: `.agents/docs/flow.md`.
- Commands: `.agents/commands/flow-init.md`, `flow-research.md`, `flow-spec.md`, `flow-build.md`, `flow-release.md`.
- Fragment: `.agents/commands/_workflows/_workflow-critic-gate.md`.
- Script: `resources/user-agent/flow-bundle.sh` (the one bundling script; run by `flow-init`).
- Agents: `.claude/agents/fl-scoper.md`, `fl-topic.md`, `fl-spec.md`, `fl-linter.md`, `fl-release.md`, `fl-critic.md`.
- Research topics: `.agents/docs/flow/topics/research-{sources,stack,resources,harness,planning-approach,specialists,testing}.md`.
- Spec topics: `.agents/docs/flow/topics/spec-{code-style,architecture,design,maintenance,testing,requirements}.md`.
- Rubrics: `.agents/docs/flow/rubrics/{init,research,spec,build,release}.md`.
- Templates: `.agents/docs/flow/templates/{handoff,needs,lint-rules,uat-checklist,sandbox-claude}.md`.
- Optional validator: `resources/user-agent/tests/profile-check.sh`.

### Agent input contracts (flow agents)

Names follow section 9 conventions. Questions are asked only by the orchestrator, never by an agent directly.

- `fl-scoper`: `task_dir`, `brief_path`, `project_root`, `iteration`, `answers_path` (optional). Decides depth tier, reasoning level and which topics are needed. Runs owner-side in `flow-init`, makes no network request.
- `fl-topic`: `task_dir`, `topic_path`, `project_root`, `iteration`, `depth_tier`, `number` (optional output number), `location` (`owner` for the harness topic in `flow-init`: documentation pages only, no downloads; `sandbox` for the other topics in `flow-research`: fetch, download and extract allowed on allowlisted hosts), `answers_path` (optional). Returns its questions as JSON. Each question has `question`, `blocking` and an `options` array. Each item of `options` carries `label`, `links`, `pros`, `cons` and `facts`.
- `fl-spec`: `task_dir`, `topic_path`, `project_root`, `iteration`, `mode` (`spec` or `agile-map`).
- `fl-linter`: `task_dir`, `rules_path`, `paths`, `project_root`. Output: a JSON array of the section 11 finding schema plus a `rule_id` field.
- `fl-release`: `task_dir`, `project_root`, `iteration`, `mode` (`e2e`, `uat` or `retro`).
- `fl-critic`: `task_dir`, `stage` (`init`, `research`, `spec`, `build` or `release`), `rubric_path`, `artefact_paths`, `iteration`. Verdict PASS or FAIL, written to `critique/<stage>.md`.

Question rules:

- The orchestrator batches questions to the user, at most 4 per `AskUserQuestion` call.
- Options are neutral. An agent never ranks, prefers, pre-selects or labels an option as better, and never orders options by its own preference. There is no agent opinion field in any question.
- An unanswered non-blocking question becomes a recorded assumption in `answers.md` and in the handoff. A blocking question stays open until the user answers it.

### Sandbox rule

- sbx path: the sandbox needs no profile file. The owner sets network access with `sbx policy allow network <host>` (optionally with the kit in `resources/sbx/kit/`). A host the sandbox turns out to need is recorded in `research/needs-delta.md` as the exact `sbx policy allow network <host>` line for the owner.
- Legacy macOS path only: `harness/profile.proposed` is a KEY=VALUE file for `agent-sandbox.sh`, written owner-side by `flow-init`; a host the sandbox later needs is opened by the owner with `sudo ./agent-sandbox.sh allow NAME DOMAIN`.
- Owner-side work (on the host, outside the VM) never fetches, downloads, extracts or measures resources; that is the sandbox's job. Legacy `flow-init` may only read documentation pages for the harness topic.
- Legacy: `flow-bundle.sh` is the only script `flow-init` runs besides `profile-check.sh`. Agents never run `agent-sandbox.sh`.
- Legacy macOS path only: the owner reviews the proposal, runs `sudo ./agent-sandbox.sh create NAME --profile FILE` and types the sandbox name at the consent prompt.
- Owner-only host acts, never run by an agent: create the sandbox, `sbx policy allow network <host>`, start the host emulator, `sbx login`, and `caffeinate` (the owner runbook is `resources/sbx/OWNER-RUNBOOK.md`).
- `sudo` is allowed only inside the sbx VM (marker `IS_SANDBOX=1` with non-empty `SANDBOX_NAME`), and only for package installs recorded in `resources/sbx/provision/`. The `sudo-guard.sh` `PreToolUse` hook enforces this. `sudo` is forbidden everywhere else, including the host. A missing or broken guard means: do not use `sudo`. The VM is the boundary; the allowlist is hygiene, not a security boundary.
- Legacy macOS path: the only profile keys are the twelve (retired on sbx, not extended): `TASK_SUMMARY`, `TOOLS_BREW`, `TOOLS_NPM`, `TOOLS_PIP`, `ALLOW_DOMAINS`, `INSTALL_DOMAINS`, `ALLOW_BROWSER`, `ALLOW_SIMULATOR`, `ALLOW_GUI`, `STRICT_DNS`, `STRICT_TRUSTD`, `EXTRA_LOCAL_PORTS` (alias `AGENT_LOCAL_PORTS`). No agent adds a key outside this list.
- Legacy macOS path: profile limits and the baseline hosts are in `.agents/docs/flow/templates/needs.md`.

## 15. Live-call budget

Some tasks allow a few real requests to a third-party service (a live smoke). The budget is the owner's decision; it is enforced, not only described.

1. Before any live request, the plan part that makes them writes `$TASK_DIR/execution/live-budget.json`: `{"hosts": {"<host>": <allowed requests>}, "attempts_allowed": 1, "attempts_used": 0, "source": "<answer numbers>"}`. The numbers come from `research/answers.md`, never from the planner or the orchestrator.
2. Every live-call script increments `attempts_used` before an attempt and decrements the host counter before each request; it refuses (exit non-zero, no request sent) when a counter would go below zero or `attempts_used` would exceed `attempts_allowed`.
3. An offline rehearsal (the same script with the network path pointed at a dead proxy or a stub) passes before attempt 1; its log is kept next to the budget file.
4. A further attempt needs a fresh owner answer recorded in `research/answers.md` that names the extra requests; only then does the orchestrator raise the counters. A standing instruction such as "go --auto" or "don't stop for my approval" never covers spending live budget.
5. Verifiers and the build critic compare the actual requests (the script's own log) with the budget. An overrun is a FAIL and is reported in the handoff, even after the code was fixed.

## 16. Plan defects and orchestrator edits

1. Executor statuses besides PASS: `FAIL - judgement-required` (a step needs a decision; escalate to sonnet), `FAIL - plan-defect` (the part cannot be done as written: a file outside `Files touched` must change, a dependency or concrete value is missing, or a gate contradicts another part) and `FAIL - blocked-<resource>` (a host, tool, capability or owner action is missing; the status names it).
2. The orchestrator answers `plan-defect` with an entry in `$TASK_DIR/execution/decisions.md` (`D-<n>`: date, part, problem, decision, files, valid until) and an amendment to the plan part itself (`Files touched`, steps or gate lines), each amended line marked `<!-- amended D-<n> -->`. An executor then re-runs the amended part. `blocked-<resource>` goes to the owner through `AskUserQuestion`; the flow never works around the block.
3. The orchestrator never edits files under any part's `Files touched` or in the app tree itself; every such change is an executor fix pass, so it is logged, snapshotted and verified. The orchestrator writes only `.tasks/<TASK_ID>/` bookkeeping and the helper scripts a decision names under `$TASK_DIR/execution/`.
4. Re-plan threshold: after 10 decisions in one stage, or one decision that amends 3 or more parts, stop the wave loop and propose a delta to the owner: re-enter `flow-spec` for the affected parts, or record the owner's acceptance of the amendments in `research/answers.md`.

## 17. Flow modes and unattended runs

Applies to the flow stages of section 14 (`flow-research`, `flow-spec`, `flow-build`, `flow-release`) and to the legacy `flow-init`. Names in this section are fixed: every command, agent and script cites them verbatim.

### Flags, precedence and defaults

| Flag | Meaning |
|---|---|
| `--mode full\|lean` | `full` runs every step. `lean` skips every step marked skippable in the table below. |
| `--skip <id,id>` | Skips the listed step ids. Never-skip ids and "no" rows are refused (see below). |
| `--unattended` | No question reaches the user; the park-don't-ask rules apply. |
| `--critic-cap N` | Iteration cap of the critic gate (section 10). |

Precedence: flag > `$TASK_DIR/flow-config.json` > default.

Defaults:
- `mode`: `lean` when `IS_SANDBOX=1` and `SANDBOX_NAME` is non-empty, otherwise `full`.
- `max_parallel`: 2 (the most executors `execute-task` runs at once).
- `usage_limit_max_wait_hours`: unset, which means wait until the `STOP` file exists.
- `uat`: `defer` when unattended; interactive runs keep the existing question path.
- `critic_cap`: 2 for the flow-config default of the flow stages; callers of `_workflow-critic-gate` without a flow-config keep the section 10 cap of 5. `allow_high_risk`: `false`. `unattended`: `false`. `skip`: empty.

`flow-config.json` keys (exact names): `mode`, `skip`, `unattended`, `critic_cap`, `max_parallel`, `allow_high_risk`, `uat`, `usage_limit_max_wait_hours`.

### Step ids

Skippable values: `yes` may be skipped; `no` is refused; `conditional` is skipped only when its stated condition holds; `defer` is recorded as deferred, not skipped.

| Step id | Stage | Skippable | Lean default | Note |
|---|---|---|---|---|
| `init.scope` | init | yes | keep | replaced by default tier `light` plus a one-line scope when skipped |
| `init.harness` | init | yes | skip | the sbx path needs no harness profile |
| `init.needs` | init | yes | skip | the policy list replaces the approval |
| `init.bundle` | init | yes | skip | legacy copy step |
| `init.critic` | init | yes | skip | gate for a stage that no longer exists |
| `research.topic.sources` | research | yes | skip unless needed | |
| `research.topic.resources` | research | yes | skip unless needed | |
| `research.topic.planning-approach` | research | yes | skip unless needed | |
| `research.topic.specialists` | research | yes | skip unless needed | |
| `research.topic.stack` | research | no | keep | feeds the spec profile table |
| `research.topic.testing` | research | no | keep | feeds `specs/testing.md` |
| `research.qa` | research | yes | assumptions | non-blocking questions become assumptions (section 17 park rules) |
| `research.critic` | research | yes | skip | |
| `spec.requirements` | spec | no | keep | becomes spec section 2 |
| `spec.testing` | spec | no | keep | becomes spec section 4 |
| `spec.architecture` | spec | no | keep | becomes spec section 5 |
| `spec.code-style` | spec | yes | skip | |
| `spec.maintenance` | spec | yes | skip | |
| `spec.design` | spec | yes | skip | |
| `spec.lint-rules` | spec | yes | skip | the verifier then records "linter skipped" |
| `spec.agile` | spec | yes | skip | `plan/agile.md` |
| `spec.critic` | spec | yes | skip | the plan critique (`plan.critique`) still runs |
| `plan.planner` | plan | no | keep | produces `waves.json` |
| `plan.critique` | plan | no | keep | atomicity and waves check |
| `build.verify-each-wave` | build | yes | skip | on in `full`, off in `lean` |
| `build.final-verifier` | build | no | keep | the only completion gate |
| `build.snapshots` | build | no | keep | in-place rollback path (section 6) |
| `build.critic` | build | yes | skip | the verifier already gates |
| `release.e2e` | release | conditional | keep | kept when the spec has an E2E check; otherwise DEFERRED |
| `release.uat` | release | defer | defer | unattended: all rows `not tested`, DEFERRED with the checklist |
| `release.retro` | release | yes | skip | |
| `release.critic` | release | yes | skip | |

Always-on, never skipped: the TASK_ID regex check (section 3), the session check (section 14 item 5), `state.json` writes (section 5), handoffs, the safety rules, the live-call budget (section 15), the plan-defect rules (section 16) and the fail-closed gates (section 7 rule 6).

A `--skip` that names a never-skip id, or any "no" row, is refused with an error that names the id; the stage does not start. An accepted skip writes one line to `$TASK_DIR/handoff/<stage>.md`: `Skipped: <id> (<reason>)`, so the next stage and the critic see it.

### Park, don't ask (unattended)

In `--unattended` mode:
1. A blocking question is appended to `execution/unattended/PARKED.md`. The stage continues with independent work inside the same wave, or with other research and spec work. If nothing independent remains, the stage ends and the driver exits 20. In `flow-build`, a parked `risk: high` wave stops the wave loop: later waves do not run.
2. A non-blocking question becomes an assumption, recorded in `research/answers.md` and in the handoff.
3. A `risk: high` wave is parked unless `flow-config.json` sets `allow_high_risk: true`.
4. A network block (HTTP 403) is recorded in `research/needs-delta.md` and in `PARKED.md`. The dependent part is marked `blocked-network`; other parts continue.
5. A critic cap reached, a re-plan threshold (section 16), repeated identical required revisions, or a live-budget overrun parks the stage.
6. No new `state.json` value is introduced. "Parked" is a file (`PARKED.md`) plus exit code 20; the phase stays `in_progress`.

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

Driver exit codes: `20` means the run needs the owner (parked); `21` means the login expired (auth expired).

State, exit and marker table (binding):

| Outcome | `STATUS.md` first line | Exit | `NEEDS-OWNER` | Retry budget |
|---|---|---|---|---|
| all stages done | `STATE: DONE` | 0 | absent | - |
| parked | `STATE: PARKED` | 20 | present | not spent |
| auth expired | `STATE: AUTH-EXPIRED` | 21 | present | not spent |
| failed (budget exhausted) | `STATE: FAILED` | 1 | absent | spent |
| waiting for a usage limit, or running | `STATE: WAITING-USAGE-LIMIT` or `STATE: RUNNING` | none (still running) | absent | not spent |

Mechanical needs-owner signal: a parking stage appends to `execution/unattended/PARKED.md` and ends with its phase in `state.json` still `in_progress`. The driver classifies the stage as `parked` when the phase is not `done` and `PARKED.md` has grown since launch.

### Driver and installs

- `.agents/bin/flow-run.sh` starts one fresh `claude -p` process per stage. The stage session check (section 14 item 5) applies to each process.
- The installer in sbx mode is the `execute-task` orchestrator, never the executors. `wf-executor` and the `fl-*` agents return `FAIL - blocked-<tool>` when a tool is missing. The orchestrator runs the recorded install (section 7 rule 2 exception), appends the package to `resources/sbx/provision/apt-packages.txt` (or a non-apt artefact to `resources/sbx/provision/tools.lock`), logs a `D-<n>` decision in `execution/decisions.md` and re-runs that part once.

### state.json additive key

A stage that the sbx path bootstraps itself, with `flow_init` skipped, records `phases.flow_init = {"status":"done","skipped":true}`. The `skipped` key is additive; the section 5 status set is unchanged.
