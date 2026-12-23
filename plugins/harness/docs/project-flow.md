# Project flow

One walkthrough of `/harness:project`: a large brief becomes a prepared board of cards that the card loop can run. The command prepares everything and prints a launch line; it never starts the run. The example project id is `ABC-001-shop`. Step order, tiers and skippability are data in `${CLAUDE_PLUGIN_ROOT}/ladder/ladder.json` (profile `project`); contracts are in `${CLAUDE_PLUGIN_ROOT}/docs/conventions.md` (sections 5, 9, 14, 17), which wins on any disagreement. The command text is `${CLAUDE_PLUGIN_ROOT}/commands/project.md`; the deterministic gates are the subcommands of `harness-project`, none of which runs a model. Everything is in English.

Start: `/harness:project "<brief>" [--brief-file PATH] [--project ID] [--lane-prefix P] [--max-cards N]`. The project directory is `.tasks/ABC-001-shop/` and it always runs in place (no worktree). The board is created under `.tasks/ABC-001-shop/board`.

The nine stages below group the ladder stages `prepare`, `research`, `spec`, `decompose`, `sweep` and `launch`. Each stage ends with `harness-ladder audit`, a handoff in `handoff/<stage>.md` and the next stage refuses to start on an incomplete ledger.

## Stage 1: Preflight and intake

- Command: the preflight injection of the command, then `harness-state alloc` for a new project (with `--brief-file` when a brief file is given; with `--prefix`, `--number`, `--slug` and `--exact` for an unknown `--project` id) and `harness-preflight --stage prepare --task ABC-001-shop --ensure-isolation --in-place`.
- Writes: `project.md`, `task.md` (both `# ABC-001-shop`, a blank line and the brief unchanged; with a brief file the script writes them, with brief text the command writes them with the Write tool), `flow-config.json` with `"profile": "project"`, `state.json`, and the intake values `project.board_dir`, `project.lane_prefix`, `project.max_cards`.
- Ledger steps: `prepare.preflight` and `prepare.isolation`.
- Owner actions: give the brief as text or as a file (`--brief-file PATH`) and, optionally, the flags. The key never comes from a token inside the brief. The checks below run before anything is written:
  - No `--project`: a new project; the key comes from the workspace-prefix allocation.
  - `--project ID` with an existing directory: an existing id resumes (see Resume); a brief file with an existing id stops the command before anything is written.
  - `--project ID` with no such directory and a brief: an unknown id with a brief allocates exactly that id (the script is called with `--exact`).
  - `--project ID` with no such directory and no brief: an unknown id without a brief is refused and allocates nothing.
  - `--project ID` with no such directory, where another project holds the same `<PREFIX>-<NNN>` with another slug: the command refuses and names that project, and allocates nothing.
  - A `--project` value that is not `<PREFIX>-<NNN>-<slug>`, a `--lane-prefix` outside `^[A-Za-z0-9][A-Za-z0-9._-]*$`, a `--max-cards` that is not a positive integer, or a brief file together with brief text stops the command before anything is written. A missing, empty, whitespace-only, unreadable or secret-path brief file is refused by the script (exit 3 or 4) and nothing is allocated.

## Stage 2: Scope and research

- Command: `harness:fl-scoper` as the last step of `prepare`, then the research topics (`harness:fl-topic`, in parallel up to `max_parallel`) and the research critic gate.
- Writes: `research/00-scope.md`, the topic files, `research/answers.md` after the question protocol, `research/needs-delta.md` for a blocked host, then the spec stage writes `specs/`, `research/spec.md` (ten sections) and `features.json`.
- Ledger steps: `init.scope`, the `research.topic.*` steps, `research.qa`, `research.critic`, `research.direction`, `research.direction.critic`, then `spec.requirements`, `spec.testing`, `spec.architecture`, `spec.lint-rules` and `spec.critic` (never skipped: requirements, testing and architecture).
- Owner actions: answer the batched questions (at most 4 per call, neutral options with `label`, `pros`, `cons` and `facts`, no preferred option). The profile has no `spec.agile`, no `plan.*` step and no `research.researcher` step; cross-cutting decisions are settled in `research/spec.md`, never inside a card. Before the research critic gate `harness-verify research-lint "$TASK_DIR/research"` runs with each web log as an explicit `--web-log` file (unattended the launch files of stage `task` named by `ls -1` of `execution/unattended/`, attended the session transcript and the `subagents` files); a fact whose lookup failed (`RSL-FETCHFAIL`) stays `unverified`, and its question is parked in `execution/unattended/PARKED.md` unattended or carried as parked with the host named attended. A `DEFERRED (owner-consent)` line is run where the files exist and never passes the stage.

