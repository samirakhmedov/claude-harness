#!/usr/bin/env bash
# Tests for plugins/harness/bin/harness-guard: payload JSON in, exit code out. Covers the host and sbx
# elevation rules, destructive git with the flag in any position, secret paths, the fail-closed
# behaviour on bad input and the logged bypass. Every case runs with a fake HOME and HARNESS_HOME.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

GUARD="$repo_root/plugins/harness/bin/harness-guard"
FX="$here/fixtures/guard"
BASH_BIN="${BASH:-/bin/bash}"
work="$(t_tmpdir)"
fakehome="$work/home"
mkdir -p "$fakehome"
pf="$work/payload.json"

# rc_file <profile> <payload-file>: prints the guard exit code under HARNESS_PROFILE=<profile>.
rc_file() {
  local rc=0
  env -u IS_SANDBOX -u SANDBOX_NAME -u HARNESS_GUARD -u HARNESS_FAKE_UNAME_S \
    HOME="$fakehome" HARNESS_HOME="$work/h" HARNESS_PROFILE="$1" \
    "$BASH_BIN" "$GUARD" <"$2" >/dev/null 2>&1 || rc=$?
  echo "$rc"
}

# check_file <profile> <expected> <fixture-name>
check_file() {
  t_assert_eq "$2" "$(rc_file "$1" "$FX/$3")" "[$1] fixture $3"
}

# check_cmd <profile> <expected> <command text>: wraps the text in a Bash payload.
check_cmd() {
  jq -cn --arg c "$3" '{tool_name:"Bash",tool_input:{command:$c}}' >"$pf"
  t_assert_eq "$2" "$(rc_file "$1" "$pf")" "[$1] $3"
}

# check_path <profile> <expected> <tool> <path>
check_path() {
  jq -cn --arg t "$3" --arg p "$4" '{tool_name:$t,tool_input:{file_path:$p}}' >"$pf"
  t_assert_eq "$2" "$(rc_file "$1" "$pf")" "[$1] $3 $4"
}

# check_raw <expected> <json text>
check_raw() {
  printf '%s' "$2" >"$pf"
  t_assert_eq "$1" "$(rc_file host "$pf")" "raw $2"
}

# ---- fixtures: the cases of the contract
check_file host 2 bash-elevation-bare.json
check_file sbx 2 bash-elevation-bare.json
check_file host 0 bash-elevation-ssh.json
check_file host 0 bash-echo-elevation.json
check_file sbx 0 bash-sbx-install.json
check_file host 2 bash-sbx-install.json
for prof in host sbx; do
  check_file "$prof" 2 bash-push-force-late.json
  check_file "$prof" 2 bash-push-lease.json
  check_file "$prof" 2 bash-branch-delete.json
  check_file "$prof" 2 bash-commit-noverify.json
  check_file "$prof" 2 read-env.json
  check_file "$prof" 0 read-src.json
  check_file "$prof" 2 bash-command-nonstring.json
  check_file "$prof" 2 malformed.txt
done

# ---- empty stdin, missing python3 and a bad profile fail closed with exit 2
rc=0
env -u HARNESS_GUARD HOME="$fakehome" HARNESS_HOME="$work/h" HARNESS_PROFILE=host "$BASH_BIN" "$GUARD" </dev/null >/dev/null 2>&1 || rc=$?
t_assert_eq 2 "$rc" "empty stdin"
rc=0
env -u HARNESS_GUARD HOME="$fakehome" HARNESS_HOME="$work/h" PATH=/nonexistent "$BASH_BIN" "$GUARD" <"$FX/read-src.json" >/dev/null 2>&1 || rc=$?
t_assert_eq 2 "$rc" "python3 missing"
check_cmd bogus 2 'sudo -n apt-get install -y jq'
check_cmd bogus 0 'ls -la'

# ---- the reason goes to stderr and the command text is never echoed
err="$(env -u HARNESS_GUARD HOME="$fakehome" HARNESS_HOME="$work/h" HARNESS_PROFILE=host "$BASH_BIN" "$GUARD" <"$FX/bash-push-force-late.json" 2>&1 >/dev/null || true)"
t_assert_contains "$err" "harness-guard: blocked" "block reason on stderr"
t_assert_not_contains "$err" "origin main" "command text not echoed"

