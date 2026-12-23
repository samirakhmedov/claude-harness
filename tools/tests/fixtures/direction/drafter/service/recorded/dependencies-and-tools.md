---
aspect: dependencies-and-tools
level: decide-and-report
approval: draft
specialist: none
governs: ["packages/**"]
drafted_by: fl-topic
---
# Dependencies and tools

## Direction

### statement
- source: task.md:23
Reminders are sent through an external messaging provider.

## Decision points

### dependency-policy
- state: open
Which dependencies and tools may be added and from where.

### version-policy
- state: open
How versions are pinned and updated.

### messaging-provider
- state: open
- level: ask
- source: task.md:24
Messaging provider for reminders.

Option A: An email delivery service
  - links: https://example.org/service/dependencies-and-tools/messaging-provider-a
  - pros: Confirmations and reminders can carry the full appointment details.
  - cons: A reminder may be read late or be filtered as unwanted mail.
  - cost of reversing: Medium, because the sending code and the message texts change.
  - fit with the existing code: the reminder text is built in one function, packages/notify/src/reminders.js:1
  F-1 Recorded fixture claim about this option. URL https://example.org/service/dependencies-and-tools/messaging-provider-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: A text message gateway service
  - links: https://example.org/service/dependencies-and-tools/messaging-provider-b
  - pros: A reminder reaches a phone without a mail account.
  - cons: Each message has a cost and a short length.
  - cost of reversing: Medium, because the sending code and the stored contact format change.
  - fit with the existing code: the reminder text is built in one function, packages/notify/src/reminders.js:1
  F-2 Recorded fixture claim about this option. URL https://example.org/service/dependencies-and-tools/messaging-provider-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

## Rules

### dependency-rules
- rule: A new or updated dependency or tool meets the dependency policy
- check: rubric item
