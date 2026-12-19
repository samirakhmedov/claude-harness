#!/usr/bin/env bash
# Tests for plugins/harness/packs/android: the doctor records packs.android for a Gradle project and
# skips it elsewhere, the Linux-only probes never error, and the sbx helper scripts behave. Every run
# uses a fake HOME and stub binaries on PATH. No emulator, adb server or device is touched.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"

PLUGIN="$root/plugins/harness"
PACK="$PLUGIN/packs/android"
DOCTOR="$PLUGIN/bin/harness-doctor"
FX="$here/fixtures/doctor"
BASH_BIN="${BASH:-bash}"
REAL_UNAME="$(command -v uname)"

work="$(t_tmpdir)"
fakehome="$work/home"
fakebin="$work/fakebin"
linuxbin="$work/linuxbin"
sdk="$work/sdk"
mkdir -p "$fakehome" "$fakebin" "$linuxbin" "$sdk/build-tools/34.0.0" "$sdk/build-tools/36.0.0" "$sdk/emulator"

mkstub() { # dir name body
  printf '#!/usr/bin/env bash\n%s\n' "$3" >"$1/$2"
  chmod +x "$1/$2"
}
mkstub "$fakebin" java 'echo "openjdk version \"21.0.3\" 2024-04-16" >&2'
# shellcheck disable=SC2016 # the stub body is script text written to a file; it must not expand here
mkstub "$fakebin" adb 'case "$*" in *get-state*) echo "${FAKE_ADB_STATE:-device}" ;; *) exit 0 ;; esac'
mkstub "$fakebin" docker 'exit 1'
mkstub "$fakebin" claude 'echo "2.1.322 (Claude Code)"'
mkstub "$sdk/emulator" emulator 'exit 0'
# A faked Linux: uname -s answers Linux, everything else is the real uname; dpkg lists an aapt2.
mkstub "$linuxbin" uname "if [ \"\${1:-}\" = -s ]; then echo Linux; else exec \"$REAL_UNAME\" \"\$@\"; fi"
mkstub "$linuxbin" dpkg 'echo /usr/lib/android-sdk/build-tools/debian/aapt2'

# adx <env assignments...> <command...>: clean harness environment, fake HOME, stub PATH.
adx() {
  env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_HOME -u HARNESS_PROFILE -u CLAUDE_PLUGIN_DATA \
    -u HARNESS_DRIVER_DIRS -u ANDROID_SDK_ROOT -u ANDROID_HOME \
    HOME="$fakehome" HARNESS_HOME="$work/hh" PATH="$fakebin:$PATH" "$@"
}
jqf() { jq -r "$2" "$1"; }

# ---- the pack file is valid for the doctor (no skip warning) and has the contract keys
t_assert_exit 0 jq -e '.name=="android" and (.probes|length>0) and (.detect|type=="string")' "$PACK/pack.json"
want="java gradle_wrapper android_sdk_root build_tools adb emulator_binary kvm binfmt_misc aapt2"
got="$(jq -r '[.probes[].id] | join(" ")' "$PACK/pack.json")"
t_assert_eq "$want" "$got" "probe ids"
t_assert_eq 0 "$(jq '[.probes[] | select(.kind != "bool" and .kind != "version")] | length' "$PACK/pack.json")" "probe kinds"

# ---- an Android project: detected, probes recorded
proj="$FX/projects/android"
warn1="$work/warn1"
p1="$(adx ANDROID_HOME="$sdk" "$BASH_BIN" "$DOCTOR" write --data-dir "$work/d1" --plugin-root "$PLUGIN" --project-root "$proj" 2>"$warn1")"
t_assert_exit 0 adx "$BASH_BIN" "$DOCTOR" validate "$p1"
t_assert_eq "" "$(grep 'pack android' "$warn1" || true)" "doctor accepted pack.json"
t_assert_eq true "$(jqf "$p1" '.packs.android.detected')" "android detected"
for k in $want; do
  t_assert_eq true "$(jq -r --arg k "$k" '.packs.android.probes | has($k)' "$p1")" "probe key $k"
