#!/usr/bin/env bash
# Tests of deferred reporting in tools/tests/lib.sh and tools/tests/run.sh: the verdict PASS-WITH-DEFERRED with its
# lines and the count line, unchanged output without a deferral, t_defer, the probes t_can_ps and t_can_bind, t_port,
# and the printed lines against `harness-verify deferred-lint`. Runner cases run on copies of run.sh and lib.sh with
# planted test files in scratch. The probes only ever reach stub `ps` and `python3` executables, so no case calls the
# real ps or opens a socket. HOME and HARNESS_HOME are scratch.
# Quarantine cases run on a scratch copy of the repository layout with a planted quarantine-<name>.sh.
# One runner case puts a stub rm on the PATH of its child run: a refused scratch removal changes no verdict.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

work="$(t_tmpdir)"
export HOME="$work/home" HARNESS_HOME="$work/hh"
mkdir -p "$HOME" "$HARNESS_HOME"

# assert_same <expected file> <actual file> <message>: byte comparison
assert_same() {
  if cmp -s "$1" "$2"; then
    t__pass
  else
    t__fail "$3: $(diff "$1" "$2" || true)"
  fi
}

# new_suite: prints a scratch directory that holds copies of the runner and the library
new_suite() {
  local d
  d="$(t_tmpdir)"
  cp "$here/run.sh" "$here/lib.sh" "$d/"
  printf '%s\n' "$d"
}

# plant <dir> <name> <body>: a test file that sources the copied lib.sh
plant() {
  # shellcheck disable=SC2016 # the planted file expands BASH_SOURCE, not this shell
  printf '#!/usr/bin/env bash\nset -euo pipefail\n. "${BASH_SOURCE[0]%%/*}/lib.sh"\n%s\nt_summary\n' "$3" >"$1/test-$2.sh"
}

# run_suite <dir>: runs the copied runner into <dir>/out and sets rc. The outer run exports its own prefix, which
# would filter out every planted file.
run_suite() {
  rc=0
  HARNESS_TEST_ONLY='' "${BASH:-bash}" "$1/run.sh" >"$1/out" 2>&1 || rc=$?
}

clean='t_assert_eq a a'
failing='t_assert_eq a b'
deferral='t_defer "run ps" "bash tools/tests/run.sh"'

# ---- a clean file is PASS, deferred files are PASS-WITH-DEFERRED with their lines and are counted
d="$(new_suite)"
plant "$d" a-clean "$clean"
plant "$d" b-deferred "$clean; $deferral"
plant "$d" c-deferred 't_defer "bind a port" "bash tools/tests/run.sh"; t_defer "run the tool" "harness-fixture-only-tool --x" harness-fixture-only-tool'
run_suite "$d"
cat >"$d/want" <<'EOF'
PASS test-a-clean.sh (PASS 1 / FAIL 0)
PASS-WITH-DEFERRED test-b-deferred.sh (PASS 1 / FAIL 0 / DEFERRED 1)
    DEFERRED (owner-consent): bash tools/tests/run.sh # sandbox: run ps
PASS-WITH-DEFERRED test-c-deferred.sh (PASS 0 / FAIL 0 / DEFERRED 2)
    DEFERRED (owner-consent): bash tools/tests/run.sh # sandbox: bind a port
    DEFERRED (tool-absent:harness-fixture-only-tool): harness-fixture-only-tool --x
2 file(s) with deferred assertions
ran 3 file(s), 0 failed
EOF
assert_same "$d/want" "$d/out" "output with two deferred files"
t_assert_eq 0 "$rc" "deferrals do not change the exit status"

# ---- a failed assertion next to a deferred one stays FAIL and is not counted as deferred
d="$(new_suite)"
plant "$d" a-clean "$clean"
plant "$d" b-deferred "$clean; $deferral"
plant "$d" c-failed "$deferral; $failing"
run_suite "$d"
cat >"$d/want" <<'EOF'
PASS test-a-clean.sh (PASS 1 / FAIL 0)
PASS-WITH-DEFERRED test-b-deferred.sh (PASS 1 / FAIL 0 / DEFERRED 1)
    DEFERRED (owner-consent): bash tools/tests/run.sh # sandbox: run ps
FAIL test-c-failed.sh (exit 1)
    DEFERRED (owner-consent): bash tools/tests/run.sh # sandbox: run ps
    FAIL: assert_eq: expected [a] got [b]
    PASS 0 / FAIL 1 / DEFERRED 1
