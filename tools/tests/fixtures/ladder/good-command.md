# Fixture command (valid)

Reads `research/spec.md`, the rubric `docs/rubrics/research.md` and `commands/build.md`.
State key `phases.research.status` and a bare `research.status` are not step ids.
Bare file names: spec.md, research.md, build.gradle and release.apk.
A pattern such as `research.topic.*` is not an id, a prefix such as `research.topic` is fine.
Real ids: `research.topic.stack`, `plan.planner` and a sentence-final id: the gate is plan.critique.

<!-- ladder-check: ignore -->
```
build.fake-example-id
```

Done.
