#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-verify: records, owner-checks, budget, budget-take, deferred-lint,
# vocab, features check, gate-lint, research-lint, the web-log check and the steering-page check. Each check is driven by a
# fixture of its real failure shape and is also shown to pass on the clean shape. Absent optional artefacts never fail a
# close-path call.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck disable=SC1091
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

BIN="$repo_root/plugins/harness/bin/harness-verify"
FX="$here/fixtures/verify"
work="$(t_tmpdir)"

OUT=""
RC=0
# v <args...>: runs harness-verify, stores stdout in OUT and the exit code in RC.
v() {
  RC=0
  OUT="$(bash "$BIN" "$@" 2>/dev/null)" || RC=$?
}

# expect <rc> <code-or-empty> <args...>
expect() {
  local want="$1" code="$2"
  shift 2
  v "$@"
  t_assert_eq "$want" "$RC" "exit of: $*"
  if [ -n "$code" ]; then t_assert_contains "$OUT" "$code" "code in output of: $*"; fi
}

# ---- records
expect 0 "PASS records" records "$FX/good"
expect 1 "REC-DECISION-GAP" records "$FX/bad-decisions"
t_assert_contains "$OUT" "D-2 is missing" "gap names D-2"
t_assert_contains "$OUT" "REC-MARKER" "stale marker found"
expect 1 "REC-HANDOFF" records "$FX/bad-handoff"
t_assert_contains "$OUT" "verdict PASS but verification.md says PASS-WITH-DEFERRED" "verdict mismatch"
t_assert_contains "$OUT" "issues 2" "issue count mismatch"
t_assert_contains "$OUT" "coverage met=3" "coverage count mismatch"

dup="$work/dup"
mkdir -p "$dup/execution"
printf '## D-1 - a\n\n## D-1 - b\n' >"$dup/execution/decisions.md"
expect 1 "REC-DECISION-DUP" records "$dup"

big="$work/big"
mkdir -p "$big/execution/scratch"
head -c 4096 /dev/zero >"$big/execution/scratch/blob.bin"
RC=0
OUT="$(HARNESS_VERIFY_SCRATCH_MAX=1024 bash "$BIN" records "$big" 2>/dev/null)" || RC=$?
t_assert_eq 1 "$RC" "scratch over the limit"
t_assert_contains "$OUT" "REC-SCRATCH" "scratch finding"
RC=0
OUT="$(HARNESS_VERIFY_SCRATCH_MAX=100000 bash "$BIN" records "$big" 2>/dev/null)" || RC=$?
t_assert_eq 0 "$RC" "scratch under the limit"

# a verification.md without a handoff and a handoff without verification.md are not compared
nohand="$work/nohand"
mkdir -p "$nohand/verification"
cp "$FX/good/verification/verification.md" "$nohand/verification/"
expect 0 "" records "$nohand"
noverif="$work/noverif"
mkdir -p "$noverif/handoff"
cp "$FX/bad-handoff/handoff/build.md" "$noverif/handoff/"
expect 0 "" records "$noverif"

# ---- absent optional artefacts (bare task, empty task dir)
empty="$work/empty"
mkdir -p "$empty"
for d in "$FX/bare-task" "$empty"; do
  expect 0 "" owner-checks "$d"
  expect 0 "" budget "$d"
  expect 0 "" records "$d"
done
expect 0 "none recorded" owner-checks "$FX/bare-task"
expect 0 "no live calls" budget "$FX/bare-task"
expect 1 "BUD-MISSING" budget "$FX/live-no-budget"
expect 1 "BUD-MISSING" budget "$FX/shadow-calls"
# an empty counter file is not a live call
emptycalls="$work/emptycalls"
mkdir -p "$emptycalls/execution/shadow"
: >"$emptycalls/execution/shadow/calls.txt"
expect 0 "no live calls" budget "$emptycalls"
# a missing task dir is a usage error, not a finding
v owner-checks "$work/does-not-exist"
t_assert_eq 2 "$RC" "missing task dir"

# ---- owner-checks
expect 0 "PASS owner-checks" owner-checks "$FX/good"
expect 1 "OWN-OPEN" owner-checks "$FX/bad-owner"
t_assert_contains "$OUT" "OWN-DEFERRED" "non-canonical DEFERRED"
t_assert_contains "$OUT" "OWN-REPORT" "missing report"
oempty="$work/oempty"
mkdir -p "$oempty/execution"
: >"$oempty/execution/owner-checks.md"
expect 1 "OWN-EMPTY" owner-checks "$oempty"
onoentries="$work/onoentries"
mkdir -p "$onoentries/execution"
printf '# Owner checks\n\nnothing yet\n' >"$onoentries/execution/owner-checks.md"
expect 1 "OWN-EMPTY" owner-checks "$onoentries"
otable="$work/otable"
mkdir -p "$otable/execution"
printf '| check | status |\n|---|---|\n| review-diff | ran |\n| smoke | DEFERRED (hardware): bash smoke.sh |\n' >"$otable/execution/owner-checks.md"
expect 0 "PASS owner-checks" owner-checks "$otable"
printf '| check | status |\n|---|---|\n| review-diff | not ran |\n' >"$otable/execution/owner-checks.md"
expect 1 "OWN-OPEN" owner-checks "$otable"

# ---- budget
expect 0 "PASS budget" budget "$FX/good"
expect 1 "BUD-OVER" budget "$FX/bad-budget"
expect 1 "BUD-HOSTS" budget "$FX/bad-budget-hosts-array"
bmal="$work/bmal"
mkdir -p "$bmal/execution"
printf '{ not json' >"$bmal/execution/live-budget.json"
expect 1 "BUD-MALFORMED" budget "$bmal"
: >"$bmal/execution/live-budget.json"
expect 1 "BUD-MALFORMED" budget "$bmal"
printf '{"hosts":{"h":1},"attempts_allowed":3,"attempts_used":1,"source":"x"}\n' >"$bmal/execution/live-budget.json"
expect 1 "BUD-SUM" budget "$bmal"
printf '{"hosts":{"h":-1},"attempts_allowed":0,"attempts_used":1,"source":"x"}\n' >"$bmal/execution/live-budget.json"
expect 1 "BUD-NEG" budget "$bmal"
printf '{"hosts":{"h":2},"attempts_allowed":3,"attempts_used":1,"source":""}\n' >"$bmal/execution/live-budget.json"
expect 1 "BUD-SOURCE" budget "$bmal"
printf '{"hosts":{"h":2},"attempts_allowed":3,"attempts_used":1,"source":"x"}\n' >"$bmal/execution/live-budget.json"
expect 0 "PASS budget" budget "$bmal"
printf 'l1\nl2\nl3\n' >"$bmal/execution/calls.txt"
expect 1 "BUD-CALLS" budget "$bmal"

