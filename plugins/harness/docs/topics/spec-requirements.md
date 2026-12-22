# Spec topic: requirements

## Purpose

State functional and non-functional requirements in a testable form, the contracts that must be honoured verbatim, and the success criteria. `flow-spec` derives the goal, the contracts inventory and the atomic units of work of `research/spec.md` from this document. Output file: `specs/requirements.md`.

## Required questions

1. What must the result do (functional behaviours, one per requirement)?
2. Which qualities are required (performance, security, compatibility, usability) with measurable thresholds?
3. Which identifiers, keys, names or formats are required verbatim by an external source?
4. What is explicitly out of scope?
5. How is success judged by the owner?
6. Which requirement depends on which?
7. What do the direction pages say about this document's subject? When the pages directory holds no page, skip this question and write nothing about pages.
   - The pages directory is the `pages_dir` value of `flow-config.json` in the task directory when that file's `profile` is `project` and it sets one, else `docs/direction/`, relative to the project root. A page is a `*.md` file directly in it with an `aspect` key in its frontmatter; `decisions/` holds records, not pages. Read the pages and change nothing under that directory.
   - A `pages_dir` that is absolute, holds `..`, whitespace, `*`, `?` or `[`, names a secret path or names a missing directory is a blocking question, never "no pages".
   - Cite each page entry the document relies on as `<aspect-id>#<entry-id>`; an open `ask` point is listed as open and not decided.
   - `<aspect-id>` is the page's `aspect`. In the `## Direction pages` table list each entry the document relies on and each open point of its subject, with the entry's text beside the citation so the document stands alone. Never record a superseded entry.
   - `approval: approved`: record entries with their state (`decided`, `fact`, `inferred`, `open`) and contradict no direction statement and no `decided` or `fact` entry. `approval: draft`: the page binds nobody; outside the table, call its entries drafted, never decided. `approval: not-applicable`: record the aspect as not applying, in one row with its `<aspect-id>` alone and its `reason`.
   - The level of a point is its own when it has one, else the page's `level` (`ask` or `decide-and-report`). For an open `ask` point, and for a choice of an `ask` aspect that no entry holds, name no chosen option, recommendation or assumed answer, whatever the page's approval, also where another question, the output template or the checklist asks for a choice. An assumption recorded in `answers.md` is not an owner answer.
   - A choice that spends money, adds an external service or contradicts a direction statement is not made here at any level: return it as a question.
   - Return a question for a choice of an `ask` aspect that no entry holds, and for an open `ask` point when the document cannot be written without the answer. Start its text with `<aspect-id>#<entry-id>:` (propose the entry id for a new point) and keep the options neutral. A point with no answer stays open.
   - List every open point of every page in that table, whatever its subject.

## Output template

Requirement ids are `FR-N` (functional) and `NFR-N` (non-functional). Each requirement uses this format:

```markdown
### Requirement: FR-1 <short title>
The system SHALL <observable behaviour>.

#### Scenario: <name>
- WHEN <condition>
- THEN <observable result>
```

Full document:

```markdown
# Requirements

## Goal and non-goals
<goal in a few lines; out-of-scope list>

## Functional requirements
<### Requirement: FR-N blocks>

## Non-functional requirements
<### Requirement: NFR-N blocks>

## Contracts inventory
| exact identifier | kind | authoritative source | must appear in |
|---|---|---|---|

Must NOT be invented: <names absent from every source, or "none">.
Must NOT be omitted: <names a source requires, or "none">.

## Success criteria
1. <criterion, checkable by one deterministic command or a stated observation>

## Direction pages
<only when the pages directory holds a page; otherwise leave this section out; write - where an entry has no level or state>
| citation | page approval | level | state | entry text |
|---|---|---|---|---|
```

## Self-sufficiency checklist

- [ ] Every requirement has an id, a SHALL statement and at least one Scenario with WHEN and THEN.
- [ ] The Contracts inventory table exists, or states in one line that there are no external contracts.
- [ ] Success criteria are checkable by someone who sees only this document and the listed artefacts.
- [ ] No reference to the conversation or to a file outside the research handoff's artefact list and the direction pages.
- [ ] With direction pages: each entry relied on is cited as `<aspect-id>#<entry-id>` with its text, each open point the direction question asks for is listed, and no open `ask` point is decided anywhere in the document.
