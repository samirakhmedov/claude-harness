#!/usr/bin/env bash
# Tests for the acceptance module of the retro replay (plugins/harness/lib/retro-accept.sh): retro_accept reads one
# result file per proposal and writes replay-verdicts.json. The function is called directly, so the one embedded
# Python block runs in every case. Static fixtures live under fixtures/retro/accept; the long tail of malformed inputs
# is generated at runtime into scratch directories. Expected verdicts and reasons are derived by hand from the margin
# rule (higher: new*10 >= old*9, lower: new*10 <= old*11) and the cap (both costs together at most 50), never copied
# from the module. The end-to-end case feeds the verdict file to the real report entry.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

tool_missing=0
for tool in python3 jq shasum cmp; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

FX="$here/fixtures/retro/accept"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-accept.sh"
ENTRY="$PLUG_SRC/bin/harness-retro"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"
ID=cache-stable-prefix
NOW_A=1797069600 # 2026-12-12T10:00:00Z
DATE=2026-12-12

unset HARNESS_FAKE_NOW || true
export HOME="$work/home"
export HARNESS_HOME="$work/hh"
mkdir -p "$HOME" "$HARNESS_HOME/state" "$work/out" "$work/res" "$work/stubs" "$work/nopy"
printf 'inert\n' >"$HOME/marker.txt"
printf 'inert\n' >"$HARNESS_HOME/state/marker.txt"

# Offline proof: any network or model client found on PATH is a stub that records the call and fails.
export STUB_LOG="$work/stub.log"
: >"$STUB_LOG"
for stub in claude curl wget; do
  cat >"$work/stubs/$stub" <<'STUBEOF'
#!/bin/sh
echo "${0##*/} $*" >>"$STUB_LOG"
exit 99
STUBEOF
  chmod +x "$work/stubs/$stub"
done
printf '#!/bin/sh\nexit 97\n' >"$work/nopy/python3"
chmod +x "$work/nopy/python3"
PATH="$work/stubs:$PATH"
export PATH

# shellcheck source=/dev/null
. "$PLUG_SRC/lib/retro-common.sh"
# shellcheck source=/dev/null
. "$MODULE"

# ---------------------------------------------------------------- helpers

# snapshot <dir>: entry names plus a digest per regular file.
snapshot() {
  local f
  find "$1" | LC_ALL=C sort
  find "$1" -type f | LC_ALL=C sort | while IFS= read -r f; do
    shasum "$f"
  done
}

# run_accept <results_dir> <out_dir> [ids...]: runs retro_accept; captures stdout (file and variable), stderr and
# the return code. Assertions are made by the caller in the main shell.
run_accept() {
  ACC_RC=0
  retro_accept "$@" >"$work/acc.out" 2>"$work/acc.err" || ACC_RC=$?
  ACC_OUT="$(cat "$work/acc.out")"
  ACC_ERR="$(cat "$work/acc.err")"
}

# verdict_of <out_dir> <id>: the verdict of an id in the written file, or absent.
verdict_of() {
  jq -r --arg k "$2" '.[$k] // "absent"' "$1/replay-verdicts.json"
}

# reason_of <id>: the reason printed for an id on the stdout of the last run.
reason_of() {
  printf '%s\n' "$ACC_OUT" | awk -F'\t' -v id="$1" '$1 == id { print $3 }'
}

newdir() { mktemp -d "$work/res/d.XXXXXX"; }

# check <label> <results_dir> <id> <verdict> <reason>: one proposal through retro_accept into a fresh output
# directory; asserts the return code, the verdict file (exactly the one id), the verdict and the reason.
check() {
  local label="$1" rdir="$2" id="$3" want_v="$4" want_r="$5" out
  out="$(mktemp -d "$work/out/c.XXXXXX")"
  run_accept "$rdir" "$out" "$id"
  t_assert_eq 0 "$ACC_RC" "$label: returns 0: $ACC_ERR"
  t_assert_eq "[\"$id\"]" "$(jq -c 'keys' "$out/replay-verdicts.json")" "$label: the verdict file names exactly the id"
  t_assert_eq "$want_v" "$(verdict_of "$out" "$id")" "$label: verdict"
  t_assert_eq "$want_r" "$(reason_of "$id")" "$label: reason"
  t_assert_eq "$id	$want_v	$want_r" "$ACC_OUT" "$label: stdout line"
}

