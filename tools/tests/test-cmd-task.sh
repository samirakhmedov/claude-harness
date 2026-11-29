#!/usr/bin/env bash
# Structure tests for plugins/harness/commands/task.md. Reads the plugin tree only (never a task directory).
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

P="$root/plugins/harness"
F="$P/commands/task.md"

if [ -s "$F" ]; then t_assert_eq 0 0 "task.md exists"; else t_assert_eq 0 1 "task.md missing or empty"; fi
body="$(cat "$F")"

# ---- command lint and ladder drift check scoped to this file
t_assert_exit 0 bash "$root/tools/check-commands.sh" "$F"
t_assert_exit 0 bash "$P/bin/harness-ladder" check --files "$F" --plugin-root "$P"

# ---- first body line follows the preflight mode of the ladder
mode="$(jq -r '.preflight_mode' "$P/ladder/ladder.json")"
first="$(awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { fm = 0; next } !fm && NF { print; exit }' "$F")"
case "$mode" in
  inject+hook)
    case "$first" in
      '!`"${CLAUDE_PLUGIN_ROOT}/bin/harness-preflight" --stage prepare --plugin-root "${CLAUDE_PLUGIN_ROOT}"`') t_assert_eq 0 0 "first body line is the exact injection" ;;
      *) t_assert_eq "injection" "$first" "first body line is the exact injection" ;;
    esac
    ;;
  hook+driver | driver-only)
    case "$first" in
      '!`'*) t_assert_eq "no injection" "$first" "no injection in a Step 0 mode" ;;
      *) t_assert_eq 0 0 "no injection in a Step 0 mode" ;;
    esac
    t_assert_contains "$body" "Step 0" "Step 0 prose gate present"
    ;;
  *) t_assert_eq "known mode" "$mode" "preflight_mode is known" ;;
esac

# ---- no injection line carries user text, a positional placeholder or a task option
if grep -nE '^!`.*([$]ARGUMENTS|[$][0-9]|--task)' "$F" >/dev/null; then
  t_assert_eq 0 1 "user text in an injection line"
else
  t_assert_eq 0 0 "no user text in an injection line"
fi
if grep -nE '^!`.*[$]ARGUMENTS' "$F" >/dev/null; then
  t_assert_eq 0 1 "all-arguments placeholder in an injection line"
else
  t_assert_eq 0 0 "no all-arguments placeholder in an injection line"
fi

# ---- the ledger, audit, gate lint and counter are named
for k in "harness-state step" "harness-ladder" "audit" "gate-lint" "counters.plan_critique_rounds" "harness-inbox" "AskUserQuestion" "CLAUDE_PLUGIN_ROOT" "--ensure-isolation" "features.json"; do
  t_assert_contains "$body" "$k" "task.md names $k"
done

# ---- init.scope is recorded in stage prepare and the scoper runs before research
if grep -qE 'init\.scope[^;]*--stage prepare' "$F"; then t_assert_eq 0 0 "init.scope with --stage prepare"; else t_assert_eq 0 1 "init.scope with --stage prepare"; fi
t_assert_contains "$body" "fl-scoper runs before the research stage" "scoper ordering stated"

# ---- the critique step runs the gate lint before the critic
gl="$(grep -n 'gate-lint' "$F" | head -n 1 | cut -d: -f1)"
cr="$(grep -n 'critique loop' "$F" | head -n 1 | cut -d: -f1)"
if [ -n "$gl" ] && [ -n "$cr" ] && [ "$gl" -le "$cr" ]; then t_assert_eq 0 0 "gate-lint precedes the critique loop"; else t_assert_eq 0 1 "gate-lint precedes the critique loop"; fi

# ---- every research topic step and the two extra spec topic steps are cited literally
for id in research.topic.sources research.topic.stack research.topic.resources research.topic.planning-approach research.topic.specialists research.topic.testing spec.maintenance spec.design; do
  t_assert_contains "$body" "\`$id\`" "task.md cites $id"
done

# ---- an existing task id with no brief text reads the brief from the task directory and never allocates
t_assert_contains "$body" "is never allocated again" "existing --task id is never re-allocated"
t_assert_contains "$body" 'read the brief from `$TASK_DIR/task.md`' "existing --task id reads the brief from task.md"

# ---- never closes the task
if grep -nE '(^|[^._a-z])status=done' "$F" >/dev/null; then t_assert_eq 0 1 "top-level done written by task.md"; else t_assert_eq 0 0 "task.md never writes top-level done"; fi

# ---- forbidden forms
if grep -n 'python3' "$F" >/dev/null; then t_assert_eq 0 1 "inline python snippet"; else t_assert_eq 0 0 "no inline python snippet"; fi
if grep -nE '(critic|iteration)[^.]*cap[^.]*[0-9]|max.parallel[^.]*[0-9]' "$F" >/dev/null; then t_assert_eq 0 1 "numeric default in prose"; else t_assert_eq 0 0 "no numeric critic cap or max_parallel"; fi
if grep -nE 'subagent_type:[[:space:]]*"general-purpose"' "$F" >/dev/null; then t_assert_eq 0 1 "general-purpose fallback"; else t_assert_eq 0 0 "no general-purpose fallback"; fi

t_summary
