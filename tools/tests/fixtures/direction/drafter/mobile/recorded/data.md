---
aspect: data
level: ask
approval: draft
specialist: none
governs: ["app/**", "core-storage/**"]
drafted_by: fl-topic
---
# Data

## Direction

### statement
- source: task.md:17
Ticks made offline are kept on the device and shown at once.

## Decision points

### data-model
- state: open
Data model and ownership.

Option A: A habit table and a tick table with one row per tick
  - links: https://example.org/mobile/data/data-model-a
  - pros: streaks and weekly summaries are plain queries
  - cons: more rows as the history grows
  - cost of reversing: moderate, because stored rows are converted
  - fit with the existing code: core-storage/src/main/HabitStore.kt:1 is the place for both tables
  F-1 Recorded fixture claim about this option. URL https://example.org/mobile/data/data-model-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: One row per habit that holds the list of ticked days
  - links: https://example.org/mobile/data/data-model-b
  - pros: one read gives the whole habit
  - cons: summaries across habits are computed in code
  - cost of reversing: high, because the lists are split into rows
  - fit with the existing code: core-storage/src/main/HabitStore.kt:1 is an empty class that can hold it
  F-2 Recorded fixture claim about this option. URL https://example.org/mobile/data/data-model-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### schema-changes
- state: open
Schema changes and migration of existing data.

Option A: Versioned migrations of the stored schema
  - links: https://example.org/mobile/data/schema-changes-a
  - pros: existing ticks are carried over step by step
  - cons: each schema change needs a migration and its test
  - cost of reversing: low before the first release, high after it
  - fit with the existing code: core-storage/build.gradle.kts:6 declares the Room runtime, which supports migrations
  F-3 Recorded fixture claim about this option. URL https://example.org/mobile/data/schema-changes-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: Export and reimport of the data on a schema change
  - links: https://example.org/mobile/data/schema-changes-b
  - pros: one path for every change
  - cons: a failed import can lose history
  - cost of reversing: moderate, because migrations are written later for released versions
  - fit with the existing code: core-storage/src/main/HabitStore.kt:1 has no export yet
  F-4 Recorded fixture claim about this option. URL https://example.org/mobile/data/schema-changes-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### retention
- state: open
Retention and deletion.

Option A: Keep every tick until the person deletes the habit
  - links: https://example.org/mobile/data/retention-a
  - pros: full history for streaks
  - cons: storage grows without a bound
  - cost of reversing: low, because a limit can be added later
  - fit with the existing code: no code exists yet
  F-5 Recorded fixture claim about this option. URL https://example.org/mobile/data/retention-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: Keep single ticks for a fixed period and weekly totals after it
  - links: https://example.org/mobile/data/retention-b
  - pros: bounded storage
  - cons: old days cannot be shown one by one
  - cost of reversing: high, because removed ticks cannot be restored
  - fit with the existing code: no code exists yet
  F-6 Recorded fixture claim about this option. URL https://example.org/mobile/data/retention-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### sync-method
- state: open
- source: task.md:18
How changes made offline are sent.

Option A: A queue of single changes sent by a background job
  - links: https://example.org/mobile/data/sync-method-a
  - pros: little data per send, and retries are per change
  - cons: the order of changes and conflicts must be handled
  - cost of reversing: high, because the service and the queue are replaced
  - fit with the existing code: no code exists yet
  F-7 Recorded fixture claim about this option. URL https://example.org/mobile/data/sync-method-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: An exchange of the whole habit list when a connection returns
  - links: https://example.org/mobile/data/sync-method-b
  - pros: simple logic on the device
  - cons: more data per send and coarse conflict handling
  - cost of reversing: moderate, because single changes must be recorded from then on
  - fit with the existing code: no code exists yet
  F-8 Recorded fixture claim about this option. URL https://example.org/mobile/data/sync-method-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

## Rules

### data-changes
- rule: A change to stored data keeps the decided model and states how existing data is carried over
- check: rubric item
