# Spec topic: maintenance

## Purpose

Describe how the result will be kept healthy: extending it, refactoring it safely, fixing bugs and handling security. Output file: `specs/maintenance.md`.

## Required questions

1. Which parts are expected to be extended, and through which extension points?
2. What makes a refactor safe here (tests that must stay green, behaviours that must not change)?
3. How are bugs reported, reproduced and fixed in this project (process, commands)?
4. Which security concerns apply (inputs, secrets, dependencies, permissions) and which checks cover them?
5. Which dependencies need updating and how often?
6. What documentation must be kept in step with the code?

## Output template

```markdown
# Maintenance

## Extending
<extension points with paths>

## Safe refactoring
<invariants, tests to keep green, exact commands>

## Bug fixing
<reproduce, fix, verify steps with commands>

## Security
| concern | check or control | command or path | source |
|---|---|---|---|

## Dependencies and documentation
<update routine, documents to keep current>
```

## Self-sufficiency checklist

- [ ] Every command is written out in full.
- [ ] Security rows name a concrete check, not an intention.
- [ ] No reference to the conversation or to a file outside the research handoff's artefact list.
- [ ] Open questions are returned as neutral options, without ranking.
