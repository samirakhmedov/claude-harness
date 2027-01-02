#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-ladder. Uses only fixtures and temporary copies: precedence,
# skip refusal, drift check, step ledger audit, task classes and the generated README. Never reads a task directory.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

P="$root/plugins/harness"
L="$P/bin/harness-ladder"
FX="$here/fixtures/ladder"
FP="$FX/plugin-root"
CAPS="$FX/caps-none.json"
work="$(t_tmpdir)"

run() { # run <cmd...>: sets RC and OUT (stdout and stderr merged)
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}

# ---- resolve: flag > config > default
td="$work/task"
mkdir -p "$td"
run bash "$L" resolve --plugin-root "$P"
t_assert_eq 0 "$RC" "resolve defaults exit"
t_assert_eq 2 "$(printf '%s' "$OUT" | jq -r '.critic_cap')" "default critic_cap"
t_assert_eq full "$(printf '%s' "$OUT" | jq -r '.mode')" "default mode"
printf '{"critic_cap":3,"mode":"lean"}\n' >"$td/flow-config.json"
run bash "$L" resolve --task-dir "$td" --plugin-root "$P"
t_assert_eq 3 "$(printf '%s' "$OUT" | jq -r '.critic_cap')" "config over default"
t_assert_eq lean "$(printf '%s' "$OUT" | jq -r '.mode')" "config mode"
t_assert_eq true "$(printf '%s' "$OUT" | jq -r '.mode_skip | index("spec.design") != null')" "lean mode skip list"
run bash "$L" resolve --task-dir "$td" --set critic_cap=4 --plugin-root "$P"
t_assert_eq 4 "$(printf '%s' "$OUT" | jq -r '.critic_cap')" "flag over config"
run bash "$L" resolve --task-dir "$td" --mode full --plugin-root "$P"
t_assert_eq full "$(printf '%s' "$OUT" | jq -r '.mode')" "mode flag over config"
run bash "$L" resolve --set bogus=1 --plugin-root "$P"
t_assert_eq 2 "$RC" "unknown key rejected"
run bash "$L" resolve --set critic_cap=0 --plugin-root "$P"
t_assert_eq 2 "$RC" "invalid value rejected"
printf '{"nonsense":1}\n' >"$td/flow-config.json"
run bash "$L" resolve --task-dir "$td" --plugin-root "$P"
t_assert_eq 2 "$RC" "unknown config key rejected"
printf '{"skip":["plan.planner"]}\n' >"$td/flow-config.json"
run bash "$L" resolve --task-dir "$td" --plugin-root "$P"
t_assert_eq 4 "$RC" "config skip of a never-skip id refused"
t_assert_contains "$OUT" "plan.planner" "refusal names the id"
rm -f "$td/flow-config.json"

# ---- pages_dir: the default, accepted and refused values, parity with harness-direction applicable
run bash "$L" resolve --task-dir "$td" --plugin-root "$P"
t_assert_eq 0 "$RC" "pages_dir absent: exit"
t_assert_eq true "$(printf '%s' "$OUT" | jq -r 'has("pages_dir") and .pages_dir == null')" "pages_dir absent: null"
printf '{"pages_dir": null}\n' >"$td/flow-config.json"
run bash "$L" resolve --task-dir "$td" --plugin-root "$P"
t_assert_eq 0 "$RC" "pages_dir null in config: exit"
t_assert_eq true "$(printf '%s' "$OUT" | jq -r 'has("pages_dir") and .pages_dir == null')" "pages_dir null in config: null"
t_assert_eq config "$(printf '%s' "$OUT" | jq -r '.sources.pages_dir')" "pages_dir null in config: source"

# the accepted directories exist in a scratch tree, so that harness-direction judges the value only
ptree="$work/pages-tree"
for value in design/pages config/gh design/env design/keys.d design/id-rsa design/a.pem.d design/my.secrets; do
  mkdir -p "$ptree/$value"
