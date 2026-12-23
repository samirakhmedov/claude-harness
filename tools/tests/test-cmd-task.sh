#!/usr/bin/env bash
# Structure tests for plugins/harness/commands/task.md. Reads the plugin tree only (never a task directory).
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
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
    # shellcheck disable=SC2016 # the single-quoted pattern holds literal backtick and dollar text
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
# shellcheck disable=SC2016 # the needle is literal prose with backticks and a dollar sign
t_assert_contains "$body" 'read the brief from `$TASK_DIR/task.md`' "existing --task id reads the brief from task.md"

# ---- never closes the task
if grep -nE '(^|[^._a-z])status=done' "$F" >/dev/null; then t_assert_eq 0 1 "top-level done written by task.md"; else t_assert_eq 0 0 "task.md never writes top-level done"; fi

# ---- forbidden forms
if grep -n 'python3' "$F" >/dev/null; then t_assert_eq 0 1 "inline python snippet"; else t_assert_eq 0 0 "no inline python snippet"; fi
if grep -nE '(critic|iteration)[^.]*cap[^.]*[0-9]|max.parallel[^.]*[0-9]' "$F" >/dev/null; then t_assert_eq 0 1 "numeric default in prose"; else t_assert_eq 0 0 "no numeric critic cap or max_parallel"; fi
if grep -nE 'subagent_type:[[:space:]]*"general-purpose"' "$F" >/dev/null; then t_assert_eq 0 1 "general-purpose fallback"; else t_assert_eq 0 0 "no general-purpose fallback"; fi

# ---- the research web lint runs before the critic gate with explicit --web-log operands and never globs the transcript store
# web_log_ok <file>: exit 0 when the file wires the lint correctly, 1 otherwise.
# shellcheck disable=SC2329 # invoked through t_assert_exit
web_log_ok() {
  local f="$1" a b op
  grep -E -- 'research-lint.*--web-log|--web-log.*research-lint' "$f" >/dev/null || return 1
  a="$(grep -n 'research-lint' "$f" | head -n 1 | cut -d: -f1)"
  b="$(grep -n '^## Critic gate for research and spec' "$f" | head -n 1 | cut -d: -f1)"
  { [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; } || return 1
  while IFS= read -r op; do
    case "${op#--web-log }" in
      *'*'* | *'?'* | *'['*) return 1 ;;
    esac
  done < <(grep -oE -- '--web-log [^ ]+' "$f" || true)
  if grep -E 'projects[^ ]*[*?[]' "$f" >/dev/null; then return 1; fi
  if grep -E '(ls|find)[^`]*projects["'"'"']?([[:space:]]|$)' "$f" >/dev/null; then return 1; fi
  local k
  for k in 'CLAUDE_CODE_SESSION_ID' 'subagents' 'PARKED.md' 'RSL-FETCHFAIL' 'unverified' 'DEFERRED (owner-consent)' 'not a letter or digit'; do
    grep -qF -- "$k" "$f" || return 1
  done
  return 0
}

t_assert_exit 0 web_log_ok "$F"

rl="$(grep -n 'research-lint' "$F" | head -n 1 | cut -d: -f1)"
cg="$(grep -n '^## Critic gate for research and spec' "$F" | head -n 1 | cut -d: -f1)"
if [ -n "$rl" ] && [ -n "$cg" ] && [ "$rl" -lt "$cg" ]; then t_assert_eq 0 0 "research-lint precedes the critic gate"; else t_assert_eq 0 1 "research-lint precedes the critic gate"; fi

# Planted copies (cat, printf and grep -v only, no sed -i): the checker must fail on each.
wd="$(t_tmpdir)"
{ cat "$F"; printf '%s\n' '--web-log ~/.claude/projects/*/*.jsonl'; } >"$wd/glob-operand.md"
t_assert_exit 1 web_log_ok "$wd/glob-operand.md"
{ cat "$F"; printf '%s\n' 'ls ~/.claude/projects'; } >"$wd/list-root.md"
t_assert_exit 1 web_log_ok "$wd/list-root.md"
{ cat "$F"; printf '%s\n' "find ~/.claude/projects -name '*.jsonl'"; } >"$wd/find-root.md"
t_assert_exit 1 web_log_ok "$wd/find-root.md"
# shellcheck disable=SC2016 # the appended call line is literal text
{ grep -v 'research-lint' "$F" || true; printf '%s\n' '"${CLAUDE_PLUGIN_ROOT}/bin/harness-verify" research-lint "$TASK_DIR/research" --web-log <file>'; } >"$wd/lint-after-gate.md"
t_assert_exit 1 web_log_ok "$wd/lint-after-gate.md"
grep -v -e '--web-log' "$F" >"$wd/no-flag.md" || true
t_assert_exit 1 web_log_ok "$wd/no-flag.md"

