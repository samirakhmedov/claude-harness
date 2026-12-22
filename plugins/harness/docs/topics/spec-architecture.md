# Spec topic: architecture

## Purpose

Record the stack, the architecture and the technologies chosen, with the reasons, and audit what already exists so nothing is duplicated. Output file: `specs/architecture.md`.

## Required questions

1. Which stack, runtime and versions apply (cite manifests with `path:line`)?
2. Which architectural style and module boundaries fit the work, and which alternatives exist?
3. For each technology or library: why it is used, its version, its documentation link.
4. What already exists in the repository that overlaps the work (search terms and hits)?
5. Which existing artefacts are reused, which are extended, and which are new with the evidence that every search came up empty?
6. Which external contracts (identifiers, formats, endpoints) constrain the design?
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
# Architecture

## Stack and technologies
| technology | version | why | source |
|---|---|---|---|

## Architecture
<components, boundaries, data flow, at least two alternatives with the reason the chosen one wins>

## Reuse audit
| proposed artefact | search terms used | existing hits (path:line) | verdict (reuse / extend / new, with justification) |
|---|---|---|---|

## Constraints
<external contracts and limits, each with a source>

## Direction pages
<only when the pages directory holds a page; otherwise leave this section out; write - where an entry has no level or state>
| citation | page approval | level | state | entry text |
|---|---|---|---|---|
```

## Self-sufficiency checklist

- [ ] The Reuse audit table exists and every "new" verdict lists the empty searches.
- [ ] Each technology has a version, a reason and a source.
- [ ] Alternatives are described neutrally; the choice is stated as a decision with reasons.
- [ ] No reference to the conversation or to a file outside the research handoff's artefact list and the direction pages.
- [ ] With direction pages: each entry relied on is cited as `<aspect-id>#<entry-id>` with its text, each open point the direction question asks for is listed, and no open `ask` point is decided anywhere in the document.