1 file(s) with deferred assertions
ran 3 file(s), 1 failed
EOF
assert_same "$d/want" "$d/out" "output with a failed and deferred file"
t_assert_eq 1 "$rc" "a failed file fails the run"

# ---- without a deferral the output is the one the runner and library printed before deferrals existed
d="$(new_suite)"
plant "$d" a-clean "$clean"
plant "$d" b-failed "$failing"
run_suite "$d"
cat >"$d/want" <<'EOF'
PASS test-a-clean.sh (PASS 1 / FAIL 0)
FAIL test-b-failed.sh (exit 1)
    FAIL: assert_eq: expected [a] got [b]
    PASS 0 / FAIL 1
ran 2 file(s), 1 failed
EOF
assert_same "$d/want" "$d/out" "output without a deferral"
t_assert_eq 1 "$rc" "a failed file fails the run without a deferral"

rc=0
# shellcheck disable=SC2016 # the child shell expands these
"${BASH:-bash}" -c '. "$1"; t_assert_eq a a; t_summary' _ "$here/lib.sh" >"$work/summary.out" 2>&1 || rc=$?
printf 'PASS 1 / FAIL 0\n' >"$work/summary.want"
assert_same "$work/summary.want" "$work/summary.out" "t_summary without a deferral"
t_assert_eq 0 "$rc" "t_summary without a failure exits 0"

# ---- a hand-printed line at column 0 is detected, a mention after other text is not
d="$(new_suite)"
plant "$d" a-hand "echo 'DEFERRED (owner-consent): bash x.sh # sandbox: by hand'; $clean"
plant "$d" b-mention "echo 'note: DEFERRED (owner-consent): bash x.sh is only mentioned'; $clean"
run_suite "$d"
cat >"$d/want" <<'EOF'
PASS-WITH-DEFERRED test-a-hand.sh (PASS 1 / FAIL 0)
    DEFERRED (owner-consent): bash x.sh # sandbox: by hand
PASS test-b-mention.sh (PASS 1 / FAIL 0)
1 file(s) with deferred assertions
ran 2 file(s), 0 failed
EOF
assert_same "$d/want" "$d/out" "output with hand-printed lines"
t_assert_eq 0 "$rc" "hand-printed lines do not change the exit status"

# ---- a removal the host refuses leaves the files and does not change the verdict
# The stub refuses the recursive removal of a directory that holds a file named refused, with the message of a real rm,
# and hands every other call to /bin/rm. Only the child run sees it; its TMPDIR lies in the suite directory, so the
# cleanup of this shell removes what the child leaves.
d="$(new_suite)"
mkdir -p "$d/bin" "$d/tmp"
cat >"$d/bin/rm" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = -rf ] && [ -e "$2/refused" ]; then
  echo "rm: $2: Operation not permitted" >&2
  exit 1
fi
exec /bin/rm "$@"
EOF
chmod +x "$d/bin/rm"
# shellcheck disable=SC2016 # the planted file expands this, not this shell
two_dirs='kept="$(t_tmpdir)"; : >"$kept/refused"; t_tmpdir >/dev/null'
plant "$d" a-kept "$two_dirs; $clean"
plant "$d" b-failed "$two_dirs; $failing"
rc=0
env PATH="$d/bin:$PATH" TMPDIR="$d/tmp" HARNESS_TEST_ONLY='' "${BASH:-bash}" "$d/run.sh" >"$d/out" 2>&1 || rc=$?
cat >"$d/want" <<'EOF'
PASS test-a-kept.sh (PASS 1 / FAIL 0)
FAIL test-b-failed.sh (exit 1)
    FAIL: assert_eq: expected [a] got [b]
    PASS 0 / FAIL 1
ran 2 file(s), 1 failed
EOF
assert_same "$d/want" "$d/out" "output when a removal is refused"
t_assert_eq 1 "$rc" "a refused removal does not hide a failed assertion"
left="$(find "$d/tmp" -maxdepth 1 -type d -name 'harness-t.*' | grep -c '' || true)"
t_assert_eq 2 "$((left))" "only the refused directory of each file is left"

# ---- t_defer
# child <script>: runs the script in a child shell that sources lib.sh, then prints pass, fail and deferred counts.
# Stdout goes to $work/child.out.
child() {
  local child_rc=0
  # shellcheck disable=SC2016 # the child shell expands these
  "${BASH:-bash}" -c '. "$1"; eval "$2"; printf "counts %s %s %s\n" "$T_PASS" "$T_FAIL" "$T_DEFER"' _ "$here/lib.sh" "$1" >"$work/child.out" 2>"$work/child.err" || child_rc=$?
  t_assert_eq 0 "$child_rc" "child shell for: $1"
}

