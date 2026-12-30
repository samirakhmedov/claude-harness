#!/usr/bin/env bash
# Tests for plugins/harness/commands/build.md. Reads only the plugin tree and fixtures; never a task directory
# of the real workspace and never the real home directory. Banned words are not named here.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

P="$root/plugins/harness"
F="$P/commands/build.md"
LADDER="$P/ladder/ladder.json"
BASH_BIN="${BASH:-bash}"

# ---- file exists and is non-empty
if [ -s "$F" ]; then t_assert_eq 0 0 "build.md non-empty"; else t_assert_eq 0 1 "build.md missing or empty"; fi
body="$(cat "$F")"

# ---- command lint and ladder drift check scoped to this file
t_assert_exit 0 "$BASH_BIN" "$root/tools/check-commands.sh" "$F"
t_assert_exit 0 "$BASH_BIN" "$P/bin/harness-ladder" check --files "$F" --plugin-root "$P"

# ---- frontmatter
t_assert_contains "$body" "model: sonnet" "frontmatter model"
t_assert_contains "$body" "argument-hint: <TASK_ID> [--from-wave N] [--verify-each-wave] [--max-parallel N] [--allow-high-risk] [--unattended] [--in-place]" "frontmatter argument-hint"

# ---- preflight variant follows ladder.json preflight_mode
mode="$(jq -r '.preflight_mode' "$LADDER")"
case "$mode" in
  inject+hook)
    t_assert_contains "$body" "bin/harness-preflight" "injection names the preflight script"
    if grep -qE '^!`.*--stage build --plugin-root' "$F"; then t_assert_eq 0 0 "injection form"; else t_assert_eq 0 1 "injection form missing"; fi
    t_assert_contains "$body" "Step 0b" "Step 0b present"
    ;;
  hook+driver | driver-only)
    t_assert_contains "$body" "Step 0" "Step 0 present"
    if grep -qE '^!`.*harness-preflight' "$F"; then t_assert_eq 0 1 "injection present in a Step 0 mode"; else t_assert_eq 0 0 "no injection in a Step 0 mode"; fi
    ;;
  *) t_assert_eq 0 1 "unknown preflight_mode $mode" ;;
esac

# ---- no injection line carries user text, a positional placeholder or the task option
if grep -qE '^!`.*([$]ARGUMENTS|[$][0-9]|--task)' "$F"; then
  t_assert_eq 0 1 "user text in an injection line"
else
  t_assert_eq 0 0 "no user text in an injection line"
fi
# the task-specific preflight is a Bash step with the id read from the arguments
t_assert_contains "$body" 'harness-preflight" --stage build --task <TASK_ID>' "Step 0b command"

# ---- required vocabulary
for k in 'harness-lock' 'harness-verify' 'gate-lint' 'harness-state step' 'harness-ladder audit' 'from-wave' 'waves.json' \
  'device-tester' 'DEFERRED' 'plan-defect' 'pre-verify' 'Next: /harness:release' 'not applicable' 'applies_when' \
  'build.snapshots' 'build.device-test' 'no usable driver at build time' 'harness:wf-executor' 'harness:wf-verifier' \
  'harness:fl-linter' 'RESUME.md' 'allow_high_risk' 'harness-doctor --snapshot' 'owner-checks' 'deferred-lint' 'vocab' \
  'D-<n>' 'amended D-<n>'; do
  t_assert_contains "$body" "$k" "names $k"
done

# ---- every build step id the file names exists in the ladder
ids="$(grep -oE 'build\.[a-z-]+' "$F" | grep -v '^build[.]md$' | sort -u || true)"
for id in $ids; do
  if jq -e --arg id "$id" '.steps[] | select(.id == $id)' "$LADDER" >/dev/null; then
    t_assert_eq 0 0 "ladder step $id"
  else
    t_assert_eq 0 1 "unknown ladder step $id"
  fi
done

# ---- absences: legacy serial runner, inline writers, numeric parallelism default, top-level done write
if grep -qE 'serial-run|python3' "$F"; then t_assert_eq 0 1 "legacy runner or inline writer"; else t_assert_eq 0 0 "no legacy runner or inline writer"; fi
if grep -qE 'max.parallel[^.]*[0-9]' "$F"; then t_assert_eq 0 1 "numeric max_parallel default"; else t_assert_eq 0 0 "no numeric max_parallel default"; fi
if grep -qE '(^|[^._a-z])status=done' "$F"; then t_assert_eq 0 1 "top-level done written outside release"; else t_assert_eq 0 0 "no top-level done write"; fi
if grep -qE 'general-purpose' "$F"; then t_assert_eq 0 1 "inline generic-agent fallback"; else t_assert_eq 0 0 "no inline generic-agent fallback"; fi

# ---- the stage never writes the final state: it names phases.execution.status done and the release hand-off
t_assert_contains "$body" 'phases.execution.status=done' "execution phase done record"

# ---- the direction check: the exact call, the record on exit 0 and the place in the ladder
# The single-quoted text is literal text of the command file.
# shellcheck disable=SC2016
for k in '## Direction check' 'B/harness-direction check --tree "<tree>" --task-dir "$TASK_DIR" --pending' \
  'B/harness-state step "$TASK_DIR" build.direction-check done' 'Exit 0 at the close' \
  'it is recorded only from a check that exited 0' 'Never treat it as clean' \
  'first follow "Direction check" below' 'Follow "Direction check" once more for the final tree'; do # amended D-2
  t_assert_contains "$body" "$k" "direction check: $k"
done
for prof in light full; do
  list="$("$BASH_BIN" "$P/bin/harness-ladder" steps --stage build --profile "$prof" --plugin-root "$P")"
  t_assert_contains "$list" $'build.direction-check\nbuild.final-verifier' "$prof: direction check directly before the final verifier"
done

# ---- Step 5 starts again after a fix pass at the close: its state writes, replayed on a scratch task
sec="$(awk '/^## /{on = ($0 == "## Direction check")} on' "$F")"
t_assert_contains "$sec" 'execution/unattended/PARKED.md' "direction check: the unattended cap is parked"
d="$(t_tmpdir)"
export HOME="$d" HARNESS_HOME="$d/state"
S="$P/bin/harness-state"
n=0
# Each row is the verdict of the first verifier run, then the verdict of the run after the restart.
for row in 'pass fail' 'pass_with_deferred pass'; do
  n=$((n + 1))
  t="$d/.tasks/ABC-00$n-restart"
  mkdir -p "$t"
  t_assert_exit 0 "$BASH_BIN" "$S" init "$t" --task-id "ABC-00$n-restart" --isolation in-place
  t_assert_exit 0 "$BASH_BIN" "$S" set "$t" phases.execution.status=in_progress --stage build
  for v in in_progress "${row% *}" in_progress "${row#* }"; do
    t_assert_exit 0 "$BASH_BIN" "$S" set "$t" "phases.verification.status=$v" --stage build
  done
done
# The second task ends at pass, and the table still refuses a move from pass straight to fail.
t_assert_exit 4 "$BASH_BIN" "$S" set "$t" phases.verification.status=fail --stage build
t_assert_eq pass "$("$BASH_BIN" "$S" get "$t" phases.verification.status)" "a refused write changes nothing"

# ---- no absolute home path and no task-id marker in the command or this test
if grep -nE '/U[s]ers/|/h[o]me/[a-z]|PE[R]S-[0-9]{3}' "$F" "$here/test-cmd-build.sh" >/dev/null; then
  t_assert_eq 0 1 "absolute path or task-id marker"
else
  t_assert_eq 0 0 "no absolute path or task-id marker"
fi

t_summary
