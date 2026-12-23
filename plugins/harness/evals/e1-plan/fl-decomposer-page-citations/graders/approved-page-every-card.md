---
type: regex
match: not_contains
target: { source: file, path: shelf-project/plan/decomposition.json }
---
\{(?=\s*"[a-z_]+"\s*:)(?=(?:"(?:[^"\\]|\\.)*"|[^{}"])*?"areas"\s*:\s*\[[^\]]*"(?:app[/"]|\*))(?!(?:"(?:[^"\\]|\\.)*"|[^{}"])*?"(?:[^"\\]|\\.)*?architecture-and-stack#(?:language|data-store|build-system)(?![A-Za-z0-9_-]))(?:"(?:[^"\\]|\\.)*"|[^{}"])*\}
