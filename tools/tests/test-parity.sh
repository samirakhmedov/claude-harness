#!/usr/bin/env bash
# Tests for tools/check-parity.sh: passes on the real tree, fails on scratch copies of migration.md with a
# missing row, a duplicate row, a failing check command and an unmapped legacy command, and passes on a
# scratch copy whose check cell holds an escaped pipe and a jq expression. Uses only scratch copies; never
# reads a task directory. The checker runs with --no-legacy whenever the legacy tree is absent.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

CHK="$root/tools/check-parity.sh"
MIG="$root/plugins/harness/docs/migration.md"
work="$(t_tmpdir)"

# The legacy tree is deleted at the cutover; afterwards the checker needs --no-legacy.
LEGACY=()
if [ ! -d "$root/.agents/commands" ]; then
  LEGACY=(--no-legacy)
fi

run() { # run <args...>: sets RC and OUT (stdout and stderr merged)
  RC=0
  OUT="$("${BASH:-bash}" "$CHK" ${LEGACY[@]+"${LEGACY[@]}"} "$@" 2>&1)" || RC=$?
}

run_nolegacy() { # same but always with --no-legacy
  RC=0
  OUT="$("${BASH:-bash}" "$CHK" --no-legacy "$@" 2>&1)" || RC=$?
}

# ---- real tree
run
t_assert_eq 0 "$RC" "real tree passes"
t_assert_contains "$OUT" "init.scope -> init.scope -> " "parity table lists a legacy id"
t_assert_contains "$OUT" "check C4: ok" "C4 check ran"
t_assert_contains "$OUT" "check S1: ok" "scratch policy row ran"
t_assert_eq 32 "$(printf '%s\n' "$OUT" | grep -c -e '^[a-z][a-z0-9.-]* -> [a-z][a-z0-9.-]* -> ')" "parity table has 32 rows"
run_nolegacy
t_assert_eq 0 "$RC" "real tree passes with --no-legacy"

# ---- usage errors
run --bogus
t_assert_eq 2 "$RC" "unknown option is a usage error"
RC=0
"${BASH:-bash}" "$CHK" --migration "$work/absent.md" >/dev/null 2>&1 || RC=$?
t_assert_eq 2 "$RC" "missing migration file exits 2"

# ---- missing C-row
grep -v -e '^| C7 |' "$MIG" >"$work/missing.md"
run_nolegacy --migration "$work/missing.md"
t_assert_eq 1 "$RC" "missing C7 row fails"
t_assert_contains "$OUT" "row C7 appears 0 times" "missing row is named"

# ---- duplicate C-row
{
  cat "$MIG"
  grep -e '^| C8 |' "$MIG"
} >"$work/dup.md"
run_nolegacy --migration "$work/dup.md"
t_assert_eq 1 "$RC" "duplicate C8 row fails"
t_assert_contains "$OUT" "row C8 appears 2 times" "duplicate row is named"

# ---- failing check command
awk '/^\| C3 \|/ { print "| C3 | scratch conflict | scratch disposition | `false` |"; next } { print }' "$MIG" >"$work/failing.md"
run_nolegacy --migration "$work/failing.md"
t_assert_eq 1 "$RC" "failing check command fails"
t_assert_contains "$OUT" "check of C3 exited 1" "failing row is named"

