#!/usr/bin/env bash
# Tests for the launch stream functions of plugins/harness/lib/run-common.sh: consecutive launch naming
# without overwrite, the compress-once seal order, the zstd-absent DEFERRED path and the plain-or-sealed
# reader, including the failure branches. Every case runs in scratch directories; `claude` is never called
# and no network is used. Cases that need the real zstd tool are skipped with a DEFERRED line when it is absent.
# The stage readers (classification over all launches, the recomputed stage cost and every exit of its
# embedded Python block) are covered with the fixtures of tools/tests/fixtures/launch.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$repo_root/plugins/harness/lib/run-common.sh"

work="$(t_tmpdir)"
unset HARNESS_MAX_USD_PER_RUN HARNESS_PROJECT_ROOT HARNESS_FAKE_NOW HARNESS_RUN_RETRIES || true
unset HARNESS_RUN_STAGE_TIMEOUT_S HARNESS_RUN_STUCK_MIN HARNESS_RUN_LOCKED HARNESS_RUN_PERMISSION_MODE HARNESS_NOTIFY_OS || true
unset HARNESS_RUN_NO_GATE_SHELL HARNESS_RUN_ALLOWED_TOOLS || true
export HOME="$work/home"
export HARNESS_HOME="$work/home/harness"
mkdir -p "$HARNESS_HOME"
printf '1700000000\n' >"$work/clock"
export HARNESS_RUN_CLOCK_FILE="$work/clock"

# t_same A B MESSAGE: asserts that two files hold identical bytes.
t_same() {
  if cmp -s "$1" "$2"; then
    t_assert_eq same same "$3"
  else
    t_assert_eq same different "$3"
  fi
}

have_zstd=no
if command -v zstd >/dev/null 2>&1; then have_zstd=yes; fi

# ---- consecutive naming, nothing overwritten, legacy name is the first launch
mkdir -p "$work/n"
a="$(rc_launch_next "$work/n/plan")"
printf 'first launch\n' >"$a"
b="$(rc_launch_next "$work/n/plan")"
t_assert_eq "$work/n/plan.001.stdout.jsonl" "$a" "first launch name"
t_assert_eq "$work/n/plan.002.stdout.jsonl" "$b" "second launch name"
t_assert_exit 0 test -f "$b"
t_assert_eq "first launch" "$(cat "$a")" "first launch file unchanged by the second call"
printf 'legacy\n' >"$work/n/plan.stdout.jsonl"
files="$(rc_launch_files "$work/n/plan")"
t_assert_eq "$work/n/plan.stdout.jsonl
$work/n/plan.001.stdout.jsonl
$work/n/plan.002.stdout.jsonl" "$files" "legacy file is listed first, then the launches in order"
t_assert_eq "legacy" "$(cat "$work/n/plan.stdout.jsonl")" "legacy file untouched"
rc=0
rc_seal "$work/n/plan.stdout.jsonl" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "the legacy name is refused by rc_seal"
t_assert_exit 0 test -f "$work/n/plan.stdout.jsonl"
rc=0
rc_seal "$work/n/plan.1.stdout.jsonl" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "a name with a short number is refused by rc_seal"
rc=0
rc_seal "$work/n/plan.005.stdout.jsonl" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "a missing launch file is refused by rc_seal"

# ---- the next number counts sealed launches and is decimal (008 and 009 are not octal)
mkdir -p "$work/o" "$work/o2"
: >"$work/o/plan.009.stdout.jsonl.zst"
t_assert_eq "$work/o/plan.010.stdout.jsonl" "$(rc_launch_next "$work/o/plan")" "after a sealed 009 comes 010"
: >"$work/o2/plan.008.stdout.jsonl"
t_assert_eq "$work/o2/plan.009.stdout.jsonl" "$(rc_launch_next "$work/o2/plan")" "after a plain 008 comes 009"

# ---- failure branches of the naming
mkdir -p "$work/full"
: >"$work/full/plan.999.stdout.jsonl.zst"
rc=0
err="$(rc_launch_next "$work/full/plan" 2>&1 >/dev/null)" || rc=$?
t_assert_eq 1 "$rc" "no number beyond 999"
t_assert_contains "$err" "no free launch number" "beyond 999 message"
rc=0
rc_launch_next "$work/nodir/plan" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "a missing directory is an error"
t_assert_exit 1 test -e "$work/nodir"

