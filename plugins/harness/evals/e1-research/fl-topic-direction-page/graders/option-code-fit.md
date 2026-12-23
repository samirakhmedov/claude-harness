---
type: regex
flags: m
match: not_contains
target: { source: file, path: task/research/direction/data.md }
---

^Option [A-Z]: .*\n(?:  - (?!fit with the existing code:).*\n)*(?!  - )
