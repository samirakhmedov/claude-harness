# Rubric - init stage

The init stage is legacy: its checks apply only with `--legacy-macos` (the owner-side macOS path). On sbx `flow-research` starts the flow and this rubric is not run.

Applies to `research/00-scope.md`, `research/answers.md`, the harness topic output (`research/04-harness.md`), `research/needs.md` and `handoff/init.md`. The init stage decides scope and the list of needs, nothing else.

## Checks

1. Scope: `00-scope.md` holds the depth tier, the reasoning level and the topic list (needed or skipped, each with a reason). Topics other than harness are marked as deferred to the sandbox.
2. Owner-side hygiene: no research topic other than harness ran; nothing was downloaded or extracted (`research/raw/` absent, no scratch directory named in any artefact); web use was limited to documentation pages and each page is cited with a retrieval date.
3. Source quality and dates: every external claim cites a source with a retrieval date; sources are primary or well-established.
4. Needs-list mapping: every item in `needs.md` maps to its `sbx command` line (a `sbx policy allow network <host>` line or a manifest entry). Hosts that could not be verified owner-side are marked provisional.
5. No unrequested widening: each host, port or permission in `needs.md` is justified by the brief or by a recorded answer.
6. Neutral questions: no user-facing question contains an agent recommendation, ranking, pre-selection or preferred ordering of options.
7. Handoff: `handoff/init.md` restates decisions, lists the remaining research topics and the next stage `flow-research`. It does not refer back to the conversation.
8. English only; no secrets or tokens in any artefact.

## Falsification commands

```bash
ls "$TASK_DIR"/research/ "$TASK_DIR"/research/raw 2>&1
grep -nE 'recommend|prefer|best option|suggested' "$TASK_DIR"/research/*.md
grep -nP '[^\x00-\x7F]' "$TASK_DIR"/research/*.md
grep -nE 'sbx policy allow network' "$TASK_DIR"/research/needs.md
```

Also re-open at least two cited documentation pages or files and confirm the claim they are cited for.

## What a first pass would miss

- A research topic (sources, stack, resources...) that quietly ran owner-side because the harness topic needed its facts.
- A host in `needs.md` that no need justifies.
- A recommendation hidden in an option's pros and cons wording.
- A handoff that points back to the conversation instead of restating a decision.
