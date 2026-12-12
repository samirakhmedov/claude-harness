# SHARED LIB: single source in plugins/harness/lib, copied byte-identically into other plugins by tools/sync-shared.sh; never edit a copy.
# shellcheck shell=bash
#
# Portable shell helpers for bash 3.2 (macOS /bin/bash) and bash 5, on BSD and GNU userland.
# Sourced, never executed. Safe under `set -euo pipefail`. No mapfile, no associative arrays,
# no case-conversion expansions. GNU-only branches carry a `# portable-ok: <reason>` comment,
# which the lint in tools/check-portability.sh honours only in this file.
#
# Test hook: HARNESS_FAKE_NOW (integer epoch seconds) replaces the wall clock in h_epoch_now,
# h_now_ns and h_parse_clock_reset.
#
# Empty arrays under `set -u` (bash 3.2 reports "unbound variable" for "${a[@]}" when a is empty):
#   expand with the guard idiom   ${a[@]+"${a[@]}"}   and count with   h_array_len a

# h_os: prints darwin, linux or unknown.
h_os() {
  case "$(uname -s)" in
    Darwin) echo darwin ;;
    Linux) echo linux ;;
    *) echo unknown ;;
  esac
}

# h_arch: prints arm64, x86_64 or the raw machine name.
h_arch() {
  local m
  m="$(uname -m)"
  case "$m" in
    arm64 | aarch64) echo arm64 ;;
    x86_64 | amd64) echo x86_64 ;;
    *) echo "$m" ;;
  esac
}

# h_have <cmd>: true when the command exists (function, builtin or executable).
h_have() {
  command -v "${1:?h_have: command name required}" >/dev/null 2>&1
}

# h_mtime <file>: modification time in epoch seconds. The GNU form is tried first because
# GNU `stat -f` means filesystem status and would print noise instead of failing cleanly.
h_mtime() {
  local f="${1:?h_mtime: file required}" out
  [ -e "$f" ] || return 1
  if out="$(stat -c %Y "$f" 2>/dev/null)" && [ -n "$out" ]; then # portable-ok: GNU stat form, tried first
    echo "$out"
    return 0
  fi
  if out="$(stat -f %m "$f" 2>/dev/null)" && [ -n "$out" ]; then
    echo "$out"
    return 0
  fi
  return 1
}

# h_epoch_now: current epoch seconds (HARNESS_FAKE_NOW overrides).
h_epoch_now() {
  if [ -n "${HARNESS_FAKE_NOW:-}" ]; then
    case "$HARNESS_FAKE_NOW" in
      *[!0-9]*) echo "h_epoch_now: HARNESS_FAKE_NOW must be an integer" >&2; return 2 ;;
    esac
    echo "$HARNESS_FAKE_NOW"
    return 0
  fi
  date +%s
}

# h_now_ns: nanoseconds since the epoch (BSD date has no %N, so python3 is used).
h_now_ns() {
  if [ -n "${HARNESS_FAKE_NOW:-}" ]; then
    echo "$(h_epoch_now)000000000"
    return 0
  fi
  python3 -I -c 'import time; print(time.time_ns())'
}

# h_iso_from_epoch <epoch>: UTC timestamp YYYY-MM-DDTHH:MM:SSZ.
h_iso_from_epoch() {
  local e="${1:?h_iso_from_epoch: epoch required}"
  case "$e" in
    '' | *[!0-9]*) echo "h_iso_from_epoch: not an integer: $e" >&2; return 2 ;;
  esac
  python3 -I -c '
import datetime, sys
t = datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc)
print(t.strftime("%Y-%m-%dT%H:%M:%SZ"))
' "$e"
}

# h_epoch_from_iso <timestamp>: epoch seconds of YYYY-MM-DDTHH:MM:SS with Z, an offset or none (none = UTC).
h_epoch_from_iso() {
  local s="${1:?h_epoch_from_iso: timestamp required}"
  python3 -I -c '
import datetime, sys
s = sys.argv[1].strip()
if s.endswith(("Z", "z")):
    s = s[:-1] + "+00:00"
try:
    t = datetime.datetime.fromisoformat(s)
except ValueError:
    sys.exit(1)
if t.tzinfo is None:
    t = t.replace(tzinfo=datetime.timezone.utc)
print(int(t.timestamp()))
' "$s"
}

# h_parse_clock_reset <text> [now_epoch]: finds "resets [Day] H[:MM]am|pm" in the text and prints the
# next occurrence of that local wall-clock time, plus 120 seconds, as a UTC timestamp. Exit 1 when
# the text has no such phrase. now_epoch defaults to h_epoch_now.
h_parse_clock_reset() {
  local text="${1-}" now="${2:-}"
  [ -n "$now" ] || now="$(h_epoch_now)"
  case "$now" in
    '' | *[!0-9]*) echo "h_parse_clock_reset: now must be an integer epoch" >&2; return 2 ;;
  esac
  python3 -I -c '
