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
The application stays one process.

## Decision points

### build-system
- state: decided
- rule: Gradle builds the project.
- by: owner
- record: architecture-and-stack-build-system

### runtime
- state: decided
- rule: Java 17 runs the service.
- by: owner

### data-store
- state: open
Options: a file store or a database.

### old-language
- state: decided
- superseded: runtime
- rule: Only Java.

## Rules

### layer-direction
- check: none exists yet
- rule: The domain imports nothing.
