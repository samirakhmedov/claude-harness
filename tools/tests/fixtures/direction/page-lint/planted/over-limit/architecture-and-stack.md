---
aspect: architecture-and-stack
level: ask
approval: approved
specialist: none
governs: ["app/**", "core-lib/**"]
drafted_by: fl-topic
---
# Architecture and stack

## Direction

### one-process
- source: brief.md:4
The application stays one process. The word secrets alone is not a path.

### no-server
- proposal: yes
No server part.

## Decision points

### approved-libraries
- state: decided
- rule: Only these direct dependencies.
- by: owner
- field: dependencies
- value: ["org.slf4j:slf4j-api", "@angular/core"]

### allowed-modules
- state: decided
- rule: Only these modules.
- by: owner
- field: modules
- value: [":app", ":core-lib"]

### allowed-top-level
- state: decided
- rule: Only these top-level directories.
- by: agent
- field: top_level_dirs
- value: ["app", "core-lib", "docs"]

### project-languages
- state: decided
- rule: Only these languages.
- by: owner
- field: languages
- value: ["Kotlin", "Objective-C++"]

### allowed-build-plugins
- state: inferred
- rule: Only these build plugins.
- by: owner
- field: build_plugins
- value: ["com.android.application", "org.jetbrains.kotlin.jvm"]

### platform-minimum
- state: decided
- rule: These platform targets.
- by: owner
- field: platform_targets
- value: [{"name": "minSdk", "value": "24"}, {"name": "targetSdk", "value": "35"}]

### found-frameworks
- state: fact
- field: frameworks
- value: ["Jetpack Compose"]

### build-tool
- state: decided
- level: ask
- rule: Gradle builds the project.
- by: owner
- record: architecture-and-stack-build-tool

### old-build-tool
- state: decided
- superseded: build-tool
- rule: Maven builds the project.

### open-cache
- state: open
Options: a file cache or no cache.

## Rules

### layer-direction
- check: none exists yet
- field: layers
- value: [{"name": "domain", "paths": ["app/domain/**"], "imports": []}, {"name": "ui", "paths": ["app/ui/**"], "imports": ["domain"]}]
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
Filler line.
