launch card card-one
BLOCKED card-p1: preflight refused stage plan (exit 10): the capability file is missing
BLOCKED card-p2: preflight refused stage build (exit 10): the capability file is stale
BLOCKED card-p3: preflight refused stage build (exit 12): an earlier stage step is not recorded
BLOCKED card-p4: preflight refused stage prepare (exit 1): getcwd failed CANARY-NOT-IN-OUTPUT
launch card card-one
cost of card card-one: 1.25 USD, run total 1.25
card card-one ended: exit 1, class failed, reason stuck
SMOKE card-one: RED (exit 1, log smoke-card-one.log); reverting exactly the merge aaaaaaa
REVERT card-one: done, main was aaaaaaa before the revert (the merge started from bbbbbbb)
FAILED card-one: the card ended without closing the task or recording a merge
STOPPED card-two: a STOP file ended the card
SMOKE card-two: RED (exit 1, log smoke-card-two.log); reverting exactly the merge ccccccc
REVERT card-two: FAILED, the owner must revert ccccccc by hand (rollback tag: night-start-x)
launch card card-two
cost of card card-two: 0.50 USD, run total 1.75
card card-two ended: exit 1, class failed, reason stage-timeout
FAILED card-two: the card ended done but recorded no merge
FAILED card-two: failed (result-linger), exit 1
FAILED card-three: the merge was refused by the owner
launch card card-r1
card card-r1 ended: exit 0, class ok, reason result-linger
launch card card-r2
card card-r2 ended: exit 0, class ok, reason result-linger
launch card card-r3
card card-r3 ended: exit 0, class ok, reason result-linger
launch card card-r4
card card-r4 ended: exit 0, class ok, reason result-linger
launch card card-r5
card card-r5 ended: exit 1, class failed, reason result-linger
launch card card-r6
card card-r6 ended: exit 1, class failed, reason result-linger
STOPPED card-u1: usage limit reached: the weekly limit was reached
STOPPED card-u2: authentication expired
BLOCKED card-q1: a blocking question went to the inbox; the run continues
BLOCKED card-q2: a blocking question went to the inbox; the run continues
STOP lane 1: another lane stopped the run: USD cap reached
STOP lane 2: another lane stopped the run: USD cap reached
STOP lane 3: another lane stopped the run: USD cap reached
