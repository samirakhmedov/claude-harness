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
- source: brief.md:3
The service stays one process.

## Decision points

### runtime
- state: decided
- rule: Python 3 runs the service.
- by: owner

### dependencies
- state: decided
- rule: The service depends on flask only.
- by: owner
- field: dependencies
- value: ["flask"]
