# Spec topic: design

## Purpose

Specify the visual and interaction design, but only when the brief includes a user interface. Output file: `specs/design.md`.

## Required questions

0. Does the brief include a user interface (screens, pages, widgets, a CLI with interactive layout is not a UI for this purpose)? If no, write the one-line document below and stop.
1. What design code or design system applies (tokens, colours, typography, spacing)?
2. Which components exist already and which are needed?
3. What mockups or wireframes exist or must be produced, and in which format?
4. What are the main user scenarios, step by step?
5. Which accessibility and responsive requirements apply?
6. What do the direction pages say about this document's subject? When the pages directory holds no page, skip this question and write nothing about pages.
   - The pages directory is the `pages_dir` value of `flow-config.json` in the task directory when that file's `profile` is `project` and it sets one, else `docs/direction/`, relative to the project root. A page is a `*.md` file directly in it with an `aspect` key in its frontmatter; `decisions/` holds records, not pages. Read the pages and change nothing under that directory.
   - A `pages_dir` that is absolute, holds `..`, whitespace, `*`, `?` or `[`, names a secret path or names a missing directory is a blocking question, never "no pages".
   - Cite each page entry the document relies on as `<aspect-id>#<entry-id>`; an open `ask` point is listed as open and not decided.
   - `<aspect-id>` is the page's `aspect`. In the `## Direction pages` table list each entry the document relies on and each open point of its subject, with the entry's text beside the citation so the document stands alone. Never record a superseded entry.
   - `approval: approved`: record entries with their state (`decided`, `fact`, `inferred`, `open`) and contradict no direction statement and no `decided` or `fact` entry. `approval: draft`: the page binds nobody; outside the table, call its entries drafted, never decided. `approval: not-applicable`: record the aspect as not applying, in one row with its `<aspect-id>` alone and its `reason`.
   - The level of a point is its own when it has one, else the page's `level` (`ask` or `decide-and-report`). For an open `ask` point, and for a choice of an `ask` aspect that no entry holds, name no chosen option, recommendation or assumed answer, whatever the page's approval, also where another question, the output template or the checklist asks for a choice. An assumption recorded in `answers.md` is not an owner answer.
   - A choice that spends money, adds an external service or contradicts a direction statement is not made here at any level: return it as a question.
   - Return a question for a choice of an `ask` aspect that no entry holds, and for an open `ask` point when the document cannot be written without the answer. Start its text with `<aspect-id>#<entry-id>:` (propose the entry id for a new point) and keep the options neutral. A point with no answer stays open.

## Output template

When the brief has no UI, the whole document is exactly this line:

```markdown
Design: not applicable (the brief has no user interface).
```

Otherwise:

```markdown
# Design

## Design system
<tokens, components, sources>

## Mockups
<paths or descriptions with an element checklist per screen>

## User scenarios
<numbered steps per scenario>

## Accessibility and responsiveness
<requirements>

## Direction pages
<only when the pages directory holds a page; otherwise leave this section out; write - where an entry has no level or state>
| citation | page approval | level | state | entry text |
|---|---|---|---|---|
```

## Self-sufficiency checklist

- [ ] The applicability decision is stated, with the reason.
- [ ] Each screen has an element checklist that a verifier can check without the conversation.
- [ ] Sources are cited by path or URL.
- [ ] Open questions are returned as neutral options, without ranking.
- [ ] With direction pages: each entry relied on is cited as `<aspect-id>#<entry-id>` with its text, each open point the direction question asks for is listed, and no open `ask` point is decided anywhere in the document.