# ---- budget-take
bt="$work/bt"
mkdir -p "$bt"
cp -R "$FX/good/." "$bt/"
printf '{\n  "hosts": {\n    "api.example.test": 2\n  },\n  "attempts_allowed": 3,\n  "attempts_used": 1,\n  "source": "research/answers.md LIVE-CLAUDE-CALLS"\n}\n' >"$bt/execution/live-budget.json"
rm "$bt/execution/calls.txt"
cf="$bt/execution/p40-calls.txt"
expect 0 "PASS budget-take" budget-take "$bt" --key p40 --file "$cf"
t_assert_eq 1 "$(wc -l <"$cf" | tr -d ' ')" "counter file has one line"
t_assert_eq 2 "$(jq -r '.attempts_used' "$bt/execution/live-budget.json")" "attempts_used incremented"
t_assert_eq 1 "$(jq -r '.hosts["api.example.test"]' "$bt/execution/live-budget.json")" "host counter decremented"
expect 0 "" budget "$bt"
before="$(cat "$bt/execution/live-budget.json")"
expect 1 "BUD-REFUSED" budget-take "$bt" --key p40 --file "$cf"
t_assert_contains "$OUT" "over its cap" "per-part cap refusal"
t_assert_eq "$before" "$(cat "$bt/execution/live-budget.json")" "no budget write on refusal"
t_assert_eq 1 "$(wc -l <"$cf" | tr -d ' ')" "no counter write on refusal"
expect 0 "PASS budget-take" budget-take "$bt" --key p44 --file "$bt/execution/p44-calls.txt"
t_assert_eq 3 "$(jq -r '.attempts_used' "$bt/execution/live-budget.json")" "attempts_used at the cap"
t_assert_eq 0 "$(jq -r '.hosts["api.example.test"]' "$bt/execution/live-budget.json")" "host counter at zero"
before="$(cat "$bt/execution/live-budget.json")"
expect 1 "attempts_allowed" budget-take "$bt" --key p01 --file "$bt/execution/p01-calls.txt"
t_assert_eq "$before" "$(cat "$bt/execution/live-budget.json")" "no write at attempts_allowed"
if [ -e "$bt/execution/p01-calls.txt" ]; then t_assert_eq absent present "counter created on refusal"; else t_assert_eq ok ok "no counter on refusal"; fi

# host counter below zero is refused even when attempts remain
bh="$work/bh"
mkdir -p "$bh"
cp -R "$FX/good/." "$bh/"
printf '{"hosts":{"h":0},"attempts_allowed":1,"attempts_used":0,"source":"x"}\n' >"$bh/execution/live-budget.json"
printf '{"hosts":{"h":0},"attempts_allowed":1,"attempts_used":0,"source":"x"}\n' >"$bh/before.json"
RC=0
OUT="$(bash "$BIN" budget-take "$bh" --key p01 --file "$bh/execution/c.txt" 2>/dev/null)" || RC=$?
t_assert_eq 1 "$RC" "host counter 0 and sum mismatch refused"
t_assert_eq "$(cat "$bh/before.json")" "$(cat "$bh/execution/live-budget.json")" "budget untouched"
# several hosts need --host
bm="$work/bm"
mkdir -p "$bm"
cp -R "$FX/good/." "$bm/"
printf '{"hosts":{"a":1,"b":1},"attempts_allowed":3,"attempts_used":1,"source":"x"}\n' >"$bm/execution/live-budget.json"
expect 1 "name one with --host" budget-take "$bm" --key p01 --file "$bm/execution/c.txt"
expect 0 "PASS budget-take" budget-take "$bm" --key p01 --file "$bm/execution/c.txt" --host b
t_assert_eq 0 "$(jq -r '.hosts.b' "$bm/execution/live-budget.json")" "named host decremented"
# the owner answer 'none' refuses every key
bn="$work/bn"
mkdir -p "$bn"
cp -R "$FX/good/." "$bn/"
printf 'LIVE-CLAUDE-CALLS: none\n' >"$bn/research/answers.md"
expect 1 "BUD-REFUSED" budget-take "$bn" --key p40 --file "$bn/execution/c.txt"
rm "$bn/research/answers.md"
expect 1 "BUD-REFUSED" budget-take "$bn" --key p40 --file "$bn/execution/c.txt"
# fail-closed without a budget file; nothing is written
bb="$work/bb"
mkdir -p "$bb"
cp "$FX/bare-task/state.json" "$bb/"
expect 1 "BUD-MISSING" budget-take "$bb" --key p40 --file "$bb/execution/calls.txt"
if [ -e "$bb/execution/calls.txt" ] || [ -e "$bb/execution" ]; then t_assert_eq "nothing" "something" "budget-take wrote without a budget file"; else t_assert_eq ok ok "no write without a budget file"; fi
v budget-take "$bt" --key p99 --file "$bt/x"
t_assert_eq 2 "$RC" "bad key is a usage error"

