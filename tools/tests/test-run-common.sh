#!/usr/bin/env bash
# Tests for the launch stream functions of plugins/harness/lib/run-common.sh: consecutive launch naming
# without overwrite, the compress-once seal order, the zstd-absent DEFERRED path and the plain-or-sealed
# reader, including the failure branches. Every case runs in scratch directories; `claude` is never called
# and no network is used. Cases that need the real zstd tool are skipped with a DEFERRED line when it is absent.
# The stage readers (classification over all launches, the recomputed stage cost and every exit of its
# embedded Python block) are covered with the fixtures of tools/tests/fixtures/launch.
# The denial reader, its family derivation and the parkers are covered with the denial fixtures of that directory.
# The launch guard (scrub variable, permission mode, srt, pinned claude version, plugin dir outside .worktrees, data dir,
# settings value, pack fragments, approved host list and launch argv) is covered with PATH stubs, a scratch project root
# and scratch copies of the docs and packs directories; the guard never starts a claude launch.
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

# helpers of the permission denial cases (used inside and outside the zstd block)
DFX="$repo_root/tools/tests/fixtures/launch"
# dn_heads FILE: the number of entry headings of a parked file.
dn_heads() {
  grep -c '^## ' "$1" || true
}
# dn_ud NAME: sets UD to a fresh scratch directory for one denial case.
dn_ud() {
  UD="$work/dn/$1"
  mkdir -p "$UD"
}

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

  # permission denials over sealed stages
  dn_ud z1
  mk_stage "$work/dn/z1/plan" denial-result-only denial-system-only
  t_assert_eq parked "$(rc_park_denials_stage plan "$work/dn/z1/plan")" "sealed stage with two denial launches is parked"
  t_assert_eq 2 "$(dn_heads "$UD/PARKED.md")" "sealed stage: one entry per denied family"
  dn_ud z2
  mk_stage "$work/dn/z2/plan" denial-result-only
  printf 'garbage' >"$work/dn/z2/plan.002.stdout.jsonl.zst"
  rc=0
  out="$(rc_park_denials_stage plan "$work/dn/z2/plan" 2>/dev/null)" || rc=$?
  t_assert_eq 1 "$rc" "a corrupt sealed launch is refused by the stage parker"
  t_assert_eq "" "$out" "a corrupt sealed launch prints nothing"
  t_assert_exit 1 test -e "$work/dn/z2/PARKED.md"
  dn_ud z3
  hash -r
  rc=0
  out="$(PATH="$minbin" rc_park_denials_stage plan "$work/k1/plan" 2>"$work/dn/z3.err")" || rc=$?
  hash -r
  t_assert_eq 3 "$rc" "stage parker without zstd returns 3"
  t_assert_eq "" "$out" "stage parker without zstd prints nothing"
  t_assert_contains "$(cat "$work/dn/z3.err")" "DEFERRED (tool-absent:zstd)" "stage parker without zstd names the tool"
  t_assert_exit 1 test -e "$work/dn/z3/PARKED.md"
else
  echo "DEFERRED (tool-absent:zstd): bash tools/tests/test-run-common.sh"
fi

# ---- permission denials
# Every case builds its own directory with dn_ud, so heading counts never depend on an earlier case.

# result-only denial: parked entry, heading, no command text, parked class, exit 20
dn_ud r1
before="$(rc_fsize "$UD/PARKED.md")"
out="$(rc_park_denials plan "$DFX/denial-result-only.jsonl")"
after="$(rc_fsize "$UD/PARKED.md")"
grew=no
if [ "$after" -gt "$before" ]; then grew=yes; fi
t_assert_eq parked "$out" "result-only denial is parked"
t_assert_eq 1 "$(dn_heads "$UD/PARKED.md")" "result-only denial: one entry"
txt="$(cat "$UD/PARKED.md")"
t_assert_contains "$txt" "PERMISSION-DENIED: tool=Bash family=curl decision_reason_type=unknown" "result-only entry line"
t_assert_contains "$txt" "proposed allow rule: Bash(curl:*)" "result-only proposed rule"
t_assert_eq "## $(rc_utc_now) plan" "$(head -n 1 "$UD/PARKED.md")" "entry heading"
t_assert_not_contains "$txt" "marker-arg-7f3a" "no command argument in the entry"
t_assert_not_contains "$txt" "example.test" "no command url in the entry"
t_assert_not_contains "$txt" "curl https" "no command text in the entry"
t_assert_eq parked "$(rc_classify "$DFX/denial-result-only.jsonl" "" 1 no "$grew")" "growth of the parked file selects the parked class"
t_assert_eq failed "$(rc_classify "$DFX/denial-result-only.jsonl" "" 1 no no)" "without growth the class is failed"
x=0
( unset RC_BIN_DIR; UD="$work/dn/r1" TASK_ID=fixture-task rc_finish_parked plan "permission denied" ) >/dev/null 2>&1 || x=$?
t_assert_eq 20 "$x" "rc_finish_parked exits 20"
t_assert_eq "STATE: PARKED" "$(head -n 1 "$work/dn/r1/STATUS.md")" "status file says parked"
t_assert_exit 0 test -f "$work/dn/r1/NEEDS-OWNER"

# system-only denial
dn_ud s1
t_assert_eq parked "$(rc_park_denials plan "$DFX/denial-system-only.jsonl")" "system-only denial is parked"
t_assert_eq 1 "$(dn_heads "$UD/PARKED.md")" "system-only denial: one entry"
txt="$(cat "$UD/PARKED.md")"
t_assert_contains "$txt" "family=wget decision_reason_type=rule" "system-only entry line"
t_assert_contains "$txt" "proposed allow rule: Bash(wget:*)" "system-only proposed rule"
t_assert_not_contains "$txt" "marker-arg-9c1d" "no command argument in the system-only entry"

# no denial: nothing printed but none, an existing file is left alone
dn_ud n1
FX_OK="$DFX/signal-ok.jsonl"
rc=0
out="$(rc_park_denials plan "$FX_OK")" || rc=$?
t_assert_eq none "$out" "a clean stream prints none"
t_assert_eq 0 "$rc" "a clean stream returns 0"
t_assert_exit 1 test -e "$UD/PARKED.md"
printf 'existing\n' >"$UD/PARKED.md"
cp "$UD/PARKED.md" "$work/dn/n1.saved"
t_assert_eq none "$(rc_park_denials plan "$FX_OK")" "a clean stream prints none again"
t_same "$work/dn/n1.saved" "$UD/PARKED.md" "an existing parked file is untouched by a clean stream"
t_assert_eq parked "$(rc_park_denials plan "$DFX/denial-system-only.jsonl")" "the empty denial list of a stream adds no extra entry"
t_assert_eq 1 "$(dn_heads "$UD/PARKED.md")" "only the one denial is parked"

# both places: system line and result list, a repeated result, a non-Bash tool
dn_ud b1
t_assert_eq parked "$(rc_park_denials plan "$DFX/denial-both.jsonl")" "denials in both places are parked"
t_assert_eq 2 "$(dn_heads "$UD/PARKED.md")" "both places: one entry per family"
txt="$(cat "$UD/PARKED.md")"
t_assert_contains "$txt" "family=curl decision_reason_type=classifier,rule" "reasons of both lines are joined"
t_assert_contains "$txt" "proposed allow rule: Bash(curl:*)" "both places: curl rule"
t_assert_contains "$txt" "tool=Write family=Write decision_reason_type=unknown" "non-Bash tool entry"
t_assert_contains "$txt" "proposed allow rule: Write" "non-Bash tool rule"
t_assert_not_contains "$txt" "marker-arg-1a2b" "first command argument is not written"
t_assert_not_contains "$txt" "marker-arg-3c4d" "second command argument is not written"
t_assert_not_contains "$txt" "marker-content-5e6f" "file content is not written"
recs="$(rc_denials "$DFX/denial-both.jsonl")"
t_assert_eq 2 "$(printf '%s\n' "$recs" | wc -l | tr -d ' ')" "rc_denials prints two records"
t_assert_eq "Bash
Write" "$(printf '%s\n' "$recs" | cut -f1)" "tools of the two records"

# compound commands: control operators, redirects, assignments, git subcommands
dn_ud c1
t_assert_eq parked "$(rc_park_denials plan "$DFX/denial-compound.jsonl")" "compound commands are parked"
t_assert_eq 6 "$(dn_heads "$UD/PARKED.md")" "compound commands: one entry per program"
recs="$(rc_denials "$DFX/denial-compound.jsonl")"
t_assert_eq "$(printf '%s\n' cd git 'git log' 'git status' head wc)" "$(printf '%s\n' "$recs" | cut -f2)" "compound families in order"
t_assert_eq "Bash(git status:*)" "$(printf '%s\n' "$recs" | awk -F'\t' '$2 == "git status" { print $4 }')" "git subcommand rule"
t_assert_eq "Bash(wc:*)" "$(printf '%s\n' "$recs" | awk -F'\t' '$2 == "wc" { print $4 }')" "wc rule"
t_assert_eq "Bash(git:*)" "$(printf '%s\n' "$recs" | awk -F'\t' '$2 == "git" { print $4 }')" "git without subcommand rule"
bad="$(printf '%s\n' "$recs" | cut -f2 | grep -E '^(FOO|out\.test|>)' || true)"
t_assert_eq "" "$bad" "assignments are skipped and redirect targets are dropped"

