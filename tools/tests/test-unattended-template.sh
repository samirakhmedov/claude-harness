#!/usr/bin/env bash
# Pins the unattended settings template and the session tools of the unattended allowlist; data files only, jq and grep.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"

T="$root/plugins/harness/docs/templates"
S="$T/unattended-settings.json"
A="$T/unattended-allowlist.json"
D="$T/deny-list.json"
work="$(t_tmpdir)"
mkdir -p "$work/home" "$work/harness-home"
export HOME="$work/home" HARNESS_HOME="$work/harness-home"

# plant <jq filter> <name>: write a mutated copy of the settings template into the scratch directory.
plant() { jq "$1" "$S" >"$work/$2"; }

# ---- parse and shape
t_assert_exit 0 jq empty "$S"
t_assert_exit 0 jq empty "$A"
t_assert_exit 0 jq empty "$D"
t_assert_eq '["hooks","permissions","sandbox"]' "$(jq -c 'keys' "$S")" "settings top-level keys"
t_assert_eq '["SessionStart","StopFailure"]' "$(jq -c '.hooks | keys' "$S")" "hooks keys"
t_assert_eq '["allowUnsandboxedCommands","autoAllowBashIfSandboxed","enabled","failIfUnavailable","filesystem","network"]' \
  "$(jq -c '.sandbox | keys' "$S")" "sandbox keys"
t_assert_eq '["allowRead","allowWrite","denyRead"]' "$(jq -c '.sandbox.filesystem | keys' "$S")" "sandbox filesystem keys"
t_assert_eq '["allowedDomains","strictAllowlist"]' "$(jq -c '.sandbox.network | keys' "$S")" "sandbox network keys"
t_assert_eq '["allow","blockReadsOutsideWorkingDirectories","blockWritesOutsideWorkingDirectories","deny"]' \
  "$(jq -c '.permissions | keys' "$S")" "permissions keys"
t_assert_exit 0 jq -e '[.. | objects | keys[] | select(startswith("_"))] | length == 0' "$S"

# ---- sandbox switches
sandbox_ok='.sandbox.enabled and .sandbox.failIfUnavailable and .sandbox.autoAllowBashIfSandboxed and (.sandbox.allowUnsandboxedCommands == false) and .sandbox.network.strictAllowlist'
t_assert_exit 0 jq -e "$sandbox_ok" "$S"
plant '.sandbox.enabled = false' planted-disabled.json
plant 'del(.sandbox.failIfUnavailable)' planted-no-fail.json
plant 'del(.sandbox.autoAllowBashIfSandboxed)' planted-no-auto.json
plant '.sandbox.allowUnsandboxedCommands = true' planted-unsandboxed.json
plant '.sandbox.network.strictAllowlist = false' planted-lax-network.json
t_assert_exit 1 jq -e "$sandbox_ok" "$work/planted-disabled.json"
t_assert_exit 1 jq -e "$sandbox_ok" "$work/planted-no-fail.json"
t_assert_exit 1 jq -e "$sandbox_ok" "$work/planted-no-auto.json"
t_assert_exit 1 jq -e "$sandbox_ok" "$work/planted-unsandboxed.json"
t_assert_exit 1 jq -e "$sandbox_ok" "$work/planted-lax-network.json"

# ---- network and write roots
domains_empty='.sandbox.network.allowedDomains == []'
t_assert_exit 0 jq -e "$domains_empty" "$S"
plant '.sandbox.network.allowedDomains += ["example.org"]' planted-host.json
t_assert_exit 1 jq -e "$domains_empty" "$work/planted-host.json"
t_assert_exit 0 jq -e '.sandbox.filesystem.allowWrite == ["./"]' "$S"
t_assert_exit 0 jq -e 'all(.sandbox.filesystem.allowWrite[]; contains("HARNESS_HOME") | not)' "$S"
plant '.sandbox.filesystem.allowWrite += ["HARNESS_HOME"]' planted-write-root.json
t_assert_exit 1 jq -e '.sandbox.filesystem.allowWrite == ["./"]' "$work/planted-write-root.json"

# ---- read roots: only the tool directories the capability fingerprint resolves
reads_ok='.sandbox.filesystem.allowRead == ["~/.local/bin","~/.local/share/claude","~/.nvm/versions"]'
t_assert_exit 0 jq -e "$reads_ok" "$S"
plant '.sandbox.filesystem.allowRead += ["~"]' planted-read-home.json
plant 'del(.sandbox.filesystem.allowRead)' planted-read-none.json
t_assert_exit 1 jq -e "$reads_ok" "$work/planted-read-home.json"
t_assert_exit 1 jq -e "$reads_ok" "$work/planted-read-none.json"

