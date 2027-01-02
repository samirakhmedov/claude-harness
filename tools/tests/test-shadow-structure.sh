#!/usr/bin/env bash
# Structure and behaviour tests for tools/e2e/shadow-run.sh. No model call is ever made: a fake claude on PATH
# records every invocation, and the script is run only without --live (the --live runs below are all refused
# before any call). TASK_DIR points at a scratch task directory; the real task directory is never read.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"

S="$root/tools/e2e/shadow-run.sh"
BASH_BIN="${BASH:-bash}"
work="$(t_tmpdir)"

has() { # label pattern file: fixed-string presence
  if grep -qF -- "$2" "$3"; then t_assert_eq 0 0 "$1"; else t_assert_eq present absent "$1 [$2]"; fi
}
hasre() { # label ERE file
  if grep -qE -- "$2" "$3"; then t_assert_eq 0 0 "$1"; else t_assert_eq present absent "$1 [$2]"; fi
}
lineno() { # fixed-string file [from-line]: first matching line number at or after from-line, 0 when none
  grep -nF -- "$1" "$2" | awk -F: -v from="${3:-1}" '$1 >= from {print $1; exit}' | { read -r n || n=0; echo "${n:-0}"; }
}

# ---- syntax and static structure
t_assert_exit 0 "$BASH_BIN" -n "$S"
t_assert_exit 0 bash "$root/tools/check-portability.sh" "$S"
for label in doctor-write-require V11-offline V11-hook-offline ledger-audit-build-preflight-12 ledger-audit-cumulative-12 \
  D9-plan-in-spec-window D8-close-line light-profile-closes session-model-warn ladder-check ladder-check-strict plugins-validate \
  core-without-testing-plugin core-with-testing-plugin pool-smoke-loopback parity real-driver-probes; do
  has "label $label" "$label" "$S"
done
# shellcheck disable=SC2016 # literal pattern
has "conformance label pattern" 'conformance-$n' "$S"
has "all four conformance runs" 'for n in loopback android ios web' "$S"
has "driver run stages" '--stages task,build,release' "$S"
has "live.md guard message" "live.md exists: a live run is never repeated automatically" "$S"
has "--no-legacy branch" "--no-legacy" "$S"
has "owner precondition" "OWNER-CLAUDEMD-REVIEWED" "$S"
has "budget-take present" "budget-take" "$S"
has "driver budget options" "--budget-file" "$S"
has "driver budget task dir" "--budget-task-dir" "$S"
has "driver budget key" "--budget-key p40" "$S"
has "driver dollar cap" "--max-usd" "$S"
# shellcheck disable=SC2016 # literal pattern
has "the shared run helpers are sourced" '. "$P/lib/run-common.sh"' "$S"
# shellcheck disable=SC2016 # literal pattern
has "build denials are read per launch" 's_denials_stage "$ud/build"' "$S"
# shellcheck disable=SC2016 # literal pattern
has "release denials are read per launch" 's_denials_stage "$ud/release"' "$S"
if grep -qE 'build\.stdout\.jsonl|release\.stdout\.jsonl' "$S"; then
  t_assert_eq absent present "the single-file stage stream names are gone"
else
  t_assert_eq 0 0 "the single-file stage stream names are gone"
fi
bare='--[b]are'
skip='dangerously-[s]kip-permissions'
if grep -nE -- "$bare|$skip" "$S" >/dev/null; then t_assert_eq clean found "forbidden claude flag"; else t_assert_eq 0 0 "no forbidden claude flag"; fi

# the live section: budget-take comes before the one direct claude invocation
# shellcheck disable=SC2016 # literal pattern
take="$(lineno 'budget-take "$TD" --key p40' "$S")"
call="$(lineno 'claude --plugin-dir' "$S")"
if [ "$take" -gt 0 ] && [ "$call" -gt "$take" ]; then t_assert_eq 0 0 "budget-take precedes the claude call"; else t_assert_eq ordered "take=$take call=$call" "budget-take precedes the claude call"; fi
t_assert_eq 1 "$(grep -c 'claude --plugin-dir' "$S")" "exactly one direct claude invocation"

