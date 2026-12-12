#!/usr/bin/env bash
# Unit tests for plugins/harness/lib/portable.sh. BSD and GNU variants of stat and uname are
# simulated with function overrides; the bash 3.2 traps are exercised in child shells.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"
# shellcheck source=plugins/harness/lib/portable.sh
# shellcheck disable=SC1091
. "$root/plugins/harness/lib/portable.sh"

BASH_BIN="${BASH:-bash}"
work="$(t_tmpdir)"

# ---- h_os, h_arch, h_have
# shellcheck disable=SC2329
uname() { echo Linux; }
t_assert_eq linux "$(h_os)" "h_os linux"
# shellcheck disable=SC2329
uname() { echo Darwin; }
t_assert_eq darwin "$(h_os)" "h_os darwin"
# shellcheck disable=SC2329
uname() { echo Plan9; }
t_assert_eq unknown "$(h_os)" "h_os unknown"
# shellcheck disable=SC2329
uname() { echo aarch64; }
t_assert_eq arm64 "$(h_arch)" "h_arch aarch64"
# shellcheck disable=SC2329
uname() { echo arm64; }
t_assert_eq arm64 "$(h_arch)" "h_arch arm64"
# shellcheck disable=SC2329
uname() { echo amd64; }
t_assert_eq x86_64 "$(h_arch)" "h_arch amd64"
unset -f uname
case "$(h_os)" in darwin | linux) t__pass ;; *) t__fail "h_os on this host: $(h_os)" ;; esac
t_assert_exit 0 h_have bash
t_assert_exit 1 h_have no-such-command-for-harness-test

# ---- h_mtime: GNU and BSD stat simulated, then the real stat
printf 'x' >"$work/f"
# shellcheck disable=SC2329
stat() { if [ "$1" = -c ] && [ "$2" = %Y ]; then echo 1111; return 0; fi; return 1; }
t_assert_eq 1111 "$(h_mtime "$work/f")" "h_mtime GNU form"
# shellcheck disable=SC2329
stat() { if [ "$1" = -f ] && [ "$2" = %m ]; then echo 2222; return 0; fi; return 1; }
t_assert_eq 2222 "$(h_mtime "$work/f")" "h_mtime BSD form"
# shellcheck disable=SC2329
stat() { return 1; }
t_assert_exit 1 h_mtime "$work/f"
unset -f stat
touch -t 202001020304 "$work/f"
real="$(python3 -I -c 'import os, sys; print(int(os.stat(sys.argv[1]).st_mtime))' "$work/f")"
t_assert_eq "$real" "$(h_mtime "$work/f")" "h_mtime real file"
t_assert_exit 1 h_mtime "$work/missing"

# ---- clocks
t_assert_eq 1767607200 "$(HARNESS_FAKE_NOW=1767607200 h_epoch_now)" "h_epoch_now fake"
t_assert_exit 2 env HARNESS_FAKE_NOW=abc "$BASH_BIN" -c ". '$root/plugins/harness/lib/portable.sh'; h_epoch_now"
real_now="$(h_epoch_now)"
now_ref="$(python3 -I -c 'import time; print(int(time.time()))')"
if [ "$real_now" -ge "$now_ref" ] && [ "$((real_now - now_ref))" -le 2 ]; then t__pass; else t__fail "h_epoch_now real: $real_now vs $now_ref"; fi
ns="$(h_now_ns)"
if [[ $ns =~ ^[0-9]{19}$ ]]; then t__pass; else t__fail "h_now_ns not 19 digits: $ns"; fi
t_assert_eq 1767607200000000000 "$(HARNESS_FAKE_NOW=1767607200 h_now_ns)" "h_now_ns fake"
t_assert_eq 1970-01-01T00:00:00Z "$(h_iso_from_epoch 0)" "iso epoch 0"
t_assert_eq 2023-11-14T22:13:20Z "$(h_iso_from_epoch 1700000000)" "iso 1700000000"
t_assert_exit 2 h_iso_from_epoch abc
t_assert_eq 1700000000 "$(h_epoch_from_iso 2023-11-14T22:13:20Z)" "epoch from Z"
t_assert_eq 1700000000 "$(h_epoch_from_iso 2023-11-14T22:13:20)" "epoch from naive"
t_assert_eq 1700000000 "$(h_epoch_from_iso 2023-11-14T23:13:20+01:00)" "epoch from offset"
t_assert_exit 1 h_epoch_from_iso not-a-date