# JSON builders. Values are raw JSON tokens unless noted; callers quote strings with S.
S() { printf '"%s"' "$1"; }
arms() { printf '{"old":{"total_cost_usd":%s},"new":{"total_cost_usd":%s}}' "$1" "$2"; }
sig() { printf '"%s":{"direction":"%s","old":%s,"new":%s}' "$1" "$2" "$3" "$4"; }
sigs() {
  local IFS=,
  printf '{%s}' "$*"
}
mk_doc() { printf '{"schema":%s,"proposal":%s,"arms":%s,"saving":%s,"signals":%s}\n' "$@"; }
put() { printf '%s' "$3" >"$1/$2.json"; }

ARMS_OK="$(arms '"20.00"' '"25.00"')"
SAV_OK='{"measured":true}'
SIGS_OK="$(sigs "$(sig smoke_red_rate lower '"0.1000"' '"0.1000"')")"
PROP_OK="\"$ID\""

# case_doc <label> <verdict> <reason> <schema> <proposal> <arms> <saving> <signals>: one generated result file.
case_doc() {
  local label="$1" want_v="$2" want_r="$3" d
  d="$(newdir)"
  put "$d" "$ID" "$(mk_doc "$4" "$5" "$6" "$7" "$8")"
  check "$label" "$d" "$ID" "$want_v" "$want_r"
}

# margin <label> <signal> <direction> <old> <new> <verdict> <reason>: one signal against the otherwise accepted
# defaults; old and new are raw JSON tokens.
margin() {
  case_doc "$1" "$6" "$7" 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" "$(sigs "$(sig "$2" "$3" "$4" "$5")")"
}

# cost_case <label> <old> <new> <verdict> <reason>: cost tokens against the default signals.
cost_case() {
  case_doc "$1" "$4" "$5" 1 "$PROP_OK" "$(arms "$2" "$3")" "$SAV_OK" "$SIGS_OK"
}

snap_results_before="$(snapshot "$FX/results")"
snap_home_before="$(snapshot "$HOME")$(snapshot "$HARNESS_HOME")"

# ---------------------------------------------------------------- static fixtures

check "fixture margin-higher-edge" "$FX/results/margin-higher-edge" "$ID" accepted inside-margin
check "fixture margin-higher-out" "$FX/results/margin-higher-out" "$ID" unverified "signal-outside-margin:verifier_first_pass_rate"
check "fixture margin-lower-edge" "$FX/results/margin-lower-edge" "$ID" accepted inside-margin
check "fixture margin-lower-out" "$FX/results/margin-lower-out" "$ID" unverified "signal-outside-margin:smoke_red_rate"
check "fixture cap-over" "$FX/results/cap-over" "$ID" unverified cost-over-cap
check "fixture cap-inside" "$FX/results/cap-inside" "$ID" accepted inside-margin
check "fixture cap-edge" "$FX/results/cap-edge" "$ID" accepted inside-margin
check "fixture no-saving" "$FX/results/no-saving" "$ID" unverified saving-not-measured

# ---------------------------------------------------------------- margin boundaries (generated)

