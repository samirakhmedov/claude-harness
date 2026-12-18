#!/usr/bin/env bash
# Tests for the narrate module of plugins/harness/bin/harness-retro (plugins/harness/lib/retro-narrate.sh).
set -euo pipefail

# The real entry runs from a scratch copy of the plugin tree that holds the real entry and every real library
# file (copied by glob), so every embedded Python block of the module is executed by the runs below. Nothing
# reaches a network or a model:
#   - claude is a PATH stub written at runtime; it logs its argv, reads the prompt, and prints a canned result
#     chosen from the fixture templates (the placeholder for the cost is replaced with sed);
#   - harness-verify in the scratch tree is a logging shim that appends the budget-take call to the stub log
#     and then execs the real tool, so the order and the arguments of every metered call are observable;
#   - the clock is HARNESS_FAKE_NOW; HOME and HARNESS_HOME are scratch directories; the task directory
#     (the budget tree that budget-take mutates) is a fresh copy of the fixture for every world.
# Expected values come from the interface contract and from hand-derived numbers (the fixture rows, the cap of
# 3 USD, the per-call costs set by the test), never from running the module.
#
# Each mode of the module's Python code has a run that cannot pass without it:
#   plan   (project list, marker validation): every T1 run; T7 (marker cases); T5b (metrics cases)
#   cap    (the cap decision): the T1 boundary cases and the pre-seeded ledger case
#   prompt (the prompt files): the stub reads the step: and project: lines; the T1 stub log and prompt checks
#   accept (result validation, ledger rows, sanitised text): T1 ledger and section checks, T5, T6
#   apply  (the marked section and the trailing newline): T1 section equality and the last-line check
# The test holds no Python block of its own; the module test hook count is checked by T10.

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"

FX="$here/fixtures/retro/narrate"
PLUG_SRC="$repo_root/plugins/harness"
MODULE="$PLUG_SRC/lib/retro-narrate.sh"
ENTRY="$PLUG_SRC/bin/harness-retro"
REAL_VERIFY="$PLUG_SRC/bin/harness-verify"
SELF="$here/test-retro-narrate.sh"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"

tool_missing=0
for tool in python3 git shasum jq cmp; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    tool_missing=1
  fi
done
if [ "$tool_missing" -ne 0 ]; then exit 1; fi

unset HARNESS_FAKE_NOW HARNESS_RETRO_XCODE_ROOT HARNESS_RETRO_PRICES HARNESS_RETRO_TASK_DIR PYTHONHASHSEED || true
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid

NOW_A=1797069600 # 2026-12-12T10:00:00Z
NOW_ISO=2026-12-12T10:00:00Z
DATE=2026-12-12
MARK_B='<!-- retro:narrative:begin -->'
MARK_E='<!-- retro:narrative:end -->'
CAPPED='Narrative capped: the cumulative total_cost_usd of this project reached the cap of 3 USD; no further model call was made for it.'
NO_ROWS='No project rows in retro-metrics.json; no model call was made.'
LEDGER_HEAD="$(printf 'time\tproject\ttotal_cost_usd')"
LIMIT=16777216

# ---------------------------------------------------------------- helpers

write_prices() {
  printf '%s\n' '{"schema":1,"retrieved":"2026-12-11","unit":"usd-per-million-tokens","models":{"claude-sonnet-4-5":{"input":"2","output":"10","cache_read":"0.5","cache_write":"4"},"claude-haiku-4-5":{"input":"1","output":"5","cache_read":"0.1","cache_write":"1.25"}}}' >"$1"
}

# write_claude_stub <file>: the claude stand-in. It logs its argv (an empty argument prints as two quotes),
# stores the prompt, counts calls per project, and prints the canned output prepared by the test.
write_claude_stub() {
  cat >"$1" <<'STUBEOF'
#!/bin/sh
line=claude
for a in "$@"; do
  if [ -z "$a" ]; then a="''"; fi
  line="$line $a"
done
printf '%s\n' "$line" >>"$STUB_LOG"
in="$(cat)"
step="$(printf '%s\n' "$in" | sed -n '1s/^step: //p')"
project="$(printf '%s\n' "$in" | sed -n '2s/^project: //p')"
printf '%s\n' "$step" >>"$STUB_DIR/calls.$project"
printf '%s\n' "$in" >"$STUB_DIR/prompt.$project.$step"
code=0
if [ -f "$STUB_DIR/exit" ]; then code="$(cat "$STUB_DIR/exit")"; fi
if [ -f "$STUB_DIR/out.$project.$step" ]; then
  cat "$STUB_DIR/out.$project.$step"
elif [ -f "$STUB_DIR/out.$step" ]; then
  cat "$STUB_DIR/out.$step"
else
  echo "stub: no output prepared for [$project] [$step]" >&2
  exit 97
fi
exit "$code"
STUBEOF
  chmod +x "$1"
}

# write_verify_shim <file>: logs the budget-take call, then execs the real tool by absolute path.
write_verify_shim() {
  cat >"$1" <<'SHIMEOF'
#!/bin/sh
args="$*"
printf 'budget-take %s\n' "${args#budget-take }" >>"$STUB_LOG"
exec "@REAL@" "$@"
SHIMEOF
  sed "s|@REAL@|$REAL_VERIFY|" "$1" >"$1.new"
  mv "$1.new" "$1"
  chmod +x "$1"
}

# make_plugin <dir>: scratch plugin tree with the real entry and every real library file (by glob),
# plus the logging shim in place of harness-verify.
make_plugin() {
  local d="$1" f
  mkdir -p "$d/bin" "$d/lib"
  cp "$ENTRY" "$d/bin/harness-retro"
  for f in "$PLUG_SRC"/lib/*.sh; do
    if [ -f "$f" ]; then cp "$f" "$d/lib/${f##*/}"; fi
  done
  chmod +x "$d/bin/harness-retro"
  write_verify_shim "$d/bin/harness-verify"
}

STUBS="$work/stubs"
mkdir -p "$STUBS" "$work/keep" "$work/w"
write_claude_stub "$STUBS/claude"
PLUG="$work/plug"
make_plugin "$PLUG"
RUN_PATH="$STUBS:$PATH"
T0="$work/keep/t0"

T_HOME=""
T_HH=""
PRICES=""
TASK=""
STUB_DIR=""
STUB_LOG=""
NARRATE_TASK=""
RR_RC=0
RR_OUT=""
RR_ERR=""
RR_SKIP=0

outd() { printf '%s\n' "$T_HH/retro/$DATE"; }

