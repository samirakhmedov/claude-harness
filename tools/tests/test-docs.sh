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
# shellcheck disable=SC1091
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

# ---- thirteen topics
n="$(find "$D/topics" -name '*.md' | wc -l | tr -d ' ')"
t_assert_eq 13 "$n" "topic count"

# ---- stream-log and research-lint contract documents
RL="$D/run-logs.md"
RS="$D/research-lint.md"
code_dir="$repo_root/plugins/harness"

t_assert_exit 0 test -f "$RL"
t_assert_exit 0 test -f "$RS"
rl_lines="$(wc -l <"$RL" | tr -d ' ')"
rs_lines="$(wc -l <"$RS" | tr -d ' ')"
if [ "$rl_lines" -le 90 ]; then t_assert_eq ok ok "run-logs <= 90 lines"; else t_assert_eq "<=90" "$rl_lines" "run-logs line cap"; fi
if [ "$rs_lines" -le 90 ]; then t_assert_eq ok ok "research-lint <= 90 lines"; else t_assert_eq "<=90" "$rs_lines" "research-lint line cap"; fi

# run-logs.md binds: compressed stream file name, the zstd-absent DEFERRED line, the doctor
# check name and the retention statement
t_assert_exit 0 grep -qF -- 'stdout.jsonl.zst' "$RL"
t_assert_exit 0 grep -qF -- 'DEFERRED (tool-absent:zstd)' "$RL"
t_assert_exit 0 grep -qF -- 'stream-logs' "$RL"
t_assert_exit 0 grep -qF -- 'no automatic deletion' "$RL"

# research-lint.md binds: the web-log flag, the manifest path, the owner-consent DEFERRED line,
# the steering-report heading and the stated gap (no URL or query check)
t_assert_exit 0 grep -qF -- '--web-log' "$RS"
t_assert_exit 0 grep -qF -- 'research/raw/<name>/MANIFEST' "$RS"
t_assert_exit 0 grep -qF -- 'owner-consent' "$RS"
t_assert_exit 0 grep -qF -- 'DEFERRED (owner-consent)' "$RS"
t_assert_exit 0 grep -qF -- 'Pages that tried to steer the agent' "$RS"
t_assert_exit 0 grep -qi -- 'no URL' "$RS"
t_assert_exit 0 grep -qF -- 'no URL or query check' "$RS"

# drift cross-checks: the strings the documents describe still exist in the code
t_assert_exit 0 grep -qF -- 'DEFERRED (tool-absent:zstd)' "$code_dir/lib/run-common.sh"
t_assert_exit 0 grep -qF -- '<base>.<NNN>.stdout.jsonl' "$code_dir/lib/run-common.sh"
t_assert_exit 0 grep -qF -- 'stream-logs' "$code_dir/bin/harness-doctor"
t_assert_exit 0 grep -qF -- 'DEFERRED (owner-consent): ' "$code_dir/bin/harness-verify"
t_assert_exit 0 grep -qF -- 'Pages that tried to steer the agent' "$code_dir/bin/harness-verify"

# every RSL code the verifier emits is named in research-lint.md
codes="$(grep -o '"RSL-[A-Z-]*"' "$code_dir/bin/harness-verify" | tr -d '"' | sort -u)"
ncodes="$(printf '%s\n' "$codes" | grep -c . || true)"
if [ "$ncodes" -ge 12 ]; then t_assert_eq ok ok "RSL code count >= 12"; else t_assert_eq ">=12" "$ncodes" "RSL code count"; fi
for c in $codes; do
  t_assert_exit 0 grep -qF -- "$c" "$RS"
done

# negative cases: removing one contract string from a scratch copy makes the check fail
neg="$(t_tmpdir)"
grep -vF 'owner-consent' "$RS" >"$neg/research-lint.md" || true
grep -vF 'stdout.jsonl.zst' "$RL" >"$neg/run-logs.md" || true
t_assert_exit 1 grep -qF -- 'owner-consent' "$neg/research-lint.md"
t_assert_exit 1 grep -qF -- 'stdout.jsonl.zst' "$neg/run-logs.md"
grep -vF 'no URL or query check' "$RS" >"$neg/research-lint-nogap.md" || true
t_assert_exit 1 grep -qF -- 'no URL or query check' "$neg/research-lint-nogap.md"
grep -vF 'RSL-UNVERIFIED' "$RS" >"$neg/research-lint-nocode.md" || true
t_assert_exit 1 grep -qF -- 'RSL-UNVERIFIED' "$neg/research-lint-nocode.md"

t_summary
