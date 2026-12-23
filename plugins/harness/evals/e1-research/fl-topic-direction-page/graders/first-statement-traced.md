---
type: regex
flags: m
target: { source: file, path: task/research/direction/data.md }
---

^## Direction\n+### [a-z0-9-]+\n+(?:- [a-z]+:.*\n)*?- (?:source: task\.md:[345]|proposal: yes)$