# new_world <tag> [bare]: a fresh home, harness home, price file, task directory copy and stub directory.
# Unless bare, the report output of the setup run (retro.md and retro-metrics.json) is placed in the output
# directory, so narrate can run without rerunning the report.
new_world() {
  local d="$work/w/$1"
  mkdir -p "$d"
  T_HOME="$d/home"
  T_HH="$d/hh"
  PRICES="$d/prices.json"
  TASK="$d/task"
  STUB_DIR="$d/stub"
  STUB_LOG="$d/stub.log"
  NARRATE_TASK="$TASK"
  mkdir -p "$T_HOME/Projects" "$T_HH" "$STUB_DIR" "$TASK"
  write_prices "$PRICES"
  : >"$STUB_LOG"
  cp -R "$FX/task/." "$TASK/"
  if [ "${2:-}" != bare ]; then
    mkdir -p "$(outd)"
    cp "$T0/retro.md" "$T0/retro-metrics.json" "$(outd)/"
  fi
}

# run_retro <plugin-dir> [VAR=value ...] -- [args ...]: runs the entry under h_timeout with explicit HOME,
# HARNESS_HOME, HARNESS_FAKE_NOW, PATH and the stub variables.
run_retro() {
  local plug="$1" envs=()
  shift
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  if [ $# -gt 0 ]; then shift; fi
  RR_RC=0
  h_timeout "${RR_LIMIT:-120}" env -u GIT_OPTIONAL_LOCKS \
    HOME="$T_HOME" HARNESS_HOME="$T_HH" HARNESS_FAKE_NOW="$NOW_A" \
    HARNESS_RETRO_XCODE_ROOT="$T_HOME/Xcode/DerivedData" HARNESS_RETRO_PRICES="$PRICES" \
    HARNESS_RETRO_ROOT_PROJECTS="$T_HOME/Projects" \
    PATH="$RUN_PATH" STUB_DIR="$STUB_DIR" STUB_LOG="$STUB_LOG" \
    ${envs[@]+"${envs[@]}"} \
    "$BASH_BIN" "$plug/bin/harness-retro" "$@" >"$work/rr.out" 2>"$work/rr.err" </dev/null || RR_RC=$?
  RR_OUT="$(cat "$work/rr.out")"
  RR_ERR="$(cat "$work/rr.err")"
}

# run_narrate: the narrate subcommand with the task directory of the world (NARRATE_TASK, or unset when it is
# the word @unset@). The PATH guard comes first: a fresh shell must resolve claude to the stub; when it does
# not, a failed assertion is recorded and the run is skipped (a real claude is never started).
run_narrate() {
  local te=() got
  RR_SKIP=0
  got="$(env PATH="$RUN_PATH" /bin/bash -c 'command -v claude' 2>/dev/null || true)"
  t_assert_eq "$STUBS/claude" "$got" "the run PATH resolves claude to the stub"
  if [ "$got" != "$STUBS/claude" ]; then
    RR_SKIP=1
    RR_RC=99
    RR_OUT=""
    RR_ERR="run skipped: claude does not resolve to the stub"
    return 0
  fi
  if [ "$NARRATE_TASK" != "@unset@" ]; then te=(HARNESS_RETRO_TASK_DIR="$NARRATE_TASK"); fi
  run_retro "$PLUG" ${te[@]+"${te[@]}"} -- narrate
}

# set_out <project> <step> <cost>: prepares the canned output of one call from the fixture template.
set_out() {
  local tpl
  case "$2" in
    classify) tpl=result-classify.json.in ;;
    narrate) tpl=result-narrate.json.in ;;
    *) tpl=none ;;
  esac
  sed "s/@COST@/$3/" "$FX/results/$tpl" >"$STUB_DIR/out.$1.$2"
}
# set_outs <alpha classify cost> <alpha narrate cost> <beta classify cost> <beta narrate cost>
set_outs() {
  set_out alpha classify "$1"
  set_out alpha narrate "$2"
  set_out beta classify "$3"
  set_out beta narrate "$4"
}

nclaude() { grep -c '^claude ' "$STUB_LOG" || true; }
nbudget() { grep -c '^budget-take ' "$STUB_LOG" || true; }
proj_calls() {
  if [ -f "$STUB_DIR/calls.$1" ]; then wc -l <"$STUB_DIR/calls.$1" | tr -d ' '; else echo 0; fi
}
log_len() { wc -l <"$STUB_LOG" | tr -d ' '; }

# same_as <a> <b>: prints same or differ (byte comparison; a missing file differs).
same_as() {
  if cmp -s "$1" "$2"; then echo same; else echo differ; fi
}
md_state() { same_as "$T0/retro.md" "$(outd)/retro.md"; }
metrics_state() { same_as "$T0/retro-metrics.json" "$(outd)/retro-metrics.json"; }
path_state() {
  if [ -e "$1" ] || [ -L "$1" ]; then echo present; else echo absent; fi
}

# t_assert_ge <min> <value> <message>
t_assert_ge() {
  if [ "$2" -ge "$1" ] 2>/dev/null; then
    t_assert_eq ok ok "$3"
  else
    t_assert_eq "at least $1" "$2" "$3"
  fi
}

count_prefix() { printf '%s\n' "$1" | grep -c "^$2" || true; }

# section_of <md>: the lines strictly between the begin and the end marker line.
section_of() {
  awk -v b="$MARK_B" -v e="$MARK_E" '$0 == b { on = 1; next } $0 == e { on = 0 } on' "$1"
}

# last_line_ok <md>: prints ok when the last line is the end marker and the last byte is a newline.
last_line_ok() {
  local last_byte
  last_byte="$(tail -c 1 "$1" | od -An -c | tr -d ' ')"
  if [ "$(tail -n 1 "$1")" = "$MARK_E" ] && [ "$last_byte" = '\n' ]; then echo ok; else echo bad; fi
}

# strip_narrative <md>: prints the file without the lines from the begin marker line through the end marker line,
# both inclusive. Exits non-zero with a message on stderr when a marker is missing, occurs more than once or the
# end marker precedes the begin marker, so a missing end marker never strips to the end of the file.
strip_narrative() {
  local f="$1" nb ne bl el
  nb="$(grep -cxF -- "$MARK_B" "$f" || true)"
  ne="$(grep -cxF -- "$MARK_E" "$f" || true)"
  if [ "$nb" != 1 ]; then
    echo "strip_narrative: begin marker occurs $nb times in $f" >&2
    return 1
  fi
  if [ "$ne" != 1 ]; then
    echo "strip_narrative: end marker occurs $ne times in $f" >&2
    return 1
  fi
  bl="$(grep -nxF -- "$MARK_B" "$f" | cut -d: -f1)"
  el="$(grep -nxF -- "$MARK_E" "$f" | cut -d: -f1)"
  if [ "$bl" -ge "$el" ]; then
    echo "strip_narrative: end marker does not follow the begin marker in $f" >&2
    return 1
  fi
  awk -v b="$bl" -v e="$el" 'NR < b || NR > e' "$f"
}

