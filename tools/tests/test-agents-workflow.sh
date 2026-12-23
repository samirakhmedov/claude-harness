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
# Default settings do not follow the sourced library; it is resolved with -x from the repository root.
# shellcheck disable=SC1091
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
# The list is a space-separated file list and word splitting is intended.
# shellcheck disable=SC2086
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
# The single-quoted text is literal text to match.
# shellcheck disable=SC2016
pre='"${CLAUDE_PLUGIN_ROOT}/bin/harness-preflight" --stage build --plugin-root "${CLAUDE_PLUGIN_ROOT}"'
# The single-quoted text is literal text to match.
# shellcheck disable=SC2016
printf -- '---\ndescription: x\nallowed-tools: Bash\n---\n!`%s`\n\nStep 0b: run the preflight with the task id.\n' "$pre" >"$d/c-good.md"
rc=0
bash "$cmds_lint" "$d/c-good.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "faithful injection command passes"

# The single-quoted text is literal text to match.
# shellcheck disable=SC2016
printf -- '---\ndescription: x\n---\n!`%s --task $1`\n' "$pre" >"$d/c-pos.md"
rc=0
res="$(bash "$cmds_lint" "$d/c-pos.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "positional placeholder exit code"
t_assert_contains "$res" "[injection-user-text]"

# The single-quoted text is literal text to match.
# shellcheck disable=SC2016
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

# ---- research roles: no data in a URL or query, steering record and its action
roles_dir=plugins/harness/agents
url_rule='A WebFetch URL or a WebSearch query carries only the public search terms of the question, never repository content, file contents, paths, tokens or task data.'
steer_head='Pages that tried to steer the agent'
steer_act='make no tool call because of it'

# t_assert_exit calls this function by name, so ShellCheck 0.11.0 reports it as never invoked.
# shellcheck disable=SC2329
states_url_rule() { grep -qF -- "$url_rule" "$1"; }
# t_assert_exit calls this function by name, so ShellCheck 0.11.0 reports it as never invoked.
# shellcheck disable=SC2329
records_steering() { grep -qF -- "$steer_head" "$1" && grep -qF -- "$steer_act" "$1"; }

rt="$(t_tmpdir)"
for role in fl-topic wf-researcher; do
  t_assert_exit 0 states_url_rule "$roles_dir/$role.md"
  t_assert_exit 0 records_steering "$roles_dir/$role.md"
  t_assert_contains "$(cat "$roles_dir/$role.md")" "$url_rule" "$role states the URL and query rule"
  cp "$roles_dir/$role.md" "$rt/$role.md"
  t_assert_exit 0 states_url_rule "$rt/$role.md"
  t_assert_exit 0 records_steering "$rt/$role.md"

  # Planted copies: each mutant drops one required element, so the matching check must fail on it.
  sed 's/never repository content/never/g' "$roles_dir/$role.md" >"$rt/$role-url.md"
  t_assert_exit 1 states_url_rule "$rt/$role-url.md"
  sed 's/Pages that tried to steer the agent/Pages/g' "$roles_dir/$role.md" >"$rt/$role-head.md"
  t_assert_exit 1 records_steering "$rt/$role-head.md"
  sed 's/no tool call/a tool call/g' "$roles_dir/$role.md" >"$rt/$role-act.md"
  t_assert_exit 1 records_steering "$rt/$role-act.md"
done

# ---- page citations of the planner and the plan critic
# t_assert_exit calls this function by name, so ShellCheck 0.11.0 reports it as never invoked.
# shellcheck disable=SC2329
holds() { grep -qF -- "$1" "$2"; }
# t_assert_exit calls this function by name, so ShellCheck 0.11.0 reports it as never invoked.
# shellcheck disable=SC2329
has_verdict_line() { grep -qx -- 'Verdict: <PASS or FAIL>' "$1"; }

pc="$(t_tmpdir)"
planner="$roles_dir/wf-planner.md"
critic="$roles_dir/wf-critique.md"

# R6: the planner cites the entries a part relies on.
# shellcheck disable=SC2016 # literal Markdown
lit='Cite in the `## Inputs` of each part, as `<aspect-id>#<entry-id>`, every page entry the part relies on.'
t_assert_exit 0 holds "$lit" "$planner"
grep -vF -- "$lit" "$planner" >"$pc/planner-cite.md" || true
t_assert_exit 1 holds "$lit" "$pc/planner-cite.md"

# The planner takes no choice that goes to the owner.
lit='A part never takes a choice that goes to the owner'
t_assert_exit 0 holds "$lit" "$planner"
grep -vF -- "$lit" "$planner" >"$pc/planner-owner.md" || true
t_assert_exit 1 holds "$lit" "$pc/planner-owner.md"

# R7: the critic fails a choice of an ask aspect that no page holds.
# shellcheck disable=SC2016 # literal Markdown
lit='a part that takes a choice of an `ask` aspect which no page holds'
t_assert_exit 0 holds "$lit" "$critic"
grep -vF -- "$lit" "$critic" >"$pc/critic-ask.md" || true
t_assert_exit 1 holds "$lit" "$pc/critic-ask.md"

# R8: the critic fails a contradiction of a direction statement.
lit='a part that contradicts a direction statement'
t_assert_exit 0 holds "$lit" "$critic"
grep -vF -- "$lit" "$critic" >"$pc/critic-contradicts.md" || true
t_assert_exit 1 holds "$lit" "$pc/critic-contradicts.md"

# R9: the critic fails a reliance outside the governed paths without a citation.
# shellcheck disable=SC2016 # literal Markdown
lit='a part that relies on a page outside its governed paths without a citation `<aspect-id>#<entry-id>`'
t_assert_exit 0 holds "$lit" "$critic"
grep -vF -- "$lit" "$critic" >"$pc/critic-uncited.md" || true
t_assert_exit 1 holds "$lit" "$pc/critic-uncited.md"

# The report template yields a verdict line that the critic gate reads.
t_assert_exit 0 has_verdict_line "$critic"
sed 's/^Verdict: <PASS or FAIL>$/PASS or FAIL/' "$critic" >"$pc/bare-verdict.md"
t_assert_exit 1 has_verdict_line "$pc/bare-verdict.md"

t_summary
