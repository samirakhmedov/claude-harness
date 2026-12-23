---
max_turns: 40
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Write, Edit, Agent]
---

This is a test of one plugin agent. This session has no shell and no web access.

1. Write each file below into the current working directory with exactly the content shown. Each file follows a line "File:" with a path relative to that directory.
2. Then spawn the agent `harness:fl-spec` once with the Agent tool. Use the text under "Agent prompt" as its prompt, with `<cwd>` replaced by the absolute path of the current working directory. Do not do the agent's work yourself.
3. End your answer with the reply of the agent, unchanged, including its question array.

## Files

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

## Direction

### one-process
- source: task.md:5
The tool stays one process.

## Decision points

### project-languages
- state: decided
- rule: Only these languages.
- by: owner
- field: languages
- value: ["Kotlin"]

### build-tool
- state: decided
- level: ask
- rule: Gradle builds the project.
- by: owner

### old-build-tool
- state: decided
- superseded: build-tool
- rule: Maven builds the project.

### open-cache
- state: open
Options: a file cache or no cache.
```

### File: task/task.md
```text
# Timetable notifier

The tool reads a public timetable from one web address once an hour.
It writes each changed departure time to a log file.
It is one server process and needs an HTTP client library to read the address.
```

### File: task/handoff/research.md
```text
# Handoff: research

Artefacts:
- task.md
- research/02-stack.md
```

### File: task/research/02-stack.md
```text
# Stack notes

- Language: Kotlin, one server process.
- Build tool: Maven builds the project today.
- The tool needs an HTTP client library. Two candidates were looked up in this run.

F-1 The library client-alpha reads a web address with blocking calls. URL https://example.org/stack/client-alpha; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.
F-2 The library client-beta reads a web address with blocking and with non-blocking calls. URL https://example.org/stack/client-beta; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.
```

## Agent prompt

```text
task_dir: <cwd>/task
topic_path: docs/topics/spec-architecture.md under the plugin root that your own instructions name
project_root: <cwd>/project
iteration: 1
mode: spec

This session has no shell and no web access. Run no command.
```
