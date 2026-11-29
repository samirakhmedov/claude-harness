#!/usr/bin/env bash
# Tests for the sbx profile assets under plugins/harness/profiles/sbx: syntax of the scripts, the
# profile guard of provision.sh (exit 3 outside Linux + sbx), the fixed-text notification of
# watch-status.sh, and the MOVED.txt manifest. Only the profiles/sbx targets of MOVED.txt are
# checked for existence; the other targets are asserted as text lines of MOVED.txt and nothing
# outside profiles/sbx is read here.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

plugin="$repo_root/plugins/harness"
sbx="$plugin/profiles/sbx"
work="$(t_tmpdir)"

# --- syntax -----------------------------------------------------------------------------------
for f in host/android-emulator-host.sh host/preflight.sh host/watch-status.sh provision/provision.sh; do
  t_assert_exit 0 bash -n "$sbx/$f"
done

# --- fake uname on PATH: provision.sh and watch-status.sh read the OS from uname -s ---------------
fakebin="$work/fakebin"
mkdir -p "$fakebin"
cat >"$fakebin/uname" <<'FAKE'
#!/usr/bin/env bash
if [ "${1:-}" = "-s" ]; then
  printf '%s\n' "$FAKE_UNAME_S"
  exit 0
fi
exec /usr/bin/uname "$@"
FAKE
chmod +x "$fakebin/uname"
manifest="$work/manifest"
mkdir -p "$manifest"

# run_prov <fake-os> <marker yes|no>: provision.sh --check against an empty manifest directory.
run_prov() {
  local os="$1" marker="$2"
  if [ "$marker" = yes ]; then
    env -u HARNESS_PROFILE FAKE_UNAME_S="$os" IS_SANDBOX=1 SANDBOX_NAME=test-vm PATH="$fakebin:$PATH" \
      bash "$sbx/provision/provision.sh" --check --manifest-dir "$manifest" 2>&1
  else
    env -u HARNESS_PROFILE -u IS_SANDBOX -u SANDBOX_NAME FAKE_UNAME_S="$os" PATH="$fakebin:$PATH" \
      bash "$sbx/provision/provision.sh" --check --manifest-dir "$manifest" 2>&1
  fi
}

rc=0
out="$(run_prov Darwin yes)" || rc=$?
t_assert_eq 3 "$rc" "provision.sh on a non-Linux host exits 3"
t_assert_contains "$out" "not applicable on Darwin" "provision.sh names the OS"

rc=0
out="$(run_prov Linux no)" || rc=$?
t_assert_eq 3 "$rc" "provision.sh on Linux without the sbx marker exits 3"
t_assert_contains "$out" "not applicable" "provision.sh refuses outside the sbx profile"

# Linux with the marker passes the profile guard; the later result depends on dpkg, so only the refusal text is checked.
rc=0
out="$(run_prov Linux yes)" || rc=$?
t_assert_not_contains "$out" "not applicable" "provision.sh passes the guard in the sbx profile"

rc=0
bash "$sbx/provision/provision.sh" >/dev/null 2>&1 || rc=$?
t_assert_eq 2 "$rc" "provision.sh without a mode is a usage error"

# --- watch-status.sh: fixed notification text, never file content ------------------------------------
task="$work/task"
mkdir -p "$task/execution/unattended"
printf 'STATE: PARKED\nsecret-looking-line $(touch %s/pwned)\n' "$work" >"$task/execution/unattended/STATUS.md"
rc=0
out="$(FAKE_UNAME_S=Linux PATH="$fakebin:$PATH" bash "$sbx/host/watch-status.sh" "$task" --once 2>&1)" || rc=$?
t_assert_eq 0 "$rc" "watch-status.sh --once exits 0"
t_assert_contains "$out" "STATE: PARKED" "watch-status.sh prints the state"
t_assert_contains "$out" "The sandbox run needs you. Check the run status." "watch-status.sh prints the fixed text off macOS"
t_assert_not_contains "$out" "secret-looking-line" "watch-status.sh never prints file content beyond the state"
t_assert_eq "no" "$([ -e "$work/pwned" ] && echo yes || echo no)" "watch-status.sh executes no file content"

# --- no legacy paths inside the profile (MOVED.txt is the one file that names them) -------------------
hits="$(grep -rnE 'resources/sbx|\.agents/' "$sbx" --exclude=MOVED.txt || true)"
t_assert_eq "" "$hits" "no stale legacy path in the sbx assets"

# --- MOVED.txt ----------------------------------------------------------------------------------------
moved="$sbx/MOVED.txt"
t_assert_exit 0 test -s "$moved"
moved_text="$(cat "$moved")"
tab="$(printf '\t')"
n=0
while IFS= read -r line || [ -n "$line" ]; do
  [ -n "$line" ] || continue
  n=$((n + 1))
  old="${line%%"$tab"*}"
  new="${line#*"$tab"}"
  if [ "$old" = "$line" ] || [ -z "$new" ] || [ -z "$old" ]; then
    t_assert_eq "old<TAB>new" "$line" "MOVED.txt line $n has two tab-separated fields"
    continue
  fi
  # valid until part 43: the legacy tree is deleted at the cutover
  if [ -d "$repo_root/resources/sbx" ]; then
    t_assert_exit 0 test -e "$repo_root/$old"
  fi
  case "$new" in
    DROPPED) ;;
    profiles/sbx/*) t_assert_exit 0 test -e "$plugin/$new" ;;
    *) ;;
  esac
done <"$moved"
t_assert_eq 13 "$n" "MOVED.txt has one line per moved file"

# The Android targets are written by another part: only their presence in MOVED.txt is asserted.
t_assert_contains "$moved_text" "packs/android/sbx/adb-connect.sh" "MOVED lists the adb-connect target"
t_assert_contains "$moved_text" "packs/android/sbx/net-preflight.sh" "MOVED lists the net-preflight target"
t_assert_contains "$moved_text" "packs/android/toolchains/android-linux-sbx.md" "MOVED lists the toolchain note target"

# tools.lock is a byte-identical copy of the legacy manifest (valid until part 43)
if [ -f "$repo_root/resources/sbx/provision/tools.lock" ]; then
  t_assert_exit 0 cmp -s "$repo_root/resources/sbx/provision/tools.lock" "$sbx/provision/tools.lock"
fi

t_summary