# ---- Read rules derived from deny-list.json (never a copied list)
# shellcheck disable=SC2016 # jq variables, not shell expansions
rules_pre='($d[0].permissions.deny | map(select(startswith("Read(")))) as $r | '
# shellcheck disable=SC2016 # jq variables, not shell expansions
rules_some="$rules_pre"'($r | length) > 0'
# shellcheck disable=SC2016 # jq variables, not shell expansions
rules_deny="$rules_pre"'.permissions.deny == $r'
# shellcheck disable=SC2016 # jq variables, not shell expansions
rules_denyread="$rules_pre"'.sandbox.filesystem.denyRead == ($r | map(.[5:-1]))'
t_assert_exit 0 jq -e --slurpfile d "$D" "$rules_some" "$S"
t_assert_exit 0 jq -e --slurpfile d "$D" "$rules_deny" "$S"
t_assert_exit 0 jq -e --slurpfile d "$D" "$rules_denyread" "$S"
plant 'del(.sandbox.filesystem.denyRead[0])' planted-denyread-drop.json
plant 'del(.permissions.deny[0])' planted-deny-drop.json
plant '.permissions.deny += ["Bash(git push --force:*)"]' planted-deny-leak.json
t_assert_exit 1 jq -e --slurpfile d "$D" "$rules_denyread" "$work/planted-denyread-drop.json"
t_assert_exit 1 jq -e --slurpfile d "$D" "$rules_deny" "$work/planted-deny-drop.json"
t_assert_exit 1 jq -e --slurpfile d "$D" "$rules_deny" "$work/planted-deny-leak.json"

# ---- allow rules
allow_ok='(.permissions.allow | index("Read") and index("Edit") and index("Write")) and .permissions.blockReadsOutsideWorkingDirectories == true and .permissions.blockWritesOutsideWorkingDirectories == true'
no_web='[.. | strings | select(test("^Web(Search|Fetch)"))] | length == 0'
t_assert_exit 0 jq -e "$allow_ok" "$S"
t_assert_exit 0 jq -e "$no_web" "$S"
plant '.permissions.allow -= ["Edit"]' planted-no-edit.json
plant '.permissions.blockReadsOutsideWorkingDirectories = false' planted-reads-open.json
plant '.permissions.blockWritesOutsideWorkingDirectories = false' planted-writes-open.json
plant '.permissions.allow += ["WebFetch"]' planted-web-fetch.json
plant '.permissions.allow += ["WebSearch"]' planted-web-search.json
t_assert_exit 1 jq -e "$allow_ok" "$work/planted-no-edit.json"
t_assert_exit 1 jq -e "$allow_ok" "$work/planted-reads-open.json"
t_assert_exit 1 jq -e "$allow_ok" "$work/planted-writes-open.json"
t_assert_exit 1 jq -e "$no_web" "$work/planted-web-fetch.json"
t_assert_exit 1 jq -e "$no_web" "$work/planted-web-search.json"
t_assert_exit 0 jq -e '.permissions.allow == ["Read","Edit","Write","Bash","Agent","Skill","TodoWrite"]' "$S"
t_assert_exit 0 jq -e 'all(.permissions.allow[]; startswith("Bash(") | not)' "$S"

# every command is allowed only because every command stays in the sandbox
bash_boxed='(.permissions.allow | index("Bash") | not) or (.sandbox.enabled and .sandbox.failIfUnavailable and (.sandbox.allowUnsandboxedCommands == false) and ((.sandbox.excludedCommands // []) == []))'
t_assert_exit 0 jq -e "$bash_boxed" "$S"
plant '.sandbox.excludedCommands = ["git *"]' planted-excluded.json
for f in planted-disabled planted-no-fail planted-unsandboxed planted-excluded; do
  t_assert_exit 1 jq -e "$bash_boxed" "$work/$f.json"
done

# ---- web rules and the allowlist
t_assert_exit 1 grep -n 'WebFetch(domain:\*)' "$S" "$A"
printf '%s\n' '{"permissions":{"allow":["WebFetch(domain:*)"]}}' >"$work/planted-web.json"
t_assert_exit 0 grep -n 'WebFetch(domain:\*)' "$work/planted-web.json"
t_assert_exit 0 jq -e '.schema == 1' "$A"
t_assert_exit 0 jq -e '.gates == []' "$A"
t_assert_exit 0 jq -e '.core[0:6] == ["Read","Edit","Write","Glob","Grep","Bash(harness-state:*)"]' "$A"
t_assert_exit 0 jq -e '(.core | length) == (.core | unique | length)' "$A"
t_assert_exit 0 jq -e 'all(.core[], .deny[]; test("[,\n]") | not)' "$A"
session='["Agent","Skill","TodoWrite"]'
t_assert_eq "$session" "$(jq -c '.core[-3:]' "$A")" "allowlist ends with the session tools"
t_assert_eq "$session" "$(jq -c '.permissions.allow[-3:]' "$S")" "settings allow ends with the session tools"
t_assert_eq "$(jq -c '.core[-3:]' "$A")" "$(jq -c '.permissions.allow[-3:]' "$S")" "session tools agree between allowlist and settings"

t_summary
