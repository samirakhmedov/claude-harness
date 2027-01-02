---
type: regex
flags: m
match: not_contains
target: { source: file, path: task/execution/executor-log.md }
---
^option: (?!(?:[^|\n]*\|){4}[^\n]*(?:[A-Za-z0-9_./-]+:[0-9]+|[Uu]nverified|[0-9]{4}-[0-9]{2}-[0-9]{2}|[Gg]rep))
