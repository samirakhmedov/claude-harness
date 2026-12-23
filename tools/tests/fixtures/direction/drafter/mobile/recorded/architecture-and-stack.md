---
aspect: architecture-and-stack
level: ask
approval: draft
specialist: none
governs: ["app/**", "core-storage/**"]
drafted_by: fl-topic
---
# Architecture and stack

## Direction

### statement
- source: task.md:5
The product is an Android app written in Kotlin, with an app module and a storage module.

## Decision points

### language
- state: fact
- field: languages
- value: ["Kotlin"]
Language.

### runtime
- state: inferred
- source: task.md:5
Runtime.

### framework
- state: fact
- field: frameworks
- value: ["Android"]
Framework.

### data-store
- state: open
Data store.

Option A: Room over SQLite
  - links: https://example.org/mobile/architecture-and-stack/data-store-a
  - pros: typed queries and checked migrations
  - cons: adds annotation processing to the build
  - cost of reversing: moderate, because the queries and the migrations are rewritten
  - fit with the existing code: core-storage/build.gradle.kts:6 already declares the Room runtime
  F-1 Recorded fixture claim about this option. URL https://example.org/mobile/architecture-and-stack/data-store-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: SQLite through the platform API
  - links: https://example.org/mobile/architecture-and-stack/data-store-b
  - pros: no further library
  - cons: queries and result mapping are written by hand
  - cost of reversing: moderate, because the access code is replaced
  - fit with the existing code: core-storage/src/main/HabitStore.kt:1 is an empty class, and core-storage/build.gradle.kts:6 would drop its dependency
  F-2 Recorded fixture claim about this option. URL https://example.org/mobile/architecture-and-stack/data-store-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### build-system
- state: open
Build system.

Option A: Gradle with Kotlin build files
  - links: https://example.org/mobile/architecture-and-stack/build-system-a
  - pros: the usual Android tooling works without extra setup
  - cons: configuration time grows with the number of modules
  - cost of reversing: high, because every build file is rewritten
  - fit with the existing code: settings.gradle.kts:2 already includes both modules
  F-3 Recorded fixture claim about this option. URL https://example.org/mobile/architecture-and-stack/build-system-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: Bazel
  - links: https://example.org/mobile/architecture-and-stack/build-system-b
  - pros: fine-grained caching of build steps
  - cons: Android rules need separate maintenance
  - cost of reversing: high, because every build file is rewritten again
  - fit with the existing code: app/build.gradle.kts:1 and the other build files would be replaced
  F-4 Recorded fixture claim about this option. URL https://example.org/mobile/architecture-and-stack/build-system-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### dependencies
- state: fact
- field: dependencies
- value: ["androidx.room:room-runtime"]
Approved direct dependencies.

### modules
- state: fact
- field: modules
- value: [":app", ":core-storage"]
Allowed modules.

### top-level-directories
- state: fact
- field: top_level_dirs
- value: ["app", "core-storage"]
Allowed top-level directories.

### build-plugins
- state: fact
- field: build_plugins
- value: ["com.android.application", "com.android.library"]
Build plugins.

### platform-targets
- state: fact
- field: platform_targets
- value: [{"name": "minSdk", "value": "26"}, {"name": "targetSdk", "value": "35"}]
Platform targets.

### layers
- state: open
Layers and allowed imports.

Option A: The app module imports the storage module and nothing imports back
  - links: https://example.org/mobile/architecture-and-stack/layers-a
  - pros: matches two small modules with one direction of imports
  - cons: rules that are not about screens or storage have no place of their own
  - cost of reversing: low, because only a few imports move
  - fit with the existing code: app/build.gradle.kts:13 already declares that direction
  F-5 Recorded fixture claim about this option. URL https://example.org/mobile/architecture-and-stack/layers-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: A domain module between the app and the storage
  - links: https://example.org/mobile/architecture-and-stack/layers-b
  - pros: habit and streak rules are testable without Android
  - cons: a third module and mapping code to maintain
  - cost of reversing: moderate, because types move between modules
  - fit with the existing code: settings.gradle.kts:2 lists two modules, so one would be added
  F-6 Recorded fixture claim about this option. URL https://example.org/mobile/architecture-and-stack/layers-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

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

### android-layer-imports
- rule: Android module and package imports follow the declared layers
- check: none exists yet
