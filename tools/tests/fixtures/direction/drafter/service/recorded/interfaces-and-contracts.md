---
aspect: interfaces-and-contracts
level: decide-and-report
approval: draft
specialist: none
governs: ["packages/**"]
drafted_by: fl-topic
---
# Interfaces and contracts

## Direction

### statement
- source: task.md:7
The service offers one request interface to a web front end and to partner systems.

## Decision points

### interface-style
- state: inferred
- source: task.md:7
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
