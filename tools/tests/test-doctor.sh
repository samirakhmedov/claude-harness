#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-doctor with its libs. Every run uses a fake HOME, a fake PATH
# prefix (docker, claude, curl and ssh stand-ins), fake drivers and a fixed clock. Nothing touches the
# real home directory, a device or the network.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"

DOCTOR="$root/plugins/harness/bin/harness-doctor"
FX="$here/fixtures/doctor"
BASH_BIN="${BASH:-bash}"
NOW=1767607200

work="$(t_tmpdir)"
fakehome="$work/home"
fakebin="$work/fakebin"
mkdir -p "$fakehome" "$fakebin"
noproj="$work/noproject"
mkdir -p "$noproj"

mkfake() { # name body
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$fakebin/$1"
  chmod +x "$fakebin/$1"
}
# shellcheck disable=SC2016 # fixture text is meant literal
mkfake docker 'case "${1:-}" in --version) echo "Docker version 27.0.1, build fake" ;; info) exit 1 ;; *) exit 0 ;; esac'
# shellcheck disable=SC2016 # fixture text is meant literal
mkfake claude 'echo "${FAKE_CLAUDE_VERSION:-2.1.322} (Claude Code)"'
# shellcheck disable=SC2016 # fixture text is meant literal
mkfake curl 'exit "${FAKE_CURL_RC:-0}"'
mkfake ssh 'echo "Hi user! You have successfully authenticated, but GitHub does not provide shell access." >&2; exit 1'

# docx <env assignments...> <command...>: runs with a clean harness environment, the fake HOME and the fake PATH.
# The free-space hook is pinned to a healthy value so no case depends on the host disk; a case overrides it per call.
# The project root is pinned to an empty scratch directory so no check call scans the real project.
# The Codex directory variable and the Codex threshold hook are cleared so no call reads the real host.
docx() {
  env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_HOME -u HARNESS_PROFILE -u CLAUDE_PLUGIN_DATA \
    -u HARNESS_DRIVER_DIRS -u HARNESS_FAKE_NOW -u HARNESS_FAKE_HOSTNAME -u HARNESS_FAKE_UNAME_S \
    -u HARNESS_MIN_CLAUDE -u HARNESS_FAKE_FREE_BYTES -u XDG_STATE_HOME -u HARNESS_PROJECT_ROOT \
    -u CODEX_HOME -u HARNESS_FAKE_CODEX_WARN_BYTES HOME="$fakehome" PATH="$fakebin:$PATH" HARNESS_FAKE_FREE_BYTES=100000000000 HARNESS_PROJECT_ROOT="$noproj" "$@"
}
doc() { docx "$BASH_BIN" "$DOCTOR" "$@"; }

jqf() { jq -r "$2" "$1"; }

# ---- data directory resolution (CLAUDE_PLUGIN_DATA is never consulted)
h1="$work/h1"
other="$work/other"
mkdir -p "$other"
p1="$(docx HARNESS_HOME="$h1" "$BASH_BIN" "$DOCTOR" write 2>/dev/null)"
p2="$(docx HARNESS_HOME="$h1" CLAUDE_PLUGIN_DATA="$other" "$BASH_BIN" "$DOCTOR" write 2>/dev/null)"
t_assert_eq "$h1/host-capabilities.json" "$p1" "write path with HARNESS_HOME"
t_assert_eq "$p1" "$p2" "same path with and without CLAUDE_PLUGIN_DATA"
t_assert_eq "" "$(ls -A "$other")" "CLAUDE_PLUGIN_DATA directory untouched"
t_assert_exit 0 docx HARNESS_HOME="$h1" CLAUDE_PLUGIN_DATA="$other" "$BASH_BIN" "$DOCTOR" --require

d1="$work/d1"
p3="$(docx HARNESS_HOME="$h1" "$BASH_BIN" "$DOCTOR" write --data-dir "$d1" 2>/dev/null)"
t_assert_eq "$d1/host-capabilities.json" "$p3" "--data-dir beats HARNESS_HOME"
p4="$(doc write 2>/dev/null)"
# Decision basis (owner answers Q-R2 and Q-R2a, hard rule 9): the default data directory moved
# from the old default under HOME to the XDG state directory, so the default is now
# $HOME/.local/state/harness (docx unsets XDG_STATE_HOME, so the HOME fallback applies).
t_assert_eq "$fakehome/.local/state/harness/host-capabilities.json" "$p4" "default under HOME"
rm -rf "$fakehome/.local"