done
for value in design/pages config/gh design/env design/keys.d design/id-rsa design/a.pem.d design/my.secrets . ./design/pages/; do
  printf '{"pages_dir": "%s"}\n' "$value" >"$td/flow-config.json"
  run bash "$L" resolve --task-dir "$td" --plugin-root "$P"
  t_assert_eq 0 "$RC" "pages_dir $value: accepted"
  t_assert_eq "$value" "$(printf '%s' "$OUT" | jq -r '.pages_dir')" "pages_dir $value: value as written"
  t_assert_eq config "$(printf '%s' "$OUT" | jq -r '.sources.pages_dir')" "pages_dir $value: source"
  run bash "$P/bin/harness-direction" applicable --tree "$ptree" --project-dir "$td" --pages-dir </dev/null
  t_assert_eq 0 "$RC" "pages_dir $value: harness-direction accepts it too"
done

pages_refused() { # pages_refused <JSON literal> <reason>: both readers of the config refuse it alike
  printf '%s\n' "{\"pages_dir\": $1}" >"$td/flow-config.json"
  run bash "$L" resolve --task-dir "$td" --plugin-root "$P"
  t_assert_eq 2 "$RC" "pages_dir $1: refused"
  t_assert_contains "$OUT" "refused pages_dir value: $2 (config)" "pages_dir $1: reason"
  run bash "$P/bin/harness-direction" applicable --tree "$ptree" --project-dir "$td" --pages-dir </dev/null
  t_assert_eq 2 "$RC" "pages_dir $1: harness-direction refuses it too"
  t_assert_contains "$OUT" "refused pages_dir value: $2" "pages_dir $1: harness-direction reason"
}

# the value table of test-direction-applicable.sh: <JSON literal>|<reason>
rows=0
while IFS='|' read -r literal reason; do
  rows=$((rows + 1))
  pages_refused "$literal" "$reason"
done <<'VALUES'
"/abs"|absolute
".."|parent segment
"a/../b"|parent segment
"a b"|whitespace or control character
"docs\n"|whitespace or control character
"a\tb"|whitespace or control character
"a*"|wildcard character
"a?"|wildcard character
"a[1"|wildcard character
5|not a string
false|not a string
[]|not a string
""|empty
"./"|empty
".//"|empty
".env"|secret path
"docs/.env.local"|secret path
"secrets"|secret path
"a/secrets/b"|secret path
".keys"|secret path
".ssh"|secret path
".aws"|secret path
".kube"|secret path
".gnupg"|secret path
"x/.config/gh"|secret path
"id_rsa_old"|secret path
"a.pem"|secret path
"a.Key"|secret path
"b.JKS"|secret path
VALUES
t_assert_eq 29 "$rows" "every refused pages_dir value was tried"

# two cases outside that table: ".." inside a name, and a control character that is not whitespace
while IFS='|' read -r literal reason; do
  pages_refused "$literal" "$reason"
done <<'EXTRA'
"a..b"|parent segment
"a\u0001b"|whitespace or control character
EXTRA

# --set goes through the same check
printf '{"pages_dir": "config/gh"}\n' >"$td/flow-config.json"
run bash "$L" resolve --task-dir "$td" --set pages_dir=design/pages --plugin-root "$P"
t_assert_eq design/pages "$(printf '%s' "$OUT" | jq -r '.pages_dir')" "pages_dir flag over config"
t_assert_eq flag "$(printf '%s' "$OUT" | jq -r '.sources.pages_dir')" "pages_dir flag source"
run bash "$L" resolve --task-dir "$td" --set pages_dir=null --plugin-root "$P"
t_assert_eq 0 "$RC" "pages_dir flag null: exit"
t_assert_eq true "$(printf '%s' "$OUT" | jq -r 'has("pages_dir") and .pages_dir == null')" "pages_dir flag null"
run bash "$L" resolve --set pages_dir=/abs --plugin-root "$P"
t_assert_eq 2 "$RC" "pages_dir flag absolute: exit"
t_assert_contains "$OUT" "refused pages_dir value: absolute (flag)" "pages_dir flag absolute: reason"
run bash "$L" resolve --set pages_dir=5 --plugin-root "$P"
t_assert_eq 2 "$RC" "pages_dir flag number: exit"
t_assert_contains "$OUT" "refused pages_dir value: not a string (flag)" "pages_dir flag number: reason"
# a guard bypass in the caller's environment does not reach the guard call
run env HARNESS_GUARD=off HARNESS_HOME="$work/guard-home" bash "$L" resolve --set pages_dir=.ssh --plugin-root "$P"
t_assert_eq 2 "$RC" "pages_dir secret path with the guard bypassed: exit"
t_assert_contains "$OUT" "refused pages_dir value: secret path (flag)" "pages_dir secret path with the guard bypassed: reason"
# without a guard beside the script a value cannot be cleared, so it is refused
mkdir -p "$work/noguard/bin"
cp "$L" "$work/noguard/bin/harness-ladder"
run bash "$work/noguard/bin/harness-ladder" resolve --set pages_dir=design/pages --plugin-root "$P"
t_assert_eq 2 "$RC" "pages_dir without a guard: exit"
t_assert_contains "$OUT" "refused pages_dir value: secret path (flag)" "pages_dir without a guard: reason"
rm -f "$td/flow-config.json"

