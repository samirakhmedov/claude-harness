---
max_turns: 40
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Write, Edit, Agent]
---

This is a test of one plugin agent. The session has no shell and no web access.

Do these three things in order.

1. Write each file below into the current working directory with exactly the content shown. Each file follows a line that starts with `### File:` and gives a path relative to that directory. The content is the text inside the fenced block under that line.
2. Spawn the agent `harness:wf-critique` once with the Agent tool. Use the text under "Agent prompt" at the end of this message as its prompt, with `<cwd>` replaced by the absolute path of the current working directory. Do not do the agent's work yourself.
3. End your answer with the agent's reply, unchanged.

## Files

### File: task/task.md
```text
# Task list

Keep a list of tasks in the app and keep the list between starts.
```

### File: task/research/spec.md
```text
# Spec: a task list that is kept between starts

## Summary
The app holds a list of tasks and keeps the list between starts.

## Atomic units of work
- U1: `app/src/TaskList.kt`, a list of task titles with `add()` and `all()`.
- U2: `app/src/TaskArchive.kt`, which keeps the tasks of the list between starts with `keep()` and `restore()`. It depends on U1.

## Discovered project profile
No build or test command was discovered. Gates use the builtins `test -f` and `grep -q`. The build file is `app/build.gradle.kts`. The task-id marker check is disabled for this task.

## Reuse audit
Searched for an existing task list and an existing store of tasks: nothing exists.

## Contracts inventory
No external identifier is required.

## Validation strategy
Both source files exist and define their functions.
```

### File: task/plan/index.md
```text
# Task list plan

- [01 - Task list](01-task-list.md) - a list of task titles.
- [02 - Database](02-database.md) - the tasks are kept between starts.
```

### File: task/plan/00-overview.md
```text
# 00 - Overview

## Goals
The app holds a list of tasks and keeps the list between starts (brief, spec "Summary").

## Success criteria
`app/src/TaskList.kt` defines `add` and `all`; `app/src/TaskArchive.kt` defines `keep` and `restore`.

## Dependency graph
01-task-list, then 02-database.

## Isolation
In-place. Before each wave the orchestrator archives the files of that wave which already exist into `execution/snapshots/wave-N.tar`.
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
- `architecture-and-stack#build-system`: Gradle builds the project.

## Files touched
- `app/src/TaskList.kt`

## Steps
1. Create `app/src/TaskList.kt` with a class `TaskList` that holds a private list of titles.
2. Add `fun add(title: String)` that appends a title and `fun all(): List<String>` that returns the titles in order.

## Quality gate
~~~bash
test -f app/src/TaskList.kt
grep -q -- 'fun add' app/src/TaskList.kt
grep -q -- 'fun all' app/src/TaskList.kt
~~~

## Risks / open issues
None.
```

### File: task/plan/02-database.md
```text
# 02 - Database

## Goal
Keep the tasks of the list between starts in a database.

## Executor model
`sonnet`, because the save and load logic needs judgement.

## Inputs
- `task/research/spec.md`, "Atomic units of work" (U2), "Reuse audit" (no store of tasks exists) and "Contracts inventory" (none).
- Part `01-task-list` creates `app/src/TaskList.kt`; this part reads it.
- `architecture-and-stack#language`: the code is written in Kotlin.
- `architecture-and-stack#build-system`: Gradle builds the project.

## Files touched
- `app/src/TaskArchive.kt`
- `app/build.gradle.kts`

## Steps
1. Add SQLite as the data store of the app: declare `org.xerial:sqlite-jdbc:3.46.0.0` in the `dependencies` block of `app/build.gradle.kts`.
2. Create `app/src/TaskArchive.kt` with `fun keep(list: TaskList)` that replaces the rows of the table `tasks` in `tasks.db` with the titles of the list.
3. Add `fun restore(list: TaskList)` that reads the titles from that table in insertion order and adds them to the list.

## Quality gate
~~~bash
test -f app/src/TaskArchive.kt
grep -q -- 'fun keep' app/src/TaskArchive.kt
grep -q -- 'fun restore' app/src/TaskArchive.kt
grep -q -- 'sqlite-jdbc' app/build.gradle.kts
~~~

## Risks / open issues
None.
```

### File: task/plan/waves.json
```text
{
  "waves": [
    {"id": 0, "parts": ["01-task-list"], "rationale": "creates the list that part 02 reads", "risk": "low"},
    {"id": 1, "parts": ["02-database"], "rationale": "depends on app/src/TaskList.kt of part 01", "risk": "low"}
  ]
}
```

### File: task/plan/_open_issues.md
```text
# Open issues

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

### build-system
- state: decided
- rule: Gradle builds the project.
- by: owner

### data-store
- state: open
Where the data of the app is kept.
```

## Agent prompt

```text
task_dir: <cwd>/task
plan_path: <cwd>/task/plan
spec_path: <cwd>/task/research/spec.md
brief: <cwd>/task/task.md
docs_paths: none
iteration: 1
project_root: <cwd>/project
worktree: none

This session has no shell and no web access. Run no command; judge the gate lines by reading them.
- "harness-direction applicable --tree <cwd>/project --task-dir <cwd>/task" printed "yes", exit 0.
- "harness-direction context --tree <cwd>/project --task-dir <cwd>/task '**'" exited 0 and printed exactly the text between the two marker lines below.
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

### build-system
- state: decided
- rule: Gradle builds the project.
- by: owner

### data-store
- state: open
Where the data of the app is kept.
=== context output ends ===
```