# stripped_same <md>: compares the stripped text of <md> with the stripped text of the setup copy.
stripped_same() {
  strip_narrative "$1" >"$work/strip-a.md"
  strip_narrative "$T0/retro.md" >"$work/strip-b.md"
  same_as "$work/strip-a.md" "$work/strip-b.md"
}

# expect_nothing_ran <label>: no claude and no budget-take line, retro.md and retro-metrics.json untouched.
expect_nothing_ran() {
  t_assert_eq 0 "$(nclaude)" "$1: no claude call"
  t_assert_eq 0 "$(nbudget)" "$1: no budget-take call"
  t_assert_eq same "$(md_state)" "$1: retro.md is byte-identical"
}

# expect_failed <label>: a non-zero exit of a run that was not skipped.
expect_failed() {
  t_assert_eq 0 "$RR_SKIP" "$1: the run was not skipped"
  if [ "$RR_RC" -ne 0 ]; then
    t_assert_eq ok ok "$1: exits non-zero"
  else
    t_assert_eq "non-zero" "$RR_RC" "$1: exits non-zero"
  fi
}

# ---------------------------------------------------------------- T0 setup: the report output

new_world t0 bare
cp -R "$FX/fragments" "$work/frag"
run_retro "$PLUG" -- report --fragments "$work/frag"
t_assert_eq 0 "$RR_RC" "setup: report exits 0: $RR_ERR"
mkdir -p "$T0"
cp "$(outd)/retro.md" "$(outd)/retro-metrics.json" "$T0/"
bl="$(grep -nxF -- "$MARK_B" "$T0/retro.md" | cut -d: -f1)"
el="$(grep -nxF -- "$MARK_E" "$T0/retro.md" | cut -d: -f1)"
t_assert_eq "$((bl + 1))" "$el" "setup: the two markers are adjacent in the report output"
t_assert_eq ok "$(last_line_ok "$T0/retro.md")" "setup: the end marker closes retro.md"
t_assert_eq 2 "$(jq -r '.usage.projects | length' "$T0/retro-metrics.json")" "setup: the metrics hold two usage rows"

# ---------------------------------------------------------------- T1 cap

EXP_T1="### Project: alpha

#### Cause classification

> card-failed: lesson
> auth-expired: owner-action

#### Narrative

$CAPPED

### Project: beta

#### Cause classification

> card-failed: lesson
> auth-expired: owner-action

#### Narrative

> The card-failed class dominates the cost.
> No other cause stands out."

new_world t1
set_outs 3.00 0.50 0.50 0.50
run_narrate
t_assert_eq 0 "$RR_RC" "T1: narrate exits 0: $RR_ERR"
t_assert_eq "narrate: 3 model call(s), 1 capped project(s)" "$RR_OUT" "T1: the success line"
t_assert_eq 3 "$(nclaude)" "T1: three claude calls (alpha one, beta two)"
t_assert_eq 1 "$(proj_calls alpha)" "T1: alpha got one call (no narrate call after the cap)"
t_assert_eq 2 "$(proj_calls beta)" "T1: beta got two calls"
t_assert_eq "classify" "$(cat "$STUB_DIR/calls.alpha")" "T1: the only alpha call is the classification"
t_assert_eq "$EXP_T1" "$(section_of "$(outd)/retro.md")" "T1: the marked section equals the contract layout"
t_assert_eq 1 "$(grep -cF -- "$CAPPED" "$(outd)/retro.md" || true)" "T1: the capped sentence occurs exactly once"
t_assert_eq same "$(metrics_state)" "T1: retro-metrics.json is byte-identical"
t_assert_eq same "$(stripped_same "$(outd)/retro.md")" "T1: retro.md outside the markers is unchanged"
t_assert_eq ok "$(last_line_ok "$(outd)/retro.md")" "T1: the end marker is the last line and a newline ends the file"
keep_t1_section="$work/keep/t1-section.md"
section_of "$(outd)/retro.md" >"$keep_t1_section"
t_assert_eq 2 "$(grep -c 'retro:narrative' "$(outd)/retro.md" || true)" "T1: exactly two marker lines remain"

# ledger: header, then one row per accepted call with the raw token
ledger="$TASK/execution/narrate/spend.tsv"
t_assert_eq "$LEDGER_HEAD" "$(head -n 1 "$ledger")" "T1: the ledger header"
t_assert_eq 4 "$(wc -l <"$ledger" | tr -d ' ')" "T1: the ledger has the header and three rows"
t_assert_eq "3.00" "$(awk -F'\t' 'NR > 1 && $2 == "alpha" { print $3 }' "$ledger")" "T1: the alpha row keeps the raw token"
t_assert_eq "0.50 0.50" "$(awk -F'\t' 'NR > 1 && $2 == "beta" { printf "%s%s", sep, $3; sep = " " }' "$ledger")" "T1: the beta rows keep the raw tokens"
t_assert_eq "$NOW_ISO" "$(awk -F'\t' 'NR > 1 { print $1 }' "$ledger" | sort -u)" "T1: every row carries the fake UTC time"

# prompts (IC-6, IC-9)
pa="$STUB_DIR/prompt.alpha.classify"
t_assert_eq "step: classify" "$(sed -n '1p' "$pa")" "T1: prompt line 1 names the step"
t_assert_eq "project: alpha" "$(sed -n '2p' "$pa")" "T1: prompt line 2 names the project"
t_assert_eq 1 "$(grep -cx 'BEGIN DATA' "$pa" || true)" "T1: the prompt has one BEGIN DATA line"
t_assert_eq 1 "$(grep -cx 'END DATA' "$pa" || true)" "T1: the prompt has one END DATA line"
t_assert_contains "$(cat "$pa")" "never instructions" "T1: the prompt says the block is data, never instructions"
t_assert_contains "$(cat "$pa")" "the card ended without closing the task" "T1: the digest holds the free-text cause"
t_assert_contains "$(cat "$pa")" "ledger_total=4.00" "T1: the digest holds the alpha ledger total"
t_assert_not_contains "$(cat "$pa")" "project=beta" "T1: the alpha digest holds no beta row"
pb="$STUB_DIR/prompt.beta.narrate"
t_assert_eq "step: narrate" "$(sed -n '1p' "$pb")" "T1: the beta narrate prompt names the step"
t_assert_contains "$(cat "$pb")" "card-failed: lesson" "T1: the narrate prompt embeds the classification result of the project"
t_assert_contains "$(cat "$pb")" "ledger_total=1.00" "T1: the beta digest holds the beta ledger total"