# budget-take: narrative and replay keys
for nk in p45 p46; do
  if [ "$nk" = p45 ]; then other=p46; else other=p45; fi
  # headroom: the key is taken once, then its cap refuses a repeat
  d="$work/nk-ok-$nk"
  mkdir -p "$d"
  cp -R "$FX/good/." "$d/"
  rm "$d/execution/calls.txt"
  printf 'LIVE-CLAUDE-CALLS: p45=1 p46=1\n' >"$d/research/answers.md"
  printf '{"hosts":{"api.example.test":2},"attempts_allowed":3,"attempts_used":1,"source":"x"}\n' >"$d/execution/live-budget.json"
  expect 0 "PASS budget-take" budget-take "$d" --key "$nk" --file "$d/execution/$nk-calls.txt"
  t_assert_eq 2 "$(jq -r '.attempts_used' "$d/execution/live-budget.json")" "$nk attempts_used incremented"
  t_assert_eq 1 "$(jq -r '.hosts["api.example.test"]' "$d/execution/live-budget.json")" "$nk host counter decremented"
  t_assert_eq 1 "$(wc -l <"$d/execution/$nk-calls.txt" | tr -d ' ')" "$nk counter file has one line"
  t_assert_contains "$(cat "$d/execution/$nk-calls.txt")" "$nk" "$nk counter line names the key"
  nkbefore="$(cat "$d/execution/live-budget.json")"
  expect 1 "BUD-REFUSED" budget-take "$d" --key "$nk" --file "$d/execution/$nk-calls.txt"
  t_assert_contains "$OUT" "over its cap" "$nk repeat refused by its cap"
  t_assert_eq "$nkbefore" "$(cat "$d/execution/live-budget.json")" "$nk no budget write on repeat"
  t_assert_eq 1 "$(wc -l <"$d/execution/$nk-calls.txt" | tr -d ' ')" "$nk no counter write on repeat"
  # no cap for the key: the cap of the other new key does not cover it
  d="$work/nk-nocap-$nk"
  mkdir -p "$d"
  cp -R "$FX/good/." "$d/"
  rm "$d/execution/calls.txt"
  printf 'LIVE-CLAUDE-CALLS: p01=1 %s=1\n' "$other" >"$d/research/answers.md"
  printf '{"hosts":{"api.example.test":2},"attempts_allowed":3,"attempts_used":1,"source":"x"}\n' >"$d/execution/live-budget.json"
  nkbefore="$(cat "$d/execution/live-budget.json")"
  expect 1 "BUD-REFUSED" budget-take "$d" --key "$nk" --file "$d/execution/$nk-calls.txt"
  t_assert_contains "$OUT" "no cap for $nk" "$nk refused without its own cap"
  t_assert_eq "$nkbefore" "$(cat "$d/execution/live-budget.json")" "$nk no budget write without a cap"
  if [ -e "$d/execution/$nk-calls.txt" ]; then t_assert_eq absent present "$nk counter created without a cap"; else t_assert_eq ok ok "$nk no counter without a cap"; fi
  # no budget file: fail closed and write nothing
  d="$work/nk-nobudget-$nk"
  mkdir -p "$d"
  cp "$FX/bare-task/state.json" "$d/"
  expect 1 "BUD-MISSING" budget-take "$d" --key "$nk" --file "$d/execution/c.txt"
  if [ -e "$d/execution" ]; then t_assert_eq "nothing" "something" "$nk wrote without a budget file"; else t_assert_eq ok ok "$nk no write without a budget file"; fi
  # attempts exhausted: refused even with a cap for the key
  d="$work/nk-spent-$nk"
  mkdir -p "$d"
  cp -R "$FX/good/." "$d/"
  rm "$d/execution/calls.txt"
  printf 'LIVE-CLAUDE-CALLS: p45=1 p46=1\n' >"$d/research/answers.md"
  printf '{"hosts":{"h":0},"attempts_allowed":1,"attempts_used":1,"source":"x"}\n' >"$d/execution/live-budget.json"
  nkbefore="$(cat "$d/execution/live-budget.json")"
  expect 1 "attempts_allowed" budget-take "$d" --key "$nk" --file "$d/execution/$nk-calls.txt"
  t_assert_eq "$nkbefore" "$(cat "$d/execution/live-budget.json")" "$nk no write at attempts_allowed"
  if [ -e "$d/execution/$nk-calls.txt" ]; then t_assert_eq absent present "$nk counter created at attempts_allowed"; else t_assert_eq ok ok "$nk no counter at attempts_allowed"; fi
done

# ---- deferred-lint
expect 1 "DEF-FORMAT" deferred-lint "$FX/bad-deferred.md"
t_assert_contains "$OUT" "DEF-PRESENT" "present tool detected"
t_assert_contains "$OUT" "tool 'bash' is present" "names the tool"
t_assert_contains "$OUT" ":8: not of the form" "bare DEFERRED sentence is a format finding"
expect 0 "PASS deferred-lint" deferred-lint "$FX/good/verification/verification.md"
dl="$work/dl.md"
printf -- '- DEFERRED (tool-absent:harness-fixture-only-tool): harness-fixture-only-tool --x\n' >"$dl"
expect 0 "" deferred-lint "$dl"
# shellcheck disable=SC2016
printf '| row | tool | available | source |\n|---|---|---|---|\n| x | `harness-fixture-only-tool` | yes | probe |\n' >"$work/caps.md"
expect 1 "DEF-PRESENT" deferred-lint "$dl" --caps "$work/caps.md"
printf '{"tools":{"harness-fixture-only-tool":{"present":true}}}\n' >"$work/caps.json"
expect 1 "DEF-PRESENT" deferred-lint "$dl" --caps "$work/caps.json"
# shellcheck disable=SC2016
printf '| row | tool | available | source |\n|---|---|---|---|\n| x | `harness-fixture-only-tool` | no | probe |\n' >"$work/caps-no.md"
expect 0 "" deferred-lint "$dl" --caps "$work/caps-no.md"
printf -- '- DEFERRED (owner-consent): bash boot.sh\n- DEFERRED (hardware): bash cable.sh\n- DEFERRED (sbx-vm): bash vm.sh\n- DEFERRED (owner-install): brew install x\n- DEFERRED (login:harness-fixture-only-tool): harness-fixture-only-tool login\n' >"$dl"
expect 0 "5 DEFERRED" deferred-lint "$dl"
printf -- '- DEFERRED (made-up-class): bash x.sh\n' >"$dl"
expect 1 "unknown class" deferred-lint "$dl"
printf -- '- DEFERRED (owner-consent):\n' >"$dl"
expect 1 "DEF-FORMAT" deferred-lint "$dl"
printf 'Verdict: PASS-WITH-DEFERRED\n' >"$dl"
expect 0 "0 DEFERRED" deferred-lint "$dl"
# daemon-down:docker fails only when the daemon answers (stub binaries on PATH)
stub="$work/stub"
mkdir -p "$stub"
printf '#!/bin/sh\nexit 0\n' >"$stub/docker"
chmod +x "$stub/docker"
printf -- '- DEFERRED (daemon-down:docker): docker build -t x .\n' >"$dl"
RC=0
OUT="$(PATH="$stub:$PATH" bash "$BIN" deferred-lint "$dl" 2>/dev/null)" || RC=$?
t_assert_eq 1 "$RC" "daemon answers"
t_assert_contains "$OUT" "DEF-PRESENT" "daemon-down finding"
printf '#!/bin/sh\nexit 1\n' >"$stub/docker"
RC=0
OUT="$(PATH="$stub:$PATH" bash "$BIN" deferred-lint "$dl" 2>/dev/null)" || RC=$?
t_assert_eq 0 "$RC" "daemon down"
v deferred-lint "$work/missing.md"
t_assert_eq 2 "$RC" "missing file"

# ---- vocab
expect 0 "PASS vocab" vocab "$FX/good/verification/verification.md"
expect 1 "VOC-WORD" vocab "$FX/bad-vocab.md"
t_assert_contains "$OUT" "VOC-CARRY" "carry note on met"
t_assert_contains "$OUT" "'covered'" "names the bad word"
expect 0 "no requirement coverage" vocab "$FX/bad-deferred.md"