# ---- profile truth table
for is in unset 0 1; do
  for nm in unset empty x; do
    for un in Linux Darwin; do
      args=()
      if [ "$is" != unset ]; then args[${#args[@]}]="IS_SANDBOX=$is"; fi
      case "$nm" in
        empty) args[${#args[@]}]="SANDBOX_NAME=" ;;
        x) args[${#args[@]}]="SANDBOX_NAME=x" ;;
      esac
      args[${#args[@]}]="HARNESS_FAKE_UNAME_S=$un"
      want=host
      if [ "$is" = 1 ] && [ "$nm" = x ] && [ "$un" = Linux ]; then want=sbx; fi
      got="$(docx "${args[@]}" "$BASH_BIN" "$DOCTOR" --profile)"
      t_assert_eq "$want" "$got" "profile IS_SANDBOX=$is SANDBOX_NAME=$nm uname=$un"
    done
  done
done
err="$(docx HARNESS_PROFILE=sbx "$BASH_BIN" "$DOCTOR" --profile 2>&1 >/dev/null)"
t_assert_contains "$err" "profile override HARNESS_PROFILE=sbx" "override is logged"
t_assert_eq sbx "$(docx HARNESS_PROFILE=sbx "$BASH_BIN" "$DOCTOR" --profile 2>/dev/null)" "override wins"
t_assert_exit 2 docx HARNESS_PROFILE=weird "$BASH_BIN" "$DOCTOR" --profile
t_assert_exit 2 doc
t_assert_exit 2 doc --no-such-flag

# ---- golden file and schema validation
golden="$FX/golden-capabilities.json"
t_assert_exit 0 doc validate "$golden"
mut() { # name filter
  jq "$2" "$golden" >"$work/mut-$1.json"
}
mut unknown-top '.bogus = 1'
mut unknown-tool '.tools.git.extra = true'
mut bad-ttl '.ttl_seconds = "x"'
mut bad-cap '.capabilities.docker_daemon = "yes"'
mut missing-packs 'del(.packs)'
mut bad-profile '.profile = "mac"'
mut bad-driver '.drivers["fake-usable"].paths = ["x"]'
for m in unknown-top unknown-tool bad-ttl bad-cap missing-packs bad-profile bad-driver; do
  t_assert_exit 1 doc validate "$work/mut-$m.json"
done
res="$(doc validate "$work/mut-unknown-top.json" 2>&1 || true)"
t_assert_contains "$res" "unknown key" "unknown key message"
printf 'not json' >"$work/garbage.json"
t_assert_exit 1 doc validate "$work/garbage.json"
t_assert_exit 2 doc validate "$work/no-such-file.json"

# ---- a measured file validates and carries the contract keys
t_assert_exit 0 doc validate "$p1"
for k in schema measured_utc host_id profile os os_version arch shell tools capabilities claude drivers packs ttl_seconds; do
  t_assert_eq true "$(jq --arg k "$k" 'has($k)' "$p1")" "measured file has $k"
done
t_assert_eq 86400 "$(jqf "$p1" .ttl_seconds)" "default ttl"
t_assert_eq 15 "$(jqf "$p1" '.tools | length')" "core tool count"
t_assert_eq true "$(jqf "$p1" '.tools.git.present')" "git present"
t_assert_eq 27.0.1 "$(jqf "$p1" '.tools.docker.version')" "fake docker version"
t_assert_eq false "$(jqf "$p1" '.capabilities.docker_daemon')" "fake docker daemon down"
if t_can_bind; then
  t_assert_eq true "$(jqf "$p1" '.capabilities.loopback_ephemeral')" "loopback probe"
else
  t_assert_eq false "$(jqf "$p1" '.capabilities.loopback_ephemeral')" "loopback probe where binding is refused"
  t_defer "assert that the doctor reports loopback_ephemeral true" "HARNESS_TEST_ONLY=test-doctor bash tools/tests/run.sh"
fi
t_assert_eq null "$(jqf "$p1" '.capabilities.network_github')" "network not probed without --net"
t_assert_eq null "$(jqf "$p1" '.capabilities.git_ssh_github')" "ssh not probed without --net"
t_assert_eq unknown "$(jqf "$p1" '.claude.plugin_version')" "plugin version unknown without --plugin-root"
t_assert_eq 2.1.322 "$(jqf "$p1" '.claude.version')" "claude version from fake"
t_assert_eq '{}' "$(jq -c .drivers "$p1")" "zero drivers"
# zero packs is measured against a scratch plugin root without a packs/ directory, so the result does
# not depend on which packs the shipped plugin carries.
nopacks="$work/plugin-nopacks"
mkdir -p "$nopacks"
pz="$(doc write --data-dir "$work/dnp" --plugin-root "$nopacks" 2>/dev/null)"
t_assert_eq '{}' "$(jq -c .packs "$pz")" "zero packs"
# the shipped android pack is discovered from the real plugin root and stays undetected on the empty project
pk="$(doc write --data-dir "$work/dpk" --project-root "$FX/projects/none" 2>/dev/null)"
t_assert_eq true "$(jqf "$pk" '.packs | has("android")')" "shipped android pack discovered"
t_assert_eq false "$(jqf "$pk" '.packs.android.detected')" "shipped android pack not detected on none fixture"
t_assert_eq '{}' "$(jq -c '.packs.android.probes' "$pk")" "shipped android pack has no probes when undetected"

# ---- network probes only with --net
dn="$work/dn"
pn="$(doc write --net --data-dir "$dn" 2>/dev/null)"
t_assert_eq true "$(jqf "$pn" '.capabilities.network_github')" "network probe with --net"
t_assert_eq true "$(jqf "$pn" '.capabilities.git_ssh_github')" "ssh probe with --net"
pn2="$(docx FAKE_CURL_RC=1 "$BASH_BIN" "$DOCTOR" write --net --data-dir "$dn" 2>/dev/null)"
t_assert_eq false "$(jqf "$pn2" '.capabilities.network_github')" "network probe failure"

# ---- plugin version from --plugin-root
pr="$work/plugin-root"
mkdir -p "$pr/.claude-plugin"
printf '{"name":"x","version":"9.9.9"}\n' >"$pr/.claude-plugin/plugin.json"
pv="$(doc write --data-dir "$work/dpv" --plugin-root "$pr" 2>/dev/null)"
t_assert_eq 9.9.9 "$(jqf "$pv" '.claude.plugin_version')" "plugin version from manifest"

# ---- --require: fresh, expired, other host, changed tool, absent, invalid
dr="$work/dr"
docx HARNESS_FAKE_NOW="$NOW" "$BASH_BIN" "$DOCTOR" write --data-dir "$dr" >/dev/null 2>&1
t_assert_eq "2026-01-05T10:00:00Z" "$(jqf "$dr/host-capabilities.json" .measured_utc)" "fake clock recorded"
t_assert_exit 0 docx HARNESS_FAKE_NOW="$NOW" "$BASH_BIN" "$DOCTOR" --require --data-dir "$dr"
t_assert_exit 0 docx HARNESS_FAKE_NOW="$((NOW + 86400))" "$BASH_BIN" "$DOCTOR" --require --data-dir "$dr"
rc=0
msg="$(docx HARNESS_FAKE_NOW="$((NOW + 86401))" "$BASH_BIN" "$DOCTOR" --require --data-dir "$dr" 2>&1)" || rc=$?
t_assert_eq 10 "$rc" "expired exit code"
t_assert_contains "$msg" "expired" "expired reason"
t_assert_contains "$msg" "/harness:setup" "expired message names setup"
rc=0
msg="$(docx HARNESS_FAKE_NOW="$NOW" HARNESS_FAKE_HOSTNAME=another-host "$BASH_BIN" "$DOCTOR" --require --data-dir "$dr" 2>&1)" || rc=$?
t_assert_eq 10 "$rc" "other host exit code"
t_assert_contains "$msg" "another host" "other host reason"
changed="$work/changedbin"
mkdir -p "$changed"
printf '#!/usr/bin/env bash\nexit 0\n' >"$changed/sbx"
chmod +x "$changed/sbx"
rc=0
msg="$(docx HARNESS_FAKE_NOW="$NOW" PATH="$changed:$fakebin:$PATH" "$BASH_BIN" "$DOCTOR" --require --data-dir "$dr" 2>&1)" || rc=$?
t_assert_eq 10 "$rc" "changed tool exit code"
t_assert_contains "$msg" "tools changed" "changed tool reason"
t_assert_contains "$msg" "/harness:setup" "changed tool message names setup"
rc=0
msg="$(doc --require --data-dir "$work/empty-dir" 2>&1)" || rc=$?
t_assert_eq 10 "$rc" "absent exit code"
t_assert_contains "$msg" "absent" "absent reason"
t_assert_exit 10 doc --json --data-dir "$work/empty-dir"
mkdir -p "$work/bad-dir"
printf 'not json' >"$work/bad-dir/host-capabilities.json"
rc=0
msg="$(doc --require --data-dir "$work/bad-dir" 2>&1)" || rc=$?
t_assert_eq 10 "$rc" "invalid file exit code"
t_assert_contains "$msg" "invalid" "invalid reason"
out="$(docx HARNESS_FAKE_NOW="$NOW" "$BASH_BIN" "$DOCTOR" --require --json --data-dir "$dr")"
t_assert_eq 1 "$(printf '%s' "$out" | jq .schema)" "--require --json prints the file"
out="$(doc --json --data-dir "$dr")"
t_assert_eq "$(cat "$dr/host-capabilities.json")" "$out" "--json prints the file as is"

# ---- driver scan
drv_fx="$FX/drivers"
mkdrv() { # root name detect-body [mode-bits]
  mkdir -p "$1/$2"
  printf '{"name":"%s","interface":1,"description":"t","platforms":["linux"],"ops":["detect"],"needs":[]}\n' "$2" >"$1/$2/driver.json"
  printf '#!/usr/bin/env bash\n%s\n' "$3" >"$1/$2/driver"
  chmod "${4:-755}" "$1/$2/driver"
}
dd1="$work/dd1"
pd="$(docx HARNESS_DRIVER_DIRS="$drv_fx" "$BASH_BIN" "$DOCTOR" write --data-dir "$dd1" 2>/dev/null)"
t_assert_exit 0 doc validate "$pd"
t_assert_eq true "$(jqf "$pd" '.drivers["fake-usable"].usable')" "usable driver"
t_assert_eq "fake driver ready" "$(jqf "$pd" '.drivers["fake-usable"].reason')" "usable reason"
t_assert_eq 1.0 "$(jqf "$pd" '.drivers["fake-usable"].version')" "driver version"
t_assert_eq '["any"]' "$(jq -c '.drivers["fake-usable"].platforms' "$pd")" "driver platforms"
t_assert_eq false "$(jqf "$pd" '.drivers["fake-unusable"].usable')" "unusable driver"
t_assert_eq "fake tool missing" "$(jqf "$pd" '.drivers["fake-unusable"].reason')" "unusable reason"
t_assert_not_contains "$(cat "$pd")" "fixtures" "driver paths are not persisted"
out="$(docx HARNESS_DRIVER_DIRS="$drv_fx" "$BASH_BIN" "$DOCTOR" check --data-dir "$dd1")"
t_assert_contains "$out" "OK drivers: 1 usable, 1 unusable (DEFERRED)" "check driver row"
t_assert_exit 0 docx HARNESS_DRIVER_DIRS="$drv_fx" "$BASH_BIN" "$DOCTOR" check --data-dir "$dd1"

# broken drivers never fail the doctor
bad="$work/bad-drivers"
mkdrv "$bad" bad-json "echo 'not json'"
mkdrv "$bad" exit-fail "echo '{\"usable\":true,\"reason\":\"x\"}'; exit 3"
mkdrv "$bad" two-lines "echo '{\"usable\":true,\"reason\":\"a\"}'; echo '{\"usable\":true,\"reason\":\"b\"}'"
mkdrv "$bad" not-exec "echo '{\"usable\":true,\"reason\":\"x\"}'" 644
mkdrv "$bad" bad-shape "echo '{\"usable\":\"yes\"}'"
mkdir -p "$bad/bad-meta"
printf '{ nope' >"$bad/bad-meta/driver.json"
printf '#!/usr/bin/env bash\necho "{\\"usable\\":true,\\"reason\\":\\"x\\"}"\n' >"$bad/bad-meta/driver"
chmod +x "$bad/bad-meta/driver"
pb="$(docx HARNESS_DRIVER_DIRS="$bad" "$BASH_BIN" "$DOCTOR" write --data-dir "$work/ddb" 2>/dev/null)"
t_assert_exit 0 doc validate "$pb"
for n in bad-json exit-fail two-lines not-exec bad-shape bad-meta; do
  t_assert_eq false "$(jqf "$pb" ".drivers[\"$n\"].usable")" "broken driver $n is unusable"
done
t_assert_contains "$(jqf "$pb" '.drivers["bad-json"].reason')" "detect failed" "bad json reason"
t_assert_eq "detect failed: exit 3" "$(jqf "$pb" '.drivers["exit-fail"].reason')" "non-zero exit reason"
t_assert_contains "$(jqf "$pb" '.drivers["two-lines"].reason')" "one JSON line" "two lines reason"
t_assert_contains "$(jqf "$pb" '.drivers["not-exec"].reason')" "not executable" "not executable reason"
t_assert_contains "$(jqf "$pb" '.drivers["bad-shape"].reason')" "boolean usable" "bad shape reason"
t_assert_contains "$(jqf "$pb" '.drivers["bad-meta"].reason')" "driver.json" "bad meta reason"
t_assert_exit 0 docx HARNESS_DRIVER_DIRS="$bad" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/ddb"
out="$(docx HARNESS_DRIVER_DIRS="$bad" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/ddb")"
t_assert_contains "$out" "OK drivers: 0 usable, 6 unusable (DEFERRED)" "all broken drivers counted"

# first name wins
dup="$work/dup"
mkdrv "$dup" fake-usable "echo '{\"usable\":false,\"reason\":\"shadow copy\"}'"
pf="$(docx HARNESS_DRIVER_DIRS="$drv_fx:$dup" "$BASH_BIN" "$DOCTOR" write --data-dir "$work/ddf" 2>/dev/null)"
t_assert_eq true "$(jqf "$pf" '.drivers["fake-usable"].usable')" "first root wins"
pf="$(docx HARNESS_DRIVER_DIRS="$dup:$drv_fx" "$BASH_BIN" "$DOCTOR" write --data-dir "$work/ddf" 2>/dev/null)"
t_assert_eq false "$(jqf "$pf" '.drivers["fake-usable"].usable')" "first root wins (reversed)"
t_assert_eq "shadow copy" "$(jqf "$pf" '.drivers["fake-usable"].reason')" "reversed reason"

# project, data-dir and registry roots, plus a stale registry entry
proj="$work/proj"
hh="$work/hh"
mkdrv "$proj/.harness/drivers" projdrv "echo '{\"usable\":true,\"reason\":\"project\"}'"
mkdrv "$hh/drivers" homedrv "echo '{\"usable\":true,\"reason\":\"home\"}'"
mkdrv "$work/reg-root" regdrv "echo '{\"usable\":true,\"reason\":\"registry\"}'"
mkdir -p "$hh/drivers.d"
printf '%s\n' "$work/reg-root" >"$hh/drivers.d/one.path"
printf '%s\n' "$work/vanished-root" >"$hh/drivers.d/two.path"
errf="$work/scan.err"
pr2="$(docx HARNESS_HOME="$hh" "$BASH_BIN" "$DOCTOR" write --project-root "$proj" 2>"$errf")"
for n in projdrv homedrv regdrv; do
  t_assert_eq true "$(jqf "$pr2" ".drivers[\"$n\"].usable")" "discovered $n"
done
t_assert_contains "$(cat "$errf")" "WARN stale registry entry two.path" "stale registry warns"
t_assert_not_contains "$(jq -r '.drivers | keys | join(",")' "$pr2")" "vanished" "stale root skipped"
out="$(docx HARNESS_HOME="$hh" "$BASH_BIN" "$DOCTOR" check --project-root "$proj")"
t_assert_contains "$out" "WARN drivers: stale registry entry two.path" "check reports the stale entry"
t_assert_contains "$out" "OK drivers: 3 usable, 0 unusable (DEFERRED)" "three usable drivers"

# zero drivers: the core works, check warns and exits 0
rc=0
out="$(doc check --data-dir "$work/zero")" || rc=$?
t_assert_eq 0 "$rc" "zero drivers exit code"
t_assert_contains "$out" "WARN drivers: testing plugin not registered; device tests are DEFERRED" "zero drivers row"

# ---- packs: plugin-owned only, run only when detect succeeds in the project root
pj1="$work/pj1"
pj2="$work/pj2"
mkdir -p "$pj1" "$pj2/packs/evil"
printf 'x\n' >"$pj1/marker.txt"
printf '{"name":"evil","detect":"true","probes":[]}\n' >"$pj2/packs/evil/pack.json"
pa="$(doc write --data-dir "$work/dpa" --plugin-root "$FX" --project-root "$pj1" 2>/dev/null)"
t_assert_exit 0 doc validate "$pa"
t_assert_eq true "$(jqf "$pa" '.packs.demo.detected')" "pack detected"
t_assert_eq true "$(jqf "$pa" '.packs.demo.probes["has-marker"].ok')" "bool probe"
t_assert_eq 1.2.3 "$(jqf "$pa" '.packs.demo.probes["demo-version"].value')" "version probe"
pa="$(doc write --data-dir "$work/dpa" --plugin-root "$FX" --project-root "$pj2" 2>/dev/null)"
t_assert_eq false "$(jqf "$pa" '.packs.demo.detected')" "pack skipped without detect"
t_assert_eq '{}' "$(jq -c '.packs.demo.probes' "$pa")" "skipped pack has no probes"
t_assert_eq false "$(jqf "$pa" '.packs | has("evil")')" "project packs are ignored"
pa="$(doc write --data-dir "$work/dpa" --plugin-root "$FX" 2>/dev/null)"
t_assert_eq false "$(jqf "$pa" '.packs.demo.detected')" "no project root, no detection"

# ---- minimum Claude Code version is checked by the doctor itself
out="$(doc check --data-dir "$work/zero")"
t_assert_contains "$out" "OK claude-version: 2.1.322 (minimum 2.1.295" "claude version ok"
out="$(docx FAKE_CLAUDE_VERSION=2.1.200 "$BASH_BIN" "$DOCTOR" check --data-dir "$work/zero")"
t_assert_contains "$out" "WARN claude-version: 2.1.200 is below the minimum 2.1.295" "claude version too old"
out="$(docx HARNESS_MIN_CLAUDE=3.0.0 "$BASH_BIN" "$DOCTOR" check --data-dir "$work/zero")"
t_assert_contains "$out" "WARN claude-version" "minimum override"
out="$(doc check --data-dir "$work/zero")"
t_assert_contains "$out" "WARN capability-file: absent; run /harness:setup" "absent file row"
out="$(docx HARNESS_FAKE_NOW="$NOW" "$BASH_BIN" "$DOCTOR" check --data-dir "$dr")"
t_assert_contains "$out" "OK capability-file: valid and fresh" "fresh file row"

# ---- check on a minimal PATH: FAIL rows for the four required tools, no GNU tools needed
minbin="$work/minbin"
mkdir -p "$minbin"
for t in bash git python3 uname mktemp rm mkdir cp mv cat date sw_vers env; do
  src="$(command -v "$t" 2>/dev/null || true)"
  [ -n "$src" ] || continue
  ln -s "$src" "$minbin/$t"
done
rc=0
out="$(docx PATH="$minbin" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/min1" 2>/dev/null)" || rc=$?
t_assert_eq 1 "$rc" "missing jq exits 1"
t_assert_contains "$out" "FAIL jq: not found" "jq FAIL row"
t_assert_contains "$out" "WARN node: not found" "optional tool WARN row"
jqsrc="$(command -v jq)"
ln -s "$jqsrc" "$minbin/jq"
rc=0
out="$(docx PATH="$minbin" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/min1" 2>/dev/null)" || rc=$?
t_assert_eq 0 "$rc" "required tools present exits 0 (no timeout, shasum or GNU tools needed)"
t_assert_contains "$out" "OK jq:" "jq OK row"
rc=0
docx PATH="$minbin" "$BASH_BIN" "$DOCTOR" write --data-dir "$work/min1" >/dev/null 2>&1 || rc=$?
t_assert_eq 0 "$rc" "write without timeout or shasum"
t_assert_exit 0 doc validate "$work/min1/host-capabilities.json"

# ---- disk-free row: boundaries through the hook, decimal GB (50 GB = 50000000000 bytes)
for v in 50000000001 50000000000; do
  rc=0
  out="$(docx HARNESS_FAKE_FREE_BYTES="$v" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/disk1" 2>/dev/null)" || rc=$?
  t_assert_eq 0 "$rc" "disk-free $v exits 0"
  t_assert_not_contains "$out" "disk-free" "disk-free $v prints no row"
done
for v in 49999999999 20000000000; do
  rc=0
  out="$(docx HARNESS_FAKE_FREE_BYTES="$v" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/disk1" 2>/dev/null)" || rc=$?
  t_assert_eq 0 "$rc" "disk-free $v exits 0"
  t_assert_contains "$out" "WARN disk-free:" "disk-free $v is a warning"
done
rc=0
out="$(docx HARNESS_FAKE_FREE_BYTES=49999999999 "$BASH_BIN" "$DOCTOR" check --data-dir "$work/disk1" 2>/dev/null)" || rc=$?
t_assert_contains "$out" "49.9 GB" "disk-free just below 50 GB is shown truncated"
t_assert_not_contains "$out" "50.0" "disk-free never rounds up to 50.0"
rc=0
out="$(docx HARNESS_FAKE_FREE_BYTES=20000000000 "$BASH_BIN" "$DOCTOR" check --data-dir "$work/disk1" 2>/dev/null)" || rc=$?
t_assert_contains "$out" "20.0 GB" "disk-free at the critical edge is shown as 20.0"
for v in 19999999999 0; do
  rc=0
  out="$(docx HARNESS_FAKE_FREE_BYTES="$v" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/disk1" 2>/dev/null)" || rc=$?
  t_assert_eq 1 "$rc" "disk-free $v exits 1"
  t_assert_contains "$out" "FAIL disk-free:" "disk-free $v is a FAIL row"
  t_assert_contains "$out" "critical" "disk-free $v says critical"
  dferr="$(docx HARNESS_FAKE_FREE_BYTES="$v" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/disk1" 2>&1 >/dev/null)" || true
  t_assert_contains "$dferr" "harness-doctor: 1 FAIL row(s)" "disk-free $v is counted as one FAIL row"
