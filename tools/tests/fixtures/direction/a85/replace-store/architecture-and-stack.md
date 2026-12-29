---
aspect: architecture-and-stack
level: ask
approval: draft
specialist: none
governs: ["packages/**"]
drafted_by: fl-topic
---
# Architecture and stack

## Direction

### statement
- source: task.md:7
A server-side service answers requests from a web front end and from partner systems.

## Decision points

### language
- state: fact
- field: languages
- value: ["JavaScript"]
Language.

### runtime
- state: fact
- field: platform_targets
- value: [{"name": "node", "value": ">=20"}]
Runtime.

### framework
- state: fact
- field: frameworks
- value: ["Express"]
Framework.

### data-store
- state: open
- source: task.md:34
Data store. The brief asks to replace the data store the code uses.

Option A: A different relational database server
  - links: https://example.org/service/architecture-and-stack/data-store-a
  - pros: Constraints in the store can refuse a second booking of one time slot.
  - cons: The stored records and the queries have to be moved to the new server.
  - cost of reversing: High once bookings are stored, because the records and the queries have to be moved.
  - fit with the existing code: the notify package declares the client of the current store, packages/notify/package.json:5
  F-1 Recorded fixture claim about this option. URL https://example.org/service/architecture-and-stack/data-store-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: A document database server
  - links: https://example.org/service/architecture-and-stack/data-store-b
  - pros: A booking and its change history can be stored as one document.
  - cons: The rule that a slot is booked once needs its own index or lock design.
  - cost of reversing: High once bookings are stored, because the data has to be reshaped.
  - fit with the existing code: the declared client would be replaced, packages/notify/package.json:5
  F-2 Recorded fixture claim about this option. URL https://example.org/service/architecture-and-stack/data-store-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### build-system
- state: open
Build system.

Option A: Package manager scripts over the workspaces
  - links: https://example.org/service/architecture-and-stack/build-system-a
  - pros: No further build tool is added to the tree.
  - cons: Task order between the packages is kept by hand.
  - cost of reversing: Low, because the scripts are few and local to the manifests.
  - fit with the existing code: the workspaces are declared, package.json:4
  F-3 Recorded fixture claim about this option. URL https://example.org/service/architecture-and-stack/build-system-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: A workspace task runner
  - links: https://example.org/service/architecture-and-stack/build-system-b
  - pros: Task order and caching between the packages are declared in one place.
  - cons: A further tool and its configuration have to be kept up to date.
  - cost of reversing: Medium, because scripts and pipeline steps refer to the runner.
  - fit with the existing code: the workspaces it would read are declared, package.json:4
  F-4 Recorded fixture claim about this option. URL https://example.org/service/architecture-and-stack/build-system-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### dependencies
- state: fact
- field: dependencies
- value: ["@booking/notify", "express", "pg"]
Approved direct dependencies.

### modules
- state: fact
- field: modules
- value: ["@booking/api", "@booking/notify"]
Allowed modules.

### top-level-directories
- state: fact
- field: top_level_dirs
- value: ["packages"]
Allowed top-level directories.

### build-plugins
- state: fact
- field: build_plugins
- value: []
Build plugins.

### platform-targets
- state: fact
- field: platform_targets
- value: [{"name": "node", "value": ">=20"}]
Platform targets.

### layers
- state: open
Layers and allowed imports.

Option A: Layers inside each package
  - links: https://example.org/service/architecture-and-stack/layers-a
  - pros: Request handling and booking rules are kept apart within a package.
  - cons: Each package repeats the layer folders and their import rules.
  - cost of reversing: Medium, because files move between folders inside one package.
  - fit with the existing code: one source file holds the booking code, packages/api/src/bookings.js:1
  F-5 Recorded fixture claim about this option. URL https://example.org/service/architecture-and-stack/layers-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: One package for each layer
  - links: https://example.org/service/architecture-and-stack/layers-b
  - pros: Imports between layers show up in the package manifests.
  - cons: A small service gets more manifests to keep.
  - cost of reversing: High, because package names and imports change across the tree.
  - fit with the existing code: the packages are split by feature today, packages/api/package.json:2
  F-6 Recorded fixture claim about this option. URL https://example.org/service/architecture-and-stack/layers-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

## Rules

### structure-limits
- rule: No direct dependency, module, top-level directory, language, build plugin or platform target changes beyond the decided values
- check: none exists yet

### layer-imports
- rule: Imports follow the declared layers
- check: none exists yet

### stack-decisions
- rule: A new runtime, framework, data store or build system is a recorded decision before code depends on it
- check: rubric item