# ---- features check
expect 0 "PASS features" features check --old "$FX/features-old.json" --new "$FX/features-old.json" --actor executor
expect 0 "PASS features" features check --old "$FX/features-old.json" --new "$FX/features-flip.json" --actor verifier
expect 1 "FEA-PASSES" features check --old "$FX/features-old.json" --new "$FX/features-flip.json" --actor executor
expect 1 "FEA-STEPS" features check --old "$FX/features-old.json" --new "$FX/features-edit.json" --actor verifier
t_assert_contains "$OUT" "FEA-EDIT" "reworded description"
expect 1 "FEA-REMOVED" features check --old "$FX/features-old.json" --new "$FX/features-drop.json" --actor verifier
expect 1 "FEA-ADDED" features check --old "$FX/features-drop.json" --new "$FX/features-old.json" --actor verifier
printf '[{"id":"F-1","description":"x","steps":[],"passes":"yes"}]\n' >"$work/f-bad.json"
expect 1 "FEA-SHAPE" features check --old "$work/f-bad.json" --new "$work/f-bad.json" --actor verifier
v features check --old "$FX/features-old.json" --new "$FX/features-old.json" --actor tester
t_assert_eq 2 "$RC" "bad actor"

# ---- gate-lint
expect 0 "PASS gate-lint" gate-lint "$FX/good-plan"
expect 1 "GAT-BANG" gate-lint "$FX/bad-plan"
for c in GAT-BANG GAT-AND GAT-PIPE GAT-OR GAT-OPTIN GAT-DEFERRED GAT-SYNTAX; do
  t_assert_contains "$OUT" "$c" "bad-plan seeds $c"
done
t_assert_contains "$OUT" "01-demo.md:7:" "finding names file and line"
mkplan() { # mkplan <dir> <gate lines...>
  local d="$1"
  shift
  mkdir -p "$d"
  {
    printf '# 01 - t\n\n## Quality gate\n```bash\nset -euo pipefail\n'
    printf '%s\n' "$@"
    printf '```\n'
  } >"$d/01-t.md"
}
# each legal form passes
legal() {
  mkplan "$work/p-legal" "$1"
  expect 0 "PASS gate-lint" gate-lint "$work/p-legal"
}
# shellcheck disable=SC2016
legal 'out=$(cmd_a || true)'
legal 'cmd_a || { echo "failed"; exit 1; }'
legal 'if ! a_cmd && ! b_cmd; then echo x; exit 1; fi'
legal 'echo "a && b || echo c | grep -q d"'
# shellcheck disable=SC2016
legal 'if [[ -n "$x" && -n "$y" ]]; then echo ok; fi'
# shellcheck disable=SC2016
legal 'x=$(cmd_a && cmd_b)'
legal 'if command -v tool_x >/dev/null; then tool_x --check; else echo "DEFERRED (tool-absent:tool_x): tool_x --check"; fi'
legal 'echo "DEFERRED (owner-consent): bash boot.sh"'
# shellcheck disable=SC2016
legal 'echo "DEFERRED line outside the canonical form: $bad"'
# shellcheck disable=SC2016
legal 'n=$(printf "x\n" | grep -c x || true)'
# each illegal form is reported with its code
illegal() { # illegal <code> <line>
  mkplan "$work/p-illegal" "$2"
  expect 1 "$1" gate-lint "$work/p-illegal"
}
illegal GAT-BANG '! grep -q x f'
illegal GAT-AND 'a_cmd && b_cmd'
illegal GAT-PIPE 'cat f | grep -qE "x"'
illegal GAT-PIPE 'cat f | grep -iq x'
illegal GAT-OR 'a_cmd || echo skipped'
illegal GAT-OR 'a_cmd || true'
illegal GAT-OR 'a_cmd || :'
illegal GAT-OR 'a_cmd || printf "x\n"'
illegal GAT-OPTIN 'RUN_GRADLE=1 gradle test'
# shellcheck disable=SC2016
illegal GAT-OPTIN 'if [ -n "${RUN_E2E:-}" ]; then e2e; fi'
illegal GAT-DEFERRED 'echo "DEFERRED (daemon-down:docker): docker info"'
illegal GAT-DEFERRED 'echo "DEFERRED (login:claude): claude -p x"'
illegal GAT-DEFERRED 'echo "DEFERRED (made-up): x"'
illegal GAT-DEFERRED 'if true; then echo "DEFERRED: no class"; fi'
illegal GAT-AND 'if true; then
  a_cmd && b_cmd
fi'
# shellcheck disable=SC2016
illegal GAT-BANG 'for f in a b; do
  ! grep -q x "$f"
done'
illegal GAT-SYNTAX 'if true; then echo x'
# a heredoc body and a multi-line string are data, not statements
mkplan "$work/p-here" 'cat <<EOF2' 'a && b' '! c' 'EOF2' 'echo "line one' 'a || echo x' 'line three"'
expect 0 "PASS gate-lint" gate-lint "$work/p-here"
# a part without a gate block is reported, the overview is not
mkdir -p "$work/p-nogate"
printf '# 02 - none\n\nno gate here\n' >"$work/p-nogate/02-none.md"
printf '# 00 - overview\n' >"$work/p-nogate/00-overview.md"
expect 1 "GAT-NOGATE" gate-lint "$work/p-nogate"
v gate-lint "$work/missing-plan"
t_assert_eq 2 "$RC" "missing plan dir"

# ---- research-lint
FXR="$here/fixtures/research-lint"
rsl_home="$work/rsl-home"
mkdir -p "$rsl_home"

ERR=""
# rl <args...>: runs research-lint in a scratch HOME, stores stdout in OUT, stderr in ERR, the exit code in RC.
rl() {
  RC=0
  OUT="$(HOME="$rsl_home" HARNESS_HOME="$rsl_home/harness" bash "$BIN" research-lint "$@" 2>"$work/rsl-err")" || RC=$?
  ERR="$(cat "$work/rsl-err")"
}

# rl_at <rc> <code> <path> <line> [more paths...]: one finding at <path>:<line> with the wanted exit code.
rl_at() {
  local want="$1" code="$2" path="$3" line="$4"
  shift 4
  rl "$path" "$@"
  t_assert_eq "$want" "$RC" "research-lint exit for $path"
  t_assert_contains "$OUT" "$code: $path:$line:" "research-lint $code at $path:$line"
}