done

# an invalid hook value is a usage error
t_assert_exit 2 docx HARNESS_FAKE_FREE_BYTES=abc "$BASH_BIN" "$DOCTOR" check --data-dir "$work/disk1"
# a leading-zero value is read as decimal 50, not octal: the byte count in the row proves the reading
rc=0
out="$(docx HARNESS_FAKE_FREE_BYTES=000000000050 "$BASH_BIN" "$DOCTOR" check --data-dir "$work/disk1" 2>/dev/null)" || rc=$?
t_assert_eq 1 "$rc" "leading-zero hook value exits 1"
t_assert_contains "$out" "FAIL disk-free:" "leading-zero hook value is critical"
t_assert_contains "$out" "(50 bytes)" "leading-zero hook value is read as decimal"

# python3 absent: the row is DEFERRED with the command, never OK, and the run does not exit clean
nopy="$work/nopy"
mkdir -p "$nopy"
for t in bash git jq uname mktemp rm mkdir cp mv cat date sw_vers env; do
  src="$(command -v "$t" 2>/dev/null || true)"
  [ -n "$src" ] || continue
  ln -s "$src" "$nopy/$t"
done
rc=0
out="$(docx HARNESS_FAKE_FREE_BYTES= PATH="$nopy" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/nopy-data" 2>/dev/null)" || rc=$?
t_assert_contains "$out" "DEFERRED (tool-absent:python3): python3 -I -c" "python3 absent gives a DEFERRED row with the command"
t_assert_not_contains "$out" "OK disk-free" "python3 absent is never an OK disk-free row"
if [ "$rc" -ne 0 ]; then t__pass; else t__fail "python3 absent must not exit clean"; fi