HI=verifier_first_pass_rate
margin "higher 1 to 0.9 (boundary)" "$HI" higher "$(S 1)" "$(S 0.9)" accepted inside-margin
margin "higher 1 to 0.89" "$HI" higher "$(S 1)" "$(S 0.89)" unverified "signal-outside-margin:$HI"
margin "lower 1 to 1.1 (boundary)" smoke_red_rate lower "$(S 1)" "$(S 1.1)" accepted inside-margin
margin "lower 1 to 1.11" smoke_red_rate lower "$(S 1)" "$(S 1.11)" unverified "signal-outside-margin:smoke_red_rate"
margin "lower 3 to 3.3 (exact arithmetic)" revert_rate lower "$(S 3)" "$(S 3.3)" accepted inside-margin
margin "lower 3 to 3.31" revert_rate lower "$(S 3)" "$(S 3.31)" unverified "signal-outside-margin:revert_rate"
margin "higher 0.7 to 0.63 (exact arithmetic)" "$HI" higher "$(S 0.7)" "$(S 0.63)" accepted inside-margin
margin "higher 0.7 to 0.62" "$HI" higher "$(S 0.7)" "$(S 0.62)" unverified "signal-outside-margin:$HI"
margin "higher count 10 to 9" "$HI" higher 10 9 accepted inside-margin
margin "higher count 10 to 8" "$HI" higher 10 8 unverified "signal-outside-margin:$HI"
margin "lower count 10 to 11" owner_found_defects lower 10 11 accepted inside-margin
margin "lower count 10 to 12" owner_found_defects lower 10 12 unverified "signal-outside-margin:owner_found_defects"
margin "higher old 0 new 0" "$HI" higher "$(S 0)" "$(S 0)" accepted inside-margin
margin "higher old 0 new 5" "$HI" higher "$(S 0)" "$(S 5)" accepted inside-margin
margin "lower old 0 new 0" deferred_count lower 0 0 accepted inside-margin
margin "lower old 0 new 1" deferred_count lower 0 1 unverified "signal-outside-margin:deferred_count"
margin "lower old 0 new 0.0001" rework_cards lower "$(S 0)" "$(S 0.0001)" unverified "signal-outside-margin:rework_cards"
margin "signal verifier_fail_round_rate" verifier_fail_round_rate lower "$(S 1)" "$(S 1.1)" accepted inside-margin
margin "signal critic_fail_rate" critic_fail_rate lower "$(S 1)" "$(S 1.2)" unverified "signal-outside-margin:critic_fail_rate"
margin "signal plan_defect_rate" plan_defect_rate lower "$(S 1)" "$(S 1.1)" accepted inside-margin

# ---------------------------------------------------------------- cap (generated)

cost_case "cap 25.01 + 25" "$(S 25.01)" "$(S 25)" unverified cost-over-cap
cost_case "cap 0 + 0" "$(S 0)" "$(S 0)" accepted inside-margin
cost_case "cap 50 + 0 (JSON integers)" 50 0 accepted inside-margin
cost_case "cap 50 + 1 (JSON integers)" 50 1 unverified cost-over-cap
cost_case "cap with JSON float tokens 20.5 + 29.5" 20.5 29.5 accepted inside-margin
cost_case "cap with JSON float tokens 20.5 + 29.51" 20.5 29.51 unverified cost-over-cap

# ---------------------------------------------------------------- fail closed: reading

check "results dir absent" "$work/res/no-such-dir" "$ID" unverified no-results
printf 'not a directory\n' >"$work/res/a-file"
check "results dir is a regular file" "$work/res/a-file" "$ID" unverified no-results
check "no file for the id" "$(newdir)" "$ID" unverified no-results
d="$(newdir)"
: >"$d/$ID.json"
check "empty file" "$d" "$ID" unverified malformed-results
d="$(newdir)"
put "$d" "$ID" '{"schema":'
check "invalid JSON" "$d" "$ID" unverified malformed-results
d="$(newdir)"
put "$d" "$ID" '[]'
check "top-level array" "$d" "$ID" unverified malformed-results
d="$(newdir)"
cp "$FX/results/raw-duplicate-key/sample.json" "$d/$ID.json"
check "duplicate key" "$d" "$ID" unverified malformed-results
d="$(newdir)"
cp "$FX/results/raw-nan/sample.json" "$d/$ID.json"
check "NaN token" "$d" "$ID" unverified malformed-results
d="$(newdir)"
head -c 1100000 /dev/zero | tr '\0' ' ' >"$d/$ID.json"
check "file above 1 MiB" "$d" "$ID" unverified unreadable-results
d="$(newdir)"
mkdir "$work/res/target-dir"
put "$work/res/target-dir" "$ID" "$(mk_doc 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" "$SIGS_OK")"
ln -s "$work/res/target-dir/$ID.json" "$d/$ID.json"
check "symlinked result file" "$d" "$ID" unverified unreadable-results

