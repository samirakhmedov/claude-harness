#!/usr/bin/env bash
# Structure tests for plugins/harness/commands/project.md. Reads the plugin tree only (never a task directory).
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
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
# shellcheck disable=SC2016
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

# ---- brief intake: --brief-file, the three --project cases and the refusals
# shellcheck disable=SC2016
intake_pins=(
  '[--brief-file PATH]'
  'alloc "<HARNESS_ROOT>/.tasks" --slug "<slug>" --brief-file "<path>"'
  '--prefix "<PREFIX>" --number "<NNN>" --slug "<slug>" --exact'
  'The key never comes from a token inside the brief.'
  'an existing id resumes'
  'an unknown id with a brief allocates exactly that id'
  'an unknown id without a brief is refused and allocates nothing'
  'refuses and names that project'
  'stop when the printed id differs from the requested id'
  'a brief file and brief text together stop the command before anything is written'
  'a brief file with an existing id stops the command before anything is written'
  'A non-zero exit of `alloc` stops the command'
  'the script writes `$TASK_DIR/project.md` and `$TASK_DIR/task.md`'
  'the Write tool is never used for a brief file'
  'this command never opens a brief file itself'
  'else stop and name the directory'
  'Resumed project (`--project ID` with an existing directory, step 2)'
  'Resume (`--project ID` with an existing directory) follows six rules.'
  'This is a new project: steps 4 to 7 run.'
)
intake_old=(
  'If the brief contains a task key'
  'with the Write tool, both with the heading'
  'task key of the form'
)

# intake_ok <file>: succeeds only when every pinned sentence is present and no 0.3.0 phrase is left.
# shellcheck disable=SC2329 # invoked through t_assert_exit
intake_ok() {
  local f="$1" p
  for p in "${intake_pins[@]}"; do
    grep -qF -- "$p" "$f" || return 1
  done
  for p in "${intake_old[@]}"; do
    if grep -qF -- "$p" "$f"; then return 1; fi
  done
  return 0
}

t_assert_exit 0 intake_ok "$F"
for p in "${intake_pins[@]}"; do
  t_assert_contains "$body" "$p" "project.md pins: $p"
  t_assert_eq 1 "$(grep -cF -- "$p" "$F")" "pinned sentence is on exactly one line: $p"
done
for p in "${intake_old[@]}"; do
  t_assert_not_contains "$body" "$p" "project.md has no 0.3.0 phrase: $p"
done

# Planted copies: each drops one pinned line (a line filter, no sed -i), so the checker must fail on it.
pd="$(t_tmpdir)"
# ---- the direction step and its critic are named in the research stage, after the research critic
# shellcheck disable=SC2016 # literal sentence with backticks
direction_pin='Run the steps `research.direction` and `research.direction.critic` after `research.critic`, as their ladder rows say'
# shellcheck disable=SC2329 # invoked through t_assert_exit
direction_ok() { grep -qF -- "$direction_pin" "$1"; }
t_assert_exit 0 direction_ok "$F"
t_assert_eq 1 "$(grep -cF -- "$direction_pin" "$F")" "the direction sentence is on exactly one line"
grep -vF -e "$direction_pin" "$F" >"$pd/no-direction.md" || true
t_assert_exit 1 direction_ok "$pd/no-direction.md"

# ---- the direction procedure: the steps, the calls and the gate are written out
# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$body" '`research.direction`' "project.md names the step research.direction"
# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$body" '`research.direction.critic`' "project.md names the step research.direction.critic"
for k in 'harness-direction page write' 'harness-direction" census --tree' 'docs/topics/research-direction.md' 'harness-direction" page write --tree' 'STAGE=direction' 'docs/rubrics/direction.md'; do
  t_assert_contains "$body" "$k" "project.md direction procedure names $k"
done

# census, draft, lint, page write and critic gate come in this order
prev=0
order=ok
for k in 'harness-direction" census --tree' 'docs/topics/research-direction.md' 'again before any page is written' 'harness-direction" page write --tree' 'STAGE=direction'; do
  n="$(grep -nF -- "$k" "$F" | head -n 1 | cut -d: -f1 || true)"
  if [ -z "$n" ] || [ "$n" -le "$prev" ]; then order=bad; break; fi
  prev="$n"