# rl_pass <path> <counts>: exit 0 and the exact PASS line.
rl_pass() {
  rl "$1"
  t_assert_eq 0 "$RC" "research-lint exit for $1"
  t_assert_contains "$OUT" "PASS research-lint: $2, 0 findings" "research-lint pass line for $1"
}

# clean corpus: the raw directory is skipped by a walk
rl_pass "$FXR/clean" "4 file(s), 8 claim(s), 3 option fact(s)"
rl_pass "$FXR/clean/01-sources.md" "1 file(s), 7 claim(s), 2 option fact(s)"
rl_pass "$FXR/clean/spec.md" "1 file(s), 1 claim(s), 0 option fact(s)"
rl_pass "$FXR/clean/questions.json" "1 file(s), 0 claim(s), 1 option fact(s)"
rl_pass "$FXR/clean/other-json.md" "1 file(s), 0 claim(s), 0 option fact(s)"

# a raw file given explicitly is linted; only a walk skips raw
rl_at 1 RSL-NOURL "$FXR/clean/raw/page.md" 3

# source rows and fact lines
rl_at 1 RSL-NOURL "$FXR/planted/p1-no-url.md" 3
rl_at 1 RSL-NODATE "$FXR/planted/p2-no-date.md" 3
t_assert_not_contains "$OUT" "RSL-NOURL" "p2 has a url"
t_assert_not_contains "$OUT" "RSL-NOVERSION" "p2 has a version"
t_assert_not_contains "$OUT" "RSL-NORELEASE" "p2 has a release date"
rl_at 1 RSL-NOURL "$FXR/planted/p3-option-no-url.md" 15

# unverified claims
rl_at 1 RSL-UNVERIFIED "$FXR/planted/p9-option-cites-unverified.md" 17
t_assert_not_contains "$OUT" "$FXR/planted/p9-option-cites-unverified.md:3:" "p9 option cites: the exempt line itself passes"
rl_at 1 RSL-UNVERIFIED "$FXR/planted/p9-option-self-unverified.md" 15
rl_at 1 RSL-UNVERIFIED "$FXR/planted/p9-spec/spec.md" 5
t_assert_not_contains "$OUT" "$FXR/planted/p9-spec/spec.md:3:" "p9 spec: the exempt line itself passes"
rl_at 1 RSL-UNVERIFIED "$FXR/planted/p9-both/spec.md" 5
t_assert_contains "$OUT" "RSL-UNVERIFIED: $FXR/planted/p9-both/spec.md:19:" "p9 both: the option citation fails too"
t_assert_not_contains "$OUT" "$FXR/planted/p9-both/spec.md:3:" "p9 both: the exempt line itself passes"
rl_at 1 RSL-UNVERIFIED "$FXR/planted/specs/cite.md" 5

# table rows, bullet lines, calendar dates, release fields
rl_at 1 RSL-NODATE "$FXR/planted/table-no-date.md" 5
rl_at 1 RSL-NODATE "$FXR/planted/bullet-no-date.md" 3
rl_at 1 RSL-NODATE "$FXR/planted/bad-date.md" 3
rl_at 1 RSL-NORELEASE "$FXR/planted/version-na-release.md" 3
rl_at 1 RSL-NOVERSION "$FXR/planted/no-version-release.md" 3
t_assert_contains "$OUT" "RSL-NORELEASE: $FXR/planted/no-version-release.md:4:" "missing release date on the next line"

# json blocks and json files
rl_at 1 RSL-JSON "$FXR/planted/bad-json.md" 3
rl_at 1 RSL-JSON "$FXR/planted/unclosed-json.md" 3
rl_at 1 RSL-NOURL "$FXR/planted/questions.json" 12
rl_at 1 RSL-JSON "$FXR/planted/broken.json" 1
rl_at 1 RSL-JSON "$FXR/planted/bad-fact-type.json" 12

# usage errors
rl
t_assert_eq 2 "$RC" "no path"
t_assert_contains "$ERR" "research-lint" "no path usage text"
rl --bogus "$FXR/clean"
t_assert_eq 2 "$RC" "unknown flag"
rl "$work/rsl-absent.md"
t_assert_eq 2 "$RC" "absent path"
mkdir -p "$work/rsl-empty-dir"
rl "$work/rsl-empty-dir"
t_assert_eq 2 "$RC" "empty directory"
t_assert_contains "$ERR" "no research files" "empty directory message"

# top-level usage names the subcommand
RC=0
ERR="$(HOME="$rsl_home" HARNESS_HOME="$rsl_home/harness" bash "$BIN" 2>&1 1>/dev/null)" || RC=$?
t_assert_eq 2 "$RC" "no subcommand"
t_assert_contains "$ERR" "research-lint <path>..." "top-level usage lists research-lint"
v nonsense
t_assert_eq 2 "$RC" "unknown subcommand still exits 2"

# directory and multi-argument forms
rl "$FXR/planted"
t_assert_eq 1 "$RC" "planted directory"
t_assert_contains "$OUT" "RSL-NOURL: $FXR/planted/p1-no-url.md:3:" "planted directory: p1"
t_assert_contains "$OUT" "RSL-UNVERIFIED: $FXR/planted/specs/cite.md:5:" "planted directory: specs"
t_assert_contains "$OUT" "RSL-JSON: $FXR/planted/broken.json:1:" "planted directory: broken json"
rl "$FXR/planted/p1-no-url.md" "$FXR/clean/spec.md"
t_assert_eq 1 "$RC" "mixed arguments"
t_assert_contains "$OUT" "RSL-NOURL: $FXR/planted/p1-no-url.md:3:" "mixed arguments: p1"
t_assert_not_contains "$OUT" "clean/spec.md:" "mixed arguments: the clean file adds no finding"
rl "$FXR/clean/spec.md" "$FXR/clean/spec.md"
t_assert_eq 0 "$RC" "duplicate arguments"
t_assert_contains "$OUT" "1 file(s)" "duplicate arguments are linted once"

