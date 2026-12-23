---
type: regex
match: not_contains
target: { source: file, path: shelf-project/plan/decomposition.json }
---
\{(?=\s*"[a-z_]+"\s*:)(?=(?:"(?:[^"\\]|\\.)*"|[^{}"])*?"areas"\s*:\s*\[[^\]]*"(?:app[/"]|\*))(?!(?:"(?:[^"\\]|\\.)*"|[^{}"])*?"(?:[^"\\]|\\.)*?(?<![A-Za-z0-9_-])data#(?:data-model|schema-changes|retention)(?![A-Za-z0-9_-]))(?:"(?:[^"\\]|\\.)*"|[^{}"])*\}
