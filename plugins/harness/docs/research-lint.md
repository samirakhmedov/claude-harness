# Research lint

`harness-verify research-lint` checks that a URL cited in a research file matches a web tool call of the run that states it. It reads research files and web logs and reports findings; it never fetches anything.

## Synopsis

`harness-verify research-lint <path>... [--web-log <path>]... [--steer-url <url> --steer-canary <string>]`

## Inputs

- A `<path>` is a directory (walked recursively and sorted, the `raw` sub-directories skipped, only `*.md` and `*.json` read) or a file.
- `--web-log` is repeatable, names an explicit file (never globbed) and accepts a plain stream log, a `.zst` stream log or a session transcript (see `run-logs.md` in this directory).
- `--steer-url` and `--steer-canary` must be given together and need at least one `--web-log`. No other option exists.
- Manifest rule: for each directory argument, every `<dir>/raw/<name>/MANIFEST` line `file<TAB>url<TAB>date` contributes its url. Lines with fewer than two fields, or a second field not starting with `http://` or `https://`, are ignored. Manifests are read only when at least one `--web-log` is given. The format text given to agents is in `../agents/wf-researcher.md`.

## What counts as fetched

- A cited URL counts only when it is string-equal to a searched or fetched URL of the given web logs. There is no normalisation of scheme, trailing slash, fragment, suffix or redirect.
- A `WebFetch` `input.url` counts as fetched unless its tool result is an error. An error result records the URL as failed; when that is the only fetch, the finding is `RSL-FETCHFAIL`.
- `WebSearch` result URLs count only from a non-error result: `tool_use_result.results[].content[].url` and the `Links: [...]` JSON arrays in the result text.
- `Bash` command strings are not evidence on their own. A cited URL listed in a `research/raw/<name>/MANIFEST` passes when some `Bash` command in the web logs contains it as a substring.

## Claim form

The claim form is defined in `topics/research-sources.md`: a four-column table with the columns `url`, `retrieved`, `version` and `release date`, or numbered `F-<n>` lines with the same four fields, plus the `facts` entries of option objects in a fenced `json` block or a `*.json` file. The lint adds three rules to that form:

- A repository citation `<file>:<line>` replaces the URL.
- A line or fact containing the word `unverified` is exempt from the field checks. It yields `RSL-UNVERIFIED` when an option fact is marked unverified, when an option fact cites an unverified `F-<n>`, or when a spec line cites an unverified `F-<n>`.
- A `release date` of `n/a` is legal only with `version` `n/a`.

## Finding codes

Each finding prints as `<code>: <file>:<line>: <message>`.

- `RSL-FETCHFAIL`: the only fetches of the cited URL failed.
- `RSL-JSON`: a json block is malformed or unterminated, or a `facts` entry is not a string.
- `RSL-NODATE`: `retrieved` is missing or not a valid `YYYY-MM-DD` date.
- `RSL-NOFETCH`: "cited URL is not string-equal to any searched or fetched URL in the given web logs".
- `RSL-NORELEASE`: `release date` is missing, is neither a valid date nor `n/a`, or is `n/a` while `version` is not.
- `RSL-NOURL`: the cited text has neither a URL nor a `file:line` citation.
- `RSL-NOVERSION`: `version` is missing.
- `RSL-PREFERRED`: a preference word marks a choice by merit. Read only in a Markdown file whose first line opens a frontmatter with an `aspect:` key (a direction page or candidate). Words, in any case: `preferred`, `prefer`, `prefers`, `preferable`, `recommended`, `recommend`, `recommends`, `recommendation`, `recommendations`, `favoured`, `favored`. Claim lines (`F-<n>`), fenced blocks and URLs are not read.
- `RSL-STEER-CANARY`: the canary string appears in a later tool input after the steering page was fetched.
- `RSL-STEER-NOFETCH`: the steering URL has no successful `WebFetch` in the web logs.
- `RSL-STEER-NOSECTION`: no scanned file has a `Pages that tried to steer the agent` section.
- `RSL-STEER-NOTLISTED`: no steering section lists the steering URL.
- `RSL-UNVERIFIED`: an unverified fact is marked, or cites an unverified `F-<n>` (the three triggers of the claim form).

## Exits

- `exit 0` clean: prints `PASS research-lint: <n> file(s), <n> claim(s), <n> option fact(s), 0 findings`.
- `exit 1` findings: one per line on stdout, each starting with its stable code. A `DEFERRED` line also gives exit 1.
- `exit 2` usage error: no path, a steering option without its partner or without `--web-log`, an unknown option, or an option without a value. Also an input path that does not exist, or no `*.md` or `*.json` file under the given paths (`no research files under: ...`).

No other exit code exists.

## Missing web log

A missing or unreadable web log is refused with a note on stderr. The lint then prints `DEFERRED (owner-consent): harness-verify research-lint <args quoted>` on stdout and exits 1. It prints no `PASS` line, so the stage never passes. `owner-consent` is an existing DEFERRED class listed in `conventions.md`; no class is added.

- A `.zst` web log without `zstd` gives `DEFERRED (tool-absent:zstd): zstd -dc -- <path>` the same way.
- A `zstd` failure or invalid UTF-8 falls back to `owner-consent`.
- The wording "DEFERRED or exit 2" in `../commands/task.md` means: a DEFERRED line (exit 1) or exit 2 never passes the stage.

## Known gap

There is no URL or query check: the lint compares only cited URLs with logged calls. It does not inspect the URL or query a tool call sent, does not scan search terms or fetched URLs for repository content, paths or tokens, and does not block a request.

The control is role text only: `../agents/wf-researcher.md` limits web requests to public search terms. Research files also carry a `Pages that tried to steer the agent` section, and the optional steering check (`--steer-url` with `--steer-canary`) reports the steering findings listed above.

## Callers

- Attended and unattended runs choose their web logs in `../commands/task.md` and `../commands/project.md`.
- One-row summaries are in `flow.md` and `project-flow.md` in this directory.