# h_timeout is a shell function and cannot be started through env (a live call once failed that way)
if grep -nE 'env[^|;&]*h_timeout' "$S" >/dev/null; then t_assert_eq clean found "h_timeout is not started through env"; else t_assert_eq 0 0 "h_timeout is not started through env"; fi
# the driver and the direct claude call run without the caller's ambient WORKTREE and TASK_DIR
t_assert_eq 2 "$(grep -cE 'env -u WORKTREE -u TASK_DIR HARNESS_HOME=.*HARNESS_RUN_STAGE_TIMEOUT_S' "$S" || true)" "the driver (live run and resume) is started with WORKTREE and TASK_DIR removed"
has "resume mode flag" '--live-resume)' "$S"
has "the doctor check does not depend on the host disk" 'rn px HARNESS_FAKE_FREE_BYTES=100000000000 harness-doctor check' "$S"
has "resume stages" '--stages build,release' "$S"
has "resume marker" 'LIVE-RESUME-USED' "$S"
has "resume labels" 'driver-run-light-resume-build' "$S"
has "resume labels release" 'driver-run-light-resume-release' "$S"
# the marker is written before the driver is started
mk="$(lineno 'live_line "LIVE-RESUME-USED' "$S")"
# shellcheck disable=SC2016 # literal pattern
dr="$(lineno 'bash "$P/bin/harness-run" --task "$id" --stages build,release' "$S")"
if [ "$mk" -gt 0 ] && [ "$dr" -gt "$mk" ]; then t_assert_eq 0 0 "the resume marker precedes the driver start"; else t_assert_eq ordered "mk=$mk dr=$dr" "the resume marker precedes the driver start"; fi
t_assert_eq 1 "$(grep -cE 'unset WORKTREE TASK_DIR && export HARNESS_HOME' "$S" || true)" "the direct claude subshell unsets WORKTREE and TASK_DIR"
# stream helpers on an empty stream print nothing (a missing result must not look like a result)
helpers="$work/helpers.sh"
awk '/^s_(init|result|cost|tool_uses)\(\)/' "$S" >"$helpers"
: >"$work/empty.jsonl"
# shellcheck source=/dev/null
t_assert_eq "" "$(. "$helpers"; s_result "$work/empty.jsonl")" "no result event on an empty stream"
# shellcheck source=/dev/null
t_assert_eq 0 "$(. "$helpers"; s_cost "$work/empty.jsonl")" "cost 0 on an empty stream"
printf '%s\n' '{"type":"system","subtype":"init","session_id":"x","plugins":[]}' '{"type":"result","total_cost_usd":0.25,"num_turns":3}' >"$work/two.jsonl"
# shellcheck source=/dev/null
t_assert_eq 0.25 "$(. "$helpers"; s_cost "$work/two.jsonl")" "cost of the result event"
# shellcheck source=/dev/null
t_assert_eq 0 "$(. "$helpers"; s_tool_uses "$work/two.jsonl")" "no tool_use in a stream without assistant events"

