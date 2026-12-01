#!/usr/bin/env bash
# Structure tests for plugins/harness/commands/project.md. Reads the plugin tree only (never a task directory).
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

P="$root/plugins/harness"
F="$P/commands/project.md"

if [ -s "$F" ]; then t_assert_eq 0 0 "project.md exists"; else t_assert_eq 0 1 "project.md missing or empty"; fi
body="$(cat "$F")"

# ---- command lint and ladder drift check scoped to this file
t_assert_exit 0 bash "$root/tools/check-commands.sh" "$F"
t_assert_exit 0 bash "$P/bin/harness-ladder" check --files "$F" --plugin-root "$P"

# ---- first body line is the exact injection and it is the only line starting with the marker
first="$(awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { fm = 0; next } !fm && NF { print; exit }' "$F")"
case "$first" in
  '!`"${CLAUDE_PLUGIN_ROOT}/bin/harness-preflight" --stage prepare --plugin-root "${CLAUDE_PLUGIN_ROOT}"`') t_assert_eq 0 0 "first body line is the exact injection" ;;
  *) t_assert_eq "injection" "$first" "first body line is the exact injection" ;;
esac
t_assert_eq 1 "$(grep -c '^!`' "$F")" "exactly one injection line"

# ---- no injection line carries user text, a positional placeholder or a task option
if grep -nE '^!`.*([$]ARGUMENTS|[$][0-9]|--task)' "$F" >/dev/null; then
  t_assert_eq 0 1 "user text in an injection line"
else
  t_assert_eq 0 0 "no user text in an injection line"
fi

# ---- every new ladder step id of the project profile is cited
for id in decompose.decomposer decompose.lint decompose.coverage decompose.critic sweep.questions sweep.access sweep.readiness launch.approve launch.materialize launch.line; do
  t_assert_contains "$body" "$id" "project.md cites $id"
done

# ---- stages, subcommands, flags, agents and tools are named
for k in "harness-project lint" "harness-project coverage" "harness-project readiness" "harness-project materialize" "harness-project card-context" "harness-project access" "harness-project decide" \
  "--preview" "--prune-orphans" "--require-ready" "--allow-file" "--board-dir" "harness:fl-decomposer" "harness:fl-scoper" "harness:fl-spec" "harness:fl-topic" \
  "AskUserQuestion" "harness-inbox" "harness-doctor" "harness-setup" "settings-apply" "HARNESS_PUSH=1" "critic_cap" "harness-ladder" "harness-state step" "--ensure-isolation" "--in-place" \
  "features.json" "docs/rubrics/decompose.md" "label" "pros" "cons" "facts"; do
  t_assert_contains "$body" "$k" "project.md names $k"
done

# ---- the registered agent is mandatory: no inline fallback
t_assert_contains "$body" "FAIL - blocked-agent-not-registered" "stop text for an unregistered agent"
t_assert_contains "$body" "no inline fallback" "no inline fallback stated"

# ---- questions come in batches of 4 and carry no ranking
t_assert_contains "$body" "batches of 4" "batch size of AskUserQuestion"
t_assert_contains "$body" "no ranking" "no ranking of options"

# ---- the spec stage close of the project profile
t_assert_contains "$body" "phases.flow_spec.status=done" "spec phase closes with done"
t_assert_contains "$body" "handoff/spec.md" "spec handoff named"
t_assert_contains "$body" "no \`spec.agile\`" "profile has no spec.agile"
t_assert_contains "$body" "There is no plan audit" "spec close has no plan audit"
t_assert_contains "$body" "STAGE=spec" "spec critic gate stage"
t_assert_contains "$body" "STAGE=decompose" "decompose critic gate stage"