# ---- the research stage names the direction step and its critic, apart from the parallel topics
sect="$(awk '/^## / { on = ($0 == "## Stage research") } on' "$F")"
# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$sect" '`research.direction`' "research stage names research.direction"
# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$sect" '`research.direction.critic`' "research stage names research.direction.critic"
t_assert_contains "$sect" 'harness-direction page write' "research stage names the page write"
# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$sect" 'the research web lint, `harness-direction page write`' "research stage lints before the page write"
t_assert_contains "$sect" 'STAGE=direction' "research stage names the direction critic gate"
# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$sect" '`research.topic.*` steps' "the parallel fan-out is the research.topic steps only"

# ---- page citations of the plan parts
# cite_call_ok <file>: exit 0 when the citation check runs after the gate lint and before the critic and fails closed.
# shellcheck disable=SC2329 # invoked through t_assert_exit
cite_call_ok() {
  local f="$1" g c l
  # shellcheck disable=SC2016 # literal Markdown and shell text
  grep -qF -- 'harness-direction" cite-check --tree "<tree>" --task-dir "$TASK_DIR" <plan part>...' "$f" || return 1
  # shellcheck disable=SC2016 # literal Markdown and shell text
  grep -qF -- '`00-overview.md`' "$f" || return 1
  grep -qF -- 'never passes the step' "$f" || return 1
  # shellcheck disable=SC2016 # literal Markdown and shell text
  grep -qF -- 'A `cite-check` that exits 0 passes this check and the step goes on.' "$f" || return 1
  # shellcheck disable=SC2016 # literal Markdown and shell text
  grep -qF -- 'Every `cite ` line is a blocking critique finding returned to the planner' "$f" || return 1
  g="$(grep -nF 'gate-lint' "$f" | head -n 1 | cut -d: -f1)"
  c="$(grep -nF 'harness-direction" cite-check' "$f" | head -n 1 | cut -d: -f1)"
  l="$(grep -nF 'critique loop' "$f" | head -n 1 | cut -d: -f1)"
  { [ -n "$g" ] && [ -n "$c" ] && [ -n "$l" ] && [ "$g" -lt "$c" ] && [ "$c" -lt "$l" ]; } || return 1
  return 0
}

# cite_gate_ok <file>: exit 0 when the citation check runs only after applicable and only on its yes answer.
# shellcheck disable=SC2329 # invoked through t_assert_exit
cite_gate_ok() {
  local f="$1" a c
  # shellcheck disable=SC2016 # literal Markdown and shell text
  grep -qF -- 'harness-direction" applicable --tree "<tree>" --task-dir "$TASK_DIR"' "$f" || return 1
  # shellcheck disable=SC2016 # literal Markdown and shell text
  grep -qF -- 'When it prints `yes`' "$f" || return 1
  a="$(grep -nF 'harness-direction" applicable' "$f" | head -n 1 | cut -d: -f1)"
  c="$(grep -nF 'harness-direction" cite-check' "$f" | head -n 1 | cut -d: -f1)"
  { [ -n "$a" ] && [ -n "$c" ] && [ "$a" -lt "$c" ]; } || return 1
  return 0
}

t_assert_exit 0 cite_call_ok "$F"
t_assert_exit 0 cite_gate_ok "$F"

# Planted copies: each drops or changes one element, and its checker must fail.
grep -vF 'harness-direction" cite-check' "$F" >"$wd/no-cite-call.md" || true
t_assert_exit 1 cite_call_ok "$wd/no-cite-call.md"
{ grep -vF 'harness-direction" cite-check' "$F" || true; grep -F 'harness-direction" cite-check' "$F" || true; } >"$wd/cite-call-last.md"
t_assert_exit 1 cite_call_ok "$wd/cite-call-last.md"
sed 's/00-overview/00-notes/g' "$F" >"$wd/no-overview.md"
t_assert_exit 1 cite_call_ok "$wd/no-overview.md"
sed 's/never passes the step/may pass the step/' "$F" >"$wd/fail-open.md"
t_assert_exit 1 cite_call_ok "$wd/fail-open.md"
grep -vF 'harness-direction" applicable' "$F" >"$wd/no-applicable-call.md" || true
t_assert_exit 1 cite_gate_ok "$wd/no-applicable-call.md"
# shellcheck disable=SC2016 # literal Markdown and shell text
sed 's/When it prints `yes`/When it prints `no`/' "$F" >"$wd/yes-turned-no.md"
t_assert_exit 1 cite_gate_ok "$wd/yes-turned-no.md"
# shellcheck disable=SC2016 # literal Markdown and shell text
sed 's/A `cite-check` that exits 0 passes this check and the step goes on\. //' "$F" >"$wd/no-success-case.md"
t_assert_exit 1 cite_call_ok "$wd/no-success-case.md"
# shellcheck disable=SC2016 # literal Markdown and shell text
sed 's/Every `cite ` line is a blocking critique finding/Every `cite ` line is a note/' "$F" >"$wd/cite-lines-noted.md"
t_assert_exit 1 cite_call_ok "$wd/cite-lines-noted.md"

t_summary