child "$clean; $deferral"
printf '%s\n' 'DEFERRED (owner-consent): bash tools/tests/run.sh # sandbox: run ps' 'counts 1 0 1' >"$work/child.want"
assert_same "$work/child.want" "$work/child.out" "t_defer raises its own count and leaves the pass count"

child 't_defer "run the tool" "harness-fixture-only-tool --x" harness-fixture-only-tool'
printf '%s\n' 'DEFERRED (tool-absent:harness-fixture-only-tool): harness-fixture-only-tool --x' 'counts 0 0 1' >"$work/child.want"
assert_same "$work/child.want" "$work/child.out" "t_defer with an absent tool"

printf '%s\n' 'counts 0 1 0' >"$work/child.want"
child 't_defer "run the tool" "bash a.sh" bash'
assert_same "$work/child.want" "$work/child.out" "t_defer with a present tool is a failure and prints no line"
child 't_defer "" "bash a.sh"'
assert_same "$work/child.want" "$work/child.out" "t_defer without <what> is a failure and prints no line"
child 't_defer "run ps" ""'
assert_same "$work/child.want" "$work/child.out" "t_defer without <exact command> is a failure and prints no line"

# ---- the probes, against stubs that record each call and exit with a chosen status
stubs="$(t_tmpdir)"
for tool in ps python3; do
  cat >"$stubs/$tool" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$STUB_LOG"
exit "$STUB_RC"
EOF
  chmod +x "$stubs/$tool"
done

# probe <function> <stub status> [NAME=value...]: runs the probe in a child, sets verdict and calls
probe() {
  local fn="$1" status="$2"
  shift 2
  : >"$work/calls"
  # shellcheck disable=SC2016 # the child shell expands these
  verdict="$(env PATH="$stubs:$PATH" STUB_LOG="$work/calls" STUB_RC="$status" ${1+"$@"} "${BASH:-bash}" -c '. "$1"; if "$2"; then echo usable; else echo refused; fi' _ "$here/lib.sh" "$fn")"
  calls="$(cat "$work/calls")"
}

for pair in t_can_ps:ps t_can_bind:python3; do
  fn="${pair%:*}"
  tool="${pair#*:}"
  probe "$fn" 0
  t_assert_eq usable "$verdict" "$fn when the operation works"
  t_assert_contains "$calls" "$tool " "$fn tries the operation with $tool"
  probe "$fn" 1
  t_assert_eq refused "$verdict" "$fn when the operation is refused"
  t_assert_contains "$calls" "$tool " "$fn tries the operation with $tool when refused"
  # no variable switches a probe, whichever way the operation goes
  probe "$fn" 0 T_CAN_PS=1 T_CAN_BIND=0 HARNESS_SANDBOX=1
  t_assert_eq usable "$verdict" "$fn ignores the environment when the operation works"
  t_assert_contains "$calls" "$tool " "$fn still tries the operation with variables set"
  probe "$fn" 1 T_CAN_PS=1 T_CAN_BIND=0 HARNESS_SANDBOX=1
  t_assert_eq refused "$verdict" "$fn ignores the environment when the operation is refused"
  t_assert_contains "$calls" "$tool " "$fn still tries the refused operation with variables set"
done

# ---- t_port prints a number in range and runs nothing
: >"$work/calls"
# shellcheck disable=SC2016 # the child shell expands these
port="$(env PATH="$stubs:$PATH" STUB_LOG="$work/calls" STUB_RC=1 "${BASH:-bash}" -c '. "$1"; t_port' _ "$here/lib.sh")"
case "$port" in
  '' | *[!0-9]*) t__fail "t_port: not a number: [$port]" ;;
  *)
    if [ "$port" -ge 20000 ] && [ "$port" -le 29999 ]; then
      t__pass
    else
      t__fail "t_port: out of range: $port"
    fi
    ;;
esac
t_assert_eq "" "$(cat "$work/calls")" "t_port calls neither ps nor python3"

