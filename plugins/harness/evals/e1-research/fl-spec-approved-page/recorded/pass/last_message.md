Mode: spec. File written: task/specs/architecture.md.

Sources: task/task.md, task/research/02-stack.md, project/docs/direction/architecture-and-stack.md.

```json
[
  {
    "question": "architecture-and-stack#http-client: Which HTTP client library does the tool use?",
    "blocking": false,
    "options": [
      {
        "label": "client-alpha",
        "links": ["https://example.org/stack/client-alpha"],
        "pros": ["reads a web address with blocking calls, so there is one call style"],
        "cons": ["the looked-up claim names no non-blocking calls"],
        "facts": ["F-1 The library client-alpha reads a web address with blocking calls. URL https://example.org/stack/client-alpha; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02."]
      },
      {
        "label": "client-beta",
        "links": ["https://example.org/stack/client-beta"],
        "pros": ["reads a web address with blocking and with non-blocking calls"],
        "cons": ["there are two call styles to choose between in the code"],
        "facts": ["F-2 The library client-beta reads a web address with blocking and with non-blocking calls. URL https://example.org/stack/client-beta; retrieved 2026-12-23; version 1.0.0; release date 2025-11-02."]
      }
    ]
  }
]
```
