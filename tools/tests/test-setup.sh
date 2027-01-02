#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-setup. Every scenario uses its own fake HOME and project
# directory under a scratch root, and a fake PATH prefix (git, docker, claude, curl, ssh stand-ins).
# Install tests use stub item definitions whose commands only append to a log file: no real brew,
# pipx, npm or rustup command ever runs, and the real home directory is never read or written.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"

SETUP="$root/plugins/harness/bin/harness-setup"
DOCTOR="$root/plugins/harness/bin/harness-doctor"
PLUGIN="$root/plugins/harness"
BASH_BIN="${BASH:-bash}"

work="$(t_tmpdir)"
fakebin="$work/fakebin"
mkdir -p "$fakebin"

mkfake() { # name body
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$fakebin/$1"
  chmod +x "$fakebin/$1"
}
# shellcheck disable=SC2016 # fixture text is meant literal
mkfake docker 'case "${1:-}" in --version) echo "Docker version 27.0.1, build fake" ;; info) exit 1 ;; *) exit 0 ;; esac'
# shellcheck disable=SC2016 # fixture text is meant literal
mkfake claude 'echo "${FAKE_CLAUDE_VERSION:-2.1.322} (Claude Code)"'
mkfake curl 'exit 0'
mkfake ssh 'echo "Hi user! You have successfully authenticated, but GitHub does not provide shell access." >&2; exit 1'
# shellcheck disable=SC2016 # fixture text is meant literal
mkfake git 'if [ "${1:-}" = ls-remote ]; then echo "ls-remote $*" >>"${FAKE_GIT_LOG:-/dev/null}"; echo "SECRET-LOOKING-OUTPUT abc123"; echo "SECRET-ERR" >&2; exit "${FAKE_GIT_RC:-0}"; fi; PATH="${PATH#*:}" exec git "$@"'

cnt() { wc -l <"$1" | tr -d ' '; }

n=0
# newenv: fresh fake HOME and project for one scenario; sets H (home) and P (project).
newenv() {
  n=$((n + 1))
  H="$work/s$n/home"
  P="$work/s$n/proj"
  mkdir -p "$H" "$P"
}