# ---- h_parse_clock_reset on the host clock rules; 1767607200 = 2026-01-05T10:00:00Z, a Monday
export TZ=UTC
mon10=1767607200
t_assert_eq 2026-01-05T15:02:00Z "$(h_parse_clock_reset 'resets 3pm' $mon10)" "reset 3pm same day"
t_assert_eq 2026-01-05T15:02:00Z "$(h_parse_clock_reset 'You hit the limit; resets 3PM (UTC)' $mon10)" "reset 3PM case"
t_assert_eq 2026-01-05T15:32:00Z "$(h_parse_clock_reset 'resets 3:30pm' $mon10)" "reset 3:30pm"
t_assert_eq 2026-01-06T09:02:00Z "$(h_parse_clock_reset 'resets 9am' $mon10)" "reset 9am rolls to next day"
t_assert_eq 2026-01-06T00:02:00Z "$(h_parse_clock_reset 'resets 12am' $mon10)" "reset 12am is midnight"
t_assert_eq 2026-01-05T12:02:00Z "$(h_parse_clock_reset 'resets 12pm' $mon10)" "reset 12pm is noon"
t_assert_eq 2026-01-09T15:02:00Z "$(h_parse_clock_reset 'resets Fri 3pm' $mon10)" "reset named weekday"
t_assert_eq 2026-01-09T15:02:00Z "$(h_parse_clock_reset 'resets Friday 3pm' $mon10)" "reset full weekday name"
# 15:01 is still before 15:00 + 120 s, so today's slot is used; 15:03 is past it
t_assert_eq 2026-01-05T15:02:00Z "$(h_parse_clock_reset 'resets 3pm' $((mon10 + 5 * 3600 + 60)))" "reset boundary inside grace"
t_assert_eq 2026-01-06T15:02:00Z "$(h_parse_clock_reset 'resets 3pm' $((mon10 + 5 * 3600 + 180)))" "reset boundary past grace"
t_assert_exit 1 h_parse_clock_reset 'no phrase here' $mon10
t_assert_exit 1 h_parse_clock_reset 'resets 13pm' $mon10
t_assert_eq 2026-01-05T20:02:00Z "$(TZ=America/New_York h_parse_clock_reset 'resets 3pm' $mon10)" "reset in a non-UTC zone"
t_assert_eq 2026-01-05T15:02:00Z "$(HARNESS_FAKE_NOW=$mon10 h_parse_clock_reset 'resets 3pm')" "reset with fake clock"

# ---- h_timeout: real binary path, then the python fallback (h_have forced to fail)
rc=0
h_timeout 5 true || rc=$?
t_assert_eq 0 "$rc" "h_timeout passes success"
rc=0
h_timeout 5 "$BASH_BIN" -c 'exit 3' || rc=$?
t_assert_eq 3 "$rc" "h_timeout passes exit code"
rc=0
h_timeout 1 sleep 5 || rc=$?
t_assert_eq 124 "$rc" "h_timeout exit 124"
rc=0
h_timeout 1 no-such-command-for-harness-test || rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then t__pass; else t__fail "h_timeout missing command gave $rc"; fi
t_assert_exit 2 h_timeout 5
t_assert_exit 2 h_timeout abc true
(
  # shellcheck disable=SC2329
  h_have() { return 1; }
  rc=0
  h_timeout 5 true || rc=$?
  t_assert_eq 0 "$rc" "fallback passes success"
  rc=0
  h_timeout 5 "$BASH_BIN" -c 'exit 3' || rc=$?
  t_assert_eq 3 "$rc" "fallback passes exit code"
  rc=0
  h_timeout 1 sleep 5 || rc=$?
  t_assert_eq 124 "$rc" "fallback exit 124"
  rc=0
  h_timeout 1 no-such-command-for-harness-test || rc=$?
  t_assert_eq 127 "$rc" "fallback missing command"
  rc=0
  # shellcheck disable=SC2016
  h_timeout 1 "$BASH_BIN" -c 'sleep 30 >/dev/null 2>&1 & echo $! >"$1"; wait' _ "$work/childpid" || rc=$?
  t_assert_eq 124 "$rc" "fallback group kill exit"
  alive=1
  n=0
  while [ "$n" -lt 20 ]; do
    if ! kill -0 "$(cat "$work/childpid")" 2>/dev/null; then alive=0; break; fi
    sleep 0.2
    n=$((n + 1))
  done
  t_assert_eq 0 "$alive" "fallback killed the grandchild"
  echo "$T_PASS $T_FAIL" >"$work/sub-counts"
)
read -r sub_pass sub_fail <"$work/sub-counts"
T_PASS=$sub_pass
T_FAIL=$sub_fail

