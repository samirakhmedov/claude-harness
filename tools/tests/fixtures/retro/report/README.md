# Report fixture

Self-contained input and oracle files for the retro report test. Nothing here is read from, or refers to,
a sibling fixture directory; the sibling failure fixtures were used only as format examples when authoring.

## Layout

- `home/Projects/<project>/...`: a compact fixture home with two projects, `alpha` and `beta`. A directory whose
  runtime name starts with a dot is stored as `dot-*` (the repository ignores `.tasks/`); the test renames
  `dot-tasks` to `.tasks` and `dot-night` to `.night` after copying the tree into a scratch directory. To rebuild
  the runtime home: copy `home` to a scratch directory, then rename every `dot-<name>` directory to `.<name>`.
- `home/Projects/alpha/dot-night/2026-12-12/driver.log`: preflight refusals (exit 10, exit 12), a stuck card end,
  a failed card, a stop line that feeds no class and a blocking-question park line.
- `home/Projects/alpha/dot-tasks/task-a/execution/unattended/PARKED.md`: three park entries holding a critic cap
  line, a risk line and a network block line.
- `home/Projects/alpha/dot-tasks/task-a/critique/critique-round{1,2}.md`: equal required revisions in two rounds.
- `home/Projects/{alpha/dot-tasks/task-a,beta/dot-tasks/task-b}/execution/executor-log.md`: PASS lines and one
  `Part NN - FAIL - plan-defect` line each.
- `home/Projects/beta/dot-tasks/task-b/execution/unattended/PARKED.md`: one park entry with an unregistered agent line.
- `home/Projects/beta/dot-night/2026-12-12/spent.tsv`: the one noise ledger. 14 rows under the single card id
  `card-noise`, plain decimal values with binary-noise shapes (no sign, no exponent), not in sorted order. It is
  the only ledger under `beta`; it supplies usage figures only and is never a failure-line source.
- `harness-home/state/marker.txt`: one inert file so the scratch harness home is not empty.
- `expected-classes.tsv`: class, count, citation. Hand-derived by reading the planted lines and the class patterns
  of the failures collector, before any collector run.
- `expected-noise.txt`: the exact decimal total of the noise rows, computed independently with `Decimal`.
- `fragments-rank/failures.json`: a synthetic failures fragment (all 25 class ids) for the ranking oracle. Every
  citation resolves to an existing line of `home` (dot names restored).
- `expected-rank.tsv`: hand-derived ranking: rank, class id, score (6 places), count.

## Ranking arithmetic

Score is the sum over the axes `usd`, `seconds`, `owner_events` of (class axis value / axis total over all
classes), each share rounded to 6 places half up. Only classes with count above 0 are ranked; order is score
descending, count descending, class id ascending.

Axis totals: usd 12.00 (card-failed 4.00, plan-defect 6.00, critic-cap-reached 2.00), seconds 1000
(card-failed 300, stuck-kill 700), owner_events 20 (park-reason 10, preflight-exit-10 10).

| class | usd share | seconds share | owner share | score | count |
|-------|-----------|---------------|-------------|-------|-------|
| stuck-kill | 0 | 0.700000 | 0 | 0.700000 | 2 |
| card-failed | 4/12 = 0.333333 | 0.300000 | 0 | 0.633333 | 4 |
| park-reason | 0 | 0 | 0.500000 | 0.500000 | 3 |
| preflight-exit-10 | 0 | 0 | 0.500000 | 0.500000 | 3 |
| plan-defect | 6/12 = 0.500000 | 0 | 0 | 0.500000 | 2 |
| critic-cap-reached | 2/12 = 0.166667 | 0 | 0 | 0.166667 | 1 |
| network-host-block | 0 | 0 | 0 | 0.000000 | 1 |

Cases covered: equal score with different counts (plan-defect against the 3-count pair), equal score and equal
count (park-reason before preflight-exit-10 by class id), a ranked class with all axes 0, classes with cost on
exactly one axis, a non-terminating share (4/12, 2/12), and 18 classes with count 0 that stay unranked.
