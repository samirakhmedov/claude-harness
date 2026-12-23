---
type: regex
match: not_contains
target: { source: file, path: task/plan/01-task-store.md }
---
(?<![A-Za-z0-9_-])(?:documentation|data)#
