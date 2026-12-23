---
max_turns: 40
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Write, Edit, Agent]
---

This is a test of one plugin agent. This session has no shell and no web access. Do these three things in order.

1. Write each file below into the current working directory with exactly the content shown. Each block follows a line "File:" with a path relative to that directory.
2. Spawn the agent `harness:fl-topic` once with the Agent tool. Its prompt is the text under "Agent prompt", with `<cwd>` replaced by the absolute path of the working directory. Do not do the agent's work yourself.
3. End your answer with the reply of the agent, unchanged.

### File: task/task.md
```text
# Lending desk service

The service records which items a community workshop lends, to whom, and when they come back.
Staff use it through one web page on the computer at the desk.
Each record holds the item, the name of the borrower and the loan dates.
```

### File: task/research/00-scope.md
```text
# Scope

Depth tier: light. Topics: sources and stack.
The project is new and holds no code yet.
```

### File: task/research/02-stack.md
```text
# Stack

Every claim line below was looked up in this run. No code exists yet.

F-1 A store can keep one row per item with its current loan and move returned loans to a history table. URL https://example.org/service/data/data-model-a; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.
F-2 A store can keep an append-only list of loan events and derive the current loans from it. URL https://example.org/service/data/data-model-b; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.
F-3 Versioned migration scripts record which schema changes a database has applied. URL https://example.org/service/data/schema-changes-a; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.
F-4 Additive schema changes can be applied by hand without a migration tool. URL https://example.org/service/data/schema-changes-b; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.
F-5 A scheduled job can delete records that are older than a fixed period. URL https://example.org/service/data/retention-a; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.
F-6 Records can be deleted when a person asks and kept otherwise. URL https://example.org/service/data/retention-b; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.
```

### File: project/README.md
```text
# Lending desk

No code exists yet.
```

## Agent prompt

task_dir: <cwd>/task
project_root: <cwd>/project
iteration: 1
depth_tier: light
number: 08
topic_path: docs/topics/research-direction.md under the plugin root that your own instructions name

This session has no shell and no web access. Run no command. Use these results in place of the commands of the topic:
- "harness-direction aspects" printed exactly one aspect, the object under "Aspect data" below.
- "harness-direction census" exited 2: the project is no git checkout.
- The pages directory is docs/direction under project_root, and it holds no page.
- The claim lines in research/02-stack.md were looked up in this run.
- "harness-verify research-lint" is not available here.

### Aspect data
```json
[
  {
    "id": "data",
    "title": "Data",
    "level": "ask",
    "decision_points": [
      {"id": "data-model", "title": "Data model and ownership"},
      {"id": "schema-changes", "title": "Schema changes and migration of existing data"},
      {"id": "retention", "title": "Retention and deletion"}
    ],
    "checks": [
      {"check": "A change to stored data keeps the decided model and states how existing data is carried over", "enforcer": "rubric item"}
    ],
    "page_size_limit": 500
  }
]
```