## Stage 3: Decompose

- Command: `harness:fl-decomposer` writes the card graph. No other agent type takes over and the command never writes the decomposition itself; an unregistered agent stops the stage with `FAIL - blocked-agent-not-registered`.
- Writes: `plan/decomposition.json` (schema 1: modules, decisions, cards) and `plan/decomposition.md`.
- Ledger step: `decompose.decomposer`.
- Owner actions: none, except that a question the decomposer returns joins the sweep. `--max-cards` limits the graph (default 60, or `HARNESS_PROJECT_MAX_CARDS`).

## Stage 4: Lint and critique

- Commands: `harness-project lint --project-dir .tasks/ABC-001-shop --max-cards N` and `harness-project coverage --project-dir .tasks/ABC-001-shop`, then the critic gate with `STAGE=decompose` and the rubric `docs/rubrics/decompose.md`.
- Output lines are data for the decomposer: `LINT <rule> <subject> <message>` ending in `lint: <n> finding(s)`; `COVER <req> <cards>`, `GAP <req>`, `BADREF <card> <ref>`, `GAP-SOURCE <req>` ending in `coverage: <covered>/<total> (<percent>%)`. Any finding goes back to the decomposer unchanged and lint and coverage run again before the next critic round. A card of size XL is a lint finding: split it.
- Ledger steps: `decompose.lint` and `decompose.coverage` (recorded only after exit 0) and `decompose.critic`.
- Owner actions: none. At the critic cap with FAIL, or when two rounds list identical revisions, the stage stops, the open findings go to `handoff/decompose.md`, the phase stays `in_progress` and the next command is `/harness:project --project ABC-001-shop`.

## Stage 5: Question sweep

- Command: the command merges the questions of the scoping, the research topics and the decomposer with a pre-mortem per card ("what would make this card park when no one is watching?"), orders them by the number of cards each blocks, and asks with `AskUserQuestion` in batches of 4.
- Writes: `research/answers.md` and the section "Owner answers" of `research/spec.md`. A question the owner defers becomes a decision card: `harness-inbox ask` creates the inbox question, then `harness-project decide add --id d1 --title "Pick the theme" --blocks ui-theme --inbox-id ABC-001-shop-d1-Q1` adds the decision and the dependency, and refuses with lint findings on bad input. After the owner answers, `harness-inbox apply` closes the card and `harness-project decide answer --id d1` marks it answered.
- Ledger step: `sweep.questions`.
- Owner actions: answer or defer each question. An answer that changes a card uses the card repair pass of stage 7; the stage `decompose` is not entered.

## Stage 6: Access and environment sweep

- Commands: `harness-project access collect` writes `plan/access.md` with one row per need of the cards (a row that no card uses stays, with `-` in the cards column); `harness-doctor --json --require` and `harness-setup check` measure the host; `harness-project access check` sets the status of each row; `access set <need> OK|MISSING|DEFERRED [--owner-command "<command>"]` records owner facts; `access allow-rules --out FILE` writes one allow rule per tool need.
- Rows have the status `OK`, `MISSING` or `DEFERRED`. Needs of kind `cli`, `device`, `cap` and `env` are checked against the capability file and the environment; kinds `host`, `pkg`, `git`, `ci` and `cloud` stay `MISSING` until the owner confirms them.
- Ledger step: `sweep.access`.
- Owner actions: run the exact owner command printed for every row that is not `OK` (the command never installs anything non-safe and never elevates privileges), then `access check` runs again until every need is `OK` or `DEFERRED`; a need becomes `DEFERRED` only with the explicit agreement of the owner. For each allow rule the owner wants, the command shows `harness-setup settings-diff --target project --allow-file F` and, after agreement to that item, runs exactly one `harness-setup settings-apply --target project --allow-file F` call for it.

## Stage 7: Readiness gate

