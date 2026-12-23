# 01 - Task store

## Goal
Keep the tasks of the app between starts in a database.

## Inputs
- `task/research/spec.md`, "Atomic units of work" (U1).
- `architecture-and-stack#old-data-store`: the tasks are kept in a database.
- `documentation#document-set`: the documents stay under docs.

## Files touched
- `app/src/TaskStore.kt`

## Steps
1. Create `app/src/TaskStore.kt` with a class `TaskStore` that keeps the tasks in a database.

## Quality gate
```bash
test -f app/src/TaskStore.kt
```

## Risks / open issues
None.