# ---- bypass: allowed, loud, logged
rc=0
bout="$(env HARNESS_GUARD=off HOME="$fakehome" HARNESS_HOME="$work/bypass" "$BASH_BIN" "$GUARD" <"$FX/bash-push-force-late.json" 2>&1)" || rc=$?
t_assert_eq 0 "$rc" "HARNESS_GUARD=off exit"
t_assert_contains "$bout" "HARNESS_GUARD=off" "bypass line on stderr"
t_assert_contains "$(cat "$work/bypass/guard.log")" "HARNESS_GUARD=off" "bypass line in guard.log"

# ---- profile from the environment marker (no HARNESS_PROFILE override)
rc_marker() { # <expected> <uname> <sandbox-name> <command>
  local rc=0
  jq -cn --arg c "$4" '{tool_name:"Bash",tool_input:{command:$c}}' >"$pf"
  env -u HARNESS_PROFILE -u HARNESS_GUARD HOME="$fakehome" HARNESS_HOME="$work/h" \
    IS_SANDBOX=1 SANDBOX_NAME="$3" HARNESS_FAKE_UNAME_S="$2" \
    "$BASH_BIN" "$GUARD" <"$pf" >/dev/null 2>&1 || rc=$?
  t_assert_eq "$1" "$rc" "marker uname=$2 name=[$3]: $4"
}
rc_marker 0 Linux vm 'sudo -n apt-get install -y jq'
rc_marker 2 Darwin vm 'sudo -n apt-get install -y jq'
rc_marker 2 Linux '' 'sudo -n apt-get install -y jq'
rc_marker 0 Darwin vm 'echo hello'

# ---- host: elevation word as the first token, in every command position
check_cmd host 2 'sudo ls'
check_cmd host 2 'FOO=1 sudo ls'
check_cmd host 2 'ls && sudo rm x'
check_cmd host 2 'ls | sudo tee f'
check_cmd host 2 'ls 2>&1 | sudo tee f'
check_cmd host 2 'cd /tmp; sudo ls'
check_cmd host 2 $'cd /tmp\nsudo ls'
check_cmd host 2 '"sudo" ls'
check_cmd host 2 'env sudo ls'
check_cmd host 2 '/usr/bin/sudo ls'
check_cmd host 2 'xargs -n 1 sudo rm'
check_cmd host 2 'if true; then sudo ls; fi'
check_cmd host 2 'bash -c "sudo ls"'
# shellcheck disable=SC2016
check_cmd host 2 'echo $(sudo ls)'
# shellcheck disable=SC2016
check_cmd host 2 'echo "$(sudo ls)"'
# shellcheck disable=SC2016
check_cmd host 2 'echo `sudo ls`'
check_cmd host 2 $'cat <<EOF\n$(sudo ls)\nEOF'
# host: text that merely contains the word is not matched
check_cmd host 0 'echo "sudo ls"'
check_cmd host 0 "git commit -m 'avoid sudo here'"
check_cmd host 0 "ssh h 'sudo reboot'"
check_cmd host 0 'scp f h:/x && ssh h "sudo systemctl restart y"'
check_cmd host 0 'command -v sudo'
check_cmd host 0 'which sudo'
check_cmd host 0 $'cat <<EOF\nsudo ls\nEOF'
check_cmd host 0 $'cat <<\'EOF\'\n$(sudo ls)\nEOF'
check_cmd host 0 'ls -la'

# ---- sbx: only elevated installs and provision scripts, non-interactive form
check_cmd sbx 0 'sudo -n apt-get install -y jq'
check_cmd sbx 0 'sudo -n apt-get update'
check_cmd sbx 0 'sudo -n -E apt-get install -y jq'
check_cmd sbx 0 'sudo -n --preserve-env=PATH apt-get install -y jq'
check_cmd sbx 0 'sudo -n bash profiles/sbx/provision/provision.sh'
check_cmd sbx 0 'sudo -n apt-get install -y jq && sudo -n bash resources/sbx/provision/provision.sh'
check_cmd sbx 0 'echo hello'
check_cmd sbx 2 'sudo -n apt-get remove jq'
check_cmd sbx 2 'sudo -n apt-get'
check_cmd sbx 2 'sudo rm -rf /var'
check_cmd sbx 2 'sudo'
check_cmd sbx 2 'sudo -n'
check_cmd sbx 2 'sudo sudo ls'
check_cmd sbx 2 'sudo -n bash /tmp/other/evil.sh'
check_cmd sbx 2 'sudo -n bash profiles/sbx/provision/../../x.sh'
check_cmd sbx 2 'sudo -n bash profiles/sbx/provision/a.py'
check_cmd sbx 2 'sudo -n apt-get install -y x ~/.ssh/id_rsa'
check_cmd sbx 2 'sudo -n apt-get install -y x /etc/sudoers'
# shellcheck disable=SC2016
check_cmd sbx 2 'sudo --preserve-env=BAD$VAR apt-get install -y jq'
check_cmd sbx 2 'ls | sudo tee f'