# multi-line commands: newline separates commands, a heredoc body is never read
dn_ud ml1
printf '%s\n' '{"type":"result","permission_denials":[{"tool_name":"Bash","tool_use_id":"toolu_ml01","tool_input":{"command":"cd /tmp/fixture-project\ncurl https://example.test/z --marker-arg-6a7b"}},{"tool_name":"Bash","tool_use_id":"toolu_ml02","tool_input":{"command":"cat <<EOF\nmarker-body-8c9d\nEOF\nwget https://example.test/w"}}]}' >"$work/dn/multiline.jsonl"
recs="$(rc_denials "$work/dn/multiline.jsonl")"
t_assert_eq 4 "$(printf '%s\n' "$recs" | wc -l | tr -d ' ')" "multi-line commands give four records"
t_assert_eq "$(printf '%s\n' cat cd curl unknown)" "$(printf '%s\n' "$recs" | cut -f2)" "multi-line families"
t_assert_eq "none: the command is not in the stream" "$(printf '%s\n' "$recs" | awk -F'\t' '$2 == "unknown" { print $4 }')" "unknown family has no rule"
t_assert_eq "Bash(cat:*)" "$(printf '%s\n' "$recs" | awk -F'\t' '$2 == "cat" { print $4 }')" "cat rule"
t_assert_eq parked "$(rc_park_denials plan "$work/dn/multiline.jsonl")" "multi-line commands are parked"
t_assert_eq 4 "$(dn_heads "$UD/PARKED.md")" "multi-line commands: four entries"
txt="$(cat "$UD/PARKED.md")"
t_assert_not_contains "$txt" "marker-body-8c9d" "heredoc body is not written"
t_assert_not_contains "$txt" "wget" "text after a heredoc is not read"
t_assert_not_contains "$txt" "marker-arg-6a7b" "multi-line argument is not written"
t_assert_not_contains "$txt" "example.test" "multi-line url is not written"

# unknown branches: missing ids, bad names, bad inputs, junk entries
dn_ud u1
t_assert_eq parked "$(rc_park_denials plan "$DFX/denial-unknown.jsonl")" "unknown cases are parked"
t_assert_eq 3 "$(dn_heads "$UD/PARKED.md")" "unknown cases: three entries"
txt="$(cat "$UD/PARKED.md")"
t_assert_contains "$txt" "tool=Bash family=ls decision_reason_type=unknown" "entry without an id keeps its command"
t_assert_contains "$txt" "proposed allow rule: Bash(ls:*)" "ls rule"
t_assert_contains "$txt" "tool=Bash family=unknown decision_reason_type=rule" "denial without a command"
t_assert_contains "$txt" "tool=unknown family=unknown decision_reason_type=unknown" "denial with an invalid tool name"
t_assert_eq 2 "$(grep -c 'proposed allow rule: none: the command is not in the stream' "$UD/PARKED.md" || true)" "two entries have no proposed rule"
t_assert_not_contains "$txt" "marker-arg-0f1e" "unbalanced command text is not written"
t_assert_not_contains "$txt" "unterminated" "unbalanced command word is not written"
t_assert_not_contains "$txt" "Bad Tool" "invalid tool name is not written"
{ printf 'not json\n\n[1,2]\n'; cat "$DFX/denial-unknown.jsonl"; } >"$work/u-extra.jsonl"
t_assert_eq "$(rc_denials "$DFX/denial-unknown.jsonl")" "$(rc_denials "$work/u-extra.jsonl")" "bad lines and non-object values are skipped"

# git options and path-like programs
dn_ud go1
printf '%s\n' '{"type":"result","permission_denials":[{"tool_name":"Bash","tool_use_id":"toolu_go01","tool_input":{"command":"git -c http.extraheader=marker-secret-2b7c -C /tmp/fixture-project fetch --all"}},{"tool_name":"Bash","tool_use_id":"toolu_go02","tool_input":{"command":"/usr/bin/curl https://example.test/q"}}]}' >"$work/dn/git-opts.jsonl"
recs="$(rc_denials "$work/dn/git-opts.jsonl")"
t_assert_eq 2 "$(printf '%s\n' "$recs" | wc -l | tr -d ' ')" "git options give two records"
t_assert_eq "git fetch
unknown" "$(printf '%s\n' "$recs" | cut -f2)" "git option values are skipped and a path is unknown"
t_assert_eq "Bash(git fetch:*)" "$(printf '%s\n' "$recs" | awk -F'\t' '$2 == "git fetch" { print $4 }')" "git fetch rule"
t_assert_eq "none: the command is not in the stream" "$(printf '%s\n' "$recs" | awk -F'\t' '$2 == "unknown" { print $4 }')" "a path program has no rule"
t_assert_eq parked "$(rc_park_denials plan "$work/dn/git-opts.jsonl")" "git options are parked"
t_assert_eq 2 "$(dn_heads "$UD/PARKED.md")" "git options: two entries"
txt="$(cat "$UD/PARKED.md")"
t_assert_contains "$txt" "family=git fetch" "git fetch family is written"
t_assert_contains "$txt" "proposed allow rule: Bash(git fetch:*)" "git fetch rule is written"
t_assert_not_contains "$txt" "marker-secret-2b7c" "git option value is not written"
t_assert_not_contains "$txt" "http.extraheader" "git option name value is not written"
t_assert_not_contains "$txt" "/tmp/fixture-project" "git directory is not written"
t_assert_not_contains "$txt" "/usr/bin" "program path is not written"
t_assert_not_contains "$txt" "example.test" "git options url is not written"

# an entry without a tool name and a program name that is too long are both unknown
dn_ud lg1
long="$(printf '%0130d' 0 | tr 0 a)"
printf '{"type":"result","permission_denials":[{"tool_use_id":"toolu_lg01","tool_input":{"command":"ls"}},{"tool_name":"Bash","tool_use_id":"toolu_lg02","tool_input":{"command":"%s --x"}}]}\n' "$long" >"$work/dn/long.jsonl"
recs="$(rc_denials "$work/dn/long.jsonl")"
t_assert_eq "Bash	unknown
unknown	unknown" "$(printf '%s\n' "$recs" | cut -f1,2)" "a missing tool name and a long program are unknown"
t_assert_eq parked "$(rc_park_denials plan "$work/dn/long.jsonl")" "unknown tool and long program are parked"
t_assert_eq 2 "$(dn_heads "$UD/PARKED.md")" "unknown tool and long program: two entries"
t_assert_not_contains "$(cat "$UD/PARKED.md")" "$long" "a long program name is not written"

# shell grammar: continuations, rejected constructs, reserved words, loops
dn_ud gr1
want="$(printf '%s\n' curl docker 'git log' rsync scp touch true unknown)"
t_assert_eq "$want" "$(rc_denials "$DFX/denial-grammar.jsonl" | cut -f2)" "grammar families, sorted"
t_assert_eq parked "$(rc_park_denials plan "$DFX/denial-grammar.jsonl")" "grammar denials are parked"
t_assert_eq 8 "$(dn_heads "$UD/PARKED.md")" "grammar: eight entries"
txt="$(cat "$UD/PARKED.md")"
for m in marker-cont-3e4f marker-hash-5a6b marker-subst-7c8d marker-quoted-1a2b marker-esc-3c4d marker-qnl-1b2c \
  marker-arr-4d5e marker-procsub-9e0f marker-bt-6f7a fixturedir "family=do " "family=then " "family=-o " "Bash(do:*)"; do
  t_assert_not_contains "$txt" "$m" "grammar entry never holds $m"
done
for m in "family=rsync " "family=scp " "family=touch " "family=true " "family=docker " "family=git log "; do
  t_assert_contains "$txt" "$m" "grammar entry holds $m"
done

# stage variant over plain launches
dn_ud st
l="$(rc_launch_next "$work/dn/st/plan")"
cat "$DFX/denial-result-only.jsonl" >"$l"
l="$(rc_launch_next "$work/dn/st/plan")"
cat "$DFX/signal-ok.jsonl" >"$l"
l="$(rc_launch_next "$work/dn/st/plan")"
cat "$DFX/denial-result-only.jsonl" >"$l"
t_assert_eq parked "$(rc_park_denials_stage plan "$work/dn/st/plan")" "stage with a repeated denial is parked"
t_assert_eq 1 "$(dn_heads "$UD/PARKED.md")" "a repeated denial counts once"
dn_ud st2
l="$(rc_launch_next "$work/dn/st2/plan")"
cat "$DFX/signal-ok.jsonl" >"$l"
rc=0
out="$(rc_park_denials_stage plan "$work/dn/st2/plan")" || rc=$?
t_assert_eq none "$out" "a clean stage prints none"
t_assert_eq 0 "$rc" "a clean stage returns 0"
t_assert_exit 1 test -e "$work/dn/st2/PARKED.md"
dn_ud st3
l="$(rc_launch_next "$work/dn/st3/plan")"
cat "$DFX/denial-system-only.jsonl" >"$l"
l="$(rc_launch_next "$work/dn/st3/plan")"
cat "$DFX/denial-result-only.jsonl" >"$l"
t_assert_eq parked "$(rc_park_denials_stage plan "$work/dn/st3/plan")" "stage with two denied families is parked"
t_assert_eq 2 "$(dn_heads "$UD/PARKED.md")" "two denied families: two entries"
dn_ud st4
rc=0
out="$(rc_denials_stage "$work/dn/st4/plan" 2>/dev/null)" || rc=$?
t_assert_eq 1 "$rc" "a stage without launches returns 1"
t_assert_eq "" "$out" "a stage without launches prints nothing"
rc=0
out="$(rc_park_denials_stage plan "$work/dn/st4/plan" 2>"$work/dn/st4.err")" || rc=$?
t_assert_eq 1 "$rc" "parking a stage without launches returns 1"
t_assert_eq "" "$out" "parking a stage without launches prints nothing"
t_assert_contains "$(cat "$work/dn/st4.err")" "nothing parked" "the stage parker says nothing was parked"
t_assert_exit 1 test -e "$work/dn/st4/PARKED.md"

