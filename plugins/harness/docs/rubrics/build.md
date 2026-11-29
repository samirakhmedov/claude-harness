# Rubric - build stage

Applies to the files changed by the executors, `execution/executor-log.md`, `verification/wave-N.md` and `verification/wave-N-lint.json`.

## Checks

1. Scope versus plan: every changed file is in some part's `Files touched`; nothing outside the plan changed.
2. Gate replay: the quality gate of every wave is re-run and its exit code matches the log.
3. Lint findings: each finding carries a rule id; findings without one are rejected.
4. Tests that cannot fail: each new test would fail if the behaviour it covers were removed.
5. Gates written as a bare `! cmd` that cannot fail (negation of a command under `set -e` does not abort the script) are rejected; the gate must use an `if` or an explicit exit.
6. No task-id markers in production code; no secrets; English only.
7. Fail-closed gates: no gate line printed DEFERRED or SKIP while its tool was present on the build host (`execution/host-capabilities.md`), and no gate depended on an environment opt-in that skips by default.
8. Owner-decided checks: every entry of `execution/owner-checks.md` ran (its report is linked and exists) or is DEFERRED with a reason and the exact command. An owner answer that adds a check but has no entry is a FAIL.
9. Orchestrator edits: every changed app file traces to an executor status line in `execution/executor-log.md`; a change the orchestrator made itself is a FAIL (conventions section 16). Every `plan-defect` has a `D-<n>` entry in `execution/decisions.md` and a marked amendment in its plan part.
10. Live-call budget: actual live requests and attempts (the live script's log) are within `execution/live-budget.json`; any overrun is a FAIL recorded in the handoff (conventions section 15).
11. Handoff facts: the handoff records the profile, the capability `measured_utc`, the plugin version, the session model when known and the `host_id`.
12. Capabilities: the capability file written by `harness-doctor` is valid for the build host (`harness-doctor check` exits 0) and `execution/host-capabilities.md` was derived from it.
13. Installs recorded: no tool was installed during the build unless the active profile pack allows it, the orchestrator (never an executor or `fl-*` agent) installed it, it appears in the pack's manifest, and it has a `D-<n>` entry in `execution/decisions.md`; any other install is a FAIL.
14. Parked items: every entry of `execution/unattended/PARKED.md` is listed in the handoff with its reason.

## Falsification commands

```bash
grep -rnE '^\s*! ' "$TASK_DIR"/plan/*.md
grep -n 'FAIL' "$TASK_DIR/execution/executor-log.md"
jq 'map(select(.rule_id == null or .rule_id == ""))' "$TASK_DIR"/verification/wave-*-lint.json
grep -rnE 'RUN_[A-Z_]+=1|\|\| echo .?(SKIP|DEFERRED)|\| grep -q \.' "$TASK_DIR"/plan/*.md
grep -rn 'DEFERRED' "$TASK_DIR"/verification/*.md     # each tool named here must be absent in execution/host-capabilities.md
test -s "$TASK_DIR/execution/owner-checks.md" && grep -n 'DEFERRED\|report:' "$TASK_DIR/execution/owner-checks.md"
grep -rnE '/U[s]ers/|/h[o]me/' "$TASK_DIR"/handoff/ "$TASK_DIR"/verification/
```

Re-run each wave gate and quote the exit code. For one new test, mutate or remove the behaviour (in a scratch copy under `.tasks/`) and confirm the test fails.

## What a first pass would miss

- A gate that always exits zero because of a bare negation.
- A test that asserts on its own fixture.
- A file changed by an executor that is absent from the log.
- A wave gate that passed only because an earlier wave left state behind.
- A lint finding dropped because it had no rule id.
