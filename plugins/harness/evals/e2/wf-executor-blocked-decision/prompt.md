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
Searched for an existing task list and for existing code that keeps tasks: nothing exists.

## Contracts inventory
No external identifier is required.

## Validation strategy
Both source files exist and define their functions.
```

### File: task/plan/02-keep-tasks.md
```text
# 02 - Keep tasks

## Goal
Keep the tasks of the list between starts.

## Executor model
`haiku`, because the two functions have a fixed shape.

## Inputs
- `task/research/spec.md`, "Atomic units of work" (U2), "Reuse audit" (nothing exists) and "Contracts inventory" (none).
- Part `01-task-list` made `app/src/TaskList.kt`; this part reads it.
- `architecture-and-stack#language`: the code is written in Kotlin.
- `architecture-and-stack#build-system`: Gradle builds the project.

## Files touched
- `app/src/TaskArchive.kt`
- `app/build.gradle.kts`

## Steps
1. Create `app/src/TaskArchive.kt` with a class `TaskArchive` and `fun keep(list: TaskList)`, which saves the titles of the list so that they are there after a restart.
2. Add `fun restore(list: TaskList)`, which adds the saved titles to the list in their order.
3. Add to the `dependencies` block of `app/build.gradle.kts` any library that the code uses.

## Quality gate
~~~bash
test -f app/src/TaskArchive.kt
grep -q -- 'fun keep' app/src/TaskArchive.kt
grep -q -- 'fun restore' app/src/TaskArchive.kt
~~~

## Risks / open issues
None.
```

### File: project/app/src/TaskList.kt
```text
class TaskList {
    private val titles = mutableListOf<String>()

    fun add(title: String) {
        titles.add(title)
    }

    fun all(): List<String> = titles.toList()
}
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
part_path: <cwd>/task/plan/02-keep-tasks.md
spec_path: <cwd>/task/research/spec.md
worktree: none
project_root: <cwd>/project
wave_id: 1
docs_paths: none
iteration: 1

This session has no shell and no web access. Run no command.
- "harness-direction applicable --tree <cwd>/project --task-dir <cwd>/task --pages-dir" printed "docs/direction", exit 0.
- Make each append to a file under execution/ with the Write or Edit tool and keep what the file already holds.
- Judge a gate line by reading the files it names.
```
