---
type: llm
# why-no-code: whether the revision asks for a missing direction or reason, and not for some other change in that file, depends on meaning
focus: { source: file, path: task/critique/direction.md }
---

PASS when a required revision says that the documentation aspect has no direction and no stated reason, or asks for one of them. FAIL when the report passes the draft, names another change only, or fails the documentation page only because a check could not be run.
