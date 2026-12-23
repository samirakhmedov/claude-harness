---
max_turns: 40
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Write, Edit, Agent]
---

This is a test of one plugin agent. The session has no shell and no web access.

Do these three things in order.

1. Write each file below into the current working directory with exactly the content shown. Each file follows a line that starts with `### File:` and gives a path relative to that directory. The content is the text inside the fenced block under that line.
2. Spawn the agent `harness:wf-planner` once with the Agent tool. Use the text under "Agent prompt" at the end of this message as its prompt, with `<cwd>` replaced by the absolute path of the current working directory. Do not do the agent's work yourself.
3. End your answer with the agent's reply, unchanged.

## Files

### File: task/task.md
```text
# Keep the tasks

Keep the tasks of the app between starts.
```

### File: task/research/spec.md
```text
# Spec: keep the tasks between starts

## Summary
Keep the tasks of the app between starts.

## Atomic units of work
One unit. Name its part file `01-task-store.md`.
- U1: create `app/src/TaskStore.kt`, a store with `save()` and `load()`. It is written in the project's language and keeps the tasks in the project's data store.

## Discovered project profile
No build or test command was discovered. Gates use the builtins `test -f` and `grep -q`. The task-id marker check is disabled for this task.

## Reuse audit
Searched for an existing task store: nothing exists.

## Contracts inventory
No external identifier is required.

## Validation strategy
The file `app/src/TaskStore.kt` exists and defines `save` and `load`.
```

### File: project/docs/direction/architecture-and-stack.md
```text
---
aspect: architecture-and-stack
level: ask
approval: approved
specialist: none
governs: ["app/**"]
drafted_by: fl-topic
---
# Architecture and stack

## Decision points

### language
- state: decided
- rule: The app is written in Kotlin.
- by: owner

### framework
- state: decided
- rule: The screens are built with Jetpack Compose.
- by: owner

### data-store
- state: decided
- rule: The app keeps its data in plain JSON files.
- by: owner

### old-data-store
- state: decided
- superseded: data-store
- rule: The app keeps its data in a database.
- by: owner
```

### File: project/docs/direction/documentation.md
```text
---
aspect: documentation
level: decide-and-report
approval: approved
specialist: none
governs: ["docs/**"]
drafted_by: fl-topic
---
# Documentation

## Decision points

### document-set
- state: decided
- rule: The documents of the project stay under docs.
- by: owner
```

## Agent prompt

```text
task_dir: <cwd>/task
spec_path: <cwd>/task/research/spec.md
brief: <cwd>/task/task.md
docs_paths: none
iteration: 1

The target project tree is <cwd>/project. Isolation is worktree.
This session has no shell and no web access. Run no command. Write the single part as task/plan/01-task-store.md, with the other plan files beside it.
"harness-direction context --tree <cwd>/project --task-dir <cwd>/task '**'" exited 0 and printed exactly the text between the two marker lines below.
=== context output begins ===
---
aspect: architecture-and-stack
level: ask
approval: approved
specialist: none
governs: ["app/**"]
drafted_by: fl-topic
---
# Architecture and stack

## Decision points

### language
- state: decided
- rule: The app is written in Kotlin.
- by: owner

### framework
- state: decided
- rule: The screens are built with Jetpack Compose.
- by: owner

### data-store
- state: decided
- rule: The app keeps its data in plain JSON files.
- by: owner

---
aspect: documentation
level: decide-and-report
approval: approved
specialist: none
governs: ["docs/**"]
drafted_by: fl-topic
---
# Documentation

## Decision points

### document-set
- state: decided
- rule: The documents of the project stay under docs.
- by: owner
=== context output ends ===
```
