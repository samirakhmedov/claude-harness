# Spec topic: testing

## Purpose

Define how agents verify the work later. The gates table feeds the "Discovered project profile" of `research/spec.md`; `wf-planner` takes gate commands only from it or from the builtin list. Output file: `specs/testing.md`.

## Required questions

1. Which test, lint, format, type-check and build commands does the repository define (cite `path:line`)?
2. Is each tool installed (output of `command -v <tool>`)?
3. Which test levels are needed (unit, integration, end to end, acceptance) and for which requirement ids?
4. Which checks cannot run here and must be reported as DEFERRED, with the exact command?
5. Where do tests live and how are they named?
6. For UI work: which element checklist replaces screenshots when no screenshot tooling exists?

## Output template

```markdown
# Testing

## Discovered gates
| check | command | source file:line | available |
|---|---|---|---|

Commands come only from discovered files or from the builtin fallback list in conventions section 7 (`test -f`, `test -s`, `bash -n`, `python3 -m py_compile`, `jq empty`, `node --check`, `grep -q`). A row whose tool is unavailable is marked `skip-if-unavailable`.

## Test levels
| level | scope | requirement ids | command |
|---|---|---|---|

## Deferred checks
| check | exact command | reason |
|---|---|---|

## Layout
<test locations and naming>
```

## Self-sufficiency checklist

- [ ] The gates table has exactly the four columns `check | command | source file:line | available`.
- [ ] Every command is deterministic and decided by its exit code.
- [ ] No command was invented; each has a source or is from the builtin list.
- [ ] No reference to the conversation or to a file outside the research handoff's artefact list.