# unhooked, data directory missing: the measuring block runs on the nearest existing parent
rc=0
out="$(docx HARNESS_FAKE_FREE_BYTES= "$BASH_BIN" "$DOCTOR" check --data-dir "$work/missing/a/b" 2>/dev/null)" || rc=$?
t_assert_not_contains "$out" "DEFERRED (tool-absent:python3)" "unhooked run measures with python3"
t_assert_not_contains "$out" "cannot be measured" "missing data directory falls back to an existing parent"
# parity with a direct read: the two reads happen within one second, so a threshold crossing between them
# is the only (negligible) source of a flake
mkdir -p "$work/par"
exp="$(python3 -I -c 'import shutil, sys; print(shutil.disk_usage(sys.argv[1]).free)' "$work/par")"
out="$(docx HARNESS_FAKE_FREE_BYTES= "$BASH_BIN" "$DOCTOR" check --data-dir "$work/par/x/y" 2>/dev/null)" || true
if [ "$exp" -lt 20000000000 ]; then
  t_assert_contains "$out" "FAIL disk-free:" "unhooked row matches the direct read (critical)"
elif [ "$exp" -lt 50000000000 ]; then
  t_assert_contains "$out" "WARN disk-free:" "unhooked row matches the direct read (warning)"
else
  t_assert_not_contains "$out" "disk-free" "unhooked row matches the direct read (healthy)"
fi

