# Topic: sources

## Purpose

Establish which resources the task needs, how each is accessed, and where current official documentation lives. Account for network policy: a host that is not allowed cannot be fetched, and the need is listed in `needs-delta.md` rather than worked around.

## Required questions

- Which external resources (APIs, datasets, documents, services, repositories) does the brief depend on?
- How is each accessed (public, key, login, local file) and who holds the credentials? Never record secret values.
- Where is the current official documentation for each, and which version applies?
- Which hosts must be reachable, and are they covered by the baseline allow list in the needs template?

## Output template

Write `research/NN-sources.md` with: a table (resource, access method, credential holder, documentation URL, version, host); a list of hosts to request; unresolved points; the question JSON array.

Write every external claim in the claim form: a facts table with exactly these four columns (state the claim in the sentence that cites the row), or numbered `F-<n>` lines carrying the same four fields. Every `facts` entry of a question option uses the same form; a repository fact keeps the `<file>:<line>` form and needs no URL. Write `n/a` in `version` and `release date` for a fact that is not about software. Example (placeholder values, not facts):

| URL | retrieved | version | release date |
|---|---|---|---|
| https://example.org/docs/api | 2026-01-15 | 2.3.0 | 2025-11-02 |

`F-1 <claim>. URL <url>; retrieved <YYYY-MM-DD>; version <x>; release date <YYYY-MM-DD>.`

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | List resources and one documentation link each; no deep reading. |
| standard | Read the official documentation of each resource, pin versions, list hosts and access methods. |
| deep | Standard plus API limits, licences, deprecation status and fallback access paths. |

## Sources to cite

Official documentation pages, vendor status pages, release notes, the project files that mention each resource (cite path).
