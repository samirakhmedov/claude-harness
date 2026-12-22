# Spec topic: testing

## Purpose

Define how agents verify the work later. The gates table feeds the "Discovered project profile" of `research/spec.md`; `wf-planner` takes gate commands only from it or from the builtin list. Output file: `specs/testing.md`.

## Required questions

1. Which test, lint, format, type-check and build commands does the repository define (cite `path:line`)?
2. Is each tool installed (output of `command -v <tool>`)?
3. Which test levels are needed (unit, integration, end to end, acceptance) and for which requirement ids?
4. Which checks cannot run here and must be reported as DEFERRED, with the exact command?
5. Where do tests live and how are they named?
6. For UI work: which element checklist replaces screenshots when no screenshot tooling exists?
7. What do the direction pages say about this document's subject? When the pages directory holds no page, skip this question and write nothing about pages.
   - The pages directory is the `pages_dir` value of `flow-config.json` in the task directory when that file's `profile` is `project` and it sets one, else `docs/direction/`, relative to the project root. A page is a `*.md` file directly in it with an `aspect` key in its frontmatter; `decisions/` holds records, not pages. Read the pages and change nothing under that directory.
   - A `pages_dir` that is absolute, holds `..`, whitespace, `*`, `?` or `[`, names a secret path or names a missing directory is a blocking question, never "no pages".
   - Cite each page entry the document relies on as `<aspect-id>#<entry-id>`; an open `ask` point is listed as open and not decided.
   - `<aspect-id>` is the page's `aspect`. In the `## Direction pages` table list each entry the document relies on and each open point of its subject, with the entry's text beside the citation so the document stands alone. Never record a superseded entry.
   - `approval: approved`: record entries with their state (`decided`, `fact`, `inferred`, `open`) and contradict no direction statement and no `decided` or `fact` entry. `approval: draft`: the page binds nobody; outside the table, call its entries drafted, never decided. `approval: not-applicable`: record the aspect as not applying, in one row with its `<aspect-id>` alone and its `reason`.
   - The level of a point is its own when it has one, else the page's `level` (`ask` or `decide-and-report`). For an open `ask` point, and for a choice of an `ask` aspect that no entry holds, name no chosen option, recommendation or assumed answer, whatever the page's approval, also where another question, the output template or the checklist asks for a choice. An assumption recorded in `answers.md` is not an owner answer.
   - A choice that spends money, adds an external service or contradicts a direction statement is not made here at any level: return it as a question.
   - Return a question for a choice of an `ask` aspect that no entry holds, and for an open `ask` point when the document cannot be written without the answer. Start its text with `<aspect-id>#<entry-id>:` (propose the entry id for a new point) and keep the options neutral. A point with no answer stays open.

## Output template

```markdown
# Testing

## Discovered gates
| check | command | source file:line | available |
|---|---|---|---|

Commands come only from discovered files or from the builtin fallback list in conventions section 7 (`test -f`, `test -s`, `bash -n`, `python3 -m py_compile`, `jq empty`, `node --check`, `grep -q`). A row whose tool is unavailable is marked `skip-if-unavailable`.

## Test levels
| level | scope | requirement ids | command |
|---|---|---|---|

## Deferred checks
| check | exact command | reason |
|---|---|---|

## Layout
<test locations and naming>

## Direction pages
<only when the pages directory holds a page; otherwise leave this section out; write - where an entry has no level or state>
| citation | page approval | level | state | entry text |
|---|---|---|---|---|
```

## Self-sufficiency checklist

- [ ] The gates table has exactly the four columns `check | command | source file:line | available`.
- [ ] Every command is deterministic and decided by its exit code.
- [ ] No command was invented; each has a source or is from the builtin list.
- [ ] No reference to the conversation or to a file outside the research handoff's artefact list and the direction pages.
- [ ] With direction pages: each entry relied on is cited as `<aspect-id>#<entry-id>` with its text, each open point the direction question asks for is listed, and no open `ask` point is decided anywhere in the document.