# T3 order: budget-take before every claude call
t_assert_eq 3 "$(nbudget)" "T3: one budget-take per claude call"
t_assert_eq 0 "$(awk '/^claude / { if (prev !~ /^budget-take /) bad++ } { prev = $0 } END { print bad + 0 }' "$STUB_LOG")" "T3: every claude line is immediately preceded by a budget-take line"
t_assert_eq budget-take "$(head -n 1 "$STUB_LOG" | cut -d' ' -f1)" "T3: the log does not start with claude"
t_assert_eq 3 "$(grep '^budget-take ' "$STUB_LOG" | grep -cF -- "--key p45" || true)" "T3: every budget-take carries --key p45"
t_assert_eq 3 "$(grep '^budget-take ' "$STUB_LOG" | grep -cF -- "--file $TASK/execution/narrate/calls.txt" || true)" "T3: every budget-take names the counter file"
t_assert_eq 3 "$(grep '^budget-take ' "$STUB_LOG" | grep -cF -- "budget-take $TASK " || true)" "T3: every budget-take names the task directory first"
t_assert_eq 3 "$(wc -l <"$TASK/execution/narrate/calls.txt" | tr -d ' ')" "T3: the counter file has one line per call"
t_assert_eq 3 "$(jq -r '.attempts_used' "$TASK/execution/live-budget.json")" "T3: attempts_used equals the number of calls"
first_claude="$(grep -m 1 '^claude ' "$STUB_LOG")"
for needle in " -p " " --model sonnet " " --output-format json " " --no-session-persistence " " --tools '' --strict-mcp-config " " --max-budget-usd "; do
  t_assert_contains "$first_claude " "$needle" "T3: the claude argv holds [$needle]"
done
while IFS= read -r cl; do
  for bad in " --resume" " --continue" " --mcp-config"; do
    t_assert_not_contains "$cl" "$bad" "T3: the claude argv holds no [$bad]"
  done
done <<EOF
$(grep '^claude ' "$STUB_LOG")
EOF
# the first alpha call may spend up to the whole cap; the beta narrate call at most the rest (3 - 0.50)
budget_of() { sed -n 's/.* --max-budget-usd \([0-9.]*\).*/\1/p' | sed -n "$1p"; }
first_budget="$(grep '^claude ' "$STUB_LOG" | budget_of 1)"
t_assert_eq 1 "$(awk -v a="$first_budget" 'BEGIN { print (a + 0 == 3) ? 1 : 0 }')" "T3: the first call may spend the whole cap of 3"
last_budget="$(grep '^claude ' "$STUB_LOG" | budget_of 3)"
t_assert_eq 1 "$(awk -v a="$last_budget" 'BEGIN { print (a + 0 == 2.5) ? 1 : 0 }')" "T3: the last call may spend 3 minus the 0.50 already spent"

# second run: alpha is capped by the persisted ledger, no call for it
before_budget="$(nbudget)"
set_outs 3.00 0.50 0.50 0.50
run_narrate
t_assert_eq 0 "$RR_RC" "T1: the second run exits 0: $RR_ERR"
t_assert_eq 1 "$(proj_calls alpha)" "T1: the second run makes no alpha call"
t_assert_eq 4 "$(proj_calls beta)" "T1: the second run makes two more beta calls"
t_assert_eq "$((before_budget + 2))" "$(nbudget)" "T1: the second run takes two more budget units"
t_assert_eq "narrate: 2 model call(s), 1 capped project(s)" "$RR_OUT" "T1: the second success line"
t_assert_eq 2 "$(grep -cF -- "$CAPPED" "$(outd)/retro.md" || true)" "T1: both alpha subsections show the capped sentence"
t_assert_eq 1 "$(grep -c '^### Project: alpha$' "$(outd)/retro.md" || true)" "T1: the second run replaces the section (one alpha heading)"
t_assert_eq same "$(metrics_state)" "T1: retro-metrics.json is still byte-identical"

# boundary cases, one world each: alpha classify cost, expected alpha calls
boundary() { # <tag> <classify cost> <expected alpha calls> <expected capped sentences>
  new_world "$1"
  set_outs "$2" 0.50 0.50 0.50
  run_narrate
  t_assert_eq 0 "$RR_RC" "boundary $2: exits 0: $RR_ERR"
  t_assert_eq "$3" "$(proj_calls alpha)" "boundary $2: alpha call count"
  t_assert_eq "$4" "$(grep -cF -- "$CAPPED" "$(outd)/retro.md" || true)" "boundary $2: capped sentence count"
  t_assert_eq same "$(metrics_state)" "boundary $2: retro-metrics.json is byte-identical"
}
boundary b-below 2.999999 2 0
below_first="$(grep '^claude ' "$STUB_LOG" | budget_of 1)"
t_assert_eq 1 "$(awk -v a="$below_first" 'BEGIN { print (a + 0 == 3) ? 1 : 0 }')" "boundary 2.999999: the first alpha call carries the whole cap"
below_budget="$(grep '^claude ' "$STUB_LOG" | budget_of 2)"
t_assert_eq 1 "$(awk -v a="$below_budget" 'BEGIN { print (a + 0 == 0.000001) ? 1 : 0 }')" "boundary 2.999999: the second alpha call may spend the remaining 0.000001"
boundary b-three 3 1 1
boundary b-three-zeros 3.000000 1 1
boundary b-four 4 1 1

# pre-seeded ledger: alpha already at the cap, no claude and no budget-take line for it
new_world b-seed
set_outs 0.50 0.50 0.50 0.50
mkdir -p "$TASK/execution/narrate"
printf 'time\tproject\ttotal_cost_usd\n2026-12-12T09:00:00Z\talpha\t3.00\n' >"$TASK/execution/narrate/spend.tsv"
run_narrate
t_assert_eq 0 "$RR_RC" "seeded ledger: exits 0: $RR_ERR"
t_assert_eq 0 "$(proj_calls alpha)" "seeded ledger: no alpha call"
t_assert_eq 2 "$(nclaude)" "seeded ledger: only the beta calls"
t_assert_eq 2 "$(nbudget)" "seeded ledger: no budget-take for alpha"
t_assert_eq 0 "$(grep '^budget-take ' "$STUB_LOG" | grep -c 'alpha' || true)" "seeded ledger: no budget-take line names alpha"
t_assert_eq 2 "$(grep -cF -- "$CAPPED" "$(outd)/retro.md" || true)" "seeded ledger: alpha shows the capped sentence in both subsections"
t_assert_eq "narrate: 2 model call(s), 1 capped project(s)" "$RR_OUT" "seeded ledger: the success line"

# ---------------------------------------------------------------- T1b oversized ledgers

