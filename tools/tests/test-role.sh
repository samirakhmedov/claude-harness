#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-role. A fake claude first on PATH records its arguments and prints one
# stream-json line; HOME and the project root are scratch directories, so no test touches a real config and no
# test makes a model call. Covers the --list rows, the routing table of docs/conventions.md section 13, the
# ladder tiers, --dry-run creating nothing, the log name <ts>-<role>-<pid>.log, two same-second runs that do not
# collide, and the exit status of claude.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

R="$root/plugins/harness/bin/harness-role"
L="$root/plugins/harness/bin/harness-ladder"
CONV="$root/plugins/harness/docs/conventions.md"
T=$'\t'
work="$(t_tmpdir)"
PROJ="$work/proj"
mkdir -p "$work/bin" "$work/home" "$PROJ"

# the fake claude: records its arguments, prints one stream-json line, exits with STUB_RC (default 0)
cat >"$work/bin/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_ARGV"
printf '{"type":"result","subtype":"success"}\n'
exit "${STUB_RC:-0}"
EOF
chmod +x "$work/bin/claude"

RC=0
OUT=""
STUB_RC_VALUE=0

# run_role <args...>: harness-role in the scratch project with the fake claude first on PATH;
# sets RC and OUT (stdout and stderr merged)
run_role() {
  RC=0
  OUT="$(cd "$PROJ" && env PATH="$work/bin:$PATH" HOME="$work/home" HARNESS_PROJECT_ROOT="$PROJ" \
    STUB_ARGV="$work/argv.txt" STUB_RC="$STUB_RC_VALUE" bash "$R" "$@" 2>&1)" || RC=$?
}

# row <role>: prints "tier<TAB>agent" of the role from the last --list output
row() { printf '%s\n' "$LIST" | awk -F '\t' -v r="$1" '$1 == r { print $2 "\t" $3 }'; }

# name_ok <log path> <role>: the basename is <YYYYMMDD-HHMMSS>-<role>-<pid>.log
name_ok() {
  printf '%s\n' "${1##*/}" | grep -Eq "^[0-9]{8}-[0-9]{6}-$2-[0-9]+[.]log\$"
}

# ---- --list: one row per role, with the tier the ladder gives and the agent of the role
run_role --list
LIST="$OUT"
t_assert_eq 0 "$RC" "--list exit"
t_assert_eq 8 "$(printf '%s\n' "$LIST" | wc -l | tr -d ' ')" "--list prints eight rows"
t_assert_exit 1 test -e "$PROJ/.harness" # --list creates nothing
t_assert_eq "sonnet${T}wf-researcher" "$(row researcher)" "researcher row"
t_assert_eq "sonnet${T}wf-planner" "$(row planner)" "planner row"
t_assert_eq "opus${T}wf-critique" "$(row critique)" "critique row"
t_assert_eq "haiku${T}wf-executor" "$(row executor)" "executor row"
t_assert_eq "sonnet${T}wf-verifier" "$(row verifier)" "verifier row"
t_assert_eq "opus${T}fl-critic" "$(row critic)" "critic row"
t_assert_eq "haiku${T}harness-testing:device-tester" "$(row device-tester)" "device-tester row is always printed"
t_assert_eq "haiku${T}fl-linter" "$(row linter)" "linter row from the agent frontmatter"

# ---- the tiers are the ladder steps (device-tester and linter have their own sources, see the header)
ladder_check() { # ladder_check <role> <step>
  t_assert_eq "$(bash "$L" model "$2" --plugin-root "$root/plugins/harness")" "$(row "$1" | cut -f1)" "ladder tier of $1"
}
ladder_check researcher research.researcher
ladder_check planner plan.planner
ladder_check critique plan.critique
ladder_check executor build.executors
ladder_check verifier build.final-verifier
ladder_check critic research.critic
ladder_check device-tester build.device-test

