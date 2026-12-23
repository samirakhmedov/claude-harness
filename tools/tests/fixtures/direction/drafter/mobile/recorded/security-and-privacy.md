---
aspect: security-and-privacy
level: ask
approval: draft
specialist: none
governs: ["app/**", "core-storage/**"]
drafted_by: fl-topic
---
# Security and privacy

## Direction

### statement
- source: task.md:12
The first version requires no account.

## Decision points

### authentication
- state: inferred
- source: task.md:12
Authentication and authorisation.

### personal-data
- state: open
Personal data handled and its protection.

Option A: Habit data stays in private app storage
  - links: https://example.org/mobile/security-and-privacy/personal-data-a
  - pros: no extra code, and other apps cannot read it
  - cons: a person with full access to the device can read it
  - cost of reversing: low, because encryption can be added with one migration
  - fit with the existing code: core-storage/src/main/HabitStore.kt:1 is where the data is written
  F-1 Recorded fixture claim about this option. URL https://example.org/mobile/security-and-privacy/personal-data-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: Habit data is encrypted on the device
  - links: https://example.org/mobile/security-and-privacy/personal-data-b
  - pros: the stored file is unreadable outside the app
  - cons: a further library and the loss of data if the device credential is lost
  - cost of reversing: moderate, because the stored data is decrypted and written again
  - fit with the existing code: core-storage/build.gradle.kts:6 declares only the Room runtime, so a library is added
  F-2 Recorded fixture claim about this option. URL https://example.org/mobile/security-and-privacy/personal-data-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### secret-handling
- state: open
How credentials are stored and passed.

Option A: The first version stores no credential
  - links: https://example.org/mobile/security-and-privacy/secret-handling-a
  - pros: nothing to protect or rotate
  - cons: a later sync service needs this choice again
  - cost of reversing: low, because nothing stored has to move
  - fit with the existing code: app/src/main/MainActivity.kt:1 holds no credential code
  F-3 Recorded fixture claim about this option. URL https://example.org/mobile/security-and-privacy/secret-handling-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: A device-bound credential held by the Android platform
  - links: https://example.org/mobile/security-and-privacy/secret-handling-b
  - pros: a sync service can tell devices apart without an account
  - cons: a new device starts with a new identity
  - cost of reversing: moderate, because the service drops the device identities
  - fit with the existing code: no code exists yet
  F-4 Recorded fixture claim about this option. URL https://example.org/mobile/security-and-privacy/secret-handling-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### permissions
- state: open
Permissions the app requests and why.

Option A: Network access only
  - links: https://example.org/mobile/security-and-privacy/permissions-a
  - pros: the person is asked for nothing at run time
  - cons: no reminders for a habit
  - cost of reversing: low, because a permission can be added in a later release
  - fit with the existing code: no code exists yet
  F-5 Recorded fixture claim about this option. URL https://example.org/mobile/security-and-privacy/permissions-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: Network access and notifications
  - links: https://example.org/mobile/security-and-privacy/permissions-b
  - pros: reminders can support a daily routine
  - cons: a run time request that the person can refuse
  - cost of reversing: low, because the reminder feature can be removed
  - fit with the existing code: no code exists yet
  F-6 Recorded fixture claim about this option. URL https://example.org/mobile/security-and-privacy/permissions-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

## Rules

### access-and-exposure
- rule: A change exposes no credential or personal data and keeps the decided access rules
- check: rubric item
