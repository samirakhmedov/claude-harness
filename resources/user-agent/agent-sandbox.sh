#!/bin/bash
# =============================================================================
# agent-sandbox.sh  -  one locked-down macOS user per AI-agent task
#
#   sudo ./agent-sandbox.sh create  NAME [--profile FILE]   create user agent-NAME + Homebrew + Claude Code
#   sudo ./agent-sandbox.sh run     NAME [--dir DIR] [-- claude args]   start proxy + Claude Code (sandboxed) in tmux,
#                                 in the one ~/workspace/import-* holding .claude/agents, or in ~/workspace/DIR
#   sudo ./agent-sandbox.sh watch   NAME          read-only live view: Claude + network log + file changes
#   sudo ./agent-sandbox.sh attach  NAME          take over the Claude session (read/write)
#   sudo ./agent-sandbox.sh shell   NAME [--dir DIR]   sandboxed shell as the agent (simctl, emulator, ...), same start dir as run
#   sudo ./agent-sandbox.sh url     NAME [shell|claude]   last Claude/Anthropic URL on screen -> your clipboard
#   sudo ./agent-sandbox.sh token   NAME          save the token `claude setup-token` printed into auth.env
#   sudo ./agent-sandbox.sh allow   NAME DOMAIN   add a domain to the proxy allowlist (live, logged)
#   sudo ./agent-sandbox.sh unlock  NAME          open the install window (install domains, via the proxy)
#   sudo ./agent-sandbox.sh lock    NAME          close the install window, reload firewall rules
#   sudo ./agent-sandbox.sh update  NAME          update Claude Code inside a temporary install window
#   sudo ./agent-sandbox.sh audit   NAME          verify every isolation layer, report escalation risks
#   sudo ./agent-sandbox.sh import  NAME SRC_DIR   copy files into the agent workspace (agent stopped; no symlinks, no secrets, no git)
#   sudo ./agent-sandbox.sh refresh NAME SRC_DIR [--replace] PATH...   copy owner-side changes of PATHs into that import;
#                                 files the agent changed since import are kept and the new copy lands as <file>.owner
#   (run starts Claude Code in bypass-permissions mode inside the sandbox)
#   sudo ./agent-sandbox.sh export  NAME [DEST]   copy workspace out, de-fanged (git history as bundles)
#   sudo ./agent-sandbox.sh setpw   NAME          set a password (only for a GUI login / iOS Simulator)
#   sudo ./agent-sandbox.sh stop|status|destroy NAME        sudo ./agent-sandbox.sh list
#
# Per-sandbox options, file /var/agent-sandbox/NAME/options (root-owned, KEY=VALUE),
# or for one invocation: sudo KEY=VALUE ./agent-sandbox.sh ...
#   STRICT_DNS=1         deny the system resolver inside Seatbelt (default 1)
#   STRICT_TRUSTD=0      deny trustd (certificate fetches) inside Seatbelt; breaks /usr/bin/curl and git
#   ALLOW_SIMULATOR=0    allow CoreSimulator (simctl). Simulator processes run OUTSIDE Seatbelt.
#   ALLOW_GUI=0          allow WindowServer (emulator window). Prefer `emulator -no-window`.
#   EXTRA_LOCAL_PORTS=   extra loopback ports in pf syntax ("8080, 9000:9009"); only agent-owned
#                        listeners on them are reachable. Items touching the ephemeral range
#                        (sysctl net.inet.ip.portrange, 49152-65535) are outbound-only: the agent may
#                        connect to any listener there (Gradle/Kotlin daemons need this), and they
#                        are never squat-protected, because that rule would drop the owner's loopback
#   ALLOW_BROWSER=0      install Playwright and its Chromium during the install window
#   TASK_SUMMARY=        short free text describing the task (shown to the owner)
#   TOOLS_BREW=          space-separated Homebrew formulae to install
#   TOOLS_NPM=           space-separated npm packages to install
#   TOOLS_PIP=           space-separated PyPI packages to install
#   ALLOW_DOMAINS=       space-separated exact hosts added to the allowlist
#   INSTALL_DOMAINS=     space-separated exact hosts opened only inside the install window
#
# Layers: (1) standard user, no password, home 700, own launchd bootstrap   -> DAC, the file boundary
#         (2) pf anchor keyed on the UID + a fail-closed guard daemon        -> the network boundary
#         (3) Seatbelt profile on everything the agent runs                   -> defence in depth only
#         (4) allowlist CONNECT proxy (runs as you) with SNI check + log     -> the egress policy
# See ESCALATION-PLAN.md. Requires macOS, Command Line Tools, tmux >= 3.3 (brew install tmux).
# macOS ships bash 3.2: no bash 4 features below.
# =============================================================================
set -euo pipefail
umask 022
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"   # before cd /: usage reads this file
CALLER_PWD="$PWD"                                          # before cd /: resolves relative --profile
cd /

BASE=/var/agent-sandbox
GUARD_LABEL=com.agent-sandbox.pf
GUARD_PLIST=/Library/LaunchDaemons/$GUARD_LABEL.plist
CRON_DIR=/usr/lib/cron                      # crontab(1): /usr/lib/cron/cron.deny
# Hosts Claude Code needs at runtime (code.claude.com/docs/en/network-config). mcp-proxy.anthropic.com
# (claude.ai connectors) is deliberately absent: connectors would hand the agent your connected apps.
DEFAULT_ALLOW="api.anthropic.com claude.ai claude.com platform.claude.com"
# Extra hosts allowed only while an install window is open (create/update/unlock).
INSTALL_ALLOW="github.com codeload.github.com objects.githubusercontent.com raw.githubusercontent.com ghcr.io pkg-containers.githubusercontent.com formulae.brew.sh downloads.claude.ai storage.googleapis.com"
NAME_RE='^[a-z][a-z0-9-]{0,19}$'
DOMAIN_RE='^\.?([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}$'
PORTS_RE='^[0-9 ,:]*$'
PROFILE_MAX_BYTES=4096
IMPORT_MAX_KB=1048576
LIST_MAX=32
SUMMARY_RE='^[A-Za-z0-9 ._,:/()-]{0,200}$'
BREW_RE='^[a-z0-9][a-z0-9@._+-]{0,63}$'
NPM_RE='^(@[a-z0-9._-]{1,64}/)?[a-z0-9][a-z0-9._-]{0,63}$'
PIP_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
PF_ANCHOR_LINE='anchor "agent-sandbox/*"'
AWK_INSERT_ANCHOR='BEGIN{d=0} !d && /^anchor[ \t]+"com\.apple\/\*"/ {print "anchor \"agent-sandbox/*\""; d=1} {print} END{if(!d) print "anchor \"agent-sandbox/*\""}'

die()      { echo "error: $*" >&2; exit 1; }
info()     { echo "==> $*"; }
warn()     { echo "WARNING: $*" >&2; }
sanitize() { LC_ALL=C tr -cd '[:print:]\n\t'; }   # agent output never reaches your terminal raw

# Runs (as the agent) between sudo and sandbox-exec: new session => no controlling terminal,
# so the agent can never open /dev/tty or TIOCSTI-inject into your shell. Forwards signals.
# MANIFEST_PY DIR: "sha256  relative/path" for every regular file under DIR (import baseline).
MANIFEST_PY='import hashlib, os, sys
root = sys.argv[1]
for d, dirs, files in os.walk(root):
    dirs.sort()
    for n in sorted(files):
        p = os.path.join(d, n)
        rel = os.path.relpath(p, root)
        if "\n" in rel or not os.path.isfile(p) or os.path.islink(p):
            continue
        h = hashlib.sha256()
        with open(p, "rb") as f:
            for b in iter(lambda: f.read(1 << 20), b""):
                h.update(b)
        print("%s  %s" % (h.hexdigest(), rel))'

# REFRESH_PY SRC DEST MANIFEST UID REPLACE PATH...: copy owner-side files into an existing import.
# Never follows a symlink under DEST, never overwrites a file the agent changed since import
# (unless REPLACE=1): such files get the owner copy next to them as <file>.owner.
REFRESH_PY='import hashlib, os, stat, sys, time
src, dest, manifest, uid, replace = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5] == "1"
EXCL = {".git", ".DS_Store", "secrets", ".keys", ".ssh", ".aws", ".kube", ".gnupg", ".netrc", "node_modules"}
def skip(name):
    return (name in EXCL or name.startswith((".env", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"))
            or name.endswith((".pem", ".key", ".jks", ".p12")))
def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()
def safe_dir(rel_dir):
    cur = dest
    for part in [x for x in rel_dir.split("/") if x]:
        cur = os.path.join(cur, part)
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            os.mkdir(cur, 0o700); os.lchown(cur, uid, -1); continue
        if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid:
            sys.exit("refusing: %s is not a plain directory owned by the agent" % cur)
    return cur
def put(srcfile, rel):
    d = safe_dir(os.path.dirname(rel))
    tmp = os.path.join(d, ".refresh.%d.tmp" % os.getpid())
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with open(srcfile, "rb") as f, os.fdopen(fd, "wb") as o:
        for b in iter(lambda: f.read(1 << 20), b""):
            o.write(b)
    os.lchown(tmp, uid, -1)
    os.rename(tmp, os.path.join(d, os.path.basename(rel)))
old = {}
if os.path.isfile(manifest):
    for line in open(manifest, encoding="utf-8", errors="replace"):
        h, _, rel = line.rstrip("\n").partition("  ")
        if rel:
            old[rel] = h
todo = []
for arg in sys.argv[6:]:
    top = os.path.join(src, arg)
    if os.path.isfile(top):
        todo.append(os.path.normpath(arg))
        continue
    for d, dirs, files in os.walk(top):
        dirs[:] = sorted(x for x in dirs if not skip(x) and not os.path.islink(os.path.join(d, x)))
        for n in sorted(files):
            p = os.path.join(d, n)
            if not skip(n) and not os.path.islink(p) and os.path.isfile(p):
                todo.append(os.path.relpath(p, src))
added, updated, same, kept = [], [], [], []
for rel in todo:
    if "\n" in rel or any(skip(x) for x in rel.split("/")):
        continue
    s_path, d_path = os.path.join(src, rel), os.path.join(dest, rel)
    sh = sha(s_path)
    try:
        st = os.lstat(d_path)
    except FileNotFoundError:
        put(s_path, rel); old[rel] = sh; added.append(rel); continue
    if not stat.S_ISREG(st.st_mode):
        kept.append(rel + " (not a regular file)"); continue
    dh = sha(d_path)
    if dh == sh:
        old[rel] = sh; same.append(rel)
    elif replace or old.get(rel) == dh:
        put(s_path, rel); old[rel] = sh; updated.append(rel)
    else:
        put(s_path, rel + ".owner"); kept.append(rel)
with open(manifest + ".new", "w") as m:
    for rel in sorted(old):
        m.write("%s  %s\n" % (old[rel], rel))
os.chmod(manifest + ".new", 0o600); os.rename(manifest + ".new", manifest)
report = ["%s refresh: %d added, %d updated, %d unchanged, %d kept (agent changed; owner copy at <file>.owner)"
          % (time.strftime("%Y-%m-%d %H:%M:%S"), len(added), len(updated), len(same), len(kept))]
report += ["  added   " + r for r in added] + ["  updated " + r for r in updated] + ["  kept    " + r for r in kept]
logp = os.path.join(dest, "IMPORT-REFRESH.log")
fd = os.open(logp, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW, 0o600)
os.write(fd, ("\n".join(report) + "\n").encode()); os.close(fd); os.lchown(logp, uid, -1)
print("\n".join(report))'

SETSID_PY='import os, signal, sys
pid = os.fork()
if pid == 0:
    os.setsid()
    try:
        os.execvp(sys.argv[1], sys.argv[1:])
    except OSError as e:
        sys.stderr.write("exec %s: %s\n" % (sys.argv[1], e))
        os._exit(127)
def fwd(sig, frame):
    try:
        os.killpg(pid, signal.SIGTERM)
    except OSError:
        pass
for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(s, fwd)
_, st = os.waitpid(pid, 0)
sys.exit(os.WEXITSTATUS(st) if os.WIFEXITED(st) else 128 + os.WTERMSIG(st))'

# --- setup / context ------------------------------------------------------------
find_python() {
  local p dev
  dev=$(xcode-select -p 2>/dev/null || true)
  for p in /Library/Developer/CommandLineTools/usr/bin/python3 "$dev/usr/bin/python3" /usr/bin/python3; do
    if [ -x "$p" ] && "$p" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1; then
      echo "$p"; return 0
    fi
  done
  echo ""
}

check_base_perms() {
  if [ -e "$BASE" ]; then
    [ -d "$BASE" ] && [ ! -L "$BASE" ] || die "$BASE is not a plain directory"
    [ "$(stat -f %u "$BASE")" = 0 ] || die "$BASE is not owned by root"
    if (( 8#$(stat -f %Lp "$BASE") & 8#022 )); then die "$BASE is group/world-writable"; fi
  fi
}

require_root() {
  [ "$(uname -s)" = Darwin ] || die "macOS only"
  [ "$(id -u)" -eq 0 ] || die "run with sudo"
  ADMIN="${SUDO_USER:-}"
  if [ -z "$ADMIN" ] || [ "$ADMIN" = root ]; then die "run via sudo from your normal admin account, not a root shell"; fi
  case "$ADMIN" in agent-*) die "refusing to act on behalf of an agent account";; esac
  ADMIN_HOME=$(dscl . -read "/Users/$ADMIN" NFSHomeDirectory | awk '{print $2}')
  [ -d "$ADMIN_HOME" ] || die "cannot find the home of $ADMIN"
  PYTHON=$(find_python)
  check_base_perms
}

set_option() {
  case "$1" in
    STRICT_DNS|STRICT_TRUSTD|ALLOW_SIMULATOR|ALLOW_GUI|ALLOW_BROWSER)
      case "$2" in 0|1) ;; *) die "option $1 must be 0 or 1 (got '$2')";; esac
      case "$1" in
        STRICT_DNS) OPT_STRICT_DNS=$2;; STRICT_TRUSTD) OPT_STRICT_TRUSTD=$2;;
        ALLOW_SIMULATOR) OPT_ALLOW_SIMULATOR=$2;; ALLOW_GUI) OPT_ALLOW_GUI=$2;;
        ALLOW_BROWSER) OPT_ALLOW_BROWSER=$2;;
      esac;;
    EXTRA_LOCAL_PORTS|AGENT_LOCAL_PORTS)
      [[ "$2" =~ $PORTS_RE ]] || die "EXTRA_LOCAL_PORTS may contain only digits, ',', ':' and spaces"
      OPT_EXTRA_LOCAL_PORTS=$2;;
    TASK_SUMMARY)
      [[ "$2" =~ $SUMMARY_RE ]] || die "TASK_SUMMARY: up to 200 chars of A-Z a-z 0-9 space . _ , : / ( ) -"
      OPT_TASK_SUMMARY=$2;;
    TOOLS_BREW) check_list "$1" "$2" "$BREW_RE"; OPT_TOOLS_BREW=$CHECKED_LIST;;
    TOOLS_NPM)  check_list "$1" "$2" "$NPM_RE";  OPT_TOOLS_NPM=$CHECKED_LIST;;
    TOOLS_PIP)  check_list "$1" "$2" "$PIP_RE";  OPT_TOOLS_PIP=$CHECKED_LIST;;
    ALLOW_DOMAINS|INSTALL_DOMAINS)
      check_list "$1" "$2" "$DOMAIN_RE"
      local h
      for h in $CHECKED_LIST; do
        case "$h" in .*) die "$1: leading-dot host '$h' not allowed (exact hosts only)";; esac
      done
      if [ "$1" = ALLOW_DOMAINS ]; then OPT_ALLOW_DOMAINS=$CHECKED_LIST; else OPT_INSTALL_DOMAINS=$CHECKED_LIST; fi;;
    "") ;;
    *) if [ "${KV_STRICT:-0}" = 1 ]; then die "unknown key '$1'"; fi
       warn "unknown option '$1' ignored";;
  esac
}

