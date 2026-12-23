---
aspect: data
level: ask
approval: draft
specialist: none
governs: ["packages/**"]
drafted_by: fl-topic
---
# Data

## Direction

### statement
- source: task.md:17
The service stores client names, contact details and appointment history.

## Decision points

### data-model
- state: open
Data model and ownership.

Option A: Current bookings with a separate change log
  - links: https://example.org/service/data/data-model-a
  - pros: Reading the current schedule stays a direct query.
  - cons: The booking and its log entry have to be written together.
  - cost of reversing: High once records exist, because both structures have to be converted.
  - fit with the existing code: the booking code keeps no stored record, packages/api/src/bookings.js:1
  F-1 Recorded fixture claim about this option. URL https://example.org/service/data/data-model-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.
  F-90 The store keeps a change history. retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: An event log with a derived schedule
  - links: https://example.org/service/data/data-model-b
  - pros: Every change with its time and actor is the stored record itself.
  - cons: The schedule view has to be rebuilt and kept in step with the log.
  - cost of reversing: High once records exist, because readers depend on the derived view.
  - fit with the existing code: the booking code returns a list of slots, packages/api/src/bookings.js:1
  F-2 Recorded fixture claim about this option. URL https://example.org/service/data/data-model-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### schema-changes
- state: open
Schema changes and migration of existing data.

Option A: Versioned migration scripts in the tree
  - links: https://example.org/service/data/schema-changes-a
  - pros: Each change to stored data is reviewed together with the code that needs it.
  - cons: A migration tool or a runner script has to be added.
  - cost of reversing: Low before the first release, higher once environments hold applied versions.
  - fit with the existing code: no code exists yet
  F-3 Recorded fixture claim about this option. URL https://example.org/service/data/schema-changes-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: Additive changes applied by hand
  - links: https://example.org/service/data/schema-changes-b
  - pros: Nothing is added to the tree before the first schema exists.
  - cons: Environments can drift apart without a record of what ran.
  - cost of reversing: Medium, because the applied state has to be reconstructed first.
  - fit with the existing code: no code exists yet
  F-4 Recorded fixture claim about this option. URL https://example.org/service/data/schema-changes-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### retention
- state: open
- source: task.md:19
Retention and deletion.

Option A: A fixed retention period with scheduled deletion
  - links: https://example.org/service/data/retention-a
  - pros: Old personal data is removed without a request from anyone.
  - cons: History older than the period is gone for staff as well.
  - cost of reversing: Deleted records cannot be restored beyond the backups.
  - fit with the existing code: no code exists yet
  F-5 Recorded fixture claim about this option. URL https://example.org/service/data/retention-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: Deletion on request with history kept otherwise
  - links: https://example.org/service/data/retention-b
  - pros: The appointment history stays complete until a client asks.
  - cons: Each request needs a process that finds every copy of the data.
  - cost of reversing: Low, because a period can be added later over the stored records.
  - fit with the existing code: no code exists yet
  F-6 Recorded fixture claim about this option. URL https://example.org/service/data/retention-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

## Rules

### data-changes
- rule: A change to stored data keeps the decided model and states how existing data is carried over
- check: rubric item
