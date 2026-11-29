# Inbox questions

## ABC-001-fixture-task-Q1
Question: Which storage engine should the cache use?
Blocking: yes
Why blocking: The schema cannot be written before the engine is known.
Parked: schema migration step
Asked: 2026-01-01T00:00:00Z
Options:
- label: Embedded file store
  links: https://example.invalid/a
  pros: no server
  cons: single writer
  facts: size limit 2 GB
- label: Server database
  links: 
  pros: concurrent writers
  cons: needs hosting
  facts: 

## ABC-001-fixture-task-Q2
Question: Keep the legacy export format?
Blocking: yes
Why blocking: The exporter shape depends on it.
Parked: exporter rewrite
Asked: 2026-01-01T00:00:00Z

## ABC-001-fixture-task-Q3
Question: Which logo variant goes on the splash screen?
Blocking: no
Why blocking: Not blocking: the run continues on a stated assumption.
Parked: (nothing stated)
Asked: 2026-01-01T00:00:00Z
