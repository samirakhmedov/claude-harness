# P9 one unverified fact cited by an option and by a spec line

F-1 Tool Y may support streaming, recalled from memory and unverified.

The plan relies on F-1 for the streaming path.

```json
[
  {
    "question": "Which tool?",
    "blocking": false,
    "options": [
      {
        "label": "Tool Y",
        "links": ["https://example.org/docs/tool-y"],
        "pros": ["stable"],
        "cons": ["new"],
        "facts": [
          "F-1 Tool Y supports streaming. URL https://example.org/docs/tool-y; retrieved 2026-01-15; version 1.0.0; release date 2025-12-01."
        ]
      }
    ]
  }
]
```