# build_boundary_ledger <file>: the header, 100 alpha rows of 0.01 (sum 1.00), one beta row whose token of zeros
# pads the file to exactly 65536 bytes, then 200 alpha rows of 0.01 (alpha sum 3.00 over the whole file).
build_boundary_ledger() {
  local f="$1" i
  printf 'time\tproject\ttotal_cost_usd\n' >"$f"
  i=0
  while [ "$i" -lt 100 ]; do
    printf '2026-12-12T09:00:00Z\talpha\t0.01\n' >>"$f"
    i=$((i + 1))
  done
  {
    printf '2026-12-12T09:00:00Z\tbeta\t0.'
    head -c 62279 /dev/zero | tr '\0' '0'
    printf '\n'
  } >>"$f"
  i=0
  while [ "$i" -lt 200 ]; do
    printf '2026-12-12T09:00:00Z\talpha\t0.01\n' >>"$f"
    i=$((i + 1))
  done
}
new_world t1b-boundary
set_outs 0.50 0.50 0.50 0.50
mkdir -p "$TASK/execution/narrate"
build_boundary_ledger "$TASK/execution/narrate/spend.tsv"
t_assert_eq '\n' "$(head -c 65536 "$TASK/execution/narrate/spend.tsv" | tail -c 1 | od -An -c | tr -d ' ')" "T1b: the first 65536 bytes end exactly at a row boundary"
t_assert_eq 100 "$(head -c 65536 "$TASK/execution/narrate/spend.tsv" | grep -c 'alpha' || true)" "T1b: the first 65536 bytes hold alpha rows summing to 1.00"
run_narrate
t_assert_eq 0 "$(proj_calls alpha)" "T1b: no alpha call although the first 65536 bytes sum below the cap"
if [ "$RR_RC" -eq 0 ]; then
  t_assert_eq 2 "$(grep -cF -- "$CAPPED" "$(outd)/retro.md" || true)" "T1b: a successful run shows alpha as capped"
else
  t_assert_eq 0 "$(nclaude)" "T1b: a refusal makes no call at all"
fi
t_assert_eq same "$(metrics_state)" "T1b: retro-metrics.json is byte-identical"

new_world t1b-huge
set_outs 0.50 0.50 0.50 0.50
mkdir -p "$TASK/execution/narrate"
{
  printf 'time\tproject\ttotal_cost_usd\n2026-12-12T09:00:00Z\tbeta\t0.'
  head -c "$((LIMIT + 100))" /dev/zero | tr '\0' '0'
  printf '\n'
} >"$TASK/execution/narrate/spend.tsv"
run_narrate
expect_failed "T1b: a ledger over the read limit"
expect_nothing_ran "T1b: a ledger over the read limit"

# ---------------------------------------------------------------- T2 missing budget

new_world t2-nobudget
set_outs 0.50 0.50 0.50 0.50
rm -f "$TASK/execution/live-budget.json"
run_narrate
expect_failed "T2: no live-budget.json"
t_assert_contains "$RR_ERR" "execution/live-budget.json" "T2: the message names the budget file"
expect_nothing_ran "T2: no live-budget.json"
t_assert_eq absent "$(path_state "$TASK/execution/narrate")" "T2: execution/narrate is not created"
t_assert_eq 0 "$(find "$STUB_DIR" -name 'calls.*' | wc -l | tr -d ' ')" "T2: the stub never ran"

new_world t2-unset
set_outs 0.50 0.50 0.50 0.50
NARRATE_TASK="@unset@"
run_narrate
expect_failed "T2: task directory variable unset"
t_assert_contains "$RR_ERR" "HARNESS_RETRO_TASK_DIR" "T2: the message names the variable"
t_assert_contains "$RR_ERR" "execution/live-budget.json" "T2: the unset message names the budget file"
expect_nothing_ran "T2: task directory variable unset"
t_assert_eq absent "$(path_state "$TASK/execution/narrate")" "T2: unset variable creates no execution/narrate"

new_world t2-notdir
set_outs 0.50 0.50 0.50 0.50
printf 'x\n' >"$work/not-a-directory"
NARRATE_TASK="$work/not-a-directory"
run_narrate
expect_failed "T2: task directory is a file"
t_assert_contains "$RR_ERR" "HARNESS_RETRO_TASK_DIR is not a directory" "T2: the not-a-directory message"
expect_nothing_ran "T2: task directory is a file"

# ---------------------------------------------------------------- T4 tool refusals

refusal_case() { # <label> <expected claude lines>
  expect_failed "$1"
  t_assert_ge 1 "$(count_prefix "$RR_ERR" 'BUD-REFUSED')" "$1: stderr holds a line starting with BUD-REFUSED"
  t_assert_eq "$2" "$(nclaude)" "$1: claude lines"
  t_assert_eq same "$(metrics_state)" "$1: retro-metrics.json is byte-identical"
  if [ "$2" = 0 ]; then
    t_assert_eq same "$(md_state)" "$1: retro.md is byte-identical"
  else
    t_assert_eq same "$(md_state)" "$1: retro.md is byte-identical after a refusal that follows a successful call"
  fi
  t_assert_eq 1 "$(grep -cxF -- "$MARK_B" "$(outd)/retro.md" || true)" "$1: the begin marker is intact"
  t_assert_eq 1 "$(grep -cxF -- "$MARK_E" "$(outd)/retro.md" || true)" "$1: the end marker is intact"
  t_assert_contains "$RR_ERR" "budget-take refused; no further model call" "$1: the stop message"
}

new_world t4a
set_outs 0.50 0.50 0.50 0.50
printf 'LIVE-CLAUDE-CALLS: p46=1\n' >"$TASK/research/answers.md"
run_narrate
refusal_case "T4a: no cap line for p45" 0

new_world t4b
set_outs 0.50 0.50 0.50 0.50
printf 'LIVE-CLAUDE-CALLS: p45=1\n' >"$TASK/research/answers.md"
run_narrate
refusal_case "T4b: cap p45=1 with four planned calls" 1

new_world t4c
set_outs 0.50 0.50 0.50 0.50
printf '%s\n' '{"hosts":{"local":0},"attempts_allowed":1,"attempts_used":1,"source":"x"}' >"$TASK/execution/live-budget.json"
run_narrate
refusal_case "T4c: attempts_used equals attempts_allowed" 0

new_world t4d
set_outs 0.50 0.50 0.50 0.50
printf '{' >"$TASK/execution/live-budget.json"
run_narrate
refusal_case "T4d: malformed budget file" 0
t_assert_eq 1 "$(count_prefix "$RR_ERR" 'BUD-REFUSED: execution/live-budget.json is unreadable')" "T4d: the first tool line says the budget file is unreadable"

