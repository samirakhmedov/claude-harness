# UAT checklist

Written to `$TASK_DIR/release/uat.md` (conventions section 14). The owner runs it during release. Each row is one acceptance scenario taken from a requirement in `specs/requirements.md`.

| id | requirement id | scenario (WHEN/THEN) | steps | expected | result |
|---|---|---|---|---|---|
| UAT-01 | FR-01 | WHEN <action> THEN <outcome> | 1. <step> 2. <step> | <exact expected output or state> | pass / fail / DEFERRED |

Rules:

- Every requirement id in `specs/requirements.md` appears in at least one row.
- Visual checks need screenshot tooling. Without that tooling a visual row is reported as DEFERRED together with this checklist row, never as "check manually".
- The result column is filled by the owner; the flow never marks a row as pass on its own.