# ---------------------------------------------------------------- fail closed: schema and identity

case_doc 'schema "1"' unverified malformed-results '"1"' "$PROP_OK" "$ARMS_OK" "$SAV_OK" "$SIGS_OK"
case_doc "schema 2" unverified malformed-results 2 "$PROP_OK" "$ARMS_OK" "$SAV_OK" "$SIGS_OK"
case_doc "schema true" unverified malformed-results true "$PROP_OK" "$ARMS_OK" "$SAV_OK" "$SIGS_OK"
case_doc "proposal differs from the file name" unverified malformed-results 1 '"wave-sizing"' "$ARMS_OK" "$SAV_OK" "$SIGS_OK"
case_doc "proposal is not a string" unverified malformed-results 1 7 "$ARMS_OK" "$SAV_OK" "$SIGS_OK"

# ---------------------------------------------------------------- fail closed: saving

case_doc "saving.measured false" unverified saving-not-measured 1 "$PROP_OK" "$ARMS_OK" '{"measured":false}' "$SIGS_OK"
case_doc "saving.measured absent" unverified saving-not-measured 1 "$PROP_OK" "$ARMS_OK" '{"metric":"total_cost_usd"}' "$SIGS_OK"
case_doc 'saving.measured "true"' unverified saving-not-measured 1 "$PROP_OK" "$ARMS_OK" '{"measured":"true"}' "$SIGS_OK"
case_doc "saving.measured 1" unverified saving-not-measured 1 "$PROP_OK" "$ARMS_OK" '{"measured":1}' "$SIGS_OK"
d="$(newdir)"
put "$d" "$ID" "$(printf '{"schema":1,"proposal":"%s","arms":%s,"signals":%s}\n' "$ID" "$ARMS_OK" "$SIGS_OK")"
check "saving absent" "$d" "$ID" unverified saving-not-measured

# ---------------------------------------------------------------- fail closed: costs

cost_case "arm cost missing" '"20.00"' null unverified missing-cost
case_doc "arm new has no total_cost_usd" unverified missing-cost 1 "$PROP_OK" '{"old":{"total_cost_usd":"20.00"},"new":{}}' "$SAV_OK" "$SIGS_OK"
case_doc "arm old absent" unverified missing-cost 1 "$PROP_OK" '{"new":{"total_cost_usd":"20.00"}}' "$SAV_OK" "$SIGS_OK"
cost_case "cost negative integer" -1 '"25"' unverified missing-cost
cost_case "cost negative string" '"-1"' '"25"' unverified missing-cost
cost_case 'cost "1e2"' '"1e2"' '"25"' unverified missing-cost
cost_case "cost JSON float 1e2" 1e2 '"25"' unverified missing-cost
cost_case 'cost "0.9\n" (trailing newline)' '"0.9\n"' '"25"' unverified missing-cost
cost_case 'cost "1/2"' '"1/2"' '"25"' unverified missing-cost
cost_case "cost boolean" true '"25"' unverified missing-cost
cost_case "cost empty string" '""' '"25"' unverified missing-cost
case_doc "arms as an array" unverified missing-cost 1 "$PROP_OK" '[]' "$SAV_OK" "$SIGS_OK"
case_doc "arm old is a number" unverified missing-cost 1 "$PROP_OK" '{"old":5,"new":{"total_cost_usd":"1"}}' "$SAV_OK" "$SIGS_OK"

# ---------------------------------------------------------------- fail closed: signals

case_doc "signals empty object" unverified no-signals 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" '{}'
d="$(newdir)"
put "$d" "$ID" "$(printf '{"schema":1,"proposal":"%s","arms":%s,"saving":%s}\n' "$ID" "$ARMS_OK" "$SAV_OK")"
check "signals absent" "$d" "$ID" unverified no-signals
case_doc "signals is an array" unverified no-signals 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" '[]'
case_doc "unknown signal id" unverified "unknown-signal:made_up_rate" 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" \
  "$(sigs "$(sig made_up_rate lower '"1"' '"1"')")"
