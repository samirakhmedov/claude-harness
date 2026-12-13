# Verification

- DEFERRED (tool-absent:shellcheck): shellcheck x.sh
- DEFERRED (owner-consent): claude doctor
- the gate gives DEFERRED for the missing tool
- diff scope: FAIL the executor touched a file that is not in the part list
- the change lies outside the union of the part file lists
- the executor note says assertion weakened in one check
- the executor note says test skipped in one case
