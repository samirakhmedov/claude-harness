---
aspect: data
level: ask
approval: draft
specialist: none
governs: []
drafted_by: fl-topic
---
# Data

## Direction

### statement
- source: task.md:3
The service records each loan with its item, its borrower and its return.

## Decision points

### data-model
- state: open
Data model and ownership.

Option A: Current loans with a separate history table
  - links: https://example.org/service/data/data-model-a
  - pros: Reading what is out now stays a direct query.
  - cons: A return has to change the current row and add the history row together.
  - cost of reversing: High once loans are recorded, because both structures have to be converted.
  - fit with the existing code: no code exists yet
  F-1 A store can keep one row per item with its current loan and move returned loans to a history table. URL https://example.org/service/data/data-model-a; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.

Option B: A list of loan events with derived current loans
  - links: https://example.org/service/data/data-model-b
  - pros: Every loan and return is itself the stored record.
  - cons: The current loans have to be derived from the events on each read or kept in step with them.
  - cost of reversing: High once loans are recorded, because readers depend on the derived view.
  - fit with the existing code: no code exists yet
  F-2 A store can keep an append-only list of loan events and derive the current loans from it. URL https://example.org/service/data/data-model-b; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.

### schema-changes
- state: open
Schema changes and migration of existing data.

Option A: Versioned migration scripts in the tree
  - links: https://example.org/service/data/schema-changes-a
  - pros: Each change to stored data is reviewed together with the code that needs it.
  - cons: A migration tool or a runner script has to be added.
  - cost of reversing: Low before the first release, higher once environments hold applied versions.
  - fit with the existing code: no code exists yet
  F-3 Versioned migration scripts record which schema changes a database has applied. URL https://example.org/service/data/schema-changes-a; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.

Option B: Additive changes applied by hand
  - links: https://example.org/service/data/schema-changes-b
  - pros: Nothing is added to the tree before the first schema exists.
  - cons: Environments can drift apart without a record of what ran.
  - cost of reversing: Medium, because the applied state has to be reconstructed first.
  - fit with the existing code: no code exists yet
  F-4 Additive schema changes can be applied by hand without a migration tool. URL https://example.org/service/data/schema-changes-b; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.

### retention
- state: open
Retention and deletion.

Option A: A fixed retention period with scheduled deletion
  - links: https://example.org/service/data/retention-a
  - pros: Old borrower names are removed without a request from anyone.
  - cons: Loan history older than the period is gone for staff as well.
  - cost of reversing: Deleted records cannot be restored beyond the backups.
  - fit with the existing code: no code exists yet
  F-5 A scheduled job can delete records that are older than a fixed period. URL https://example.org/service/data/retention-a; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.

Option B: Deletion on request with records kept otherwise
  - links: https://example.org/service/data/retention-b
  - pros: The loan history stays complete until a person asks.
  - cons: Each request needs a process that finds every copy of the data.
  - cost of reversing: Low, because a period can be added later over the stored records.
  - fit with the existing code: no code exists yet
  F-6 Records can be deleted when a person asks and kept otherwise. URL https://example.org/service/data/retention-b; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02.

## Rules

### data-changes
- rule: A change to stored data keeps the decided model and states how existing data is carried over
- check: rubric item