case_doc "signal id outside the allowed shape" unverified malformed-results 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" \
  "$(sigs "$(sig 'Bad Signal' lower '"1"' '"1"')")"
case_doc "direction mismatch on a higher signal" unverified malformed-results 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" \
  "$(sigs "$(sig "$HI" lower '"1"' '"1"')")"
case_doc "direction mismatch on a lower signal" unverified malformed-results 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" \
  "$(sigs "$(sig smoke_red_rate higher '"1"' '"1"')")"
case_doc "unknown direction word" unverified malformed-results 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" \
  "$(sigs "$(sig smoke_red_rate up '"1"' '"1"')")"
case_doc "signal entry is not an object" unverified malformed-results 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" '{"smoke_red_rate":"1"}'
case_doc "signal value missing" unverified malformed-results 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" \
  '{"smoke_red_rate":{"direction":"lower","old":"1"}}'
margin "signal value not a decimal" smoke_red_rate lower '"abc"' '"1"' unverified malformed-results
margin 'signal value "1e2"' smoke_red_rate lower '"1"' '"1e2"' unverified malformed-results
margin "signal value negative" smoke_red_rate lower '"1"' -1 unverified malformed-results
margin "signal value boolean" smoke_red_rate lower '"1"' true unverified malformed-results
case_doc "one outside signal among inside ones" unverified "signal-outside-margin:smoke_red_rate" 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" \
  "$(sigs "$(sig critic_fail_rate lower '"0.2"' '"0.2"')" "$(sig smoke_red_rate lower '"0.1"' '"0.12"')" "$(sig "$HI" higher '"0.8"' '"0.8"')")"
case_doc "two outside signals: the first in sorted order is named" unverified "signal-outside-margin:critic_fail_rate" 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" \
  "$(sigs "$(sig rework_cards lower 1 5)" "$(sig critic_fail_rate lower 1 5)")"

# ---------------------------------------------------------------- check order

case_doc "order: saving-not-measured before missing-cost" unverified saving-not-measured 1 "$PROP_OK" '{}' '{"measured":false}' "$SIGS_OK"
case_doc "order: missing-cost before no-signals" unverified missing-cost 1 "$PROP_OK" '{}' "$SAV_OK" '{}'
case_doc "order: signal-outside-margin before cost-over-cap" unverified "signal-outside-margin:smoke_red_rate" 1 "$PROP_OK" "$(arms '"40"' '"40"')" "$SAV_OK" \
  "$(sigs "$(sig smoke_red_rate lower '"1"' '"2"')")"
case_doc "order: malformed schema before saving-not-measured" unverified malformed-results 2 "$PROP_OK" "$ARMS_OK" '{"measured":false}' "$SIGS_OK"

# ---------------------------------------------------------------- secret rule

sec="sec""rets"
sdir="$work/$sec"
mkdir -p "$sdir"
cp "$FX/results/e2e-accept/cache-stable-prefix.json" "$sdir/$ID.json"
cp "$FX/results/e2e-accept/cache-stable-prefix.json" "$sdir/canary-name.json"
t_assert_eq present "$([ -f "$sdir/canary-name.json" ] && echo present || echo absent)" "secret rule: negative control: the canary file exists in the input directory"
t_assert_contains "$(ls "$sdir")" "canary-name.json" "secret rule: negative control: the canary name is listed in the input directory"
out="$(mktemp -d "$work/out/s.XXXXXX")"
run_accept "$sdir" "$out"
t_assert_eq 0 "$ACC_RC" "secret rule (a): returns 0: $ACC_ERR"
t_assert_eq '{}' "$(cat "$out/replay-verdicts.json")" "secret rule (a): the verdict file is exactly {}"
printf '{}\n' >"$work/empty-verdicts.json"
t_assert_exit 0 cmp "$out/replay-verdicts.json" "$work/empty-verdicts.json"
t_assert_eq "" "$ACC_OUT" "secret rule (a): stdout is empty"
t_assert_not_contains "$ACC_OUT$ACC_ERR$(cat "$out/replay-verdicts.json")" "canary-name" "secret rule (a): the canary stem appears nowhere"
out="$(mktemp -d "$work/out/s.XXXXXX")"
run_accept "$sdir" "$out" "$ID"
t_assert_eq 0 "$ACC_RC" "secret rule (b): returns 0: $ACC_ERR"
t_assert_eq unverified "$(verdict_of "$out" "$ID")" "secret rule (b): the verdict is unverified"
t_assert_eq unreadable-results "$(reason_of "$ID")" "secret rule (b): the reason is unreadable-results"
t_assert_eq '["cache-stable-prefix"]' "$(jq -c 'keys' "$out/replay-verdicts.json")" "secret rule (b): only the given id is written"
t_assert_not_contains "$ACC_OUT$ACC_ERR$(cat "$out/replay-verdicts.json")" "canary-name" "secret rule (c): the canary stem appears nowhere"