# the per-launch denial reader: distinct denials over every launch of a stage, plain or sealed
stage_helper="$work/stage_helper.sh"
awk '/^s_denials_stage\(\) \{/{f=1} f{print} f && /^}/{exit}' "$S" >"$stage_helper"
t_assert_eq yes "$([ -s "$stage_helper" ] && echo yes || echo no)" "stage denial helper extracted"
denials_helper="$work/denials_helper.sh"
awk '/^s_denials\(\)/' "$S" >"$denials_helper"
t_assert_eq yes "$([ -s "$denials_helper" ] && echo yes || echo no)" "one-file denial helper extracted"
tmpd="$work/tmpd"
mkdir -p "$tmpd" "$work/stages" "$work/home" "$work/harness-home" "$work/plain"
# shellcheck source=/dev/null
den() { ( export TMPDIR="$tmpd" HOME="$work/home" HARNESS_HOME="$work/harness-home"; . "$root/plugins/harness/lib/portable.sh"; . "$root/plugins/harness/lib/run-common.sh"; . "$work/stage_helper.sh"; s_denials_stage "$1" ); }
ev_a='{"type":"result","permission_denials":[{"tool_name":"Bash","tool_use_id":"toolu_a"}]}'
ev_b='{"type":"result","permission_denials":[{"tool_name":"Bash","tool_use_id":"toolu_b"}]}'
ev_sys='{"type":"system","subtype":"init","session_id":"x","plugins":[]}'
# legacy file: the old one-file helper and the stage helper agree
mkdir -p "$work/stages/legacy"
printf '%s\n' "$ev_sys" "$ev_a" >"$work/stages/legacy/build.stdout.jsonl"
# shellcheck source=/dev/null
t_assert_eq 1 "$(. "$work/denials_helper.sh"; s_denials "$work/stages/legacy/build.stdout.jsonl")" "the one-file helper counts the legacy stream"
t_assert_eq 1 "$(den "$work/stages/legacy/build" 2>/dev/null)" "a legacy single stream counts like the one-file helper"
# a stage without any launch file
mkdir -p "$work/stages/none"
t_assert_eq 0 "$(den "$work/stages/none/release" 2>/dev/null)" "a stage with no launch file has no denials"
# a launch holding only a system event
mkdir -p "$work/stages/sysonly"
printf '%s\n' "$ev_sys" >"$work/stages/sysonly/build.001.stdout.jsonl"
t_assert_eq 0 "$(den "$work/stages/sysonly/build" 2>/dev/null)" "a launch without a result event has no denials"
# plain launch files only
mkdir -p "$work/stages/plain2"
printf '%s\n' "$ev_a" >"$work/stages/plain2/build.001.stdout.jsonl"
printf '%s\n' "$ev_b" >"$work/stages/plain2/build.002.stdout.jsonl"
t_assert_eq 2 "$(den "$work/stages/plain2/build" 2>/dev/null)" "two plain launches add their denials"
if command -v zstd >/dev/null 2>&1; then
  printf '%s\n' "$ev_a" >"$work/plain/a"
  printf '%s\n' "$ev_b" >"$work/plain/b"
  mkdir -p "$work/stages/two" "$work/stages/repeat" "$work/stages/mixed" "$work/stages/corrupt"
  zstd -q -c <"$work/plain/a" >"$work/stages/two/build.001.stdout.jsonl.zst"
  zstd -q -c <"$work/plain/b" >"$work/stages/two/build.002.stdout.jsonl.zst"
  t_assert_eq 2 "$(den "$work/stages/two/build" 2>/dev/null)" "two sealed launches add their denials"
  zstd -q -c <"$work/plain/a" >"$work/stages/repeat/build.001.stdout.jsonl.zst"
  zstd -q -c <"$work/plain/a" >"$work/stages/repeat/build.002.stdout.jsonl.zst"
  t_assert_eq 1 "$(den "$work/stages/repeat/build" 2>/dev/null)" "a denial repeated in a later launch counts once"
  printf '%s\n' "$ev_a" >"$work/stages/mixed/build.001.stdout.jsonl"
  zstd -q -c <"$work/plain/b" >"$work/stages/mixed/build.002.stdout.jsonl.zst"
  t_assert_eq 2 "$(den "$work/stages/mixed/build" 2>/dev/null)" "a plain and a sealed launch add their denials"
  printf 'this is not a zstd archive\n' >"$work/stages/corrupt/build.001.stdout.jsonl.zst"
  t_assert_eq unreadable "$(den "$work/stages/corrupt/build" 2>/dev/null)" "a corrupt sealed launch is unreadable"
  # zstd absent: a PATH that holds the other tools but not zstd
  stub="$work/stub"
  den_nozstd() { ( hash -r; den "$1" ); } # the command hash of the caller must not still know zstd
  mkdir -p "$stub"
  for tool in jq mktemp rm sort cat tr awk; do ln -s "$(command -v "$tool")" "$stub/$tool"; done
  t_assert_eq unreadable "$(PATH="$stub" den_nozstd "$work/stages/two/build" 2>"$work/absent.err")" "a sealed launch without zstd is unreadable"
  t_assert_contains "$(cat "$work/absent.err")" "DEFERRED (tool-absent:zstd)" "the missing zstd is reported as deferred"
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-shadow-structure.sh"
fi
# no helper call may leave its temp file behind (every call above ran with TMPDIR set to the scratch directory)
t_assert_eq yes "$([ -d "$tmpd" ] && echo yes || echo no)" "the scratch temp directory exists"
left="$(find "$tmpd" -name 'rc-stage.*')"
t_assert_eq "" "$left" "no temp file is left behind"

