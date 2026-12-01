#!/usr/bin/env bash
# Tests for the seven flow agents (fl-*) shipped in the core plugin: lint-clean, model tiers,
# output contracts kept, and the retired inputs and concepts absent. Banned literals are spelled
# in bracket form or assembled from fragments so this file never contains them.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

cd "$root"
agents_lint="tools/check-agents.sh"
dir="plugins/harness/agents"
names="fl-scoper fl-topic fl-spec fl-linter fl-release fl-critic fl-decomposer"

list=""
for a in $names; do
  t_assert_eq yes "$([ -s "$dir/$a.md" ] && echo yes || echo no)" "agent file $a exists"
  list="$list $dir/$a.md"
done

# ---- lint-clean
rc=0
bash "$agents_lint" $list >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "seven flow agents are lint-clean"

# ---- models (conventions section 13)
model_of() { sed -n 's/^model: *//p' "$dir/$1.md" | head -n 1; }
t_assert_eq sonnet "$(model_of fl-scoper)" "fl-scoper model"
t_assert_eq sonnet "$(model_of fl-topic)" "fl-topic model"
t_assert_eq sonnet "$(model_of fl-spec)" "fl-spec model"
t_assert_eq sonnet "$(model_of fl-release)" "fl-release model"
t_assert_eq haiku "$(model_of fl-linter)" "fl-linter model"
t_assert_eq opus "$(model_of fl-critic)" "fl-critic model"
t_assert_eq opus "$(model_of fl-decomposer)" "fl-decomposer model"

# ---- output contracts kept
t_assert_contains "$(cat "$dir/fl-topic.md")" '`blocking`' "fl-topic returns blocking flag"
for f in label links pros cons facts; do
  t_assert_contains "$(cat "$dir/fl-topic.md")" "\`$f\`" "fl-topic option field $f"
  t_assert_contains "$(cat "$dir/fl-spec.md")" "\`$f\`" "fl-spec option field $f"
  t_assert_contains "$(cat "$dir/fl-scoper.md")" "\`$f\`" "fl-scoper option field $f"
  t_assert_contains "$(cat "$dir/fl-decomposer.md")" "\`$f\`" "fl-decomposer option field $f"
done
t_assert_contains "$(cat "$dir/fl-critic.md")" 'critique/<stage>.md' "fl-critic output path"
t_assert_contains "$(cat "$dir/fl-critic.md")" 'Verdict: PASS' "fl-critic verdict format"
t_assert_contains "$(cat "$dir/fl-linter.md")" 'rule_id' "fl-linter rule_id field"
t_assert_contains "$(cat "$dir/fl-linter.md")" 'linter skipped: no rules file' "fl-linter skipped behaviour"
t_assert_contains "$(cat "$dir/fl-release.md")" 'PASS-WITH-DEFERRED' "fl-release verdict vocabulary"
t_assert_contains "$(cat "$dir/fl-release.md")" 'harness-lease' "fl-release evidence through the testing plugin"
t_assert_contains "$(cat "$dir/fl-scoper.md")" 'makes no network request' "fl-scoper stays offline"
t_assert_contains "$(cat "$dir/fl-decomposer.md")" 'plan/decomposition.json' "fl-decomposer output json path"
t_assert_contains "$(cat "$dir/fl-decomposer.md")" 'plan/decomposition.md' "fl-decomposer output view path"
for r in schema id-format dup-id bad-type bad-lane unknown-module module-cycle unknown-dep self-dep cycle overlap-unordered empty-acceptance bad-size too-large bad-area bad-need bad-spec-ref max-cards decision-ref; do
  t_assert_contains "$(cat "$dir/fl-decomposer.md")" "\`$r\`" "fl-decomposer lint rule id $r"
done
rc=0
bash "$agents_lint" "$dir/fl-decomposer.md" >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "fl-decomposer is lint-clean"

# ---- dropped inputs and retired concepts are absent
absent() { # label file extended-regex
  local hits
  hits="$(grep -nE -- "$3" "$2" || true)"
  t_assert_eq "" "$hits" "$1"
}
absent "fl-topic has no location input" "$dir/fl-topic.md" '`location`'
absent "fl-critic has no init stage" "$dir/fl-critic.md" '`init`'
absent "fl-critic stage list is research|spec|build|release" "$dir/fl-critic.md" 'init, research'
for a in $names; do
  absent "$a: no retired command names" "$dir/$a.md" '[f]low-init|[a]gent-sandbox|IMPORT-[R]EFRESH|[f]low-bundle|[f]low-research|[f]low-spec|[f]low-build|[f]low-release'
  absent "$a: no owner/sandbox split" "$dir/$a.md" 'deferred to [s]andbox|inside the [s]bx|agent [s]andbox'
  absent "$a: no device-bridge screenshot command" "$dir/$a.md" 'a[d]b +(-s [^ ]+ +)?exec-out|screen[c]ap'
  absent "$a: no restart wording" "$dir/$a.md" 'restart Claude'
  absent "$a: no research-harness topic" "$dir/$a.md" 'research-[h]arness'
done

# ---- plugin-root paths replace canon paths
t_assert_contains "$(cat "$dir/fl-scoper.md")" '${CLAUDE_PLUGIN_ROOT}/docs/topics/' "fl-scoper topic path"
t_assert_contains "$(cat "$dir/fl-topic.md")" '${CLAUDE_PLUGIN_ROOT}/docs/topics/' "fl-topic topic path"
t_assert_contains "$(cat "$dir/fl-release.md")" '${CLAUDE_PLUGIN_ROOT}/docs/templates/uat-checklist.md' "fl-release template path"

# ---- mutant: a seeded retired path is caught by the lint
d="$(t_tmpdir)"
printf -- '---\nname: m1\ndescription: x\n---\nread %s%s/docs here\n' "." "agents" >"$d/m1.md"
rc=0
res="$(bash "$agents_lint" "$d/m1.md" 2>&1)" || rc=$?
t_assert_eq 1 "$rc" "seeded canon path exit code"
t_assert_contains "$res" "[canon-dir]"

t_summary