# ---------------------------------------------------------------- batch, determinism and output rules

mixed_out="$work/out/mixed"
mkdir -p "$mixed_out"
run_accept "$FX/results/mixed" "$mixed_out" executor-tier-mix
t_assert_eq 0 "$ACC_RC" "mixed: returns 0: $ACC_ERR"
t_assert_exit 0 cmp "$mixed_out/replay-verdicts.json" "$FX/expected/mixed-verdicts.json"
t_assert_exit 0 cmp "$work/acc.out" "$FX/expected/mixed-stdout.tsv"
cp "$work/acc.out" "$work/mixed-run1.out"
mixed_out2="$work/out/mixed2"
mkdir -p "$mixed_out2"
run_accept "$FX/results/mixed" "$mixed_out2" executor-tier-mix
t_assert_exit 0 cmp "$mixed_out/replay-verdicts.json" "$mixed_out2/replay-verdicts.json"
t_assert_exit 0 cmp "$work/mixed-run1.out" "$work/acc.out"
# the argument order does not matter and a repeated id is written once
mixed_out3="$work/out/mixed3"
mkdir -p "$mixed_out3"
run_accept "$FX/results/mixed" "$mixed_out3" wave-sizing executor-tier-mix wave-sizing
t_assert_exit 0 cmp "$mixed_out/replay-verdicts.json" "$mixed_out3/replay-verdicts.json"
t_assert_exit 0 cmp "$work/mixed-run1.out" "$work/acc.out"

# a batch with a broken file next to an accepted one
d="$(newdir)"
put "$d" "$ID" "$(mk_doc 1 "$PROP_OK" "$ARMS_OK" "$SAV_OK" "$SIGS_OK")"
put "$d" log-truncation "$(mk_doc 1 '"log-truncation"' '[]' "$SAV_OK" "$SIGS_OK")"
out="$(mktemp -d "$work/out/b.XXXXXX")"
run_accept "$d" "$out"
t_assert_eq 0 "$ACC_RC" "batch with a broken file: returns 0: $ACC_ERR"
t_assert_eq accepted "$(verdict_of "$out" "$ID")" "batch with a broken file: the good proposal is accepted"
t_assert_eq unverified "$(verdict_of "$out" log-truncation)" "batch with a broken file: the broken proposal is unverified"
t_assert_eq missing-cost "$(reason_of log-truncation)" "batch with a broken file: the broken proposal reason"
t_assert_eq inside-margin "$(reason_of "$ID")" "batch with a broken file: the good proposal reason"

# a stale verdict file is replaced and nothing else is left in the output directory
out="$work/out/stale"
mkdir -p "$out"
printf '{"stale":"accepted"}\n' >"$out/replay-verdicts.json"
run_accept "$FX/results/mixed" "$out" executor-tier-mix
t_assert_eq 0 "$ACC_RC" "stale file: returns 0: $ACC_ERR"
t_assert_exit 0 cmp "$out/replay-verdicts.json" "$FX/expected/mixed-verdicts.json"
t_assert_eq replay-verdicts.json "$(ls -A "$out")" "stale file: the output directory holds only replay-verdicts.json"

