# critic-gate

Fragment included by `/harness:task`, `/harness:build` and `/harness:release`. Runs the stage critic `harness:fl-critic` in a loop until the stage artefacts pass or the iteration cap is reached. Not a standalone slash command.

Shared contracts (fragment I/O, agent input contracts, models) are defined in `${CLAUDE_PLUGIN_ROOT}/docs/conventions.md`, sections 10, 13 and 14. This fragment only implements them.

## Inputs

- `STAGE` - one of `prepare | research | direction | spec | decompose | plan | build | release`.
- `ARTEFACT_PATHS` - absolute paths of the artefacts the critic reviews.
- `PRODUCER` - how to re-run the stage producer (the agent or step that wrote the artefacts). It must accept `critique_path` and `iteration`. For `STAGE=direction` the gate is the step `research.direction.critic`, `PRODUCER` is the step `research.direction` and the report is `critique/direction.md`.
- `RUBRIC_PATH` - absolute path of `${CLAUDE_PLUGIN_ROOT}/docs/rubrics/<STAGE>.md`.
- `UNATTENDED` - optional, from the run mode of the calling stage; when true the gate never asks the user.

## Outputs

- `VERDICT` - `PASS` or `FAIL`.
- `ITER` - number of critic rounds that ran.

## Cap

Read the cap once, before the loop, from the resolved settings of the task:

```bash
"${CLAUDE_PLUGIN_ROOT}/bin/harness-ladder" resolve --task-dir "$TASK_DIR"
```

The value of the key `critic_cap` is `CRITIC_CAP`. It comes from `ladder.json` and the task's flow configuration; this fragment holds no cap of its own. If the key is missing or the command fails, stop and report it instead of guessing a number.

## Loop

1. Set `ITER=1`. The critique file is `$TASK_DIR/critique/<stage>.md` (overwritten each round).
2. Spawn the agent `harness:fl-critic` with `task_dir`, `stage=STAGE`, `rubric_path=RUBRIC_PATH`, `artefact_paths=ARTEFACT_PATHS`, `iteration=ITER`.
3. Read the verdict from the line `Verdict: PASS` or `Verdict: FAIL` in `critique/<stage>.md`:

   ```bash
   VERDICT=$(grep -m1 -oE '^Verdict: (PASS|FAIL)' "$TASK_DIR/critique/$STAGE.md" | cut -d' ' -f2)
   ```

   A missing or malformed verdict counts as `FAIL`.
4. On `PASS`: stop and return `VERDICT=PASS`, `ITER`.
5. On `FAIL` with `ITER` below `CRITIC_CAP`: re-run `PRODUCER` with `critique_path=$TASK_DIR/critique/<stage>.md` and `iteration=ITER+1`, increment `ITER`, go to step 2.
6. On `FAIL` at the cap (`ITER` equals `CRITIC_CAP`): stop and return `VERDICT=FAIL` with `ITER`. If `UNATTENDED`, park: append the stage, the cap and the open revisions to `$TASK_DIR/execution/unattended/PARKED.md` instead of asking; the calling stage then ends with its stage still in progress. Otherwise ask the user how to proceed. Never pass a failed stage silently.

If two consecutive rounds list identical required revisions, report the stage as stuck instead of looping again: if `UNATTENDED`, write it to `PARKED.md` and return `VERDICT=FAIL`; otherwise tell the user.

The orchestrator owns every `state.json` write (through `harness-state`, including the iteration counter); this fragment does not write it.