done
t_assert_eq 21.0.3 "$(jqf "$p1" '.packs.android.probes.java.value')" "java version"
t_assert_eq true "$(jqf "$p1" '.packs.android.probes.gradle_wrapper.ok')" "gradle wrapper"
t_assert_eq true "$(jqf "$p1" '.packs.android.probes.android_sdk_root.ok')" "sdk root from ANDROID_HOME"
t_assert_eq 36.0.0 "$(jqf "$p1" '.packs.android.probes.build_tools.value')" "newest build tools"
t_assert_eq true "$(jqf "$p1" '.packs.android.probes.adb.ok')" "adb stub on PATH"
t_assert_eq true "$(jqf "$p1" '.packs.android.probes.emulator_binary.ok')" "emulator binary presence"
if [ "$(uname -s)" != Linux ]; then
  t_assert_eq false "$(jqf "$p1" '.packs.android.probes.kvm.ok')" "kvm false off Linux"
  t_assert_eq false "$(jqf "$p1" '.packs.android.probes.binfmt_misc.ok')" "binfmt_misc false off Linux"
  t_assert_eq false "$(jqf "$p1" '.packs.android.probes.aapt2.ok')" "aapt2 false off Linux"
fi

# ---- no SDK variables and an empty fake HOME: the SDK probes are false, nothing errors
p2="$(adx "$BASH_BIN" "$DOCTOR" write --data-dir "$work/d2" --plugin-root "$PLUGIN" --project-root "$proj" 2>/dev/null)"
t_assert_eq false "$(jqf "$p2" '.packs.android.probes.android_sdk_root.ok')" "no sdk"
t_assert_eq false "$(jqf "$p2" '.packs.android.probes.build_tools.ok')" "no build tools"

# ---- a project without Gradle files: the pack is skipped
p3="$(adx "$BASH_BIN" "$DOCTOR" write --data-dir "$work/d3" --plugin-root "$PLUGIN" --project-root "$FX/projects/none" 2>/dev/null)"
t_assert_eq false "$(jqf "$p3" '.packs.android.detected')" "skipped without Gradle files"
t_assert_eq '{}' "$(jq -c '.packs.android.probes' "$p3")" "skipped pack has no probes"

# ---- a faked Linux: the Linux probes answer true or false, never an error
p4="$(env PATH="$linuxbin:$fakebin:$PATH" HOME="$fakehome" HARNESS_HOME="$work/hh" ANDROID_HOME="$sdk" \
  "$BASH_BIN" "$DOCTOR" write --data-dir "$work/d4" --plugin-root "$PLUGIN" --project-root "$proj" 2>/dev/null)"
t_assert_exit 0 "$BASH_BIN" "$DOCTOR" validate "$p4"
for k in kvm binfmt_misc aapt2; do
  t_assert_eq boolean "$(jq -r --arg k "$k" '.packs.android.probes[$k].ok | type' "$p4")" "linux probe $k is a boolean"
done
t_assert_eq true "$(jqf "$p4" '.packs.android.probes.aapt2.ok')" "aapt2 via faked dpkg on faked Linux"

# ---- sbx helper: adb-connect.sh
CONNECT="$PACK/sbx/adb-connect.sh"
out="$(adx "$BASH_BIN" "$CONNECT" --host example.test --port 5555)"
t_assert_eq example.test:5555 "$out" "adb-connect prints the serial"
t_assert_exit 1 adx FAKE_ADB_STATE=offline "$BASH_BIN" "$CONNECT" --host example.test --port 5555
t_assert_exit 2 adx "$BASH_BIN" "$CONNECT" --port abc
t_assert_exit 2 adx "$BASH_BIN" "$CONNECT" --bogus
out="$(env HOME="$fakehome" HARNESS_HOME="$work/hh" PATH="$work/emptybin:/usr/bin:/bin" "$BASH_BIN" "$CONNECT" 2>&1 || true)"
t_assert_contains "$out" "DEFERRED (tool-absent:adb): command -v adb" "adb absent is DEFERRED"
t_assert_exit 3 env HOME="$fakehome" HARNESS_HOME="$work/hh" PATH="$work/emptybin:/usr/bin:/bin" "$BASH_BIN" "$CONNECT"