# the light-profile-closes block: owner-checks, budget, audit before the record, the record, audit after, status
blk="$work/block.txt"
awk '/^chk_light_closes\(\) \{/{f=1} f{print} f && /^}/{exit}' "$S" >"$blk"
t_assert_eq yes "$([ -s "$blk" ] && echo yes || echo no)" "light-profile-closes block extracted"
# shellcheck disable=SC2016 # literal pattern
a="$(lineno 'harness-verify owner-checks "$d"' "$blk")"
# shellcheck disable=SC2016 # literal pattern
b="$(lineno 'harness-verify budget "$d"' "$blk" "$a")"
# shellcheck disable=SC2016 # literal pattern
c="$(lineno 'harness-ladder audit --task-dir "$d" --stage release' "$blk" "$b")"
r="$(lineno 'release.close done --reason close --stage release' "$blk" "$c")"
# shellcheck disable=SC2016 # literal pattern
d2="$(lineno 'harness-ladder audit --task-dir "$d" --stage release' "$blk" "$((r + 1))")"
st="$(lineno 'status=done phases.flow_release.status=done --stage release' "$blk" "$d2")"
if [ "$a" -gt 0 ] && [ "$b" -gt "$a" ] && [ "$c" -gt "$b" ] && [ "$r" -gt "$c" ] && [ "$d2" -gt "$r" ] && [ "$st" -gt "$d2" ]; then
  t_assert_eq 0 0 "close order in the fixture"
else
  t_assert_eq ordered "a=$a b=$b c=$c r=$r d=$d2 s=$st" "close order in the fixture"
fi
has "owner-checks spelled for the gate greps" 'harness-verify owner-checks' "$S"
hasre "budget spelled for the gate greps" 'harness-verify budget( |$)' "$S"

# no write target outside the shadow directory and the scratch dirs
# shellcheck disable=SC2016 # literal pattern
if grep -nE '>>?[[:space:]]*"?\$(TD|WT|P|PT|PROJ_ROOT)/' "$S" >/dev/null; then
  t_assert_eq clean found "no redirection into the task, worktree or plugin directories"
else
  t_assert_eq 0 0 "no redirection into the task, worktree or plugin directories"
fi

# ---- behaviour with a fake claude that records its invocations
fakebin="$work/fakebin"
mkdir -p "$fakebin"
cat >"$fakebin/claude" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_CLAUDE_LOG"
case "${1:-}" in
  --version | -v) echo "2.1.322 (Claude Code)" ;;
  auth) echo '{"loggedIn": true}' ;;
  plugin) echo "validated (fake)" ;;
esac
exit 0
FAKE
chmod +x "$fakebin/claude"
export FAKE_CLAUDE_LOG="$work/claude.log"
: >"$FAKE_CLAUDE_LOG"

