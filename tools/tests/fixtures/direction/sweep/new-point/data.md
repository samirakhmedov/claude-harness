---
aspect: data
level: ask
approval: approved
specialist: none
governs: ["app/**"]
drafted_by: fl-topic
---
# Data

## Direction

### one-store
- source: brief.md:4
One store holds the data.

## Decision points

### retention
- state: open

Option A: keep forever
  - pros: no deletion code
  - cons: the store grows

Option B: one year
  - pros: a bounded store
  - cons: old lists are deleted

### export-format
- source: brief.md:6
- state: open

Option A: CSV
  - pros: opens in a spreadsheet
  - cons: no nesting

Option B: JSON
  - pros: keeps nesting
  - cons: no spreadsheet view