# ---- h_sha256, h_realpath, h_mktemp_dir, h_confirm
printf 'abc' >"$work/abc"
abc_sum=ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
t_assert_eq "$abc_sum" "$(h_sha256 "$work/abc")" "h_sha256 file"
t_assert_eq "$abc_sum" "$(printf 'abc' | h_sha256)" "h_sha256 stdin"
(
  # shellcheck disable=SC2329
  h_have() { [ "$1" != shasum ]; }
  t_assert_eq "$abc_sum" "$(h_sha256 "$work/abc")" "h_sha256 without shasum"
  # shellcheck disable=SC2329
  h_have() { [ "$1" != shasum ] && [ "$1" != sha256sum ]; }
  t_assert_eq "$abc_sum" "$(h_sha256 "$work/abc")" "h_sha256 python fallback"
  echo "$T_PASS $T_FAIL" >"$work/sub-counts"
)
read -r sub_pass sub_fail <"$work/sub-counts"
T_PASS=$sub_pass
T_FAIL=$sub_fail

mkdir -p "$work/real/dir"
ln -s "$work/real/dir" "$work/link"
ln -s "$work/abc" "$work/abclink"
want_dir="$(cd "$work/real/dir" && pwd -P)"
t_assert_eq "$want_dir" "$(h_realpath "$work/link")" "h_realpath symlinked dir"
t_assert_eq "$want_dir" "$(h_realpath "$work/real/dir/../dir")" "h_realpath dotdot"
t_assert_eq "$(cd "$work" && pwd -P)/abc" "$(h_realpath "$work/abclink")" "h_realpath symlinked file"

tmp_made="$(TMPDIR="$work/" h_mktemp_dir probe)"
if [ -d "$tmp_made" ]; then t__pass; else t__fail "h_mktemp_dir did not create a directory"; fi
case "$tmp_made" in "$work"/probe.*) t__pass ;; *) t__fail "h_mktemp_dir path: $tmp_made" ;; esac
t_assert_exit 2 h_mktemp_dir 'bad/prefix'

t_assert_exit 0 env ASSUME_YES=1 "$BASH_BIN" -c ". '$root/plugins/harness/lib/portable.sh'; h_confirm go"
t_assert_exit 0 env ASSUME_YES=yes "$BASH_BIN" -c ". '$root/plugins/harness/lib/portable.sh'; h_confirm go"
rc=0
printf 'y\n' | h_confirm "go" 2>/dev/null || rc=$?
t_assert_eq 0 "$rc" "h_confirm y"
rc=0
printf 'n\n' | h_confirm "go" 2>/dev/null || rc=$?
t_assert_eq 1 "$rc" "h_confirm n"
rc=0
h_confirm "go" 2>/dev/null </dev/null || rc=$?
t_assert_eq 1 "$rc" "h_confirm EOF is no"

# ---- arrays under set -u (bash 3.2 trap)
# shellcheck disable=SC2016
t_assert_exit 0 "$BASH_BIN" -c 'set -u; a=(); printf "%s" ${a[@]+"${a[@]}"}'
t_assert_eq 0 "$("$BASH_BIN" -c ". '$root/plugins/harness/lib/portable.sh'; set -u; a=(); h_array_len a")" "h_array_len empty"
t_assert_eq 3 "$("$BASH_BIN" -c ". '$root/plugins/harness/lib/portable.sh'; set -u; a=(x y z); h_array_len a")" "h_array_len three"
t_assert_eq 0 "$("$BASH_BIN" -c ". '$root/plugins/harness/lib/portable.sh'; set -u; h_array_len never_declared")" "h_array_len unset"
t_assert_eq 1 "$("$BASH_BIN" -c ". '$root/plugins/harness/lib/portable.sh'; set -u; a=(x); h_array_len a >/dev/null; case \$- in *u*) echo 1;; *) echo 0;; esac")" "h_array_len keeps set -u"
t_assert_exit 2 h_array_len 'a;b'