# ---- launch.approve is cited before launch.materialize and materialize needs explicit approval
a="$(grep -n 'launch\.approve' "$F" | head -n 1 | cut -d: -f1)"
m="$(grep -n 'launch\.materialize' "$F" | head -n 1 | cut -d: -f1)"
if [ -n "$a" ] && [ -n "$m" ] && [ "$a" -le "$m" ]; then t_assert_eq 0 0 "launch.approve precedes launch.materialize"; else t_assert_eq 0 1 "launch.approve precedes launch.materialize"; fi
t_assert_contains "$body" "only after explicit owner approval" "materialize needs explicit approval"
t_assert_contains "$body" "recorded before \`launch.materialize\`" "approval recorded before materialize"

# ---- the launch line is printed, never executed
t_assert_contains "$body" "the run is not started" "run is not started"
t_assert_contains "$body" "The line carries no \`--max-cards\`" "launch line carries no --max-cards"
t_assert_contains "$body" "With \`until=none\` the line carries no \`--until\`" "until=none omits --until"
t_assert_contains "$body" "OWNER-ACTION" "owner action text named"
if grep -nE 'harness-run --cards[^`]*--max-cards' "$F" >/dev/null; then t_assert_eq 0 1 "--max-cards in the launch line"; else t_assert_eq 0 0 "no --max-cards in the launch line"; fi

# ---- access rules: nothing non-safe is installed, privileges are never raised
t_assert_contains "$body" "never installed" "non-safe items are never installed"
t_assert_contains "$body" "privileges are never elevated" "privileges are never elevated"

# ---- deferral goes through the inbox and the decide subcommand
t_assert_contains "$body" "--id-prefix \"<PROJECT_ID>-<decision id>\"" "deferred question id prefix"
t_assert_contains "$body" "--blocking --parked" "deferred question is blocking and parked"

# ---- forbidden forms
for w in 'python3' '--apply' 'plan/decisions.json' 'plan/access.json' 'harness-project brief' 'recommended option' 'recommended one'; do
  t_assert_not_contains "$body" "$w" "project.md has no $w"
done
if grep -nE '(critic|iteration)[^.]*cap[^.]*[0-9]|max.parallel[^.]*[0-9]' "$F" >/dev/null; then t_assert_eq 0 1 "numeric default in prose"; else t_assert_eq 0 0 "no numeric critic cap or max_parallel"; fi
if grep -nE 'subagent_type:[[:space:]]*"general-purpose"' "$F" >/dev/null; then t_assert_eq 0 1 "general-purpose fallback"; else t_assert_eq 0 0 "no general-purpose fallback"; fi
if grep -nE '(^|[^._a-z])status=done' "$F" >/dev/null; then t_assert_eq 0 1 "top-level done written by project.md"; else t_assert_eq 0 0 "project.md never writes top-level done"; fi

# ---- the critic gate and the critic agent list the decompose stage, and its rubric exists
t_assert_contains "$(cat "$P/commands/_fragments/critic-gate.md")" "decompose" "critic-gate.md lists decompose"
t_assert_contains "$(cat "$P/agents/fl-critic.md")" "decompose" "fl-critic.md lists decompose"
if [ -s "$P/docs/rubrics/decompose.md" ]; then t_assert_eq 0 0 "decompose rubric exists"; else t_assert_eq 0 1 "decompose rubric missing"; fi

# ---- documentation and entry points
PF="$P/docs/project-flow.md"
for f in "$root/README.md" "$root/CLAUDE.md" "$PF"; do
  if grep -n -F -- '/harness:project' "$f" >/dev/null; then t_assert_eq 0 0 "$(basename "$f") names /harness:project"; else t_assert_eq 0 1 "$(basename "$f") lacks /harness:project"; fi
done
t_assert_eq 9 "$(grep -c '^## Stage [1-9]' "$PF")" "project-flow has nine stage headings"
t_assert_contains "$(cat "$P/commands/run-card.md")" 'harness-project" card-context' "run-card.md names harness-project card-context"
t_assert_contains "$(cat "$root/CLAUDE.md")" "fl-decomposer" "CLAUDE.md names fl-decomposer"

t_summary
