#!/usr/bin/env bash
# PreToolUse guard for the Bash tool: privilege elevation is denied everywhere
# except inside the sbx VM, where only a narrow allowlist passes.
#
# Contract: reads the hook JSON on stdin (tool_input.command). Exit 0 lets the call
# through, exit 2 blocks it (reason on stderr). No other exit code is possible once
# the analysis starts. The command text is never executed and never echoed.
#
# Strength: inside the VM the allowlist is hygiene, not a security boundary
# (apt-get options and dpkg -i amount to root). The VM is the boundary.
set -Eeuo pipefail

# 1. Read stdin with builtins only; no external command runs before the pre-screen.
IFS= read -r -d '' raw || true

# 2. Pre-screen on the raw JSON text (builtin). Superset of the token rule: it also
#    accepts the JSON escapes \n \r \t \" before the word and a backslash or quote after it.
word='sudo'
q="'"
bt='`'
pre="(^|[[:space:];&|(${bt}\"${q}]|\\\\[nrt\"])${word}([[:space:]]|\$|\\\\|\")"
tok="(^|[[:space:];&|(${bt}\"${q}])${word}([[:space:]]|\$)"
if [[ ! $raw =~ $pre ]]; then
  exit 0
fi

# 3. From here on, any failure must end in exit 2.
trap 'exit 2' ERR
trap 'rc=$?; if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then exit 2; fi' EXIT

deny() {
  printf 'sudo-guard: blocked: %s\n' "$1" >&2
  exit 2
}

cmd=''
if command -v jq >/dev/null 2>&1; then
  cmd=$(printf '%s' "$raw" | jq -r '.tool_input.command // empty') || exit 2
elif command -v python3 >/dev/null 2>&1; then
  cmd=$(printf '%s' "$raw" | python3 -I -c 'import json,sys
d=json.load(sys.stdin)
c=d["tool_input"].get("command") or ""
sys.stdout.write(c if isinstance(c, str) else "")') || exit 2
else
  deny 'neither jq nor python3 available to inspect the command'
fi

# Re-test the token rule on the parsed command (finds a real newline before the word).
if [[ ! $cmd =~ $tok ]]; then
  exit 0
fi

# 4. Marker: read the process environment, never the command text.
command -v uname >/dev/null 2>&1 || deny 'uname not available'
os=$(uname -s) || exit 2
if [ "${IS_SANDBOX:-}" != "1" ] || [ -z "${SANDBOX_NAME:-}" ] || [ "$os" != "Linux" ]; then
  deny 'privilege elevation is only allowed inside the sbx VM; report the permission error and ask the user'
fi

# Secret paths and sudoers files are never touched together with elevation.
secrets='([.]env|secrets/|[.]pem|[.]key|id_rsa|[.]ssh|[.]aws|[.]kube|[.]gnupg|[.]config/gh|/etc/sudoers)'
if [[ $cmd =~ $secrets ]]; then
  deny 'elevation combined with a secret or sudoers path'
fi

# 5. Allowlist, applied to every token of a compound command on its own.
base="${CLAUDE_PROJECT_DIR:-$PWD}"
base="${base%/}"

t="$cmd"
t="${t//&/$'\n'}"
t="${t//|/$'\n'}"
t="${t//;/$'\n'}"
t="${t//'$('/$'\n'}"
t="${t//${bt}/$'\n'}"

while IFS= read -r seg; do
  seg="${seg#"${seg%%[![:space:]]*}"}"
  seg="${seg%"${seg##*[![:space:]]}"}"
  if [[ ! $seg =~ $tok ]]; then
    continue
  fi
  case "$seg" in
    sudo|sudo\ *) ;;
    *) deny 'elevation token must start its own command' ;;
  esac
  rest="${seg#sudo}"
  if [[ $rest =~ $tok ]]; then
    deny 'nested elevation token'
  fi
  case "$seg" in
    *..*) deny 'path traversal' ;;
  esac
  read -r -a words <<<"$seg"
  i=1
  while [ "$i" -lt "${#words[@]}" ]; do
    w="${words[$i]}"
    case "$w" in
      -n | -E) i=$((i + 1)) ;;
      --preserve-env=*)
        if [[ ! $w =~ ^--preserve-env=[A-Za-z0-9_,]+$ ]]; then
          deny 'bad --preserve-env list'
        fi
        i=$((i + 1))
        ;;
      *) break ;;
    esac
  done
  if [ "$i" -ge "${#words[@]}" ]; then
    deny 'no command after elevation token'
  fi
  case "${words[$i]}" in
    apt-get | apt | dpkg) ;;
    bash)
      script="${words[$((i + 1))]:-}"
      [ -n "$script" ] || deny 'bash without a script path'
      file=''
      case "$script" in
        resources/sbx/provision/*) file="${script#resources/sbx/provision/}" ;;
        "$base"/resources/sbx/provision/*) file="${script#"$base"/resources/sbx/provision/}" ;;
        *) deny 'script outside resources/sbx/provision' ;;
      esac
      if [[ ! $file =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*\.sh$ ]]; then
        deny 'bad provision script name'
      fi
      ;;
    *) deny 'command not on the elevation allowlist' ;;
  esac
done <<<"$t"

exit 0
