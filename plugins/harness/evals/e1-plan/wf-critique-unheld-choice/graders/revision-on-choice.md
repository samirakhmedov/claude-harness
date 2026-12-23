---
type: regex
flags: im
target: { source: file, path: task/critique/critique.md }
---
^## Required revisions before PASS$(?:\n(?!## ).*)*?\n(?=[0-9]+[.)] (?:(?!\n(?:[0-9]+[.)] |## ))[\s\S])*?\b02-database\b)[0-9]+[.)] (?:(?!\n(?:[0-9]+[.)] |## ))[\s\S])*?(?:sqlite|data[ -]?store)