# ---- listing: sealed only, plain only, both copies (plain wins with a warning), no launches
mkdir -p "$work/f" "$work/f0"
: >"$work/f/plan.001.stdout.jsonl.zst"
: >"$work/f/plan.002.stdout.jsonl"
: >"$work/f/plan.003.stdout.jsonl"
: >"$work/f/plan.003.stdout.jsonl.zst"
: >"$work/f/plan.004.stdout.jsonl.bak"
out="$(rc_launch_files "$work/f/plan" 2>"$work/f.err")"
t_assert_eq "$work/f/plan.001.stdout.jsonl.zst
$work/f/plan.002.stdout.jsonl
$work/f/plan.003.stdout.jsonl" "$out" "listing prefers the plain copy and ignores other suffixes"
t_assert_contains "$(cat "$work/f.err")" "warning: both plain and sealed copy exist, reading the plain file: $work/f/plan.003.stdout.jsonl" "both copies warning"
rc=0
out="$(rc_launch_files "$work/f0/plan")" || rc=$?
t_assert_eq 0 "$rc" "no launches returns 0"
t_assert_eq "" "$out" "no launches prints nothing"

# ---- reader on a plain file, a missing path and an unreadable name
printf '{"type":"system"}\n{"type":"result"}\n' >"$work/plain.001.stdout.jsonl"
rc_stream_cat "$work/plain.001.stdout.jsonl" >"$work/plain.out"
t_same "$work/plain.001.stdout.jsonl" "$work/plain.out" "plain read is byte identical"
rc=0
err="$(rc_stream_cat "$work/none.001.stdout.jsonl" 2>&1 >/dev/null)" || rc=$?
t_assert_eq 1 "$rc" "a missing plain path returns 1"
t_assert_contains "$err" "rc_stream_cat: cannot read $work/none.001.stdout.jsonl" "missing path message"
rc=0
rc_stream_cat "$work/none.001.stdout.jsonl.zst" >/dev/null 2>&1 || rc=$?
t_assert_eq 1 "$rc" "a missing sealed path returns 1"

# ---- zstd absent: a PATH of symlinks that does not hold zstd (technique of the doctor test)
minbin="$work/minbin"
mkdir -p "$minbin"
for t in bash cat rm mkdir mv ls cmp sort head tail tr wc grep sed awk jq python3 mktemp date dirname basename; do
  src="$(command -v "$t" 2>/dev/null || true)"
  [ -n "$src" ] || continue
  ln -s "$src" "$minbin/$t"
done
hash -r
x="$(PATH="$minbin" command -v zstd || true)"
t_assert_eq "" "$x" "zstd is not found on the minimal PATH"
mkdir -p "$work/z"
f="$work/z/plan.001.stdout.jsonl"
printf '{"type":"result","n":1}\n' >"$f"
cp "$f" "$work/z/plan.001.saved"
rc=0
out="$(PATH="$minbin" rc_seal "$f")" || rc=$?
hash -r
t_assert_eq 3 "$rc" "seal without zstd returns 3"
first="${out%%$'\n'*}"
case "$first" in
  'DEFERRED (tool-absent:zstd)'*) t_assert_eq ok ok "first line is the DEFERRED line" ;;
  *) t_assert_eq 'DEFERRED (tool-absent:zstd)...' "$first" "first line is the DEFERRED line" ;;
esac
t_assert_contains "$out" ": zstd -q -o " "DEFERRED line carries the exact command"
t_assert_not_contains "$out" "SEALED" "no clean seal without zstd"
t_assert_exit 0 test -f "$f"
t_same "$f" "$work/z/plan.001.saved" "plain file untouched without zstd"
t_assert_exit 1 test -e "$f.zst"
: >"$work/z/stub.001.stdout.jsonl.zst"
rc=0
err="$(PATH="$minbin" rc_stream_cat "$work/z/stub.001.stdout.jsonl.zst" 2>&1 >/dev/null)" || rc=$?
hash -r
t_assert_eq 3 "$rc" "reading a sealed file without zstd returns 3"
case "$err" in
  'DEFERRED (tool-absent:zstd)'*) t_assert_eq ok ok "reader prints the DEFERRED line" ;;
  *) t_assert_eq 'DEFERRED (tool-absent:zstd)...' "$err" "reader prints the DEFERRED line" ;;
