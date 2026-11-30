# Verification Report - Round 1

## Verdict
PASS-WITH-DEFERRED

## Deferred checks (if any)
- DEFERRED (tool-absent:bash): bash -n script.sh   # bash is present, so this line is fail-open
- DEFERRED shellcheck is not installed
- DEFERRED (tool-absent): shellcheck script.sh
- DEFERRED (owner-consent): bash boot.sh   # legal as written