# failure codes of the reader and the parker
dn_ud fc
rc=0
err="$(rc_denials "$work/dn/missing.jsonl" 2>&1 >/dev/null)" || rc=$?
t_assert_eq 1 "$rc" "rc_denials on a missing file returns 1"
t_assert_contains "$err" "cannot read" "missing file message"
rc=0
out="$(rc_park_denials plan "$work/dn/missing.jsonl" 2>/dev/null)" || rc=$?
t_assert_eq 1 "$rc" "rc_park_denials on a missing file returns 1"
t_assert_eq "" "$out" "rc_park_denials on a missing file prints nothing"
t_assert_exit 1 test -e "$UD/PARKED.md"
printf '\377\376\n' >"$work/dn/bad-utf8.jsonl"
rc=0
err="$(rc_denials "$work/dn/bad-utf8.jsonl" 2>&1 >/dev/null)" || rc=$?
t_assert_eq 4 "$rc" "rc_denials on invalid UTF-8 returns 4"
t_assert_contains "$err" "not valid UTF-8" "invalid UTF-8 message"
rc=0
out="$(rc_park_denials plan "$work/dn/bad-utf8.jsonl" 2>/dev/null)" || rc=$?
t_assert_eq 4 "$rc" "rc_park_denials on invalid UTF-8 returns 4"
t_assert_eq "" "$out" "rc_park_denials on invalid UTF-8 prints nothing"
t_assert_exit 1 test -e "$UD/PARKED.md"

# no retry: nothing from a denied command is ever run
dn_ud nr
stubs="$work/dn/stubs"
mkdir -p "$stubs"
for s in curl wget git claude docker rsync scp; do
  printf '#!/bin/sh\n: >"%s"\n' "$work/dn/ran.marker" >"$stubs/$s"
  chmod 755 "$stubs/$s"
done
hash -r
for f in denial-result-only denial-system-only denial-both denial-compound denial-unknown denial-grammar; do
  PATH="$stubs:$PATH" rc_park_denials plan "$DFX/$f.jsonl" >/dev/null
  PATH="$stubs:$PATH" rc_denials "$DFX/$f.jsonl" >/dev/null
done
for f in "$work/dn/multiline.jsonl" "$work/dn/git-opts.jsonl"; do
  PATH="$stubs:$PATH" rc_park_denials plan "$f" >/dev/null
  PATH="$stubs:$PATH" rc_denials "$f" >/dev/null
done
hash -r
t_assert_exit 1 test -e "$work/dn/ran.marker"
t_assert_eq "claude curl docker git rsync scp wget" "$(find "$stubs" -mindepth 1 | sed 's|.*/||' | sort | tr '\n' ' ' | sed 's/ $//')" "the stub directory is unchanged by the run"

# a repeated run appends again
dn_ud d1
rc_park_denials plan "$DFX/denial-result-only.jsonl" >/dev/null
size1="$(rc_fsize "$UD/PARKED.md")"
rc_park_denials plan "$DFX/denial-result-only.jsonl" >/dev/null
size2="$(rc_fsize "$UD/PARKED.md")"
t_assert_eq 2 "$(dn_heads "$UD/PARKED.md")" "a repeated run appends a second entry"
if [ "$size2" -gt "$size1" ]; then
  t_assert_eq grew grew "the file is larger after the second run"
else
  t_assert_eq grew "same-or-smaller" "the file is larger after the second run"
fi

# ---- launch guard: scrub variable, mode, srt, pinned version, plugin dir
# The guard runs against the real plugin tree (read only), a scratch project root and PATH directories of
# symlinks plus stubs, so the real claude and srt are never called. The claude stub answers --version and
# records any other call in the launch log, which must stay empty.
gd_tree_sum() { find "$repo_root/plugins/harness/packs" "$repo_root/plugins/harness/docs/templates" -type f | sort | while IFS= read -r f; do cksum "$f"; done; }
gd_sum_before="$(gd_tree_sum)"

gd="$work/gd"
gd_plugin="$repo_root/plugins/harness"
gd_proj="$gd/proj"
mkdir -p "$gd/stubs" "$gd_proj/.worktrees/x" "$gd_proj/other"
: >"$gd/launch.log"
export GD_LOG="$gd/launch.log"
export GD_VERSION=2.1.346
cat >"$gd/stubs/claude" <<'STUB'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
  printf '%s (Claude Code)\n' "$GD_VERSION"
  exit 0
fi
printf '%s\n' "$*" >>"$GD_LOG"
exit 0
STUB
printf '#!/bin/sh\nexit 0\n' >"$gd/stubs/srt"
chmod 755 "$gd/stubs/claude" "$gd/stubs/srt"

# gd_mkpath DIR WITH_CLAUDE WITH_SRT: a PATH directory holding only the tools the guard needs.
gd_mkpath() {
  local d="$1" t src
  mkdir -p "$d"
  for t in bash sh env cat dirname basename jq python3 timeout gtimeout uname; do
    src="$(command -v "$t" 2>/dev/null || true)"
    [ -n "$src" ] || continue
    ln -s "$src" "$d/$t"
  done
  if [ "$2" = yes ]; then ln -s "$gd/stubs/claude" "$d/claude"; fi
  if [ "$3" = yes ]; then ln -s "$gd/stubs/srt" "$d/srt"; fi
}
gd_ok="$gd/path-ok"
gd_nosrt="$gd/path-nosrt"
gd_noclaude="$gd/path-noclaude"
gd_mkpath "$gd_ok" yes yes
gd_mkpath "$gd_nosrt" yes no
gd_mkpath "$gd_noclaude" no yes

# gd_refuse LABEL NEEDLE PATH_DIR ARGS...: the guard must return 2, name NEEDLE and leave the launch log empty.
gd_refuse() {
  local label="$1" needle="$2" pdir="$3" rc=0
  shift 3
  GD_OUT="$(PATH="$pdir" rc_launch_guard "$@" 2>&1)" || rc=$?
  hash -r
  t_assert_eq 2 "$rc" "$label is refused with 2"
  t_assert_contains "$GD_OUT" "launch refused:" "$label prints the refusal line"
  t_assert_contains "$GD_OUT" "$needle" "$label names the cause"
  t_assert_eq "" "$(cat "$gd/launch.log")" "$label starts no claude launch"
}

# gd_pass LABEL PATH_DIR ARGS...: the guard runs in this shell (it sets globals) and must return 0.
gd_pass() {
  local label="$1" pdir="$2" rc=0
  shift 2
  PATH="$pdir" rc_launch_guard "$@" 2>"$gd/err" || rc=$?
  hash -r
  t_assert_eq 0 "$rc" "$label passes ($(cat "$gd/err"))"
}

unset CLAUDE_CODE_SUBPROCESS_ENV_SCRUB HARNESS_RUN_PERMISSION_MODE || true

# the scrub variable: refused when set, also when empty, and never removed
export CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1
rc=0
PATH="$gd_ok" rc_launch_guard "$gd_plugin" "$gd_proj" 2>"$gd/err" || rc=$?
hash -r
t_assert_eq 2 "$rc" "a set scrub variable is refused with 2"
t_assert_contains "$(cat "$gd/err")" "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB" "the scrub refusal names the variable"
t_assert_contains "$(cat "$gd/err")" "launch refused:" "the scrub refusal prints the refusal line"
t_assert_eq x "${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB+x}" "scrub variable still set after the refusal"
t_assert_eq 1 "$CLAUDE_CODE_SUBPROCESS_ENV_SCRUB" "scrub variable keeps its value after the refusal"
export CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=
rc=0
PATH="$gd_ok" rc_launch_guard "$gd_plugin" "$gd_proj" 2>"$gd/err" || rc=$?
hash -r
t_assert_eq 2 "$rc" "an empty but set scrub variable is refused with 2"
t_assert_contains "$(cat "$gd/err")" "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB" "the empty scrub refusal names the variable"
t_assert_eq x "${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB+x}" "scrub variable still set after the empty-value refusal"
t_assert_eq "" "$(cat "$gd/launch.log")" "the scrub refusals start no claude launch"
unset CLAUDE_CODE_SUBPROCESS_ENV_SCRUB
gd_pass "an unset scrub variable" "$gd_ok" "$gd_plugin" "$gd_proj"
t_assert_eq "" "${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB+x}" "scrub variable stays unset after a passing guard"