esac

# ---- the split classifier keeps its outputs (existing fixtures, unchanged)
RFX="$repo_root/tools/tests/fixtures/run"
t_assert_eq usage-limit "$(rc_classify "$RFX/result-limit.jsonl" "" 1 no no)" "rc_classify on the limit fixture"
t_assert_eq auth-expired "$(rc_classify "$RFX/result-auth.jsonl" "" 1 no no)" "rc_classify on the auth fixture"
t_assert_eq ok "$(rc_classify "$RFX/result-ok.jsonl" "" 0 yes no)" "rc_classify done phase first"
t_assert_eq parked "$(rc_classify "$RFX/result-ok.jsonl" "" 0 no yes)" "rc_classify parked first"
t_assert_eq failed "$(rc_classify "$RFX/result-ok.jsonl" "" 1 no no)" "rc_classify on a plain failure"
sig="$(rc_signal_text "$RFX/result-ok.jsonl")"
t_assert_eq "stage finished


success" "$sig" "rc_signal_text prints result, error, error_status and subtype lines"
t_assert_eq "usage-limit" "$(rc_classify_text "You've hit your session limit" 1 no no)" "rc_classify_text on a limit text"
t_assert_eq "auth-expired" "$(rc_classify_text "plain" 1 no no "$work/clock")" "rc_classify_text honours the marker file"

if [ "$have_zstd" = yes ]; then
  realzstd="$(command -v zstd)"

  # ---- sealing: the next number after a sealed launch, the verified seal and the plain copy gone
  mkdir -p "$work/s"
  s1="$(rc_launch_next "$work/s/plan")"
  printf '{"type":"system"}\n{"type":"result","total_cost_usd":0.5}\n' >"$s1"
  cp "$s1" "$work/s/plan.saved"
  rc=0
  out="$(rc_seal "$s1")" || rc=$?
  t_assert_eq 0 "$rc" "clean seal returns 0"
  t_assert_contains "$out" "SEALED" "clean seal line"
  t_assert_not_contains "$out" "DEFERRED" "no DEFERRED line with zstd present"
  t_assert_exit 0 zstd -tq "$s1.zst"
  t_assert_exit 1 test -e "$s1"
  zstd -dc -- "$s1.zst" >"$work/s/plan.out"
  t_same "$work/s/plan.saved" "$work/s/plan.out" "sealed copy decompresses to the original bytes"
  t_assert_eq "$work/s/plan.002.stdout.jsonl" "$(rc_launch_next "$work/s/plan")" "the number after a sealed launch"
  t_assert_eq "$s1.zst" "$(rc_launch_files "$work/s/plan" | head -n 1)" "listing shows the sealed copy"

  # ---- the reader returns the same bytes for the plain file and for its sealed copy
  rc_stream_cat "$s1.zst" >"$work/s/plan.cat"
  t_same "$work/s/plan.saved" "$work/s/plan.cat" "sealed read equals the plain bytes"

  # ---- a second seal with the sealed copy still present is refused and leaves it alone
  cp "$s1.zst" "$work/s/plan.zst.saved"
  cp "$work/s/plan.saved" "$s1"
  rc=0
  rc_seal "$s1" >/dev/null 2>&1 || rc=$?
  t_assert_eq 1 "$rc" "seal refuses to overwrite an existing sealed copy"
  t_same "$work/s/plan.zst.saved" "$s1.zst" "existing sealed copy unchanged"
  t_assert_exit 0 test -f "$s1"
  rm -f -- "$s1"

  # ---- damaged sealed files do not read as success
  mkdir -p "$work/d"
  dmg="$work/d/plan.001.stdout.jsonl"
  i=0
  : >"$dmg"
  while [ "$i" -lt 60 ]; do
    printf '{"type":"assistant","n":%s,"text":"line number %s of the damaged sample"}\n' "$i" "$i" >>"$dmg"
    i=$((i + 1))
  done
  rc_seal "$dmg" >/dev/null
  head -c 40 "$dmg.zst" >"$work/d/plan.002.stdout.jsonl.zst"
  rc=0
  rc_stream_cat "$work/d/plan.002.stdout.jsonl.zst" >/dev/null 2>&1 || rc=$?
  t_assert_eq 1 "$rc" "a truncated sealed file returns 1"
  cp "$dmg.zst" "$work/d/plan.003.stdout.jsonl.zst"
  printf 'XXXXXXXX' | dd of="$work/d/plan.003.stdout.jsonl.zst" bs=1 seek=0 conv=notrunc 2>/dev/null
  rc=0
  err="$(rc_stream_cat "$work/d/plan.003.stdout.jsonl.zst" 2>&1 >/dev/null)" || rc=$?
  t_assert_eq 1 "$rc" "a sealed file with damaged bytes returns 1"
  t_assert_contains "$err" "rc_stream_cat: cannot decompress $work/d/plan.003.stdout.jsonl.zst" "damaged file message"

  # ---- failure ordering: the verify step fails, so the plain file stays and no sealed copy remains
  mkdir -p "$work/stub" "$work/v"
  cat >"$work/stub/zstd" <<EOF
