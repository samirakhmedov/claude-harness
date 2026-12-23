---
aspect: build-release-and-operations
level: decide-and-report
approval: draft
specialist: none
governs: ["app/**", "core-storage/**"]
drafted_by: fl-topic
---
# Build, release and operations

## Direction

### statement
- proposal: yes
Releases are built from a tagged commit with the Gradle wrapper, and the signing credentials stay outside the repository.

## Decision points

### release-process
- state: open
How releases are built and shipped.

### environments
- state: open
Environments and configuration.

### operations
- state: open
Running, monitoring and recovery.

### app-signing
- state: open
How the app is signed and who holds the signing credentials.

## Rules

### release-readiness
- rule: A change keeps the decided release process and environments working and states any new operating step
- check: rubric item