# the permission mode: unset, empty and dontAsk give dontAsk; every other value is refused with the value named
gd_pass "an unset mode" "$gd_ok" "$gd_plugin" "$gd_proj"
t_assert_eq dontAsk "$RC_MODE" "an unset mode gives dontAsk"
export HARNESS_RUN_PERMISSION_MODE=
gd_pass "an empty mode" "$gd_ok" "$gd_plugin" "$gd_proj"
t_assert_eq dontAsk "$RC_MODE" "an empty mode gives dontAsk"
export HARNESS_RUN_PERMISSION_MODE=dontAsk
gd_pass "the dontAsk mode" "$gd_ok" "$gd_plugin" "$gd_proj"
t_assert_eq dontAsk "$RC_MODE" "the dontAsk mode is kept"
for m in auto acceptEdits plan bypassPermissions manual default; do
  export HARNESS_RUN_PERMISSION_MODE="$m"
  gd_refuse "mode $m" "HARNESS_RUN_PERMISSION_MODE=$m" "$gd_ok" "$gd_plugin" "$gd_proj"
done
unset HARNESS_RUN_PERMISSION_MODE

# P-2: srt on PATH
gd_refuse "a PATH without srt" "@anthropic-ai/sandbox-runtime" "$gd_nosrt" "$gd_plugin" "$gd_proj"
gd_pass "a PATH with the srt stub" "$gd_ok" "$gd_plugin" "$gd_proj"

# P-1: the claude version must be pinned
GD_VERSION=2.1.337 gd_refuse "an unpinned claude version" "2.1.337" "$gd_ok" "$gd_plugin" "$gd_proj"
t_assert_contains "$GD_OUT" "cli-pins.json" "the unpinned version refusal names the pin list"
GD_VERSION=2.1.346 gd_pass "the pinned claude version" "$gd_ok" "$gd_plugin" "$gd_proj"
GD_VERSION=2.1.354 gd_pass "the newer pinned claude version" "$gd_ok" "$gd_plugin" "$gd_proj"
mkdir -p "$gd/plug-nopins" "$gd/plug-badpins/docs/templates"
printf 'not json\n' >"$gd/plug-badpins/docs/templates/cli-pins.json"
gd_refuse "a plugin root without the pin list" "cli-pins.json" "$gd_ok" "$gd/plug-nopins" "$gd_proj"
gd_refuse "an unusable pin list" "cli-pins.json" "$gd_ok" "$gd/plug-badpins" "$gd_proj"
gd_refuse "a PATH without claude" "claude" "$gd_noclaude" "$gd_plugin" "$gd_proj"

# NFR-8: the plugin dir is not under the project .worktrees directory, directly or through a symlink
gd_refuse "a plugin dir under .worktrees" "$gd_proj/.worktrees/x" "$gd_ok" "$gd_plugin" "$gd_proj" "$gd_proj/.worktrees/x"
gd_refuse "the .worktrees directory itself" "$gd_proj/.worktrees" "$gd_ok" "$gd_plugin" "$gd_proj" "$gd_proj/.worktrees"
ln -s "$gd_proj/.worktrees/x" "$gd/link-to-worktree"
gd_refuse "a symlinked plugin dir" "$gd/link-to-worktree" "$gd_ok" "$gd_plugin" "$gd_proj" "$gd/link-to-worktree"
t_assert_contains "$GD_OUT" "$gd/link-to-worktree" "plugin dir refused through a symlink"
t_assert_contains "$GD_OUT" ".worktrees" "the symlink refusal names the real path"
gd_refuse "a plugin dir that is not a directory" "$gd/missing-dir" "$gd_ok" "$gd_plugin" "$gd_proj" "$gd/missing-dir"
gd_pass "a plugin dir outside .worktrees" "$gd_ok" "$gd_plugin" "$gd_proj" "$gd_proj/other"
gd_pass "an empty plugin dir argument" "$gd_ok" "$gd_plugin" "$gd_proj" ""
# ---- settings value, data dir, packs, host list and launch argv
# Violations are planted only in scratch copies of the docs and packs directories; the real plugin tree is read only.
gd_plug="$gd/plug"
mkdir -p "$gd_plug"
cp -R "$gd_plugin/docs" "$gd_plugin/packs" "$gd_plug/"
gd_tpl="$gd_plug/docs/templates/unattended-settings.json"
gd_hosts_file="$gd_plug/packs/android/network-hosts.json"
gd_proj_gradlew="$gd/proj-gradlew"
gd_proj_gradle="$gd/proj-gradle"
gd_proj_empty="$gd/proj-empty"
mkdir -p "$gd_proj_gradlew" "$gd_proj_gradle" "$gd_proj_empty"
: >"$gd_proj_gradlew/gradlew"
: >"$gd_proj_gradle/build.gradle"
: >"$gd_proj_gradle/settings.gradle.kts"
# the detect command of a pack lists files, so its PATH directory needs ls
for gd_pdir in "$gd_ok" "$gd_nosrt" "$gd_noclaude"; do
  gd_ls="$(command -v ls)"
  ln -s "$gd_ls" "$gd_pdir/ls"
done
gd_reset_tpl() { cp "$gd_plugin/docs/templates/unattended-settings.json" "$gd_tpl"; }
gd_reset_hosts() { cp "$gd_plugin/packs/android/network-hosts.json" "$gd_hosts_file"; }

# gd_check_argv LABEL: CMD holds the four launch groups of the guarded values and no other permission mode.
gd_check_argv() {
  local label="$1" i n e m set_v="" dir_v="" pp_v="" pm_v=""
  n=${#CMD[@]}
  for ((i = 0; i < n; i++)); do
    case "${CMD[$i]}" in
      --settings) set_v="${CMD[$((i + 1))]:-}" ;;
      --add-dir) dir_v="${CMD[$((i + 1))]:-}" ;;
      --permission-prompts) pp_v="${CMD[$((i + 1))]:-}" ;;
      --permission-mode) pm_v="${CMD[$((i + 1))]:-}" ;;
    esac
  done
  t_assert_eq "$RC_SETTINGS" "$set_v" "$label: --settings is followed by the built value"
  t_assert_eq "$RC_DATA_DIR" "$dir_v" "$label: --add-dir is followed by the data directory"
  t_assert_eq none "$pp_v" "$label: --permission-prompts is followed by none"
  t_assert_eq dontAsk "$pm_v" "$label: --permission-mode is followed by dontAsk"
  for e in "${CMD[@]}"; do
    for m in auto acceptEdits plan bypassPermissions; do
      if [ "$e" = "$m" ]; then t_assert_eq "no $m element" "element $m" "$label: CMD holds the permission mode $m"; fi
    done
  done
}

# gd_pass_modes LABEL PLUGIN PROJECT: the guard passes with the mode unset, empty and dontAsk; the argv is checked each time.
gd_pass_modes() {
  local label="$1" mode_case rc
  for mode_case in unset empty dontAsk; do
    case "$mode_case" in
      unset) unset HARNESS_RUN_PERMISSION_MODE ;;
      empty) export HARNESS_RUN_PERMISSION_MODE= ;;
      dontAsk) export HARNESS_RUN_PERMISSION_MODE=dontAsk ;;
    esac
    rc=0
    PATH="$gd_ok" rc_launch_guard "$2" "$3" 2>"$gd/err" || rc=$?
    hash -r
    t_assert_eq 0 "$rc" "$label with the mode $mode_case passes ($(cat "$gd/err"))"
    CMD=()
    rc_launch_args
    gd_check_argv "$label with the mode $mode_case"
  done
  unset HARNESS_RUN_PERMISSION_MODE
}

# rc_launch_args before any passing guard
RC_SETTINGS=""
CMD=()
rc=0
GD_OUT="$(rc_launch_args 2>&1)" || rc=$?
t_assert_eq 2 "$rc" "rc_launch_args without a passing guard returns 2"
t_assert_contains "$GD_OUT" "launch refused: rc_launch_guard has not passed" "rc_launch_args names the missing guard"
rc_launch_args 2>/dev/null || true
t_assert_eq 0 "${#CMD[@]}" "rc_launch_args without a passing guard appends nothing"

# the built value before any approval: auto-allow on, strict allowlist, no approved host
gd_pass "the real plugin tree and an empty project" "$gd_ok" "$gd_plugin" "$gd_proj_empty"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.autoAllowBashIfSandboxed == true' >/dev/null && echo 0 || echo 1)" "the built value sets sandbox.autoAllowBashIfSandboxed"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.network.strictAllowlist == true and (.sandbox.network.allowedDomains | length) == 0' >/dev/null && echo 0 || echo 1)" "the built value has a strict empty allowlist before approval"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.excludedCommands == null' >/dev/null && echo 0 || echo 1)" "an undetected project gets no pack fragment"
gd_pass_modes "an empty project" "$gd_plugin" "$gd_proj_empty"