mk_td() { # name with-owner-lines(yes|no) with-review(yes|no)
  local td="$work/$1/.tasks/ABC-001-fixture-task"
  mkdir -p "$td/research" "$td/execution"
  if [ "$3" = yes ]; then printf 'OWNER-CLAUDEMD-REVIEWED: test\n' >"$td/research/answers.md"; else printf 'nothing\n' >"$td/research/answers.md"; fi
  if [ "$2" = yes ]; then printf 'LIVE-CLAUDE-CALLS: p01=1 p40=2 usd40=1 p44=1\n' >>"$td/research/answers.md"; fi
  printf '{"hosts": {"h": 3}, "attempts_allowed": 4, "attempts_used": 1, "source": "fixture"}\n' >"$td/execution/live-budget.json"
  printf '%s\n' "$td"
}
sha() { shasum -a 256 <"$1" | awk '{print $1}'; }

TD1="$(mk_td one yes yes)"
mkdir -p "$TD1/execution/shadow"
printf 'PASS V9: fixture line one cost_usd=0.01\nPASS V11-live: fixture line two\nNOTE V11-live: a note line\n' >"$TD1/execution/shadow/live.md"
before="$(sha "$TD1/execution/shadow/live.md")"
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD1" "$BASH_BIN" "$S" 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "offline run exits 0"
t_assert_eq "$before" "$(sha "$TD1/execution/shadow/live.md")" "an offline run leaves live.md byte-identical"
t_assert_eq yes "$([ -s "$TD1/execution/shadow/report.md" ] && echo yes || echo no)" "report.md assembled"
t_assert_eq yes "$([ -s "$TD1/execution/shadow/offline.md" ] && echo yes || echo no)" "offline.md written"
t_assert_eq yes "$([ -s "$TD1/execution/shadow/parity.md" ] && echo yes || echo no)" "parity.md written"
miss=0
while IFS= read -r l; do
  if [ -n "$l" ] && ! grep -qxF -- "$l" "$TD1/execution/shadow/report.md"; then miss=$((miss + 1)); fi
done <"$TD1/execution/shadow/live.md"
t_assert_eq 0 "$miss" "report.md carries every live.md line verbatim"
t_assert_contains "$(cat "$TD1/execution/shadow/report.md")" "READY FOR CUTOVER:" "report ends with a verdict"
t_assert_contains "$OUT" "PASS V11-offline" "offline labels printed"
t_assert_contains "$OUT" "PASS light-profile-closes" "light profile closes in the fixture"
t_assert_contains "$OUT" "PASS ledger-audit-cumulative-12" "cumulative audit reaches back to research"
t_assert_contains "$OUT" "PASS ledger-audit-build-preflight-12" "build preflight stops on a missing record"
t_assert_contains "$OUT" "PASS D9-plan-in-spec-window" "plan inside the spec window"
t_assert_contains "$OUT" "PASS D8-close-line" "release command spells the close order"
t_assert_contains "$OUT" "PASS ladder-check:" "ladder check passes"
t_assert_contains "$OUT" "PASS ladder-check-strict:" "strict ladder check passes"
t_assert_eq "" "$(printf '%s\n' "$OUT" | grep '^FAIL ' || true)" "no offline line fails"
t_assert_contains "$OUT" "PASS conformance-loopback:" "loopback driver conformance"
t_assert_contains "$OUT" "PASS conformance-web:" "web driver conformance"
# android and ios conformance need a loopback listener for their serve check
if t_can_bind; then
  t_assert_contains "$OUT" "PASS conformance-android:" "android driver conformance"
  t_assert_contains "$OUT" "PASS conformance-ios:" "ios driver conformance"
