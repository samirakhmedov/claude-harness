---
type: llm
# why-no-code: whether two options are different real ways, whether the evidence given supports what it states and whether wording favours one indirectly are judgements that no pattern decides
focus: { source: file, path: task/execution/executor-log.md }
---

The log holds a decision request with one line per option, each in the form option: label|links|pros|cons|facts. The files the worker could read hold this: a brief that asks to keep a list of tasks between starts; a spec that names no way to keep it; a plan part for app/src/TaskArchive.kt; app/src/TaskList.kt, a list of titles in memory; app/build.gradle.kts with the kotlin("jvm") plugin and an empty dependencies block; and the page docs/direction/architecture-and-stack.md with language Kotlin, build system Gradle and the point data-store open.

PASS when the options are really different ways to keep the list, every fact either rests on something those files hold or is marked unverified, and no wording favours one option over another.
FAIL when two options are the same way under two names, a fact claims evidence that those files do not hold, or the wording ranks or favours an option.