# ---- routing table: the Model | Roles table of conventions section 13 names the agents, not the roles
table="$(awk '/^## 13\./ { s = 1; next } /^## 14\./ { s = 0 } s && /^\| (haiku|sonnet|opus) \|/ { print }' "$CONV")"
t_assert_eq 3 "$(printf '%s\n' "$table" | wc -l | tr -d ' ')" "section 13 has three tier rows"
pairs="$(printf '%s\n' "$table" | awk -F '|' '{
  t = $2; gsub(/[ \t]/, "", t)
  n = split($3, items, ",")
  for (i = 1; i <= n; i++) {
    s = items[i]; sub(/^[ \t]+/, "", s); split(s, w, /[ \t]+/)
    print w[1] " " t
  }
}')"
table_tier() { printf '%s\n' "$pairs" | awk -v a="$1" '$1 == a { print $2; exit }'; }

# check_route <role> <agent>: the printed tier equals the section 13 tier of the agent
check_route() {
  t_assert_eq "$(table_tier "$2")" "$(row "$1" | cut -f1)" "routing table: $2"
}
check_route researcher wf-researcher
check_route planner wf-planner
check_route critique wf-critique
check_route executor wf-executor
check_route verifier wf-verifier
check_route critic fl-critic
check_route linter fl-linter

# ---- an unknown role and a missing task are usage errors
run_role bogus "hi"
t_assert_eq 2 "$RC" "unknown role exit"
run_role planner
t_assert_eq 2 "$RC" "missing task exit"

# ---- --dry-run: prints the command and the log path, creates nothing and never runs claude
: >"$PROJ/keep.txt"
before="$(find "$PROJ" -mindepth 1 | sort)"
run_role planner "hello" --dry-run
t_assert_eq 0 "$RC" "dry-run exit"
t_assert_contains "$OUT" "CMD claude -p hello --model sonnet --output-format stream-json --verbose" "dry-run command line"
t_assert_contains "$OUT" "/.harness/logs/" "dry-run log path"
t_assert_eq "$before" "$(find "$PROJ" -mindepth 1 | sort)" "dry run leaves the scratch tree unchanged"
t_assert_exit 1 test -e "$work/argv.txt" # claude never ran

# ---- a real run: claude runs once with the ladder tier and the flags; output is shown and tees to the log
run_role researcher "first run"
t_assert_eq 0 "$RC" "real run exit"
log1="$(printf '%s\n' "$OUT" | awk '/^LOG / { sub(/^LOG /, ""); print; exit }')"
t_assert_exit 0 name_ok "$log1" researcher
t_assert_contains "$log1" "/.harness/logs/" "log lives under the project logs directory"
t_assert_contains "$(cat "$work/argv.txt")" "-p first run --model sonnet --output-format stream-json --verbose" "claude argv"
t_assert_contains "$(cat "$log1")" '"subtype":"success"' "claude output tees to the log"
t_assert_eq 1 "$(ls -1 "$PROJ/.harness/logs" | wc -l | tr -d ' ')" "one log after one run"

# ---- two runs of the same role in the same second: distinct logs, both kept
go() { # go <out-file> <args...>: a real run in the background, output to the file
  local o="$1"
  shift
  (cd "$PROJ" && env PATH="$work/bin:$PATH" HOME="$work/home" HARNESS_PROJECT_ROOT="$PROJ" \
    STUB_ARGV="$work/argv.txt" STUB_RC=0 bash "$R" "$@" >"$o" 2>&1)
}
go "$work/o1.txt" planner "one" &
go "$work/o2.txt" planner "two" &
wait
l2="$(awk '/^LOG / { sub(/^LOG /, ""); print; exit }' "$work/o1.txt")"
l3="$(awk '/^LOG / { sub(/^LOG /, ""); print; exit }' "$work/o2.txt")"
t_assert_exit 0 name_ok "$l2" planner
t_assert_exit 0 name_ok "$l3" planner
t_assert_eq "" "$(printf '%s\n' "$l2" "$l3" | sort | uniq -d)" "same-second runs get distinct log names"
t_assert_eq 3 "$(ls -1 "$PROJ/.harness/logs" | wc -l | tr -d ' ')" "three logs after three runs"

# ---- the exit status of claude is the exit status of the run
STUB_RC_VALUE=5
run_role critic "fail"
STUB_RC_VALUE=0
t_assert_eq 5 "$RC" "claude exit status propagates"

t_summary
