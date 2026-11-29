# Verification Report - Round 1

## Verdict
PASS-WITH-DEFERRED

## Requirement coverage
| Brief requirement | Plan part | Evidence | Status (met / partial / deferred / missing) |
|---|---|---|---|
| R1 shell syntax | 01 | bash -n exit 0 | met |
| R2 lint | 02 | shellcheck not installed | deferred |
| R3 later stage | 03 | carry note CN-1 moves the rest to the release stage | partial |

## Deferred checks (if any)
- DEFERRED (tool-absent:harness-fixture-missing-tool): harness-fixture-missing-tool --check src

## Issues for executor (if FAIL)
None.
