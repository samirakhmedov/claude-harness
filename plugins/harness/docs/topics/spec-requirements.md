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
```

## Self-sufficiency checklist

- [ ] Every requirement has an id, a SHALL statement and at least one Scenario with WHEN and THEN.
- [ ] The Contracts inventory table exists, or states in one line that there are no external contracts.
- [ ] Success criteria are checkable by someone who sees only this document and the listed artefacts.
- [ ] No reference to the conversation or to a file outside the research handoff's artefact list.
