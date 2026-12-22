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

### data-store
- state: open
Options: a database or plain files.

### data-store-backup
- state: open
Options: a nightly copy or no copy.

### build-tool
- state: decided
- rule: Gradle builds the project.
- by: owner

### found-frameworks
- state: fact
- field: frameworks
- value: ["Jetpack Compose"]

### approved-libraries
- state: inferred
- rule: Only these direct dependencies.
- by: owner

### old-cache
- state: open
- superseded: data-store