# ---- the traps of R4.6
read -r -d '' multi <<'DOC' || true
line one
line two
DOC
t_assert_eq "line one"$'\n'"line two" "${multi%$'\n'}" "read -d empty delimiter"
# shellcheck disable=SC2016
q="$(printf '%q' 'a b$c')"
# shellcheck disable=SC2016
t_assert_eq 'a b$c' "$("$BASH_BIN" -c "printf '%s' $q")" "printf %q round trip"
printf 'alpha\n' >"$work/sedin"
sed 's/alpha/beta/' "$work/sedin" >"$work/sedout"
t_assert_eq beta "$(cat "$work/sedout")" "sed without in-place"
mkdir -p "$work/tree"
printf 'one' >"$work/tree/a b.txt"
printf 'two' >"$work/tree/c.txt"
count="$(find "$work/tree" -type f -print0 | xargs -0 cat | wc -c | tr -d ' ')"
t_assert_eq 6 "$count" "find -print0 | xargs -0 with spaces"
t_assert_eq 'a,b,' "$(printf 'a\0b\0' | xargs -0 printf '%s,')" "xargs -0 printf"
# shellcheck disable=SC2126
t_assert_eq 2 "$(printf 'a1\nb2\nc3\n' | grep -E '[ab][0-9]' | wc -l | tr -d ' ')" "grep -E instead of perl regex"
t_assert_eq 'x:3' "$(printf 'x 3\n' | awk '{ printf "%s:%d", $1, $2 }')" "awk portable subset"
t_assert_eq 'abc' "$(printf 'a,b,c\n' | awk -F, '{ print substr($1,1,1) $2 $3 }')" "awk substr and fields"
bsd_ns="$(date +%s)000000000"
if [[ $bsd_ns =~ ^[0-9]{19}$ ]]; then t__pass; else t__fail "seconds plus zero padding is not 19 digits: $bsd_ns"; fi

# ---- h_exec_session, h_stop_group
# This section uses no network and no model call: only local processes, ps and python3.
mkdir -p "$work/home" "$work/harness-home"

# poll_file <path>: bounded poll, 20 x 0.2 s, succeeds once the file is non-empty.
poll_file() {
  local n=0
  while [ "$n" -lt 20 ]; do
    if [ -s "$1" ]; then return 0; fi
    sleep 0.2
    n=$((n + 1))
  done
  return 1
}
# group_live <pgid>: prints the pids of live (not zombie) members of the group.
group_live() {
  ps -axo pid=,pgid=,stat= | awk -v g="$1" '$2 == g && $3 !~ /^Z/ { print $1 }'
}
# poll_group_gone <pgid>: bounded poll, 20 x 0.2 s, succeeds once no live member is left.
poll_group_gone() {
  local n=0
  while [ "$n" -lt 20 ]; do
    if [ -z "$(group_live "$1")" ]; then return 0; fi
    sleep 0.2
    n=$((n + 1))
  done
  return 1
}
# pid_live <pid>: succeeds while the pid is a live (not zombie) process.
pid_live() {
  ps -axo pid=,stat= | awk -v p="$1" '$1 == p && $2 !~ /^Z/ { f = 1 } END { exit !f }'
}

# T1: the command leads a new session and process group; $! is the group id
# shellcheck disable=SC2016
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session "$BASH_BIN" -c 'echo "$$" >"$1"; sleep 29' _ "$work/lead" ) &
lead=$!
if poll_file "$work/lead"; then
  lead_pgid="$(ps -axo pid=,pgid= | awk -v p="$lead" '$1 == p { print $2 }')"
  t_assert_eq "$lead" "$lead_pgid" "leader pgid equals the background pid"
  t_assert_eq "$lead" "$(cat "$work/lead")" "leader runs under the background pid"