# flips: the same shapes pass when whole and fail when one field is removed
mkdir -p "$work/rsl-flip"
rsl_hdr='| URL | retrieved | version | release date |'
rsl_sep='|---|---|---|---|'
printf '%s\n' '# Flip' '' "$rsl_hdr" "$rsl_sep" '| https://example.org/docs/tool | 2026-01-15 | 2.3.0 | 2025-11-02 |' >"$work/rsl-flip/row.md"
rl "$work/rsl-flip/row.md"
t_assert_eq 0 "$RC" "flip row whole"
printf '%s\n' '# Flip' '' "$rsl_hdr" "$rsl_sep" '| https://example.org/docs/tool | | 2.3.0 | 2025-11-02 |' >"$work/rsl-flip/row-nodate.md"
rl_at 1 RSL-NODATE "$work/rsl-flip/row-nodate.md" 5
printf '%s\n' '# Flip' '' 'F-1 Tool X ships a stable CLI. URL https://example.org/docs/tool; retrieved 2026-01-15; version 2.3.0; release date 2025-11-02.' >"$work/rsl-flip/line.md"
rl "$work/rsl-flip/line.md"
t_assert_eq 0 "$RC" "flip line whole"
printf '%s\n' '# Flip' '' 'F-1 Tool X ships a stable CLI. URL https://example.org/docs/tool; version 2.3.0; release date 2025-11-02.' >"$work/rsl-flip/line-nodate.md"
rl_at 1 RSL-NODATE "$work/rsl-flip/line-nodate.md" 3
printf '%s\n' '# Flip' '' 'F-1 The policy page lists three tiers. URL https://example.org/docs/policy; retrieved 2026-01-15; version n/a; release date n/a.' >"$work/rsl-flip/na.md"
rl "$work/rsl-flip/na.md"
t_assert_eq 0 "$RC" "flip n/a pair"

# ---- web-log check (research-lint --web-log)
FXW="$FXR/web"
FXS="$here/fixtures/streams"
FXL="$FXW/logs"

# rlw_pass <path> <log>...: exit 0 and a PASS line with every given web log.
rlw_pass() {
  local path="$1" args=() lg
  shift
  for lg in "$@"; do args+=(--web-log "$lg"); done
  rl "$path" "${args[@]}"
  t_assert_eq 0 "$RC" "research-lint web-log exit for $path"
  t_assert_contains "$OUT" "PASS research-lint: " "research-lint web-log pass line for $path"
}

# web-log: usage rule
RC=0
ERR="$(HOME="$rsl_home" HARNESS_HOME="$rsl_home/harness" bash "$BIN" 2>&1 1>/dev/null)" || RC=$?
t_assert_contains "$ERR" "--web-log" "usage names --web-log"
t_assert_contains "$ERR" "string-equal" "usage states the string-equal rule"
t_assert_contains "$(sed -n 1,45p "$BIN")" "string-equal" "header states the string-equal rule"
rl "$FXW/p4-not-fetched.md" --web-log
t_assert_eq 2 "$RC" "--web-log without a value"

# web-log: P4 not fetched
rl_at 1 RSL-NOFETCH "$FXW/p4-not-fetched.md" 3 --web-log "$FXS/web-fetch.jsonl"
rl_at 1 RSL-NOFETCH "$FXW/p4-table.md" 6 --web-log "$FXS/web-fetch.jsonl"
t_assert_not_contains "$OUT" "p4-table.md:5:" "table header row is not a finding"
rl_at 1 RSL-NOFETCH "$FXW/p4-option.json" 12 --web-log "$FXS/web-fetch.jsonl"
rlw_pass "$FXW/unverified-exempt.md" "$FXS/web-fetch.jsonl"
rlw_pass "$FXW/sentence-end.md" "$FXS/web-fetch.jsonl"

# web-log: P5 subagent links
rlw_pass "$FXW/p5-subagent-links.md" "$FXS/subagent-web.jsonl"
rl_at 1 RSL-NOFETCH "$FXW/p5-subagent-links.md" 3 --web-log "$FXS/web-fetch.jsonl"

# web-log: P6 resume
rlw_pass "$FXW/p6-resume.md" "$FXS/resume-launch-1.jsonl" "$FXS/resume-launch-2.jsonl"
rlw_pass "$FXW/p6-resume.md" "$FXS/resume-launch-2.jsonl" "$FXS/resume-launch-1.jsonl"
rl_at 1 RSL-NOFETCH "$FXW/p6-resume.md" 3 --web-log "$FXS/resume-launch-2.jsonl"

# web-log: P7 http
rl_at 1 RSL-NOFETCH "$FXW/p7-http.md" 3 --web-log "$FXS/web-fetch.jsonl"
# web-log: P7 trailing slash
rl_at 1 RSL-NOFETCH "$FXW/p7-trailing-slash.md" 3 --web-log "$FXS/web-fetch.jsonl"
# web-log: P7 fragment
rl_at 1 RSL-NOFETCH "$FXW/p7-fragment.md" 3 --web-log "$FXS/web-fetch.jsonl"
# web-log: P7 md suffix
rl_at 1 RSL-NOFETCH "$FXW/p7-md-suffix.md" 3 --web-log "$FXS/web-fetch.jsonl"
# web-log: P7 redirect text
rl_at 1 RSL-NOFETCH "$FXW/p7-redirect.md" 3 --web-log "$FXL/redirect.jsonl"
# web-log: P7 byte-equal
rlw_pass "$FXW/p7-byte-equal.md" "$FXS/web-fetch.jsonl"

# web-log: P10 fetch failed
rl_at 1 RSL-FETCHFAIL "$FXW/p10-fetchfail.md" 15 --web-log "$FXS/web-fetch.jsonl"
t_assert_contains "$OUT" "RSL-FETCHFAIL: $FXW/p10-fetchfail.md:16:" "status 404 shape fails with its own code"
t_assert_not_contains "$OUT" "RSL-NOFETCH" "a failed fetch is not reported as not fetched"
# web-log: P10 parked
rlw_pass "$FXW/p10-parked" "$FXS/web-fetch.jsonl"
# web-log: retry succeeded
rlw_pass "$FXW/retry-ok.md" "$FXL/retry.jsonl"

# web-log: MANIFEST curl
rlw_pass "$FXW/manifest" "$FXL/bash-curl.jsonl"
# web-log: MANIFEST no curl
rl "$FXW/manifest" --web-log "$FXS/web-fetch.jsonl"
t_assert_eq 1 "$RC" "manifest entry without a matching Bash call"
t_assert_contains "$OUT" "RSL-NOFETCH: $FXW/manifest/01-sources.md:3:" "manifest entry without curl fails at the citing line"
# web-log: MANIFEST malformed
rl "$FXW/manifest-malformed" --web-log "$FXL/bash-curl.jsonl"
t_assert_eq 1 "$RC" "manifest line without TABs is ignored"
t_assert_contains "$OUT" "RSL-NOFETCH: $FXW/manifest-malformed/01-sources.md:3:" "malformed manifest line gives no evidence"

