#!/usr/bin/env bash
# Tests for plugins/harness/hooks/hooks.json and plugins/harness/bin/harness-resume: structure of the hook
# file (events, matchers, fail-closed flag, plugin-root paths), a simulation that runs the registered commands
# with CLAUDE_PLUGIN_ROOT set, and the resume script. Every run uses a fake HOME and HARNESS_HOME.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

PR="$repo_root/plugins/harness"
HOOKS="$PR/hooks/hooks.json"
RESUME="$PR/bin/harness-resume"
FX="$here/fixtures"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"
fakehome="$work/home"
mkdir -p "$fakehome" "$work/proj"

# ---- structure
t_assert_exit 0 jq -e '.hooks | has("SessionStart") and has("PreToolUse") and has("UserPromptExpansion") and has("PreCompact")' "$HOOKS"
t_assert_eq "startup|resume|clear" "$(jq -r '.hooks.SessionStart[0].matcher' "$HOOKS")" "SessionStart first matcher"
t_assert_eq "compact" "$(jq -r '.hooks.SessionStart[1].matcher' "$HOOKS")" "SessionStart compact matcher"
t_assert_eq "^harness:" "$(jq -r '.hooks.UserPromptExpansion[0].matcher' "$HOOKS")" "UserPromptExpansion matcher is anchored"
t_assert_eq "Bash|Read" "$(jq -r '.hooks.PreToolUse[0].matcher' "$HOOKS")" "PreToolUse matcher"
t_assert_exit 0 jq -e '[.hooks.PreToolUse[].hooks[], .hooks.UserPromptExpansion[].hooks[]] | (length > 0) and all(.onFailure == "block")' "$HOOKS"
t_assert_exit 0 jq -e '[.hooks[][].hooks[]] | all(.type == "command")' "$HOOKS"
if grep -q 'CLAUDE_PROJECT_DIR' "$HOOKS"; then t_assert_eq clean dirty "hooks.json must not use the project dir variable"; else t_assert_eq clean clean "no project dir variable"; fi

# ---- every plugin-root path exists
for rel in $(grep -o 'CLAUDE_PLUGIN_ROOT}/[A-Za-z0-9_./-]*' "$HOOKS" | sed 's/CLAUDE_PLUGIN_ROOT}\///' | sort -u); do
  if [ -e "$PR/$rel" ]; then t_assert_eq yes yes "target $rel"; else t_assert_eq yes no "missing hook target $rel"; fi
done

# hook_cmd <jq path to the hook object>: prints the command text
hook_cmd() { jq -r "$1.command" "$HOOKS"; }

# run_hook <command text> <stdin file> [env assignments]: prints the exit code; CLAUDE_PLUGIN_ROOT is set
# the way Claude Code substitutes it.
run_hook() {
  local cmd="$1" in="$2" rc=0
  shift 2
  (cd "$work/proj" && env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_GUARD -u HARNESS_PREFLIGHT -u FLOW_TASK_DIR \
    HOME="$fakehome" HARNESS_HOME="$work/h" HARNESS_PROFILE=host CLAUDE_PLUGIN_ROOT="$PR" "$@" \
    "$BASH_BIN" -c "$cmd" <"$in" >"$work/out" 2>"$work/err") || rc=$?
  echo "$rc"
}

