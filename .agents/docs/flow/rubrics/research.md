# Rubric - research stage

Applies to `research/*.md`, `research/answers.md`, `research/needs-delta.md` (when present), `handoff/init.md` (synthetic on sbx) and the research handoff. The stage runs inside the sbx VM as the first command of the flow. On a bootstrapped task, the init stage was synthesised by `flow-research` itself (rubric `init.md`); on a task bootstrapped earlier it was fixed by the init stage.

## Checks

1. Source quality and dates: every external claim cites a source with a retrieval date; sources are primary or well-established; no stale source presented as current.
2. Unresolved questions: every open question is recorded as blocking or as an assumption in `answers.md`; none is silently dropped. A blocking question that is still open appears in `execution/unattended/PARKED.md` and the phase is left `in_progress`; the stage then has no `done` state and no handoff that says "Research is done".
3. Claims without evidence: each factual claim has a source, a file reference or a command output.
4. Needs delta: every host, package or tool that the research found missing from the baselines (`resources/sbx/provision/apt-packages.txt`, and the hosts already listed) is listed in `needs-delta.md` with a reason and an action: an exact `sbx policy allow network <host>` line for a host, or the package name for the build stage. None was worked around, and no request was retried through another host, proxy or mirror.
5. Needs-delta format: every host line uses the exact `sbx policy allow network <host>` form, inside a table cell or backticks. No legacy elevation line or profile key appears in any research artefact.
6. Synthetic init handoff (bootstrapped tasks): `handoff/init.md` exists and its first line after the title is `Init skipped on sbx: init.scope merged into research.`; `state.json` has `phases.flow_init` equal to `{"status":"done","skipped":true}`; `research/00-scope.md` exists and was written by the single scoper run of the bootstrap.
7. Caller-owned TASK_ID: the task directory is the one named by the TASK_ID argument. No second task directory was created for the same brief, and the TASK_ID was not renumbered.
8. Park handling: in an unattended run every blocking question is in `PARKED.md` (append-only, with the question and the date), no question was asked of a user, and a parked stage keeps `phases.flow_research.status` at `in_progress`.
9. No unrequested widening: nothing in scope that the brief did not ask for.
10. Neutral questions: no user-facing question contains an agent recommendation, ranking, pre-selection or preferred ordering of options.
11. English only; no secrets or tokens in any artefact.

## Falsification commands

```bash
grep -nE 'recommend|prefer|best option|suggested' "$TASK_DIR"/research/*.md
grep -nP '[^\x00-\x7F]' "$TASK_DIR"/research/*.md
test -f "$TASK_DIR/research/needs-delta.md" && grep -c . "$TASK_DIR/research/needs-delta.md"
grep -nE 'sbx policy allow network' "$TASK_DIR/research/needs-delta.md"
head -n 3 "$TASK_DIR/handoff/init.md"
python3 -I -c 'import json,os,sys; s=json.load(open(os.path.join(os.environ["TASK_DIR"],"state.json"))); print(s["phases"].get("flow_init"), s["phases"].get("flow_research"))'
```

Also re-open at least two cited sources or files and confirm the claim they are cited for.

## What a first pass would miss

- A dated source that is out of date for the claim.
- A needs-delta host written without the exact `sbx policy allow network <host>` form, or a host hidden in prose.
- A recommendation hidden in an option's pros and cons wording.
- Scope that grew through a "while we are here" topic.
- A blocking question recorded as an assumption, or a parked stage marked `done`.
- A second task directory created for a brief whose TASK_ID the caller already owns.
