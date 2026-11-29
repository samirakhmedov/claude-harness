# Topic: testing

## Purpose

Define the testing and verification approach: which levels of testing exist, which commands run them, and what proves the work done.

## Required questions

- Which test levels apply (unit, integration, end to end, UAT) and what does each cover?
- Which exact commands run each level, and where were they found (file and line)?
- Which checks cannot run in the sandbox and must be marked deferred with their exact command?
- What are the acceptance criteria that decide a release?

## Output template

Write `research/NN-testing.md` with: levels table (level, scope, command, source, available); deferred checks with commands; acceptance criteria; the question JSON array.

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | Existing test command and one acceptance criterion per story. |
| standard | All applicable levels, commands with sources, deferred checks and acceptance criteria. |
| deep | Standard plus coverage targets, flaky test handling and a regression suite definition. |

## Sources to cite

Project test configs and CI definitions (cite path), official testing tool documentation.