# ---- SessionStart prints the hard rules
sess="$(hook_cmd '.hooks.SessionStart[0].hooks[0]')"
t_assert_eq 0 "$(run_hook "$sess" /dev/null)" "SessionStart (startup) exits 0"
first_rule="$(grep -m1 '^1\. ' "$PR/docs/hard-rules.md" | cut -c1-40)"
t_assert_contains "$(cat "$work/out")" "$first_rule" "SessionStart prints the first hard rule"
# a missing file must not break the session
t_assert_eq 0 "$(run_hook "${sess//hard-rules.md/no-such-file.md}" /dev/null)" "SessionStart with a missing rules file exits 0"

# ---- PreToolUse guard command
guard="$(hook_cmd '.hooks.PreToolUse[0].hooks[0]')"
t_assert_eq 2 "$(run_hook "$guard" "$FX/guard/bash-push-force-late.json")" "guard command: blocked payload exits 2"
t_assert_eq 0 "$(run_hook "$guard" "$FX/guard/read-src.json")" "guard command: allowed payload exits 0"
t_assert_eq 2 "$(run_hook "$guard" "$FX/guard/malformed.txt")" "guard command: malformed payload exits 2"
t_assert_eq 2 "$(run_hook "$guard" /dev/null)" "guard command: empty stdin exits 2"

# ---- UserPromptExpansion preflight command: setup and doctor never deadlock on an absent capability file
pre="$(hook_cmd '.hooks.UserPromptExpansion[0].hooks[0]')"
t_assert_eq 0 "$(run_hook "$pre" "$FX/preflight/hook-payload-setup.json")" "preflight hook: /harness:setup without a capability file exits 0"
jq '.command_name = "harness:doctor" | .prompt = "/harness:doctor"' "$FX/preflight/hook-payload-setup.json" >"$work/doctor.json"
t_assert_eq 0 "$(run_hook "$pre" "$work/doctor.json")" "preflight hook: /harness:doctor without a capability file exits 0"
t_assert_eq 2 "$(run_hook "$pre" "$FX/preflight/hook-payload-malformed.txt")" "preflight hook: malformed payload exits 2"
t_assert_eq 2 "$(run_hook "$pre" /dev/null)" "preflight hook: empty stdin exits 2"

# ---- PreCompact and SessionStart (compact): no task in scope creates nothing
comp="$(hook_cmd '.hooks.SessionStart[1].hooks[0]')"
pc="$(hook_cmd '.hooks.PreCompact[0].hooks[0]')"
t_assert_eq 0 "$(run_hook "$pc" /dev/null)" "PreCompact without a task exits 0"
t_assert_eq 0 "$(run_hook "$comp" /dev/null)" "compact print without a task exits 0"
t_assert_eq "" "$(cat "$work/out")" "compact print without a task prints nothing"
t_assert_eq "" "$(find "$work/proj" -mindepth 1 | head -n 1)" "no files created without a task"

# ---- harness-resume with a task
task="$work/ABC-001-fixture-task"
mkdir -p "$task"
cp "$FX/preflight/tasks/ABC-001-fixture-task/state.json" "$task/state.json"
rc=0
"$BASH_BIN" "$RESUME" write "$task" >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "resume write exits 0"
t_assert_eq yes "$([ -f "$task/execution/unattended/RESUME.md" ] && echo yes || echo no)" "resume write creates RESUME.md"
t_assert_contains "$(cat "$task/execution/unattended/RESUME.md")" "stage: " "RESUME.md has a stage line"
t_assert_contains "$(cat "$task/execution/unattended/RESUME.md")" "step: " "RESUME.md has a step line"
before="$(cat "$task/execution/unattended/RESUME.md")"
"$BASH_BIN" "$RESUME" write "$task" >/dev/null 2>&1
t_assert_eq "$before" "$(cat "$task/execution/unattended/RESUME.md")" "resume write is idempotent"
printf 'custom resume text\n' >"$task/execution/unattended/RESUME.md"
"$BASH_BIN" "$RESUME" write "$task" >/dev/null 2>&1
t_assert_eq "custom resume text" "$(cat "$task/execution/unattended/RESUME.md")" "resume write keeps a richer existing file"
t_assert_eq "custom resume text" "$(run_hook "$comp" /dev/null FLOW_TASK_DIR="$task" >/dev/null; cat "$work/out")" "compact hook prints RESUME.md for FLOW_TASK_DIR"
t_assert_eq 3 "$(rc=0; "$BASH_BIN" "$RESUME" print "$work/missing" >/dev/null 2>&1 || rc=$?; echo "$rc")" "explicit missing task dir exits 3"
t_assert_eq 2 "$(rc=0; "$BASH_BIN" "$RESUME" bogus >/dev/null 2>&1 || rc=$?; echo "$rc")" "bad mode exits 2"
# a task directory without state.json gets no file
mkdir -p "$work/bare"
"$BASH_BIN" "$RESUME" write "$work/bare" >/dev/null 2>&1
t_assert_eq "" "$(find "$work/bare" -mindepth 1 | head -n 1)" "write without state.json creates nothing"

# ---- documented owner bypasses (K9)
t_assert_exit 0 grep -q 'HARNESS_GUARD' "$PR/docs/hard-rules.md"
t_assert_exit 0 grep -q 'HARNESS_PREFLIGHT' "$PR/docs/hard-rules.md"

t_summary
