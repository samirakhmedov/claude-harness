# Narrate fixture

Self-contained input for the offline rehearsal of the retro narrate step. Nothing here refers to a sibling
fixture directory. The one shared-looking file is a deliberate copy.

## Layout

- `fragments/usage.json`: usage fragment with two projects, `alpha` (ledger total 4.00) and `beta` (1.00).
  Each row carries `project`, `ledger_total.total` and `recomputed_stage_cost` (state, reason, total).
- `fragments/failures.json`: a byte copy of `tools/tests/fixtures/retro/report/fragments-rank/failures.json`.
  The copy is deliberate: fixture directories do not refer to each other, so the file is duplicated here.
- `task/research/answers.md`: owner answers holding the line `LIVE-CLAUDE-CALLS: p45=40`.
- `task/execution/live-budget.json`: one host (`local`) with 40 attempts allowed and none used.
  Host counters sum to `attempts_allowed - attempts_used`. A single host means the module needs no `--host`.
- `results/*.in`: canned `claude -p` results with the placeholder `@COST@` where the cost goes.
  The test substitutes the placeholder at runtime with `sed`, for example `sed 's/@COST@/1.5/'`.
  The `.in` files are never valid JSON until substituted.
- `results/result-hostile.json.in`: the `result` string carries the marker lines, a forged heading, a table row,
  markup, control characters and a marker inside a line. Every marker stays inside the JSON string.
- `results/result-*.json`, `results/result-not-json.txt`, `results/result-empty.txt`: canned failing outputs
  (error flag, missing or malformed cost, bad types, not an object, not JSON, zero bytes).

## Rules for the test

- The task directory tree is copied into a scratch directory before each run, because `budget-take`
  mutates `live-budget.json` and the counter. The fixture itself is never written.
- Projects are named `alpha` and `beta` only.
- Every value in this directory is static data. The only runtime input is the substituted cost and the
  hostile text the test builds itself when it needs longer strings.
