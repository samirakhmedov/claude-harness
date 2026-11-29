#!/usr/bin/env bash
# Tests for tools/check-agents.sh and tools/check-commands.sh. Seeded violations live in
# tools/tests/fixtures/{agents,commands}; mutants are written to a scratch directory at run time and
# this file checks the lint output by label, so it never spells a banned literal.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

agents_lint="$root/tools/check-agents.sh"
cmds_lint="$root/tools/check-commands.sh"
fx="$root/tools/tests/fixtures"
cd "$root"

# ---- agent lint on seeded fixtures
rc=0
res="$(bash "$agents_lint" "$fx/agents/bad-field.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "bad-field exit code"
t_assert_contains "$res" "[ignored-field]"
t_assert_contains "$res" "[bad-field]"

rc=0
res="$(bash "$agents_lint" "$fx/agents/bad-ask.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "bad-ask exit code"
t_assert_contains "$res" "[ask-user]"
t_assert_contains "$res" "[canon-dir]"

# ---- agent lint on the seven workflow agents
agents="wf-researcher wf-planner wf-critique wf-executor wf-verifier review-lens review-synth"
list=""
for a in $agents; do
  t_assert_eq yes "$([ -s "plugins/harness/agents/$a.md" ] && echo yes || echo no)" "agent file $a exists"
  list="$list plugins/harness/agents/$a.md"
done
rc=0
bash "$agents_lint" $list >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "seven agents are lint-clean"

# ---- agent lint mutants: name mismatch, missing name, unclosed frontmatter, general-purpose literal
d="$(t_tmpdir)"
printf -- '---\nname: other\ndescription: x\n---\nbody\n' >"$d/m1.md"
rc=0
res="$(bash "$agents_lint" "$d/m1.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "name mismatch exit code"
t_assert_contains "$res" "[name-mismatch]"

printf -- '---\ndescription: x\n---\nbody\n' >"$d/m2.md"
rc=0
res="$(bash "$agents_lint" "$d/m2.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "missing name exit code"
t_assert_contains "$res" "[name-missing]"

printf -- '---\nname: m3\ndescription: x\nbody\n' >"$d/m3.md"
rc=0
res="$(bash "$agents_lint" "$d/m3.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "unclosed frontmatter exit code"
t_assert_contains "$res" "[frontmatter]"

printf -- '---\nname: m4\ndescription: x\n---\nuse subagent_type: "general-purpose" here\n' >"$d/m4.md"
rc=0
res="$(bash "$agents_lint" "$d/m4.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "generic-agent literal exit code"
t_assert_contains "$res" "[generic-agent]"

printf -- '---\nname: m5\ndescription: x\nmodel: sonnet\ntools: Read, Grep\n---\nplain body\n' >"$d/m5.md"
rc=0
bash "$agents_lint" "$d/m5.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "clean agent mutant base passes"

rc=0
bash "$agents_lint" >/dev/null 2>&1 || rc=$?
t_assert_eq 2 "$rc" "agent lint without arguments exits 2"

# ---- command lint on seeded fixtures
rc=0
res="$(bash "$cmds_lint" "$fx/commands/bad-sbx.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "bad-sbx exit code"
t_assert_contains "$res" "[profile-cli]"
t_assert_contains "$res" "[profile-marker]"
t_assert_contains "$res" "[profile-elevation]"
t_assert_contains "$res" "[profile-host-alias]"
t_assert_contains "$res" "[canon-dir]"
t_assert_contains "$res" "[generic-agent]"

rc=0
res="$(bash "$cmds_lint" "$fx/commands/bad-table.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "bad-table exit code"
t_assert_contains "$res" "[step-table]"

rc=0
res="$(bash "$cmds_lint" "$fx/commands/bad-args-injection.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "bad-args-injection exit code"
t_assert_contains "$res" "[injection-user-text]"

# ---- command lint mutants built at run time
pre='"${CLAUDE_PLUGIN_ROOT}/bin/harness-preflight" --stage build --plugin-root "${CLAUDE_PLUGIN_ROOT}"'
printf -- '---\ndescription: x\nallowed-tools: Bash\n---\n!`%s`\n\nStep 0b: run the preflight with the task id.\n' "$pre" >"$d/c-good.md"
rc=0
bash "$cmds_lint" "$d/c-good.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "faithful injection command passes"

printf -- '---\ndescription: x\n---\n!`%s --task $1`\n' "$pre" >"$d/c-pos.md"
rc=0
res="$(bash "$cmds_lint" "$d/c-pos.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "positional placeholder exit code"
t_assert_contains "$res" "[injection-user-text]"

printf -- '---\ndescription: x\n---\n!`%s --task T`\n' "$pre" >"$d/c-task.md"
rc=0
res="$(bash "$cmds_lint" "$d/c-task.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "--task in injection exit code"
t_assert_contains "$res" "[injection-user-text]"

# a body line (not an injection) may mention the task option
printf -- '---\ndescription: x\n---\nRun harness-preflight --task <TASK_ID> through the Bash tool.\n' >"$d/c-body.md"
rc=0
bash "$cmds_lint" "$d/c-body.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "task option in a body line passes"

printf -- '---\ndescription: x\npermissionMode: auto\n---\nbody\n' >"$d/c-key.md"
rc=0
res="$(bash "$cmds_lint" "$d/c-key.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "disallowed command key exit code"
t_assert_contains "$res" "[bad-field]"

rc=0
bash "$cmds_lint" >/dev/null 2>&1 || rc=$?
t_assert_eq 2 "$rc" "command lint without arguments exits 2"

t_summary