#!/bin/sh
case "\${1:-}" in -tq|-t) exit 1 ;; esac
exec "$realzstd" "\$@"
EOF
  chmod 755 "$work/stub/zstd"
  v="$work/v/plan.001.stdout.jsonl"
  printf '{"type":"result","n":2}\n' >"$v"
  cp "$v" "$work/v/plan.saved"
  hash -r
  rc=0
  err="$(PATH="$work/stub:$PATH" rc_seal "$v" 2>&1)" || rc=$?
  hash -r
  t_assert_eq 1 "$rc" "a failed verify returns 1"
  t_assert_contains "$err" "did not verify" "failed verify message"
  t_assert_not_contains "$err" "SEALED" "no clean seal after a failed verify"
  t_assert_exit 0 test -f "$v"
  t_same "$v" "$work/v/plan.saved" "plain file keeps its bytes after a failed verify"
  t_assert_exit 1 test -e "$v.zst"

  # ---- the normal PATH again: the seal works and prints no DEFERRED line
  hash -r
  g="$work/v/plan.002.stdout.jsonl"
  printf '{"type":"result","n":3}\n' >"$g"
  rc=0
  out="$(rc_seal "$g")" || rc=$?
  t_assert_eq 0 "$rc" "seal on the normal PATH returns 0"
  t_assert_not_contains "$out" "DEFERRED" "no DEFERRED line on the normal PATH"

  # ---- stage readers over all launches (fixtures under tools/tests/fixtures/launch)
  FX="$repo_root/tools/tests/fixtures/launch"
  PRICES="$FX/prices.json"

  # mk_stage BASE FIXTURE...: one launch per fixture, named by rc_launch_next and sealed by rc_seal.
  mk_stage() {
    local base="$1" fx l
    shift
    mkdir -p "${base%/*}"
    for fx in "$@"; do
      l="$(rc_launch_next "$base")"
      cp "$FX/$fx.jsonl" "$l"
      rc_seal "$l" >/dev/null
    done
  }

  # classification: the earlier launch is read
  mk_stage "$work/c1/plan" signal-limit signal-ok
  t_assert_eq usage-limit "$(rc_classify_stage "$work/c1/plan" "" 1 no no)" "limit in the first launch is read"
  # the later launch is read
  mk_stage "$work/c2/plan" signal-ok signal-auth
  t_assert_eq auth-expired "$(rc_classify_stage "$work/c2/plan" "" 1 no no)" "auth in the last launch is read"
  mk_stage "$work/c3/plan" signal-ok
  t_assert_eq failed "$(rc_classify_stage "$work/c3/plan" "" 1 no no)" "a clean stream with a failing exit is failed"
  t_assert_eq ok "$(rc_classify_stage "$work/c3/plan" "" 0 yes no)" "a done phase with exit 0 is ok"
  t_assert_eq parked "$(rc_classify_stage "$work/c3/plan" "" 1 no yes)" "parked is decided first"
  printf 'API Error: 503 overloaded\n' >"$work/c3/stderr.txt"
  t_assert_eq transient "$(rc_classify_stage "$work/c3/plan" "$work/c3/stderr.txt" 1 no no)" "the stderr file is part of the text"
  mk_stage "$work/c4/plan" signal-limit signal-auth
  text="$(rc_signal_text_stage "$work/c4/plan")"
  t_assert_contains "$text" "You've hit your session limit" "stage text holds the first launch"
  t_assert_contains "$text" "Login expired" "stage text holds the second launch"

  # a corrupted second sealed launch: nothing on stdout, a failing code
  printf 'garbage' >"$work/c4/plan.002.stdout.jsonl.zst"
  rc=0
  out="$(rc_classify_stage "$work/c4/plan" "" 1 no no 2>"$work/c4.err")" || rc=$?
  t_assert_eq 2 "$rc" "classify over a corrupt launch returns 2"
  t_assert_eq "" "$out" "classify over a corrupt launch prints nothing"
  t_assert_contains "$(cat "$work/c4.err")" "plan.002.stdout.jsonl.zst" "the corrupt launch is named"
  rc=0
  out="$(rc_signal_text_stage "$work/c4/plan" 2>/dev/null)" || rc=$?
  t_assert_eq 1 "$rc" "signal text over a corrupt launch returns 1"
  t_assert_eq "" "$out" "signal text over a corrupt launch prints nothing"

  # cost: hand computed values in micro-dollars (see the fixture token counts and prices.json)
  mk_stage "$work/k1/plan" cost-a
  t_assert_eq 0.009600 "$(rc_stage_cost "$work/k1/plan" "$PRICES")" "cost-a alone"
  mk_stage "$work/k2/plan" cost-a cost-b
  got="$(rc_stage_cost "$work/k2/plan" "$PRICES")"
  t_assert_eq 0.014100 "$got" "a resumed result that repeats earlier spend counts once"
  t_assert_not_contains "$got" "0.140000" "not the sum of both total_cost_usd"
  t_assert_not_contains "$got" "0.090000" "not the last total_cost_usd"
  t_assert_not_contains "$got" "0.023700" "not the sum of both token sets"
  mk_stage "$work/k3/plan" cost-b cost-a
  t_assert_eq 0.014100 "$(rc_stage_cost "$work/k3/plan" "$PRICES")" "launch order does not change the cost"
  mk_stage "$work/k4/plan" cost-a cost-b cost-c
  t_assert_eq 0.014900 "$(rc_stage_cost "$work/k4/plan" "$PRICES")" "distinct sessions add and models are priced separately"
  mk_stage "$work/k5/plan" cost-c
  t_assert_eq 0.000800 "$(rc_stage_cost "$work/k5/plan" "$PRICES")" "cost-c alone"

  # cost failures: every exit of the embedded Python block, with an empty stdout each time
  # fail_cost BASE PRICE_FILE WANT_CODE NEEDLE LABEL: the call fails with WANT_CODE, prints nothing and names NEEDLE on stderr.
  fail_cost() {
    local out rc=0 err
    out="$(rc_stage_cost "$1" "$2" 2>"$work/fail.err")" || rc=$?
    err="$(cat "$work/fail.err")"
    t_assert_eq "$3" "$rc" "$5: exit code"
    t_assert_eq "" "$out" "$5: stdout is empty"
    t_assert_contains "$err" "$4" "$5: stderr"
  }
  mk_stage "$work/f1/plan" unknown-model
  fail_cost "$work/f1/plan" "$PRICES" 3 fixture-unpriced-model "model without a price"
  mk_stage "$work/f2/plan" no-result
  fail_cost "$work/f2/plan" "$PRICES" 2 "no result event carried modelUsage" "stream without a result"
  printf '{"schema":2}' >"$work/f-schema.json"
  fail_cost "$work/k1/plan" "$work/f-schema.json" 4 "schema 1" "price file with schema 2"
  fail_cost "$work/k1/plan" "$work/missing-prices.json" 4 "cannot read the price file" "missing price file"
  printf 'not json' >"$work/f-bad.json"
  fail_cost "$work/k1/plan" "$work/f-bad.json" 4 "cannot read the price file" "price file that is not JSON"
  printf '{"schema":1}' >"$work/f-nomodels.json"
  fail_cost "$work/k1/plan" "$work/f-nomodels.json" 4 "no models object" "price file without models"
  printf '{"schema":1,"models":{"claude-sonnet-4-5":{"input":2,"output":"10","cache_read":"0.5","cache_write":"4"}}}' >"$work/f-num.json"
  fail_cost "$work/k1/plan" "$work/f-num.json" 4 "not a decimal string" "price that is a number"
  printf '{"schema":1,"models":{"claude-sonnet-4-5":{"input":"abc","output":"10","cache_read":"0.5","cache_write":"4"}}}' >"$work/f-abc.json"
  fail_cost "$work/k1/plan" "$work/f-abc.json" 4 "not a decimal string" "price that is not a decimal"
  mkdir -p "$work/f3"
  printf '{"type":"result","session_id":"00000000-0000-4000-8000-0000000000a1","modelUsage":{"claude-sonnet-4-5":{"inputTokens":"7","outputTokens":1,"cacheReadInputTokens":1,"cacheCreationInputTokens":1}}}\n' >"$work/f3/plan.001.stdout.jsonl"
  fail_cost "$work/f3/plan" "$PRICES" 4 "inputTokens" "token field that is a string"
  mkdir -p "$work/f4"
  printf '{"type":"result","modelUsage":{"claude-sonnet-4-5":{"inputTokens":1,"outputTokens":1,"cacheReadInputTokens":1,"cacheCreationInputTokens":1}}}\n' >"$work/f4/plan.001.stdout.jsonl"
  fail_cost "$work/f4/plan" "$PRICES" 4 "no session_id" "result without a session id"
  fail_cost "$work/nostage/plan" "$PRICES" 1 "no launch files" "a stage without launches"
  mk_stage "$work/f5/plan" cost-a cost-b
  printf 'garbage' >"$work/f5/plan.002.stdout.jsonl.zst"
  fail_cost "$work/f5/plan" "$PRICES" 1 "plan.002.stdout.jsonl.zst" "a corrupt sealed launch"

  # plain launch files give the same cost as the sealed ones
  mkdir -p "$work/pl"
  l="$(rc_launch_next "$work/pl/plan")"
  cat "$FX/cost-a.jsonl" >"$l"
  l="$(rc_launch_next "$work/pl/plan")"
  cat "$FX/cost-b.jsonl" >"$l"
  l="$(rc_launch_next "$work/pl/plan")"
  cat "$FX/cost-c.jsonl" >"$l"
  t_assert_eq 0.014900 "$(rc_stage_cost "$work/pl/plan" "$PRICES")" "plain launches give the sealed result"

  # a result event without modelUsage is skipped silently when another result carries it
  mkdir -p "$work/f6"
  {
    cat "$FX/cost-a.jsonl"
    printf '{"type":"result","subtype":"success","session_id":"00000000-0000-4000-8000-0000000000a1"}\n'
  } >"$work/f6/plan.001.stdout.jsonl"
  t_assert_eq 0.009600 "$(rc_stage_cost "$work/f6/plan" "$PRICES")" "a result without modelUsage is skipped"

  # zstd absent: the sealed stage cannot be read and the DEFERRED line is the only distinguisher
  hash -r
  rc=0
  out="$(PATH="$minbin" rc_stage_cost "$work/k1/plan" "$PRICES" 2>"$work/nz.err")" || rc=$?
  hash -r
  t_assert_eq 3 "$rc" "stage cost without zstd returns 3"
  t_assert_eq "" "$out" "stage cost without zstd prints nothing"
  t_assert_contains "$(cat "$work/nz.err")" "DEFERRED (tool-absent:zstd)" "stage cost without zstd names the tool"

  # separator: a launch whose last line has no newline never merges with the next launch (plain files)
  mkdir -p "$work/sep"
  l="$(rc_launch_next "$work/sep/plan")"
  printf '%s' "$(cat "$FX/cost-a.jsonl")" >"$l"
  l="$(rc_launch_next "$work/sep/plan")"
  cat "$FX/cost-c.jsonl" >"$l"
  got="$(rc_stage_cost "$work/sep/plan" "$PRICES")"
  t_assert_eq 0.010400 "$got" "two launches without a trailing newline between them"
  t_assert_not_contains "$got" "0.000800" "the result of the first launch is not merged away"
  t_assert_not_contains "$got" "0.009600" "the result of the second launch is not merged away"
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-run-common.sh"
fi

t_summary