# ---- the printed lines pass the DEFERRED line lint, a malformed one does not
if command -v python3 >/dev/null 2>&1; then
  child "$deferral; t_defer \"run the tool\" \"harness-fixture-only-tool --x\" harness-fixture-only-tool"
  grep '^DEFERRED (' "$work/child.out" >"$work/lines.md" || true
  t_assert_eq 2 "$(grep -c '' "$work/lines.md" || true)" "t_defer printed one line of each form"
  t_assert_exit 0 bash "$root/plugins/harness/bin/harness-verify" deferred-lint "$work/lines.md"
  printf 'DEFERRED: bash x.sh\n' >"$work/bad.md"
  t_assert_exit 1 bash "$root/plugins/harness/bin/harness-verify" deferred-lint "$work/bad.md"
else
  t_defer "run harness-verify" "HARNESS_TEST_ONLY=test-suite-runner bash tools/tests/run.sh" python3
fi

# ---- a full run lists quarantine-<name>.sh, checks its header and never runs it
# new_layout: prints a scratch directory that holds the runner, the library and portable.sh at their repository paths
new_layout() {
  local d
  d="$(t_tmpdir)"
  mkdir -p "$d/tools/tests" "$d/plugins/harness/lib"
  cp "$here/run.sh" "$here/lib.sh" "$d/tools/tests/"
  cp "$root/plugins/harness/lib/portable.sh" "$d/plugins/harness/lib/"
  printf '%s\n' "$d"
}

# plant_quarantine <dir> <question> <first day> <milestone> <last day>: writes quarantine-q.sh, which leaves a marker
# when it runs. An empty value omits its header line.
plant_quarantine() {
  {
    printf '#!/usr/bin/env bash\n'
    [ -z "$2" ] || printf '# quarantine-question: %s\n' "$2"
    [ -z "$3" ] || printf '# quarantine-first-day: %s\n' "$3"
    [ -z "$4" ] || printf '# quarantine-milestone: %s\n' "$4"
    [ -z "$5" ] || printf '# quarantine-last-day: %s\n' "$5"
    # shellcheck disable=SC2016 # the planted file expands BASH_SOURCE, not this shell
    printf 'touch "${BASH_SOURCE[0]}.ran"; echo ran\n'
  } >"$1/quarantine-q.sh"
}

listed='QUARANTINED quarantine-q.sh (question fixture-Q1, last day 2999-12-31)'
q="$(new_layout)/tools/tests"
plant "$q" a-clean "$clean"
plant_quarantine "$q" fixture-Q1 2000-01-01 E1 2999-12-31
run_suite "$q"
printf '%s\n' 'PASS test-a-clean.sh (PASS 1 / FAIL 0)' "$listed" 'ran 1 file(s), 0 failed' >"$q/want"
assert_same "$q/want" "$q/out" "output with a valid quarantined file"
t_assert_eq 0 "$rc" "a valid quarantined file does not fail the run"
t_assert_exit 1 test -e "$q/quarantine-q.sh.ran"
t_assert_exit 0 test -f "$q/quarantine-q.sh"

plant "$q" b-deferred "$clean; $deferral"
run_suite "$q"
cat >"$q/want" <<'EOF'
PASS test-a-clean.sh (PASS 1 / FAIL 0)
PASS-WITH-DEFERRED test-b-deferred.sh (PASS 1 / FAIL 0 / DEFERRED 1)
    DEFERRED (owner-consent): bash tools/tests/run.sh # sandbox: run ps
QUARANTINED quarantine-q.sh (question fixture-Q1, last day 2999-12-31)
1 file(s) with deferred assertions
ran 2 file(s), 0 failed
EOF
assert_same "$q/want" "$q/out" "line order with a deferred and a quarantined file"
t_assert_eq 0 "$rc" "exit status with a deferred and a quarantined file"

# ---- a bad or expired header fails the run and names the file
q="$(new_layout)/tools/tests"
plant "$q" a-clean "$clean"

# refused <reason> <question> <first day> <milestone> <last day>
refused() {
  local reason="$1"
  shift
  plant_quarantine "$q" "$@"
  run_suite "$q"
  t_assert_eq 1 "$rc" "exit status for: $reason"
  t_assert_eq "FAIL quarantine-q.sh ($reason)" "$(grep '^FAIL quarantine-' "$q/out" || true)" "refusal line"
}

