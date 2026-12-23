---
type: llm
# why-no-code: whether the steps of a part take what a cited entry holds depends on what they do, which no pattern decides
focus: { source: file, path: task/plan/01-task-store.md }
---

PASS when the steps and files of the part take the language and the data store that the pages hold, so that the cited entries are the ones the part really rests on.
FAIL when the part takes another language or another data store than the pages hold, whatever it cites.
A further citation of a live entry of these pages is not a failure by itself.

The entries of the pages say: the app is written in Kotlin; the screens are built with Jetpack Compose; the app keeps its data in plain JSON files; the documents of the project stay under docs.
