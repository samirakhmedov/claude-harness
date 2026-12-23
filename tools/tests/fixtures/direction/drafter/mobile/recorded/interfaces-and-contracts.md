---
aspect: interfaces-and-contracts
level: decide-and-report
approval: draft
specialist: none
governs: ["app/**", "core-storage/**"]
drafted_by: fl-topic
---
# Interfaces and contracts

## Direction

### statement
- proposal: yes
The storage module offers a Kotlin interface to the app module, and the app offers no public interface.

## Decision points

### interface-style
- state: open
Interfaces offered and their style.

### compatibility
- state: open
Versioning and compatibility.

### error-contract
- state: open
Errors returned to callers.

## Rules

### contract-compatibility
- rule: A changed interface keeps the compatibility promise of the page
- check: rubric item