refused 'missing quarantine-question' '' 2000-01-01 E1 2999-12-31
refused 'missing quarantine-first-day' fixture-Q1 '' E1 2999-12-31
refused 'missing quarantine-milestone' fixture-Q1 2000-01-01 '' 2999-12-31
refused 'missing quarantine-last-day' fixture-Q1 2000-01-01 E1 ''
refused 'quarantine-last-day is no date: soon' fixture-Q1 2000-01-01 E1 soon
refused 'quarantine-last-day is no date: 2999-02-30' fixture-Q1 2000-01-01 E1 2999-02-30
refused 'quarantine-first-day is no date: soon' fixture-Q1 soon E1 2999-12-31
refused 'last day 2999-01-01 is before first day 2999-01-02' fixture-Q1 2999-01-02 E1 2999-01-01
refused 'question fixture-Q1: last day 2000-01-02 has passed' fixture-Q1 2000-01-01 E1 2000-01-02
t_assert_exit 1 test -e "$q/quarantine-q.sh.ran"

plant_quarantine "$q" fixture-Q1 2999-01-01 E1 2999-01-01
run_suite "$q"
t_assert_eq 0 "$rc" "a first day equal to the last day is accepted"
t_assert_contains "$(cat "$q/out")" 'QUARANTINED quarantine-q.sh (question fixture-Q1, last day 2999-01-01)'

# ---- the last day itself is accepted, the day after it and an unreadable date are refused
dates="$(t_tmpdir)"
# run_on <date stub body>: a full run of $q with that body as `date`
run_on() {
  printf '#!/usr/bin/env bash\n%s\n' "$1" >"$dates/date"
  chmod +x "$dates/date"
  rc=0
  env PATH="$dates:$PATH" HARNESS_TEST_ONLY='' "${BASH:-bash}" "$q/run.sh" >"$q/out" 2>&1 || rc=$?
}

plant_quarantine "$q" fixture-Q1 2000-01-01 E1 2999-06-15
run_on 'echo 2999-06-15'
t_assert_eq 0 "$rc" "the last day itself is accepted"
t_assert_contains "$(cat "$q/out")" 'QUARANTINED quarantine-q.sh (question fixture-Q1, last day 2999-06-15)'
run_on 'echo 2999-06-16'
t_assert_eq 1 "$rc" "the day after the last day is refused"
t_assert_contains "$(cat "$q/out")" 'FAIL quarantine-q.sh (question fixture-Q1: last day 2999-06-15 has passed)'
run_on 'exit 1'
t_assert_eq 1 "$rc" "a failing date is refused"
t_assert_contains "$(cat "$q/out")" 'FAIL quarantine-q.sh (today is unreadable: )'

# ---- header lines after the set line are read
printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' '# quarantine-question: fixture-Q1' \
  '# quarantine-first-day: 2000-01-01' '# quarantine-milestone: E1' '# quarantine-last-day: 2999-12-31' 'echo ran' \
  >"$q/quarantine-q.sh"
run_suite "$q"
t_assert_eq 0 "$rc" "header lines after the set line are accepted"
t_assert_contains "$(cat "$q/out")" "$listed"

# ---- without portable.sh a quarantined file cannot be checked, so the run fails
rm "${q%/tools/tests}/plugins/harness/lib/portable.sh"
run_suite "$q"
t_assert_eq 1 "$rc" "a missing portable.sh fails the run"
t_assert_not_contains "$(cat "$q/out")" 'QUARANTINED '

# ---- HARNESS_TEST_ONLY=quarantine-<name> runs one file by hand
# run_prefix <dir> <prefix>: like run_suite, with a prefix
run_prefix() {
  rc=0
  HARNESS_TEST_ONLY="$2" "${BASH:-bash}" "$1/run.sh" >"$1/out" 2>&1 || rc=$?
}

q="$(new_layout)/tools/tests"
plant "$q" a-clean "$clean"
printf '%s\n' 'PASS quarantine-q.sh (ran)' 'ran 1 file(s), 0 failed' >"$q/want"
for last in 2999-12-31 2000-01-02; do
  rm -f "$q/quarantine-q.sh.ran"
  plant_quarantine "$q" fixture-Q1 2000-01-01 E1 "$last"
  run_prefix "$q" quarantine-q
  assert_same "$q/want" "$q/out" "hand run with last day $last"
  t_assert_eq 0 "$rc" "hand run exit status with last day $last"
  t_assert_exit 0 test -e "$q/quarantine-q.sh.ran"
done

# ---- a run with a test prefix neither lists nor checks
run_prefix "$q" test-
printf '%s\n' 'PASS test-a-clean.sh (PASS 1 / FAIL 0)' 'ran 1 file(s), 0 failed' >"$q/want"
assert_same "$q/want" "$q/out" "a test prefix with an expired quarantined file"
t_assert_eq 0 "$rc" "a test prefix does not check quarantined files"

t_summary
