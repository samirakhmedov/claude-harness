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
```

## Self-sufficiency checklist

- [ ] The Reuse audit table exists and every "new" verdict lists the empty searches.
- [ ] Each technology has a version, a reason and a source.
- [ ] Alternatives are described neutrally; the choice is stated as a decision with reasons.
- [ ] No reference to the conversation or to a file outside the research handoff's artefact list.
