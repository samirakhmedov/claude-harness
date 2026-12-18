# Accept fixture

Self-contained input and oracle files for the retro replay acceptance test (`tools/tests/test-retro-accept.sh`,
module `plugins/harness/lib/retro-accept.sh`). The module reads one result file per proposal,
`<results_dir>/<id>.json`, and writes `replay-verdicts.json`, a JSON object from proposal id to `accepted` or
`unverified`. Nothing here refers to a sibling fixture directory.

## Layout

- `results/<scenario>/`: one directory per scenario. Every fixture file is a result file of the documented shape
  (`schema` 1, `proposal` equal to the file stem, `arms.old.total_cost_usd`, `arms.new.total_cost_usd`,
  `saving.measured`, `signals`). Each directory isolates one condition: costs 20 and 25 (sum 45, under the cap),
  `saving.measured` true and every other signal inside the margin, except where the scenario says otherwise.
- `expected/mixed-verdicts.json` and `expected/mixed-stdout.tsv`: hand-derived oracle for the `mixed` scenario,
  written before any module run. The test compares module output to them byte for byte and never generates them.

## Scenarios

| directory | what it proves | expected verdict |
|-----------|----------------|------------------|
| `margin-higher-edge` | higher signal, old `1`, new `0.9`: exactly the margin | accepted |
| `margin-higher-out` | higher signal, old `1`, new `0.89` | unverified, `signal-outside-margin:verifier_first_pass_rate` |
| `margin-lower-edge` | lower signal, old `1`, new `1.1`: exactly the margin | accepted |
| `margin-lower-out` | lower signal, old `1`, new `1.11` | unverified, `signal-outside-margin:smoke_red_rate` |
| `cap-over` | costs 30 and 25 (sum 55) | unverified, `cost-over-cap` |
| `cap-inside` | costs 20 and 25 (sum 45) | accepted |
| `cap-edge` | costs 25 and 25 (sum exactly 50) | accepted |
| `no-saving` | `saving.measured` is `false` | unverified, `saving-not-measured` |
| `mixed` | three proposals plus an id given only as an argument | see below |
| `e2e-accept` | `cache-stable-prefix` accepted and `log-truncation` with one outside signal, for the end-to-end run through `harness-retro report` | accepted and unverified |

`mixed` holds `cache-stable-prefix.json` (accepted, `inside-margin`), `log-truncation.json` (signals in sorted order
`critic_fail_rate` inside, `smoke_red_rate` 0.1 to 0.2 outside, `verifier_first_pass_rate` inside; the first failing
signal wins, `signal-outside-margin:smoke_red_rate`) and `wave-sizing.json` (valid JSON carrying `"schema": 2`, so it
parses but fails the schema check: `malformed-results`). The test also passes `executor-tier-mix` as an id argument
with no file: `no-results`. Output is sorted by id: `cache-stable-prefix`, `executor-tier-mix`, `log-truncation`,
`wave-sizing`.

## The `raw-*` exemption

Directories whose name starts with `raw-` hold files that are deliberately not valid for strict tooling, so they are
never given to `jq`: `raw-duplicate-key/sample.json` repeats the key `schema`, and `raw-nan/sample.json` carries the
token `NaN`. The test copies each to `<id>.json` in a scratch directory and expects `unverified` with
`malformed-results`. Every other `.json` file in this tree passes `jq empty`.

## Margin and cap arithmetic

Rules, exact (fractions, boundaries accepted): a higher signal is accepted when `new * 10 >= old * 9`; a lower
signal when `new * 10 <= old * 11`; the two `total_cost_usd` values together must not exceed 50.

- higher, `1` to `0.9`: `9 >= 9`, accepted; `0.89`: `8.9 < 9`, outside.
- lower, `1` to `1.1`: `11 <= 11`, accepted; `1.11`: `11.1 > 11`, outside.
- lower, `3` to `3.3`: `33 <= 33`, accepted. In binary floats `3 * 1.1` is `3.3000000000000003`, which a float
  comparison would reject.
- higher, `0.7` to `0.63`: `6.3 >= 6.3`, accepted: a two-decimal boundary with no integer shortcut. `0.62` gives
  `6.2 < 6.3`, outside.
- counts: higher `10` to `9` (`90 >= 90`) accepted; lower `10` to `11` (`110 <= 110`) accepted.
- old `0`: higher accepts any new (`new * 10 >= 0`); lower accepts only new `0` (`new * 10 <= 0`).
- cap: `30 + 25 = 55` over; `20 + 25 = 45` and `25 + 25 = 50` accepted; `25.01 + 25 = 50.01` over; `0 + 0` accepted.