else
  t__fail "session leader did not start"
  kill -KILL -- "-$lead" 2>/dev/null || true
  kill -KILL "$lead" 2>/dev/null || true
fi
HOME="$work/home" HARNESS_HOME="$work/harness-home" h_stop_group "$lead" 1 >/dev/null
{ wait "$lead"; } 2>/dev/null || true

# T2: exit codes; h_exec_session execs, so it only ever runs in a subshell
rc=0
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session no-such-command-for-harness-test ) 2>/dev/null || rc=$?
t_assert_eq 127 "$rc" "missing command maps to 127"
printf x >"$work/noexec"
rc=0
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session "$work/noexec" ) 2>/dev/null || rc=$?
t_assert_eq 126 "$rc" "non-executable file maps to 126"
printf '\001\002\003' >"$work/badexec"
chmod +x "$work/badexec"
rc=0
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session "$work/badexec" ) 2>/dev/null || rc=$?
t_assert_eq 126 "$rc" "non-script executable maps to 126"
t_assert_exit 2 h_exec_session

# T3: the calling shell survives a subshell that execs
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session true )
t_assert_eq alive "$(printf alive)" "calling shell survives h_exec_session"

# T4: the SIGPIPE disposition is restored, so a closed pipe stays quiet
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session sh -c 'yes | head -1 >/dev/null; echo done' ) >"$work/t4.out" 2>"$work/t4.err" || true
t_assert_not_contains "$(cat "$work/t4.err")" "Broken pipe" "restored SIGPIPE prints no Broken pipe"
t_assert_eq "done" "$(cat "$work/t4.out")" "restored SIGPIPE child completes"

# T5: a job-control leader cannot start a session and must still run the command
: >"$work/t5.out"
# shellcheck disable=SC2016
HOME="$work/home" HARNESS_HOME="$work/harness-home" "$BASH_BIN" -c '. "$1"; set -m; ( h_exec_session "$BASH" -c "echo ran >\"\$1\"" _ "$2" ) & wait' _ "$root/plugins/harness/lib/portable.sh" "$work/t5.out" 2>"$work/t5.err" || true
t_assert_contains "$(cat "$work/t5.out")" ran "job-control leader still runs the command"

# T6: a member of the group is stopped together with its leader
cat >"$work/stage.sh" <<'STAGE_EOF'
#!/usr/bin/env bash
sleep 29 &
echo "$!" >"$1/gc"
if [ "${2:-}" = detached ]; then
  python3 -I -c 'import os, sys, time; os.setsid(); open(sys.argv[1], "w").write(str(os.getpid())); time.sleep(29)' "$1/detached" &
fi
wait
STAGE_EOF
rm -f "$work/gc" "$work/detached"
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session "$BASH_BIN" "$work/stage.sh" "$work" ) &
pgid=$!
if poll_file "$work/gc"; then
  out="$(HOME="$work/home" HARNESS_HOME="$work/harness-home" h_stop_group "$pgid" 2)" || out="stop failed"
  rc=0
  poll_group_gone "$pgid" || rc=$?
  if [ "$rc" != 0 ]; then kill -KILL -- "-$pgid" 2>/dev/null || true; fi
  t_assert_eq 0 "$rc" "group stop leaves no live member of the group"
  t_assert_eq "" "$out" "group stop prints no survivors"
else
  t__fail "in-group stage did not start"
  kill -KILL -- "-$pgid" 2>/dev/null || true
  kill -KILL "$pgid" 2>/dev/null || true
fi
{ wait "$pgid"; } 2>/dev/null || true

# T7: a grandchild that left the group is listed as a survivor and left running
rm -f "$work/gc" "$work/detached"
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session "$BASH_BIN" "$work/stage.sh" "$work" detached ) &
pgid=$!
if poll_file "$work/gc" && poll_file "$work/detached"; then
  out="$(HOME="$work/home" HARNESS_HOME="$work/harness-home" h_stop_group "$pgid" 2)" || out="stop failed"
  d="$(cat "$work/detached")"
  gc="$(cat "$work/gc")"
  rc=0
  printf '%s\n' "$out" | grep -xE "survivor pid=$d ppid=[0-9]+ pgid=$d" >/dev/null || rc=$?
  t_assert_eq 0 "$rc" "detached grandchild is listed as a survivor"
  t_assert_not_contains "$out" "survivor pid=$gc " "in-group member is not listed"
  count="$(printf '%s\n' "$out" | grep -c '^survivor ' || true)"
  t_assert_eq 1 "$count" "exactly one survivor is listed"
