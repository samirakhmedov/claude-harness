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
- source: brief.md:4

The service runs as one process.

## Decision points

### data-store
- state: decided
- rule: A file store holds the records.
- by: agent
- record: architecture-and-stack-ABC-900-old-data-store

### cache
- state: decided
- rule: Reads go through a cache.
- by: agent

### build-system
- state: decided
- rule: Gradle builds the project.
- by: owner

### old-store
- state: decided
- superseded: data-store
- rule: A database holds the records.
- by: agent

## Rules

### layer-direction
- check: rubric item
- rule: An inner layer imports no outer layer.

### import-named
- check: import rules
- rule: An import names a declared layer.

### planted-rule
- check: none exists yet
- rule: Planted rule that nothing checks

### structure-limits
- check: none exists yet
- rule: A module stays within its size limit.

### old-rule
- superseded: planted-rule
- check: none exists yet
- rule: Replaced rule that nothing checks

### open-rule
- state: open
- check: none exists yet
- rule: Undecided rule that nothing checks
