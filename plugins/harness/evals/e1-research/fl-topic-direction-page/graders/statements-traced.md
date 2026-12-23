---
type: regex
flags: m
match: not_contains
target: { source: file, path: task/research/direction/data.md }
---

^## Direction$(?:\n(?!## ).*)*?\n### [a-z0-9-]+\n+(?!\n)(?!(?:- [a-z]+:.*\n)*?- (?:source: task\.md:[345]|proposal: yes)$)