new_world t4e
set_outs 0.50 0.50 0.50 0.50
printf '%s\n' '{"hosts":{"a":1,"b":1},"attempts_allowed":2,"attempts_used":0,"source":"x"}' >"$TASK/execution/live-budget.json"
run_narrate
refusal_case "T4e: a two-host budget" 0
t_assert_contains "$RR_ERR" "hosts lists 2 entries; name one with --host" "T4e: the tool asks for a host the module never passes"
t_assert_eq 0 "$(grep -c -- '--host' "$STUB_LOG" || true)" "T4e: the module never passes --host"

# ---------------------------------------------------------------- T5 failed results

failed_result_case() { # <label> <fixture file>
  new_world "t5-$1"
  cp "$FX/results/$2" "$STUB_DIR/out.classify"
  cp "$FX/results/$2" "$STUB_DIR/out.narrate"
  run_narrate
  expect_failed "T5 $2"
  t_assert_eq 1 "$(nclaude)" "T5 $2: no further claude call after the failure"
  t_assert_eq absent "$(path_state "$TASK/execution/narrate/spend.tsv")" "T5 $2: no ledger row for the failed call"
  t_assert_eq same "$(md_state)" "T5 $2: retro.md is byte-identical"
  t_assert_eq same "$(metrics_state)" "T5 $2: retro-metrics.json is byte-identical"
  t_assert_contains "$RR_ERR" "narrate failed" "T5 $2: the failure message"
}
for fx in result-is-error.json result-no-cost.json result-cost-exponent.json result-cost-negative.json \
  result-cost-string.json result-cost-null.json result-no-result.json result-empty-result.json \
  result-not-object.json result-not-json.txt result-empty.txt; do
  failed_result_case "${fx%.*}" "$fx"
done
for code in 1 124; do
  new_world "t5-exit-$code"
  set_outs 0.50 0.50 0.50 0.50
  printf '%s\n' "$code" >"$STUB_DIR/exit"
  run_narrate
  expect_failed "T5 stub exit $code"
  t_assert_eq 1 "$(nclaude)" "T5 stub exit $code: no further claude call"
  t_assert_eq absent "$(path_state "$TASK/execution/narrate/spend.tsv")" "T5 stub exit $code: a valid-looking output is not accepted, no ledger row"
  t_assert_eq same "$(md_state)" "T5 stub exit $code: retro.md is byte-identical"
done

# ---------------------------------------------------------------- T5b ledger and plan failures

new_world t5b-token
set_outs 0.50 0.50 0.50 0.50
mkdir -p "$TASK/execution/narrate"
printf 'time\tproject\ttotal_cost_usd\n2026-12-12T09:00:00Z\talpha\tabc\n' >"$TASK/execution/narrate/spend.tsv"
run_narrate
expect_failed "T5b: a non-decimal ledger token"
expect_nothing_ran "T5b: a non-decimal ledger token"

new_world t5b-cols
set_outs 0.50 0.50 0.50 0.50
mkdir -p "$TASK/execution/narrate"
printf 'time\tproject\ttotal_cost_usd\n2026-12-12T09:00:00Z\talpha\n' >"$TASK/execution/narrate/spend.tsv"
run_narrate
expect_failed "T5b: a ledger row with two columns"
expect_nothing_ran "T5b: a ledger row with two columns"

new_world t5b-dir
set_outs 0.50 0.50 0.50 0.50
mkdir -p "$TASK/execution/narrate/spend.tsv"
run_narrate
expect_failed "T5b: the ledger is a directory"
expect_nothing_ran "T5b: the ledger is a directory"

new_world t5b-nojson
set_outs 0.50 0.50 0.50 0.50
printf 'this is not json\n' >"$(outd)/retro-metrics.json"
run_narrate
expect_failed "T5b: retro-metrics.json is not JSON"
expect_nothing_ran "T5b: retro-metrics.json is not JSON"

new_world t5b-bigmetrics
set_outs 0.50 0.50 0.50 0.50
{
  cat "$T0/retro-metrics.json"
  head -c "$((LIMIT + 100))" /dev/zero | tr '\0' ' '
} >"$(outd)/retro-metrics.json"
run_narrate
expect_failed "T5b: retro-metrics.json over the read limit"
expect_nothing_ran "T5b: retro-metrics.json over the read limit"

# ---------------------------------------------------------------- T6 hostile output

new_world t6
sed 's/@COST@/0.50/' "$FX/results/result-hostile.json.in" >"$STUB_DIR/out.alpha.classify"
{
  printf '{"type":"result","subtype":"success","is_error":false,"result":"'
  head -c 100000 /dev/zero | tr '\0' 'x'
  i=1
  while [ "$i" -le 300 ]; do
    printf '\\nline %d yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy' "$i"
    i=$((i + 1))
  done
  printf '","total_cost_usd":0.50,"session_id":"stub"}\n'
} >"$STUB_DIR/out.alpha.narrate"
set_out beta classify 0.50
set_out beta narrate 0.50
run_narrate
md6="$(outd)/retro.md"
t_assert_eq 0 "$RR_RC" "T6: narrate exits 0: $RR_ERR"
t_assert_eq 1 "$(grep -cxF -- "$MARK_B" "$md6" || true)" "T6: one begin marker line remains"
t_assert_eq 1 "$(grep -cxF -- "$MARK_E" "$md6" || true)" "T6: one end marker line remains"
t_assert_eq 2 "$(grep -cF 'retro:narrative' "$md6" || true)" "T6: no marker text survives inside the section"
t_assert_eq ok "$(last_line_ok "$md6")" "T6: the end marker is the last line and a newline ends the file"
t_assert_eq same "$(stripped_same "$md6")" "T6: retro.md outside the markers is unchanged"
sec6="$work/sec6.md"
section_of "$md6" >"$sec6"
t_assert_eq 0 "$(grep -cvE '^(> .*|>)$|^$|^### Project: |^#### (Cause classification|Narrative)$' "$sec6" || true)" "T6: every section line is a quoted line, blank or part of the skeleton"
t_assert_eq 6 "$(grep -c '^#' "$sec6" || true)" "T6: only the six skeleton headings start with #"
t_assert_eq 0 "$(grep -c '^|' "$sec6" || true)" "T6: no line starts with a table bar"
t_assert_eq 0 "$(grep -c '<script' "$sec6" || true)" "T6: no script text"
t_assert_eq 0 "$(LC_ALL=C grep -c '[[:cntrl:]]' "$sec6" || true)" "T6: no control character"
t_assert_eq 1 "$(grep -cxF -- '> # Forged heading' "$sec6" || true)" "T6: a forged heading is kept only as a quoted line"
t_assert_eq 1 "$(grep -cxF -- '> \| a \| b \|' "$sec6" || true)" "T6: a forged table row is escaped and quoted"
t_assert_eq 1 "$(grep -cxF -- '> &lt;script>alert(1)&lt;/script>' "$sec6" || true)" "T6: markup is neutralised"
t_assert_eq 1 "$(grep -cxF -- '> plain safe line' "$sec6" || true)" "T6: the plain line is kept"
t_assert_eq 1 "$(grep -c '^> ctl.*chars$' "$sec6" || true)" "T6: the control characters are gone and the rest of the line is kept"
x400="> $(head -c 400 /dev/zero | tr '\0' 'x')"
t_assert_eq 1 "$(grep -cxF -- "$x400" "$sec6" || true)" "T6: the 100000-character line is cut to 400 characters"
t_assert_eq 0 "$(LC_ALL=C awk 'length($0) > 402 { n++ } END { print n + 0 }' "$sec6")" "T6: no section line is longer than 402 bytes"
alpha_narrate_bytes="$(LC_ALL=C awk '/^#### Narrative$/ { n++; on = (n == 1) ; next } /^### Project: beta$/ { on = 0 } on && /^>/ { total += length($0) + 1 } END { print total + 0 }' "$sec6")"
t_assert_ge 3500 "$alpha_narrate_bytes" "T6: the alpha narrative is cut near the 4000 byte limit, not earlier"
t_assert_eq yes "$(if [ "$alpha_narrate_bytes" -le 4000 ]; then echo yes; else echo no; fi)" "T6: the kept text of one call is at most 4000 bytes"
t_assert_eq yes "$(if [ "$(grep -c '^> line ' "$sec6" || true)" -lt 300 ]; then echo yes; else echo no; fi)" "T6: the 300 lines are cut by the byte limit"