# ---- destructive git: denied in both profiles, flag in any position
for prof in host sbx; do
  check_cmd "$prof" 2 'git push -f'
  check_cmd "$prof" 2 'git push origin main -f'
  check_cmd "$prof" 2 'git push -fu origin x'
  check_cmd "$prof" 2 'git push --force'
  check_cmd "$prof" 2 'git push --force-with-lease=main origin main'
  check_cmd "$prof" 2 'git push origin +main'
  check_cmd "$prof" 2 'git -C /some/dir push --force'
  check_cmd "$prof" 2 'git reset --hard HEAD~1'
  check_cmd "$prof" 2 'git reset HEAD~1 --hard'
  check_cmd "$prof" 2 'git clean -fd'
  check_cmd "$prof" 2 'git clean -n -f'
  check_cmd "$prof" 2 'git clean --force'
  check_cmd "$prof" 2 'git branch -D x'
  check_cmd "$prof" 2 'git branch x -D'
  check_cmd "$prof" 2 'git branch --delete --force x'
  check_cmd "$prof" 2 'git commit -n -m x'
  check_cmd "$prof" 2 'git push --no-verify'
  check_cmd "$prof" 2 'git commit -m x --no-verify'
  check_cmd "$prof" 2 'echo hi && git push origin x --force'
  check_cmd "$prof" 2 'bash -c "git push -f"'
  check_cmd "$prof" 2 'env git push --force'
  check_cmd "$prof" 2 "bash -c 'git push --force origin x'"
  check_cmd "$prof" 0 'git push origin main'
  check_cmd "$prof" 0 'git push -u origin x'
  check_cmd "$prof" 0 'git status'
  check_cmd "$prof" 0 'git reset --soft HEAD~1'
  check_cmd "$prof" 0 'git clean -n'
  check_cmd "$prof" 0 'git branch -d merged'
  check_cmd "$prof" 0 'git log --oneline -5'
  check_cmd "$prof" 0 'git commit -m "docs: mention --no-verify and -f"'
  check_cmd "$prof" 0 'ssh h "git push -f"'
done

# ---- secret paths: Read and friends, both profiles
for prof in host sbx; do
  # shellcheck disable=SC2088
  for p in .env a/.env.local secrets/x.txt k.pem a.key x.jks .keys/a id_rsa id_rsa.pub \
    '~/.ssh/config' '~/.aws/credentials' '~/.kube/config' '~/.gnupg/x' '~/.config/gh/hosts.yml'; do
    check_path "$prof" 2 Read "$p"
  done
  check_path "$prof" 2 Edit '.env'
  check_path "$prof" 0 Read 'src/app.js'
  check_path "$prof" 0 Read 'README.md'
  check_path "$prof" 0 Read 'plugins/harness/profiles/host.md'
  # shellcheck disable=SC2088
  check_path "$prof" 0 Read '~/.config/other/x'
  check_cmd "$prof" 2 'cat .env'
  check_cmd "$prof" 2 'head -n 3 secrets/a'
  check_cmd "$prof" 2 'cat ~/.ssh/id_rsa'
  check_cmd "$prof" 0 'cat README.md'
done

# ---- malformed payloads fail closed
check_raw 2 '{"tool_name":"Bash"}'
check_raw 2 '[]'
check_raw 2 '"text"'
check_raw 2 '{"tool_name":"Bash","tool_input":{"command":5}}'
check_raw 2 '{"tool_name":"Bash","tool_input":{}}'
check_raw 2 '{"tool_name":7,"tool_input":{"command":"ls"}}'
check_raw 2 '{"tool_name":"Read","tool_input":{"file_path":["x"]}}'
check_raw 2 '{"tool_name":"Bash","tool_input":{"command":"echo '"'"'unterminated"}}'
check_raw 0 '{"tool_name":"WebFetch","tool_input":{"url":"https://example.invalid/"}}'

t_summary