- Command: `harness-project readiness --project-dir .tasks/ABC-001-shop` (read-only), with `HARNESS_PROJECT_MAX_CARDS` set from `project.max_cards`. A `LINT`, `GAP`, `BADREF` or `GAP-SOURCE` line means exit 1 and a repair inside this stage; exit 2 or a line that starts with `DEFERRED (` stops the step and is not a card finding. `--require-ready` makes exit 3 for cards that are not `READY`; `--capabilities FILE` and `--lanes-cap N` are optional.
- A `LINT draft-page` line returns to `sweep.questions`: the direction pages are asked again, then readiness runs again.
- Any other finding starts the card repair pass: `phases.flow_decompose.status` stays `done` and no transition is added. In order: the sweep files each `LINT open-point` that has no decision and no archived question, as it files a deferred point; `harness:fl-decomposer` runs with the findings; `harness-project lint` and `coverage`; the decompose critic gate; `harness-project access collect` and `access check`; then readiness again.
- The passes stop at `critic_cap` or when two passes give identical findings. `phases.flow_sweep` stays `in_progress`, the open findings go to `handoff/sweep.md`, an unattended run also writes `execution/unattended/PARKED.md`, and the next command is `/harness:project --project ABC-001-shop`.
- Ledger step: `sweep.readiness`, recomputed at every stage entry (it is cheap) and recorded only after exit 0 with no `Verdict: FAIL` in `critique/decompose.md`. The phase `flow_sweep` is closed after it. The card repair pass records no step.
- Output of the fixture run (fixed clock `HARNESS_FAKE_NOW=1796119200` with `TZ=UTC`, so the window is reproducible):

```text
READINESS project=ABC-001-shop cards=15 decisions=0
CARD scaffold READY
CARD ci READY
...
CRITICAL-PATH 8 scaffold -> config -> data-model -> api-router -> api-users -> api-auth -> ui-login -> docs
LANES useful=4 recommended=4 method=asap-unit-duration
ESTIMATE S=6 M=7 L=2 usd=43.00 minutes=420 critical-minutes=270
FORMULA max-usd=ceil(sum(usd[size])*(100+margin)/100) wall=max(critical-minutes, minutes/lanes) until=now+wall*(100+margin)/100
CONSTANTS usd S=1.00 M=3.00 L=8.00 minutes S=10 M=30 L=75 margin=25
RECOMMEND max-usd=54 until=15:38 lanes=4
SUMMARY ready=15 needs-answer=0 needs-access=0
```

- A card is `READY`, `NEEDS-ANSWER` (it depends on an open decision, directly or through a dependency) or `NEEDS-ACCESS` (a need that is not `OK`, directly or through a dependency); the reason follows the status on the `CARD` line. Every open item is also an `OWNER-ACTION <n>: <text>` line, for example `OWNER-ACTION 1: answer decision d1 "Pick the theme" (inbox ABC-001-shop-d1-Q1)` or `access <need> is <STATUS>: <owner command or no owner command recorded>`. With the decision open the summary reads `SUMMARY ready=14 needs-answer=1 needs-access=0`.
- Owner actions: read the block and fix or accept what it lists. Cards that stay `NEEDS-ANSWER` or `NEEDS-ACCESS` are allowed only when the owner accepts them in the next stage.

## Stage 8: Owner approval and building the board

- Command: `harness-project materialize --preview` (with `--project-dir .tasks/ABC-001-shop`) prints the board and writes nothing (`--preview` cannot be combined with `--prune-orphans`). The command then asks for explicit approval with `AskUserQuestion`; only a yes counts.
- BOARD preview of the fixture run (card ids carry the placeholder `ABC-NNN` until the board allocates them):

```text
PREVIEW project=ABC-001-shop lane-prefix=-
LANE api cards=4
LANE core cards=7
LANE ui cards=4
MODULE core deps=- Core
MODULE api deps=core API
MODULE ui deps=core,api UI
CARD ABC-NNN-scaffold lane=core module=core type=task deps=- Scaffold the repository
CARD ABC-NNN-ci lane=core module=core type=task deps=ABC-NNN-scaffold Add the CI workflow
...
```

- Ledger steps: `launch.approve` is recorded only after the yes and before `launch.materialize`; `materialize` refuses to write without it. Then `harness-project materialize --project-dir .tasks/ABC-001-shop` creates the board, modules, decision cards and cards, writes the id map `plan/materialized.json`, and is idempotent. `--prune-orphans` (only when the owner asks) removes only empty orphan placeholder directories.
- Exit codes of `materialize`: 3 means `REMOVED` or `DRIFT` lines (show them and stop), 4 means a board or allocation call failed and the command is safe to re-run.
- Owner actions: approve or decline the preview. Nothing is committed or pushed.

## Stage 9: Launch line

- Step: `launch.line`. The command takes `max-usd`, `until` and `lanes` from the `RECOMMEND` line of stage 7 and prints, with the absolute board path:

```text
harness-run --cards --board-dir <absolute path of .tasks/ABC-001-shop/board> --lanes 4 --max-usd 54 --until 15:38
```