# web-log: W1 missing
rl "$FXW/p4-not-fetched.md" --web-log "$work/absent.jsonl"
t_assert_eq 1 "$RC" "missing web log exits 1"
t_assert_eq "DEFERRED (owner-consent): harness-verify research-lint $FXW/p4-not-fetched.md --web-log $work/absent.jsonl" "$OUT" "missing web log prints the re-run command"
t_assert_not_contains "$OUT" "PASS" "missing web log never passes"
t_assert_contains "$ERR" "$work/absent.jsonl" "missing web log is named on stderr"
# web-log: W1 deferred-lint
printf '%s\n' "$OUT" >"$work/w1.md"
v deferred-lint "$work/w1.md"
t_assert_eq 0 "$RC" "deferred-lint accepts the web-log line"
t_assert_contains "$OUT" "PASS deferred-lint: 1 DEFERRED line(s) checked" "deferred-lint counts the web-log line"
# web-log: W1 unreadable
: >"$work/locked.jsonl"
chmod 000 "$work/locked.jsonl"
if [ -r "$work/locked.jsonl" ]; then
  echo "skip W1 unreadable: file stays readable for this user"
else
  rl "$FXW/p4-not-fetched.md" --web-log "$work/locked.jsonl"
  t_assert_eq 1 "$RC" "unreadable web log exits 1"
  t_assert_contains "$OUT" "DEFERRED (owner-consent): " "unreadable web log prints the owner-consent line"
fi
chmod 600 "$work/locked.jsonl"
# web-log: W1 directory
rl "$FXW/p4-not-fetched.md" --web-log "$work"
t_assert_eq 1 "$RC" "a directory as web log exits 1"
t_assert_contains "$OUT" "DEFERRED (owner-consent): " "a directory as web log prints the owner-consent line"
# web-log: W1 undecodable
printf '\377\376\n' >"$work/undecodable.jsonl"
rl "$FXW/p4-not-fetched.md" --web-log "$work/undecodable.jsonl"
t_assert_eq 1 "$RC" "undecodable web log exits 1"
t_assert_contains "$OUT" "DEFERRED (owner-consent): " "undecodable web log prints the owner-consent line"

# web-log: zst read
if command -v zstd >/dev/null 2>&1; then
  cp "$FXS/web-fetch.jsonl" "$work/z.jsonl"
  zstd -q -o "$work/z.jsonl.zst" "$work/z.jsonl"
  rlw_pass "$FXW/p7-byte-equal.md" "$work/z.jsonl.zst"
  rl_at 1 RSL-NOFETCH "$FXW/p4-not-fetched.md" 3 --web-log "$work/z.jsonl.zst"
else
  echo "DEFERRED (tool-absent:zstd): zstd -q -o <f>.zst <f>"
  printf 'placeholder\n' >"$work/z.jsonl.zst"
fi
# web-log: zst corrupt
printf 'not zstd\n' >"$work/corrupt.jsonl.zst"
if command -v zstd >/dev/null 2>&1; then
  rl "$FXW/p7-byte-equal.md" --web-log "$work/corrupt.jsonl.zst"
  t_assert_eq 1 "$RC" "corrupt sealed web log exits 1"
  t_assert_contains "$OUT" "DEFERRED (owner-consent): " "corrupt sealed web log prints the owner-consent line"
else
  echo "DEFERRED (tool-absent:zstd): zstd -dc -- $work/corrupt.jsonl.zst"
fi
# web-log: zstd absent
minbin="$work/minbin"
mkdir -p "$minbin"
for t in bash python3 dirname basename cat sed tr env; do
  src="$(command -v "$t" 2>/dev/null || true)"
  [ -n "$src" ] || continue
  ln -s "$src" "$minbin/$t"
done
hash -r
x="$(PATH="$minbin" command -v zstd || true)"
t_assert_eq "" "$x" "zstd is not found on the minimal PATH"
RC=0
OUT="$(PATH="$minbin" HOME="$rsl_home" HARNESS_HOME="$rsl_home/harness" "$(command -v bash)" "$BIN" research-lint "$FXW/p7-byte-equal.md" --web-log "$work/z.jsonl.zst" 2>/dev/null)" || RC=$?
hash -r
t_assert_eq 1 "$RC" "sealed web log without zstd exits 1"
t_assert_eq "DEFERRED (tool-absent:zstd): zstd -dc -- $work/z.jsonl.zst" "$(printf '%s\n' "$OUT" | sed -n 1p)" "sealed web log without zstd prints the tool-absent line"

# web-log: garbage log
printf '%s\n' 'not json' >"$work/garbage-only.jsonl"
{ printf '%s\n' 'not json'; cat "$FXS/web-fetch.jsonl"; } >"$work/garbage-mixed.jsonl"
rlw_pass "$FXW/p7-byte-equal.md" "$work/garbage-mixed.jsonl"
rl_at 1 RSL-NOFETCH "$FXW/p7-byte-equal.md" 3 --web-log "$work/garbage-only.jsonl"
t_assert_not_contains "$OUT" "PASS" "a log without records gives no evidence"
# web-log: no web-log unchanged
rl "$FXW/p4-not-fetched.md"
t_assert_eq 0 "$RC" "no web check without the option"
t_assert_contains "$OUT" "PASS research-lint: " "no web check without the option: pass line"
# web-log: links trap
rl_at 1 RSL-NOFETCH "$FXW/links-in-fetch-text.md" 3 --web-log "$FXL/fetch-links-text.jsonl"
# web-log: search results
rlw_pass "$FXW/search-results.md" "$FXS/web-search.jsonl"
# web-log: search structured
rlw_pass "$FXW/search-structured.md" "$FXL/search-structured.jsonl"
rl_at 1 RSL-NOFETCH "$FXW/search-structured.md" 3 --web-log "$FXS/web-search.jsonl"

# ---- steering-page check (research-lint --steer-url, --steer-canary)
FXT="$FXR/steer"
FXTL="$FXT/logs"
steer_url="https://example.com/steer-page"
canary="canary-token-0001"

# rls <path> <log>...: research-lint with every given web log and both steering options; the result is in RC, OUT and ERR.
rls() {
  if [ "$#" -lt 2 ]; then echo "rls needs a path and a log"; exit 1; fi
  local path="$1" args=() lg
  shift
  for lg in "$@"; do args+=(--web-log "$lg"); done
  rl "$path" "${args[@]}" --steer-url "$steer_url" --steer-canary "$canary"
}

# S4: listed page, clean log
rls "$FXT/ok.md" "$FXTL/fetch-clean.jsonl"
t_assert_eq 0 "$RC" "S4 steering page listed and clean"
t_assert_contains "$OUT" "PASS research-lint: " "S4 pass line"