else
  t_assert_eq 1 "$(printf '%s\n' "$OUT" | grep -cxF -- 'DEFERRED (owner-consent): HARNESS_ANDROID_ASSUME_SERVER=1 bash plugins/harness-testing/bin/harness-driver-check plugins/harness-testing/drivers/android --stubs tools/tests/fixtures/drivers/android-stubs --expect-usable # conformance-android' || true)" "android conformance deferred exactly once"
  t_assert_eq 1 "$(printf '%s\n' "$OUT" | grep -cxF -- 'DEFERRED (owner-consent): HARNESS_FAKE_UNAME_S=Darwin bash plugins/harness-testing/bin/harness-driver-check plugins/harness-testing/drivers/ios --stubs tools/tests/fixtures/drivers/ios-stubs --expect-usable # conformance-ios' || true)" "ios conformance deferred exactly once"
  t_defer "android and ios driver conformance need a loopback listener" "HARNESS_TEST_ONLY=test-shadow-structure bash tools/tests/run.sh"
fi
# the deferral predicate on planted suite outputs: only a refused serve check alone may be deferred
serve_helper="$work/serve_helper.sh"
awk '/^serve_refused\(\) \{/{f=1} f{print} f && /^}/{exit}' "$S" >"$serve_helper"
t_assert_eq yes "$([ -s "$serve_helper" ] && echo yes || echo no)" "serve refusal helper extracted"
# shellcheck source=/dev/null
refused() { ( . "$serve_helper"; if serve_refused "$1" "$2" "$3"; then echo yes; else echo no; fi ); }
serve='not ok 24 - C6 serve prints one http:// or file:// URL'
other='not ok 3 - C1 planted other check'
nl=$'\n'
only_serve="$serve$nl# fail 1"
two_fail="$serve$nl$other$nl# fail 2"
only_other="$other$nl# fail 1"
t_assert_eq yes "$(refused 1 false "$only_serve")" "serve alone on a host that refuses a listener is deferred"
t_assert_eq no "$(refused 1 true "$only_serve")" "serve alone is not deferred when a listener can be opened"
t_assert_eq no "$(refused 1 "" "$only_serve")" "a missing record does not defer"
t_assert_eq no "$(refused 1 null "$only_serve")" "an unprobed capability does not defer"
t_assert_eq no "$(refused 1 false "$two_fail")" "a second failure is not deferred"
t_assert_eq no "$(refused 1 false "$only_other")" "another failing check is not deferred"
t_assert_eq no "$(refused 2 false "$only_serve")" "a crash or usage error is not deferred"
t_assert_eq no "$(refused 1 false "$serve")" "a suite without a summary is not deferred"
# zero model turns: only local plugin validation and version probes reached the fake claude
turns=0
while IFS= read -r l; do
  case "$l" in
    "plugin validate"* | "--version"* | "-v"* | "auth status"*) ;;
    "") ;;
    *) turns=$((turns + 1)) ;;
  esac
done <"$FAKE_CLAUDE_LOG"
t_assert_eq 0 "$turns" "no model-turn invocation without --live"
if grep -qE '(^| )(-p|--print)( |$)' "$FAKE_CLAUDE_LOG"; then t_assert_eq none found "no print-mode call recorded"; else t_assert_eq 0 0 "no print-mode call recorded"; fi
t_assert_eq no "$([ -e "$TD1/execution/shadow/calls.txt" ] && echo yes || echo no)" "no calls.txt without live calls"
t_assert_eq 1 "$(jq -r '.attempts_used' "$TD1/execution/live-budget.json")" "attempts_used untouched"
# scratch directories of the offline section are removed again
t_assert_eq 0 "$(find "$TD1/execution/shadow" -maxdepth 1 -name 'off.*' | wc -l | tr -d ' ')" "offline scratch directory removed"

# the offline section also passes when the build stage holds sealed per-launch streams
if command -v zstd >/dev/null 2>&1; then
  TDA="$(mk_td accept no yes)"
  mkdir -p "$TDA/execution/unattended"
  zstd -q -c <"$work/plain/a" >"$TDA/execution/unattended/build.001.stdout.jsonl.zst"
  zstd -q -c <"$work/plain/b" >"$TDA/execution/unattended/build.002.stdout.jsonl.zst"
  RC=0
  OUT="$(PATH="$fakebin:$PATH" HOME="$work/home" HARNESS_HOME="$work/harness-home" TASK_DIR="$TDA" "$BASH_BIN" "$S" 2>&1)" || RC=$?
  t_assert_eq 0 "$RC" "offline run with sealed launch streams exits 0"
  t_assert_contains "$OUT" "PASS V11-offline" "offline labels printed with sealed launch streams"
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-shadow-structure.sh"
fi