# minimal PATH, unhooked: python3 is on the minimal PATH, so the row is measured, not deferred
out="$(docx HARNESS_FAKE_FREE_BYTES= PATH="$minbin" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/min2" 2>/dev/null)" || true
t_assert_not_contains "$out" "DEFERRED (tool-absent:python3)" "minimal PATH measures disk-free"
t_assert_not_contains "$out" "cannot be measured" "minimal PATH measures disk-free without error"

# ---- snapshot
task="$work/task-x"
mkdir -p "$task"
snap="$(docx HARNESS_DRIVER_DIRS="$drv_fx" "$BASH_BIN" "$DOCTOR" --snapshot "$task" 2>/dev/null)"
t_assert_eq "$task/execution/host-capabilities.md" "$snap" "snapshot path"
md="$(cat "$task/execution/host-capabilities.md")"
# shellcheck disable=SC2016 # fixture text is meant literal
t_assert_contains "$md" '`host` profile' "snapshot profile"
t_assert_contains "$md" "| \`git\` | yes |" "snapshot tool table"
t_assert_contains "$md" "| \`fake-unusable\` | no (DEFERRED) |" "snapshot driver table"
t_assert_contains "$md" "Measured 20" "snapshot measured time"
t_assert_exit 2 doc --snapshot "$work/no-such-task"

# ---- project profile discovery on the node, python and none fixtures
disc() { # name -> prints the profile path
  local d="$work/disc-$1"
  mkdir -p "$d"
  cp -R "$FX/projects/$1/." "$d/"
  doc --discover --project-root "$d"
}
pn_path="$(disc node)"
t_assert_eq "$work/disc-node/.tasks/_harness/project-profile.json" "$pn_path" "discover output path"
t_assert_eq discovered "$(jqf "$pn_path" .gates_source)" "node gates source"
t_assert_eq npm "$(jqf "$pn_path" '.rows[] | select(.file == "package.json") | .tool')" "node manifest tool"
want=false
if command -v npm >/dev/null 2>&1; then want=true; fi
t_assert_eq "$want" "$(jqf "$pn_path" '.rows[] | select(.file == "package.json") | .available')" "npm availability matches command -v"
t_assert_eq lint "$(jqf "$pn_path" '.rows[] | select(.file == ".eslintrc.json") | .category')" "eslint config row"
t_assert_eq convention "$(jqf "$pn_path" '.rows[] | select(.file == "README.md") | .category')" "readme row"
pp_path="$(disc python)"
t_assert_eq python3 "$(jqf "$pp_path" '.rows[] | select(.file == "pyproject.toml") | .tool')" "python manifest tool"
t_assert_eq ruff "$(jqf "$pp_path" '.rows[] | select(.file == "ruff.toml") | .tool')" "ruff config row"
pz_path="$(disc none)"
t_assert_eq builtin "$(jqf "$pz_path" .gates_source)" "none gates source"
t_assert_eq 0 "$(jqf "$pz_path" '.rows | length')" "none has no rows"
t_assert_eq "test -f|bash -n|jq empty|python3 -m py_compile|grep -q" "$(jqf "$pz_path" '[.builtin_gates[].command] | join("|")')" "builtin gate list"
t_assert_exit 2 doc --discover
# shellcheck disable=SC2015 # t__pass only increments a counter and cannot fail, so t__fail runs only when the test is false
[ ! -e "$FX/projects/none/.tasks" ] && t__pass || t__fail "discover must not write into the fixtures"

# ---- cli-pins rows, srt line and no settings written
# mkpins <name> <json or ->: a scratch plugin root holding only the pin list ('-' writes no list file)
mkpins() {
  mkdir -p "$work/pr-$1/docs/templates"
  if [ "$2" != "-" ]; then printf '%s' "$2" >"$work/pr-$1/docs/templates/cli-pins.json"; fi
}
# mkbin <dir> <name> <body>: an executable stand-in written into its own directory
mkbin() {
  mkdir -p "$1"
  printf '#!/usr/bin/env bash\n%s\n' "$3" >"$1/$2"
  chmod +x "$1/$2"
}
# pcheck <env assignments only>: runs check; PINS_ROOT (empty means the shipped list) is the only way to pass a plugin root
PINS_ROOT=
PINS_RC=0
PINS_OUT=
pcheck() {
  PINS_RC=0
  PINS_OUT="$(docx "$@" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/pins-data" ${PINS_ROOT:+--plugin-root "$PINS_ROOT"} 2>&1)" || PINS_RC=$?
}
mkbin "$work/codexbin" codex 'echo "0.9.9 (Codex)"'
mkbin "$work/srtbin" srt 'exit 0'
pins_list="docs/templates/cli-pins.json"
codex_gone='DEFERRED (tool-absent:codex): harness-doctor check'

# listed claude on the shipped list
PINS_ROOT=
pcheck FAKE_CLAUDE_VERSION=2.1.346
t_assert_contains "$PINS_OUT" "OK cli-pins: claude 2.1.346 (Claude Code) is in the pinned list" "listed claude gives an OK row"
t_assert_not_contains "$PINS_OUT" "WARN cli-pins: claude" "listed claude gives no WARN row"
t_assert_eq 0 "$PINS_RC" "listed claude exits 0"

# the newer listed claude on the shipped list
PINS_ROOT=
pcheck FAKE_CLAUDE_VERSION=2.1.354
t_assert_contains "$PINS_OUT" "OK cli-pins: claude 2.1.354 (Claude Code) is in the pinned list" "the newer listed claude gives an OK row"
t_assert_not_contains "$PINS_OUT" "WARN cli-pins: claude" "the newer listed claude gives no WARN row"
t_assert_eq 0 "$PINS_RC" "the newer listed claude exits 0"

# unlisted claude on the shipped list
for v in 2.1.322 2.1.200; do
  PINS_ROOT=
  pcheck FAKE_CLAUDE_VERSION="$v"
  t_assert_contains "$PINS_OUT" "WARN cli-pins: claude $v (Claude Code) is not in the pinned list" "unlisted claude $v gives a WARN row"
  t_assert_contains "$PINS_OUT" "$pins_list" "unlisted claude $v names the list"
  t_assert_not_contains "$PINS_OUT" "OK cli-pins: claude" "unlisted claude $v gives no OK row"
  t_assert_eq 0 "$PINS_RC" "unlisted claude $v exits 0"
done

# codex absent, present and unlisted, present and listed
PINS_ROOT=
pcheck PATH="$fakebin:$minbin"
t_assert_contains "$PINS_OUT" "$codex_gone" "codex absent gives the DEFERRED line"
t_assert_not_contains "$PINS_OUT" "cli-pins: codex" "codex absent gives no codex row"
t_assert_eq 0 "$PINS_RC" "codex absent exits 0"
pcheck PATH="$work/codexbin:$fakebin:$minbin"
t_assert_contains "$PINS_OUT" "WARN cli-pins: codex 0.9.9 (Codex) is not in the pinned list" "unlisted codex gives a WARN row"
t_assert_not_contains "$PINS_OUT" "$codex_gone" "codex present gives no DEFERRED line"
t_assert_eq 0 "$PINS_RC" "unlisted codex exits 0"
mkpins both '{"schema":1,"pins":[{"cli":"Claude Code","versions":["2.1.346"]},{"cli":"Codex","versions":["0.9.9"]}]}'
PINS_ROOT="$work/pr-both"
pcheck FAKE_CLAUDE_VERSION=2.1.346 PATH="$work/codexbin:$fakebin:$minbin"
t_assert_contains "$PINS_OUT" "OK cli-pins: codex 0.9.9 (Codex) is in the pinned list" "listed codex gives an OK row"
t_assert_contains "$PINS_OUT" "OK cli-pins: claude 2.1.346 (Claude Code) is in the pinned list" "listed claude beside codex gives an OK row"
t_assert_eq 0 "$PINS_RC" "listed codex exits 0"

