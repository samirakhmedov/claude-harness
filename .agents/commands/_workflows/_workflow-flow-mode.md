# _workflow-flow-mode

Workflow fragment included in Step 0 of `flow-init`, `flow-research`, `flow-spec`, `flow-build` and `flow-release`. It resolves the run mode, the skip set, the unattended flag and the critic cap before any other step runs. Not a standalone slash command.

Shared contracts are defined in `$PROJECT_ROOT/.agents/docs/workflow-conventions.md`, section 17 (flags, precedence, defaults, step ids, park rules, unattended files) and section 14 (flow stages). The template of the owner-editable config is `$PROJECT_ROOT/.agents/docs/flow/templates/flow-config.json`. This fragment only implements them; section 17 wins on any disagreement.

## Inputs

- `$ARGUMENTS` - the stage command arguments. Flags recognised here: `--mode full|lean`, `--skip <id,id>`, `--unattended`, `--critic-cap N` (section 17). Other tokens belong to the stage.
- `$TASK_DIR/flow-config.json` - optional owner config (task root). Keys: `mode`, `skip`, `unattended`, `critic_cap`, `max_parallel`, `allow_high_risk`, `uat`, `usage_limit_max_wait_hours`. A missing file is not an error: every key then falls back to its default.
- Environment `IS_SANDBOX` - the sbx marker; `1` inside the VM.
- Environment `SANDBOX_NAME` - the sandbox name; non-empty inside the VM.

## Outputs

- `MODE` - `full` or `lean`.
- `SKIP` - the set of accepted step ids (after the lean expansion and the refusal rule).
- `UNATTENDED` - `true` or `false`.
- `CRITIC_CAP` - integer, the iteration cap of the critic gate.
- `MAX_PARALLEL` - integer, the most executors `execute-task` runs at once.
- `ALLOW_HIGH_RISK` - `true` or `false`.

## Procedure

1. Validate `TASK_ID` against `^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$` (conventions section 3) before any path is built from it.
2. Read the config. If `$TASK_DIR/flow-config.json` exists, load it with `jq` and read each key; if it is missing, use the defaults. A file that exists but does not parse is an error: stop and report it.
3. Resolve each value with the precedence flag > `flow-config.json` > default.
   - `mode` default: `lean` when `IS_SANDBOX` is `1` and `SANDBOX_NAME` is non-empty; otherwise `full`.
   - `unattended` default: `false`. Set `UNATTENDED=true` only when `--unattended` is passed or the config has `unattended: true`. An interactive run never becomes unattended by default.
   - `critic_cap` default: `2`. `max_parallel` default: `2`. `allow_high_risk` default: `false`. `uat` default: `defer` when unattended, otherwise the existing question path. `usage_limit_max_wait_hours` default: unset, which means wait until the `STOP` file exists.
4. Build `SKIP`.
   - Start from the `skip` list (config) plus the `--skip` list (flag). Flag values are merged with config values; both are sets of step ids.
   - When `MODE` is `lean`, add every id from the lean expansion below. When `MODE` is `full`, add nothing.
   - Lean expansion (implicit skips): `init.harness`, `init.needs`, `init.bundle`, `init.critic`, `research.critic`, `spec.code-style`, `spec.maintenance`, `spec.design`, `spec.lint-rules`, `spec.agile`, `spec.critic`, `build.verify-each-wave`, `build.critic`, `release.retro`, `release.critic`.
   - `init.scope`, `research.qa` and the conditional rows are not in the lean list: `init.scope` is replaced by the default tier `light` plus a one-line scope when skipped; `research.qa` turns its questions into assumptions in unattended runs; `research.topic.*` rows other than `stack` and `testing` are skipped in lean only when the stage's `fl-scoper` decision marks them not needed.
5. Refuse never-skip ids. The never-skip list is: `plan.planner`, `plan.critique`, `build.final-verifier`, `build.snapshots`, `spec.requirements`, `spec.testing`, `spec.architecture`, `research.topic.stack`, `research.topic.testing`. Also refused are the "no" rows of the step table (conventions section 17). If any id of `--skip` or `skip` is in that set, stop with an error that names the id, and the stage does not start.
6. Unattended contract (`UNATTENDED=true`): park instead of ask.
   - A blocking question is appended to `$TASK_DIR/execution/unattended/PARKED.md` (append-only). The stage continues with independent work inside the same wave, or with other research and spec work. If nothing independent remains, the stage ends with its phase still `in_progress` in `state.json`. The driver then classifies the stage as parked when the phase is not `done` and `PARKED.md` has grown since launch. Do not write any other `state.json` value for this case.
   - A stage that finishes sets its `flow_*` phase to `done`.
   - A non-blocking question becomes an assumption, recorded in `$TASK_DIR/research/answers.md` and in the handoff.
   - Every accepted skip writes one line to `$TASK_DIR/handoff/<stage>.md` in the form `Skipped: <id> (<reason>)`, so the next stage and the critic see it.
   - A critic cap reached, a re-plan threshold, repeated identical required revisions or a live-budget overrun also parks the stage.
7. Interactive runs (`UNATTENDED=false`) keep the question path: questions go to the user through `AskUserQuestion`, at most 4 per call, with neutral options only.
8. Print the resolved values as one line each (`MODE`, `SKIP`, `UNATTENDED`, `CRITIC_CAP`, `MAX_PARALLEL`, `ALLOW_HIGH_RISK`) so the stage handoff records them. Use no value that was not resolved here.

## Step ids

Skippable values: `yes` may be skipped; `no` is refused; `conditional` is skipped only when its stated condition holds; `defer` is recorded as deferred, not skipped. Copied from conventions section 17.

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

Always-on, never skipped: the TASK_ID regex check, the session check (conventions section 14, item 5), `state.json` writes (section 5), handoffs, the safety rules, the live-call budget (section 15), the plan-defect rules (section 16) and the fail-closed gates (section 7, rule 6).

## Critic cap

`CRITIC_CAP` bounds the loop of `_workflow-critic-gate` (conventions section 10). At the cap an interactive run asks the user how to proceed; an unattended run writes the stage to `PARKED.md` and returns `VERDICT=FAIL`. A failed stage is never passed silently.

## Notes for the stage command

- This fragment runs before the stage's own entry checks. It reads no artefact other than the config.
- It writes no `state.json` value. The orchestrator owns `state.json` writes (conventions section 5).
- It never installs anything and never runs `sudo`.
