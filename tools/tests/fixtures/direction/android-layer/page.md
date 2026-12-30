---
aspect: architecture-and-stack
level: ask
approval: approved
specialist: none
governs: ["**"]
drafted_by: fl-topic
---
# Architecture and stack

## Decision points

### layers
- state: decided
- field: layers
- value: [{"name": "domain", "paths": ["**/domain/**"], "imports": []}, {"name": "data", "paths": ["**/data/**"], "imports": ["domain"]}, {"name": "ui", "paths": ["**/ui/**"], "imports": ["domain"]}]
Layers and allowed imports.

## Rules

### android-layer-imports
- rule: Android module and package imports follow the declared layers
- check: ArchUnit, else native scan
