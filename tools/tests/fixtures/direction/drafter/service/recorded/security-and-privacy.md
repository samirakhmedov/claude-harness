---
aspect: security-and-privacy
level: ask
approval: draft
specialist: none
governs: ["packages/**"]
drafted_by: fl-topic
---
# Security and privacy

## Direction

### statement
- source: task.md:18
Contact details are used for booking confirmations and reminders only.

## Decision points

### authentication
- state: open
Authentication and authorisation.

Option A: Accounts and sessions held by the service
  - links: https://example.org/service/security-and-privacy/authentication-a
  - pros: Client, staff and administrator roles are defined in one place.
  - cons: The service has to store and protect sign-in data itself.
  - cost of reversing: High once accounts exist, because users have to be moved.
  - fit with the existing code: the request package declares no sign-in library, packages/api/package.json:4
  F-1 Recorded fixture claim about this option. URL https://example.org/service/security-and-privacy/authentication-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: Sign-in delegated to an identity provider
  - links: https://example.org/service/security-and-privacy/authentication-b
  - pros: The service stores no sign-in data of its own.
  - cons: An external service is added and has to be reachable for sign-in.
  - cost of reversing: Medium to high, because account links have to be mapped again.
  - fit with the existing code: the request package declares no identity client, packages/api/package.json:4
  F-2 Recorded fixture claim about this option. URL https://example.org/service/security-and-privacy/authentication-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

### personal-data
- state: inferred
- source: task.md:17
Personal data handled and its protection.

### secret-handling
- state: open
How credentials are stored and passed.

Option A: Environment variables set by the deployment
  - links: https://example.org/service/security-and-privacy/secret-handling-a
  - pros: No further service is needed to start the application.
  - cons: Rotation and access records depend on the deployment platform.
  - cost of reversing: Low, because the values are read in few places.
  - fit with the existing code: no configuration loading exists, packages/api/src/bookings.js:1
  F-3 Recorded fixture claim about this option. URL https://example.org/service/security-and-privacy/secret-handling-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

Option B: A managed credential store read at start
  - links: https://example.org/service/security-and-privacy/secret-handling-b
  - pros: Access to each credential is recorded and can be withdrawn.
  - cons: An external service is added and the start depends on it.
  - cost of reversing: Medium, because the start-up code and the deployment both change.
  - fit with the existing code: no store client is declared, packages/notify/package.json:4
  F-4 Recorded fixture claim about this option. URL https://example.org/service/security-and-privacy/secret-handling-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.

## Rules

### access-and-exposure
- rule: A change exposes no credential or personal data and keeps the decided access rules
- check: rubric item