# ---- sbx helper: net-preflight.sh (list only, no network)
PRE="$PACK/sbx/net-preflight.sh"
out="$("$BASH_BIN" "$PRE" --list-only example.org 'bad host' example.org)"
t_assert_eq "example.org" "$out" "net-preflight de-duplicates and validates hosts"
t_assert_exit 2 "$BASH_BIN" "$PRE"
t_assert_exit 2 "$BASH_BIN" "$PRE" --bogus

# ---- unattended settings fragment and the pack host list (data files, jq only)
frag="$PACK/unattended-settings.json"
hostlist="$PACK/network-hosts.json"
t_assert_exit 0 jq -e . "$frag"
t_assert_eq '["permissions","sandbox"]' "$(jq -c 'keys' "$frag")" "fragment top-level keys"
t_assert_eq '["allow"]' "$(jq -c '.permissions|keys' "$frag")" "permissions keys"
t_assert_eq '["excludedCommands"]' "$(jq -c '.sandbox|keys' "$frag")" "sandbox keys"

t_assert_eq '["./gradlew *","adb *"]' "$(jq -c '.sandbox.excludedCommands' "$frag")" "excluded commands"
t_assert_exit 0 jq -e '.sandbox.excludedCommands | length == 2' "$frag"

t_assert_eq '["Bash(./gradlew:*)","Bash(adb:*)"]' "$(jq -c '.permissions.allow' "$frag")" "allow rules"
allow_only='(.permissions.allow|length) > 0 and all(.permissions.allow[]; test("^Bash\\((\\./gradlew|adb):\\*\\)$"))'
t_assert_exit 0 jq -e "$allow_only" "$frag"
jq '.permissions.allow += ["Bash(bash:*)"]' "$frag" >"$work/planted-allow.json"
t_assert_exit 1 jq -e "$allow_only" "$work/planted-allow.json"

# shellcheck disable=SC2016 # jq variables, not shell expansions
allow_in_excluded='(.sandbox.excludedCommands | map(split(" ")[0])) as $ex | all(.permissions.allow[]; . as $r | any($ex[]; . as $c | $r == "Bash(" + $c + ":*)"))'
t_assert_exit 0 jq -e "$allow_in_excluded" "$frag"
t_assert_exit 1 jq -e "$allow_in_excluded" "$work/planted-allow.json"

# The pack host list holds exactly the hosts the owner approved after the real
# retro pass (owner answer Q-P3, decision own-retro-real-pass, D-32). The list
# below is that record; any host not on it must make this test fail.
approved='["repo.maven.apache.org","repo1.maven.org","dl.google.com","services.gradle.org"]'
# shellcheck disable=SC2016 # $a is a jq variable, not a shell expansion
hosts_match='.schema==1 and (.hosts|type=="array") and ((.hosts|sort)==($a|sort)) and ((.hosts|length)==(.hosts|unique|length))'
t_assert_exit 0 jq -e --argjson a "$approved" "$hosts_match" "$hostlist"
jq '.hosts += ["example.org"]' "$hostlist" >"$work/planted-hosts.json"
t_assert_exit 1 jq -e --argjson a "$approved" "$hosts_match" "$work/planted-hosts.json"
jq '.hosts |= .[1:]' "$hostlist" >"$work/missing-host.json"
t_assert_exit 1 jq -e --argjson a "$approved" "$hosts_match" "$work/missing-host.json"
jq '.hosts += [.hosts[0]]' "$hostlist" >"$work/dup-host.json"
t_assert_exit 1 jq -e --argjson a "$approved" "$hosts_match" "$work/dup-host.json"

hosts_fmt='all(.hosts[]; test("^(\\*\\.)?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$"))'
t_assert_exit 0 jq -e "$hosts_fmt" "$hostlist"
jq '.hosts += ["Example.org"]' "$hostlist" >"$work/bad-case-host.json"
t_assert_exit 1 jq -e "$hosts_fmt" "$work/bad-case-host.json"

readme="$(cat "$PACK/README.md")"
t_assert_contains "$readme" "unattended-settings.json" "readme names the fragment"
t_assert_contains "$readme" "network-hosts.json" "readme names the host list"
t_assert_contains "$readme" "./gradlew *" "readme names the gradlew excluded command"
t_assert_contains "$readme" "adb *" "readme names the adb excluded command"
t_assert_contains "$readme" "An empty list means no host is approved." "readme states the empty list meaning"

t_summary
