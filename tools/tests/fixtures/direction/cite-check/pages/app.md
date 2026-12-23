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
The app is one module.

## Decision points

### data-store
- state: open
Options: a database or plain files.

### queue
- state: open
- level: decide-and-report
Options: a queue or direct calls.

### old-cache
- state: decided
- superseded: data-store
The old cache stays in memory.