done
if [ "$order" = ok ]; then t_assert_eq 0 0 "direction steps are in order"; else t_assert_eq 0 1 "direction steps are in order"; fi

# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$body" '`research.direction.critic` only after `Verdict: PASS`' "the direction critic is recorded only after PASS"
t_assert_contains "$body" 'do not start the stage spec' "a failed draft stops before the stage spec"
# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$body" 'The write loop is bounded by `critic_cap` too.' "the page write loop is bounded"

# ---- a draft that fails the gate does not reach the sweep
# shellcheck disable=SC2016 # literal sentence with backticks
fail_pin='A draft with a `FAIL` verdict is not presented in the sweep.'
# shellcheck disable=SC2329 # invoked through t_assert_exit
fail_ok() { grep -qF -- "$fail_pin" "$1"; }
t_assert_exit 0 fail_ok "$F"
t_assert_eq 1 "$(grep -cF -- "$fail_pin" "$F")" "the FAIL sentence is on exactly one line"
grep -vF -e "$fail_pin" "$F" >"$pd/no-fail-sentence.md" || true
t_assert_exit 1 fail_ok "$pd/no-fail-sentence.md"

# shellcheck disable=SC2016 # literal sentence with backticks
t_assert_contains "$(cat "$PF")" '`research.critic`, `research.direction`, `research.direction.critic`' "project-flow lists the direction steps after research.critic"

grep -vF -e 'refuses and names that project' "$F" >"$pd/no-other-slug.md" || true
t_assert_exit 1 intake_ok "$pd/no-other-slug.md"
grep -vF -e 'an unknown id without a brief is refused and allocates nothing' "$F" >"$pd/no-unknown-id-refusal.md" || true
t_assert_exit 1 intake_ok "$pd/no-unknown-id-refusal.md"
i=0
for p in "${intake_pins[@]}"; do
  i=$((i + 1))
  grep -vF -e "$p" "$F" >"$pd/cut-$i.md" || true
  t_assert_exit 1 intake_ok "$pd/cut-$i.md"
done
{ cat "$F"; printf '%s\n' 'If the brief contains a task key of the form <LETTERS>-<digits>, add a prefix and a number.'; } >"$pd/old-step.md"
t_assert_exit 1 intake_ok "$pd/old-step.md"

# ---- research web lint: explicit log operands, placed before the research critic gate
web_log_markers=(
  'CLAUDE_CODE_SESSION_ID'
  'subagents'
  'PARKED.md'
  'RSL-FETCHFAIL'
  'unverified'
  'DEFERRED (owner-consent)'
  'not a letter or digit'
)

# web_log_ok <file>: succeeds only when the lint call carries explicit --web-log operands, precedes the first
# research critic mention, and no line globs or lists the transcript root.
# shellcheck disable=SC2329 # invoked through t_assert_exit
web_log_ok() {
  local f="$1" rl cr m
  grep -qE -- 'research-lint.*--web-log|--web-log.*research-lint' "$f" || return 1
  rl="$(grep -n 'research-lint' "$f" | head -n 1 | cut -d: -f1 || true)"
  cr="$(grep -n 'research\.critic' "$f" | head -n 1 | cut -d: -f1 || true)"
  if [ -z "$rl" ] || [ -z "$cr" ] || [ "$rl" -ge "$cr" ]; then return 1; fi
  if grep -oE -- '--web-log [^ ]+' "$f" | grep -qE -- '[*?[]'; then return 1; fi
  if grep -qE 'projects[^ ]*[*?[]' "$f"; then return 1; fi
  if grep -qE '(ls|find)[^`]*projects["'"'"']?([[:space:]]|$)' "$f"; then return 1; fi
  for m in "${web_log_markers[@]}"; do
    grep -qF -- "$m" "$f" || return 1
  done
  return 0
}

rl="$(grep -n 'research-lint' "$F" | head -n 1 | cut -d: -f1 || true)"
cr="$(grep -n 'research\.critic' "$F" | head -n 1 | cut -d: -f1 || true)"
if [ -n "$rl" ] && [ -n "$cr" ] && [ "$rl" -lt "$cr" ]; then t_assert_eq 0 0 "research-lint precedes the research critic gate"; else t_assert_eq 0 1 "research-lint precedes the research critic gate"; fi

