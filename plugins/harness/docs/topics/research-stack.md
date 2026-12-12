# Topic: stack

## Purpose

Establish the technology, security posture, candidate approaches and tools for the task. CLI tools come first: prefer a documented command line way to do each job so that an agent can run it headless.

## Required questions

- Which languages, frameworks and runtimes does the project use or need (discover before asking)?
- Which CLI tools cover build, test, lint, format and run, and how are they installed (list only; nothing is installed)?
- What are the security considerations (secrets handling, network exposure, dependency trust)?
- Which approaches exist for the core problem, with neutral pros, cons and facts for each?

## Output template

Write `research/NN-stack.md` with: discovered stack (paths); CLI tools table (tool, purpose, install source, link); security notes; approaches table (approach, pros, cons, facts, links); the question JSON array.

Write every external claim in the claim form: a facts table with exactly these four columns (state the claim in the sentence that cites the row), or numbered `F-<n>` lines carrying the same four fields. Every `facts` entry of a question option uses the same form; a repository fact keeps the `<file>:<line>` form and needs no URL. Write `n/a` in `version` and `release date` for a fact that is not about software. Example (placeholder values, not facts):

| URL | retrieved | version | release date |
|---|---|---|---|
| https://example.org/tool/releases | 2026-01-15 | 2.3.0 | 2025-11-02 |

`F-1 <claim>. URL <url>; retrieved <YYYY-MM-DD>; version <x>; release date <YYYY-MM-DD>.`

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | Discovered stack and the CLI tools already in use. |
| standard | Standard scope: CLI tools, security notes and two or more approaches per open decision. |
| deep | Standard plus dependency audit notes, supply chain considerations and a comparison matrix of approaches. |

## Sources to cite

Project manifests and configs (cite path), official tool documentation, security advisories of the chosen components.
