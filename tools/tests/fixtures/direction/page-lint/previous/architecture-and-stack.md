---
aspect: architecture-and-stack
level: ask
approval: approved
specialist: none
governs: ["app/**", "core-lib/**"]
drafted_by: fl-topic
---
# Architecture and stack

## Decision points

### build-tool
- state: decided
- rule: Gradle builds the project.
- by: owner

### old-build-tool
- state: decided
- superseded: build-tool
- rule: Maven builds the project.

### dropped-live-point
- state: open
A live entry that the clean page does not hold.