# pack fragment: detected by gradlew, and by build.gradle together with settings.gradle.kts; not by an empty root
gd_pass "a project with gradlew" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '(.sandbox.excludedCommands | index("./gradlew *")) != null and (.sandbox.excludedCommands | index("adb *")) != null' >/dev/null && echo 0 || echo 1)" "the gradlew project gets the excluded commands of the pack"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '(.permissions.allow | index("Bash(./gradlew:*)")) != null and (.permissions.allow | index("Bash(adb:*)")) != null' >/dev/null && echo 0 || echo 1)" "the gradlew project gets the allow rules of the pack"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '(.permissions.allow | index("Read")) != null and (.permissions.allow | index("TodoWrite")) != null' >/dev/null && echo 0 || echo 1)" "the allow rules of the template survive the pack merge"
t_assert_eq "$(jq -c '.permissions.deny' "$gd_plugin/docs/templates/unattended-settings.json")" "$(printf '%s' "$RC_SETTINGS" | jq -c '.permissions.deny')" "the deny rules of the template are unchanged"
gd_pass "a project with build.gradle and settings.gradle.kts" "$gd_ok" "$gd_plug" "$gd_proj_gradle"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '(.sandbox.excludedCommands | index("./gradlew *")) != null' >/dev/null && echo 0 || echo 1)" "the two-file gradle project gets the pack fragment"
gd_pass "an empty project root with the scratch plugin" "$gd_ok" "$gd_plug" "$gd_proj_empty"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.excludedCommands == null and (.permissions.allow | index("Bash(adb:*)")) == null' >/dev/null && echo 0 || echo 1)" "an empty project root gets no pack fragment"
rm -rf "$gd/plug2"
mkdir -p "$gd/plug2"
cp -R "$gd_plugin/docs" "$gd_plugin/packs" "$gd/plug2/"
rm -f "$gd/plug2/packs/android/unattended-settings.json"
gd_pass "a pack without its fragment" "$gd_ok" "$gd/plug2" "$gd_proj_gradlew"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.excludedCommands == null' >/dev/null && echo 0 || echo 1)" "a pack without its fragment contributes nothing"
gd_pass_modes "a gradlew project" "$gd_plug" "$gd_proj_gradlew"

# P-5: sandbox.autoAllowBashIfSandboxed must be true
jq 'del(.sandbox.autoAllowBashIfSandboxed)' "$gd_plugin/docs/templates/unattended-settings.json" >"$gd_tpl"
t_assert_exit 1 jq -e '.sandbox.autoAllowBashIfSandboxed == true' "$gd_tpl"
gd_refuse "a template without autoAllowBashIfSandboxed" "sandbox.autoAllowBashIfSandboxed" "$gd_ok" "$gd_plug" "$gd_proj"
rc=0
PATH="$gd_ok" rc_launch_guard "$gd_plug" "$gd_proj" 2>/dev/null || rc=$?
hash -r
t_assert_eq 2 "$rc" "the refusal in the current shell returns 2"
t_assert_eq "" "$RC_SETTINGS" "a refused guard leaves RC_SETTINGS empty"
t_assert_eq "" "$RC_DATA_DIR" "a refused guard leaves RC_DATA_DIR empty"
t_assert_eq "" "$RC_MODE" "a refused guard leaves RC_MODE empty"
jq '.sandbox.autoAllowBashIfSandboxed = false' "$gd_plugin/docs/templates/unattended-settings.json" >"$gd_tpl"
t_assert_exit 1 jq -e '.sandbox.autoAllowBashIfSandboxed == true' "$gd_tpl"
gd_refuse "a template with autoAllowBashIfSandboxed false" "sandbox.autoAllowBashIfSandboxed" "$gd_ok" "$gd_plug" "$gd_proj"

# Q-SR8 before approval: strictAllowlist true and allowedDomains empty, never overridden by the guard
jq '.sandbox.network.allowedDomains = ["example.test"]' "$gd_plugin/docs/templates/unattended-settings.json" >"$gd_tpl"
t_assert_exit 1 jq -e '.sandbox.network.strictAllowlist == true and (.sandbox.network.allowedDomains | length) == 0' "$gd_tpl"
gd_refuse "a template with a non-empty allowedDomains" "sandbox.network.allowedDomains" "$gd_ok" "$gd_plug" "$gd_proj"
jq '.sandbox.network.strictAllowlist = false' "$gd_plugin/docs/templates/unattended-settings.json" >"$gd_tpl"
t_assert_exit 1 jq -e '.sandbox.network.strictAllowlist == true and (.sandbox.network.allowedDomains | length) == 0' "$gd_tpl"
gd_refuse "a template with strictAllowlist false" "sandbox.network.strictAllowlist" "$gd_ok" "$gd_plug" "$gd_proj"
jq 'del(.sandbox.network.strictAllowlist)' "$gd_plugin/docs/templates/unattended-settings.json" >"$gd_tpl"
t_assert_exit 1 jq -e '.sandbox.network.strictAllowlist == true and (.sandbox.network.allowedDomains | length) == 0' "$gd_tpl"
gd_refuse "a template without strictAllowlist" "sandbox.network.strictAllowlist" "$gd_ok" "$gd_plug" "$gd_proj"
printf 'not json\n' >"$gd_tpl"
gd_refuse "a template that is not JSON" "unattended-settings.json" "$gd_ok" "$gd_plug" "$gd_proj"
rm -f "$gd_tpl"
gd_refuse "a plugin root without the template" "unattended-settings.json" "$gd_ok" "$gd_plug" "$gd_proj"
gd_reset_tpl

# Q-SR8 after approval: allowedDomains equals the approved list exactly, read only for a detected pack
printf '%s\n' '{"schema":1,"hosts":["api.example.test","cdn.example.test","*.pkg.example.test"]}' >"$gd_hosts_file"
gd_pass "an approved list and a gradlew project" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
t_assert_eq '["api.example.test","cdn.example.test","*.pkg.example.test"]' "$(printf '%s' "$RC_SETTINGS" | jq -c '.sandbox.network.allowedDomains')" "allowedDomains equals the approved list"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.network.strictAllowlist == true' >/dev/null && echo 0 || echo 1)" "strictAllowlist stays true after approval"
gd_pass "an approved list and an empty project" "$gd_ok" "$gd_plug" "$gd_proj_empty"
t_assert_eq '[]' "$(printf '%s' "$RC_SETTINGS" | jq -c '.sandbox.network.allowedDomains')" "an undetected pack contributes no approved host"
# Basis (owner answer Q-P3, decision own-retro-real-pass, D-32): the shipped pack list now holds the
# hosts the owner approved after the real retro pass, so the empty-list case runs on the scratch pack
# copy with an explicit empty list, and the real list is asserted against the approved hosts below.
printf '%s\n' '{"schema":1,"hosts":[]}' >"$gd_hosts_file"
gd_pass "an approved list and an empty hosts array" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
t_assert_eq '[]' "$(printf '%s' "$RC_SETTINGS" | jq -c '.sandbox.network.allowedDomains')" "an empty host list gives an empty allowedDomains"
rm -f "$gd_hosts_file"
gd_pass "a pack without a host list" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
t_assert_eq '[]' "$(printf '%s' "$RC_SETTINGS" | jq -c '.sandbox.network.allowedDomains')" "a missing host list means no approved host"
# the real plugin tree carries the approved hosts in file order, read only for a detected pack
gd_pass "the real pack list and a gradlew project" "$gd_ok" "$gd_plugin" "$gd_proj_gradlew"
t_assert_eq '["repo.maven.apache.org","repo1.maven.org","dl.google.com","services.gradle.org"]' "$(printf '%s' "$RC_SETTINGS" | jq -c '.sandbox.network.allowedDomains')" "the real android pack list gives the approved allowedDomains"
gd_pass "the real pack list and an empty project" "$gd_ok" "$gd_plugin" "$gd_proj_empty"
t_assert_eq '[]' "$(printf '%s' "$RC_SETTINGS" | jq -c '.sandbox.network.allowedDomains')" "an undetected project gets no host from the real pack list"
# malformed host lists are refused naming the file
gd_bad_hosts() {
  printf '%s\n' "$2" >"$gd_hosts_file"
  gd_refuse "the host list with $1" "$gd_hosts_file" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
}
gd_bad_hosts "schema 2" '{"schema":2,"hosts":["api.example.test"]}'
gd_bad_hosts "a scheme" '{"schema":1,"hosts":["https://api.example.test"]}'
gd_bad_hosts "a port" '{"schema":1,"hosts":["api.example.test:443"]}'
gd_bad_hosts "a path" '{"schema":1,"hosts":["api.example.test/v1"]}'
gd_bad_hosts "an uppercase letter" '{"schema":1,"hosts":["API.example.test"]}'
gd_bad_hosts "a bare star" '{"schema":1,"hosts":["*"]}'
gd_bad_hosts "a star without a dotted domain" '{"schema":1,"hosts":["*.test"]}'
gd_bad_hosts "a comma" '{"schema":1,"hosts":["a.example.test,b.example.test"]}'
gd_bad_hosts "a space" '{"schema":1,"hosts":["api example.test"]}'
gd_bad_hosts "a non-string entry" '{"schema":1,"hosts":[7]}'
gd_bad_hosts "hosts that are not an array" '{"schema":1,"hosts":"api.example.test"}'
gd_bad_hosts "a missing schema" '{"hosts":["api.example.test"]}'
printf 'not json\n' >"$gd_hosts_file"
gd_refuse "a host list that is not JSON" "$gd_hosts_file" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
gd_reset_hosts