# an empty results directory without ids writes an empty object
out="$(mktemp -d "$work/out/e.XXXXXX")"
run_accept "$(newdir)" "$out"
t_assert_eq 0 "$ACC_RC" "empty results directory: returns 0: $ACC_ERR"
t_assert_eq '{}' "$(cat "$out/replay-verdicts.json")" "empty results directory: the verdict file is {}"
t_assert_eq "" "$ACC_OUT" "empty results directory: stdout is empty"

# usage errors return 1 and write nothing
run_accept "$FX/results/mixed" "$work/out/not-created"
t_assert_eq 1 "$ACC_RC" "missing output directory: returns 1"
t_assert_eq absent "$([ -e "$work/out/not-created" ] && echo present || echo absent)" "missing output directory: nothing is created"
t_assert_eq "" "$ACC_OUT" "missing output directory: stdout is empty"
out="$(mktemp -d "$work/out/u.XXXXXX")"
run_accept "$FX/results/mixed" "$out" Bad_Id
t_assert_eq 1 "$ACC_RC" "bad id argument: returns 1"
t_assert_eq "" "$(ls -A "$out")" "bad id argument: nothing is written"
t_assert_eq "" "$ACC_OUT" "bad id argument: stdout is empty"
run_accept "$FX/results/mixed" "$out" "$ID" Bad_Id
t_assert_eq 1 "$ACC_RC" "good id next to a bad id: returns 1"
t_assert_eq "" "$(ls -A "$out")" "good id next to a bad id: nothing is written"
run_accept "$FX/results/mixed"
t_assert_eq 1 "$ACC_RC" "one argument: returns 1"
t_assert_eq "" "$ACC_OUT" "one argument: stdout is empty"
run_accept
t_assert_eq 1 "$ACC_RC" "no arguments: returns 1"
printf 'plain file\n' >"$work/out/plain-file"
run_accept "$FX/results/mixed" "$work/out/plain-file"
t_assert_eq 1 "$ACC_RC" "output path is a regular file: returns 1"
t_assert_eq "plain file" "$(cat "$work/out/plain-file")" "output path is a regular file: the file is untouched"

# ---------------------------------------------------------------- the embedded Python block is what runs

t_assert_eq function "$(type -t retro_accept)" "retro_accept is a shell function"
t_assert_eq 1 "$(grep -c "<<'PYEOF'" "$MODULE")" "the module holds exactly one embedded Python block"
out="$(mktemp -d "$work/out/n.XXXXXX")"
nopy_rc=0
(
  PATH="$work/nopy:$PATH"
  retro_accept "$FX/results/cap-inside" "$out" "$ID" >/dev/null 2>&1
) || nopy_rc=$?
t_assert_eq nonzero "$([ "$nopy_rc" -ne 0 ] && echo nonzero || echo zero)" "negative control: with python3 replaced by a failing stub retro_accept fails"
t_assert_eq "" "$(ls -A "$out")" "negative control: without Python no verdict file is written"
out="$(mktemp -d "$work/out/n.XXXXXX")"
run_accept "$FX/results/cap-inside" "$out" "$ID"
t_assert_eq '{"cache-stable-prefix":"accepted"}' "$(cat "$out/replay-verdicts.json")" "verdict file bytes: compact JSON written by the Python block"

# ---------------------------------------------------------------- end to end through the report

frag="$work/e2e/frag"
mkdir -p "$frag"
printf '%s\n' '{"schema":1,"prefix_misses":{"state":"ok","overall":{"cold_first":1,"breaks":0}},"large_outputs":{"state":"ok","overall":{"large":2,"large_chars":3000,"results":10},"threshold_chars":1000}}' >"$frag/efficiency.json"
run_accept "$FX/results/e2e-accept" "$frag" cache-stable-prefix log-truncation
t_assert_eq 0 "$ACC_RC" "end to end: retro_accept returns 0: $ACC_ERR"
t_assert_eq "cache-stable-prefix	accepted	inside-margin
log-truncation	unverified	signal-outside-margin:smoke_red_rate" "$ACC_OUT" "end to end: stdout lines"

