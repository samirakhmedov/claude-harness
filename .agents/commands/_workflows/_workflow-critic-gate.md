# _workflow-critic-gate

Workflow fragment included by `flow-init`, `flow-research`, `flow-spec`, `flow-build` and `flow-release`. Runs the stage critic `fl-critic` in a loop until the stage artefacts pass or the iteration cap is reached. Not a standalone slash command.

Shared contracts (fragment I/O, agent input contracts, models) are defined in `$PROJECT_ROOT/.agents/docs/workflow-conventions.md`, sections 10, 13 and 14. This fragment only implements them.

## Inputs

- `STAGE` - one of `init | research | spec | build | release`.
- `ARTEFACT_PATHS` - absolute paths of the artefacts the critic reviews.
- `PRODUCER` - how to re-run the stage producer (the agent or step that wrote the artefacts). It must accept `critique_path` and `iteration`.
- `RUBRIC_PATH` - absolute path of `.agents/docs/flow/rubrics/<STAGE>.md`.
- `UNATTENDED` and `CRITIC_CAP` - optional, from the stage's mode fragment.

## Outputs

- `VERDICT` - `PASS` or `FAIL`.
- `ITER` - number of critic rounds that ran.

## Loop

The loop has a cap of `CRITIC_CAP` iterations (an optional input passed by the caller; default 5 when the caller passes none). When `UNATTENDED` is true the gate never asks the user.

1. Set `ITER=1`. The critique file is `$TASK_DIR/critique/<stage>.md` (overwritten each round).
2. Spawn `fl-critic` with `task_dir`, `stage=STAGE`, `rubric_path=RUBRIC_PATH`, `artefact_paths=ARTEFACT_PATHS`, `iteration=ITER`. If the agent type is unavailable, fall back to a `general-purpose` agent with the full `fl-critic` body inlined.
3. Read the verdict from the line `Verdict: PASS` or `Verdict: FAIL` in `critique/<stage>.md`:

   ```bash
   VERDICT=$(grep -m1 -oE '^Verdict: (PASS|FAIL)' "$TASK_DIR/critique/$STAGE.md" | cut -d' ' -f2)
   ```

   A missing or malformed verdict counts as `FAIL`.
4. On `PASS`: stop and return `VERDICT=PASS`, `ITER`.
5. On `FAIL` with `ITER` below `CRITIC_CAP`: re-run `PRODUCER` with `critique_path=$TASK_DIR/critique/<stage>.md` and `iteration=ITER+1`, increment `ITER`, go to step 2.
6. On `FAIL` at the cap (`ITER` equals `CRITIC_CAP`): stop and return `VERDICT=FAIL` with `ITER`. If `UNATTENDED`, append the stage, the cap and the open revisions to `$TASK_DIR/execution/unattended/PARKED.md` instead of asking; the calling stage then ends with its phase `in_progress`. Otherwise ask the user how to proceed. Never pass a failed stage silently.

If two consecutive rounds list identical required revisions, report the stage as stuck instead of looping again: if `UNATTENDED`, write it to `PARKED.md` and return `VERDICT=FAIL`; otherwise tell the user.

The orchestrator owns `state.json` writes (`phases.flow_<stage>.iter`); this fragment does not write it.
