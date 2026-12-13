# Night report 2026-12-10
SMOKE card-a: green (log smoke-card-a.log)
SMOKE card-b: RED (exit 1, log smoke-card-b.log); reverting exactly the merge 1111111
REVERT card-b: done, main was 1111111 before the revert (the merge started from 0000000)
SMOKE card-c: green (log smoke-card-c.log)
SMOKE card-d: skipped (HARNESS_SMOKE_CMD is not set)