# hs <args...>: runs harness-setup in a clean harness environment with the fake HOME and PATH.
# The free-space hook is pinned to a healthy value so no case depends on the host disk.
hs() {
  env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_HOME -u HARNESS_PROFILE -u CLAUDE_PLUGIN_DATA \
    -u HARNESS_DRIVER_DIRS -u HARNESS_FAKE_NOW -u HARNESS_FAKE_UNAME_S -u HARNESS_MIN_CLAUDE -u ASSUME_YES \
    HOME="$H" PATH="$fakebin:$PATH" HARNESS_FAKE_FREE_BYTES=100000000000 "$BASH_BIN" "$SETUP" "$@"
}
# hsx VAR=val ... -- <args...>: the same with extra environment assignments.
hsx() {
  local envs=()
  while [ "$1" != "--" ]; do
    envs[${#envs[@]}]="$1"
    shift
  done
  shift
  env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_HOME -u HARNESS_PROFILE -u CLAUDE_PLUGIN_DATA \
    -u HARNESS_DRIVER_DIRS -u HARNESS_FAKE_NOW -u ASSUME_YES \
    HOME="$H" PATH="$fakebin:$PATH" HARNESS_FAKE_FREE_BYTES=100000000000 "${envs[@]}" "$BASH_BIN" "$SETUP" "$@"
}

# ---- usage errors
newenv
t_assert_exit 2 hs
t_assert_exit 2 hs nosuchsub
t_assert_exit 2 hs settings-apply --project-root "$P"
t_assert_exit 2 hs bootstrap
t_assert_exit 2 hs bootstrap --project-root "$H"
t_assert_exit 0 hs --help

# ---- bootstrap: idempotent, records created paths
newenv
hs bootstrap --project-root "$P" >/dev/null
# Decision basis (owner answers Q-R2 and Q-R2a, hard rule 9): the default data directory moved from
# the old default to the XDG state directory, so the data dir is now $H/.local/state/harness.
# The recorded-path count rose from 4 to 5 because bootstrap now creates .local, .local/state and
# .local/state/harness (plus .tasks and .tasks/_harness). The pre-existing-directory scenario below
# now pre-creates .local/state instead.
t_assert_eq "yes" "$([ -d "$H/.local/state/harness" ] && echo yes || echo no)" "data dir created"
t_assert_eq "yes" "$([ -d "$P/.tasks/_harness" ] && echo yes || echo no)" "project dir created"
s1="$(cat "$H/.local/state/harness/setup-state.json")"
l1="$(find "$H" "$P" | sort)"
hs bootstrap --project-root "$P" >/dev/null
s2="$(cat "$H/.local/state/harness/setup-state.json")"
l2="$(find "$H" "$P" | sort)"
t_assert_eq "$s1" "$s2" "second bootstrap leaves the state unchanged"
t_assert_eq "$l1" "$l2" "second bootstrap creates nothing"
t_assert_eq "5" "$(jq '.created | length' "$H/.local/state/harness/setup-state.json")" "five recorded paths"

# ---- teardown removes only recorded paths
printf 'keep\n' >"$P/.tasks/keep.txt"
printf 'keep\n' >"$H/.local/state/harness/other.txt"
hs teardown --project-root "$P" >/dev/null
t_assert_eq "no" "$([ -d "$P/.tasks/_harness" ] && echo yes || echo no)" "recorded project dir removed"
t_assert_eq "yes" "$([ -f "$P/.tasks/keep.txt" ] && echo yes || echo no)" "unrecorded file kept"
t_assert_eq "yes" "$([ -d "$P/.tasks" ] && echo yes || echo no)" "non-empty .tasks kept"
t_assert_eq "yes" "$([ -f "$H/.local/state/harness/other.txt" ] && echo yes || echo no)" "unrecorded data file kept"
t_assert_eq "no" "$([ -f "$H/.local/state/harness/setup-state.json" ] && echo yes || echo no)" "state removed"

# pre-existing directories are never recorded, so they survive teardown
newenv
mkdir -p "$P/.tasks" "$H/.local/state"
hs bootstrap --project-root "$P" >/dev/null
hs teardown --project-root "$P" >/dev/null
t_assert_eq "yes" "$([ -d "$P/.tasks" ] && echo yes || echo no)" "pre-existing .tasks survives"
t_assert_eq "yes" "$([ -d "$H/.local/state" ] && echo yes || echo no)" "pre-existing .local/state survives"
t_assert_eq "no" "$([ -d "$H/.local/state/harness" ] && echo yes || echo no)" "created data dir removed"
t_assert_exit 0 hs teardown --project-root "$P"

# ---- settings-diff writes nothing; settings-apply honours "n" and consent
newenv
mkdir -p "$H/.claude"
cat >"$H/.claude/settings.json" <<'EOF'
{
  "permissions": {"deny": ["Read(**/.env)", "Bash(my custom rule:*)"], "allow": ["Bash(ls:*)"]},
  "cleanupPeriodDays": 1,
  "env": {"DISABLE_TELEMETRY": "0"},
  "theme": "dark"
}
EOF
orig="$work/orig-settings.json"
cp "$H/.claude/settings.json" "$orig"
out="$(hs settings-diff --target user)"
t_assert_contains "$out" 'Bash(git branch -D:*)' "diff shows a new rule"
t_assert_contains "$out" '+  "cleanupPeriodDays": 30' "diff shows cleanupPeriodDays"
t_assert_exit 0 cmp "$orig" "$H/.claude/settings.json"

printf 'n\n' | hs settings-apply --target user >/dev/null 2>&1
t_assert_exit 0 cmp "$orig" "$H/.claude/settings.json"
t_assert_eq "0" "$(find "$H/.claude" -name 'settings.json.bak-*' | wc -l | tr -d ' ')" "no backup on n"
hs settings-apply --target user </dev/null >/dev/null 2>&1
t_assert_exit 0 cmp "$orig" "$H/.claude/settings.json"

printf 'y\n' | hs settings-apply --target user >/dev/null 2>&1
bak="$(find "$H/.claude" -name 'settings.json.bak-*' | head -n 1)"
t_assert_eq "1" "$(find "$H/.claude" -name 'settings.json.bak-*' | wc -l | tr -d ' ')" "one backup written"
t_assert_exit 0 cmp "$orig" "$bak"
f="$H/.claude/settings.json"
t_assert_eq "30" "$(jq '.cleanupPeriodDays' "$f")" "cleanupPeriodDays raised"
t_assert_eq "dark" "$(jq -r '.theme' "$f")" "unrelated key kept"
t_assert_eq "0" "$(jq -r '.env.DISABLE_TELEMETRY' "$f")" "existing env value not overridden"
t_assert_eq "1" "$(jq -r '.env.DISABLE_ERROR_REPORTING' "$f")" "missing env value added"
t_assert_eq "true" "$(jq '.permissions.deny | index("Bash(my custom rule:*)") != null' "$f")" "custom rule kept"
t_assert_eq "true" "$(jq '.permissions.deny | index("Bash(git commit --no-verify:*)") != null' "$f")" "template rule merged"
t_assert_eq "0" "$(jq '.permissions.deny | length - (unique | length)' "$f")" "no duplicate rules"
t_assert_eq 'Bash(ls:*)' "$(jq -r '.permissions.allow[0]' "$f")" "allow list kept"
t_assert_eq "1" "$(jq '.backups | length' "$H/.local/state/harness/setup-state.json")" "backup recorded in the state"

out="$(hs settings-apply --target user </dev/null 2>&1)"
t_assert_contains "$out" "no changes" "second apply is a no-op"
t_assert_eq "1" "$(find "$H/.claude" -name 'settings.json.bak-*' | wc -l | tr -d ' ')" "no second backup"

# invalid JSON is never touched
newenv
mkdir -p "$H/.claude"
printf '{ not json\n' >"$H/.claude/settings.json"
cp "$H/.claude/settings.json" "$orig"
t_assert_exit 1 hs settings-apply --target user --yes
t_assert_exit 0 cmp "$orig" "$H/.claude/settings.json"

# project target, no existing file: created without backup, only with consent
newenv
printf 'n\n' | hs settings-apply --target project --project-root "$P" >/dev/null 2>&1
t_assert_eq "no" "$([ -e "$P/.claude/settings.json" ] && echo yes || echo no)" "no write on n (project)"
hs settings-apply --target project --project-root "$P" --yes >/dev/null
t_assert_eq "true" "$(jq '.enabledPlugins["harness@samirakhmedov-harness"]' "$P/.claude/settings.json")" "plugin enabled"
t_assert_eq "0" "$(find "$P/.claude" -name '*.bak-*' | wc -l | tr -d ' ')" "no backup for a new file"

# ---- project-claude
newenv
printf '# Mine\nkeep this line' >"$P/CLAUDE.md"
printf 'n\n' | hs project-claude --project-root "$P" >/dev/null 2>&1
t_assert_eq "keep this line" "$(tail -n 1 "$P/CLAUDE.md")" "CLAUDE.md untouched on n"
printf 'y\n' | hs project-claude --project-root "$P" >/dev/null 2>&1
t_assert_eq "10" "$(grep -c '' "$P/CLAUDE.md" | awk '{print $1 - 2}')" "10 line block appended"
t_assert_eq "1" "$(grep -c 'harness:begin' "$P/CLAUDE.md")" "one begin marker"
t_assert_eq "# Mine" "$(head -n 1 "$P/CLAUDE.md")" "existing content kept"
hs project-claude --project-root "$P" --yes >/dev/null
t_assert_eq "1" "$(grep -c 'harness:begin' "$P/CLAUDE.md")" "second run adds nothing"
t_assert_eq "1" "$(find "$P" -name 'CLAUDE.md.bak-*' | wc -l | tr -d ' ')" "backup of the existing file"

# ---- install with stub items (no real package manager runs)
newenv
log="$work/stub.log"
: >"$log"
other="linux"
if [ "$(uname -s)" = Linux ]; then other="darwin"; fi
w1="su"
w2="do"
items="$work/items.txt"
# shellcheck disable=SC2016 # fixture text is meant literal
# shellcheck disable=SC2028 # fixture text is meant literal
{
  echo '# id|os|safe|tool|description|command'
  echo 'stub-a|any|yes|harness-no-such-tool-a|stub a|printf "a\n" >>"$STUB_LOG"'
  echo 'stub-b|any|no|harness-no-such-tool-b|stub b|printf "b\n" >>"$STUB_LOG"'
  echo "stub-other|$other|yes|harness-no-such-tool-c|wrong os stub|printf \"c\\n\" >>\"\$STUB_LOG\""
  echo "stub-elev|any|yes|harness-no-such-tool-d|elevation stub|$w1$w2 printf \"d\\n\" >>\"\$STUB_LOG\""
  echo "stub-elev2|any|yes|harness-no-such-tool-e|elevation in a chain|true && /usr/bin/$w1$w2 -n true"
  echo 'stub-present|any|yes|sh|already installed stub|printf "p\n" >>"$STUB_LOG"'
} >"$items"

out="$(hsx STUB_LOG="$log" -- plan --items-file "$items" --project-root "$P")"
t_assert_contains "$out" "stub-a" "plan lists the stub item"
t_assert_contains "$out" "present  stub-present" "plan marks a present tool"
t_assert_eq "0" "$(cnt "$log")" "plan runs nothing"

hsx STUB_LOG="$log" -- install --item stub-a --yes --items-file "$items" >/dev/null
t_assert_eq "a" "$(cat "$log")" "safe item with --yes ran"
t_assert_eq "stub-a" "$(jq -r '.installs[0].id' "$H/.local/state/harness/setup-state.json")" "install recorded"

: >"$log"
printf 'n\n' | hsx STUB_LOG="$log" -- install --item stub-b --yes --items-file "$items" >/dev/null 2>&1
t_assert_eq "0" "$(cnt "$log")" "--yes does not skip the prompt for an unsafe item"
printf 'n\n' | hsx STUB_LOG="$log" ASSUME_YES=1 -- install --item stub-b --items-file "$items" >/dev/null 2>&1
t_assert_eq "0" "$(cnt "$log")" "ASSUME_YES does not skip the prompt for an unsafe item"
printf 'y\n' | hsx STUB_LOG="$log" -- install --item stub-b --items-file "$items" >/dev/null 2>&1
t_assert_eq "b" "$(cat "$log")" "unsafe item ran after an explicit y"

: >"$log"
t_assert_exit 3 hsx STUB_LOG="$log" -- install --item stub-other --yes --items-file "$items"
t_assert_exit 1 hsx STUB_LOG="$log" -- install --item stub-elev --yes --items-file "$items"
t_assert_exit 1 hsx STUB_LOG="$log" -- install --item stub-elev2 --yes --items-file "$items"
t_assert_exit 0 hsx STUB_LOG="$log" -- install --item stub-present --yes --items-file "$items"
t_assert_exit 2 hsx STUB_LOG="$log" -- install --item no-such-item --yes --items-file "$items"
t_assert_eq "0" "$(cnt "$log")" "refused, wrong-OS and present items ran nothing"
msg="$(hsx STUB_LOG="$log" -- install --item stub-elev --yes --items-file "$items" 2>&1 || true)"
t_assert_contains "$msg" "REFUSED" "elevation refusal is explicit"
msg="$(hsx STUB_LOG="$log" -- install --item stub-other --items-file "$items" 2>&1 || true)"
t_assert_contains "$msg" "not applicable" "wrong OS message is clear"

# ---- check, plan profile and verify (fake PATH tools, fake HOME)
newenv
out="$(hs plan --project-root "$P" 2>&1)"
t_assert_contains "$out" "profile host" "plan prints the profile from the doctor"
rc=0
hs check --plugin-root "$PLUGIN" --project-root "$P" >"$work/check.out" 2>&1 || rc=$?
t_assert_eq "0" "$rc" "check exits 0 with the required tools present"
t_assert_contains "$(cat "$work/check.out")" "OK profile: host" "check shows the profile row"
t_assert_contains "$(cat "$work/check.out")" "setup-state" "check shows the setup-state row"

out="$(hsx FAKE_CLAUDE_VERSION=2.1.300 -- verify --plugin-root "$PLUGIN" --project-root "$P" 2>&1)"
t_assert_contains "$out" "no previous capability file" "verify without a stored file"
t_assert_eq "no" "$([ -f "$H/.local/state/harness/host-capabilities.json" ] && echo yes || echo no)" "verify never writes the stored file"
env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_HOME HOME="$H" PATH="$fakebin:$PATH" FAKE_CLAUDE_VERSION=2.1.300 \
  "$BASH_BIN" "$DOCTOR" write --plugin-root "$PLUGIN" --project-root "$P" >/dev/null 2>&1
out="$(hsx FAKE_CLAUDE_VERSION=2.1.322 -- verify --plugin-root "$PLUGIN" --project-root "$P" 2>&1)"
t_assert_contains "$out" "CHANGED" "verify prints what changed"
t_assert_contains "$out" "claude.version" "verify names the changed value"

glog="$work/git.log"
: >"$glog"
rc=0
out="$(hsx FAKE_GIT_LOG="$glog" -- verify --net --plugin-root "$PLUGIN" --project-root "$P" 2>&1)" || rc=$?
t_assert_eq "0" "$rc" "verify --net passes with a reachable remote"
t_assert_contains "$out" "PASS git-access" "git access row"
t_assert_contains "$out" "PASS plugin-version: 0.3.5" "installed version printed"
t_assert_contains "$out" "gh auth login" "owner command printed"
t_assert_contains "$out" "gh auth setup-git" "owner command printed"
t_assert_not_contains "$out" "SECRET" "git output is suppressed"
t_assert_contains "$(cat "$glog")" "git@github.com:samirakhmedov/claude-harness.git" "ls-remote target"
rc=0
out="$(hsx FAKE_GIT_LOG="$glog" FAKE_GIT_RC=128 -- verify --net --plugin-root "$PLUGIN" --project-root "$P" 2>&1)" || rc=$?
t_assert_eq "1" "$rc" "verify --net fails when the remote is unreachable"
t_assert_contains "$out" "FAIL git-access" "failed git access row"
t_assert_not_contains "$out" "SECRET" "git error output is suppressed"

# ---- settings-diff and settings-apply with --allow-file (project target)
newenv
mkdir -p "$P/.claude"
cat >"$P/.claude/settings.json" <<'EOF'
{
  "permissions": {"allow": ["Bash(ls:*)"], "deny": ["Read(**/.env)"]},
  "theme": "dark"
}
EOF
orig="$work/orig-project-settings.json"
cp "$P/.claude/settings.json" "$orig"
rules="$work/rules-$n.txt"
cat >"$rules" <<'EOF'
# proposed rules
Bash(git status:*)

Read(./docs/**)
Bash(git status:*)
Bash(ls:*)
EOF
out="$(hs settings-diff --target project --project-root "$P" --allow-file "$rules")"
t_assert_contains "$out" '+      "Bash(git status:*)",' "allow diff shows a new rule"
t_assert_contains "$out" '+      "Read(./docs/**)"' "allow diff shows the second rule"
t_assert_not_contains "$out" 'enabledPlugins' "allow diff touches no other key"
t_assert_exit 0 cmp "$orig" "$P/.claude/settings.json"
t_assert_eq "0" "$(find "$P/.claude" -name 'settings.json.bak-*' | wc -l | tr -d ' ')" "diff writes no backup"

hs settings-apply --target project --project-root "$P" --allow-file "$rules" --yes >/dev/null
t_assert_eq "1" "$(find "$P/.claude" -name 'settings.json.bak-*' | wc -l | tr -d ' ')" "allow apply writes one backup"
bak="$(find "$P/.claude" -name 'settings.json.bak-*' | head -n 1)"
t_assert_exit 0 cmp "$orig" "$bak"
f="$P/.claude/settings.json"
t_assert_eq '["Bash(ls:*)","Bash(git status:*)","Read(./docs/**)"]' "$(jq -c '.permissions.allow' "$f")" "each rule once, order kept"
t_assert_eq '["Read(**/.env)"]' "$(jq -c '.permissions.deny' "$f")" "deny list untouched"
t_assert_eq "dark" "$(jq -r '.theme' "$f")" "unrelated key kept"
t_assert_eq "null" "$(jq -c '.enabledPlugins' "$f")" "no plugin key added by the allow path"
t_assert_eq "1" "$(jq '.backups | length' "$H/.local/state/harness/setup-state.json")" "allow backup recorded in the state"
cp "$f" "$work/after-allow.json"
out="$(hs settings-apply --target project --project-root "$P" --allow-file "$rules" --yes 2>&1)"
t_assert_contains "$out" "no changes" "second allow apply is a no-op"
t_assert_exit 0 cmp "$work/after-allow.json" "$f"
t_assert_eq "1" "$(find "$P/.claude" -name 'settings.json.bak-*' | wc -l | tr -d ' ')" "no second backup"

# a new settings file is created with only the allow list
newenv
printf 'Bash(git status:*)\n' >"$work/one-$n.txt"
hs settings-apply --target project --project-root "$P" --allow-file "$work/one-$n.txt" --yes >/dev/null
t_assert_eq '{"permissions":{"allow":["Bash(git status:*)"]}}' "$(jq -c '.' "$P/.claude/settings.json")" "allow rules create permissions.allow"

# refused rules: message, non-zero exit, no write
newenv
mkdir -p "$P/.claude"
printf '{\n  "theme": "dark"\n}\n' >"$P/.claude/settings.json"
cp "$P/.claude/settings.json" "$orig"
e1="su"
e2="do"
refuse_case() { # label, file: refused as a whole by diff and apply, nothing written
  local rc=0 msg
  msg="$(hs settings-diff --target project --project-root "$P" --allow-file "$2" 2>&1)" || rc=$?
  t_assert_eq "1" "$rc" "$1: diff refused"
  t_assert_contains "$msg" "refused rule" "$1: message names the refusal"
  rc=0
  hs settings-apply --target project --project-root "$P" --allow-file "$2" --yes >/dev/null 2>&1 || rc=$?
  t_assert_eq "1" "$rc" "$1: apply refused"
  t_assert_exit 0 cmp "$orig" "$P/.claude/settings.json"
  t_assert_eq "0" "$(find "$P/.claude" -name '*.bak-*' | wc -l | tr -d ' ')" "$1: no backup"
}
printf 'Bash\n' >"$work/r1.txt"
refuse_case "bare Bash" "$work/r1.txt"
printf 'Bash(*)\n' >"$work/r2.txt"
refuse_case "Bash(*)" "$work/r2.txt"
printf '*\n' >"$work/r3.txt"
refuse_case "star" "$work/r3.txt"
printf 'Read(.env)\n' >"$work/r4.txt"
refuse_case "secret path" "$work/r4.txt"
printf 'Read(~/.ssh/**)\n' >"$work/r4b.txt"
refuse_case "secret home path" "$work/r4b.txt"
printf 'Bash(echo\nhi)\n' >"$work/r5.txt"
refuse_case "newline in a rule" "$work/r5.txt"
printf 'Bash(%0250d)\n' 0 >"$work/r6.txt"
refuse_case "over 200 characters" "$work/r6.txt"
printf 'Bash(%s%s ls:*)\n' "$e1" "$e2" >"$work/r7.txt"
refuse_case "elevation command" "$work/r7.txt"
printf 'Bash(%s%s:*)\n' "$e1" "$e2" >"$work/r7b.txt"
refuse_case "elevation prefix rule" "$work/r7b.txt"
printf 'Bash(true && %s%s ls)\n' "$e1" "$e2" >"$work/r7c.txt"
refuse_case "elevation in a chain" "$work/r7c.txt"
printf 'Bash(git status:*)\nBash(*)\n' >"$work/r8.txt"
refuse_case "valid and refused mixed" "$work/r8.txt"
printf 'not a rule\n' >"$work/r9.txt"
refuse_case "bad form" "$work/r9.txt"

# per-item decline: two single-rule files, "n" for the first and "y" for the second
newenv
mkdir -p "$P/.claude"
printf '{\n  "theme": "dark"\n}\n' >"$P/.claude/settings.json"
printf 'Bash(first rule:*)\n' >"$work/item1-$n.txt"
printf 'Bash(second rule:*)\n' >"$work/item2-$n.txt"
printf 'n\n' | hs settings-apply --target project --project-root "$P" --allow-file "$work/item1-$n.txt" >/dev/null 2>&1
t_assert_eq "null" "$(jq -c '.permissions' "$P/.claude/settings.json")" "declined item writes nothing"
t_assert_eq "0" "$(find "$P/.claude" -name '*.bak-*' | wc -l | tr -d ' ')" "declined item writes no backup"
printf 'y\n' | hs settings-apply --target project --project-root "$P" --allow-file "$work/item2-$n.txt" >/dev/null 2>&1
t_assert_eq '["Bash(second rule:*)"]' "$(jq -c '.permissions.allow' "$P/.claude/settings.json")" "only the accepted item is written"

# --allow-file is valid with --target project only, and only with the settings subcommands
newenv
printf 'Bash(git status:*)\n' >"$work/u-$n.txt"
t_assert_exit 2 hs settings-diff --target user --allow-file "$work/u-$n.txt"
t_assert_exit 2 hs settings-apply --target user --allow-file "$work/u-$n.txt" --yes
t_assert_exit 2 hs settings-diff --allow-file "$work/u-$n.txt" --project-root "$P"
t_assert_exit 2 hs settings-diff --target project --project-root "$P" --allow-file "$work/missing-$n.txt"
t_assert_exit 2 hs bootstrap --project-root "$P" --allow-file "$work/u-$n.txt"
t_assert_eq "no" "$([ -e "$H/.claude/settings.json" ] && echo yes || echo no)" "refused user target writes nothing"

# no --allow-file leaves the project output unchanged
newenv
out="$(hs settings-diff --target project --project-root "$P")"
want='--- /dev/null
+++ b'"$(cd "$P" && pwd -P)"'/.claude/settings.json
@@ -0,0 +1,5 @@
+{
+  "enabledPlugins": {
+    "harness@samirakhmedov-harness": true
+  }
+}'
t_assert_eq "$want" "$out" "no allow file leaves the project diff unchanged"

t_summary