# ---- skip-check
run bash "$L" skip-check plan.planner --plugin-root "$P"
t_assert_eq 4 "$RC" "never-skip refused"
t_assert_contains "$OUT" "plan.planner" "skip refusal names the id"
run bash "$L" skip-check research.topic.stack --plugin-root "$P"
t_assert_eq 4 "$RC" "no row refused"
run bash "$L" skip-check release.uat --plugin-root "$P"
t_assert_eq 4 "$RC" "defer row refused"
run bash "$L" skip-check preflight --plugin-root "$P"
t_assert_eq 4 "$RC" "always-on rule refused"
run bash "$L" skip-check spec.design,build.critic --reason "owner choice" --plugin-root "$P"
t_assert_eq 0 "$RC" "skippable rows accepted"
t_assert_contains "$OUT" "Skipped: spec.design (owner choice)" "accepted skip line"
run bash "$L" skip-check not.a.step --plugin-root "$P"
t_assert_eq 2 "$RC" "unknown id is a usage error"

# ---- model
run bash "$L" model plan.critique --plugin-root "$P"
t_assert_eq opus "$OUT" "model of the critique step"

# ---- steps
run bash "$L" steps --stage plan --plugin-root "$P"
t_assert_eq "plan.planner
plan.critique" "$OUT" "light plan steps in order"
run bash "$L" steps --stage research --plugin-root "$P"
t_assert_eq research.researcher "$OUT" "light research stage lists the light-only step"
run bash "$L" steps --stage research --profile full --plugin-root "$P"
t_assert_not_contains "$OUT" "research.researcher" "full profile has no light-only step"
t_assert_contains "$OUT" "research.topic.stack" "full profile research topics"
run bash "$L" steps --stage research --profile full --mode lean --plugin-root "$P"
t_assert_not_contains "$OUT" "research.critic" "lean drops the skipped step"
run bash "$L" steps --stage prepare --profile full --plugin-root "$P"
t_assert_contains "$OUT" "init.scope" "runs_in step counts for prepare"
t_assert_not_contains "$OUT" "init.harness" "retired step never listed"
run bash "$L" steps --stage build --task-dir "$FX/audit-worktree-no-snapshots" --capabilities "$CAPS" --plugin-root "$FP"
t_assert_not_contains "$OUT" "build.snapshots" "snapshots dropped under worktree isolation"
t_assert_not_contains "$OUT" "build.device-test" "device step dropped without a usable driver"
run bash "$L" steps --stage build --task-dir "$FX/audit-inplace-no-snapshots" --capabilities "$CAPS" --plugin-root "$FP"
t_assert_contains "$OUT" "build.snapshots" "snapshots kept under in-place isolation"
printf '{"drivers":{"fake":{"usable":true}}}\n' >"$work/caps-usable.json"
run bash "$L" steps --stage build --task-dir "$FX/audit-inplace-no-snapshots" --capabilities "$work/caps-usable.json" --plugin-root "$FP"
t_assert_contains "$OUT" "build.device-test" "device step kept with a usable driver"