t_assert_exit 0 web_log_ok "$F"

# Planted copies: each must fail the checker. Built with cat, printf and grep -v only.
{ cat "$F"; printf '%s\n' '--web-log ~/.claude/projects/*/*.jsonl'; } >"$pd/plant-glob.md"
t_assert_exit 1 web_log_ok "$pd/plant-glob.md"
{ cat "$F"; printf '%s\n' 'ls ~/.claude/projects'; } >"$pd/plant-ls.md"
t_assert_exit 1 web_log_ok "$pd/plant-ls.md"
{ cat "$F"; printf '%s\n' "find ~/.claude/projects -name '*.jsonl'"; } >"$pd/plant-find.md"
t_assert_exit 1 web_log_ok "$pd/plant-find.md"
# shellcheck disable=SC2016 # the planted call line is literal text, its variables must not expand
{ grep -vF -e 'research-lint' "$F" || true; printf '%s\n' '"${CLAUDE_PLUGIN_ROOT}/bin/harness-verify" research-lint "$TASK_DIR/research" --web-log "$TASK_DIR/execution/unattended/task.stdout.jsonl"'; } >"$pd/plant-late.md"
t_assert_exit 1 web_log_ok "$pd/plant-late.md"
grep -v -e '--web-log' "$F" >"$pd/plant-no-flag.md" || true
t_assert_exit 1 web_log_ok "$pd/plant-no-flag.md"

# ---- the sweep rules for the direction pages: one pinned sentence per rule, looked up inside the step only
# shellcheck disable=SC2016 # literal sentence with backticks
sweep_pins=(
  "For each \`draft\` page the sweep shows a summary of a few lines"
  "Ask one answer of three for each \`draft\` page: approve, change with the owner's words, or not applying with a reason."
  "After the pages are written, the open points of \`ask\` aspects follow as questions in the question protocol."
  "At most 4 questions stand in one \`AskUserQuestion\` call"
  "The options of a direction question are neutral: none is ranked, preferred or pre-selected."
  "An aspect that research proposed beyond both sets (core and pack) is approved or dropped here."
  "Approvals, changes and answers given in the session are written to the pages with \`harness-direction page write\`."
  "A deferred point that a card cites is filed with \`harness-inbox ask\` and \`harness-project decide add\` for the citing cards."
  "The question text and the decision title start with \`<aspect-id>#<entry-id>:\`."
  "The question says to begin the answer with one option label"
  "A deferred point that no card cites stays \`open\` and is not filed."
  "A point under a kept approved page is written to that page as \`decided\` when the session answers it, else as \`open\`."
  "Record the step done only when no page is a draft"
  "An unattended sweep parks:"
  "When the owner's words reject a proposed level change, \`level\` (in the frontmatter or on the entry) goes back to the default level of the aspect"
  "A new \`open\` point holds the options of its question in the option layout of the page"
  'An answer that changes a card uses the card repair pass of `sweep.readiness`'
)

# sweep_ok <file>: succeeds only when every pinned sentence stands inside the step sweep.questions.
# shellcheck disable=SC2329 # invoked through t_assert_exit
sweep_ok() {
  local section p
  section="$(awk '/^### Step sweep\.questions$/ { f = 1 } /^### Step sweep\.access$/ { f = 0 } f' "$1")"
  for p in "${sweep_pins[@]}"; do
    case "$section" in
      *"$p"*) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

t_assert_exit 0 sweep_ok "$F"
i=0
for p in "${sweep_pins[@]}"; do
  i=$((i + 1))
  t_assert_eq 1 "$(grep -cF -- "$p" "$F")" "sweep rule is on exactly one line: $p"
  grep -vF -e "$p" "$F" >"$pd/cut-sweep-$i.md" || true
  t_assert_exit 1 sweep_ok "$pd/cut-sweep-$i.md"
done

# the page approvals come before the open points
sa="$(grep -nF -- "${sweep_pins[1]}" "$F" | head -n 1 | cut -d: -f1 || true)"
sb="$(grep -nF -- "${sweep_pins[2]}" "$F" | head -n 1 | cut -d: -f1 || true)"
if [ -n "$sa" ] && [ -n "$sb" ] && [ "$sa" -lt "$sb" ]; then
  t_assert_eq 0 0 "page approvals precede the open points"