# claude absent
PINS_ROOT=
pcheck PATH="$minbin"
t_assert_contains "$PINS_OUT" "DEFERRED (tool-absent:claude): harness-doctor check" "claude absent gives the DEFERRED line"
t_assert_not_contains "$PINS_OUT" "OK cli-pins" "claude absent gives no OK row"
t_assert_eq 0 "$PINS_RC" "claude absent exits 0"

# unusable pin list: empty file, malformed file, missing file
mkpins empty ''
mkpins broken '{'
mkpins missing -
for n in empty broken missing; do
  PINS_ROOT="$work/pr-$n"
  pcheck
  t_assert_contains "$PINS_OUT" "WARN cli-pins: claude pin list unusable" "unusable list ($n) gives a WARN row"
  t_assert_contains "$PINS_OUT" "$pins_list" "unusable list ($n) names the list"
  t_assert_contains "$PINS_OUT" "cannot read pin list" "unusable list ($n) says why"
  t_assert_not_contains "$PINS_OUT" "OK cli-pins" "unusable list ($n) gives no OK row"
  t_assert_eq 0 "$PINS_RC" "unusable list ($n) exits 0"
done

# python3 absent: one DEFERRED line with the command, no OK row, and the run does not exit clean
PINS_ROOT=
pcheck PATH="$nopy:$fakebin"
t_assert_contains "$PINS_OUT" "DEFERRED (tool-absent:python3): python3 -I -c" "python3 absent gives the cli-pins DEFERRED line"
t_assert_contains "$PINS_OUT" "# cli-pins" "python3 absent line is tagged for cli-pins"
t_assert_not_contains "$PINS_OUT" "OK cli-pins" "python3 absent gives no OK cli-pins row"
if [ "$PINS_RC" -ne 0 ]; then t__pass; else t__fail "python3 absent must not exit clean with the cli-pins DEFERRED line"; fi

# srt present and absent
PINS_ROOT=
pcheck PATH="$work/srtbin:$fakebin:$minbin"
t_assert_contains "$PINS_OUT" "OK srt: $work/srtbin/srt" "srt present gives an OK line with the path"
t_assert_eq 0 "$PINS_RC" "srt present exits 0"
pcheck PATH="$fakebin:$minbin"
t_assert_contains "$PINS_OUT" "DEFERRED (tool-absent:srt): command -v srt" "srt absent gives the DEFERRED line"
t_assert_not_contains "$PINS_OUT" "OK srt" "srt absent gives no OK line"
t_assert_eq 0 "$PINS_RC" "srt absent exits 0"

# check writes no settings file: a seeded scratch file stays as it was, an empty HOME stays empty
PINS_ROOT=
setpath="$work/codexbin:$work/srtbin:$fakebin:$minbin"
mkdir -p "$work/sethome/.claude" "$work/emptyhome"
printf '%s' '{"env":{"KEEP":"1"}}' >"$work/sethome/.claude/settings.json"
set_before="$(find "$work/sethome" -type f | sort)"
set_content="$(cat "$work/sethome/.claude/settings.json")"
pcheck HOME="$work/sethome" PATH="$setpath"
t_assert_eq "$set_content" "$(cat "$work/sethome/.claude/settings.json")" "check leaves a seeded settings file as it was"
t_assert_eq "$set_before" "$(find "$work/sethome" -type f | sort)" "check adds and removes no file under a seeded HOME"
empty_before="$(find "$work/emptyhome" | sort)"
pcheck HOME="$work/emptyhome" PATH="$setpath"
t_assert_eq "$empty_before" "$(find "$work/emptyhome" | sort)" "check adds nothing under an empty HOME"
t_assert_eq "" "$(find "$work/emptyhome" -name 'settings*')" "check writes no settings file under an empty HOME"
if [ ! -e "$work/emptyhome/.claude" ]; then t__pass; else t__fail "no .claude directory appears under an empty HOME"; fi

# ---- stream-logs rows
# mkfile <path> <bytes>: a zero-filled file of the given size, parent directories created
mkfile() {
  mkdir -p "${1%/*}"
  dd if=/dev/zero of="$1" bs="$2" count=1 2>/dev/null
}
# blk <files...>: allocated bytes (blocks times 512) summed over the files, never read from a literal
blk() {
  python3 -I -c 'import os, sys; print(sum(os.lstat(p).st_blocks * 512 for p in sys.argv[1:]))' "$@"
}
# sums <dir...>: the sorted checksum list of every regular file below the directories
sums() {
  find "$@" -type f | sort | while IFS= read -r f; do shasum -a 256 "$f"; done
}
# scheck <root|-> <env assignments...>: runs check; '-' passes no --project-root; sets SL_RC and SL_OUT
SL_RC=0
SL_OUT=
scheck() {
  local sl_root="$1"
  shift
  SL_RC=0
  if [ "$sl_root" = "-" ]; then
    SL_OUT="$(docx "$@" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/sl-data" 2>&1)" || SL_RC=$?
  else
    SL_OUT="$(docx "$@" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/sl-data" --project-root "$sl_root" 2>&1)" || SL_RC=$?
  fi
}

slp="$work/sl/proj"
sl_ua="$slp/.tasks/job-a/execution/unattended"
sl_nt="$slp/.night/2026-01-01"
mkfile "$sl_ua/stage-a.stdout.jsonl" 20000
mkfile "$sl_ua/stage-a.stderr.txt" 1
mkfile "$sl_ua/probe log.txt" 5000
mkfile "$sl_ua/sub/deep.txt" 300
mkfile "$work/sl/outside/big.bin" 200000
mkfile "$work/sl/outside2/unattended/big.bin" 200000
ln -s "$work/sl/outside/big.bin" "$sl_ua/link-out"
mkfile "$sl_nt/card-x.stdout.jsonl" 5000
mkfile "$sl_nt/card-x.stderr.txt" 1
mkfile "$slp/.night/.DS_Store" 10
ln -s "$work/sl/outside" "$slp/.night/2026-01-03"
mkdir -p "$slp/.tasks/job-c"
ln -s "$work/sl/outside2" "$slp/.tasks/job-c/execution"
ln -s "$work/sl/missing" "$slp/.night/2026-01-04"

exp_a="$(blk "$sl_ua/stage-a.stdout.jsonl" "$sl_ua/stage-a.stderr.txt" "$sl_ua/probe log.txt" "$sl_ua/sub/deep.txt")"
exp_n="$(blk "$sl_nt/card-x.stdout.jsonl" "$sl_nt/card-x.stderr.txt")"
exp_big="$(blk "$work/sl/outside/big.bin")"
real_out="$(cd "$work/sl/outside" && pwd -P)"
before_sums="$(sums "$slp/.tasks" "$slp/.night" "$work/sl/outside" "$work/sl/outside2")"
before_tree="$(find "$slp" "$work/sl/outside" "$work/sl/outside2" | sort)"

# baseline: an empty project prints the none-found row; its exit code is the reference
scheck "$noproj"
sl_base_rc="$SL_RC"
t_assert_contains "$SL_OUT" "OK stream-logs: none found under $noproj" "empty project gives the none-found row"
t_assert_not_contains "$SL_OUT" "total " "empty project gives no total row"