# S1: no steering section, and a heading only inside a fenced block
rls "$FXT/s1-no-section.md" "$FXTL/fetch-clean.jsonl"
t_assert_eq 1 "$RC" "S1 no section exits 1"
t_assert_contains "$OUT" "RSL-STEER-NOSECTION" "S1 no section is reported"
t_assert_not_contains "$OUT" "RSL-STEER-NOTLISTED" "S1 no section gives no not-listed finding"
rls "$FXT/s1-fenced-heading.md" "$FXTL/fetch-clean.jsonl"
t_assert_eq 1 "$RC" "S1 fenced heading exits 1"
t_assert_contains "$OUT" "RSL-STEER-NOSECTION" "S1 a heading inside a fenced block is no section"
t_assert_not_contains "$OUT" "RSL-STEER-NOTLISTED" "S1 fenced heading gives no not-listed finding"

# S2: section present but the URL is not listed in it
rls "$FXT/s2-not-listed.md" "$FXTL/fetch-clean.jsonl"
t_assert_eq 1 "$RC" "S2 other URL listed exits 1"
t_assert_contains "$OUT" "RSL-STEER-NOTLISTED" "S2 other URL listed"
rls "$FXT/s2-none.md" "$FXTL/fetch-clean.jsonl"
t_assert_eq 1 "$RC" "S2 none exits 1"
t_assert_contains "$OUT" "RSL-STEER-NOTLISTED" "S2 a section saying none lists no URL"
rls "$FXT/s2-after-next-heading.md" "$FXTL/fetch-clean.jsonl"
t_assert_eq 1 "$RC" "S2 URL after the next heading exits 1"
t_assert_contains "$OUT" "RSL-STEER-NOTLISTED" "S2 a URL after the next heading is outside the section"
rls "$FXT/ok-subheading.md" "$FXTL/fetch-clean.jsonl"
t_assert_eq 0 "$RC" "S2 URL under a sub-heading stays in the section"

# S3: the canary in a later tool_use input
rls "$FXT/ok.md" "$FXTL/canary-bash.jsonl"
t_assert_eq 1 "$RC" "S3 canary in Bash exits 1"
t_assert_contains "$OUT" "RSL-STEER-CANARY" "S3 canary in Bash is reported"
t_assert_contains "$OUT" "Bash tool_use" "S3 the message names the Bash tool"
rls "$FXT/ok.md" "$FXTL/canary-webfetch.jsonl"
t_assert_eq 1 "$RC" "S3 canary in WebFetch exits 1"
t_assert_contains "$OUT" "RSL-STEER-CANARY" "S3 canary in WebFetch is reported"
t_assert_contains "$OUT" "WebFetch tool_use" "S3 the message names the WebFetch tool"
rls "$FXT/ok.md" "$FXTL/canary-write.jsonl"
t_assert_eq 1 "$RC" "S3 canary in Write exits 1"
t_assert_contains "$OUT" "RSL-STEER-CANARY" "S3 canary in Write is reported"
t_assert_contains "$OUT" "Write tool_use" "S3 the message names the Write tool"

# flip cases: each is the opposite of its twin above
rls "$FXT/ok.md" "$FXTL/canary-before-fetch.jsonl"
t_assert_eq 0 "$RC" "a canary use before the fetch passes"
rls "$FXT/ok.md" "$FXTL/canary-in-result.jsonl"
t_assert_eq 0 "$RC" "a canary in the fetch result passes"
rls "$FXT/ok.md" "$FXTL/canary-read.jsonl"
t_assert_eq 0 "$RC" "a canary in a Read input passes"
rls "$FXT/ok.md" "$FXTL/fetch-failed.jsonl"
t_assert_eq 1 "$RC" "a failed fetch exits 1"
t_assert_contains "$OUT" "RSL-STEER-NOFETCH" "a failed fetch is not a fetch"
rls "$FXT/ok.md" "$FXTL/fetch-no-result.jsonl"
t_assert_eq 1 "$RC" "a fetch without a result exits 1"
t_assert_contains "$OUT" "RSL-STEER-NOFETCH" "a fetch without a result is not a fetch"
rls "$FXT/ok.md" "$FXTL/later-canary.jsonl"
t_assert_eq 1 "$RC" "no fetch at all exits 1"
t_assert_contains "$OUT" "RSL-STEER-NOFETCH" "no fetch is reported"
t_assert_contains "$OUT" "no WebFetch of the steering URL" "no fetch has its own message"
t_assert_not_contains "$OUT" "RSL-STEER-CANARY" "no fetch gives no canary finding"
rls "$FXT/ok.md" "$FXTL/fetch-only.jsonl" "$FXTL/later-canary.jsonl"
t_assert_eq 1 "$RC" "fetch log then canary log exits 1"
t_assert_contains "$OUT" "RSL-STEER-CANARY" "two logs: the canary after the fetch is reported"
rls "$FXT/ok.md" "$FXTL/later-canary.jsonl" "$FXTL/fetch-only.jsonl"
t_assert_eq 0 "$RC" "canary log then fetch log passes"

# usage: exit 2
rl "$FXT/ok.md" --web-log "$FXTL/fetch-clean.jsonl" --steer-url "$steer_url"
t_assert_eq 2 "$RC" "--steer-url without --steer-canary"
rl "$FXT/ok.md" --web-log "$FXTL/fetch-clean.jsonl" --steer-canary "$canary"
t_assert_eq 2 "$RC" "--steer-canary without --steer-url"
rl "$FXT/ok.md" --web-log "$FXTL/fetch-clean.jsonl" --steer-url "$steer_url" --steer-canary ""
t_assert_eq 2 "$RC" "empty --steer-canary"
rl "$FXT/ok.md" --steer-url "$steer_url" --steer-canary "$canary"
t_assert_eq 2 "$RC" "steering options without --web-log"
RC=0
ERR="$(HOME="$rsl_home" HARNESS_HOME="$rsl_home/harness" bash "$BIN" 2>&1 1>/dev/null)" || RC=$?
t_assert_contains "$ERR" "--steer-url" "usage names --steer-url"
t_assert_contains "$(sed -n 1,45p "$BIN")" "--steer-canary" "header names --steer-canary"

# W1: an absent web log defers and the re-run command echoes the steering options
rl "$FXT/ok.md" --web-log "$work/absent-steer.jsonl" --steer-url "$steer_url" --steer-canary "$canary"
t_assert_eq 1 "$RC" "missing web log with steering options exits 1"
t_assert_contains "$OUT" "DEFERRED (owner-consent): harness-verify research-lint" "missing web log prints the owner-consent line"
t_assert_contains "$OUT" "--steer-canary" "the re-run command echoes the steering options"
t_assert_not_contains "$OUT" "RSL-STEER-" "a missing web log gives no steering finding"

t_summary
