# Topic: resources

## Purpose

Establish what the agent needs to operate: access, environment, and, for tasks with a user interface, the design system, design approach and UI/UX expectations.

## Required questions

- Which accounts, tokens, files or services must be accessible to the agent, and how will access be granted by the owner?
- Which environment is required (OS, runtimes, ports, browser, simulator, GUI)?
- Does the task have a UI? If so, which design system, design approach and UI/UX constraints apply?
- Which assets (fonts, icons, brand rules, content) are needed and who supplies them?

## Output template

Write `research/NN-resources.md` with: access table (item, kind, holder, how granted); environment requirements; design section (design system, approach, UI/UX notes) or the line 'no UI'; the question JSON array.

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | Access and environment only; design section is one line when no UI. |
| standard | Access, environment and a design summary when a UI exists. |
| deep | Standard plus accessibility requirements, responsive targets and asset licensing. |

## Sources to cite

Official design system documentation, platform guidelines, project files describing environment (cite path).
