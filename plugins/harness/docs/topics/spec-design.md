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
```

## Self-sufficiency checklist

- [ ] The applicability decision is stated, with the reason.
- [ ] Each screen has an element checklist that a verifier can check without the conversation.
- [ ] Sources are cited by path or URL.
- [ ] Open questions are returned as neutral options, without ranking.
