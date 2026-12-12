#!/usr/bin/env bash
# Tests for the default data directory: every resolver (cap_data_dir, harness-setup, harness-doctor,
# harness-guard, harness-inbox, harness-lock, harness-status, drv_home) uses
# ${XDG_STATE_HOME:-$HOME/.local/state}/harness, HARNESS_HOME wins over XDG_STATE_HOME, the doctor
# reports the old location with a WARN old-home row without touching it, lib.sh neutralises
# XDG_STATE_HOME, the owner note in migration.md is complete (checked against planted failing
# copies) and the testing plugin stays pinned at 0.1.0. Every run uses a scratch HOME and PATH stubs;
# nothing touches the real home directory, a device or the network.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

BASH_BIN="${BASH:-bash}"
BIN="$root/plugins/harness/bin"
FX="$here/fixtures/status"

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

# rh <scratch-home> [VAR=value ...] -- <command...>: clean harness environment, scratch HOME, fake PATH.
rh() {
  local h="$1" envs=()
  shift
  while [ "$1" != "--" ]; do
    envs[${#envs[@]}]="$1"
    shift
  done
  shift
  env -u HARNESS_HOME -u XDG_STATE_HOME -u HARNESS_PROFILE -u IS_SANDBOX -u SANDBOX_NAME \
    -u CLAUDE_PLUGIN_DATA -u HARNESS_DRIVER_DIRS -u HARNESS_FAKE_NOW -u HARNESS_FAKE_HOSTNAME \
    -u HARNESS_FAKE_UNAME_S -u HARNESS_MIN_CLAUDE -u ASSUME_YES -u HARNESS_LEASE_BIN -u HARNESS_TASK_DIR \
    HOME="$h" PATH="$fakebin:$PATH" ${envs[@]+"${envs[@]}"} "$@"
}

# stub lease tool for the pool block of harness-status
mkdir -p "$work/plug/bin" "$work/plug/drivers"
cat >"$work/plug/bin/harness-lease" <<'LEASE'
#!/bin/sh
if [ "$1" = board ]; then
  echo "capacity 2 of 4"
  echo "queue empty"
  exit 0
fi
exit 2
LEASE
chmod +x "$work/plug/bin/harness-lease"

# scenario <name> <expected-root> [VAR=value ...]: one assertion per resolver.
scenario() {
  local name="$1" want="$2" h p td out rc
  shift 2
  h="$work/$name/home"
  p="$work/$name/proj"
  mkdir -p "$h" "$p"

  # a. cap_data_dir
  # shellcheck disable=SC2016 # the script text is meant literal for the child shell
  out="$(rh "$h" "$@" -- "$BASH_BIN" -c '. "$1/plugins/harness/lib/portable.sh"; . "$1/plugins/harness/lib/capabilities.sh"; cap_data_dir' _ "$root" 2>/dev/null || true)"
  t_assert_eq "$want" "$out" "$name cap_data_dir"

  # b. harness-setup
  rh "$h" "$@" -- "$BASH_BIN" "$BIN/harness-setup" bootstrap --project-root "$p" >/dev/null 2>&1 || true
  t_assert_eq "yes" "$([ -f "$want/setup-state.json" ] && echo yes || echo no)" "$name harness-setup"

  # c. harness-doctor write
  out="$(rh "$h" "$@" -- "$BASH_BIN" "$BIN/harness-doctor" write 2>/dev/null || true)"
  t_assert_eq "$want/host-capabilities.json" "$out" "$name harness-doctor"

  # d. harness-guard bypass log
  rh "$h" "$@" HARNESS_GUARD=off -- "$BASH_BIN" "$BIN/harness-guard" </dev/null >/dev/null 2>&1 || true
  t_assert_eq "yes" "$([ -s "$want/guard.log" ] && echo yes || echo no)" "$name harness-guard"

  # e. harness-inbox apply refused by a held lane lock under the default locks directory
  td="$work/$name/task"
  mkdir -p "$td/research" "$td/execution/unattended" "$want/locks/lane-x.lock"
  printf 'Owner ledger\n' >"$td/research/answers.md"
  printf '{"status":"executing"}\n' >"$td/state.json"
  printf 'STATE: PARKED\n' >"$td/execution/unattended/STATUS.md"
  printf '%s\n' "$$" >"$want/locks/lane-x.lock/pid"
  rc=0
  out="$(rh "$h" "$@" -- "$BIN/harness-inbox" apply --task-dir "$td" 2>&1)" || rc=$?
  t_assert_eq 5 "$rc" "$name harness-inbox exit"
  t_assert_contains "$out" "lane-x.lock" "$name harness-inbox"
  printf '999999\n' >"$want/locks/lane-x.lock/pid"

  # f. harness-lock default scope
  rc=0
  # shellcheck disable=SC2016 # the script text is meant literal for the child shell
  rh "$h" "$@" -- "$BIN/harness-lock" probe -- sh -c 'test -d "$1/locks/probe.lock"' _ "$want" >/dev/null 2>&1 || rc=$?
  t_assert_eq 0 "$rc" "$name harness-lock"
  t_assert_eq "yes" "$([ -d "$want/locks" ] && echo yes || echo no)" "$name harness-lock locks dir"

  # g. harness-status finds the pool through the registry under the data directory
  mkdir -p "$work/$name/tree" "$want/drivers.d"
  cp -R "$FX/tree-empty/." "$work/$name/tree/"
  printf '%s\n' "$work/plug/drivers" >"$want/drivers.d/testing.path"
  rc=0
  out="$(rh "$h" "$@" -- "$BIN/harness-status" --tasks-dir "$work/$name/tree/tasks" 2>&1)" || rc=$?
  t_assert_contains "$out" "  capacity 2 of 4" "$name harness-status"

  # h. drv_home
  # shellcheck disable=SC2016 # the script text is meant literal for the child shell
  out="$(rh "$h" "$@" -- "$BASH_BIN" -c '. "$1/plugins/harness-testing/lib/portable.sh"; . "$1/plugins/harness-testing/lib/drivers.sh"; drv_home' _ "$root" 2>/dev/null || true)"
  t_assert_eq "$want" "$out" "$name drv_home"

  t_assert_eq "no" "$([ -e "$h/.claude" ] && echo yes || echo no)" "$name nothing under .claude"
}

# ---- S1 default, S2 XDG_STATE_HOME, S3 HARNESS_HOME wins over XDG_STATE_HOME
scenario default "$work/default/home/.local/state/harness"
scenario xdg "$work/xdgroot/harness" XDG_STATE_HOME="$work/xdgroot"
scenario override "$work/hh" HARNESS_HOME="$work/hh" XDG_STATE_HOME="$work/xdgroot"

# ---- --data-dir beats both variables (doctor and setup)
dh="$work/dd/home"
mkdir -p "$dh" "$work/dd/proj"
out="$(rh "$dh" HARNESS_HOME="$work/hh" XDG_STATE_HOME="$work/xdgroot" -- "$BASH_BIN" "$BIN/harness-doctor" write --data-dir "$work/dd/data" 2>/dev/null || true)"
t_assert_eq "$work/dd/data/host-capabilities.json" "$out" "doctor --data-dir precedence"
rh "$dh" HARNESS_HOME="$work/hh" XDG_STATE_HOME="$work/xdgroot" -- "$BASH_BIN" "$BIN/harness-setup" bootstrap --project-root "$work/dd/proj" --data-dir "$work/dd/sdata" >/dev/null 2>&1 || true
t_assert_eq "yes" "$([ -f "$work/dd/sdata/setup-state.json" ] && echo yes || echo no)" "setup --data-dir precedence"

# ---- doctor old-home row
oh="$work/old/home"
mkdir -p "$oh/.claude/harness/sub"
printf 'one\n' >"$oh/.claude/harness/a.txt"
printf 'two\n' >"$oh/.claude/harness/sub/b.txt"
sums() { find "$1" -type f | sort | while read -r f; do shasum "$f"; done; }
before="$(sums "$oh/.claude/harness")"
out="$(rh "$oh" -- "$BASH_BIN" "$BIN/harness-doctor" check 2>&1 || true)"
t_assert_contains "$out" "WARN old-home" "old-home row present"
t_assert_contains "$out" "$oh/.claude/harness" "old-home row names the directory"
t_assert_contains "$out" "migration.md" "old-home row names the note"
after="$(sums "$oh/.claude/harness")"
t_assert_eq "$before" "$after" "old directory unchanged by the doctor"

nh="$work/oldnone/home"
mkdir -p "$nh"
out="$(rh "$nh" -- "$BASH_BIN" "$BIN/harness-doctor" check 2>&1 || true)"
t_assert_not_contains "$out" "old-home" "no old-home row without the directory"

out="$(rh "$oh" HARNESS_HOME="$oh/.claude/harness" -- "$BASH_BIN" "$BIN/harness-doctor" check 2>&1 || true)"
t_assert_not_contains "$out" "old-home" "no old-home row when HARNESS_HOME is the old directory"

ln -s "$oh/.claude/harness" "$work/old/link"
out="$(rh "$oh" HARNESS_HOME="$work/old/link" -- "$BASH_BIN" "$BIN/harness-doctor" check 2>&1 || true)"
t_assert_not_contains "$out" "old-home" "no old-home row when HARNESS_HOME is a symlink to the old directory"
t_assert_eq "$before" "$(sums "$oh/.claude/harness")" "old directory unchanged after the later runs"

# ---- lib.sh neutralises XDG_STATE_HOME
# shellcheck disable=SC2016 # the script text is meant literal for the child shell
v="$(env XDG_STATE_HOME="$work/x" "$BASH_BIN" -c '. "$1"; printf %s "${XDG_STATE_HOME-unset}"' _ "$here/lib.sh")"
t_assert_eq "unset" "$v" "lib.sh unsets XDG_STATE_HOME"

# ---- static owner note check, with planted failing copies
# shellcheck disable=SC2329 # invoked through t_assert_exit
# note_ok <file>: 0 only when the "Default data directory" section carries every required item.
note_ok() {
  local sec p l found=0
  sec="$(awk '/^## Default data directory/{f=1;next} f&&/^## /{exit} f{print}' "$1")" || return 1
  [ -n "$sec" ] || return 1
  # shellcheck disable=SC2016 # the required text is meant literal
  for p in '$HOME/.claude/harness' '${XDG_STATE_HOME:-$HOME/.local/state}/harness' 'HARNESS_HOME' 'mv ' 'nothing is moved automatically'; do
    case "$sec" in
      *"$p"*) ;;
      *) return 1 ;;
    esac
  done
  while IFS= read -r l; do
    case "$l" in
      *harness-testing*0.1.0* | *0.1.0*harness-testing*) found=1 ;;
    esac
  done <<<"$sec"
  [ "$found" = 1 ] || return 1
  return 0
}
note="$root/plugins/harness/docs/migration.md"
t_assert_exit 0 note_ok "$note"
i=0
# shellcheck disable=SC2016 # the required text is meant literal
for phrase in '$HOME/.claude/harness' '${XDG_STATE_HOME:-$HOME/.local/state}/harness' 'HARNESS_HOME' 'mv ' 'nothing is moved automatically' 'harness-testing' '0.1.0'; do
  i=$((i + 1))
  grep -vF -- "$phrase" "$note" >"$work/note-$i.md" || true
  t_assert_exit 1 note_ok "$work/note-$i.md"
done
sed '/^## Default data directory/,$d' "$note" >"$work/note-cut.md"
t_assert_exit 1 note_ok "$work/note-cut.md"
printf '# Unrelated\n\nNothing about data directories here.\n' >"$work/note-other.md"
t_assert_exit 1 note_ok "$work/note-other.md"

# ---- the testing plugin stays pinned
t_assert_eq "0.1.0" "$(jq -r .version "$root/plugins/harness-testing/.claude-plugin/plugin.json")" "testing plugin version"

t_summary
