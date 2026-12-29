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
- state: fact
- source: core-storage/build.gradle.kts:6
- field: dependencies
- value: ["androidx.room:room-runtime"]
Data store. The storage module declares Room.

### build-system
- state: fact
- source: app/build.gradle.kts:2
- field: build_plugins
- value: ["com.android.application", "com.android.library"]
Build system. Gradle with Kotlin build files.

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
- state: inferred
- source: app/build.gradle.kts:13
- field: layers
- value: [{"name": "app", "paths": ["app/**"], "imports": ["core-storage"]}, {"name": "core-storage", "paths": ["core-storage/**"], "imports": []}]
Layers and allowed imports.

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