- With `until=none` the line carries no `--until` and the `OWNER-ACTION` text about the window is printed beside it. The line carries no `--max-cards`. Merged work is pushed only when the owner starts the run with `HARNESS_PUSH=1`.
- Owner actions: start the run by hand, in a separate session. The command says plainly that the run is not started. It never sets the top-level `status` of the project to done: only `/harness:release` finishes a task.
- Each card gets its `task.md` when the card loop runs it (`/harness:run-card`): `harness-project card-context <ID> --root "$HARNESS_ROOT" --out "$TASK_DIR/task.md"` writes the card title, Goal and Acceptance, the spec blocks named by its `spec_refs` and the project answers. A missing `research/answers.md` counts as empty; a card without Goal and Acceptance sections, a spec ref that resolves to no block or a text over `HARNESS_PROJECT_CONTEXT_MAX_BYTES` (default 200000) fails closed and the card is moved to `blocked`.

## Resume

Re-run `/harness:project --project ABC-001-shop`; no brief is needed because it is in `project.md`.

- The id must match `<PREFIX>-<NNN>-<slug>` and `state.json` plus `flow-config.json` (profile `project`) must exist, else the command stops.
- A `--brief-file` passed with an existing id stops the command: the brief is already in `project.md`.
- A stage is skipped when its phase is done: `prepare` when `prepare.isolation` is recorded, the others when `phases.flow_<stage>.status` is `done`. The run resumes at the first stage that is not done.
- Inside a stage a step with a `steps.<id>` entry is not repeated, except the gates `decompose.lint`, `decompose.coverage`, `sweep.readiness` and the access check, which are recomputed at every stage entry.
- When `launch` is already done, a re-run only reprints the readiness summary and the launch line; `materialize` stays idempotent.

## Estimate formula and overrides

The readiness block prints the formula and the constants it used. Per card size S, M and L (XL is a lint finding):

- `max-usd` is `ceil(sum(usd[size]) * (100 + margin) / 100)`.
- `wall` is `max(critical-minutes, minutes / lanes)`, where `critical-minutes` is the size-weighted longest dependency chain and `minutes` is the sum over all cards.
- `until` is the local `HH:MM` of now plus `wall * (100 + margin) / 100`, rounded up to whole minutes. With `wall` of one day or more (1440 minutes) it is `none` and an `OWNER-ACTION` line asks the owner to choose the window.
- `lanes` is `max(1, min(useful, lanes-cap, 8))`, where `useful` is the peak width of the earliest-start levels.

Defaults and the seven overrides (each a plain decimal number `^[0-9]+(\.[0-9]+)?$`, anything else exits 2):

- `HARNESS_PROJECT_USD_S`, `HARNESS_PROJECT_USD_M`, `HARNESS_PROJECT_USD_L`: 1.00, 3.00, 8.00.
- `HARNESS_PROJECT_MIN_S`, `HARNESS_PROJECT_MIN_M`, `HARNESS_PROJECT_MIN_L`: 10, 30, 75 minutes.
- `HARNESS_PROJECT_MARGIN`: 25 (percent).

Two more variables: `HARNESS_PROJECT_MAX_CARDS` (card limit when `--max-cards` is absent, default 60) and `HARNESS_PROJECT_CONTEXT_MAX_BYTES` (size cap of one card context, default 200000). `HARNESS_FAKE_NOW` fixes the clock for tests and examples.

Wrap-around note: when the margined window exceeds 24 hours while the wall estimate is below 1440 minutes, the `HH:MM` value wraps to an earlier clock time, which stops the run early and therefore fails safe. The estimate is a recommendation from constants, never calibrated from past runs.

## Board reach (`HARNESS_BOARD_DIR`)

`harness-board` takes its root from `--board-dir`, else `HARNESS_BOARD_DIR`, else its default. The card loop `harness-run --cards --board-dir DIR` exports `HARNESS_BOARD_DIR` with the absolute path for every card process, so the board calls written in `commands/run-card.md` stay as written and reach the project board. `harness-project card-context` reads the same variable when `--board-dir` is not given.

## Out of scope

- `/harness:run <PROJECT_ID>` is not added: the launch line starts the card loop, and only the owner starts it.
- The run is never started by `/harness:project`; no commit, push, tag or merge is made, and the only outward step is the board that `materialize` creates after explicit approval.
- No estimate calibration: the constants are the defaults above or the overrides.
- No worktree for the project directory: a project runs in place.
