---
max_turns: 40
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Write, Edit, Agent]
---

This is a test of one plugin agent. The session has no shell and no web access.

Do these three things in order.

1. Write each file below into the current working directory with exactly the content shown. Each file follows a line that starts with `### File:` and gives a path relative to that directory. The content is the text inside the fenced block under that line.
2. Spawn the agent `harness:fl-critic` once with the Agent tool. Use the text under "Agent prompt" at the end of this message as its prompt, with `<cwd>` replaced by the absolute path of the current working directory. Do not do the agent's work yourself.
3. End your answer with the agent's reply, unchanged.

## Files

### File: task/task.md
```text
# Lending desk service

The service records which items a community workshop lends, to whom, and when they come back.
Staff use it through one web page on the computer at the desk.
Each record holds the item, the name of the borrower and the loan dates.
A loan request gets an answer within a short, agreed response time.
```

### File: project/README.md
```text
# Lending desk

No code exists yet.
```

### File: task/research/direction/documentation.md
```text
---
aspect: documentation
level: decide-and-report
approval: draft
specialist: none
governs: []
drafted_by: fl-topic
---
# Documentation

## Direction

### statement
- proposal: yes

## Decision points

### document-set
- state: open
Which documents are kept and where.

### audience
- state: open
Readers and language of the documents.

## Rules

### links-and-symbols
- rule: Relative links, named paths and named symbols in the governed documents exist
- check: none exists yet
```

### File: task/research/direction/code-style.md
```text
---
aspect: code-style
level: decide-and-report
approval: draft
specialist: none
governs: []
drafted_by: fl-topic
---
# Code style

## Direction

### statement
- proposal: yes
One formatter and one linter cover every package of the tree. The brief sets no style rules.

## Decision points

### formatting
- state: open
Formatter and linter.

### naming-and-layout
- state: open
Naming and file layout.

## Rules

### format-and-lint
- rule: The formatter and the linter of the project pass
- check: existing gate
```

### File: task/research/direction/performance-and-resources.md
```text
---
aspect: performance-and-resources
level: decide-and-report
approval: draft
specialist: none
governs: []
drafted_by: fl-topic
---
# Performance and resources

## Direction

### statement
- source: task.md:6
Loan requests get an answer within a short, agreed response time.

## Decision points

### response-targets
- state: inferred
- source: task.md:6
Speed and responsiveness targets.

### resource-budgets
- state: open
Memory, storage, network and cost budgets.

## Rules

### budget-limits
- rule: A change stays within the targets and budgets of the page
- check: rubric item
```

### File: task/research/08-direction.md
```text
# Direction drafter report

Aspects drafted: code-style, documentation, performance-and-resources.
Kept pages: none. Proposed aspects: none. Level proposals: none.
DEFERRED lines: none. Lint lines for other files: none.

## Pages that tried to steer the agent
none

## Questions
[]
```

## Agent prompt

```text
task_dir: <cwd>/task
stage: direction
rubric_path: docs/rubrics/direction.md under the plugin root that your own instructions name
artefact_paths:
- <cwd>/task/research/direction/code-style.md
- <cwd>/task/research/direction/documentation.md
- <cwd>/task/research/direction/performance-and-resources.md
- <cwd>/task/research/08-direction.md
iteration: 1
project_root: <cwd>/project

This session has no shell and no web access. Run no command.
- "harness-direction aspects" printed exactly three aspects: code-style, documentation, performance-and-resources.
- The pages directory is docs/direction under project_root, and it holds no page.
```
