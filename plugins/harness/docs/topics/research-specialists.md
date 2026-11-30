# Topic: specialists

## Purpose

Decide which task-type specialist agents the task needs and which rules an agentic linter checks. The rules list feeds the later lint-rules document.

## Required questions

- Which task types occur (for example backend, UI, data, docs, infrastructure), and does each need its own specialist agent?
- Which model and tools would each specialist need, and what are its boundaries?
- Which code, style and architecture rules must an agentic linter check on changed files, with a rule id, a description and a severity for each?
- Which rules can a deterministic tool check instead, so the agentic linter is not used for them?

## Output template

Write `research/NN-specialists.md` with: specialists table (name, task type, tools, boundaries); the agentic linter rules list (rule id, description, severity, how it is detected); rules delegated to deterministic tools; the question JSON array.

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | At most one generalist and a short rules list of up to five items. |
| standard | Specialists per task type and a rules list of about ten to twenty items. |
| deep | Standard plus rule examples with a passing and a failing snippet, and rule overlap analysis. |

## Sources to cite

Project lint and style configs (cite path), official style guides of the chosen stack, the lint-rules template.