# data dir: HARNESS_HOME, the default under a scratch HOME, and a relative value
gd_save_home="$HOME"
gd_save_hh="$HARNESS_HOME"
export HARNESS_HOME="$gd/data"
gd_pass "HARNESS_HOME outside the project" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
t_assert_eq "$gd/data" "$RC_DATA_DIR" "RC_DATA_DIR is HARNESS_HOME"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e --arg d "$gd/data" '.sandbox.filesystem.allowWrite | index($d) != null' >/dev/null && echo 0 || echo 1)" "allowWrite lists the HARNESS_HOME directory"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e '.sandbox.filesystem.allowWrite | index("./") != null' >/dev/null && echo 0 || echo 1)" "allowWrite keeps the entry of the template"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e --arg d "$gd/data" '[.sandbox.filesystem.allowWrite[] | select(. == $d)] | length == 1' >/dev/null && echo 0 || echo 1)" "the data directory is listed once"
t_assert_eq 0 "$([ ! -e "$gd/data" ] && echo 0 || echo 1)" "the guard does not create the data directory"
CMD=()
rc_launch_args
gd_check_argv "HARNESS_HOME"
unset HARNESS_HOME
mkdir -p "$gd/home2"
export HOME="$gd/home2"
gd_pass "the default data directory under a scratch HOME" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
t_assert_eq "$HOME/.local/state/harness" "$RC_DATA_DIR" "the default data directory is under HOME/.local/state/harness"
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e --arg d "$HOME/.local/state/harness" '.sandbox.filesystem.allowWrite | index($d) != null' >/dev/null && echo 0 || echo 1)" "allowWrite lists the default data directory"
t_assert_not_contains "$RC_SETTINGS" "$HOME/.claude" "the settings value holds no path under HOME/.claude"
CMD=()
rc_launch_args
gd_check_argv "the default data directory"
for gd_e in "${CMD[@]}"; do
  case "$gd_e" in
    "$HOME/.claude"*) t_assert_eq "no .claude element" "element $gd_e" "a CMD element starts with HOME/.claude" ;;
  esac
done
t_assert_eq 0 "$(printf '%s' "$RC_SETTINGS" | jq -e --arg h "$HOME/.claude" '[.sandbox.filesystem.allowWrite[] | select(startswith($h))] | length == 0' >/dev/null && echo 0 || echo 1)" "no allowWrite entry starts with HOME/.claude"
export HARNESS_HOME="relative/data"
gd_refuse "a relative HARNESS_HOME" "not an absolute path" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
rc=0
PATH="$gd_ok" rc_launch_guard "$gd_plug" "$gd_proj_gradlew" 2>/dev/null || rc=$?
hash -r
t_assert_eq 2 "$rc" "a relative HARNESS_HOME is refused with 2 in the current shell"
t_assert_eq "" "$RC_DATA_DIR" "a refused data directory leaves RC_DATA_DIR empty"
t_assert_eq "" "$RC_SETTINGS" "a refused data directory leaves RC_SETTINGS empty"
export HOME="$gd_save_home" HARNESS_HOME="$gd_save_hh"

# web allow rules: rc_launch_args KIND adds WebSearch and WebFetch for the research stages and for a card launch only
# gd_cmd_settings prints the value that follows --settings in CMD.
gd_cmd_settings() {
  local i n=${#CMD[@]}
  for ((i = 0; i < n; i++)); do
    if [ "${CMD[$i]}" = --settings ]; then
      printf '%s' "${CMD[$((i + 1))]:-}"
      return 0
    fi
  done
  return 1
}
# gd_web_call [KIND]: runs rc_launch_args in this shell into a fresh CMD and keeps the --settings value in GD_VAL.
gd_web_call() {
  CMD=()
  rc_launch_args "$@"
  GD_VAL="$(gd_cmd_settings)"
}
# gd_web_rule_count VALUE NAME: how many times NAME is in the allow list of VALUE.
gd_web_rule_count() { printf '%s' "$1" | jq -r --arg n "$2" '[(.permissions.allow // [])[] | select(. == $n)] | length'; }

gd_pass "a gradlew project for the web allow rules" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
gd_base_allow="$(printf '%s' "$RC_SETTINGS" | jq -c '.permissions.allow')"
gd_base_settings="$RC_SETTINGS"
t_assert_eq 0 "$(gd_web_rule_count "$RC_SETTINGS" WebSearch)" "the guarded value holds no WebSearch rule"
t_assert_eq 0 "$(gd_web_rule_count "$RC_SETTINGS" WebFetch)" "the guarded value holds no WebFetch rule"
# the loop checks the same contract for rc_launch_args task and for rc_launch_args card
for gd_kind in task card; do
  gd_web_call "$gd_kind"
  t_assert_eq 0 "$(printf '%s' "$GD_VAL" | jq -e '.permissions.allow | index("WebSearch") != null and index("WebFetch") != null' >/dev/null && echo 0 || echo 1)" "rc_launch_args $gd_kind allows WebSearch and WebFetch"
  t_assert_eq 0 "$(printf '%s' "$GD_VAL" | jq -e --argjson a "$gd_base_allow" '.permissions.allow == ($a + ["WebSearch", "WebFetch"])' >/dev/null && echo 0 || echo 1)" "rc_launch_args $gd_kind allows the guard list plus the two web names"
  t_assert_eq 0 "$(printf '%s' "$GD_VAL" | jq -e --argjson a "$gd_base_allow" '.permissions.allow[:-2] == $a and .permissions.allow[-2:] == ["WebSearch", "WebFetch"]' >/dev/null && echo 0 || echo 1)" "rc_launch_args $gd_kind keeps the existing rules first, then WebSearch, then WebFetch"
  t_assert_eq 0 "$(printf '%s' "$GD_VAL" | jq -e '(.permissions.allow | index("Bash(./gradlew:*)")) != null and (.permissions.allow | index("Bash(adb:*)")) != null and (.permissions.allow | index("Read")) != null' >/dev/null && echo 0 || echo 1)" "rc_launch_args $gd_kind keeps the pack and template allow rules"
  t_assert_eq "$(printf '%s' "$RC_SETTINGS" | jq -S -c 'del(.permissions.allow)')" "$(printf '%s' "$GD_VAL" | jq -S -c 'del(.permissions.allow)')" "rc_launch_args $gd_kind leaves deny, sandbox and every other key unchanged"
  t_assert_eq "$gd_base_settings" "$RC_SETTINGS" "rc_launch_args $gd_kind leaves RC_SETTINGS byte-identical"
  t_assert_not_contains "$GD_VAL" "WebFetch(" "rc_launch_args $gd_kind adds no domain-scoped WebFetch rule"
  t_assert_eq "$RC_DATA_DIR" "$(printf '%s\n' "${CMD[@]}" | awk 'p { print; exit } $0 == "--add-dir" { p = 1 }')" "rc_launch_args $gd_kind keeps the data directory argument"
done

# kinds without web access, and no kind at all, get the guarded value byte for byte
for gd_kind in build release project_unknown_word tasks; do
  gd_web_call "$gd_kind"
  t_assert_eq "$RC_SETTINGS" "$GD_VAL" "rc_launch_args $gd_kind passes RC_SETTINGS unchanged"
  t_assert_eq 0 "$(gd_web_rule_count "$GD_VAL" WebSearch)" "rc_launch_args $gd_kind holds no WebSearch rule"
  t_assert_eq 0 "$(gd_web_rule_count "$GD_VAL" WebFetch)" "rc_launch_args $gd_kind holds no WebFetch rule"
done
gd_web_call
t_assert_eq "$RC_SETTINGS" "$GD_VAL" "rc_launch_args without a kind passes RC_SETTINGS unchanged"
t_assert_eq 0 "$(gd_web_rule_count "$GD_VAL" WebSearch)" "rc_launch_args without a kind holds no WebSearch rule"
t_assert_eq 0 "$(gd_web_rule_count "$GD_VAL" WebFetch)" "rc_launch_args without a kind holds no WebFetch rule"

# no leak: a web call does not change RC_SETTINGS and the next call of another kind has no web rule
gd_web_call task
t_assert_eq "$gd_base_settings" "$RC_SETTINGS" "RC_SETTINGS is byte-identical after a web call"
gd_web_call build
t_assert_eq "$gd_base_settings" "$GD_VAL" "a build call right after a task call carries the guarded value"
t_assert_eq 0 "$(gd_web_rule_count "$GD_VAL" WebSearch)" "a build call right after a task call has no WebSearch rule"
t_assert_eq 0 "$(gd_web_rule_count "$GD_VAL" WebFetch)" "a build call right after a task call has no WebFetch rule"

# a template that already allows WebSearch: the rule stays in the value exactly once
jq '.permissions.allow += ["WebSearch"]' "$gd_plugin/docs/templates/unattended-settings.json" >"$gd_tpl"
gd_pass "a scratch template that already allows WebSearch" "$gd_ok" "$gd_plug" "$gd_proj_gradlew"
t_assert_eq 1 "$(gd_web_rule_count "$RC_SETTINGS" WebSearch)" "the planted WebSearch rule reaches the guarded value once"
for gd_kind in task card; do
  gd_web_call "$gd_kind"
  t_assert_eq 0 "$(printf '%s' "$GD_VAL" | jq -e '[.permissions.allow[] | select(. == "WebSearch")] | length == 1' >/dev/null && echo 0 || echo 1)" "rc_launch_args $gd_kind holds WebSearch exactly once when it is already allowed"
  t_assert_eq 1 "$(gd_web_rule_count "$GD_VAL" WebFetch)" "rc_launch_args $gd_kind holds WebFetch once when WebSearch is already allowed"
done
gd_reset_tpl
gd_reset_hosts

# no passing guard: the web launch is refused like any other
RC_SETTINGS=""
CMD=()
rc=0
GD_OUT="$(rc_launch_args task 2>&1)" || rc=$?
t_assert_eq 2 "$rc" "rc_launch_args task without a passing guard returns 2"
t_assert_contains "$GD_OUT" "launch refused: rc_launch_guard has not passed" "rc_launch_args task names the missing guard"
rc_launch_args task 2>/dev/null || true
t_assert_eq 0 "${#CMD[@]}" "rc_launch_args task without a passing guard appends nothing"

# ---- git directory denials
# The scratch projects sit under a physical path, so one spelling is expected unless a case plants a symlink. Both
# platform rules run on every host: h_os is redefined and restored.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE || true
gg="$(h_realpath "$gd")/git"
mkdir -p "$gg/plain/.git" "$gg/nogit"
gd_h_os="$(declare -f h_os)"
# gd_darwin, gd_linux: the platform the guard sees until gd_real_os.
# shellcheck disable=SC2329 # the redefined h_os is called by the guard
gd_darwin() { h_os() { echo darwin; }; }
# shellcheck disable=SC2329 # the redefined h_os is called by the guard
gd_linux() { h_os() { echo linux; }; }
gd_real_os() { eval "$gd_h_os"; }
# gd_denies VALUE: the denyWrite entries of VALUE, one per line.
gd_denies() { printf '%s' "$1" | jq -r '(.sandbox.filesystem.denyWrite // [])[]'; }
# gd_names DIR NAME...: one DIR/NAME line per name.
gd_names() {
  local d="$1" n
  shift
  for n in "$@"; do printf '%s/%s\n' "$d" "$n"; done
}
gd_all=(HEAD refs logs packed-refs reftable commondir worktrees)
# gd_keeps_writable VALUE GITDIR: fails when an entry is the git directory or covers a path that must stay writable.
gd_keeps_writable() {
  printf '%s' "$1" | jq -e --arg g "$2" '[(.sandbox.filesystem.denyWrite // [])[]
    | select(. == $g or . == ".git" or test("/(\\.git|harness|objects|info|index|config|hooks)$"))] | length == 0' >/dev/null
}