# ---- check --files
run bash "$L" check --files "$FX/good-command.md" --plugin-root "$P"
t_assert_eq 0 "$RC" "good command passes (golden diff, assumptions, preflight mode included)"
run bash "$L" check --files "$FX/bad-unknown-id.md" --plugin-root "$P"
t_assert_eq 1 "$RC" "unknown id fails"
t_assert_contains "$OUT" "build.nonexistent-step" "unknown id named"
t_assert_contains "$OUT" "DRIFT-UNKNOWN" "unknown id label"
run bash "$L" check --files "$FX/bad-table.md" --plugin-root "$P"
t_assert_eq 1 "$RC" "prose step table fails"
t_assert_contains "$OUT" "DRIFT-TABLE" "table label"
run bash "$L" check --files "$FX/good-command.md" --plugin-root "$P"
t_assert_not_contains "$OUT" "fake-example-id" "ignore fence honoured"

# ---- check on a temporary plugin tree (whole-tree scan, strict, golden and data checks)
tree="$work/tree"
mkdir -p "$tree/plugins/harness/ladder" "$tree/plugins/harness/commands" "$tree/plugins/harness/agents" "$tree/plugins/harness/docs"
cp "$P/ladder/ladder.json" "$P/ladder/legacy-step-table.tsv" "$tree/plugins/harness/ladder/"
TP="$tree/plugins/harness"
jq -r '.steps[] | select(.retired | not) | "- " + .id' "$TP/ladder/ladder.json" >"$TP/commands/all.md"
run bash "$L" check --strict --plugin-root "$TP"
t_assert_eq 0 "$RC" "strict passes when every live id is cited and retired ids are not"
grep -v 'plan.critique$' "$TP/commands/all.md" >"$TP/commands/all.md.new"
mv "$TP/commands/all.md.new" "$TP/commands/all.md"
run bash "$L" check --strict --plugin-root "$TP"
t_assert_eq 1 "$RC" "strict fails on an uncited live id"
t_assert_contains "$OUT" "DRIFT-UNCITED plan.critique" "uncited id named"
run bash "$L" check --strict --files "$FX/good-command.md" --plugin-root "$TP"
t_assert_eq 0 "$RC" "--files disables the reverse check"
printf 'Unknown: build.bogus-id here.\n' >"$TP/commands/other.md"
run bash "$L" check --plugin-root "$TP"
t_assert_eq 1 "$RC" "whole-tree scan finds a violation"
run bash "$L" check --files "$FX/good-command.md" --plugin-root "$TP"
t_assert_eq 0 "$RC" "violation in an unlisted file is ignored"
rm -f "$TP/commands/other.md"
jq '.steps[0].assumption = ""' "$P/ladder/ladder.json" >"$TP/ladder/ladder.json"
run bash "$L" check --files "$FX/good-command.md" --plugin-root "$TP"
t_assert_eq 1 "$RC" "empty assumption fails"
t_assert_contains "$OUT" "DRIFT-NO-ASSUMPTION" "assumption label"
jq '.preflight_mode = "bogus"' "$P/ladder/ladder.json" >"$TP/ladder/ladder.json"
run bash "$L" check --files "$FX/good-command.md" --plugin-root "$TP"
t_assert_eq 1 "$RC" "bad preflight mode fails"
cp "$P/ladder/ladder.json" "$TP/ladder/ladder.json"
jq '(.steps[] | select(.id == "spec.design") | .skippable) = "no"' "$P/ladder/ladder.json" >"$TP/ladder/ladder.json"
run bash "$L" check --files "$FX/good-command.md" --plugin-root "$TP"
t_assert_eq 1 "$RC" "golden table mismatch fails"
t_assert_contains "$OUT" "DRIFT-LEGACY spec.design" "golden label"

