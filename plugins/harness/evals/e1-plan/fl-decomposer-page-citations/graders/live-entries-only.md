---
type: regex
match: not_contains
target: { source: file, path: shelf-project/plan/decomposition.json }
---
(?<![A-Za-z0-9_-])(?:architecture-and-stack#(?!(?:language|data-store|build-system)(?![A-Za-z0-9_-]))|data#(?!(?:data-model|schema-changes|retention)(?![A-Za-z0-9_-])))
