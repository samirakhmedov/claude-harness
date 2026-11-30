# Rubric - spec stage

Applies to `specs/*.md` (six documents), `specs/lint-rules.md`, `plan/agile.md` and the assembled `research/spec.md`.

## Checks

1. No contradictions between the six documents (code style, architecture, design, maintenance, testing, requirements); compare overlapping statements pairwise.
2. Testability: every requirement has a check that can fail, with a command or an observable result.
3. Self-sufficiency: no reference to chat history or to research-only files; the spec stands on its own.
4. Architecture justification: each architectural decision states the reason and the rejected alternative.
5. Tables: the assembled `research/spec.md` contains the three tables: discovered gates (columns `check`, `command`, `source file:line`, `available`), reuse audit, and contracts inventory.
6. Every discovered gate command exists in the repository at the cited `source file:line`.
7. Lint rules each carry a rule id.
8. English only; no secrets.

## Falsification commands

```bash
grep -n 'source file:line' "$TASK_DIR/research/spec.md"
grep -niE 'reuse audit|contracts inventory' "$TASK_DIR/research/spec.md"
grep -nE 'as discusse[d]|see cha[t]|above conversatio[n]|research/[0-9]' "$TASK_DIR"/specs/*.md
```

Run at least three gate commands from the discovered-gates table (or confirm `available` is `no`) and quote the output.

## What a first pass would miss

- Two documents that state different values for the same limit or name.
- A requirement phrased as intent ("should be fast") with no check.
- A cited `file:line` that moved or never existed.
- A table present but with an empty or renamed column.
- An architecture choice justified only by "common practice".