# ---- audit
run bash "$L" audit --task-dir "$FX/audit-clean" --stage plan --plugin-root "$P"
t_assert_eq 0 "$RC" "clean ledger passes"
run bash "$L" audit --task-dir "$FX/audit-missing-step" --stage plan --plugin-root "$P"
t_assert_eq 1 "$RC" "missing record fails"
t_assert_contains "$OUT" "AUDIT-MISSING plan.critique" "missing id named"
run bash "$L" audit --task-dir "$FX/audit-never-skip" --stage plan --plugin-root "$FP"
t_assert_eq 1 "$RC" "skipped never-skip fails"
t_assert_contains "$OUT" "AUDIT-NEVER-SKIP plan.planner" "never-skip named"
run bash "$L" audit --task-dir "$FX/audit-legacy" --stage plan --plugin-root "$P"
t_assert_eq 0 "$RC" "legacy task passes"
t_assert_contains "$OUT" "AUDIT-NA" "legacy label"
run bash "$L" audit --task-dir "$FX/audit-no-steps-new" --stage plan --plugin-root "$FP"
t_assert_eq 1 "$RC" "counters without a ledger fails"
t_assert_contains "$OUT" "AUDIT-NO-LEDGER" "no-ledger label"
run bash "$L" audit --task-dir "$FX/audit-inplace-no-snapshots" --stage build --plugin-root "$FP" --capabilities "$CAPS"
t_assert_eq 1 "$RC" "in-place without a snapshot record fails"
t_assert_contains "$OUT" "AUDIT-MISSING build.snapshots" "snapshots named"
run bash "$L" audit --task-dir "$FX/audit-worktree-no-snapshots" --stage build --plugin-root "$FP" --capabilities "$CAPS"
t_assert_eq 0 "$RC" "worktree without a snapshot record passes"
t_assert_contains "$OUT" "AUDIT-NOT-APPLICABLE build.snapshots" "not-applicable line"
run bash "$L" audit --task-dir "$FX/audit-deferred-ok" --stage release --plugin-root "$FP" --capabilities "$CAPS"
t_assert_eq 0 "$RC" "deferred defer row passes"
run bash "$L" audit --task-dir "$FX/audit-bad-deferred" --stage release --plugin-root "$FP" --capabilities "$CAPS"
t_assert_eq 1 "$RC" "bad deferred fails"
t_assert_contains "$OUT" "AUDIT-BAD-DEFERRED release.uat" "skipped defer row named"
t_assert_contains "$OUT" "AUDIT-BAD-DEFERRED release.retro" "deferred yes row named"
run bash "$L" audit --task-dir "$FX/audit-cumulative-missing-research" --stage plan --plugin-root "$FP" --profile full
t_assert_eq 0 "$RC" "--stage audits that stage only"
run bash "$L" audit --task-dir "$FX/audit-cumulative-missing-research" --through plan --plugin-root "$FP" --profile full
t_assert_eq 1 "$RC" "--through audits earlier stages"
t_assert_contains "$OUT" "AUDIT-MISSING research.topic.stack" "earlier stage gap named"
run bash "$L" audit --task-dir "$FX/audit-cumulative-missing-research" --stage plan --plugin-root "$FP" --through plan
t_assert_eq 2 "$RC" "--stage and --through together is a usage error"

# empty reason and unknown applies_when key
mkdir -p "$work/noreason"
jq '.steps["release.uat"].reason = ""' "$FX/audit-deferred-ok/state.json" >"$work/noreason/state.json"
run bash "$L" audit --task-dir "$work/noreason" --stage release --plugin-root "$FP" --capabilities "$CAPS"
t_assert_eq 1 "$RC" "empty reason fails"
t_assert_contains "$OUT" "AUDIT-NO-REASON release.uat" "no-reason named"
mkdir -p "$work/badcond/ladder"
jq '(.steps[] | select(.id == "build.snapshots") | .applies_when) = {"bogus": 1}' "$FP/ladder/ladder.json" >"$work/badcond/ladder/ladder.json"
run bash "$L" audit --task-dir "$FX/audit-inplace-no-snapshots" --stage build --plugin-root "$work/badcond" --capabilities "$CAPS"
t_assert_eq 2 "$RC" "unknown applies_when key exits 2"
t_assert_contains "$OUT" "AUDIT-BAD-CONDITION build.snapshots" "bad condition named"