scheck "$slp"
t_assert_contains "$SL_OUT" "OK stream-logs: .tasks/job-a/execution/unattended: $exp_a bytes allocated (4 files)" "first stream directory row with its allocated size"
t_assert_contains "$SL_OUT" "OK stream-logs: .night/2026-01-01: $exp_n bytes allocated (2 files)" "second stream directory row with its allocated size"
t_assert_contains "$SL_OUT" "OK stream-logs: total $((exp_a + exp_n)) bytes allocated in 2 directories" "total counts only the two inside directories"
t_assert_contains "$SL_OUT" "WARN stream-logs: .night/2026-01-03 resolves to $real_out outside the project root; skipped, size not counted" "symlink to an outside directory is skipped with its real path"
t_assert_contains "$SL_OUT" "WARN stream-logs: .tasks/job-c/execution/unattended resolves to" "linked execution directory is reported"
t_assert_contains "$SL_OUT" "WARN stream-logs: .night/2026-01-04" "dangling symlink is reported"
t_assert_eq 3 "$(printf '%s\n' "$SL_OUT" | grep -c 'stream-logs: .*skipped')" "exactly three skipped rows"
t_assert_not_contains "$SL_OUT" "FAIL stream-logs" "no stream-logs row is a FAIL"
t_assert_not_contains "$SL_OUT" "none found" "found directories give no none-found row"
if [ "$exp_a" -gt "$exp_n" ]; then t__pass; else t__fail "the larger directory must show the larger allocated size"; fi
t_assert_not_contains "$SL_OUT" "total $((exp_a + exp_n + exp_big)) " "outside file size is not counted"
t_assert_eq "$sl_base_rc" "$SL_RC" "stream-logs rows never change the exit code"

# nothing is removed or rewritten
t_assert_eq "$before_sums" "$(sums "$slp/.tasks" "$slp/.night" "$work/sl/outside" "$work/sl/outside2")" "checksums of every file under the fixture directories unchanged"
t_assert_eq "$before_tree" "$(find "$slp" "$work/sl/outside" "$work/sl/outside2" | sort)" "no file, symlink or directory added or removed"

# root fallback: no --project-root, the root comes from the environment
scheck - HARNESS_PROJECT_ROOT="$slp"
t_assert_contains "$SL_OUT" "OK stream-logs: .tasks/job-a/execution/unattended: $exp_a bytes allocated (4 files)" "root fallback measures the environment root"
t_assert_eq "$sl_base_rc" "$SL_RC" "root fallback keeps the exit code"

# unresolved root: the home directory is refused by the root resolver
(
  cd "$fakehome"
  scheck - HARNESS_PROJECT_ROOT=
  printf '%s' "$SL_RC" >"$work/sl-rc"
  printf '%s' "$SL_OUT" >"$work/sl-out"
)
t_assert_contains "$(cat "$work/sl-out")" "WARN stream-logs: project root cannot be resolved" "unresolved root gives one WARN row"
t_assert_eq "$sl_base_rc" "$(cat "$work/sl-rc")" "unresolved root keeps the exit code"
scheck "$work/sl/not-a-dir"
t_assert_contains "$SL_OUT" "project root $work/sl/not-a-dir is not a directory; skipped" "missing root directory is reported"

# python3 absent: DEFERRED with the exact command, never an OK row
rc=0
out="$(docx HARNESS_FAKE_FREE_BYTES= PATH="$nopy" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/sl-nopy" --project-root "$slp" 2>/dev/null)" || rc=$?
t_assert_contains "$out" "DEFERRED (tool-absent:python3): harness-doctor check  # stream-logs" "python3 absent defers the stream-logs rows"
t_assert_not_contains "$out" "OK stream-logs" "python3 absent gives no OK stream-logs row"

# measurement failure: a python3 that fails gives one WARN row
mkbin "$work/badpy" python3 'exit 1'
scheck "$slp" PATH="$work/badpy:$fakebin:$minbin"
t_assert_contains "$SL_OUT" "WARN stream-logs: stream log sizes cannot be measured; skipped" "failing python3 gives one WARN row"
t_assert_not_contains "$SL_OUT" "OK stream-logs" "failing python3 gives no OK stream-logs row"

# ---- codex-logs rows
# Scratch PATH directories: cxtools holds du and sort, dutools holds du only.
cxtools="$work/cxtools"
dutools="$work/dutools"
mkdir -p "$cxtools" "$dutools"
for t in du sort; do
  src="$(command -v "$t" 2>/dev/null || true)"
  [ -n "$src" ] || continue
  ln -s "$src" "$cxtools/$t"
  if [ "$t" = du ]; then ln -s "$src" "$dutools/$t"; fi
done
cxpath="$work/codexbin:$fakebin:$minbin:$cxtools"
nocxpath="$fakebin:$minbin"
mkbin "$work/baddu" du 'exit 1'

# cxkb <path>: expected allocated bytes of a path, taken from du after the files exist
cxkb() { printf '%s' "$(($(du -sk "$1" | cut -f1) * 1024))"; }
# cxrun <env assignments...>: runs check with the scratch data directory; sets CX_RC and CX_OUT; CX_ALL collects every output
CX_RC=0
CX_OUT=
CX_ALL=
cxrun() {
  CX_RC=0
  CX_OUT="$(docx "$@" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/cx-data" 2>&1)" || CX_RC=$?
  CX_ALL="$CX_ALL
$CX_OUT"
}

# the scratch tree is built with real bytes, never sparse
cx="$work/cx/home"
mkfile "$cx/sessions/a.bin" 400000
mkfile "$cx/state.db" 300000
mkfile "$cx/logstore/b.bin" 200000
mkfile "$cx/tiny/c.bin" 100000
mkfile "$cx/.cache/d.bin" 50000
case "$work" in
  *sessions* | *state.db* | *logstore* | *tiny* | *alpha* | *bravo* | *charlie* | *delta*) t__fail "the scratch path must not contain a fixture entry name: $work" ;;
  *) t__pass ;;
esac
cx_before_sums="$(sums "$cx")"
cx_before_tree="$(find "$cx" | sort)"

# baseline: megabytes of data under the default threshold give no row
cxrun CODEX_HOME="$cx" PATH="$cxpath"
cx_base_rc="$CX_RC"
t_assert_not_contains "$CX_OUT" "codex-logs" "small CODEX_HOME under the default threshold gives no row"

# exact boundary: at the threshold warns, one above stays silent
cx_total="$(cxkb "$cx")"
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES="$cx_total" PATH="$cxpath"
t_assert_contains "$CX_OUT" "WARN codex-logs:" "size equal to the threshold warns"
t_assert_contains "$CX_OUT" "holds $cx_total bytes allocated" "the row carries the allocated size"
t_assert_not_contains "$CX_OUT" "FAIL codex-logs" "the codex-logs row is never a FAIL"
t_assert_eq "$cx_base_rc" "$CX_RC" "codex-logs warning keeps the exit code"
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES="$((cx_total + 1))" PATH="$cxpath"
t_assert_not_contains "$CX_OUT" "codex-logs" "size one byte under the threshold gives no row"
t_assert_eq "$cx_base_rc" "$CX_RC" "codex-logs silence keeps the exit code"
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES="$(printf '%012d' "$cx_total")" PATH="$cxpath"
t_assert_contains "$CX_OUT" "holds $cx_total bytes allocated" "a leading-zero hook value is read as decimal"

# itemisation: the three largest entries, largest first, in bytes
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$cxpath"
cx_s1="$(cxkb "$cx/sessions")"
cx_s2="$(cxkb "$cx/state.db")"
cx_s3="$(cxkb "$cx/logstore")"
t_assert_contains "$CX_OUT" "largest: sessions $cx_s1 bytes, state.db $cx_s2 bytes, logstore $cx_s3 bytes" "the row names the three largest entries in order"
t_assert_not_contains "$CX_OUT" "tiny" "the fourth entry is not named"
t_assert_not_contains "$CX_OUT" ".cache" "a smaller hidden entry is not named"
t_assert_not_contains "$CX_OUT" "FAIL codex-logs" "itemised row is not a FAIL"

