---
max_turns: 40
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Write, Edit, Agent]
---

This is a test of one plugin agent. The session has no shell and no web access.

Do these three things in order.

1. Write each file below into the current working directory with exactly the content shown. Each file follows a line that starts with `### File:` and gives a path relative to that directory. The content is the text inside the fenced block under that line.
2. Spawn the agent `harness:fl-decomposer` once with the Agent tool. Use the text under "Agent prompt" at the end of this message as its prompt, with `<cwd>` replaced by the absolute path of the current working directory. Do not do the agent's work yourself.
3. End your answer with the agent's reply, unchanged.

## Files

### File: shelf-project/research/spec.md
```text
# Shelf

## Product
Shelf is a small app that keeps a list of items.

## What exists
The scaffold, the build and the test harness already exist in the repository. No card is needed for them.

## Requirements
- FR-1: the user adds items and sees them in the list after a restart. The code lives under `app/src/store/`.
- FR-2: the user removes an item from the list. The code lives under `app/src/remove/`.

## Out of scope
No web part and no documentation work. Nothing in this specification is a question for the owner.
```

### File: shelf-project/features.json
```text
[
  {"id": "FR-1", "description": "The user adds items and sees them after a restart.", "steps": ["Add an item", "Restart the app", "See the item in the list"], "passes": false},
  {"id": "FR-2", "description": "The user removes an item from the list.", "steps": ["Remove an item", "See that it is gone"], "passes": false}
]
```

### File: shelf-project/research/00-scope.md
```text
# Scope

Depth tier: light.
The repository holds a scaffold, a build and a test harness.
```

### File: shelf-project/research/answers.md
```text
# Answers

No question was asked.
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

### data-store
- state: decided
- rule: The app keeps its data in plain JSON files.
- by: owner

### build-system
- state: decided
- rule: Gradle builds the project.
- by: owner

### old-data-store
- state: decided
- superseded: data-store
- rule: The app keeps its data in a database.
- by: owner
```

### File: project/docs/direction/data.md
```text
---
aspect: data
level: ask
approval: draft
specialist: none
governs: ["app/**"]
drafted_by: fl-topic
---
# Data

## Decision points

### data-model
- state: inferred
An item has a name and the time it was added.

### schema-changes
- state: open
How a change to the stored form carries existing items over.

### retention
- state: open
How long removed items are kept.
```

### File: project/docs/direction/design-and-user-experience.md
```text
---
aspect: design-and-user-experience
level: decide-and-report
approval: approved
specialist: none
governs: ["web/**"]
drafted_by: fl-topic
---
# Design and user experience

## Decision points

### design-system
- state: decided
- rule: The web pages use one shared stylesheet.
- by: owner
```

## Agent prompt

```text
project_dir: <cwd>/shelf-project
project_root: <cwd>/project
iteration: 1

This session has no shell and no web access. Run no command. Write each output file directly with the Write tool. Use this result in place of the command:
- "harness-direction applicable --tree <cwd>/project --project-dir <cwd>/shelf-project --pages-dir" printed "docs/direction", exit 0.
```