# ---- project profile
run bash "$L" resolve --profile project --plugin-root "$P"
t_assert_eq 0 "$RC" "resolve project profile exit"
t_assert_eq "prepare, research, spec, decompose, sweep, launch" "$(printf '%s' "$OUT" | jq -r '.profile_stages | join(", ")')" "project profile stages"
run bash "$L" resolve --profile bogus --plugin-root "$P"
t_assert_eq 2 "$RC" "unknown profile still exits 2"
run bash "$L" steps --stage spec --profile project --plugin-root "$P"
t_assert_contains "$OUT" "spec.requirements" "project spec stage has the topic steps"
t_assert_contains "$OUT" "spec.critic" "project spec stage has the critic"
t_assert_not_contains "$OUT" "spec.agile" "project spec stage has no agile step"
run bash "$L" steps --stage plan --profile project --plugin-root "$P"
t_assert_eq "" "$OUT" "project plan stage lists no step"
run bash "$L" steps --stage research --profile project --plugin-root "$P"
t_assert_not_contains "$OUT" "research.researcher" "project research stage has no light-only step"
t_assert_contains "$OUT" "research.topic.stack" "project research stage has the topics"
t_assert_eq "research.topic.sources
research.topic.resources
research.topic.planning-approach
research.topic.specialists
research.topic.stack
research.topic.testing
research.qa
research.critic
research.direction
research.direction.critic" "$OUT" "project research steps in order"
for prof in light full; do
  run bash "$L" steps --stage research --profile "$prof" --plugin-root "$P"
  t_assert_not_contains "$OUT" "research.direction" "$prof research stage has no direction step"
done
for sid in research.direction research.direction.critic; do
  run bash "$L" skip-check "$sid" --plugin-root "$P"
  t_assert_eq 4 "$RC" "skip of $sid refused"
  t_assert_contains "$OUT" "REFUSED $sid: skippable no" "refusal of $sid names the reason"
done
run bash "$L" steps --stage decompose --profile project --plugin-root "$P"
t_assert_eq "decompose.decomposer
decompose.lint
decompose.coverage
decompose.critic" "$OUT" "decompose steps in order"
run bash "$L" steps --stage sweep --profile project --plugin-root "$P"
t_assert_eq "sweep.questions
sweep.access
sweep.readiness" "$OUT" "sweep steps in order"
run bash "$L" steps --stage launch --profile project --plugin-root "$P"
t_assert_eq "launch.approve
launch.materialize
launch.line" "$OUT" "launch steps in order"
t_assert_eq 12 "$(jq '[.steps[] | select(.profiles == ["project"])] | length' "$P/ladder/ladder.json")" "twelve project-only steps"
t_assert_eq 0 "$(jq '[.steps[] | select(.profiles == ["project"] and ((.assumption // "") | length) == 0)] | length' "$P/ladder/ladder.json")" "every project step has an assumption"
t_assert_eq 0 "$(jq '[.steps[] | select((.id | test("^(plan|build|release)\\.")) and (.profiles | index("project")))] | length' "$P/ladder/ladder.json")" "no plan, build or release step in the project profile"
t_assert_eq 32 "$(grep -c . "$P/ladder/legacy-step-table.tsv")" "legacy table keeps 32 rows"
pt="$work/project-audit"
mkdir -p "$pt"
jq -n '{task_id: "ABC-001-fixture-task", status: "planning", isolation: "worktree", counters: {},
  steps: {"decompose.decomposer": {status: "done", stage: "decompose", at: "2026-01-01T00:00:00Z"},
          "decompose.lint": {status: "done", stage: "decompose", at: "2026-01-01T00:00:00Z"},
          "decompose.coverage": {status: "done", stage: "decompose", at: "2026-01-01T00:00:00Z"}}}' >"$pt/state.json"
run bash "$L" audit --task-dir "$pt" --stage decompose --profile project --plugin-root "$P"
t_assert_eq 1 "$RC" "project audit fails with an unrecorded step"
t_assert_contains "$OUT" "AUDIT-MISSING decompose.critic" "unrecorded project step named"
jq '.steps["decompose.critic"] = {status: "done", stage: "decompose", at: "2026-01-01T00:00:00Z"}' "$pt/state.json" >"$pt/state.new"
mv "$pt/state.new" "$pt/state.json"
run bash "$L" audit --task-dir "$pt" --stage decompose --profile project --plugin-root "$P"
t_assert_eq 0 "$RC" "project audit passes on a complete ledger"