else
  t_assert_eq 0 1 "page approvals precede the open points"
fi

# ---- the card repair pass of the step sweep.readiness: return, filing, pass order and both stop rules
# shellcheck disable=SC2016 # literal sentences with backticks
readiness_pins=(
  'A `LINT draft-page` line returns to `sweep.questions` first: run the list "Direction pages" again, also when that step is already recorded, then run `readiness` again.'
  '`phases.flow_decompose.status` stays `done`, no transition is added, no `decompose` step is recorded and the stage `decompose` is not entered.'
  'Exit 2 or a line that starts with `DEFERRED (` from any call of this step stops the step, records nothing and is never read as a card finding.'
  'The recompute of this gate by the stage `launch` runs no repair pass'
  '1. File first: each `LINT open-point` whose point has no decision and no archived question is filed as `sweep.questions` files a deferred point'
  '2. Run `harness:fl-decomposer` with the finding lines unchanged'
  '3. Run `lint` and `coverage`:'
  '4. Run the critic gate of `decompose.critic`'
  '5. Run `access collect`, then `access check`:'
  '6. Run `readiness` again'
  'The passes stop at `critic_cap`'
  'The passes also stop when two passes give identical findings'
  'At a stop `phases.flow_sweep` stays `in_progress`, `sweep.readiness` is not recorded and the open findings go to `handoff/sweep.md`.'
  'Unattended, the stop is also appended to `execution/unattended/PARKED.md`'
  'The decomposer files nothing'
  'An inbox question of the point that `harness-inbox list` already shows is not asked again'
  'HARNESS_PROJECT_MAX_CARDS="<project.max_cards>" "${CLAUDE_PLUGIN_ROOT}/bin/harness-project" readiness'
  'With exit 0 and `Verdict: FAIL` there, an earlier repair stopped at the critic gate'
)

# readiness_ok <file>: succeeds only when every pinned sentence stands inside the step sweep.readiness, the six pass
# steps (pins 4 to 9) come in order and no line sends a finding back to the stage decompose.
# shellcheck disable=SC2329 # invoked through t_assert_exit
readiness_ok() {
  local f="$1" section p i n prev=0
  # shellcheck disable=SC2016 # literal sentence with backticks
  if grep -qF -- 'return to the stage `decompose`' "$f"; then return 1; fi
  section="$(awk '/^### Step sweep\.readiness$/ { f = 1 } /^## Stage launch$/ { f = 0 } f' "$f")"
  for p in "${readiness_pins[@]}"; do
    case "$section" in
      *"$p"*) ;;
      *) return 1 ;;
    esac
  done
  for i in 4 5 6 7 8 9; do
    n="$(printf '%s\n' "$section" | grep -nF -- "${readiness_pins[$i]}" | head -n 1 | cut -d: -f1 || true)"
    if [ -z "$n" ] || [ "$n" -le "$prev" ]; then return 1; fi
    prev="$n"
  done
  return 0
}

t_assert_exit 0 readiness_ok "$F"
i=0
for p in "${readiness_pins[@]}"; do
  i=$((i + 1))
  t_assert_eq 1 "$(grep -cF -- "$p" "$F")" "repair pass rule is on exactly one line: $p"
  grep -vF -e "$p" "$F" >"$pd/cut-readiness-$i.md" || true
  t_assert_exit 1 readiness_ok "$pd/cut-readiness-$i.md"
done

# Planted copies: the filing step moved behind the decomposer step, and the old return to the stage decompose.
awk -v a="${readiness_pins[4]}" -v b="${readiness_pins[5]}" 'index($0, a) { held = $0; next } { print } index($0, b) { print held }' "$F" >"$pd/swapped-pass.md"
t_assert_exit 1 readiness_ok "$pd/swapped-pass.md"
# shellcheck disable=SC2016 # literal sentence with backticks
{ cat "$F"; printf '%s\n' 'A `LINT` line means exit 1: return to the stage `decompose`.'; } >"$pd/old-return.md"
t_assert_exit 1 readiness_ok "$pd/old-return.md"