# run_report <fragments_dir> <home_dir>: runs the real entry; metrics land under the given data directory.
run_report() {
  RP_RC=0
  mkdir -p "$2/home" "$2/hh"
  h_timeout 60 env HOME="$2/home" HARNESS_HOME="$2/hh" HARNESS_FAKE_NOW="$NOW_A" \
    "$BASH_BIN" "$ENTRY" report --fragments "$1" >"$work/rp.out" 2>"$work/rp.err" </dev/null || RP_RC=$?
  RP_ERR="$(cat "$work/rp.err")"
  RP_METRICS="$2/hh/retro/$DATE/retro-metrics.json"
}
status_of() {
  jq -r --arg k "$2" '[.recommendations[] | select(.id == $k) | .status] | join(",")' "$1"
}

run_report "$frag" "$work/e2e/run1"
t_assert_eq 0 "$RP_RC" "end to end: report exits 0: $RP_ERR"
t_assert_exit 0 jq empty "$RP_METRICS"
t_assert_eq "cache-stable-prefix log-truncation" "$(jq -r '[.recommendations[].id] | join(" ")' "$RP_METRICS")" "end to end: the firing rules"
t_assert_eq accepted "$(status_of "$RP_METRICS" cache-stable-prefix)" "end to end: cache-stable-prefix follows the accepted verdict"
t_assert_eq unverified "$(status_of "$RP_METRICS" log-truncation)" "end to end: log-truncation follows the unverified verdict"

frag2="$work/e2e/frag2"
mkdir -p "$frag2"
cp "$frag/efficiency.json" "$frag2/efficiency.json"
run_accept "$work/res/no-such-dir" "$frag2" cache-stable-prefix log-truncation
t_assert_eq 0 "$ACC_RC" "end to end, no results: retro_accept returns 0: $ACC_ERR"
t_assert_eq '{"cache-stable-prefix":"unverified","log-truncation":"unverified"}' "$(cat "$frag2/replay-verdicts.json")" "end to end, no results: both verdicts are unverified"
run_report "$frag2" "$work/e2e/run2"
t_assert_eq 0 "$RP_RC" "end to end, no results: report exits 0: $RP_ERR"
t_assert_eq unverified "$(status_of "$RP_METRICS" cache-stable-prefix)" "end to end, no results: cache-stable-prefix is unverified"
t_assert_eq unverified "$(status_of "$RP_METRICS" log-truncation)" "end to end, no results: log-truncation is unverified"

# ---------------------------------------------------------------- read-only and offline

t_assert_eq "$snap_results_before" "$(snapshot "$FX/results")" "the fixture results tree is byte-identical after all runs"
snap_probe="$work/probe-copy"
cp -R "$FX/results" "$snap_probe"
snap_probe_before="$(snapshot "$snap_probe")"
printf 'x\n' >"$snap_probe/planted.txt"
if [ "$(snapshot "$snap_probe")" != "$snap_probe_before" ]; then
  t_assert_eq ok ok "negative control: the snapshot sees a planted file"
else
  t_assert_eq changed same "negative control: the snapshot sees a planted file"
fi
t_assert_eq "$snap_home_before" "$(snapshot "$HOME")$(snapshot "$HARNESS_HOME")" "the scratch HOME and HARNESS_HOME are untouched by retro_accept"
t_assert_eq 0 "$(wc -c <"$STUB_LOG" | tr -d ' ')" "no network or model client was called"
probe_rc=0
STUB_LOG="$work/stub-control.log" curl probe-call >/dev/null 2>&1 || probe_rc=$?
t_assert_eq 99 "$probe_rc" "negative control: the curl stub exits 99"
t_assert_contains "$(cat "$work/stub-control.log")" "probe-call" "negative control: the stub records a call"
if grep -qE '(curl|wget|claude|socket|urllib|http)' "$MODULE"; then
  t_assert_eq clean hit "the module names no network or model client"
else
  t_assert_eq clean clean "the module names no network or model client"
fi

t_summary