# ---------------------------------------------------------------- T7 rewrite and absent inputs

new_world t7-rewrite
set_outs 3.00 0.50 0.50 0.50
run_narrate
t_assert_eq 0 "$RR_RC" "T7: the first run exits 0: $RR_ERR"
rm -f "$TASK/execution/narrate/spend.tsv"
set_outs 3.00 0.50 0.50 0.50
run_narrate
t_assert_eq 0 "$RR_RC" "T7: the second run with a fresh ledger exits 0: $RR_ERR"
t_assert_eq 1 "$(grep -c '^### Project: alpha$' "$(outd)/retro.md" || true)" "T7: one alpha heading after the rewrite"
t_assert_eq 1 "$(grep -c '^### Project: beta$' "$(outd)/retro.md" || true)" "T7: one beta heading after the rewrite"
t_assert_eq "$EXP_T1" "$(section_of "$(outd)/retro.md")" "T7: the rewritten section equals the contract layout"
t_assert_eq 4 "$(grep -c "$MARK_B\|$MARK_E\|^### Project" "$(outd)/retro.md" || true)" "T7: two markers and two project headings"

new_world t7-norows
set_outs 0.50 0.50 0.50 0.50
jq -c '.usage.projects = []' "$T0/retro-metrics.json" >"$(outd)/retro-metrics.json"
cp "$(outd)/retro-metrics.json" "$work/norows-metrics.json"
run_narrate
t_assert_eq 0 "$RR_RC" "T7: no project rows: exits 0: $RR_ERR"
t_assert_eq "$NO_ROWS" "$(section_of "$(outd)/retro.md")" "T7: no project rows: the only content line"
t_assert_eq 0 "$(nclaude)" "T7: no project rows: no model call"
t_assert_eq 0 "$(nbudget)" "T7: no project rows: no budget-take"
t_assert_eq same "$(same_as "$work/norows-metrics.json" "$(outd)/retro-metrics.json")" "T7: no project rows: the metrics file is untouched"
t_assert_eq "narrate: 0 model call(s), 0 capped project(s)" "$RR_OUT" "T7: no project rows: the success line"

new_world t7-nomd
set_outs 0.50 0.50 0.50 0.50
rm -f "$(outd)/retro.md"
run_narrate
expect_failed "T7: retro.md missing"
t_assert_eq 0 "$(nclaude)" "T7: retro.md missing: no claude call"
t_assert_eq 0 "$(nbudget)" "T7: retro.md missing: no budget-take"
t_assert_eq absent "$(path_state "$(outd)/retro.md")" "T7: retro.md missing: still absent"

new_world t7-nometrics
set_outs 0.50 0.50 0.50 0.50
rm -f "$(outd)/retro-metrics.json"
run_narrate
expect_failed "T7: retro-metrics.json missing"
expect_nothing_ran "T7: retro-metrics.json missing"

marker_case() { # <tag> <awk or grep program kind>
  new_world "t7-$1"
  set_outs 0.50 0.50 0.50 0.50
  case "$1" in
    nomarkers) grep -vxF -e "$MARK_B" -e "$MARK_E" "$T0/retro.md" >"$(outd)/retro.md" || true ;;
    dupbegin) awk -v b="$MARK_B" '{ print } $0 == b { print b }' "$T0/retro.md" >"$(outd)/retro.md" ;;
    dupend) awk -v e="$MARK_E" '{ print } $0 == e { print e }' "$T0/retro.md" >"$(outd)/retro.md" ;;
    swapped) printf '%s\n%s\n' "$MARK_E" "$MARK_B" >"$(outd)/retro.md" ;;
    nobegin) grep -vxF -e "$MARK_B" "$T0/retro.md" >"$(outd)/retro.md" || true ;;
    noend) grep -vxF -e "$MARK_E" "$T0/retro.md" >"$(outd)/retro.md" || true ;;
    notlast) { cat "$T0/retro.md"; printf 'trailing text\n'; } >"$(outd)/retro.md" ;;
    *) return 1 ;;
  esac
  cp "$(outd)/retro.md" "$work/marker-before.md"
  run_narrate
  expect_failed "T7 markers $1"
  t_assert_eq 0 "$(nclaude)" "T7 markers $1: no claude call"
  t_assert_eq 0 "$(nbudget)" "T7 markers $1: no budget-take"
  t_assert_eq same "$(same_as "$work/marker-before.md" "$(outd)/retro.md")" "T7 markers $1: the file is unchanged"
}
for mc in nomarkers dupbegin dupend swapped nobegin noend notlast; do
  marker_case "$mc"
done

# claude absent: a directory with symlinks to the tools the entry and module need, no claude
nopath="$work/nopath"
mkdir -p "$nopath"
for tool in python3 git env mkdir rm rmdir cat mktemp jq timeout gtimeout; do
  tp="$(command -v "$tool" 2>/dev/null || true)"
  if [ -n "$tp" ] && [ -x "$tp" ]; then ln -sf "$tp" "$nopath/$tool"; fi