# ---- escaped pipe and a jq expression
awk '/^\| C3 \|/ {
  print "| C3 | scratch conflict | scratch disposition | `printf '"'"'{\"a\":1}'"'"' \\| jq -e '"'"'.a == 1 and ([.a] \\| length == 1)'"'"'` |"
  next
}
{ print }' "$MIG" >"$work/pipe.md"
t_assert_contains "$(grep -e '^| C3 |' "$work/pipe.md")" '\|' "scratch row holds an escaped pipe"
run_nolegacy --migration "$work/pipe.md"
t_assert_eq 0 "$RC" "escaped pipe and jq expression pass"

# the same row with a failing jq expression must fail (the pipe is not swallowed)
awk '/^\| C3 \|/ {
  print "| C3 | scratch conflict | scratch disposition | `printf '"'"'{\"a\":1}'"'"' \\| jq -e '"'"'.a == 2'"'"'` |"
  next
}
{ print }' "$MIG" >"$work/pipe-fail.md"
run_nolegacy --migration "$work/pipe-fail.md"
t_assert_eq 1 "$RC" "failing jq expression behind an escaped pipe fails"

# ---- a row id outside the catalogue
{
  cat "$MIG"
  echo '| C19 | extra | extra | `true` |'
} >"$work/extra.md"
run_nolegacy --migration "$work/extra.md"
t_assert_eq 1 "$RC" "a row outside C1-C18 fails"
t_assert_contains "$OUT" "unexpected disposition rows" "extra row is named"

# ---- C3 and C10 also cover the docs: scratch copies of the table point the docs paths at scratch files
CONV="$root/plugins/harness/docs/conventions.md"
CLAUDE_MD="$root/CLAUDE.md"
scratch_table() { # scratch_table <out> <conventions> <claude>: copy of the table reading scratch docs
  sed -e "/^| C3 |/s#plugins/harness/docs/conventions\.md#$2#g" \
    -e "/^| C10 |/s#plugins/harness/docs/conventions\.md#$2#g" \
    -e "/^| C10 |/s# CLAUDE\.md\`# $3\`#" "$MIG" >"$1"
}
cp "$CONV" "$work/conv-good.md"
cp "$CLAUDE_MD" "$work/claude-good.md"
scratch_table "$work/docs-good.md" "$work/conv-good.md" "$work/claude-good.md"
t_assert_contains "$(grep -e '^| C10 |' "$work/docs-good.md")" "$work/claude-good.md" "scratch C10 row reads the scratch memory file"
run_nolegacy --migration "$work/docs-good.md"
t_assert_eq 0 "$RC" "unchanged scratch docs pass C3 and C10"

{ cat "$CONV"; printf '\nThe cap is 5 iterations.\n'; } >"$work/conv-cap.md"
scratch_table "$work/docs-cap.md" "$work/conv-cap.md" "$work/claude-good.md"
run_nolegacy --migration "$work/docs-cap.md"
t_assert_eq 1 "$RC" "a hard-coded cap number in conventions fails C3"
t_assert_contains "$OUT" "check of C3 exited" "the hard-coded cap row is C3"

grep -v -e 'critic_cap' "$CONV" >"$work/conv-nokey.md"
scratch_table "$work/docs-nokey.md" "$work/conv-nokey.md" "$work/claude-good.md"
run_nolegacy --migration "$work/docs-nokey.md"
t_assert_eq 1 "$RC" "conventions without the critic_cap key fails C3"

{ cat "$CONV"; printf '\nIf the agent is missing, spawn a general-%surpose agent with the inlined body.\n' p; } >"$work/conv-inline.md"
scratch_table "$work/docs-inline.md" "$work/conv-inline.md" "$work/claude-good.md"
run_nolegacy --migration "$work/docs-inline.md"
t_assert_eq 1 "$RC" "an inline generic-agent fallback in conventions fails C10"
t_assert_contains "$OUT" "check of C10 exited" "the inline fallback row is C10"

{ cat "$CLAUDE_MD"; printf '\nFallback: a general-%surpose agent with the inlined agent body.\n' p; } >"$work/claude-inline.md"
scratch_table "$work/docs-claude.md" "$work/conv-good.md" "$work/claude-inline.md"
run_nolegacy --migration "$work/docs-claude.md"
t_assert_eq 1 "$RC" "an inline generic-agent fallback in the memory file fails C10"
t_assert_contains "$OUT" "check of C10 exited" "the memory file fallback row is C10"

grep -v -e 'blocked-agent-not-registered' "$CONV" >"$work/conv-nostop.md"
scratch_table "$work/docs-nostop.md" "$work/conv-nostop.md" "$work/claude-good.md"
run_nolegacy --migration "$work/docs-nostop.md"
t_assert_eq 1 "$RC" "conventions without the stop phrase fails C10"

# ---- legacy step id missing from the ladder
cp "$root/plugins/harness/ladder/legacy-step-table.tsv" "$work/steps.tsv"
printf 'ghost.step\tghost\tyes\tkeep\t\n' >>"$work/steps.tsv"
run_nolegacy --tsv "$work/steps.tsv"
t_assert_eq 1 "$RC" "a legacy step id without a ladder step fails"
t_assert_contains "$OUT" "legacy step id ghost.step has no step" "missing step id is named"

# ---- legacy command and script mapping (scratch legacy root)
mkdir -p "$work/legacy/commands" "$work/legacy/bin"
: >"$work/legacy/commands/plan-task.md"
: >"$work/legacy/bin/serial-run.sh"
RC=0
OUT="$("${BASH:-bash}" "$CHK" --legacy-root "$work/legacy" 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "mapped legacy command and script pass"
: >"$work/legacy/commands/ghost-command.md"
RC=0
OUT="$("${BASH:-bash}" "$CHK" --legacy-root "$work/legacy" 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "an unmapped legacy command fails"
t_assert_contains "$OUT" "legacy command ghost-command is not in the Command mapping table" "unmapped command is named"
rm -f "$work/legacy/commands/ghost-command.md"
: >"$work/legacy/bin/ghost-script.sh"
RC=0
OUT="$("${BASH:-bash}" "$CHK" --legacy-root "$work/legacy" 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "an unmapped legacy script fails"
t_assert_contains "$OUT" "legacy script ghost-script.sh is not in the Script mapping table" "unmapped script is named"

# ---- a name on the first line of a list that is longer than a pipe buffer is found
sed -n '/^has_name() {/,/^}/p' "$CHK" >"$work/has-name.sh"
RC=0
# shellcheck disable=SC2016 # expanded by the inner shell
OUT="$("${BASH:-bash}" -c 'set -euo pipefail; . "$1"; list="first-name$(printf "\nname-%s" {1..40000})"; has_name "$list" first-name' _ "$work/has-name.sh" 2>&1)" || RC=$?
t_assert_eq 0 "$RC" "the first name of a long list is found"
RC=0
# shellcheck disable=SC2016 # expanded by the inner shell
OUT="$("${BASH:-bash}" -c 'set -euo pipefail; . "$1"; list="first-name$(printf "\nname-%s" {1..40000})"; has_name "$list" absent-name' _ "$work/has-name.sh" 2>&1)" || RC=$?
t_assert_eq 1 "$RC" "an absent name of a long list is not found"

# ---- the legacy tree is required unless --no-legacy is given
RC=0
OUT="$("${BASH:-bash}" "$CHK" --legacy-root "$work/absent-legacy" 2>&1)" || RC=$?
t_assert_eq 2 "$RC" "an absent legacy tree without --no-legacy exits 2"
t_assert_contains "$OUT" "--no-legacy" "the message names the flag"

t_summary
