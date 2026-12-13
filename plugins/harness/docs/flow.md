# Flow guide

Pointer document. The step order, skippability, lean defaults and model tiers are data in `${CLAUDE_PLUGIN_ROOT}/ladder/ladder.json` (readable summary: `ladder/README.md`, `harness-ladder steps`). Shared contracts are in `${CLAUDE_PLUGIN_ROOT}/docs/conventions.md` (section 14 files and agents, section 17 flags and unattended runs); that document wins on any disagreement. Everything is in English.

## The ladder

Stages in order: `prepare`, `research`, `spec`, `plan`, `build`, `release`. The `light` profile omits `spec`. Every stage starts from the previous handoff in `$TASK_DIR/handoff/` plus the artefacts it names, never from chat history, and ends with the critic gate and a handoff. A skipped step of any earlier stage is caught by `harness-ladder audit`, so a stage refuses to start on an incomplete ledger.

## Where each command lives

| Stage(s) | Command | Notes |
|---|---|---|
| prepare, research, spec, plan | `/harness:task` | creates the task directory, state and isolation first |
| build | `/harness:build` | waves of executors, per-wave verification |
| release | `/harness:release` | end-to-end and acceptance checks; `release.close` is the only writer of `done` |
| all stages unattended | `harness-run --task <TASK_ID>` | one fresh `claude -p` process per stage |
| capabilities | `/harness:setup`, `/harness:doctor` | measure the host once; every stage refuses without a valid file |

## Resuming

Re-run the same stage command with the TASK_ID; it resumes from the state in `state.json` and the ledger `steps.<id>`. Watch an unattended run in `.tasks/<TASK_ID>/execution/unattended/STATUS.md`; its first line is the state. Create `execution/unattended/STOP` to stop it.

## Questions

Questions put to the owner are neutral: every option carries `label`, `links`, `pros`, `cons` and `facts`, at most 4 questions per call, no preferred option and no advice wording. In unattended runs a blocking question is parked in `PARKED.md` and a non-blocking one becomes a recorded assumption.

## Troubleshooting

| Situation | Action |
|---|---|
| A stage failed its critic gate | Re-run the same stage command with the TASK_ID; it resumes from the last iteration. |
| A stage refuses to start (exit 10) | The capability file is absent, stale or from another host: run `/harness:setup`, then `harness-doctor check`. |
| A stage refuses to start (exit 12) | The ledger of an earlier stage is incomplete: `harness-ladder audit --task-dir <dir> --through <stage>` names the missing step. |
| A host is blocked or a fetch fails | Read `research/needs-delta.md`; the row names the owner action for the active profile. Nothing is retried through another host, proxy or mirror. |
| Run parked (`STATE: PARKED`, exit 20) | Read `execution/unattended/PARKED.md`, record the answer in `research/answers.md`, remove `NEEDS-OWNER`, then re-run `harness-run --task <TASK_ID>`. |
| Login expired (`STATE: AUTH-EXPIRED`, exit 21) | Log in to Claude again in the same environment, remove `NEEDS-OWNER`, then re-run `harness-run --task <TASK_ID>`. |
| Usage limit (`STATE: WAITING-USAGE-LIMIT`) | Nothing to do: the driver resumes at `resume_after` shown in `STATUS.md`. |
| Verification fails during build | The fix loop re-enters `/harness:build` for the failing wave. |
| A spec gap is found in build or release | Re-enter the spec stage through `/harness:task`, then build again. |
| Release finds defects | Fixes go to `release/fixes.md`, then re-run `/harness:build`, then `/harness:release`. |
| A gate printed DEFERRED | The line has the form `DEFERRED (<class>[:<tool>]): <exact command>`; run the command where the tool exists (conventions section 7, rule 6). |
| Research web lint before the research critic gate | The stage runs `harness-verify research-lint "$TASK_DIR/research"` with each web log as an explicit `--web-log` file: unattended the launch files of stage `task` named by `ls -1` of `execution/unattended/`, attended the session transcript and the `subagents` files of the session. A web log that is missing or unreadable prints a `DEFERRED (owner-consent)` line: run that command where the file exists; it never passes the stage. |
| A web lookup failed (`RSL-FETCHFAIL`) | The fact stays `unverified` and its dependent question is never asked as answerable. Unattended it is parked in `execution/unattended/PARKED.md`; attended it is carried as parked in `research/answers.md` with the unreachable host named, and the host is also written to `research/needs-delta.md`. |