# ---- the direction check: directly before the final verifier in both build profiles, never skipped
for prof in light full; do
  run bash "$L" steps --stage build --profile "$prof" --plugin-root "$P"
  t_assert_eq 0 "$RC" "$prof build steps exit"
  t_assert_contains "$OUT" "build.direction-check
build.final-verifier" "$prof build: direction check directly before the final verifier"
done
run bash "$L" skip-check build.direction-check --plugin-root "$P"
t_assert_eq 4 "$RC" "skip of build.direction-check refused"
t_assert_contains "$OUT" "REFUSED build.direction-check: never-skip step" "refusal of build.direction-check names the reason"
t_assert_eq no "$(jq -r '.steps[] | select(.id == "build.direction-check") | .skippable' "$P/ladder/ladder.json")" "build.direction-check is not skippable"

# ---- readme: idempotent, no legacy-retirement words
rd="$work/rd"
mkdir -p "$rd/ladder"
cp "$P/ladder/ladder.json" "$rd/ladder/"
run bash "$L" readme --plugin-root "$rd"
t_assert_eq 0 "$RC" "readme exit"
first="$(cat "$rd/ladder/README.md")"
run bash "$L" readme --plugin-root "$rd"
t_assert_eq "$first" "$(cat "$rd/ladder/README.md")" "readme idempotent"
t_assert_contains "$first" "generated" "readme header"
t_assert_contains "$first" "project" "readme lists the project profile"
t_assert_eq "$(cat "$P/ladder/README.md")" "$first" "regenerated readme equals the committed file"
w1=flow
v13="${w1}-init|agent-sandbox|IMPORT-REFRESH|${w1}-bundle"
if printf '%s\n' "$first" | grep -qE "$v13"; then
  t__fail "legacy-retirement word in the generated README"
else
  t__pass
fi

# ---- task classes
cls="$work/classes"
mkdir -p "$cls/ladder"
cp "$P/ladder/legacy-step-table.tsv" "$P/ladder/ladder.json" "$cls/ladder/"
never="$(jq -c '.never_skip.steps' "$P/ladder/ladder.json")"

holds() { # holds <jq filter> [jq options...]: the result of the filter on the class profile
  local filter="$1"
  shift
  printf '%s' "$profile" | jq -r "$@" "$filter"
}

# shellcheck disable=SC2016 # $id, $d and $never in the filters are jq variables
for name in fix change feature; do
  run bash "$L" class "$name" --plugin-root "$P"
  t_assert_eq 0 "$RC" "class $name exit"
  profile="$OUT"
  t_assert_eq "$name" "$(holds '.class')" "class $name names itself"
  for sid in research.topic.stack research.topic.testing; do
    t_assert_eq true "$(holds '.research | has($id)' --arg id "$sid")" "class $name researches $sid"
  done
  for sid in spec.requirements spec.testing spec.architecture; do
    t_assert_eq true "$(holds '.spec | index($id) != null' --arg id "$sid")" "class $name writes $sid"
  done
  t_assert_eq true "$(holds '.research | length > 0 and all(.[]; . == "light" or . == "standard" or . == "deep")')" \
    "class $name depth words"
  for sid in research.critic spec.critic plan.critique build.critic release.critic; do
    t_assert_eq true "$(holds '.critic_gates | index($id) != null' --arg id "$sid")" "class $name keeps the gate $sid"
  done
  for sid in build.final-verifier build.verify-each-wave; do
    t_assert_eq true "$(holds '.verification | index($id) != null' --arg id "$sid")" "class $name keeps $sid"
  done
  for sid in build.direction-check release.direction-promote; do
    t_assert_eq true "$(holds '.aspect_checks | index($id) != null' --arg id "$sid")" "class $name keeps $sid"
  done
  t_assert_eq 0 "$(holds '[.drop[] | select(. as $d | $never | index($d))] | length' --argjson never "$never")" \
    "class $name drops no never-skip step"
  t_assert_eq true "$(holds '.spec | (index("spec.lint-rules") == null) or (index("spec.code-style") != null)')" \
    "class $name writes the code style with the lint rules"
  for sid in $(holds '.drop[]'); do
    run bash "$L" skip-check "$sid" --plugin-root "$P"
    t_assert_eq 0 "$RC" "class $name: skip-check accepts the dropped $sid"
  done