import datetime, re, sys
text, now = sys.argv[1], int(sys.argv[2])
m = re.search(r"resets\s+((Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*\s+)?(\d{1,2})(:(\d{2}))?\s*([ap]m)", text, re.I)
if not m:
    sys.exit(1)
want = (m.group(2) or "").lower()
hour = int(m.group(3))
minute = int(m.group(5) or 0)
ap = m.group(6).lower()
if hour < 1 or hour > 12 or minute > 59:
    sys.exit(1)
if ap == "pm" and hour < 12:
    hour += 12
if ap == "am" and hour == 12:
    hour = 0
today = datetime.datetime.fromtimestamp(now).date()
for d in range(9):
    day = today + datetime.timedelta(days=d)
    cand = datetime.datetime(day.year, day.month, day.day, hour, minute)
    if want and cand.strftime("%a").lower() != want:
        continue
    ts = int(cand.timestamp()) + 120
    if ts > now:
        t = datetime.datetime.fromtimestamp(ts, datetime.timezone.utc)
        print(t.strftime("%Y-%m-%dT%H:%M:%SZ"))
        sys.exit(0)
sys.exit(1)
' "$text" "$now"
}

# h_timeout <secs> cmd...: run a command with a time limit; exit 124 when the limit was hit.
# Uses timeout, else gtimeout, else a python3 fallback that kills the whole process group.
# The command must be an executable, not a shell function.
h_timeout() {
  if [ $# -lt 2 ]; then
    echo "usage: h_timeout <secs> cmd..." >&2
    return 2
  fi
  local secs="$1"
  shift
  case "$secs" in
    '' | *[!0-9.]* | . | *.*.*) echo "h_timeout: bad duration: $secs" >&2; return 2 ;;
  esac
  if h_have timeout; then
    timeout "$secs" "$@" # portable-ok: coreutils timeout, preferred when present
    return $?
  fi
  if h_have gtimeout; then
    gtimeout "$secs" "$@" # portable-ok: Homebrew coreutils name on macOS
    return $?
  fi
  python3 -I -c '
import os, signal, subprocess, sys
secs = float(sys.argv[1])
cmd = sys.argv[2:]
try:
    p = subprocess.Popen(cmd, start_new_session=True)
except FileNotFoundError:
    sys.exit(127)
except PermissionError:
    sys.exit(126)

def stop(signum, frame):
    try:
        os.killpg(p.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    sys.exit(128 + signum)

signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
try:
    rc = p.wait(timeout=secs)
except subprocess.TimeoutExpired:
    for sig, grace in ((signal.SIGTERM, 2), (signal.SIGKILL, None)):
        try:
            os.killpg(p.pid, sig)
        except ProcessLookupError:
            break
        try:
            p.wait(timeout=grace)
            break
        except subprocess.TimeoutExpired:
            continue
    sys.exit(124)
sys.exit(rc if rc >= 0 else 128 - rc)
' "$secs" "$@"
}

# h_exec_session cmd...: replace the calling process with cmd, run as the leader of a new session and
# process group. The function REPLACES the calling process (it ends in exec), so call it as
# `( h_exec_session cmd... ) &` or inside a command substitution, never in the caller's own shell.
# After the background form, $! is the process group id, which h_stop_group takes. Exit codes:
# 2 usage, 126 not executable, 127 not found. SIGPIPE and SIGXFSZ are restored to their default
# disposition because Python start-up ignores them and ignored dispositions survive exec.
# A process that already leads its group (job control) cannot start a new session; that is tolerated.
h_exec_session() {
  if [ $# -lt 1 ]; then
    echo "usage: h_exec_session cmd..." >&2
    return 2
  fi
  exec python3 -I -c '
import os, signal, sys
try:
    os.setsid()
except PermissionError:
    pass
for sig in (signal.SIGPIPE, signal.SIGXFSZ):
    signal.signal(sig, signal.SIG_DFL)
try:
    os.execvp(sys.argv[1], sys.argv[1:])
except FileNotFoundError:
    os._exit(127)
except PermissionError:
    os._exit(126)
except OSError:
    os._exit(126)
' "$@"
}

# h_stop_group <pgid> <grace>: stop a process group and report what is still alive.
# Takes a process table snapshot first, sends TERM to the group, waits up to <grace> whole seconds,
# sends KILL, waits at most 2 more seconds, then prints one line per surviving pid on stdout:
#   survivor pid=<pid> ppid=<ppid> pgid=<pgid>
# A survivor is a live (not zombie) process that was in the group or a descendant of a group member
# at snapshot time, or that is in the group now. Survivors are reported, never killed. Diagnostics go
# to stderr. Returns 0 even when survivors are printed, 2 for usage errors or a refused group
# (0, 1 or the caller's own group).
# Limitation: a descendant that already left the group AND whose parent already exited before this
# call is not visible in a process table and is not reported.
h_stop_group() {
  if [ $# -ne 2 ]; then
    echo "usage: h_stop_group <pgid> <grace>" >&2
    return 2
  fi
  local pgid="$1" grace="$2"
  case "$pgid" in
    '' | *[!0-9]*) echo "h_stop_group: bad process group id: $pgid" >&2; return 2 ;;
  esac
  case "$grace" in
    '' | *[!0-9]*) echo "h_stop_group: bad grace: $grace" >&2; return 2 ;;
  esac
  python3 -I -c '
import os, signal, subprocess, sys, time
target = int(sys.argv[1])
grace = int(sys.argv[2])
if target <= 1 or target == os.getpgrp():
    sys.stderr.write("h_stop_group: refusing process group %d\n" % target)
    sys.exit(2)

def table():
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,pgid=,stat="], stdout=subprocess.PIPE, universal_newlines=True).stdout
    rows = {}
    for line in out.splitlines():
        f = line.split()
        if len(f) != 4:
            continue
        try:
            rows[int(f[0])] = (int(f[1]), int(f[2]), f[3])
        except ValueError:
            continue
    return rows

def members(rows):
    return [p for p, v in rows.items() if v[1] == target and not v[2].startswith("Z")]

def send(sig):
    try:
        os.killpg(target, sig)
    except ProcessLookupError:
        pass
    except PermissionError as e:
        sys.stderr.write("h_stop_group: cannot signal group %d: %s\n" % (target, e))

def wait(limit):
    end = time.monotonic() + limit
    while members(table()):
        if time.monotonic() >= end:
            return
        time.sleep(0.1)

rows = table()
seen = set(p for p, v in rows.items() if v[1] == target)
if target in rows:
    seen.add(target)
grew = True
while grew:
    grew = False
    for p, v in rows.items():
        if p not in seen and v[0] in seen:
            seen.add(p)
            grew = True

send(signal.SIGTERM)
wait(grace)
if members(table()):
    send(signal.SIGKILL)
    wait(2)

final = table()
for p in sorted(final):
    ppid, pg, stat = final[p]
    if (p in seen or pg == target) and not stat.startswith("Z"):
        print("survivor pid=%d ppid=%d pgid=%d" % (p, ppid, pg))
sys.exit(0)
' "$pgid" "$grace"
}

# h_sha256 [file]: prints the hex SHA-256 of the file, or of stdin without an argument.
h_sha256() {
  local out
  if h_have shasum; then
    out="$(shasum -a 256 "$@")" || return 1
  elif h_have sha256sum; then
    out="$(sha256sum "$@")" || return 1 # portable-ok: GNU coreutils name, used when shasum is absent
  else
    python3 -I -c '
import hashlib, sys
h = hashlib.sha256()
src = open(sys.argv[1], "rb") if len(sys.argv) > 1 else sys.stdin.buffer
for chunk in iter(lambda: src.read(65536), b""):
    h.update(chunk)
print(h.hexdigest())
' "$@"
    return $?
  fi
  echo "${out%% *}"
}

# h_realpath <path>: absolute physical path (symlinks resolved).
h_realpath() {
  local p="${1:?h_realpath: path required}" d b
  if [ -d "$p" ]; then
    (cd "$p" && pwd -P)
    return $?
  fi
  if h_have python3; then
    python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$p"
    return $?
  fi
  d="$(dirname "$p")"
  b="$(basename "$p")"
  d="$(cd "$d" && pwd -P)" || return 1
  echo "$d/$b"
}

# h_mktemp_dir [prefix]: creates a private directory under ${TMPDIR:-/tmp} and prints its path.
h_mktemp_dir() {
  local prefix="${1:-harness}" base
  case "$prefix" in
    '' | */* | *[!A-Za-z0-9._-]*) echo "h_mktemp_dir: bad prefix: $prefix" >&2; return 2 ;;
  esac
  base="${TMPDIR:-/tmp}"
  while [ "${base%/}" != "$base" ]; do base="${base%/}"; done
  [ -n "$base" ] || base=/
  mktemp -d "$base/$prefix.XXXXXX"
}

# h_confirm <prompt>: true when ASSUME_YES is 1, yes or true, or when the answer read from stdin is y or yes.
# The prompt goes to stderr. No input (EOF) means no.
h_confirm() {
  local prompt="${1:-Continue?}" ans=""
  case "${ASSUME_YES:-}" in
    1 | yes | true) return 0 ;;
  esac
  printf '%s [y/N] ' "$prompt" >&2
  read -r ans || ans=""
  case "$ans" in
    y | Y | yes | YES | Yes) return 0 ;;
  esac
  return 1
}

# h_array_len <array-name>: number of elements; 0 for an empty or unset array, also under `set -u`.
h_array_len() {
  local name="${1:?h_array_len: array name required}" n restore=0
  case "$name" in
    [A-Za-z_]*) ;;
    *) echo "h_array_len: bad name: $name" >&2; return 2 ;;
  esac
  case "$name" in
    *[!A-Za-z0-9_]*) echo "h_array_len: bad name: $name" >&2; return 2 ;;
  esac
  case "$-" in
    *u*) restore=1; set +u ;;
  esac
  n="$(eval "echo \${#${name}[@]}")"
  if [ "$restore" = 1 ]; then set -u; fi
  echo "${n:-0}"
}
