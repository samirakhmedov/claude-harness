---
aspect: app
level: ask
approval: approved
specialist: none
governs: ["app/**"]
drafted_by: fl-topic
---
# App

## Direction

### app-shape
- source: owner answer
SENTINEL-APP the app is one module.

## Decision points

### data-store
- state: open
Options: a database or plain files.

### queue
- state: open
Options: a queue or direct calls.

## Rules

### build-tool
- rule: Gradle builds the project.
- check: none exists yet