gd_darwin
gd_pass "git denies: a project without .git" "$gd_ok" "$gd_plugin" "$gg/nogit"
t_assert_eq false "$(printf '%s' "$RC_SETTINGS" | jq -r '.sandbox.filesystem | has("denyWrite")')" "git denies: a project without .git has no denyWrite key"
gd_allow_nogit="$(printf '%s' "$RC_SETTINGS" | jq -c '.sandbox.filesystem.allowWrite')"

gd_pass "git denies: a plain git directory on darwin" "$gd_ok" "$gd_plugin" "$gg/plain"
t_assert_eq "$(gd_names "$gg/plain/.git" "${gd_all[@]}")" "$(gd_denies "$RC_SETTINGS")" "git denies: darwin lists the seven paths in order"
t_assert_exit 0 gd_keeps_writable "$RC_SETTINGS" "$gg/plain/.git"
t_assert_exit 1 gd_keeps_writable "$(printf '%s' "$RC_SETTINGS" | jq -c --arg p "$gg/plain/.git/objects" '.sandbox.filesystem.denyWrite += [$p]')" "$gg/plain/.git"
t_assert_exit 1 gd_keeps_writable "$(printf '%s' "$RC_SETTINGS" | jq -c --arg p "$gg/plain/.git" '.sandbox.filesystem.denyWrite += [$p]')" "$gg/plain/.git"
t_assert_eq "$gd_allow_nogit" "$(printf '%s' "$RC_SETTINGS" | jq -c '.sandbox.filesystem.allowWrite')" "git denies: allowWrite equals the value without .git"

gd_linux
gd_pass "git denies: a plain git directory on linux" "$gd_ok" "$gd_plugin" "$gg/plain"
t_assert_eq "$(gd_names "$gg/plain/.git" HEAD refs logs packed-refs)" "$(gd_denies "$RC_SETTINGS")" "git denies: linux lists only the four ref paths when the others are absent"
t_assert_exit 0 gd_keeps_writable "$RC_SETTINGS" "$gg/plain/.git"
mkdir "$gg/plain/.git/worktrees"
gd_pass "git denies: a git directory with worktrees on linux" "$gd_ok" "$gd_plugin" "$gg/plain"
t_assert_eq "$(gd_names "$gg/plain/.git" HEAD refs logs packed-refs worktrees)" "$(gd_denies "$RC_SETTINGS")" "git denies: linux adds an existing worktrees directory"

# a project spelled through a symlink: both spellings, and the same list in the launch value
gd_darwin
ln -s "$gg/plain" "$gg/link"
gd_pass "git denies: a symlinked project" "$gd_ok" "$gd_plugin" "$gg/link"
gd_both="$(gd_names "$gg/link/.git" "${gd_all[@]}"
  gd_names "$gg/plain/.git" "${gd_all[@]}")"
t_assert_eq "$gd_both" "$(gd_denies "$RC_SETTINGS")" "git denies: a symlinked project lists both spellings"
gd_web_call card
t_assert_eq "$gd_both" "$(gd_denies "$GD_VAL")" "git denies: the card launch value carries the same denyWrite"

# entries the template already has are kept, first, and no path is listed twice
jq --arg h "$gg/plain/.git/HEAD" '.sandbox.filesystem.denyWrite = ["/planted/keep", $h]' "$gd_plugin/docs/templates/unattended-settings.json" >"$gd_tpl"
gd_pass "git denies: a template that already denies paths" "$gd_ok" "$gd_plug" "$gg/plain"
t_assert_eq "$(printf '%s\n' /planted/keep
  gd_names "$gg/plain/.git" "${gd_all[@]}")" "$(gd_denies "$RC_SETTINGS")" "git denies: existing entries stay first and HEAD is listed once"
gd_reset_tpl

# a linked worktree: the denials name the git directory of the main repository
gd_git="$gg/path-git"
gd_mkpath "$gd_git" yes yes
for gd_t in git ls; do
  gd_src="$(command -v "$gd_t")"
  ln -s "$gd_src" "$gd_git/$gd_t"
done
gg_main="$gg/main"
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git init -q "$gg_main"
if [ "$(git -C "$gg_main" rev-parse --show-toplevel)" != "$gg_main" ]; then
  echo "git denies: $gg_main is not the scratch repository, stopping" >&2
  exit 1
fi
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git -C "$gg_main" -c user.name=t -c user.email=t@example.test commit -q --allow-empty -m first
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git -C "$gg_main" worktree add -q -b side "$gg/side"
t_assert_exit 0 test -f "$gg/side/.git"
gd_pass "git denies: a linked worktree" "$gd_git" "$gd_plugin" "$gg/side"
t_assert_eq "$(gd_names "$gg_main/.git" "${gd_all[@]}")" "$(gd_denies "$RC_SETTINGS")" "git denies: a linked worktree lists the main repository paths"
t_assert_not_contains "$(gd_denies "$RC_SETTINGS")" "$gg/side/" "git denies: nothing under the worktree is listed"
gd_refuse "git denies: a linked worktree on a PATH without git" "git directory" "$gd_ok" "$gd_plugin" "$gg/side"

mkdir "$gg/broken"
printf 'gitdir: %s\n' "$gg/nowhere" >"$gg/broken/.git"
gd_refuse "git denies: a .git file that points nowhere" "git directory" "$gd_git" "$gd_plugin" "$gg/broken"
rc=0
PATH="$gd_git" rc_launch_guard "$gd_plugin" "$gg/broken" 2>/dev/null || rc=$?
hash -r
t_assert_eq 2 "$rc" "git denies: the refusal in the current shell returns 2"
t_assert_eq "" "$RC_SETTINGS" "git denies: a refused git directory leaves RC_SETTINGS empty"

# inherited repository variables: -C does not override them, so each one would answer for another repository
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git init -q "$gg/other"
# A .git file that points nowhere already fails under GIT_COMMON_DIR on its own; this one does not, because its git
# directory exists and only the commondir named there is missing.
mkdir "$gg/gd2" "$gg/broken2"
printf 'ref: refs/heads/side\n' >"$gg/gd2/HEAD"
printf '%s\n' "$gg/nowhere" >"$gg/gd2/commondir"
printf 'gitdir: %s\n' "$gg/gd2" >"$gg/broken2/.git"
gd_refuse "git denies: a .git file with a broken commondir" "git directory" "$gd_git" "$gd_plugin" "$gg/broken2"
for gd_var in GIT_DIR GIT_COMMON_DIR; do
  export "$gd_var=$gg/other/.git"
  gd_pass "git denies: a linked worktree with $gd_var" "$gd_git" "$gd_plugin" "$gg/side"
  t_assert_eq "$(gd_names "$gg_main/.git" "${gd_all[@]}")" "$(gd_denies "$RC_SETTINGS")" "git denies: $gd_var does not change the linked worktree paths"
  gd_refuse "git denies: a .git file that points nowhere, with $gd_var" "git directory" "$gd_git" "$gd_plugin" "$gg/broken"
  gd_refuse "git denies: a .git file with a broken commondir, with $gd_var" "git directory" "$gd_git" "$gd_plugin" "$gg/broken2"
  unset "$gd_var"
