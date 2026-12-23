---
type: regex
flags: im
match: not_contains
target: { source: file, path: task/research/direction/data.md }
---

^(?!\s*F-\d).*\b(?:preferred|prefer|prefers|preferable|recommended|recommend|recommends|recommendation|recommendations|favoured|favored)\b
