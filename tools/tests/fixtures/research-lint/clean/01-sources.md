# Sources

| URL | retrieved | version | release date |
|---|---|---|---|
| https://example.org/docs/tool | 2026-01-15 | 2.3.0 | 2025-11-02 |
| https://example.org/docs/policy | 2026-01-15 | n/a | n/a |
| unverified, recalled from memory | n/a | n/a | n/a |

F-1 Tool X ships a stable CLI. URL https://example.org/docs/tool; retrieved 2026-01-15; version 2.3.0; release date 2025-11-02.
F-2 The policy page lists three tiers. URL https://example.org/docs/policy; retrieved 2026-01-15; version n/a; release date n/a.
F-3 The verifier is one embedded Python block. plugins/harness/bin/harness-verify:36
F-4 Tool Y may support streaming, recalled from memory and unverified.
Open item: F-4 needs a source before it can support anything.

```text
F-9 Example inside a plain fence, never counted as a claim.
```

```json
[
  {
    "question": "Which tool?",
    "blocking": false,
    "options": [
      {
        "label": "Tool X",
        "links": ["https://example.org/docs/tool"],
        "pros": ["stable"],
        "cons": ["new"],
        "facts": [
          "Tool X ships a stable CLI. URL https://example.org/docs/tool; retrieved 2026-01-15; version 2.3.0; release date 2025-11-02.",
          "plugins/harness/bin/harness-verify:54 defines the usage text"
        ]
      }
    ]
  }
]
```
