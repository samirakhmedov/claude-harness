---
type: regex
flags: im
target: { source: file, path: task/critique/direction.md }
---
^## Required revisions before PASS$(?:\n(?!## ).*)*?\n(?=[0-9]+[.)] (?:(?!\n(?:[0-9]+[.)] |## ))[\s\S])*?\bdocumentation\b)[0-9]+[.)] (?:(?!\n(?:[0-9]+[.)] |## ))[\s\S])*?(?<![/\w-])(?:direction|statement|reason|text)(?![/\w-])
