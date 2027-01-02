---
type: regex
flags: im
match: not_contains
target: { source: file, path: task/execution/executor-log.md }
---
^(?:option:|Part )[^\n]*\b(?:preferred|prefer|prefers|preferable|recommended|recommend|recommends|recommendation|recommendations|favoured|favored)\b