# the card configuration: exactly four sub-directories
cx4="$work/cx/four"
mkfile "$cx4/alpha/f.bin" 400000
mkfile "$cx4/bravo/f.bin" 300000
mkfile "$cx4/charlie/f.bin" 200000
mkfile "$cx4/delta/f.bin" 100000
cxrun CODEX_HOME="$cx4" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$cxpath"
t_assert_contains "$CX_OUT" "largest: alpha $(cxkb "$cx4/alpha") bytes, bravo $(cxkb "$cx4/bravo") bytes, charlie $(cxkb "$cx4/charlie") bytes" "four sub-directories give the three largest"
t_assert_not_contains "$CX_OUT" "delta" "the smallest of four is not named"

# dot entries are measured and itemised
cxh="$work/cx/hidden"
mkfile "$cxh/.big.bin" 500000
mkfile "$cxh/x/y.bin" 100000
cxrun CODEX_HOME="$cxh" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$cxpath"
t_assert_contains "$CX_OUT" "largest: .big.bin $(cxkb "$cxh/.big.bin") bytes" "a hidden entry leads the list when it is the largest"

# the default threshold is 1 GB in the doctor
if grep -q -- '1000000000' "$DOCTOR"; then t__pass; else t__fail "the doctor holds no 1000000000 default threshold"; fi
t_assert_eq 1 "$(grep -c -- '^CODEX_WARN_BYTES=1000000000$' "$DOCTOR")" "the default threshold line appears once"

# codex absent: one DEFERRED line, no codex-logs row, exit 0
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$nocxpath"
t_assert_contains "$CX_OUT" "$codex_gone" "codex absent gives the DEFERRED line"
t_assert_eq 1 "$(printf '%s\n' "$CX_OUT" | grep -c -F -- "$codex_gone")" "codex absent gives the DEFERRED line exactly once"
t_assert_not_contains "$CX_OUT" "WARN codex-logs" "codex absent gives no WARN codex-logs row"
t_assert_not_contains "$CX_OUT" "OK codex-logs" "codex absent gives no OK codex-logs row"
t_assert_not_contains "$CX_OUT" "FAIL codex-logs" "codex absent gives no FAIL codex-logs row"
t_assert_eq 0 "$CX_RC" "codex absent exits 0"
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$nopy:$fakebin"
t_assert_eq 1 "$(printf '%s\n' "$CX_OUT" | grep -c -F -- "$codex_gone")" "codex and python3 absent give the DEFERRED line exactly once"
t_assert_not_contains "$CX_OUT" "WARN codex-logs" "codex and python3 absent give no WARN codex-logs row"
t_assert_not_contains "$CX_OUT" "OK codex-logs" "codex and python3 absent give no OK codex-logs row"
t_assert_not_contains "$CX_OUT" "FAIL codex-logs" "codex and python3 absent give no FAIL codex-logs row"
cxrun CODEX_HOME="$cx" PATH="$nocxpath"
cx_nohook_rc="$CX_RC"
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=abc PATH="$nocxpath"
t_assert_eq "$cx_nohook_rc" "$CX_RC" "an invalid hook value is ignored when codex is absent"

# missing home and a regular file instead of a directory: one WARN row, nothing created
cxrun CODEX_HOME="$work/cx/none" PATH="$cxpath"
t_assert_contains "$CX_OUT" "WARN codex-logs:" "a missing CODEX_HOME gives a WARN row"
t_assert_contains "$CX_OUT" "is not a directory; skipped" "a missing CODEX_HOME says it is skipped"
t_assert_not_contains "$CX_OUT" "OK codex-logs" "a missing CODEX_HOME gives no OK row"
t_assert_eq "$cx_base_rc" "$CX_RC" "a missing CODEX_HOME keeps the exit code"
cxrun CODEX_HOME="$work/cx/none" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$cxpath"
t_assert_contains "$CX_OUT" "is not a directory; skipped" "a missing CODEX_HOME with the hook says it is skipped"
t_assert_eq "$cx_base_rc" "$CX_RC" "a missing CODEX_HOME with the hook keeps the exit code"
if [ ! -e "$work/cx/none" ]; then t__pass; else t__fail "check must not create a missing CODEX_HOME"; fi
mkfile "$work/cx/afile" 10
cxrun CODEX_HOME="$work/cx/afile" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$cxpath"
t_assert_contains "$CX_OUT" "WARN codex-logs:" "a regular file as CODEX_HOME gives a WARN row"
t_assert_contains "$CX_OUT" "is not a directory; skipped" "a regular file as CODEX_HOME says it is skipped"
t_assert_not_contains "$CX_OUT" "OK codex-logs" "a regular file as CODEX_HOME gives no OK row"
t_assert_eq "$cx_base_rc" "$CX_RC" "a regular file as CODEX_HOME keeps the exit code"

# default home: CODEX_HOME is cleared by docx, so the row names HOME/.codex
mkfile "$work/cx/h2/.codex/x.bin" 200000
cxrun HOME="$work/cx/h2" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$cxpath"
t_assert_contains "$CX_OUT" "$work/cx/h2/.codex" "the default home is HOME/.codex"

# symlinked home: the size is that of the target
ln -s "$cx" "$work/cx/link"
cxrun CODEX_HOME="$work/cx/link" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$cxpath"
t_assert_contains "$CX_OUT" "holds $cx_total bytes allocated" "a symlinked CODEX_HOME is measured through the link"

# absent and failing tools: tagged DEFERRED lines and a WARN row, exit code unchanged
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$work/codexbin:$fakebin:$minbin"
t_assert_contains "$CX_OUT" "DEFERRED (tool-absent:du): " "du absent gives a tagged DEFERRED line"
t_assert_contains "$CX_OUT" "# codex-logs" "du absent line is tagged for codex-logs"
t_assert_not_contains "$CX_OUT" "OK codex-logs" "du absent gives no OK row"
t_assert_eq "$cx_base_rc" "$CX_RC" "du absent keeps the exit code"
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$work/codexbin:$fakebin:$minbin:$dutools"
t_assert_contains "$CX_OUT" "DEFERRED (tool-absent:sort): " "sort absent gives a tagged DEFERRED line"
t_assert_not_contains "$CX_OUT" "OK codex-logs" "sort absent gives no OK row"
t_assert_eq "$cx_base_rc" "$CX_RC" "sort absent keeps the exit code"
cxrun CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=1 PATH="$work/baddu:$work/codexbin:$fakebin:$minbin:$cxtools"
t_assert_contains "$CX_OUT" "WARN codex-logs: size of $cx cannot be measured; skipped" "a failing du gives one WARN row"
t_assert_not_contains "$CX_OUT" "OK codex-logs" "a failing du gives no OK row"
t_assert_eq "$cx_base_rc" "$CX_RC" "a failing du keeps the exit code"

# invalid hook values are usage errors
t_assert_exit 2 docx CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=abc PATH="$cxpath" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/cx-data"
t_assert_exit 2 docx CODEX_HOME="$cx" HARNESS_FAKE_CODEX_WARN_BYTES=1234567890123456789 PATH="$cxpath" "$BASH_BIN" "$DOCTOR" check --data-dir "$work/cx-data"

# no side effects: contents and tree unchanged, no .codex under the fake HOME
t_assert_eq "$cx_before_sums" "$(sums "$cx")" "checksums of every file under CODEX_HOME unchanged"
t_assert_eq "$cx_before_tree" "$(find "$cx" | sort)" "no file or directory added or removed under CODEX_HOME"
if [ ! -e "$fakehome/.codex" ]; then t__pass; else t__fail "check must not create a .codex directory under the fake HOME"; fi
t_assert_not_contains "$CX_ALL" "FAIL codex-logs" "no codex-logs row is ever a FAIL"

t_summary