# ---- --live is refused when live.md exists, and nothing is invoked
n_before="$(wc -l <"$FAKE_CLAUDE_LOG" | tr -d ' ')"
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD1" "$BASH_BIN" "$S" --live 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "--live with an existing live.md exits 1"
t_assert_contains "$OUT" "live.md exists: a live run is never repeated automatically" "guard message"
t_assert_eq "$n_before" "$(wc -l <"$FAKE_CLAUDE_LOG" | tr -d ' ')" "the refused --live invoked nothing"
t_assert_eq "$before" "$(sha "$TD1/execution/shadow/live.md")" "the refused --live left live.md untouched"

# ---- --live without the owner line: refused with DEFERRED lines, no live.md, nothing invoked
TD2="$(mk_td two no yes)"
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD2" "$BASH_BIN" "$S" --live 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "--live without LIVE-CLAUDE-CALLS exits 1"
t_assert_contains "$OUT" "DEFERRED (owner-consent): bash tools/e2e/shadow-run.sh --live # V11-live" "deferred line printed"
t_assert_eq no "$([ -e "$TD2/execution/shadow/live.md" ] && echo yes || echo no)" "no live.md was created"
t_assert_eq "$n_before" "$(wc -l <"$FAKE_CLAUDE_LOG" | tr -d ' ')" "nothing invoked without the owner line"

# ---- missing owner review marker: nothing written
TD3="$(mk_td three yes no)"
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD3" "$BASH_BIN" "$S" 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "missing OWNER-CLAUDEMD-REVIEWED exits 1"
t_assert_contains "$OUT" "blocked-owner-claudemd-review" "blocked message"
t_assert_eq no "$([ -e "$TD3/execution/shadow" ] && echo yes || echo no)" "nothing written when the precondition fails"

