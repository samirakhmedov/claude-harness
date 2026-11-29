# Topic: planning-approach

## Purpose

Choose the Agile shape of the work: decomposition into epics, stories and sprints, parallel waves, user acceptance testing, testing cadence and retrospective. The result maps onto the plan's waves.json so that sprints and waves line up.

## Required questions

- How should the work be decomposed into epics and stories, and what is the smallest independently shippable slice?
- How many sprints are needed and what does each deliver?
- Which stories can run in parallel waves, and which are sequential (shared files)? How does each wave map to an entry of waves.json?
- Where does user acceptance testing (UAT) happen, and who signs it off?
- Which testing runs after each wave, and when is the retrospective held?

## Output template

Write `research/NN-planning-approach.md` with: epics and stories table; sprint table; mapping table (sprint, wave id in waves.json, stories); UAT points; testing cadence; retrospective plan; the question JSON array.

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | One sprint, a flat story list, one UAT point. |
| standard | Epics, several sprints, wave mapping to waves.json, UAT and retrospective. |
| deep | Standard plus risk burn-down order, dependency graph between stories and per-sprint verification gates. |

## Sources to cite

Existing plan conventions in workflow-conventions.md, Agile references the owner names, the project's own planning files (cite path).
