# Rubric - release stage

Applies to `release/e2e.md`, `release/uat.md`, `release/feedback.md`, `release/fixes.md`, `release/retro.md`.

## Checks

1. Requirement coverage: every requirement id in `specs/requirements.md` is covered by at least one end-to-end check or UAT item.
2. Flaky or false-pass tests: each e2e check is run at least twice or shown deterministic; a check that passes without exercising the behaviour is rejected.
3. UAT items are each tied to a requirement id; an item with no id is rejected.
4. Feedback is turned into planned fixes: every feedback entry maps to an entry in `fixes.md` or a recorded reason for declining.
5. `release/retro.md` exists and is non-empty, unless `handoff/release.md` carries `Skipped: release.retro (lean)`; a lean skip without that line is rejected.
6. Unverifiable checks (no tool, no network) are reported as DEFERRED with the exact command, never marked passed.
7. English only; no secrets.
8. Deferred UAT: when the run is unattended with `uat` = `defer`, every row of `release/uat.md` has the result `not tested` (never `pass`), and the UAT step is reported as DEFERRED with the checklist from `templates/uat-checklist.md`. A row marked `pass` in a deferred run is rejected.
9. Skipped-step lines: every step skipped in the release stage (`release.retro`, `release.critic`) has its `Skipped: <id> (<reason>)` line in `handoff/release.md`, and no artefact of a skipped step is claimed as produced. A skipped step without its line is rejected.

## Falsification commands

```bash
grep -cE '(N?FR)-[0-9]+' "$TASK_DIR/release/uat.md"
grep -n 'DEFERRED' "$TASK_DIR"/release/*.md
grep -n 'Skipped: release\.' "$TASK_DIR/handoff/release.md"
test -s "$TASK_DIR/release/retro.md" || grep -q 'Skipped: release.retro' "$TASK_DIR/handoff/release.md"
```

Re-run two e2e checks and quote the output; compare the requirement ids in `specs/requirements.md` against those cited in `uat.md` and `e2e.md`.

## What a first pass would miss

- A requirement id present in the spec and absent from every check.
- A UAT item citing a requirement id that does not exist.
- A feedback entry acknowledged but never planned.
- An e2e check that only inspects a log line and not the behaviour.
- A retro file that exists but is empty.