# ---- class intake of a new project: the flag, the determination before the scoper, the use in research and spec
hint_pin='[--class fix|change|feature]'
# shellcheck disable=SC2016 # literal sentences with backticks
class_intake_pins=(
  'A `--class` value other than `fix`, `change` or `feature` stops the command before anything is written.'
  'Task class (new project only, before step 7).'
  'harness-direction" applicable --tree "<HARNESS_ROOT>" --project-dir "$TASK_DIR"`'
  'The intake goes on only on the answer `yes`.'
  'determine, show and record the class by the section `## Task class` of `commands/task.md`'
  'With a brief file the proposal reads `$TASK_DIR/project.md`, never the source file.'
  'A resumed project reads the recorded class.'
)
# shellcheck disable=SC2016 # literal sentence with backticks
research_class_pin='A recorded class applies to these topic steps by the section `## Task class` of `commands/task.md`, with `--profile project`.'
# shellcheck disable=SC2016 # literal sentence with backticks
spec_class_pin='A recorded class applies to these spec steps by the same section, with `--profile project`.'
scoper_step='Run the scoper as the LAST step of stage prepare'
# the step ids that a class names are read from the ladder, never listed here
class_ids="$(for n in fix change feature; do
  "$P/bin/harness-ladder" class "$n" | jq -r '(.research | keys[]), .spec[], .drop[]' || exit 1
done | sort -u)"

# project_class_ok <file>: succeeds only when every pin stands in its section, the intake names no step id of a
# class and makes no context call, and the applicable call comes before the scoper step.
# shellcheck disable=SC2329 # invoked through t_assert_exit
project_class_ok() {
  local f="$1" hint intake research spec p id a s
  [ -n "$class_ids" ] || return 1
  hint="$(grep '^argument-hint:' "$f" || true)"
  case "$hint" in
    *"$hint_pin"*) ;;
    *) return 1 ;;
  esac
  intake="$(awk '/^## / { on = ($0 == "## Intake (Step 0b)") } on' "$f")"
  research="$(awk '/^## / { on = ($0 == "## Stage research") } on' "$f")"
  spec="$(awk '/^## / { on = ($0 == "## Stage spec") } on' "$f")"
  for p in "${class_intake_pins[@]}"; do
    case "$intake" in
      *"$p"*) ;;
      *) return 1 ;;
    esac
  done
  for id in $class_ids; do
    case "$intake" in
      *"$id"*) return 1 ;;
    esac
  done
  case "$research" in
    *"$research_class_pin"*) ;;
    *) return 1 ;;
  esac
  case "$spec" in
    *"$spec_class_pin"*) ;;
    *) return 1 ;;
  esac
  case "$intake" in
    *'harness-direction" context'*) return 1 ;;
  esac
  if grep -qF -- '## Direction context' "$f"; then return 1; fi
  a="$(printf '%s\n' "$intake" | grep -nF -- "${class_intake_pins[2]}" | head -n 1 | cut -d: -f1 || true)"
  s="$(printf '%s\n' "$intake" | grep -nF -- "$scoper_step" | head -n 1 | cut -d: -f1 || true)"
  if [ -z "$a" ] || [ -z "$s" ] || [ "$a" -ge "$s" ]; then return 1; fi
  return 0
}

t_assert_exit 0 project_class_ok "$F"
i=0
for p in "$hint_pin" "${class_intake_pins[@]}" "$research_class_pin" "$spec_class_pin"; do
  i=$((i + 1))
  t_assert_eq 1 "$(grep -cF -- "$p" "$F")" "class intake pin is on exactly one line: $p"
  grep -vF -e "$p" "$F" >"$pd/cut-class-$i.md" || true
  t_assert_exit 1 project_class_ok "$pd/cut-class-$i.md"
done

# Planted copies: the applicable call moved behind the scoper step, and a context call inside the intake.
awk -v a="${class_intake_pins[2]}" -v b="$scoper_step" 'index($0, a) { held = $0; next } { print } index($0, b) { print held }' "$F" >"$pd/late-intake.md"
t_assert_exit 1 project_class_ok "$pd/late-intake.md"
awk '{ print } $0 == "## Intake (Step 0b)" { print "harness-direction\" context" }' "$F" >"$pd/with-context.md"
t_assert_exit 1 project_class_ok "$pd/with-context.md"

t_summary
