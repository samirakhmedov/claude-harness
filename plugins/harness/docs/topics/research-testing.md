# Topic: testing

## Purpose

Define the testing and verification approach: which levels of testing exist, which commands run them, and what proves the work done.

## Required questions

- Which test levels apply (unit, integration, end to end, UAT) and what does each cover?
- Which exact commands run each level, and where were they found (file and line)?
- Which checks cannot run on this host and must be marked deferred with their exact command?
- What are the acceptance criteria that decide a release?

## Output template

Write `research/NN-testing.md` with: levels table (level, scope, command, source, available); deferred checks with commands; acceptance criteria; the question JSON array.

Write every external claim in the claim form: a facts table with exactly these four columns (state the claim in the sentence that cites the row), or numbered `F-<n>` lines carrying the same four fields. Every `facts` entry of a question option uses the same form; a repository fact keeps the `<file>:<line>` form and needs no URL. Write `n/a` in `version` and `release date` for a fact that is not about software. Example (placeholder values, not facts):

| URL | retrieved | version | release date |
|---|---|---|---|
| https://example.org/testing-tool/docs | 2026-01-15 | 2.3.0 | 2025-11-02 |

`F-1 <claim>. URL <url>; retrieved <YYYY-MM-DD>; version <x>; release date <YYYY-MM-DD>.`

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | Existing test command and one acceptance criterion per story. |
| standard | All applicable levels, commands with sources, deferred checks and acceptance criteria. |
| deep | Standard plus coverage targets, flaky test handling and a regression suite definition. |

## Sources to cite

Project test configs and CI definitions (cite path), official testing tool documentation.