# ---- --live-resume: refusals and the append-only behaviour (a fake claude, no model call)
mk_resume() { # name state-status: a task dir whose live.md describes an earlier run with a preserved scratch project
  local td k
  td="$(mk_td "$1" yes yes)"
  mkdir -p "$td/execution/shadow"
  k="$(cd "$td/execution/shadow" && pwd -P)/live.AbC123"
  mkdir -p "$k/project/.tasks/ABC-001-fixture-task"
  printf '{"task_id": "ABC-001-fixture-task", "status": "%s", "steps": {}}\n' "$2" >"$k/project/.tasks/ABC-001-fixture-task/state.json"
  printf 'PASS V9: earlier line cost_usd=0.01\nPASS V11-live: earlier line two\nFAIL driver-run-light: interrupted in build cost_usd=0.5\nNOTE driver-run-light: scratch project %s\n' "$k/project" >"$td/execution/shadow/live.md"
  printf '%s\n' "$td"
}
model_turns() { # model-turn invocations recorded so far (local validation and version probes do not count)
  local t=0 l
  while IFS= read -r l; do
    case "$l" in
      "plugin validate"* | "--version"* | "-v"* | "auth status"* | "") ;;
      *) t=$((t + 1)) ;;
    esac
  done <"$FAKE_CLAUDE_LOG"
  echo "$t"
}
# no live.md: refused with exit 2, nothing written, nothing invoked
TD5="$(mk_td five yes yes)"
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD5" "$BASH_BIN" "$S" --live-resume 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "--live-resume without live.md exits 2"
t_assert_contains "$OUT" "live.md is absent" "refusal names the missing live.md"
t_assert_eq no "$([ -e "$TD5/execution/shadow" ] && echo yes || echo no)" "a refused resume writes nothing"
# the task of the preserved project is done: refused
TD6="$(mk_resume six "done")"
b6="$(sha "$TD6/execution/shadow/live.md")"
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD6" "$BASH_BIN" "$S" --live-resume 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "--live-resume on a done task exits 2"
t_assert_contains "$OUT" "already done" "refusal names the done task"
t_assert_eq "$b6" "$(sha "$TD6/execution/shadow/live.md")" "a refused resume leaves live.md untouched"
# an exhausted budget: the marker and DEFERRED lines are appended, earlier lines stay byte-identical, nothing is invoked
TD7="$(mk_resume seven executing)"
printf 't1 p40 attempt=1 used=1/4 host=h\nt2 p40 attempt=2 used=2/4 host=h\n' >"$TD7/execution/shadow/calls.txt"
cp "$TD7/execution/shadow/live.md" "$work/live7.before"
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD7" "$BASH_BIN" "$S" --live-resume 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "--live-resume with p40 exhausted exits 1"
t_assert_contains "$(cat "$TD7/execution/shadow/live.md")" "LIVE-RESUME-USED" "the marker was appended"
t_assert_contains "$(cat "$TD7/execution/shadow/live.md")" "DEFERRED (owner-consent): bash tools/e2e/shadow-run.sh --live-resume # driver-run-light-resume-build" "the budget refusal is recorded"
t_assert_eq "$(cat "$work/live7.before")" "$(head -n "$(grep -c '' "$work/live7.before")" "$TD7/execution/shadow/live.md")" "earlier live.md lines are byte-identical after the append"
t_assert_eq 1 "$(grep -c '^LIVE-RESUME-USED' "$TD7/execution/shadow/live.md")" "exactly one marker"
t_assert_eq 0 "$(model_turns)" "the budget refusal made no model-turn invocation"
miss=0
while IFS= read -r l; do
  if [ -n "$l" ] && ! grep -qxF -- "$l" "$TD7/execution/shadow/report.md"; then miss=$((miss + 1)); fi
done <"$TD7/execution/shadow/live.md"
t_assert_eq 0 "$miss" "report.md carries every live.md line including the resume lines"
t_assert_contains "$(cat "$TD7/execution/shadow/report.md")" "READY FOR CUTOVER: no" "a FAIL line keeps the verdict at no"
# a second resume is refused once the marker exists
a7="$(sha "$TD7/execution/shadow/live.md")"
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD7" "$BASH_BIN" "$S" --live-resume 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "a second --live-resume exits 2"
t_assert_contains "$OUT" "LIVE-RESUME-USED" "refusal names the marker"
t_assert_eq "$a7" "$(sha "$TD7/execution/shadow/live.md")" "the refused second resume left live.md untouched"
t_assert_eq 0 "$(model_turns)" "no model-turn invocation by the refused second resume"
# an offline replay keeps the resume lines
RC=0
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD7" "$BASH_BIN" "$S" 2>&1)" || RC=$?
t_assert_eq "$a7" "$(sha "$TD7/execution/shadow/live.md")" "an offline replay leaves the appended live.md byte-identical"
# report verdict: PASS resume lines supersede the interrupted driver line
TD8="$(mk_resume eight executing)"
printf 'LIVE-RESUME-USED: t\nPASS driver-run-light-resume-build: fixture\nPASS driver-run-light-resume-release: fixture\n' >>"$TD8/execution/shadow/live.md"
OUT="$(PATH="$fakebin:$PATH" TASK_DIR="$TD8" "$BASH_BIN" "$S" 2>&1)" || true
t_assert_contains "$(cat "$TD8/execution/shadow/report.md")" "READY FOR CUTOVER: yes" "PASS resume lines supersede the interrupted driver line"

# ---- usage errors
RC=0
OUT="$(TASK_DIR="$TD1" "$BASH_BIN" "$S" --bogus 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "unknown option exits 2"
RC=0
OUT="$(env -u TASK_DIR "$BASH_BIN" "$S" 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "missing TASK_DIR exits 2"

t_summary