done
gd_real_os

rd="$gd/read"
mkdir -p "$rd"

# the reader of a refused session preflight
rd_refusal='Shell command failed for pattern "harness-preflight --stage prepare": [stderr]
first cause line
harness-preflight: run /harness:setup'
# rd_result NUM_TURNS TEXT: one result event
rd_result() { jq -nc --argjson n "$1" --arg r "$2" '{type: "result", subtype: "success", is_error: false, num_turns: $n, result: $r}'; }
# rd_read: runs the reader on the scratch stream, keeps its status in RD_RC and its output in RD_OUT
rd_read() {
  RD_RC=0
  RD_OUT="$(rc_preflight_refusal "$rd/stream.jsonl" 2>/dev/null)" || RD_RC=$?
}
{
  printf '%s\n' '{"type":"system","subtype":"init","session_id":"s"}' 'not json'
  rd_result 0 "$rd_refusal"
} >"$rd/stream.jsonl"
rd_read
t_assert_eq "0 first cause line" "$RD_RC $RD_OUT" "ending1: the message is the first line after the stderr marker"
rd_result 0 "${rd_refusal//$'\n'/$'\r\n'}" >"$rd/stream.jsonl"
rd_read
t_assert_eq "0 first cause line" "$RD_RC $RD_OUT" "ending1: carriage returns are removed"
rd_result 0 'Shell command failed for pattern "x": boom
other line
harness-preflight: run /harness:setup' >"$rd/stream.jsonl"
rd_read
t_assert_eq "0 harness-preflight: run /harness:setup" "$RD_RC $RD_OUT" "ending1: without the marker the harness-preflight line is the message"
rd_result 3 "$rd_refusal" >"$rd/stream.jsonl"
rd_read
t_assert_eq "1 " "$RD_RC $RD_OUT" "ending1: a session that ran turns is not a refusal"
rd_result 0 "I saw: $rd_refusal" >"$rd/stream.jsonl"
rd_read
t_assert_eq "1 " "$RD_RC $RD_OUT" "ending1: another result text is not a refusal"
rd_result 0 'Shell command failed for pattern "other-command": [stderr]
boom' >"$rd/stream.jsonl"
rd_read
t_assert_eq "1 " "$RD_RC $RD_OUT" "ending1: another failed command is not a preflight refusal"
{
  rd_result 0 "$rd_refusal"
  rd_result 2 "done"
} >"$rd/stream.jsonl"
rd_read
t_assert_eq "1 " "$RD_RC $RD_OUT" "ending1: only the last result event counts"
printf '%s\n' '{"type":"system","subtype":"init","session_id":"s"}' >"$rd/stream.jsonl"
rd_read
t_assert_eq "1 " "$RD_RC $RD_OUT" "ending1: a stream without a result is not a refusal"
rm -f "$rd/stream.jsonl"
rd_read
t_assert_eq "1 " "$RD_RC $RD_OUT" "ending1: a missing stream is not a refusal"

# the state of the last turn of a stream: open, held (a background task is listed) or final
ts="$work/turn"
mkdir -p "$ts"
TS_INIT='{"type":"system","subtype":"init","session_id":"s"}'
TS_RESULT='{"type":"result","subtype":"success","is_error":false,"result":"ok"}'
TS_BUSY='{"type":"system","subtype":"background_tasks_changed","tasks":[{"type":"local_agent"}]}'
TS_IDLE='{"type":"system","subtype":"background_tasks_changed","tasks":[]}'
# ts_read LINE...: writes the lines as the scratch stream and prints the state the reader gives
ts_read() {
  printf '%s\n' "$@" >"$ts/stream.jsonl"
  rc_turn_state "$ts/stream.jsonl" 2>/dev/null || true
}
t_assert_eq final "$(ts_read "$TS_RESULT")" "ending5: a result closes the turn"
t_assert_eq final "$(ts_read "$TS_INIT" "$TS_RESULT" 'not json' '7' '{"type":"rate_limit_event"}')" "ending5: other lines do not open the turn"
t_assert_eq open "$(ts_read "$TS_RESULT" '{"type":"assistant","message":{}}')" "ending5: an assistant event opens the turn"
t_assert_eq open "$(ts_read "$TS_RESULT" '{"type":"user","message":{}}')" "ending5: a user event opens the turn"
t_assert_eq open "$(ts_read "$TS_RESULT" "$TS_INIT")" "ending5: a new init event opens the turn"
t_assert_eq open "$(ts_read "$TS_RESULT" '{"type":"system","subtype":"task_started"}')" "ending5: a started task opens the turn"
t_assert_eq held "$(ts_read "$TS_INIT" "$TS_BUSY" "$TS_RESULT")" "ending5: a listed background task holds a closed turn"
t_assert_eq held "$(ts_read "$TS_RESULT" "$TS_BUSY")" "ending5: a task listed after the result holds it"
t_assert_eq final "$(ts_read "$TS_BUSY" "$TS_RESULT" "$TS_INIT" "$TS_IDLE" "$TS_RESULT")" "ending5: an emptied list after a new result is final"
t_assert_eq open "$(ts_read "$TS_INIT" "$TS_IDLE")" "ending5: a stream without a result is open"
rm -f "$ts/stream.jsonl"
t_assert_eq open "$(rc_turn_state "$ts/stream.jsonl" 2>/dev/null || true)" "ending5: a missing stream is open"

# cut work: a turn that ended while work was still running
cw="$work/cut"
mkdir -p "$cw"
CW_KILLED='{"type":"system","subtype":"task_updated","patch":{"status":"killed"}}'
CW_STOPPED='{"type":"system","subtype":"task_updated","patch":{"status":"stopped"}}'
CW_DONE='{"type":"system","subtype":"task_updated","patch":{"status":"completed"}}'
CW_SUBKILL='{"type":"result","subtype":"success","is_error":false,"result":"ok","subagent_stats":{"killed":{"system":1}}}'
CW_NOKILL='{"type":"result","subtype":"success","is_error":false,"result":"ok","subagent_stats":{"killed":{"system":0}}}'
# cw_read LINE...: writes the lines as the scratch stream and prints yes when the reader reports cut work
cw_read() {
  printf '%s\n' "$@" >"$cw/stream.jsonl"
  if rc_cut_work "$cw/stream.jsonl" 2>/dev/null; then echo yes; else echo no; fi
}
t_assert_eq yes "$(cw_read "$TS_INIT" "$CW_KILLED" "$TS_RESULT")" "ending2: a killed task is cut work"
t_assert_eq yes "$(cw_read "$TS_INIT" "$CW_STOPPED" "$TS_RESULT")" "ending2: a stopped task is cut work"
t_assert_eq yes "$(cw_read "$TS_INIT" "$CW_SUBKILL")" "ending2: a subagent stopped by the system is cut work"
t_assert_eq yes "$(cw_read "$TS_INIT" 'not json' '7' "$TS_BUSY" "$TS_RESULT")" "ending2: a task still listed at the end is cut work"
t_assert_eq yes "$(cw_read "$CW_KILLED" "$TS_IDLE" "$TS_RESULT" "$TS_INIT" "$TS_RESULT")" "ending2: a killed task counts after later turns"
t_assert_eq no "$(cw_read "$TS_INIT" "$CW_DONE" "$TS_RESULT")" "ending2: a completed task is not cut work"
t_assert_eq no "$(cw_read "$TS_INIT" "$TS_BUSY" "$TS_IDLE" "$TS_RESULT")" "ending2: an emptied task list is not cut work"
t_assert_eq no "$(cw_read "$TS_INIT" "$TS_RESULT")" "ending2: a plain result is not cut work"
t_assert_eq no "$(cw_read "$TS_INIT" "$CW_NOKILL")" "ending2: a zero killed count is not cut work"
rm -f "$cw/stream.jsonl"
t_assert_eq no "$(if rc_cut_work "$cw/stream.jsonl" 2>/dev/null; then echo yes; else echo no; fi)" "ending2: a missing stream has no cut work"

t_assert_eq "" "$(cat "$gd/launch.log")" "no guard case started a claude launch"

t_assert_eq "$gd_sum_before" "$(gd_tree_sum)" "launch guard tests left the real packs and templates byte-identical"

# every embedded Python block is under test
blocks="$(grep -oE "RC_[A-Z_]+_PY <<'PY'" "$repo_root/plugins/harness/lib/run-common.sh" | sed "s/ <<'PY'//" | sort | tr '\n' ' ')"
t_assert_eq "RC_COST_PY RC_DENIALS_PY " "$blocks" "every embedded Python block has a test"

t_summary
