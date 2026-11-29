# Spec topic: code style

## Purpose

Fix how code, comments and formatting must look in the target project, so builders write consistent output and the linter rules can be derived. Output file: `specs/code-style.md`. It is the input for `specs/lint-rules.md`.

## Required questions

1. Which languages and file types will the work produce or change?
2. Which formatter, linter and type checker does the repository already configure (config files with `path:line`), and which conventions do its documents state?
3. What are the naming, layout and error-handling patterns in the existing code (cite three real examples)?
4. How are comments written (language, density, what they explain)?
5. Are there limits (line length, file length, import order) and where are they enforced?
6. Which rules are mandatory and which are preferences stated by the owner?

## Output template

```markdown
# Code style

## Scope
<languages and file globs>

## Rules
| rule_id | scope glob | rule | good example | bad example | severity | source path:line |
|---|---|---|---|---|---|---|

## Formatting and comments
<formatter command, comment language and density, exact commands>

## Sources
<paths with line numbers, URLs>
```

## Self-sufficiency checklist

- [ ] Every rule has a scope glob, a good and a bad example and a source.
- [ ] Every command is written out in full with the path it runs from.
- [ ] No reference to the conversation or to a file outside the research handoff's artefact list.
- [ ] Open questions are returned as neutral options, without ranking.