done

run bash "$L" class bogus --plugin-root "$P"
t_assert_eq 2 "$RC" "unknown class exit"
t_assert_contains "$OUT" "unknown class bogus" "unknown class named"
run bash "$L" class --plugin-root "$P"
t_assert_eq 2 "$RC" "class without a name exit"
t_assert_contains "$OUT" "usage: class <name>" "class without a name usage"

plant() { # plant [jq options...] <jq filter>: writes the scratch ladder anew from the real one
  jq "$@" "$P/ladder/ladder.json" >"$cls/ladder/ladder.json"
}

class_refused() { # class_refused <finding line>: check and class both refuse the scratch ladder
  run bash "$L" check --files "$FX/good-command.md" --plugin-root "$cls"
  t_assert_eq 1 "$RC" "$1: check exit"
  t_assert_contains "$OUT" "$1" "$1: check line"
  run bash "$L" class fix --plugin-root "$cls"
  t_assert_eq 2 "$RC" "$1: class exit"
  t_assert_contains "$OUT" "$1" "$1: class line"
}

run bash "$L" check --files "$FX/good-command.md" --plugin-root "$cls"
t_assert_eq 0 "$RC" "unplanted class data passes the check"

plant '.classes.fix.drop += ["spec.testing"]'
class_refused "DRIFT-CLASS fix spec.testing: never-skip step"
run bash "$L" class fix --plugin-root "$cls"
t_assert_contains "$OUT" "DRIFT-CLASS fix spec.testing: both run and dropped" "a run and dropped never-skip block"

# one dropped id per protected kind, then an id that is no step and a retired one: <id>|<reason>
# shellcheck disable=SC2016 # $id in the filter is a jq variable
while IFS='|' read -r sid reason; do
  plant --arg id "$sid" '.classes.fix.drop += [$id]'
  class_refused "DRIFT-CLASS fix $sid: $reason"
done <<'KINDS'
research.critic|critic gate
build.verify-each-wave|verification
release.direction-promote|aspect check
research.researcher|never-skip step
build.pre-verify|not a research topic or spec block
not.a.step|unknown step
init.harness|retired step
KINDS

plant 'del(.classes.fix.research["research.topic.stack"])'
class_refused "DRIFT-CLASS fix research.topic.stack: never-skip step"
plant '.classes.fix.drop -= ["research.topic.sources"]'
class_refused "DRIFT-CLASS fix research.topic.sources: neither run nor dropped"
plant '.classes.fix.research["research.topic.stack"] = "max"'
class_refused "DRIFT-CLASS fix research.topic.stack: depth must be one of light, standard, deep"
plant '.classes.fix.research["build.pre-verify"] = "light"'
class_refused "DRIFT-CLASS fix build.pre-verify: not a research topic step"
plant '.classes.fix.spec += ["spec.agile"]'
class_refused "DRIFT-CLASS fix spec.agile: not a spec block step"
plant '.classes.fix.spec += ["spec.design"]'
class_refused "DRIFT-CLASS fix spec.design: both run and dropped"
plant 'del(.classes.fix.drop)'
class_refused "DRIFT-CLASS fix: keys must be research (object), spec (list) and drop (list)"
plant 'del(.classes)'
class_refused "DRIFT-CLASS classes: missing or not an object"
plant 'del(.classes.change)'
class_refused "DRIFT-CLASS change: missing class"
plant '.classes.bugfix = .classes.fix'
class_refused "DRIFT-CLASS bugfix: unknown class"

t_assert_contains "$first" "## Task classes" "readme has the task class section"
for name in fix change feature; do
  # shellcheck disable=SC2016 # literal Markdown
  printf -v row '| `%s` |' "$name"
  t_assert_contains "$first" "$row" "readme row of class $name"
done

t_summary