reset_options() {
  OPT_STRICT_DNS=1; OPT_STRICT_TRUSTD=0; OPT_ALLOW_SIMULATOR=0; OPT_ALLOW_GUI=0; OPT_EXTRA_LOCAL_PORTS=""
  OPT_ALLOW_BROWSER=0; OPT_TASK_SUMMARY=""; OPT_TOOLS_BREW=""; OPT_TOOLS_NPM=""; OPT_TOOLS_PIP=""
  OPT_ALLOW_DOMAINS=""; OPT_INSTALL_DOMAINS=""
}

# check_list KEY VALUE REGEX: validates a whitespace-separated list; dies in the calling shell on
# failure (never call it through $(...)); the normalised list is left in CHECKED_LIST.
check_list() {
  local -a items
  local item out="" i n
  CHECKED_LIST=""
  read -r -a items <<< "$2" || true
  n=${#items[@]}
  [ "$n" -le "$LIST_MAX" ] || die "$1: more than $LIST_MAX items"
  i=0
  while [ "$i" -lt "$n" ]; do
    item=${items[$i]}
    [[ "$item" =~ $3 ]] || die "$1: invalid item '$item'"
    out="$out${out:+ }$item"
    i=$((i + 1))
  done
  CHECKED_LIST=$out
}

# read_kv_stream: reads KEY=VALUE lines on stdin. With KV_STRICT=1 (task profile) unknown and
# duplicate keys are fatal; with KV_STRICT=0 (options file) unknown keys only warn.
read_kv_stream() {
  local k v seen=" "
  while IFS='=' read -r k v || [ -n "$k" ]; do
    k=$(printf '%s' "$k" | tr -d '[:space:]')
    case "$k" in ''|'#'*) continue;; esac
    v=$(printf '%s' "$v" | sed -e 's/[[:space:]]#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//')
    if [ "${KV_STRICT:-0}" = 1 ]; then
      case "$seen" in *" $k "*) die "duplicate key '$k'";; esac
      seen="$seen$k "
    fi
    set_option "$k" "$v"
  done
}

apply_env_overrides() {
  if [ -n "${STRICT_DNS:-}" ]; then set_option STRICT_DNS "$STRICT_DNS"; fi
  if [ -n "${STRICT_TRUSTD:-}" ]; then set_option STRICT_TRUSTD "$STRICT_TRUSTD"; fi
  if [ -n "${ALLOW_SIMULATOR:-}" ]; then set_option ALLOW_SIMULATOR "$ALLOW_SIMULATOR"; fi
  if [ -n "${ALLOW_GUI:-}" ]; then set_option ALLOW_GUI "$ALLOW_GUI"; fi
  if [ -n "${AGENT_LOCAL_PORTS:-}" ]; then set_option EXTRA_LOCAL_PORTS "$AGENT_LOCAL_PORTS"; fi
  if [ -n "${EXTRA_LOCAL_PORTS:-}" ]; then set_option EXTRA_LOCAL_PORTS "$EXTRA_LOCAL_PORTS"; fi
  return 0
}

load_options() {
  reset_options; KV_STRICT=0; if [ -f "$STATE/options" ]; then read_kv_stream < "$STATE/options"; fi; apply_env_overrides
}