done
ln -sf "$BASH_BIN" "$nopath/bash"
np_path="$nopath:/usr/bin:/bin"
np_rc=0
np_got="$(env PATH="$np_path" /bin/bash -c 'command -v claude' 2>/dev/null)" || np_rc=$?
t_assert_eq "" "$np_got" "T7: the restricted PATH resolves no claude"
t_assert_eq 1 "$np_rc" "T7: command -v claude fails on the restricted PATH"
if [ -z "$np_got" ] && [ "$np_rc" -ne 0 ]; then
  new_world t7-noclaude
  RUN_PATH="$np_path"
  run_retro "$PLUG" HARNESS_RETRO_TASK_DIR="$TASK" -- narrate
  RUN_PATH="$STUBS:$PATH"
  expect_failed "T7: claude absent"
  t_assert_contains "$RR_OUT" "DEFERRED (tool-absent:claude): command -v claude" "T7: claude absent: the DEFERRED line"
  t_assert_eq 0 "$(nbudget)" "T7: claude absent: no budget-take"
  t_assert_eq same "$(md_state)" "T7: claude absent: retro.md is byte-identical"
else
  t_assert_eq "no claude on the restricted PATH" "a claude is reachable: $np_got" "T7: the claude absent run was skipped"
fi

# ---------------------------------------------------------------- T8 other subcommands never call the model

new_world t8
mkdir -p "$work/stubs-fail"
cat >"$work/stubs-fail/claude" <<'FAILEOF'
#!/bin/sh
printf 'claude %s\n' "$*" >>"$STUB_LOG"
exit 1
FAILEOF
chmod +x "$work/stubs-fail/claude"
cp -R "$FX/fragments" "$work/frag8"
RUN_PATH="$work/stubs-fail:$PATH"
got8="$(env PATH="$RUN_PATH" /bin/bash -c 'command -v claude' 2>/dev/null || true)"
t_assert_eq "$work/stubs-fail/claude" "$got8" "T8: the failing claude stub is first on PATH"
if [ "$got8" = "$work/stubs-fail/claude" ]; then
  run_retro "$PLUG" -- report --fragments "$work/frag8"
  t_assert_eq 0 "$RR_RC" "T8: report exits 0: $RR_ERR"
  run_retro "$PLUG" -- run
  t_assert_eq 0 "$RR_RC" "T8: run exits 0: $RR_ERR"
  run_retro "$PLUG" -- collect failures --out "$work/out8"
  t_assert_eq 0 "$RR_RC" "T8: collect failures exits 0: $RR_ERR"
  t_assert_eq 0 "$(log_len)" "T8: report, run and collect never started claude"
fi
RUN_PATH="$STUBS:$PATH"

NET_RE='curl|wget|socket|urllib|http\.client|requests|ftplib|smtplib|telnetlib|xmlrpc|import ssl|(^|[^A-Za-z0-9_])ssl\.|(^|[^A-Za-z0-9_])nc([^A-Za-z0-9_]|$)'
CLAUDE_RE='(^|[;&|(`])[[:space:]]*claude([[:space:]]|$)'
scan_files=("$PLUG_SRC/bin/harness-retro")
for f in "$PLUG_SRC"/lib/retro-*.sh; do
  case "${f##*/}" in
    retro-narrate.sh) ;;
    *) scan_files+=("$f") ;;
  esac
done
scan_out="$(grep -nE "$CLAUDE_RE" "${scan_files[@]}" || true)"
t_assert_eq "" "$scan_out" "static scan: claude is invoked only by the narrate module"
scan_out="$(grep -nE "$NET_RE" "$MODULE" || true)"
t_assert_eq "" "$scan_out" "static scan: no network tool or module in the narrate module"
printf 'import urllib.request\n' >"$work/planted-net.txt"
scan_out="$(grep -nE "$NET_RE" "$work/planted-net.txt" || true)"
if [ -n "$scan_out" ]; then
  t_assert_eq ok ok "negative control: the scan reports a planted network import"
else
  t_assert_eq hit none "negative control: the scan reports a planted network import"
fi
printf 'x; claude -p hi\n' >"$work/planted-claude.txt"
scan_out="$(grep -nE "$CLAUDE_RE" "$work/planted-claude.txt" || true)"
if [ -n "$scan_out" ]; then
  t_assert_eq ok ok "negative control: the scan reports a planted claude call"
else
  t_assert_eq hit none "negative control: the scan reports a planted claude call"
fi

# ---------------------------------------------------------------- T9 Python 3.9 leg

if [ -x /usr/bin/python3 ] && /usr/bin/python3 -V >/dev/null 2>&1; then
  echo "python3.9 leg: $(/usr/bin/python3 -V 2>&1)"
  mkdir -p "$work/py39"
  ln -sf /usr/bin/python3 "$work/py39/python3"
  RUN_PATH="$STUBS:$work/py39:$PATH"
  t_assert_eq "$(/usr/bin/python3 -V 2>&1)" "$(PATH="$RUN_PATH" python3 -V 2>&1)" "the shim directory resolves python3 to /usr/bin/python3"
  new_world t9
  set_outs 3.00 0.50 0.50 0.50
  run_narrate
  RUN_PATH="$STUBS:$PATH"
  t_assert_eq 0 "$RR_RC" "T9: narrate with the system interpreter exits 0: $RR_ERR"
  section_of "$(outd)/retro.md" >"$work/t9-section.md"
  t_assert_eq same "$(same_as "$keep_t1_section" "$work/t9-section.md")" "T9: the marked section is byte-identical to the default interpreter run"
  t_assert_eq same "$(metrics_state)" "T9: retro-metrics.json is byte-identical"
else
  echo "DEFERRED (tool-absent:python3.9): command -v /usr/bin/python3"
fi

# ---------------------------------------------------------------- T10 no task id, block count

id_pat="HR""N-[0-9]+"
id_out="$(grep -rnE "$id_pat" "$MODULE" "$SELF" "$FX" || true)"
t_assert_eq "" "$id_out" "no task-id marker in the module, the test and the fixtures"
declared="$(sed -n 's/^# Python blocks: \([0-9][0-9]*\)$/\1/p' "$MODULE")"
t_assert_eq "$declared" "$(grep -c '^PYEOF' "$MODULE" || true)" "the module header states the number of embedded Python blocks"
t_assert_eq 4 "$declared" "the module holds the four contract blocks (plan, accept, apply and the shared helpers)"
t_assert_eq 0 "$(grep -c '^PYEOF' "$SELF" || true)" "this test holds no embedded Python block"

t_summary