else
  t__fail "detached grandchild did not start"
  kill -KILL -- "-$pgid" 2>/dev/null || true
  kill -KILL "$pgid" 2>/dev/null || true
fi
{ wait "$pgid"; } 2>/dev/null || true
d=""
if [ -s "$work/detached" ]; then d="$(cat "$work/detached")"; fi
if [ -n "$d" ]; then
  kill "$d" 2>/dev/null || true
  n=0
  while [ "$n" -lt 20 ]; do
    if ! pid_live "$d"; then break; fi
    sleep 0.2
    n=$((n + 1))
  done
  if pid_live "$d"; then kill -KILL "$d" 2>/dev/null || true; fi
fi

# T8: a group that ignores TERM is killed after the grace period
cat >"$work/stage8.sh" <<'STAGE_EOF'
#!/usr/bin/env bash
trap '' TERM
sleep 29 &
echo ready >"$1/t8.ready"
while :; do wait; done
STAGE_EOF
rm -f "$work/t8.ready"
( HOME="$work/home" HARNESS_HOME="$work/harness-home" h_exec_session "$BASH_BIN" "$work/stage8.sh" "$work" ) &
pgid=$!
if poll_file "$work/t8.ready"; then
  out="$(HOME="$work/home" HARNESS_HOME="$work/harness-home" h_stop_group "$pgid" 1)" || out="stop failed"
  rc=0
  poll_group_gone "$pgid" || rc=$?
  if [ "$rc" != 0 ]; then kill -KILL -- "-$pgid" 2>/dev/null || true; fi
  t_assert_eq 0 "$rc" "TERM-ignoring group is killed"
  t_assert_eq "" "$out" "TERM-ignoring group prints no survivors"
else
  t__fail "TERM-ignoring stage did not start"
  kill -KILL -- "-$pgid" 2>/dev/null || true
  kill -KILL "$pgid" 2>/dev/null || true
fi
{ wait "$pgid"; } 2>/dev/null || true

# T10: refused and malformed arguments
t_assert_exit 2 h_stop_group 0 1
t_assert_exit 2 h_stop_group 1 1
t_assert_exit 2 h_stop_group abc 1
t_assert_exit 2 h_stop_group 5 x
t_assert_exit 2 h_stop_group
t_assert_exit 2 h_stop_group 5
own="$(ps -axo pid=,pgid= | awk -v p="$$" '$1 == p { print $2 }')"
if [ -n "$own" ]; then
  rc=0
  err="$(h_stop_group "$own" 1 2>&1)" || rc=$?
  t_assert_eq 2 "$rc" "own group is refused"
  t_assert_contains "$err" "refusing process group" "own group refusal is explained"
else
  t__fail "could not read the pgid of the test shell"
fi
t__pass # the test shell is still alive after every refusal

# T11: zombie rows are not reported, garbage rows are skipped, live rows are sorted
mkdir -p "$work/stubs"
cat >"$work/stubs/ps" <<'STUB_EOF'
#!/bin/sh
printf '%s\n' '2000000003 1 2000000000 Ss'
printf '%s\n' '2000000002 2000000001 2000000000 Z'
printf '%s\n' 'not a row'
printf '%s\n' '2000000001 1 2000000000 S'
STUB_EOF
chmod +x "$work/stubs/ps"
out="$(PATH="$work/stubs:$PATH" HOME="$work/home" HARNESS_HOME="$work/harness-home" h_stop_group 2000000000 0)" || out="stop failed"
want="survivor pid=2000000001 ppid=1 pgid=2000000000"$'\n'"survivor pid=2000000003 ppid=1 pgid=2000000000"
t_assert_eq "$want" "$out" "live rows are reported sorted"
t_assert_not_contains "$out" 2000000002 "zombie row is not reported"

t_summary
