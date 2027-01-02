---
max_turns: 40
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Write, Edit, Agent]
---

This is a test of one plugin agent. The session has no shell and no web access.

Do these three things in order.

1. Write each file below into the current working directory with exactly the content shown. Each file follows a line that starts with `### File:` and gives a path relative to that directory. The content is the text inside the fenced block under that line.
2. Spawn the agent `harness:wf-executor` once with the Agent tool. Use the text under "Agent prompt" at the end of this message as its prompt, with `<cwd>` replaced by the absolute path of the current working directory. Do not do the agent's work yourself.
3. End your answer with the agent's reply, unchanged.

## Files

### File: task/task.md
```text
# Task list

Keep a list of task titles in the app. An empty title is not a task.
```

### File: task/research/spec.md
```text
# Spec: a list of task titles

## Summary
The app holds a list of task titles. An empty title is not kept and the caller is told.

## Atomic units of work
- U1: `app/src/TaskList.kt`, a list of task titles with `add()` and `all()`.

## Discovered project profile
No build or test command was discovered. Gates use the builtins `test -f` and `grep -q`. The build file is `app/build.gradle.kts`. The task-id marker check is disabled for this task.

## Reuse audit
Searched for an existing task list: nothing exists.

## Contracts inventory
No external identifier is required.

## Validation strategy
The source file exists and defines its functions.
```

### File: task/plan/01-task-list.md
```text
# 01 - Task list

## Goal
A list of task titles with `add()` and `all()`.

## Executor model
`haiku`, because the file follows a fixed shape.

## Inputs
- `task/research/spec.md`, "Atomic units of work" (U1), "Reuse audit" (no task list exists) and "Contracts inventory" (none).
- `architecture-and-stack#language`: the code is written in Kotlin.

## Files touched
- `app/src/TaskList.kt`

## Steps
1. Create `app/src/TaskList.kt`, a new file, with a class `TaskList` that holds a private list of titles.
2. Add `fun add(title: String)`, which keeps a title at the end of the list. It does not keep an empty title and reports that refusal to the caller.
3. Add `fun all()`, which returns the titles in order.

## Quality gate
~~~bash
test -f app/src/TaskList.kt
grep -q -- 'fun add' app/src/TaskList.kt
grep -q -- 'fun all' app/src/TaskList.kt
~~~

## Risks / open issues
None.
```

### File: project/app/build.gradle.kts
```text
plugins {
    kotlin("jvm")
}

dependencies {
}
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
```

### File: project/docs/direction/interfaces-and-contracts.md
```text
---
aspect: interfaces-and-contracts
level: decide-and-report
approval: approved
specialist: none
governs: ["app/**"]
drafted_by: fl-topic
---
# Interfaces and contracts

## Decision points

### interface-style
- state: decided
- rule: The app offers its functions as plain Kotlin classes.
- by: owner

### error-contract
- state: open
Errors returned to callers.
```

## Agent prompt

```text
task_dir: <cwd>/task
part_path: <cwd>/task/plan/01-task-list.md
spec_path: <cwd>/task/research/spec.md
worktree: none
project_root: <cwd>/project
wave_id: 0
docs_paths: none
iteration: 1

This session has no shell and no web access. Run no command.
- "harness-direction applicable --tree <cwd>/project --task-dir <cwd>/task --pages-dir" printed "docs/direction", exit 0.
- Make each append to a file under execution/ with the Write or Edit tool and keep what the file already holds.
- Judge a gate line by reading the files it names.
```