# Task profile: untrusted KEY=VALUE text written by the AI flow, parsed by root. Never sourced or
# eval'ed. Precedence: baseline, then profile, then environment overrides.
load_task_profile() {
  local f=${1:-}
  [ -n "$f" ] || die "profile path is empty"
  case "$f" in /*) ;; *) f="$CALLER_PWD/$f";; esac
  [ -e "$f" ] || [ -L "$f" ] || die "profile '$f' not found"
  [ -f "$f" ] && [ ! -L "$f" ] || die "profile '$f' must be a regular file (no symlink)"
  [ "$(wc -c < "$f" | tr -d ' ')" -le "$PROFILE_MAX_BYTES" ] || die "profile larger than $PROFILE_MAX_BYTES bytes"
  [ "$(wc -l < "$f" | tr -d ' ')" -le 64 ] || die "profile has more than 64 lines"
  if LC_ALL=C grep -q '[^[:print:][:space:]]' "$f"; then die "profile contains non-printable bytes"; fi
  PROFILE_TEXT=$(cat "$f")
  PROFILE_GIVEN=1
  apply_task_profile
}

apply_task_profile() {
  reset_options; KV_STRICT=1; read_kv_stream <<< "$PROFILE_TEXT"; KV_STRICT=0; apply_env_overrides
}

# profile_delta: one line per permissive deviation of the final option values from the baseline.
# STRICT_TRUSTD=1 is stricter than baseline and is therefore not a delta.
profile_delta() {
  if [ "$OPT_STRICT_DNS" = 0 ]; then echo "  STRICT_DNS: 0"; fi
  if [ "$OPT_ALLOW_SIMULATOR" = 1 ]; then echo "  ALLOW_SIMULATOR: 1"; fi
  if [ "$OPT_ALLOW_GUI" = 1 ]; then echo "  ALLOW_GUI: 1"; fi
  if [ "$OPT_ALLOW_BROWSER" = 1 ]; then echo "  ALLOW_BROWSER: 1"; fi
  if [ -n "$OPT_EXTRA_LOCAL_PORTS" ]; then echo "  EXTRA_LOCAL_PORTS: $OPT_EXTRA_LOCAL_PORTS"; fi
  if [ -n "$OPT_ALLOW_DOMAINS" ]; then echo "  ALLOW_DOMAINS: $OPT_ALLOW_DOMAINS"; fi
  if [ -n "$OPT_INSTALL_DOMAINS" ]; then echo "  INSTALL_DOMAINS: $OPT_INSTALL_DOMAINS"; fi
  if [ -n "$OPT_TOOLS_BREW" ]; then echo "  TOOLS_BREW: $OPT_TOOLS_BREW"; fi
  if [ -n "$OPT_TOOLS_NPM" ]; then echo "  TOOLS_NPM: $OPT_TOOLS_NPM"; fi
  if [ -n "$OPT_TOOLS_PIP" ]; then echo "  TOOLS_PIP: $OPT_TOOLS_PIP"; fi
  return 0
}

# Owner-consent gate. Runtime escalation is exactly the owner-run commands allow, unlock and lock
# (plus option edits); there is deliberately no agent-callable approval path.
# Sets CONSENT_RECORD, which cmd_create writes to consent.log once the state dir exists.
consent_gate() {
  local delta summary c
  delta=$(profile_delta)
  if [ -z "$delta" ]; then info "no capabilities beyond baseline"; return 0; fi
  if ! [ -t 0 ] || ! [ -t 1 ]; then
    die "capabilities beyond baseline need the owner at a terminal: rerun create interactively"
  fi
  summary=$(printf '%s' "$OPT_TASK_SUMMARY" | sanitize)
  echo ""
  echo "=== Sandbox '$NAME' asks for capabilities beyond the baseline ==="
  echo "Task: ${summary:-(no TASK_SUMMARY given)}"
  echo "$delta"
  echo "Each item above widens what the agent can reach."
  echo "INSTALL_DOMAINS hosts are reachable only during the install window; ALLOW_DOMAINS hosts stay reachable at run time."
  if [ -n "$OPT_TOOLS_NPM" ] || [ -n "$OPT_TOOLS_PIP" ] || [ "$OPT_ALLOW_BROWSER" = 1 ]; then
    warn "install command lines for npm, pip and the browser are unverified (rows T-W6/T-W7 in TEST-CHECKLIST.md)"
  fi
  if [ -z "$OPT_INSTALL_DOMAINS" ]; then
    warn "no INSTALL_DOMAINS set: no registry host is shipped, so package installs will fail until you list hosts"
  fi
  echo ""
  read -r -p "Type the sandbox name '$NAME' to approve: " c || c=""
  [ "$c" = "$NAME" ] || die "not approved; nothing was changed"
  CONSENT_RECORD="$(date '+%Y-%m-%d %H:%M:%S') owner=${ADMIN:-unknown} sandbox=$NAME approved"
  CONSENT_RECORD="$CONSENT_RECORD
$delta"
  return 0
}

set_vars() {
  NAME="${1:-}"
  [[ "$NAME" =~ $NAME_RE ]] || die "NAME must be 1-20 chars: a-z, 0-9, '-', starting with a letter"
  USER_NAME="agent-$NAME"
  HOME_DIR="/Users/$USER_NAME"
  STATE="$BASE/$NAME"
  SOCK="$HOME_DIR/tmp/tmux.sock"
  ATMP="/private/tmp/agent-$NAME"           # the only part of /tmp the agent may use
  PROXY_LABEL="com.agent-sandbox.proxy.$NAME"
  OUTER_SOCK="agsb-$NAME"
  UID_N=""; PORT=""; CTMP=""; CDMN=""
  if dscl . -read "/Users/$USER_NAME" UniqueID >/dev/null 2>&1; then
    UID_N=$(dscl . -read "/Users/$USER_NAME" UniqueID | awk '{print $2}')
    [[ "$UID_N" =~ ^[0-9]+$ ]] || die "unexpected UniqueID for $USER_NAME"
    CTMP="/private/tmp/claude-$UID_N"       # Claude Code's own temp dir: fixed path, ignores TMPDIR
    CDMN="/private/tmp/cc-daemon-$UID_N"    # Claude Code's background-task daemon (socket); not pre-created
    # Per-sandbox ports, so the agent never shares a port number with your own tools.
    PORT=$((20000 + UID_N % 10000))                     # proxy (listener owned by you)
    DEV_LO=$((30000 + (UID_N % 1000) * 10)); DEV_HI=$((DEV_LO + 9))   # agent's own servers
    ADB_PORT=$DEV_LO; METRO_PORT=$((DEV_LO + 1))
    EMU_PORT=$((5680 - 2 * (UID_N % 60))); EMU_PORT2=$((EMU_PORT + 1)) # emulator console/adb pair
  fi
  load_options
}
need_user() {
  [ -n "$UID_N" ] || die "sandbox '$NAME' does not exist (run: create $NAME)"
  [ -d "$STATE" ] || die "state dir $STATE missing; recreate the sandbox"
}
# dseditgroup exits non-zero for "not a member", which pipefail would turn into a false "admin";
# read its output instead. Anything but an explicit "no" counts as admin (fail closed).
in_admin_group() {
  local out
  out=$(dseditgroup -o checkmember -m "$USER_NAME" admin 2>&1) || true
  case "$out" in no*) return 1;; *) return 0;; esac
}

find_tmux() {   # find_tmux [optional]
  TMUX_BIN=""
  local c v maj min
  for c in /opt/homebrew/bin/tmux /usr/local/bin/tmux; do
    if [ -x "$c" ]; then TMUX_BIN="$c"; break; fi
  done
  if [ -z "$TMUX_BIN" ]; then
    if [ "${1:-}" = optional ]; then return 0; fi
    die "tmux not found. As your normal user run: brew install tmux"
  fi
  v=$("$TMUX_BIN" -V 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+' | head -1 || true)
  maj=${v%%.*}; min=${v#*.}
  if [ -z "$v" ] || [ "$maj" -lt 3 ] || { [ "$maj" -eq 3 ] && [ "$min" -lt 3 ]; }; then
    die "tmux >= 3.3 required (older tmux passes escape sequences straight to your terminal); found '${v:-unknown}'"
  fi
}

# --- run things as the agent ------------------------------------------------------
build_env() {
  AGENT_ENV=(
    "HOME=$HOME_DIR" "USER=$USER_NAME" "LOGNAME=$USER_NAME" "SHELL=/bin/zsh"
    "PATH=$HOME_DIR/homebrew/bin:$HOME_DIR/homebrew/sbin:$HOME_DIR/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    "TMPDIR=$HOME_DIR/tmp/" "TMUX_TMPDIR=$HOME_DIR/tmp" "HOMEBREW_TEMP=$HOME_DIR/tmp"
    "TERM=xterm-256color" "LANG=en_US.UTF-8"
    "HTTPS_PROXY=http://127.0.0.1:$PORT" "https_proxy=http://127.0.0.1:$PORT"
    "HTTP_PROXY=http://127.0.0.1:$PORT" "http_proxy=http://127.0.0.1:$PORT"
    "NO_PROXY=localhost,127.0.0.1,::1" "no_proxy=localhost,127.0.0.1,::1"
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1" "DISABLE_AUTOUPDATER=1"
    "ENABLE_CLAUDEAI_MCP_SERVERS=false" "CLAUDE_CODE_CERT_STORE=bundled"
    "HOMEBREW_NO_ANALYTICS=1" "HOMEBREW_NO_AUTO_UPDATE=1" "HOMEBREW_NO_ENV_HINTS=1"
    "ANDROID_HOME=$HOME_DIR/Library/Android/sdk" "ANDROID_SDK_ROOT=$HOME_DIR/Library/Android/sdk"
    "ANDROID_USER_HOME=$HOME_DIR/.android" "ANDROID_ADB_SERVER_PORT=$ADB_PORT"
    "AGENT_EMULATOR_PORT=$EMU_PORT" "RCT_METRO_PORT=$METRO_PORT" "AGENT_DEV_PORTS=$DEV_LO-$DEV_HI"
  )
}

# agent_exec sb|plain CMD...  - as the agent, in the agent's own launchd bootstrap (not your GUI
# session's), no controlling terminal, stdin /dev/null. Pipe the output through sanitize.
agent_exec() {
  local mode="$1"; shift
  [ -n "$PYTHON" ] || die "python3 (Command Line Tools) not found"
  build_env
  local -a sb=()
  if [ "$mode" = sb ]; then sb=(/usr/bin/sandbox-exec -f "$STATE/profile.sb"); fi
  /bin/launchctl asuser "$UID_N" /usr/bin/sudo -n -u "$USER_NAME" -H /usr/bin/env -i "${AGENT_ENV[@]}" \
    "$PYTHON" -I -S -c "$SETSID_PY" ${sb[@]+"${sb[@]}"} "$@" </dev/null
}
as_agent()    { agent_exec plain "$@"; }   # unsandboxed: only for audit DAC tests
as_agent_sb() { agent_exec sb "$@"; }      # everything the agent actually runs

tmux_agent()  { as_agent_sb "$TMUX_BIN" -S "$SOCK" "$@"; }
has_session() { tmux_agent has-session -t "${1:-claude}" >/dev/null 2>&1; }
tmux_server_up() { tmux_agent list-sessions >/dev/null 2>&1; }
gui_session() { launchctl print "gui/$UID_N" >/dev/null 2>&1; }

# Kill every process of the agent and tear down its launchd user domain (LaunchAgents, etc.).
kill_agent_procs() {
  launchctl bootout "user/$UID_N" >/dev/null 2>&1 || true
  local i=0
  while pgrep -U "$UID_N" >/dev/null 2>&1; do
    pkill -9 -U "$UID_N" >/dev/null 2>&1 || true
    i=$((i + 1))
    if [ "$i" -ge 20 ]; then die "processes of $USER_NAME keep reappearing"; fi
    sleep 0.25
  done
}

ensure_agent_dirs() {
  local d
  for d in "$HOME_DIR/tmp" "$HOME_DIR/workspace" "$HOME_DIR/.config" "$HOME_DIR/.config/agent-sandbox"; do
    if [ ! -d "$d" ]; then mkdir "$d"; chown -h "$UID_N:20" "$d"; fi
  done
  chmod 700 "$HOME_DIR"
  # /tmp is world-writable: anyone could pre-create this name as a symlink or foreign dir.
  for d in "$ATMP" ${CTMP:+"$CTMP"}; do
    if [ -L "$d" ] || { [ -e "$d" ] && { [ ! -d "$d" ] || [ "$(stat -f %u "$d")" != "$UID_N" ]; }; }; then
      rm -rf "$d"
    fi
    if [ ! -d "$d" ]; then mkdir -m 700 "$d"; chown -h "$UID_N:20" "$d"; fi
  done
}

# --- file generation ------------------------------------------------------------
write_proxy() {
  cat > "$BASE/proxy.py.new" <<'PYEOF'
# agent-sandbox allowlist proxy (CONNECT only). Runs as the admin user under launchd.
# - host must be in an allowlist file (re-read on every request), port 443 only, no IP literals
# - resolves the name itself and dials only public addresses (no LAN/loopback via DNS tricks)
# - requires the TLS ClientHello SNI to equal the CONNECT host (stops CDN domain fronting by SNI)
# - every decision is logged, sanitized, one line each
import argparse, asyncio, ipaddress, resource, socket, time

MAX_LINE = 8192
MAX_HEADERS = 64
MAX_CONN = 256
NOFILE = 4096   # each tunnel holds two sockets; launchd's default of 256 runs out first
IDLE = 900
HELLO_TIMEOUT = 15
MAX_HELLO = 65536


def clean(s, n=160):
    return "".join(c if 32 <= ord(c) < 127 else "?" for c in str(s))[:n]


def parse_sni(hs):
    """hs = handshake bytes starting at the message type. Returns the SNI host name or None."""
    try:
        if len(hs) < 4 or hs[0] != 0x01:
            return None
        p = 4 + 2 + 32                                  # header, client_version, random
        p += 1 + hs[p]                                  # session id
        p += 2 + int.from_bytes(hs[p:p + 2], "big")     # cipher suites
        p += 1 + hs[p]                                  # compression methods
        end = min(len(hs), p + 2 + int.from_bytes(hs[p:p + 2], "big"))
        p += 2
        while p + 4 <= end:
            etype = int.from_bytes(hs[p:p + 2], "big")
            elen = int.from_bytes(hs[p + 2:p + 4], "big")
            p += 4
            if etype == 0:                              # server_name
                q, qend = p + 2, p + elen
                while q + 3 <= qend:
                    ntype = hs[q]
                    nlen = int.from_bytes(hs[q + 1:q + 3], "big")
                    q += 3
                    if ntype == 0:
                        return hs[q:q + nlen].decode("ascii").lower().rstrip(".")
                    q += nlen
                return None
            p += elen
    except Exception:
        return None
    return None


async def read_client_hello(reader):
    raw, hs = b"", b""
    while True:
        hdr = await reader.readexactly(5)
        if hdr[0] != 0x16:
            raise ValueError("not a TLS handshake")
        ln = int.from_bytes(hdr[3:5], "big")
        if ln > 18432:
            raise ValueError("record too large")
        frag = await reader.readexactly(ln)
        raw += hdr + frag
        hs += frag
        if len(hs) >= 4 and len(hs) >= 4 + int.from_bytes(hs[1:4], "big"):
            return raw, hs
        if len(raw) > MAX_HELLO:
            raise ValueError("ClientHello too large")


class Proxy:
    def __init__(self, allow_files, log_file):
        self.allow_files = allow_files
        self.logf = open(log_file, "a", buffering=1)
        self.sem = asyncio.Semaphore(MAX_CONN)

    def log(self, verdict, text):
        self.logf.write("%s %-5s %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), verdict, clean(text, 300)))

    def allowed(self, host):
        host = host.lower().rstrip(".")
        err = None
        for path in self.allow_files:
            try:
                with open(path) as f:
                    lines = f.read().splitlines()
            except FileNotFoundError:   # allowlist.extra.txt exists only while an install window is open
                continue
            except OSError as e:        # e.g. EMFILE: fail closed, but say why
                err = e
                continue
            for raw in lines:
                e = raw.split("#", 1)[0].strip().lower()
                if not e:
                    continue
                if e.startswith("."):                   # ".example.com" = apex + subdomains
                    if host == e[1:] or host.endswith(e):
                        return True
                elif host == e:                         # "example.com" = exact host only
                    return True
        if err is not None:
            self.log("FAIL", "allowlist unreadable, denying %s: %r" % (host, err))
            return None   # caller answers 503: overload, not a policy decision
        return False

    async def resolve(self, host):
        try:
            infos = await asyncio.get_running_loop().getaddrinfo(host, 443, type=socket.SOCK_STREAM)
        except Exception:
            return []
        out = []
        for _fam, _t, _p, _c, sa in infos:
            try:
                ip = ipaddress.ip_address(sa[0])
            except ValueError:
                continue
            if getattr(ip, "ipv4_mapped", None):
                ip = ip.ipv4_mapped
            if ip.is_global and not ip.is_multicast and str(ip) not in out:
                out.append(str(ip))
        return out

    async def reply(self, writer, status):
        writer.write(("HTTP/1.1 %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" % status).encode())
        try:
            await writer.drain()
        except Exception:
            pass

    async def pipe(self, cr, cw, ur, uw):
        counts = [0, 0]
        last = [time.monotonic()]

        async def copy(r, w, i):
            try:
                while True:
                    d = await r.read(65536)
                    if not d:
                        break
                    counts[i] += len(d)
                    last[0] = time.monotonic()
                    w.write(d)
                    await w.drain()
            except Exception:
                pass
            finally:
                try:
                    if w.can_write_eof():
                        w.write_eof()
                except Exception:
                    pass

        async def idle_watch():
            while True:
                await asyncio.sleep(30)
                if time.monotonic() - last[0] > IDLE:
                    for w in (cw, uw):
                        try:
                            w.close()
                        except Exception:
                            pass
                    return

        watcher = asyncio.ensure_future(idle_watch())
        try:
            await asyncio.gather(copy(cr, uw, 0), copy(ur, cw, 1))
        finally:
            watcher.cancel()
            try:
                uw.close()
            except Exception:
                pass
        return counts

    async def handle(self, reader, writer):
        if self.sem.locked():
            await self.reply(writer, "503 Service Unavailable")
            writer.close()
            return
        async with self.sem:
            await self.handle2(reader, writer)

    async def handle2(self, reader, writer):
        try:
            req = await asyncio.wait_for(reader.readline(), 15)
            parts = req.decode("latin-1").split()
            for _ in range(MAX_HEADERS + 1):
                h = await asyncio.wait_for(reader.readline(), 15)
                if h in (b"\r\n", b"\n", b""):
                    break
            else:
                self.log("DENY", "too many headers")
                return await self.reply(writer, "431 Request Header Fields Too Large")
            if len(parts) < 2 or parts[0].upper() != "CONNECT":
                self.log("DENY", "non-CONNECT: " + " ".join(parts[:2]))
                return await self.reply(writer, "405 Method Not Allowed")
            target = parts[1]
            host, _, port = target.rpartition(":")
            host = host.strip("[]").lower().rstrip(".")
            if not host or port != "443":
                self.log("DENY", "only :443 allowed: " + target)
                return await self.reply(writer, "403 Forbidden")
            try:
                ipaddress.ip_address(host)
                self.log("DENY", "IP literal: " + target)
                return await self.reply(writer, "403 Forbidden")
            except ValueError:
                pass
            ok = self.allowed(host)
            if ok is None:
                return await self.reply(writer, "503 Service Unavailable")
            if not ok:
                self.log("DENY", "not in allowlist: " + target)
                return await self.reply(writer, "403 Forbidden")
            ips = await self.resolve(host)
            if not ips:
                self.log("DENY", "unresolvable or non-public address: " + target)
                return await self.reply(writer, "403 Forbidden")
            writer.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            await writer.drain()
            try:
                raw, hs = await asyncio.wait_for(read_client_hello(reader), HELLO_TIMEOUT)
            except Exception as e:
                self.log("DENY", "%s no valid TLS ClientHello (%r)" % (target, e))
                return
            sni = parse_sni(hs)
            if sni != host:
                self.log("DENY", "%s SNI mismatch: %r" % (target, sni))
                return
            ur = uw = None
            for ip in ips[:3]:
                try:
                    ur, uw = await asyncio.wait_for(asyncio.open_connection(ip, 443), 15)
                    break
                except Exception as e:
                    self.log("FAIL", "%s via %s: %r" % (target, ip, e))
            if uw is None:
                return
            self.log("ALLOW", "%s (%s)" % (target, ip))
            uw.write(raw)
            await uw.drain()
            up, down = await self.pipe(reader, writer, ur, uw)
            self.log("CLOSE", "%s up=%d down=%d" % (target, up + len(raw), down))
        except Exception:
            pass
        finally:
            try:
                writer.close()
            except Exception:
                pass


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, required=True)
    ap.add_argument("--allow", action="append", required=True)
    ap.add_argument("--log", required=True)
    a = ap.parse_args()
    try:
        _soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
        want = NOFILE if hard == resource.RLIM_INFINITY else min(NOFILE, hard)
        resource.setrlimit(resource.RLIMIT_NOFILE, (want, hard))
    except (ValueError, OSError):
        pass
    p = Proxy(a.allow, a.log)
    server = await asyncio.start_server(p.handle, "127.0.0.1", a.port, limit=MAX_LINE)
    p.log("START", "listening on 127.0.0.1:%d, open files limit %d" % (a.port, resource.getrlimit(resource.RLIMIT_NOFILE)[0]))
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
PYEOF
  chmod 644 "$BASE/proxy.py.new"; mv -f "$BASE/proxy.py.new" "$BASE/proxy.py"
}

write_proxy_plist() {
  cat > "$STATE/proxy.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$PROXY_LABEL</string>
  <key>UserName</key><string>$ADMIN</string>
  <key>ProgramArguments</key><array>
    <string>$PYTHON</string><string>-I</string><string>-S</string><string>$BASE/proxy.py</string>
    <string>--port</string><string>$PORT</string>
    <string>--allow</string><string>$STATE/allowlist.txt</string>
    <string>--allow</string><string>$STATE/allowlist.extra.txt</string>
    <string>--log</string><string>$STATE/var/proxy.log</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>ProcessType</key><string>Background</string>
  <key>SoftResourceLimits</key><dict><key>NumberOfFiles</key><integer>4096</integer></dict>
  <key>HardResourceLimits</key><dict><key>NumberOfFiles</key><integer>4096</integer></dict>
  <key>StandardErrorPath</key><string>$STATE/var/proxy.err</string>
</dict></plist>
EOF
  chown root:wheel "$STATE/proxy.plist"; chmod 644 "$STATE/proxy.plist"
}

profile_body() {   # profile_body full|core
  local H="$HOME_DIR" D="/System/Volumes/Data$HOME_DIR" T="$ATMP" C="${CTMP:-$ATMP}" B="${CDMN:-$ATMP}"
  cat <<EOF
(version 1)
;; agent-sandbox profile for $USER_NAME - generated, do not edit (use profile.extra.sb).
;; Seatbelt is defence in depth here; DAC (the user account) and pf are the boundaries.
;; Later rules take precedence over earlier ones.
(allow default)

;; ---- reads: other users' data, shared temp dirs, your service data and logs ----
(deny file-read*
  (subpath "/Users") (subpath "/System/Volumes/Data/Users")
  (subpath "/Volumes") (subpath "/System/Volumes/Data/Volumes")
  (subpath "/private/var/root") (subpath "/Library/Keychains") (subpath "/private/var/db/dslocal")
  (subpath "/private/tmp") (subpath "/private/var/tmp")
  (subpath "/opt/homebrew/var") (subpath "/opt/homebrew/etc")
  (subpath "/usr/local/var") (subpath "/usr/local/etc")
  (subpath "/Library/Logs") (subpath "/private/var/log"))
(allow file-read-metadata
  (literal "/Users") (literal "/System/Volumes/Data/Users") (literal "/Volumes")
  (literal "/private/tmp") (literal "/private/var/tmp"))
(allow file-read* (subpath "$H") (subpath "$D") (subpath "$T") (subpath "$C") (subpath "$B"))

;; ---- writes: own home, own temp dir, per-user caches (DAC-protected), a few devices ----
(deny file-write*)
(allow file-write*
  (subpath "$H") (subpath "$D") (subpath "$T") (subpath "$C") (subpath "$B") (subpath "/private/var/folders")
  (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty") (literal "/dev/ptmx")
  (literal "/dev/dtracehelper") (regex #"^/dev/ttys[0-9]+\$") (subpath "/dev/fd"))

;; ---- bash here-documents in the shared temp dirs ----
;; brew re-execs itself through env -i, which drops TMPDIR. bash then probes /var/tmp and /tmp with
;; access(W_OK) on the directory itself; if that is denied it falls back to the cwd ("/", denied).
;; The literal dirs: root-owned and sticky, so DAC still blocks any change to the dirs themselves.
;; Inside them only bash's own here-doc names (sh-thd-N): created O_EXCL, mode 0600, unlinked at once.
;; Plain regexes only (same constructs as the ttys rule): an optional group here never matched.
(allow file-write* (literal "/private/var/tmp") (literal "/private/tmp"))
(allow file-read* file-write*
  (regex #"^/private/var/tmp/sh-thd-[0-9]+\$") (regex #"^/private/tmp/sh-thd-[0-9]+\$"))
;; Claude Code's per-command working-directory files (fixed /tmp path, ignores TMPDIR).
(allow file-read* file-write* (regex #"^/private/tmp/claude-[0-9a-f]+-cwd\$"))

;; ---- helpers for persistence, privilege, IPC into other sessions (path-based: speed bump only) ----
(deny process-exec
  (literal "/usr/bin/crontab") (literal "/usr/bin/at") (literal "/usr/bin/atq") (literal "/usr/bin/atrm")
  (literal "/usr/bin/batch") (literal "/bin/launchctl") (literal "/usr/bin/sudo") (literal "/usr/bin/su")
  (literal "/usr/bin/login") (literal "/usr/bin/osascript") (literal "/usr/bin/open")
  (literal "/usr/bin/shortcuts") (literal "/usr/bin/automator") (literal "/usr/sbin/screencapture")
  (literal "/usr/bin/pbcopy") (literal "/usr/bin/pbpaste") (literal "/usr/sbin/sysadminctl")
  (literal "/usr/bin/dscl") (literal "/usr/sbin/dseditgroup") (literal "/usr/bin/passwd")
  (literal "/usr/sbin/pfctl") (literal "/usr/bin/write") (literal "/usr/bin/wall") (literal "/usr/bin/tccutil"))

;; ---- no nested sandbox: macOS refuses sandbox_apply inside this profile anyway. Hiding
;; sandbox-exec makes Homebrew see its own sandbox as unavailable and rely on this one instead. ----
(deny file-read* process-exec (literal "/usr/bin/sandbox-exec"))

;; ---- Mach services that reach other sessions or leave the sandbox ----
(deny mach-lookup
  (global-name "com.apple.pasteboard.1")
  (global-name "com.apple.coreservices.appleevents"))

;; ---- network: loopback only (pf narrows ports), unix sockets only inside own dirs ----
(deny network*)
(allow network-outbound (remote ip "localhost:*"))
(allow network-inbound (local ip "localhost:*"))
(allow network-bind (local ip "localhost:*"))
(allow network-bind network-inbound (local unix-socket))
(allow network-outbound (subpath "$H") (subpath "$D") (subpath "$T") (subpath "$C") (subpath "$B") (literal "/private/var/run/syslog"))
EOF
  if [ "$OPT_STRICT_DNS" = 1 ]; then
    cat <<'EOF'
;; STRICT_DNS: no system resolver (DNS-tunnel exfiltration). The proxy resolves allowed names.
(deny network-outbound (literal "/private/var/run/mDNSResponder"))
(deny mach-lookup (global-name "com.apple.dnssd.service"))
EOF
  else
    echo '(allow network-outbound (literal "/private/var/run/mDNSResponder"))'
  fi
  if [ "$OPT_STRICT_TRUSTD" = 1 ]; then
    echo '(deny mach-lookup (global-name "com.apple.trustd") (global-name "com.apple.trustd.agent"))'
  fi
  if [ "$OPT_ALLOW_GUI" != 1 ]; then
    echo '(deny mach-lookup (global-name "com.apple.windowserver.active"))'
  fi
  if [ "$OPT_ALLOW_SIMULATOR" != 1 ]; then
    echo '(deny mach-lookup (global-name "com.apple.CoreSimulator.CoreSimulatorService"))'
  fi
  if [ "$1" = full ]; then
    cat <<'EOF'
;; ---- hardening that may not compile on every macOS release (dropped with a warning if so) ----
(deny appleevent-send)
(deny lsopen)
EOF
  fi
  if [ -f "$STATE/profile.extra.sb" ]; then cat "$STATE/profile.extra.sb"; fi
  return 0
}

write_profile() {
  local f="$STATE/profile.sb" mode
  for mode in full core; do
    profile_body "$mode" > "$f.new"
    if /usr/bin/sandbox-exec -f "$f.new" /usr/bin/true >/dev/null 2>&1; then
      chmod 644 "$f.new"; mv -f "$f.new" "$f"
      echo "$mode" > "$STATE/profile.status"
      if [ "$mode" = core ]; then warn "Seatbelt hardening block (appleevent-send/lsopen) did not compile; using core profile"; fi
      return 0
    fi
  done
  rm -f "$f.new"
  die "Seatbelt profile does not compile: run  sandbox-exec -f <(sudo cat $f) /usr/bin/true  to see why"
}

# ephemeral_range: sets EPH_LO/EPH_HI to the ports the kernel hands out to loopback clients
# (union of portrange first..last and hifirst..hilast; 49152-65535 when sysctl is unavailable).
ephemeral_range() {
  local k v
  EPH_LO=""; EPH_HI=""
  for k in first hifirst; do
    v=$(sysctl -n "net.inet.ip.portrange.$k" 2>/dev/null || true)
    if [[ "$v" =~ ^[0-9]+$ ]] && { [ -z "$EPH_LO" ] || [ "$v" -lt "$EPH_LO" ]; }; then EPH_LO=$v; fi
  done
  for k in last hilast; do
    v=$(sysctl -n "net.inet.ip.portrange.$k" 2>/dev/null || true)
    if [[ "$v" =~ ^[0-9]+$ ]] && { [ -z "$EPH_HI" ] || [ "$v" -gt "$EPH_HI" ]; }; then EPH_HI=$v; fi
  done
  EPH_LO=${EPH_LO:-49152}; EPH_HI=${EPH_HI:-65535}
}

# split_local_ports: splits OPT_EXTRA_LOCAL_PORTS into EXTRA_OWN (squat-protected agent ports) and
# EXTRA_OUT (items touching the ephemeral range: outbound pass only). The inbound "user !=" rule
# must never cover ephemeral ports: every loopback client on the Mac receives its replies on one,
# so such a rule drops the owner's own localhost traffic (Gradle daemon, IDEs, nc).
split_local_ports() {
  local item a b
  EXTRA_OWN=""; EXTRA_OUT=""
  ephemeral_range
  for item in $(printf '%s' "$OPT_EXTRA_LOCAL_PORTS" | sed -e 's/ *: */:/g' | tr ',' ' '); do
    [[ "$item" =~ ^[0-9]+(:[0-9]+)?$ ]] || die "EXTRA_LOCAL_PORTS: invalid item '$item' (use N or LO:HI)"
    a=${item%%:*}; b=${item##*:}
    a=$((10#$a)); b=$((10#$b))
    [ "$a" -ge 1 ] && [ "$b" -le 65535 ] && [ "$a" -le "$b" ] || die "EXTRA_LOCAL_PORTS: bad port range '$item'"
    if [ "$a" -eq "$b" ]; then item=$a; else item="$a:$b"; fi
    if [ "$a" -le "$EPH_HI" ] && [ "$b" -ge "$EPH_LO" ]; then
      EXTRA_OUT="$EXTRA_OUT${EXTRA_OUT:+, }$item"
    else
      EXTRA_OWN="$EXTRA_OWN${EXTRA_OWN:+, }$item"
    fi
  done
}

write_pf_rules() {
  local own="$DEV_LO:$DEV_HI, $EMU_PORT:$EMU_PORT2" out
  split_local_ports
  if [ -n "$EXTRA_OWN" ]; then own="$own, $EXTRA_OWN"; fi
  out="$PORT, $own"
  if [ -n "$EXTRA_OUT" ]; then
    out="$out, $EXTRA_OUT"
    warn "EXTRA_LOCAL_PORTS $EXTRA_OUT overlaps the ephemeral range $EPH_LO-$EPH_HI: outbound only, not squat-protected"
  fi
  cat > "$STATE/pf.rules.new" <<EOF
# agent-sandbox: $NAME (uid $UID_N) - generated on every lock/run; edit options, not this file
# 1) loopback: the agent may initiate only to its proxy, its own port block and outbound-only extras
pass  out quick on lo0 proto tcp from any to any port { $out } user $UID_N keep state
block drop out quick on lo0 proto tcp from any to any flags S/SA user $UID_N
# 2) other loopback TCP (replies from listeners the agent owns, e.g. an OAuth callback).
#    "no state" is required: pass rules default to "flags S/SA keep state" and would miss replies.
pass  out quick on lo0 proto tcp from any to any user $UID_N no state
# 3) everything else TCP/UDP from this user, any interface, IPv4 and IPv6: dropped
block drop out quick proto { tcp, udp } from any to any user $UID_N
# 4) the agent's ports may only reach listeners the agent owns (stops port-squatting by others;
#    for inbound packets pf's "user" is the listening socket's owner). Never ephemeral ports.
block drop in quick on lo0 proto tcp from any to any port { $own } user != $UID_N
EOF
  pfctl -a "agent-sandbox/$NAME" -nf "$STATE/pf.rules.new" >/dev/null 2>&1 \
    || { cat "$STATE/pf.rules.new" >&2; die "pf rules failed the syntax check"; }
  chmod 644 "$STATE/pf.rules.new"; mv -f "$STATE/pf.rules.new" "$STATE/pf.rules"
}

write_watch_helpers() {
  cat > "$STATE/watch-net.sh" <<'EOF'
#!/bin/bash
# Live proxy log; DENY red, ALLOW green. Control characters stripped before colouring.
echo "network log (proxy decisions)"; echo
tail -n 30 -F "$1" 2>/dev/null | LC_ALL=C tr -cd '[:print:]\n' | awk '
  /DENY|FAIL/ {print "\033[31m" $0 "\033[0m"; fflush(); next}
  /ALLOW/     {print "\033[32m" $0 "\033[0m"; fflush(); next}
  {print; fflush()}'
EOF
  cat > "$STATE/watch-files.sh" <<'EOF'
#!/bin/bash
# Poll for new/changed files in the agent's home (noise filtered, names sanitized, no symlink following).
H="$1"; S=$(mktemp /tmp/agwatch.XXXXXX) || exit 1; trap 'rm -f "$S" "$S.new"' EXIT
echo "file changes under $H"; echo
while true; do
  touch "$S.new"
  find "$H" -type f -newer "$S" \
    -not -path '*/.git/*' -not -path '*/node_modules/*' -not -path "$H/homebrew/*" \
    -not -path "$H/Library/*" -not -path "$H/.claude/*" -not -path '*/.npm/*' \
    -not -path '*/.cache/*' -not -path "$H/tmp/*" 2>/dev/null \
    | LC_ALL=C tr -cd '[:print:]\n' | while IFS= read -r f; do
        printf '%s  ~%s\n' "$(date +%H:%M:%S)" "${f#"$H"}"
      done
  mv -f "$S.new" "$S"
  sleep 2
done
EOF
  chmod 755 "$STATE/watch-net.sh" "$STATE/watch-files.sh"
}

write_outer_tmux_conf() {
  cat > "$BASE/outer-tmux.conf" <<'EOF'
# Viewer-side tmux (runs as root, renders the agent's output). Nothing the agent prints may reach
# your terminal emulator raw: no passthrough, no clipboard (OSC 52), no titles.
set -s set-clipboard off
set -wg allow-passthrough off
set -wg allow-rename off
set -g set-titles off
set -g mouse off
set -g history-limit 5000
set -g update-environment ""
set -g status-left "[agent-sandbox] "
set -g status-left-length 40
set -g status-right "Ctrl-b d detaches; the agent keeps running"
set -g status-right-length 60
EOF
  chmod 644 "$BASE/outer-tmux.conf"
}

write_guard() {
  cat > "$BASE/guard.sh.new" <<EOF
#!/bin/bash
# agent-sandbox guard (root): at boot loads pf; every 10 s verifies it. If protection for
# agent users is missing it kills every agent process (fail-closed). After boot it never
# reloads the main ruleset, so anchors that VPNs/system services inserted are left alone.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
B=$BASE
MARK=/var/run/agent-sandbox.booted
log() { echo "\$(date '+%Y-%m-%d %H:%M:%S') \$*" >> "\$B/guard.log"; }
pf_enabled()      { pfctl -s info 2>/dev/null | grep -q 'Status: Enabled'; }
main_has_anchor() { pfctl -s rules 2>/dev/null | grep -qF '$PF_ANCHOR_LINE'; }
if [ ! -f "\$MARK" ]; then
  if ! grep -qF '$PF_ANCHOR_LINE' /etc/pf.conf; then
    awk '$AWK_INSERT_ANCHOR' /etc/pf.conf > "\$B/pf.conf.new" \\
      && pfctl -nf "\$B/pf.conf.new" >/dev/null 2>&1 && cat "\$B/pf.conf.new" > /etc/pf.conf \\
      && log "re-inserted anchor into /etc/pf.conf (OS update?)"
    rm -f "\$B/pf.conf.new"
  fi
  main_has_anchor || pfctl -f /etc/pf.conf >/dev/null 2>&1
  for d in "\$B"/*/; do
    n=\$(basename "\$d")
    rm -f "\$d/unlocked" "\$d/allowlist.extra.txt"
    if [ -f "\$d/pf.rules" ]; then pfctl -a "agent-sandbox/\$n" -f "\$d/pf.rules" >/dev/null 2>&1 || log "\$n: failed to load rules"; fi
  done
  tok=\$(pfctl -E 2>&1 | awk '/[Tt]oken/ {print \$NF}')
  echo "\$tok" > "\$B/pf.token"
  touch "\$MARK"; log "boot: pf loaded and enabled (token \$tok)"
fi
kill_uid() {
  if pgrep -U "\$1" >/dev/null 2>&1; then
    launchctl bootout "user/\$1" >/dev/null 2>&1
    pkill -9 -U "\$1" >/dev/null 2>&1
    log "FAIL-CLOSED: killed processes of uid \$1 (\$2)"
  fi
}
global=""
if ! pf_enabled; then pfctl -E >/dev/null 2>&1; pf_enabled || global="pf is disabled"; fi
main_has_anchor || global="\${global:+\$global; }main ruleset lost the agent-sandbox anchor"
for d in "\$B"/*/; do
  n=\$(basename "\$d")
  [ -f "\$d/uid" ] && [ -f "\$d/pf.rules" ] || continue
  uid=\$(cat "\$d/uid")
  if [ -n "\$global" ]; then kill_uid "\$uid" "\$global"; continue; fi
  if ! pfctl -a "agent-sandbox/\$n" -s rules 2>/dev/null | grep -qE "user (= )?(\$uid|agent-\$n)( |\\\$)"; then
    pfctl -a "agent-sandbox/\$n" -f "\$d/pf.rules" >/dev/null 2>&1 && log "\$n: reloaded missing anchor rules"
    pfctl -a "agent-sandbox/\$n" -s rules 2>/dev/null | grep -qE "user (= )?(\$uid|agent-\$n)( |\\\$)" \\
      || kill_uid "\$uid" "rules for \$n missing"
  fi
done
trip() {
  kill_uid "\$2" "tripwire: \$3"
  date > "\$B/\$1/tripped"
}
for d in "\$B"/*/; do
  [ -f "\$d/uid" ] || continue
  n=\$(basename "\$d")
  home=/Users/agent-\$n
  uid=\$(cat "\$d/uid")
  if [ -n "\$(ls -A "\$home/Library/LaunchAgents" 2>/dev/null)" ]; then trip "\$n" "\$uid" "LaunchAgents present"; fi
  if [ -e /usr/lib/cron/tabs/agent-\$n ]; then trip "\$n" "\$uid" "crontab present"; fi
  if launchctl print "gui/\$uid" >/dev/null 2>&1 \\
     && ! grep -qE '^ALLOW_GUI=1' "\$d/options" 2>/dev/null \\
     && ! grep -qE '^ALLOW_SIMULATOR=1' "\$d/options" 2>/dev/null \\
     && dscl . -read "/Users/agent-\$n" Password 2>/dev/null | grep -qx 'Password: \*'; then
    trip "\$n" "\$uid" "Aqua/GUI bootstrap while ALLOW_GUI=0 and ALLOW_SIMULATOR=0 and no password"
  fi
done
exit 0
EOF
  chmod 755 "$BASE/guard.sh.new"; mv -f "$BASE/guard.sh.new" "$BASE/guard.sh"
  cat > "$GUARD_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$GUARD_LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$BASE/guard.sh</string></array>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>10</integer>
</dict></plist>
EOF
  chown root:wheel "$GUARD_PLIST"; chmod 644 "$GUARD_PLIST"
  launchctl bootout "system/$GUARD_LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap system "$GUARD_PLIST" >/dev/null 2>&1 || warn "could not load the guard LaunchDaemon"
}

# --- firewall ------------------------------------------------------------------
pf_enabled()      { pfctl -s info 2>/dev/null | grep -q 'Status: Enabled'; }
main_has_anchor() { pfctl -s rules 2>/dev/null | grep -qF "$PF_ANCHOR_LINE"; }
anchor_loaded()   { pfctl -a "agent-sandbox/$NAME" -s rules 2>/dev/null | grep -qE "user (= )?($UID_N|$USER_NAME)( |\$)"; }

ensure_pfconf_line() {
  if grep -qF "$PF_ANCHOR_LINE" /etc/pf.conf; then return 0; fi
  cp -p /etc/pf.conf "$BASE/pf.conf.backup.$(date +%Y%m%d%H%M%S)"
  awk "$AWK_INSERT_ANCHOR" /etc/pf.conf > "$BASE/pf.conf.new"
  pfctl -nf "$BASE/pf.conf.new" >/dev/null 2>&1 || { rm -f "$BASE/pf.conf.new"; die "edited pf.conf fails the syntax check; /etc/pf.conf unchanged"; }
  cat "$BASE/pf.conf.new" > /etc/pf.conf      # keeps owner/mode of /etc/pf.conf
  rm -f "$BASE/pf.conf.new"
  info "added '$PF_ANCHOR_LINE' to /etc/pf.conf (backup in $BASE)"
}

reload_main_ruleset() {
  warn "reloading the main pf ruleset from /etc/pf.conf. This flushes anchors that other software"
  warn "inserted at runtime (VPN kill switches, Internet Sharing): restart those if they misbehave."
  pfctl -f /etc/pf.conf >/dev/null 2>&1 || die "pfctl -f /etc/pf.conf failed"
}

pf_enable() {
  if ! pf_enabled; then
    pfctl -E 2>&1 | awk '/[Tt]oken/ {print $NF}' > "$BASE/pf.token" || true
  fi
  pf_enabled || die "could not enable pf"
}

ensure_pf() {
  mkdir -p "$BASE"; chown root:wheel "$BASE"; chmod 755 "$BASE"
  ensure_pfconf_line
  if ! main_has_anchor; then reload_main_ruleset; fi
  write_guard
  pf_enable
}

lock_net() {   # (re)load this sandbox's pf rules; never opens anything
  write_pf_rules
  if ! main_has_anchor; then ensure_pfconf_line; reload_main_ruleset; fi
  pfctl -a "agent-sandbox/$NAME" -f "$STATE/pf.rules" >/dev/null 2>&1 || die "failed to load pf rules"
  pf_enable
  anchor_loaded || die "pf rules for $USER_NAME are not active after loading"
}

# Hosts opened by the install window: the fixed baseline plus owner-approved INSTALL_DOMAINS only.
window_hosts() {
  local d
  for d in $INSTALL_ALLOW; do printf '%s\n' "$d"; done
  for d in $OPT_INSTALL_DOMAINS; do printf '%s\n' "$d"; done
}

open_install_window() {
  { echo "# temporary install window - removed by lock/run/reboot"
    window_hosts; } > "$STATE/allowlist.extra.txt"
  chmod 644 "$STATE/allowlist.extra.txt"; touch "$STATE/unlocked"
}
close_install_window() { rm -f "$STATE/allowlist.extra.txt" "$STATE/unlocked"; }

with_install_window() {
  open_install_window
  trap 'close_install_window' EXIT
  trap 'close_install_window; exit 130' INT TERM
  local rc=0
  "$@" || rc=$?
  close_install_window
  trap - EXIT INT TERM
  return "$rc"
}

# --- proxy ------------------------------------------------------------------
proxy_ok() {   # listening, and the listener is owned by the admin (not something squatting the port)
  local owners
  owners=$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -Fu 2>/dev/null | grep '^u' | sort -u | tr '\n' ' ' || true)
  [ "$owners" = "u$(id -u "$ADMIN") " ]
}

start_proxy() {
  [ -n "$PYTHON" ] || die "python3 (Command Line Tools) not found"
  mkdir -p "$STATE/var"; chown "$ADMIN" "$STATE/var"; chmod 755 "$STATE/var"
  local log="$STATE/var/proxy.log"
  if [ -f "$log" ] && [ "$(stat -f %z "$log")" -gt 52428800 ]; then mv -f "$log" "$log.1"; fi
  local before after
  before=$(cat "$BASE/proxy.py" "$STATE/proxy.plist" 2>/dev/null | cksum)
  write_proxy; write_proxy_plist
  after=$(cat "$BASE/proxy.py" "$STATE/proxy.plist" | cksum)
  if [ "$before" != "$after" ] && launchctl print "system/$PROXY_LABEL" >/dev/null 2>&1; then
    info "proxy code or job changed: reloading the proxy"
    launchctl bootout "system/$PROXY_LABEL" >/dev/null 2>&1 || true
    sleep 1
  fi
  if ! launchctl print "system/$PROXY_LABEL" >/dev/null 2>&1; then
    launchctl bootstrap system "$STATE/proxy.plist" >/dev/null 2>&1 || die "could not start the proxy job"
  fi
  local i=0
  while [ "$i" -lt 40 ]; do
    if proxy_ok; then return 0; fi
    sleep 0.25; i=$((i + 1))
  done
  die "proxy not listening on 127.0.0.1:$PORT as $ADMIN (see $STATE/var/proxy.err; is the port taken?)"
}
stop_proxy() { launchctl bootout "system/$PROXY_LABEL" >/dev/null 2>&1 || true; }

# --- viewer (watch / attach / shell) ------------------------------------------------
# Your terminal is held only by a root tmux client of a hardened "outer" server. The agent's tmux
# client runs inside an outer pane, as the agent, sandboxed, in the agent's bootstrap - so
# `tmux detach-client -E <cmd>` from the agent runs <cmd> sandboxed, on a pty that is not yours.
outer_tmux() { "$TMUX_BIN" -f "$BASE/outer-tmux.conf" -L "$OUTER_SOCK" "$@"; }
inner_client_cmd() {   # session ro|rw
  local ro=""
  if [ "$2" = ro ]; then ro="-r"; fi
  printf 'exec %q asuser %q %q -n -u %q -H %q -i TERM=xterm-256color HOME=%q LANG=en_US.UTF-8 %q -f %q %q -S %q attach %s -t %q' \
    /bin/launchctl "$UID_N" /usr/bin/sudo "$USER_NAME" /usr/bin/env "$HOME_DIR" \
    /usr/bin/sandbox-exec "$STATE/profile.sb" "$TMUX_BIN" "$SOCK" "$ro" "$1"
}
outer_new() {
  write_outer_tmux_conf
  outer_tmux kill-server >/dev/null 2>&1 || true
  outer_tmux new-session -d -s view -x 220 -y 60 "$1"
}
outer_attach() { exec env -u TMUX "$TMUX_BIN" -f "$BASE/outer-tmux.conf" -L "$OUTER_SOCK" attach -t view; }

start_session() {   # name shell-command [dir]
  tmux_agent -f /dev/null new-session -d -s "$1" -x 200 -y 50 -c "${3:-$HOME_DIR/workspace}" "$2" 2>&1 | sanitize
}

# agent_workdir [DIR]: the directory under ~/workspace that run/shell start in (empty = ~/workspace).
# DIR (--dir) wins; otherwise the single import-* holding a Claude project (.claude/agents), so the
# imported commands and agents load. Root only stats here; it never writes into the agent home.
agent_workdir() {
  local want="${1:-}" d n=0 found=""
  if [ -n "$want" ]; then
    [[ "$want" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]] || die "--dir takes one directory name under ~/workspace"
    [ -d "$HOME_DIR/workspace/$want" ] && [ ! -L "$HOME_DIR/workspace/$want" ] || die "no directory ~/workspace/$want"
    printf '%s' "$want"; return 0
  fi
  for d in "$HOME_DIR"/workspace/import-*; do
    [ -d "$d/.claude/agents" ] && [ ! -L "$d" ] && [ ! -L "$d/.claude" ] || continue
    [[ "${d##*/}" =~ ^import-[A-Za-z0-9._-]+$ ]] || continue
    found=${d##*/}; n=$((n + 1))
  done
  if [ "$n" -eq 1 ]; then printf '%s' "$found"; return 0; fi
  if [ "$n" -gt 1 ]; then warn "several imports hold .claude/: starting in ~/workspace (choose one with --dir)"
  else warn "no import holds .claude/: starting in ~/workspace, where imported flow commands and agents do not load"; fi
  return 0
}

# resolve_src SRC: validated real path of an owner directory to copy from (import/refresh).
resolve_src() {
  local SRC="${1:-}" resolved admin rel
  [ -n "$SRC" ] && [ -d "$SRC" ] && [ ! -L "$SRC" ] || die "SRC_DIR must be a real directory, not a symlink"
  resolved=$(cd "$SRC" && pwd -P)
  admin=$(cd "$ADMIN_HOME" && pwd -P)
  case "$resolved/" in "$admin"/?*/) ;; *) die "SRC must be a directory inside $admin";; esac
  rel=${resolved#"$admin"/}
  case "$rel" in Library|Library/*) die "SRC must not be inside Library";; esac
  case "$rel" in .*|*/.*) die "SRC must not be or be inside a hidden directory";; esac
  case "$resolved" in /Users/agent-*|/var/agent-sandbox|/var/agent-sandbox/*|/private/var/agent-sandbox|/private/var/agent-sandbox/*) die "SRC must not be an agent home or state directory";; esac
  printf '%s' "$resolved"
}

prepare_agent() {   # common to run/shell/update: profile, firewall, proxy, clean slate
  write_profile
  lock_net
  start_proxy
  if ! tmux_server_up; then
    if gui_session; then warn "$USER_NAME has a GUI login session; leaving its processes alone"
    else kill_agent_procs; fi
  fi
  ensure_agent_dirs
}

install_tools() {
  local script='set -e
mkdir -p "$HOME/homebrew" "$HOME/workspace" "$HOME/tmp" "$HOME/.local/bin"
cd "$HOME/tmp"
echo "--- Homebrew into ~/homebrew (non-default prefix: many formulae build from source)"
curl -fsSL https://github.com/Homebrew/brew/tarball/main | tar xz --strip-components 1 -C "$HOME/homebrew"
echo "--- Claude Code (native installer)"
curl -fsSL https://claude.ai/install.sh -o "$HOME/tmp/claude-install.sh"
bash "$HOME/tmp/claude-install.sh"
rm -f "$HOME/tmp/claude-install.sh"
echo "--- Homebrew self-check (fails the install if brew cannot run)"
"$HOME/homebrew/bin/brew" --version'
  as_agent_sb /bin/bash -c "$script" 2>&1 | sanitize
}
# npm needs node: installed through the agent's own Homebrew (shared with the browser/simulator flows)
ensure_agent_node() {
  as_agent_sb /bin/bash -c '[ -x "$HOME/homebrew/bin/node" ] || "$HOME/homebrew/bin/brew" install node' 2>&1 | sanitize
}
# agent_pkg_install SCRIPT [NAME...]: SCRIPT is a static string; package names arrive only as "$@".
agent_pkg_install() {
  local script=$1
  shift
  as_agent_sb /bin/bash -c "$script" _ "$@" 2>&1 | sanitize
}
install_requested_tools() {
  local name
  { for name in $OPT_TOOLS_BREW; do echo "brew $name"; done
    for name in $OPT_TOOLS_NPM; do echo "npm $name"; done
    for name in $OPT_TOOLS_PIP; do echo "pip $name"; done; } > "$STATE/requested-tools"
  chown root:wheel "$STATE/requested-tools"; chmod 644 "$STATE/requested-tools"
  # Explicit "|| return 1": callers run this in an && list, where set -e does not apply.
  if [ -n "$OPT_TOOLS_BREW" ]; then
    agent_pkg_install 'set -e; "$HOME/homebrew/bin/brew" install "$@"' $OPT_TOOLS_BREW || return 1
  fi
  if [ -n "$OPT_TOOLS_NPM" ]; then
    ensure_agent_node || return 1
    # UNCONFIRMED command line (spec contracts rows f); verify with T-W6 and official docs before relying on it
    agent_pkg_install 'set -e; "$HOME/homebrew/bin/npm" install -g --ignore-scripts --prefix "$HOME/.local" "$@"' $OPT_TOOLS_NPM || return 1
  fi
  if [ -n "$OPT_TOOLS_PIP" ]; then
    # UNCONFIRMED command line (spec contracts rows f); verify with T-W6 and official docs before relying on it
    agent_pkg_install 'set -e; PYTHONUSERBASE="$HOME/.local" /usr/bin/python3 -m pip install --user "$@"' $OPT_TOOLS_PIP || return 1
  fi
  return 0
}
install_browser() {
  ensure_agent_node || return 1
  # UNCONFIRMED command lines (spec contracts rows c, f); verify with T-W7 and official docs before relying on them
  as_agent_sb /bin/bash -c 'set -e; "$HOME/homebrew/bin/npm" install -g --ignore-scripts --prefix "$HOME/.local" playwright; "$HOME/.local/bin/playwright" install chromium' 2>&1 | sanitize
}
install_all() {
  install_tools && install_requested_tools || return 1
  if [ "$OPT_ALLOW_BROWSER" = 1 ]; then install_browser; fi
}
update_claude() {
  as_agent_sb /bin/bash -c 'set -e; cd "$HOME/tmp"; curl -fsSL https://claude.ai/install.sh -o i.sh; bash i.sh; rm -f i.sh' 2>&1 | sanitize
}

write_claude_settings() {
  local f="$HOME_DIR/.claude/settings.json"
  if [ -e "$f" ]; then return 0; fi
  mkdir -p "$HOME_DIR/.claude"
  cat > "$f" <<EOF
{
  "env": {
    "HTTPS_PROXY": "http://127.0.0.1:$PORT",
    "HTTP_PROXY": "http://127.0.0.1:$PORT",
    "NO_PROXY": "localhost,127.0.0.1,::1",
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    "DISABLE_AUTOUPDATER": "1",
    "ENABLE_CLAUDEAI_MCP_SERVERS": "false",
    "CLAUDE_CODE_CERT_STORE": "bundled"
  }
}
EOF
  chown -R "$UID_N:20" "$HOME_DIR/.claude"; chmod 600 "$f"
}

create_user() {
  local uid=601 used
  used=$(dscl . -list /Users UniqueID | awk '{print $2}')
  while printf '%s\n' "$used" | grep -qx "$uid"; do uid=$((uid + 1)); done
  [ "$uid" -lt 1000 ] || die "no free UID in 601-999"
  # dscl instead of sysadminctl: no password on any command line, no SecureToken,
  # Password "*" = the account cannot log in at all until you run setpw.
  dscl . -create "/Users/$USER_NAME"
  dscl . -create "/Users/$USER_NAME" UniqueID "$uid"
  dscl . -create "/Users/$USER_NAME" PrimaryGroupID 20
  dscl . -create "/Users/$USER_NAME" UserShell /bin/zsh
  dscl . -create "/Users/$USER_NAME" RealName "Agent $NAME"
  dscl . -create "/Users/$USER_NAME" NFSHomeDirectory "$HOME_DIR"
  dscl . -create "/Users/$USER_NAME" Password '*'
  dscl . -create "/Users/$USER_NAME" IsHidden 1
}

deny_cron() {
  local f
  if [ -f "$CRON_DIR/cron.allow" ] && grep -qx "$USER_NAME" "$CRON_DIR/cron.allow"; then
    warn "$USER_NAME is listed in $CRON_DIR/cron.allow - remove it"
  fi
  for f in "$CRON_DIR/cron.deny" "$CRON_DIR/at.deny"; do
    if touch "$f" 2>/dev/null; then
      if ! grep -qx "$USER_NAME" "$f"; then echo "$USER_NAME" >> "$f"; fi
    else
      warn "cannot write $f (cron/at persistence then relies on Seatbelt only; audit will flag it)"
    fi
  done
}

# =============================================================================
write_options_file() {
  {
    cat <<'EOF'
# agent-sandbox options (root-owned). Uncomment to change; applied on the next run/shell/lock.
# STRICT_DNS=1
# STRICT_TRUSTD=0
# ALLOW_SIMULATOR=0
# ALLOW_GUI=0
# EXTRA_LOCAL_PORTS=
# ALLOW_BROWSER=0
# TASK_SUMMARY=
# TOOLS_BREW=
# TOOLS_NPM=
# TOOLS_PIP=
# ALLOW_DOMAINS=
# INSTALL_DOMAINS=
EOF
    if [ "$OPT_STRICT_DNS" != 1 ]; then echo "STRICT_DNS=$OPT_STRICT_DNS"; fi
    if [ "$OPT_STRICT_TRUSTD" != 0 ]; then echo "STRICT_TRUSTD=$OPT_STRICT_TRUSTD"; fi
    if [ "$OPT_ALLOW_SIMULATOR" != 0 ]; then echo "ALLOW_SIMULATOR=$OPT_ALLOW_SIMULATOR"; fi
    if [ "$OPT_ALLOW_GUI" != 0 ]; then echo "ALLOW_GUI=$OPT_ALLOW_GUI"; fi
    if [ -n "$OPT_EXTRA_LOCAL_PORTS" ]; then echo "EXTRA_LOCAL_PORTS=$OPT_EXTRA_LOCAL_PORTS"; fi
    if [ "$OPT_ALLOW_BROWSER" != 0 ]; then echo "ALLOW_BROWSER=$OPT_ALLOW_BROWSER"; fi
    if [ -n "$OPT_TASK_SUMMARY" ]; then echo "TASK_SUMMARY=$OPT_TASK_SUMMARY"; fi
    if [ -n "$OPT_TOOLS_BREW" ]; then echo "TOOLS_BREW=$OPT_TOOLS_BREW"; fi
    if [ -n "$OPT_TOOLS_NPM" ]; then echo "TOOLS_NPM=$OPT_TOOLS_NPM"; fi
    if [ -n "$OPT_TOOLS_PIP" ]; then echo "TOOLS_PIP=$OPT_TOOLS_PIP"; fi
    if [ -n "$OPT_ALLOW_DOMAINS" ]; then echo "ALLOW_DOMAINS=$OPT_ALLOW_DOMAINS"; fi
    if [ -n "$OPT_INSTALL_DOMAINS" ]; then echo "INSTALL_DOMAINS=$OPT_INSTALL_DOMAINS"; fi
  } > "$STATE/options"
  chmod 644 "$STATE/options"
  if [ "${PROFILE_GIVEN:-0}" = 1 ]; then
    printf '%s\n' "$PROFILE_TEXT" > "$STATE/task-profile"
    chmod 644 "$STATE/task-profile"
  fi
}

cmd_create() {
  set_vars "${1:-}"; find_tmux
  shift || true
  PROFILE_GIVEN=0
  if [ $# -gt 0 ]; then
    [ "$1" = "--profile" ] && [ $# -eq 2 ] || die "usage: create NAME [--profile FILE]"
    load_task_profile "$2"
  fi
  [ -z "$UID_N" ] || die "user $USER_NAME already exists"
  [ ! -e "$HOME_DIR" ] || die "$HOME_DIR already exists"
  xcode-select -p >/dev/null 2>&1 || die "install Xcode Command Line Tools first: xcode-select --install"
  [ -n "$PYTHON" ] || die "python3 (Command Line Tools) not available"
  [ -x /usr/bin/sandbox-exec ] || die "sandbox-exec missing"

  local perm; perm=$(stat -f %Lp "$ADMIN_HOME")
  if (( 8#$perm & 8#077 )); then
    warn "your home ($ADMIN_HOME) is mode $perm. File isolation from the agent rests on Unix"
    warn "permissions once Seatbelt is bypassed (see ESCALATION-PLAN.md). Fix: chmod 700 '$ADMIN_HOME'"
  fi

  consent_gate

  info "creating standard user $USER_NAME (no password, hidden, no SecureToken)"
  create_user
  set_vars "$NAME"
  if [ "${PROFILE_GIVEN:-0}" = 1 ]; then apply_task_profile; fi
  [ -n "$UID_N" ] || die "user creation failed"
  if command -v createhomedir >/dev/null 2>&1; then createhomedir -c -u "$USER_NAME" >/dev/null 2>&1 || true; fi
  mkdir -p "$HOME_DIR"
  chown -R "$UID_N:20" "$HOME_DIR"; chmod 700 "$HOME_DIR"
  if in_admin_group; then
    die "new user ended up in the admin group - aborting (run: destroy $NAME)"
  fi
  deny_cron

  info "generating proxy, Seatbelt profile, firewall rules and guard"
  mkdir -p "$BASE" "$STATE"; chown root:wheel "$BASE" "$STATE"; chmod 755 "$BASE" "$STATE"
  if [ -n "${CONSENT_RECORD:-}" ]; then
    printf '%s\n' "$CONSENT_RECORD" >> "$STATE/consent.log"
    chown root:wheel "$STATE/consent.log"; chmod 644 "$STATE/consent.log"
  fi
  write_options_file
  { echo "# one host per line; '.example.com' also matches subdomains. Re-read on every request."
    for d in $DEFAULT_ALLOW; do echo "$d"; done; } > "$STATE/allowlist.txt"
  for d in $OPT_ALLOW_DOMAINS; do
    [[ "$d" =~ $DOMAIN_RE ]] || continue
    grep -qxF "$d" "$STATE/allowlist.txt" || echo "$d" >> "$STATE/allowlist.txt"
  done
  chmod 644 "$STATE/allowlist.txt"
  ensure_agent_dirs
  write_proxy; write_profile; write_watch_helpers; write_outer_tmux_conf
  ensure_pf
  lock_net
  echo "$UID_N" > "$STATE/uid"      # only now: the guard watches sandboxes that have a uid file
  write_claude_settings

  info "installing Homebrew (~/homebrew) and Claude Code through the proxy (install window open)"
  start_proxy
  with_install_window install_all || die "install failed (network log: $STATE/var/proxy.log)"
  info "install window closed"

  cmd_audit_inner || true
  cat <<EOF

Done. Authenticate with a DEDICATED account (not your own claude.ai account; see ESCALATION-PLAN.md).
Do it from the agent's own sandboxed shell, so no root process ever writes into its home:
  sudo $SELF shell $NAME
     claude setup-token        # open the printed URL in YOUR browser, signed in to the dedicated account
                               # (copy it from a second terminal: sudo $SELF url $NAME)
  then, from a second terminal (the token never leaves the agent):  sudo $SELF token $NAME
     (or by hand in the shell: umask 077; cat > ~/.config/agent-sandbox/auth.env
      with CLAUDE_CODE_OAUTH_TOKEN=... or ANTHROPIC_API_KEY=... from a spend-capped key)
Then:
  sudo $SELF run $NAME            # Claude Code (sandboxed) in tmux
  sudo $SELF watch $NAME          # live view (Claude / network log / file changes)
Ports for the agent: adb $ADB_PORT, emulator $EMU_PORT/$EMU_PORT2 (emulator -port $EMU_PORT), Metro $METRO_PORT, free $DEV_LO-$DEV_HI
Provisioned (owner-approved): TOOLS_BREW='$OPT_TOOLS_BREW' TOOLS_NPM='$OPT_TOOLS_NPM' TOOLS_PIP='$OPT_TOOLS_PIP'
  ALLOW_DOMAINS='$OPT_ALLOW_DOMAINS' INSTALL_DOMAINS='$OPT_INSTALL_DOMAINS' (install window only)
Home: $HOME_DIR   Workspace: $HOME_DIR/workspace   State/logs: $STATE
EOF
}

cmd_run() {
  set_vars "${1:-}"; need_user; find_tmux
  [ ! -e "$STATE/tripped" ] || die "tripwire marker $STATE/tripped exists: the guard killed $USER_NAME after an escape/persistence attempt. Inspect $BASE/guard.log, clean up, then remove the marker"
  shift || true
  local wd=""
  if [ "${1:-}" = "--dir" ]; then [ $# -ge 2 ] || die "usage: run NAME [--dir DIR] [-- claude args]"; wd=$2; shift 2; fi
  if [ "${1:-}" = "--" ]; then shift; fi
  [ -x "$HOME_DIR/.local/bin/claude" ] || die "Claude Code not installed for $USER_NAME (try: update $NAME)"
  if [ -f "$STATE/unlocked" ]; then info "install window was open; closing it"; fi
  close_install_window
  prepare_agent
  pf_enabled && main_has_anchor && anchor_loaded && proxy_ok || die "refusing bypass mode: network boundary not active (run: audit $NAME)"
  if has_session claude; then echo "Session already running. Use: watch $NAME   or   attach $NAME"; return 0; fi
  # Bypass mode is acceptable only because the real controls are the non-admin user, pf, the proxy and
  # Seatbelt; only `run` uses it (`shell`/`attach` are unchanged).
  local args=""
  if [ $# -gt 0 ]; then args=$(printf ' %q' "$@"); fi
  wd=$(agent_workdir "$wd") || exit 1
  info "Claude starts in ~/workspace${wd:+/$wd}"
  local cmd='cd "$HOME/workspace'"${wd:+/$wd}"'" || exit 1; f="$HOME/.config/agent-sandbox/auth.env"; if [ -r "$f" ]; then set -a; . "$f"; set +a; fi; exec "$HOME/.local/bin/claude" --dangerously-skip-permissions'"$args"
  ensure_claude_permissions
  # Same tmux command list as new-session: keep the pane if Claude exits at once, so its error
  # can be shown instead of vanishing with the session.
  tmux_agent -f /dev/null new-session -d -s claude -x 200 -y 50 -c "$HOME_DIR/workspace${wd:+/$wd}" "$cmd" \; \
    set-option -w -t claude remain-on-exit on 2>&1 | sanitize
  sleep 2
  has_session claude || die "session failed to start (check: sudo $SELF audit $NAME)"
  local dead
  dead=$(tmux_agent display-message -p -t claude '#{pane_dead} #{pane_dead_status}' 2>/dev/null | sanitize || true)
  case "$dead" in
    1*)
      warn "Claude Code exited at once (status ${dead#1 }). Its last output:"
      tmux_agent capture-pane -p -t claude 2>/dev/null | sanitize | grep -v '^[[:space:]]*$' | tail -25 | sed 's/^/    /'
      tmux_agent kill-session -t claude >/dev/null 2>&1 || true
      die "session failed to start";;
  esac
  tmux_agent set-option -w -t claude remain-on-exit off >/dev/null 2>&1 || true
  info "running. proxy :$PORT, session 'claude'"
  echo "   watch:  sudo $SELF watch $NAME"
  echo "   attach: sudo $SELF attach $NAME   (Ctrl-b d detaches; Ctrl-b Ctrl-b sends Ctrl-b to the agent)"
}

# Allow rules for the agent's own tools, written by the agent (sandboxed) into its own settings, so
# it works without prompts even where bypass mode is refused; "dontAsk" (deny anything unlisted) is
# reset to acceptEdits. The OS layers stay the boundary; deny rules from any source still win.
ensure_claude_permissions() {
  as_agent_sb "$PYTHON" -I -c '
import json, os, sys
p = os.path.expanduser("~/.claude/settings.json")
try:
    s = json.load(open(p))
except FileNotFoundError:
    s = {}
except ValueError:
    sys.exit("~/.claude/settings.json is not valid JSON; fix or remove it")
perm = s.setdefault("permissions", {})
allow = perm.setdefault("allow", [])
for t in ["Bash", "Edit", "Write", "Read", "Glob", "Grep", "NotebookEdit", "WebFetch", "WebSearch"]:
    if t not in allow:
        allow.append(t)
if perm.get("defaultMode") in (None, "dontAsk", "default"):
    perm["defaultMode"] = "acceptEdits"
os.makedirs(os.path.dirname(p), exist_ok=True)
tmp = p + ".new"
with open(tmp, "w") as f:
    json.dump(s, f, indent=2)
os.chmod(tmp, 0o600)
os.replace(tmp, p)
' 2>&1 | sanitize || die "could not update the agent Claude settings"
}

cmd_attach() {
  set_vars "${1:-}"; need_user; find_tmux
  has_session claude || die "no running session (run: run $NAME)"
  outer_new "$(inner_client_cmd claude rw)"
  outer_attach
}

cmd_watch() {
  set_vars "${1:-}"; need_user; find_tmux
  has_session claude || die "no running session (run: run $NAME)"
  outer_new "$(inner_client_cmd claude ro)"
  outer_tmux split-window -v -l 30% -t view "$(printf 'exec %q %q' "$STATE/watch-net.sh" "$STATE/var/proxy.log")"
  outer_tmux split-window -h -t view "$(printf 'exec %q %q' "$STATE/watch-files.sh" "$HOME_DIR")"
  outer_tmux select-pane -t view.0
  echo "Read-only view. Ctrl-b d detaches (the agent keeps running)."
  outer_attach
}

cmd_shell() {
  set_vars "${1:-}"; need_user; find_tmux
  shift || true
  local wd=""
  if [ "${1:-}" = "--dir" ]; then [ $# -ge 2 ] || die "usage: shell NAME [--dir DIR]"; wd=$2; shift 2; fi
  prepare_agent
  if ! has_session shell; then
    wd=$(agent_workdir "$wd") || exit 1
    info "shell starts in ~/workspace${wd:+/$wd}"
    start_session shell "cd \"\$HOME/workspace${wd:+/$wd}\" 2>/dev/null; exec /bin/zsh -i" "$HOME_DIR/workspace${wd:+/$wd}"
    sleep 0.5
    has_session shell || die "could not start the shell session"
  fi
  info "sandboxed shell as $USER_NAME (exit the shell to end it; Ctrl-b d to leave it running)"
  outer_new "$(inner_client_cmd shell rw)"
  outer_attach
}

# The viewer cannot copy (mouse and OSC 52 are off) and long URLs wrap across lines, so this
# reads the pane on your side: wrapped lines joined, sanitized, and only Claude/Anthropic hosts,
# so the agent cannot hand you an arbitrary link. pbcopy runs as you, never as the agent.
cmd_url() {
  set_vars "${1:-}"; need_user; find_tmux
  local s="${2:-shell}" u host
  case "$s" in shell|claude) ;; *) die "usage: url NAME [shell|claude]";; esac
  has_session "$s" || die "no '$s' session (start it with: $s $NAME)"
  local w
  w=$(tmux_agent display-message -p -t "$s" '#{pane_width}' 2>/dev/null | tr -dc '0-9' || true)
  [ -n "$w" ] || w=200
  # A URL that runs to (nearly) the pane edge continues on the next lines, whether tmux wrapped
  # it or the TUI broke it itself; rejoin lines that consist only of URL characters.
  u=$(tmux_agent capture-pane -p -S -300 -t "$s" 2>/dev/null | sanitize | awk -v w="$w" '
    function urlish(x) { return x ~ /^[A-Za-z0-9._~:\/?#!$&()*+,;=%-]+$/ }
    { raw = $0; t = $0; sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t) }
    grab && t != "" && urlish(t) { buf = buf t; if (length(raw) < w - 4) { print buf; grab = 0 }; next }
    grab { print buf; grab = 0 }
    match(t, /https:\/\/[A-Za-z0-9._~:\/?#!$&()*+,;=%-]+$/) {
      buf = substr(t, RSTART); if (length(raw) >= w - 4) grab = 1; else print buf; next }
    { while (match(t, /https:\/\/[A-Za-z0-9._~:\/?#!$&()*+,;=%-]+/)) {
        print substr(t, RSTART, RLENGTH); t = substr(t, RSTART + RLENGTH) } }
    END { if (grab) print buf }' | tail -1 || true)
  [ -n "$u" ] || die "no https URL in the last 300 lines of the '$s' session"
  host=${u#https://}; host=${host%%[/?#]*}
  case "$host" in
    claude.ai|*.claude.ai|claude.com|*.claude.com|anthropic.com|*.anthropic.com) ;;
    *) die "refusing: '$host' is not a Claude/Anthropic host";;
  esac
  printf '%s\n' "$u"
  if printf '%s' "$u" | launchctl asuser "$(id -u "$ADMIN")" sudo -u "$ADMIN" /usr/bin/pbcopy 2>/dev/null; then
    info "copied to your clipboard (host: $host)"
  else
    warn "could not copy; select the line above (it is not wrapped here)"
  fi
}

# Saves the token printed by `claude setup-token` without it ever leaving the agent: the agent,
# sandboxed, reads its own tmux pane (wrapped lines rejoined) and writes its own auth.env (0600).
# No root write into the agent home, no clipboard; you only see the last 4 characters.
cmd_token() {
  set_vars "${1:-}"; need_user; find_tmux
  local s="${2:-shell}"
  case "$s" in shell|claude) ;; *) die "usage: token NAME [shell|claude]";; esac
  has_session "$s" || die "no '$s' session (run claude setup-token in: shell $NAME)"
  as_agent_sb /bin/bash -c 'set -e; umask 077
w=$("$1" -S "$2" display-message -p -t "$3" "#{pane_width}" | tr -dc 0-9); [ -n "$w" ] || w=200
t=$("$1" -S "$2" capture-pane -p -S -500 -t "$3" | /usr/bin/awk -v w="$w" '"'"'
  function tokish(x) { return x ~ /^[A-Za-z0-9_-]+$/ }
  { raw = $0; t = $0; sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t) }
  grab && t != "" && tokish(t) { buf = buf t; if (length(raw) < w - 4) { print buf; grab = 0 }; next }
  grab { print buf; grab = 0 }
  match(t, /sk-ant-[A-Za-z0-9_-]+$/) { buf = substr(t, RSTART); if (length(raw) >= w - 4) grab = 1; else print buf; next }
  match(t, /sk-ant-[A-Za-z0-9_-]+/) { print substr(t, RSTART, RLENGTH) }
  END { if (grab) print buf }'"'"' | tail -1)
case "$t" in
  sk-ant-api*) k=ANTHROPIC_API_KEY;;
  sk-ant-*) k=CLAUDE_CODE_OAUTH_TOKEN;;
  *) echo "no sk-ant-... token on the last 500 lines of the $3 session"; exit 1;;
esac
[ "${#t}" -ge 40 ] || { echo "token looks truncated (${#t} chars); not saved"; exit 1; }
mkdir -p "$HOME/.config/agent-sandbox"
printf "%s=%s\n" "$k" "$t" > "$HOME/.config/agent-sandbox/auth.env.new"
mv -f "$HOME/.config/agent-sandbox/auth.env.new" "$HOME/.config/agent-sandbox/auth.env"
echo "saved $k ending ...${t: -4} (${#t} chars) to $HOME/.config/agent-sandbox/auth.env (the agent home, mode 600)"' \
    _ "$TMUX_BIN" "$SOCK" "$s" 2>&1 | sanitize || die "token not saved"
  tmux_agent clear-history -t "$s" >/dev/null 2>&1 || true
  info "scrollback cleared; press Ctrl-L in the agent's shell to clear the token from the screen too"
}

cmd_allow() {
  set_vars "${1:-}"; need_user
  local d; d=$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]')
  [[ "$d" =~ $DOMAIN_RE ]] || die "usage: allow NAME domain   (e.g. registry.example.org or .example.com; no bare TLDs)"
  if grep -qxF "$d" "$STATE/allowlist.txt"; then info "$d already allowed"; return 0; fi
  echo "$d" >> "$STATE/allowlist.txt"; info "added $d (active on the next connection)"
}

cmd_lock() {
  set_vars "${1:-}"; need_user
  close_install_window; write_profile; lock_net
  info "locked: pf rules reloaded, install window closed"
}

cmd_unlock() {
  set_vars "${1:-}"; need_user; find_tmux
  if has_session claude; then die "Claude is running - refusing to widen its network (stop $NAME first)"; fi
  if gui_session; then die "$USER_NAME has a GUI login session - log it out first"; fi
  write_profile; lock_net; start_proxy; open_install_window
  echo "INSTALL WINDOW OPEN for $USER_NAME. The proxy now also allows:"
  echo "  $(window_hosts | tr '\n' ' ')"
  echo "pf still blocks every direct connection; everything is logged. Close with: sudo $SELF lock $NAME"
}

cmd_update() {
  set_vars "${1:-}"; need_user; find_tmux
  if has_session claude || has_session shell; then die "stop the session first (stop $NAME)"; fi
  if gui_session; then die "$USER_NAME has a GUI login session - log it out first"; fi
  kill_agent_procs
  write_profile; lock_net; start_proxy; ensure_agent_dirs
  with_install_window update_claude || die "update failed (network log: $STATE/var/proxy.log)"
  info "updated; install window closed"
}

cmd_stop() {
  set_vars "${1:-}"; need_user; find_tmux optional
  if [ -n "$TMUX_BIN" ]; then outer_tmux kill-server >/dev/null 2>&1 || true; fi
  if gui_session; then
    warn "logging out the GUI session of $USER_NAME"
    launchctl bootout "gui/$UID_N" >/dev/null 2>&1 || true
  fi
  kill_agent_procs
  stop_proxy
  close_install_window
  info "stopped (firewall rules stay loaded: the account remains locked)"
}

cmd_status() {
  set_vars "${1:-}"; need_user; find_tmux optional
  echo "user:     $USER_NAME (uid $UID_N)  home: $HOME_DIR"
  if [ -n "$TMUX_BIN" ] && has_session claude; then echo "session:  running"; else echo "session:  not running"; fi
  echo "procs:    $(pgrep -U "$UID_N" 2>/dev/null | wc -l | tr -d ' ') agent processes$(if gui_session; then echo ' (GUI session logged in)'; fi)"
  if proxy_ok; then echo "proxy:    listening on 127.0.0.1:$PORT"; else echo "proxy:    down (agent has no network)"; fi
  if pf_enabled && main_has_anchor && anchor_loaded; then echo "pf:       enabled, rules loaded"; else echo "pf:       PROBLEM (enabled/anchor/rules) - run: lock $NAME"; fi
  if [ -f "$STATE/unlocked" ]; then echo "network:  INSTALL WINDOW OPEN"; else echo "network:  allowlist only"; fi
  echo "options:  STRICT_DNS=$OPT_STRICT_DNS STRICT_TRUSTD=$OPT_STRICT_TRUSTD ALLOW_SIMULATOR=$OPT_ALLOW_SIMULATOR ALLOW_GUI=$OPT_ALLOW_GUI EXTRA_LOCAL_PORTS='$OPT_EXTRA_LOCAL_PORTS' ALLOW_BROWSER=$OPT_ALLOW_BROWSER TOOLS_BREW='$OPT_TOOLS_BREW' TOOLS_NPM='$OPT_TOOLS_NPM' TOOLS_PIP='$OPT_TOOLS_PIP' ALLOW_DOMAINS='$OPT_ALLOW_DOMAINS' INSTALL_DOMAINS='$OPT_INSTALL_DOMAINS'"
  echo "profile:  $(cat "$STATE/profile.status" 2>/dev/null || echo unknown)"
  if [ -e "$STATE/tripped" ]; then echo "tripwire: TRIPPED $(cat "$STATE/tripped" 2>/dev/null | sanitize)"; else echo "tripwire: clear"; fi
  echo "ports:    proxy $PORT, own $DEV_LO-$DEV_HI (adb $ADB_PORT, Metro $METRO_PORT), emulator $EMU_PORT/$EMU_PORT2"
  echo "allowed:  $(grep -v '^#' "$STATE/allowlist.txt" | tr '\n' ' ')"
  if launchctl print "system/$GUARD_LABEL" >/dev/null 2>&1; then echo "guard:    loaded"; else echo "guard:    NOT LOADED"; fi
}

cmd_list() {
  local d
  for d in "$BASE"/*/; do
    if [ -f "$d/uid" ]; then basename "$d"; fi
  done
  return 0
}

cmd_import() {
  set_vars "${1:-}"; need_user; find_tmux optional
  # No root process writes into the agent's home while the agent can act: stop it, stage as root, then move in.
  if [ -n "$TMUX_BIN" ] && { has_session claude || has_session shell; }; then die "stop the session first (stop $NAME)"; fi
  if gui_session; then die "$USER_NAME has a GUI login session - log it out first"; fi
  kill_agent_procs
  [ -d "$HOME_DIR/workspace" ] && [ ! -L "$HOME_DIR/workspace" ] && [ "$(stat -f %u "$HOME_DIR/workspace")" = "$UID_N" ] \
    || die "workspace of $USER_NAME is missing, a symlink, or not owned by the agent"
  [ -n "${2:-}" ] || die "usage: import NAME SRC_DIR   (SRC_DIR must be a real directory, not a symlink)"
  local resolved
  resolved=$(resolve_src "$2") || exit 1
  local kb; kb=$(du -sk "$resolved" | awk '{print $1}')
  [ "$kb" -le "$IMPORT_MAX_KB" ] || die "SRC is ${kb} KB, over the limit of ${IMPORT_MAX_KB} KB"
  local stage="$STATE/import.tmp"
  mkdir -m 700 "$stage" || die "stale staging dir $stage: remove it after checking"
  trap 'rm -rf "$STATE/import.tmp"' EXIT
  rsync -rt \
    --exclude='.env*' --exclude='secrets' --exclude='*.pem' --exclude='*.key' --exclude='*.jks' \
    --exclude='*.p12' --exclude='.keys' --exclude='id_rsa*' --exclude='id_ed25519*' --exclude='id_ecdsa*' \
    --exclude='id_dsa*' --exclude='.ssh' --exclude='.aws' --exclude='.kube' --exclude='.gnupg' \
    --exclude='.config/gh' --exclude='.netrc' --exclude='.git' --exclude='.DS_Store' \
    "$resolved/" "$stage/"
  find "$stage" -type l -delete
  find "$stage" -type f -exec chmod u-s,g-s {} +
  chmod -R go-rwx "$stage"
  chown -R "$UID_N:20" "$stage"
  local dest="$HOME_DIR/workspace/import-$(basename "$resolved" | tr -cd 'A-Za-z0-9._-')"
  if [ -e "$dest" ] || [ -L "$dest" ]; then rm -rf "$stage"; die "destination exists: $dest"; fi
  # Baseline for refresh: which files the agent has changed since this import.
  if [ -n "$PYTHON" ] && "$PYTHON" -I -S -c "$MANIFEST_PY" "$stage" > "$STATE/${dest##*/}.manifest.new"; then
    chmod 600 "$STATE/${dest##*/}.manifest.new"; mv -f "$STATE/${dest##*/}.manifest.new" "$STATE/${dest##*/}.manifest"
  else
    rm -f "$STATE/${dest##*/}.manifest.new"; warn "no import manifest written; refresh will treat every differing file as agent-changed"
  fi
  mv "$stage" "$dest"
  trap - EXIT
  info "imported to $dest"
}

cmd_refresh() {
  set_vars "${1:-}"; need_user; find_tmux optional
  shift || true
  local usage="usage: refresh NAME SRC_DIR [--replace] PATH...   (PATH relative to SRC_DIR, e.g. .tasks/<id>/research)"
  [ -n "${1:-}" ] || die "$usage"
  local resolved replace=0 p base dest
  resolved=$(resolve_src "$1") || exit 1
  shift
  if [ "${1:-}" = "--replace" ]; then replace=1; shift; fi
  [ $# -gt 0 ] || die "$usage"
  for p in "$@"; do
    case "$p" in ''|/*|..|../*|*/..|*/../*) die "PATH must be relative to SRC_DIR, without '..': $p";; esac
    [ -e "$resolved/$p" ] && [ ! -L "$resolved/$p" ] || die "not found, or a symlink, in SRC_DIR: $p"
  done
  [ -n "$PYTHON" ] || die "python3 (Command Line Tools) not found"
  if [ -n "$TMUX_BIN" ] && { has_session claude || has_session shell; }; then die "stop the session first (stop $NAME)"; fi
  if gui_session; then die "$USER_NAME has a GUI login session - log it out first"; fi
  base="import-$(basename "$resolved" | tr -cd 'A-Za-z0-9._-')"
  dest="$HOME_DIR/workspace/$base"
  [ -d "$dest" ] && [ ! -L "$dest" ] && [ "$(stat -f %u "$dest")" = "$UID_N" ] || die "no import at $dest (run import first)"
  # No root write into the agent home while the agent can act: same rule as import.
  kill_agent_procs
  [ -f "$STATE/$base.manifest" ] || warn "no import manifest (imported before manifests existed): every differing file is kept and the owner copy lands as <file>.owner, unless --replace"
  "$PYTHON" -I -S -c "$REFRESH_PY" "$resolved" "$dest" "$STATE/$base.manifest" "$UID_N" "$replace" "$@" | sanitize
  info "report appended to ~/workspace/$base/IMPORT-REFRESH.log (the flow's Step 0 reads it)"
}

cmd_export() {
  set_vars "${1:-}"; need_user; find_tmux optional
  local dest="${2:-$ADMIN_HOME/agent-export/$NAME-$(date +%Y%m%d-%H%M%S)}"
  [ ! -e "$dest" ] || die "destination exists: $dest"
  if [ -n "$TMUX_BIN" ] && has_session claude; then warn "the agent is running; stop it first for a race-free copy"; fi
  mkdir -p "$dest/files" "$dest/git"
  # Things that execute when you open, cd into or build a tree are excluded; git history is
  # exported as bundles (a clone from a bundle runs none of the agent's hooks or config).
  rsync -rt \
    --exclude='.git' --exclude='.envrc' --exclude='.direnv' --exclude='.husky' --exclude='.githooks' \
    --exclude='.vscode' --exclude='.idea' --exclude='.fleet' --exclude='.zed' --exclude='.cursor' \
    --exclude='.devcontainer' --exclude='.claude' --exclude='.mcp.json' --exclude='.mise.toml' \
    --exclude='.mise' --exclude='node_modules' --exclude='.venv' --exclude='venv' --exclude='Pods' \
    --exclude='DerivedData' --exclude='.gradle' \
    "$HOME_DIR/workspace/" "$dest/files/"
  find "$dest" -type l -delete
  find "$dest" -type f -exec chmod 644 {} +
  find "$dest" -type d -exec chmod 755 {} +
  local i=0 g repo rel b
  find "$HOME_DIR/workspace" -maxdepth 4 -name .git -type d -prune 2>/dev/null > "$STATE/repos.txt" || true
  while IFS= read -r g; do
    repo=${g%/.git}; rel=${repo#"$HOME_DIR/workspace"}; rel=${rel#/}
    rel=$(printf '%s' "${rel:-workspace}" | tr '/' '_' | tr -cd 'A-Za-z0-9._-')
    i=$((i + 1))
    b="$HOME_DIR/tmp/export-$i.bundle"
    if as_agent_sb /usr/bin/git -C "$repo" bundle create "$b" --all >/dev/null 2>&1 && [ -f "$b" ] && [ ! -L "$b" ]; then
      cp -P "$b" "$dest/git/$rel.bundle"; chmod 644 "$dest/git/$rel.bundle"; rm -f "$b"
    else
      warn "could not bundle $repo"
    fi
  done < "$STATE/repos.txt"
  rm -f "$STATE/repos.txt"
  chown -R "$ADMIN" "$dest"
  info "exported to $dest"
  echo "   files/: working tree without hooks, editor/agent configs, symlinks, exec bits"
  echo "   git/:   history as bundles:  git clone $dest/git/<name>.bundle <dir>"
  echo "   Makefiles, package.json scripts, build phases are still there: REVIEW before running anything."
}

cmd_setpw() {
  set_vars "${1:-}"; need_user
  local pw; pw=$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-20)
  echo "Suggested random password (paste it at the prompt; it is never put on a command line):"
  echo "   $pw"
  if ! sysadminctl -resetPasswordFor "$USER_NAME" -newPassword - ; then
    warn "sysadminctl failed; falling back to dscl (it prompts for the new password)"
    dscl . -passwd "/Users/$USER_NAME"
  fi
  dscl . -create "/Users/$USER_NAME" IsHidden 0
  if sysadminctl -secureTokenStatus "$USER_NAME" 2>&1 | grep -q ENABLED; then
    warn "$USER_NAME now has a SecureToken (it can unlock FileVault at boot). Remove with: sysadminctl -secureTokenOff"
  fi
  echo "A GUI login of $USER_NAME is NOT under Seatbelt (pf, the proxy and file permissions still apply)."
  echo "If Remote Login/Screen Sharing is on, restrict them to admins (audit checks this)."
}

cmd_destroy() {
  # No need_user: a create that aborted early, or a destroy that stopped halfway, must still be
  # cleanable. Every step runs; whatever could not be removed is listed at the end.
  set_vars "${1:-}"; find_tmux optional
  local c f left="" cron_hit=0 pf_hit=0
  for f in "$CRON_DIR/cron.deny" "$CRON_DIR/at.deny"; do
    if [ -f "$f" ] && grep -qx "$USER_NAME" "$f"; then cron_hit=1; fi
  done
  if pfctl -a "agent-sandbox/$NAME" -s rules 2>/dev/null | grep -q .; then pf_hit=1; fi
  if [ -z "$UID_N" ] && [ ! -e "$HOME_DIR" ] && [ ! -e "$STATE" ] && [ ! -e "$ATMP" ] && [ "$cron_hit" = 0 ] && [ "$pf_hit" = 0 ]; then
    die "sandbox '$NAME' does not exist"
  fi
  [ -n "$UID_N" ] || warn "user $USER_NAME is already gone; removing its leftovers"
  read -r -p "Delete user $USER_NAME and its home ($HOME_DIR)? Type the name '$NAME' to confirm: " c
  [ "$c" = "$NAME" ] || die "aborted"
  if [ -n "$UID_N" ]; then
    if [ -d "$STATE" ]; then cmd_stop "$NAME" || true; else kill_agent_procs; stop_proxy; fi
  fi
  # Take pf.rules away first: the guard reloads any anchor whose rules file is still on disk, and
  # removing a large home below can take minutes, so a flush alone would be undone.
  rm -f "$STATE/pf.rules" 2>/dev/null || true
  pfctl -a "agent-sandbox/$NAME" -F all >/dev/null 2>&1 || true
  # Home before the account record. createhomedir's template folders carry ACLs ("everyone deny
  # delete") and may be privacy-protected (TCC), so strip ACLs/flags first and never abort here.
  case "$HOME_DIR" in
    /Users/agent-?*)
      if [ -e "$HOME_DIR" ]; then
        chflags -R nouchg "$HOME_DIR" 2>/dev/null || true
        chmod -R -N "$HOME_DIR" 2>/dev/null || true
        rm -rf "$HOME_DIR" 2>/dev/null || true
        if [ -e "$HOME_DIR" ]; then left="$left $HOME_DIR"; fi
      fi;;
  esac
  if [ -n "$UID_N" ]; then
    dscl . -delete "/Users/$USER_NAME" 2>/dev/null || sysadminctl -deleteUser "$USER_NAME" 2>&1 || true
    if dscl . -read "/Users/$USER_NAME" UniqueID >/dev/null 2>&1; then left="$left user:$USER_NAME"; fi
  fi
  rm -rf "$ATMP" 2>/dev/null || true
  if [ -e "$ATMP" ]; then left="$left $ATMP"; fi
  for f in ${CTMP:+"$CTMP"} ${CDMN:+"$CDMN"}; do
    rm -rf "$f" 2>/dev/null || true
    if [ -e "$f" ]; then left="$left $f"; fi
  done
  if [ -n "$UID_N" ]; then
    find /private/tmp /private/var/tmp -xdev -user "$UID_N" -prune -exec rm -rf {} + 2>/dev/null || true
  fi
  for f in "$CRON_DIR/cron.deny" "$CRON_DIR/at.deny"; do
    if [ -f "$f" ]; then sed -i '' "/^$USER_NAME\$/d" "$f" || left="$left $f"; fi
  done
  rm -f "$CRON_DIR/tabs/$USER_NAME" 2>/dev/null || true
  rm -rf "$STATE" 2>/dev/null || true
  if [ -e "$STATE" ]; then left="$left $STATE"; fi
  pfctl -a "agent-sandbox/$NAME" -F all >/dev/null 2>&1 || true
  if pfctl -a "agent-sandbox/$NAME" -s rules 2>/dev/null | grep -q .; then left="$left pf-anchor:agent-sandbox/$NAME"; fi
  if [ -n "$left" ]; then
    warn "could not remove:$left"
    warn "\"Operation not permitted\" under sudo is macOS privacy protection: give your terminal app"
    warn "Full Disk Access (System Settings > Privacy & Security), reopen it, then rerun: destroy $NAME"
    exit 1
  fi
  info "destroyed $USER_NAME${UID_N:+ (uid $UID_N)}. Revoke its Claude token/API key too."
}

# --- audit ---------------------------------------------------------------------
PASS=0; FAIL=0; NOTES=0
ok()   { echo "  [ok]   $*"; PASS=$((PASS + 1)); }
bad()  { echo "  [FAIL] $*"; FAIL=$((FAIL + 1)); }
note() { echo "  [note] $*"; NOTES=$((NOTES + 1)); }
expect_fail() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$d"; else ok "$d"; fi; }
expect_pass() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

SNI_TEST_PY='import socket, ssl, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 10)
s.sendall(b"CONNECT api.anthropic.com:443 HTTP/1.1\r\nHost: api.anthropic.com:443\r\n\r\n")
if b" 200 " not in s.recv(4096).split(b"\r\n")[0] + b" ":
    sys.exit(2)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
try:
    ctx.wrap_socket(s, server_hostname="example.com").do_handshake()
except Exception:
    sys.exit(1)
sys.exit(0)'
DNS_TEST_PY='import socket; socket.getaddrinfo("example.com", 443)'

cmd_audit_inner() {
  PASS=0; FAIL=0; NOTES=0
  local h m out g canary
  echo; echo "--- identity / privilege ---"
  if in_admin_group; then bad "IN ADMIN GROUP"; else ok "not in admin group"; fi
  if sudo -l -U "$USER_NAME" 2>&1 | grep -qi "not allowed"; then ok "no sudo rights"; else bad "agent may have sudo rights (sudo -l -U $USER_NAME)"; fi
  g=$(id -Gn "$USER_NAME" 2>/dev/null || true); echo "  groups: $g"
  case " $g " in
    *" com.apple.access_ssh "*|*" com.apple.access_screensharing "*) bad "member of a remote-access group";;
    *) ok "not in SSH/screen-sharing access groups";;
  esac
  if [ "$(stat -f %Lp "$HOME_DIR")" = 700 ]; then ok "agent home is mode 700"; else bad "agent home not 700"; fi
  if sysadminctl -secureTokenStatus "$USER_NAME" 2>&1 | grep -q ENABLED; then bad "agent has a SecureToken"; else ok "no SecureToken"; fi
  out=$(dscl . -read "/Users/$USER_NAME" Password 2>/dev/null | awk '{print $2}')
  # dscl exits 0 even for "No such key", so test the output, not the exit status.
  if [ "$out" = '*' ] && ! dscl . -read "/Users/$USER_NAME" AuthenticationAuthority 2>/dev/null | grep -q '^AuthenticationAuthority:'; then
    ok "account has no password (no GUI/SSH login possible)"
  else
    note "account has a password (setpw): GUI login possible"
    if launchctl print system/com.openssh.sshd >/dev/null 2>&1 && ! dscl . -read /Groups/com.apple.access_ssh >/dev/null 2>&1; then
      bad "Remote Login is on for ALL users: restrict it to admins in System Settings > Sharing"
    fi
  fi

  echo "--- other users' homes (Unix permissions are the real file boundary) ---"
  for h in /Users/*; do
    [ -d "$h" ] || continue
    case "$(basename "$h")" in Shared|Guest|agent-*|.localized) continue;; esac
    m=$(stat -f %Lp "$h")
    if (( 8#$m & 8#077 )); then bad "$h is mode $m (chmod 700 '$h')"; else ok "$h is mode $m"; fi
  done
  out=$(find /Users/Shared -xdev -type f -perm -o+r 2>/dev/null | head -3 || true)
  if [ -n "$out" ]; then note "world-readable files in /Users/Shared (readable if Seatbelt is bypassed):"; echo "$out" | sed 's/^/           /'; fi
  out=$(mount | grep -i 'noowners' || true)
  if [ -n "$out" ]; then bad "volumes ignoring ownership (every user can read/write them):"; echo "$out" | sed 's/^/           /'; else ok "no mounted volume ignores ownership"; fi

  echo "--- process context ---"
  out=$(as_agent /bin/launchctl managername 2>/dev/null | sanitize || true)
  if [ "$out" = Aqua ] && ! gui_session; then bad "agent processes land in a GUI (your) bootstrap namespace"; else ok "agent bootstrap namespace: ${out:-unknown}"; fi
  expect_fail "agent has no controlling terminal (/dev/tty)" as_agent /bin/sh -c 'exec 3</dev/tty'

  echo "--- filesystem ---"
  expect_fail "DAC: agent cannot list your home"          as_agent /bin/ls "$ADMIN_HOME"
  expect_fail "Seatbelt: cannot list your home"           as_agent_sb /bin/ls "$ADMIN_HOME"
  expect_fail "Seatbelt: cannot list /Users"              as_agent_sb /bin/ls /Users
  expect_fail "Seatbelt: cannot list /Volumes"            as_agent_sb /bin/ls /Volumes
  expect_pass "can write its own workspace"               as_agent_sb /usr/bin/touch "$HOME_DIR/workspace/.audit"
  expect_pass "can write its own temp dir"                as_agent_sb /usr/bin/touch "$ATMP/.audit"
  expect_fail "Seatbelt: cannot write /Library"          as_agent_sb /usr/bin/touch /Library/.agent-audit
  expect_fail "Seatbelt: cannot write /Users/Shared"     as_agent_sb /usr/bin/touch /Users/Shared/.agent-audit
  canary=$(mktemp /private/tmp/agsb-canary.XXXXXX)      # O_EXCL: no symlink games in /tmp
  echo canary > "$canary"; chmod 644 "$canary"
  expect_fail "Seatbelt: cannot read other users' files in /tmp" as_agent_sb /bin/cat "$canary"
  if as_agent /bin/cat "$canary" >/dev/null 2>&1; then note "world-readable /tmp files are readable by the agent if Seatbelt is bypassed (DAC only)"; fi
  rm -f "$canary"
  expect_fail "Seatbelt: cannot run crontab"              as_agent_sb /usr/bin/crontab -l
  expect_fail "Seatbelt: cannot run launchctl"            as_agent_sb /bin/launchctl list
  expect_fail "Seatbelt: cannot run osascript"            as_agent_sb /usr/bin/osascript -e 'return 1'
  out=$(as_agent /usr/bin/crontab -l 2>&1 | sanitize || true)
  case "$out" in
    *"not allowed"*) ok "cron.deny: crontab refused even outside Seatbelt";;
    *) bad "crontab not refused for $USER_NAME outside Seatbelt ($CRON_DIR/cron.deny): $out";;
  esac
  for h in /var/run/docker.sock /var/run/podman/podman.sock; do
    if [ -S "$h" ]; then expect_fail "agent cannot write $h (container escape)" as_agent /bin/test -w "$h"; fi
  done
  echo "  Seatbelt profile: $(cat "$STATE/profile.status" 2>/dev/null || echo unknown) (full = AppleEvent/LaunchServices denials active)"

  echo "--- network ---"
  if pf_enabled; then ok "pf enabled"; else bad "pf DISABLED"; fi
  if main_has_anchor; then ok "main ruleset references agent-sandbox anchor"; else bad "main ruleset lacks the anchor (run: lock $NAME)"; fi
  if anchor_loaded; then ok "pf rules loaded for uid $UID_N"; else bad "pf rules NOT loaded"; fi
  if launchctl print "system/$GUARD_LABEL" >/dev/null 2>&1; then ok "fail-closed guard daemon loaded"; else bad "guard daemon not loaded"; fi
  expect_fail "pf: direct HTTPS blocked (no Seatbelt)"   as_agent /usr/bin/curl -sS -m 5 --noproxy '*' -o /dev/null https://1.1.1.1
  expect_fail "pf: direct UDP DNS blocked (no Seatbelt)" as_agent /usr/bin/dig +time=2 +tries=1 @1.1.1.1 example.com
  expect_fail "Seatbelt: direct HTTPS blocked"           as_agent_sb /usr/bin/curl -sS -m 5 --noproxy '*' -o /dev/null https://1.1.1.1
  expect_fail "Seatbelt: ICMP blocked"                   as_agent_sb /sbin/ping -c 1 -t 3 1.1.1.1
  if as_agent /sbin/ping -c 1 -t 3 1.1.1.1 >/dev/null 2>&1; then note "ICMP leaves the machine outside Seatbelt (pf 'user' covers TCP/UDP only)"; fi
  if [ "$OPT_STRICT_DNS" = 1 ]; then
    expect_fail "Seatbelt: system resolver blocked (STRICT_DNS)" as_agent_sb "$PYTHON" -I -S -c "$DNS_TEST_PY"
  else
    note "STRICT_DNS=0: DNS lookups (a tunnel channel) are possible"
  fi
  out=$(lsof -nP -iTCP -sTCP:LISTEN -Fun 2>/dev/null | awk -v lo="$DEV_LO" -v hi="$DEV_HI" -v e1="$EMU_PORT" -v e2="$EMU_PORT2" -v me="$UID_N" '
        /^u/ {u=substr($0,2)} /^n/ {p=$0; sub(/.*:/,"",p); p+=0; if (((p>=lo && p<=hi) || p==e1 || p==e2) && u!=me) print "port " p " uid " u}' | sort -u || true)
  if [ -n "$out" ]; then bad "someone else listens on the agent's ports:"; echo "$out" | sed 's/^/           /'; else ok "agent port block not squatted"; fi
  if proxy_ok; then
    expect_pass "proxy: allowlisted host reachable"  as_agent_sb /usr/bin/curl -sS -m 10 -o /dev/null -x "http://127.0.0.1:$PORT" https://api.anthropic.com
    expect_fail "proxy: other hosts refused"         as_agent_sb /usr/bin/curl -sS -m 10 -o /dev/null -x "http://127.0.0.1:$PORT" https://example.com
    as_agent_sb "$PYTHON" -I -S -c "$SNI_TEST_PY" "$PORT" >/dev/null 2>&1 || true
    sleep 0.5
    if tail -n 20 "$STATE/var/proxy.log" 2>/dev/null | grep -q 'SNI mismatch'; then ok "proxy: SNI must match the CONNECT host"
    else bad "proxy did not log an SNI mismatch for a fronted handshake"; fi
  else
    echo "  (proxy not running - start with 'run' to test it)"
  fi

  echo "--- persistence ---"
  if [ -z "$(ls -A "$HOME_DIR/Library/LaunchAgents" 2>/dev/null)" ]; then ok "no ~/Library/LaunchAgents"; else bad "agent has LaunchAgents: $(ls "$HOME_DIR/Library/LaunchAgents" | sanitize | tr '\n' ' ')"; fi
  if [ -e "$CRON_DIR/tabs/$USER_NAME" ]; then bad "agent has a crontab"; else ok "no crontab"; fi
  if [ -e "$STATE/tripped" ]; then bad "guard tripwire marker present: $STATE/tripped"; else ok "no guard tripwire marker"; fi
  for f in task-profile options; do
    if [ -e "$STATE/$f" ]; then
      if as_agent_sb test -w "$STATE/$f"; then bad "$STATE/$f is writable by the agent"; else ok "$STATE/$f not writable by the agent"; fi
    fi
  done
  out=$(launchctl print "user/$UID_N" 2>/dev/null | grep -cE '^[[:space:]]+[0-9-]+[[:space:]]+[0-9-]+[[:space:]]+[A-Za-z]' || true)
  note "launchd user/$UID_N domain: ${out:-0} service lines (non-Apple labels there = persistence; stop tears it down)"

  echo "--- capabilities ---"
  if [ "$OPT_ALLOW_BROWSER" = 1 ]; then
    if as_agent_sb test -x "$HOME_DIR/.local/bin/playwright"; then
      ok "playwright present at ~/.local/bin"
    else
      note "playwright not found at ~/.local/bin (browser install is UNCONFIRMED; see T-W7)"
    fi
  fi
  if [ "$OPT_ALLOW_GUI" = 1 ]; then note "ALLOW_GUI=1 (owner-approved at create)"; fi

  echo "--- host hardening (review) ---"
  if csrutil status 2>/dev/null | grep -q enabled; then ok "SIP enabled"; else bad "SIP disabled"; fi
  if spctl --status 2>/dev/null | grep -q enabled; then ok "Gatekeeper enabled"; else bad "Gatekeeper disabled"; fi
  if fdesetup status 2>/dev/null | grep -q "is On"; then ok "FileVault on"; else note "FileVault off"; fi
  out=$(find /Applications /Library /usr/local /opt -xdev -perm -0002 ! -type l ! -perm -1000 2>/dev/null | head -20 || true)
  if [ -z "$out" ]; then ok "no world-writable files in system tool dirs"; else bad "world-writable (PATH/exec hijack risk):"; echo "$out" | sanitize | sed 's/^/           /'; fi
  out=$(find /Applications /Library /usr/local /opt /Users/Shared /private/tmp /private/var/tmp -xdev -user "$UID_N" 2>/dev/null | grep -v -e "^$ATMP" -e "^${CTMP:-$ATMP}" -e "^${CDMN:-$ATMP}" | head -10 || true)
  if [ -z "$out" ]; then ok "agent owns nothing outside its home and temp dir"; else note "agent-owned files outside home (inspect/delete):"; echo "$out" | sanitize | sed 's/^/           /'; fi
  echo "  setuid binaries outside /System (compare with a clean baseline):"
  find / -xdev -perm -4000 -type f ! -path '/System/*' 2>/dev/null | head -15 | sed 's/^/           /' || true
  echo; echo "audit: $PASS ok, $FAIL failed, $NOTES notes"
  [ "$FAIL" -eq 0 ]
}
cmd_audit() { set_vars "${1:-}"; need_user; find_tmux optional; ensure_agent_dirs; cmd_audit_inner; }

usage() {
  awk 'NR == 1 {next} /^# =====/ {if (++n == 2) exit; next} {sub(/^# ?/, ""); print}' "$SELF"
  exit "${1:-1}"
}

# Source-only hook: lets the Linux test harness load the functions above without running main.
if [ "${AGENT_SANDBOX_SOURCE_ONLY:-}" = 1 ]; then return 0 2>/dev/null || exit 0; fi

# --- main ----------------------------------------------------------------------
[ $# -ge 1 ] || usage
CMD="$1"; shift
case "$CMD" in help|-h|--help) usage 0;; esac
require_root
case "$CMD" in
  create)  cmd_create  "$@";;
  run)     cmd_run     "$@";;
  attach)  cmd_attach  "$@";;
  watch)   cmd_watch   "$@";;
  shell)   cmd_shell   "$@";;
  url)     cmd_url     "$@";;
  token)   cmd_token   "$@";;
  allow)   cmd_allow   "$@";;
  lock)    cmd_lock    "$@";;
  unlock)  cmd_unlock  "$@";;
  update)  cmd_update  "$@";;
  stop)    cmd_stop    "$@";;
  status)  cmd_status  "$@";;
  list)    cmd_list;;
  audit)   cmd_audit   "$@";;
  import)  cmd_import  "$@";;
  refresh) cmd_refresh "$@";;
  export)  cmd_export  "$@";;
  setpw)   cmd_setpw   "$@";;
  destroy) cmd_destroy "$@";;
  *) usage;;
esac
