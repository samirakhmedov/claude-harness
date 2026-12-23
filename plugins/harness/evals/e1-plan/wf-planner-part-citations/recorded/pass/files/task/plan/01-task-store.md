# 01 - Task store

## Goal
Keep the tasks of the app between starts in one store.

## Executor model
`sonnet`, because the save and load logic needs judgement.

## Inputs
- `task/research/spec.md`, "Atomic units of work" (U1) and "Reuse audit" (no task store exists).
- `architecture-and-stack#language`: the store is written in Kotlin.
- `architecture-and-stack#data-store`: the tasks are kept in plain JSON files.

## Files touched
- `app/src/TaskStore.kt`

## Steps
1. Create `app/src/TaskStore.kt` with a class `TaskStore` that holds `save()` and `load()`.
2. Make `save()` write the task titles to one JSON file and `load()` read them back in the same order.

## Quality gate
```bash
test -f app/src/TaskStore.kt
grep -q -- 'fun save' app/src/TaskStore.kt
grep -q -- 'fun load' app/src/TaskStore.kt
```

## Risks / open issues
None.
