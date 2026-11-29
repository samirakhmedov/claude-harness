#!/usr/bin/env bash
# Tests for the ported plugin documents (plugins/harness/docs): line caps, retired wording,
# required handoff fields and the flow-config contract keys. Banned literals are spelled in
# bracket form so that this file never matches the repository-wide scans.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

D="$repo_root/plugins/harness/docs"

# ---- line caps
conv_lines="$(wc -l <"$D/conventions.md" | tr -d ' ')"
flow_lines="$(wc -l <"$D/flow.md" | tr -d ' ')"
if [ "$conv_lines" -le 300 ]; then t_assert_eq ok ok "conventions <= 300 lines"; else t_assert_eq "<=300" "$conv_lines" "conventions line cap"; fi
if [ "$flow_lines" -le 60 ]; then t_assert_eq ok ok "flow <= 60 lines"; else t_assert_eq "<=60" "$flow_lines" "flow line cap"; fi

# ---- first line of conventions states the contracts-only rule
t_assert_contains "$(sed -n 3p "$D/conventions.md")" "Contracts only; step order is" "conventions contracts-only statement"

# ---- forbidden words, all ported docs except needs-delta.md and migration.md (exact file names)
words='[f]low-init|IMPORT-[R]EFRESH|[a]gent-sandbox|[f]low-bundle|bundle[s]/|\.agent[s]/|restart Claude i[n]|serial-ru[n]'
scan_retired() {
  grep -rnE "$words" "$1" --exclude=needs-delta.md --exclude=migration.md || true
}
hits="$(scan_retired "$D")"
t_assert_eq "" "$hits" "retired wording in ported docs"

# the exclusion is narrow: a retired word in any other file name is still found
scratch="$(t_tmpdir)"
printf 'see %s for details\n' "flow-""init" >"$scratch/conventions.md"
printf 'see %s for details\n' "flow-""init" >"$scratch/migration.md"
printf 'see %s for details\n' "flow-""init" >"$scratch/needs-delta.md"
hits="$(scan_retired "$scratch")"
t_assert_contains "$hits" "conventions.md" "retired word in a non-exempt doc is still found"
t_assert_not_contains "$hits" "migration.md" "migration.md is exempt"
t_assert_not_contains "$hits" "needs-delta.md" "needs-delta.md is exempt"

# ---- absolute paths, task-id markers and the sandbox marker
hits="$(grep -rnE '/U[s]ers/|/h[o]me/[a-z]' "$D" "$here/test-docs.sh" || true)"
t_assert_eq "" "$hits" "absolute path in docs"
hits="$(grep -rnE 'PE[R]S-[0-9]{3}' "$D" "$here/test-docs.sh" || true)"
t_assert_eq "" "$hits" "task-id marker in docs"
hits="$(grep -rn 'IS_SAND[B]OX' "$D" || true)"
t_assert_eq "" "$hits" "profile marker in docs"

# ---- the step table lives in ladder.json, not in conventions
hits="$(grep -nE '^\| `(init|research|spec|plan|build|release)\.' "$D/conventions.md" || true)"
t_assert_eq "" "$hits" "step table in conventions"

# ---- DEFERRED line format is defined in conventions
t_assert_exit 0 grep -q -- 'DEFERRED (<class>' "$D/conventions.md"

# ---- build rubric spells its absolute-path scan in bracket form
t_assert_exit 0 grep -qF -- '/U[s]ers/' "$D/rubrics/build.md"

# ---- handoff template carries the session facts
for field in profile measured_utc plugin_version session_model host_id; do
  t_assert_exit 0 grep -q -- "$field" "$D/templates/handoff.md"
done

# ---- needs-delta template: profile-conditional owner action
t_assert_exit 0 grep -q -- 'owner action' "$D/templates/needs-delta.md"
t_assert_exit 0 grep -qF -- 'sbx policy allow network <host>' "$D/templates/needs-delta.md"

# ---- flow-config contract keys
keys="$(jq -c 'keys | sort' "$D/templates/flow-config.json")"
t_assert_eq '["allow_high_risk","critic_cap","max_parallel","mode","skip","uat","unattended","usage_limit_max_wait_hours"]' "$keys" "flow-config keys"
t_assert_eq "2" "$(jq -r '.critic_cap' "$D/templates/flow-config.json")" "critic_cap default"
t_assert_eq "2" "$(jq -r '.max_parallel' "$D/templates/flow-config.json")" "max_parallel default"
t_assert_exit 0 jq empty "$D/templates/unattended-settings.json"

# ---- twelve topics
n="$(ls "$D"/topics/*.md | wc -l | tr -d ' ')"
t_assert_eq 12 "$n" "topic count"

t_summary
