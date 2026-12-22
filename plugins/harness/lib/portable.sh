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
import os, shutil, signal, subprocess, sys
secs = float(sys.argv[1])
cmd = sys.argv[2:]
try:
    p = subprocess.Popen(cmd, start_new_session=True)
except FileNotFoundError:
    sys.exit(127)
except PermissionError:
    # An unreadable PATH entry turns "not found" into this error.
    if os.sep not in cmd[0] and shutil.which(cmd[0], mode=os.F_OK) is None:
        sys.exit(127)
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
import os, shutil, signal, sys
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
    # An unreadable PATH entry turns "not found" into this error.
    if os.sep not in sys.argv[1] and shutil.which(sys.argv[1], mode=os.F_OK) is None:
        os._exit(127)
    os._exit(126)
except OSError:
    os._exit(126)
' "$@"
}

# h__proc_src: prints the Python definitions that h_proc and h_stop_group share. proc_table and
# proc_cmdline ask ps first, else sysctl (macOS) or /proc (Linux). A way gives a full answer or
# fails; partial answers are never merged.
h__proc_src() {
  cat <<'PY'
import ctypes, errno, os, signal, struct, subprocess, sys, time

CTL_KERN = 1
KERN_ARGMAX = 8
KERN_PROC = 14
KERN_PROCARGS2 = 49
KERN_PROC_ALL = 0
KINFO_SIZE = 648
KINFO_STAT = 36
KINFO_PID = 40
KINFO_PPID = 560
KINFO_PGID = 564
SZOMB = 5

def ps_table():
    p = subprocess.run(["ps", "-axo", "pid=,ppid=,pgid=,stat="], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True)
    if p.returncode != 0:
        return None
    rows = {}
    for line in p.stdout.splitlines():
        f = line.split()
        if len(f) != 4:
            continue
        try:
            rows[int(f[0])] = (int(f[1]), int(f[2]), f[3])
        except ValueError:
            continue
    return rows or None

def ps_cmdline(pid):
    p = subprocess.run(["ps", "-ww", "-p", str(pid), "-o", "command="], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if p.returncode != 0:
        return None
    out = p.stdout
    if out.endswith(b"\n"):
        out = out[:-1]
    return out.replace(b"\n", b" ") or None

def sysctl(mib, buf, size):
    # One read. size is a c_size_t with the buffer length. Returns 0 or the errno.
    libc = ctypes.CDLL(None, use_errno=True)
    name = (ctypes.c_int * len(mib))(*mib)
    ctypes.set_errno(0)
    if libc.sysctl(name, ctypes.c_uint(len(mib)), buf, ctypes.byref(size), None, ctypes.c_size_t(0)) == 0:
        return 0
    return ctypes.get_errno() or errno.EIO

def darwin_table():
    mib = (CTL_KERN, KERN_PROC, KERN_PROC_ALL)
    # The first try and at most 5 retries: the table can grow between the two calls.
    for attempt in range(6):
        size = ctypes.c_size_t(0)
        err = sysctl(mib, None, size)
        if not err:
            size = ctypes.c_size_t(size.value + 64 * KINFO_SIZE)
            buf = ctypes.create_string_buffer(size.value)
            err = sysctl(mib, buf, size)
        if err != errno.ENOMEM:
            break
    if err or size.value % KINFO_SIZE:
        return None
    data = buf.raw[:size.value]
    states = {SZOMB: "Z", 4: "T", 1: "I"}
    rows = {}
    for base in range(0, len(data), KINFO_SIZE):
        pid = struct.unpack_from("=i", data, base + KINFO_PID)[0]
        ppid = struct.unpack_from("=i", data, base + KINFO_PPID)[0]
        pgid = struct.unpack_from("=i", data, base + KINFO_PGID)[0]
        rows[pid] = (ppid, pgid, states.get(data[base + KINFO_STAT], "R"))
    # The own record guards against a changed layout and a filtered answer.
    own = rows.get(os.getpid())
    if own is None or own[:2] != (os.getppid(), os.getpgrp()):
        return None
    return rows

def darwin_cmdline(pid):
    argmax = ctypes.c_int(0)
    size = ctypes.c_size_t(ctypes.sizeof(argmax))
    if sysctl((CTL_KERN, KERN_ARGMAX), ctypes.byref(argmax), size) or argmax.value <= 0:
        return None
    # Exactly this size: a smaller buffer gets the wrong bytes without an error.
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    if sysctl((CTL_KERN, KERN_PROCARGS2, pid), buf, size):
        return None
    if not 4 <= size.value < argmax.value:
        return None
    data = buf.raw[:size.value]
    argc = struct.unpack_from("=i", data, 0)[0]
    end = data.find(b"\0", 4)
    if argc < 1 or end < 0:
        return None
    # argv starts after exec_path, padded to 8 bytes. argv[0] can be empty, so NULs are not skipped.
    start = 4 + ((end - 4 + 1 + 7) // 8) * 8
    parts = data[start:].split(b"\0", argc)
    if len(parts) <= argc:
        return None
    # What follows the argc strings is the environment: it never leaves this function.
    return b" ".join(parts[:argc]).replace(b"\n", b" ") or None

def linux_table():
    rows = {}
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % name, "rb") as f:
                data = f.read()
        except (FileNotFoundError, ProcessLookupError):
            continue
        fields = data[data.rindex(b")") + 1:].split()
        rows[int(name)] = (int(fields[1]), int(fields[2]), fields[0].decode("ascii"))
    # pid 1 is missing when /proc hides the processes of other users.
    own = rows.get(os.getpid())
    if own is None or own[:2] != (os.getppid(), os.getpgrp()) or 1 not in rows:
        return None
    return rows

def linux_cmdline(pid):
    with open("/proc/%d/cmdline" % pid, "rb") as f:
        data = f.read()
    if not data:
        return None
    parts = data.split(b"\0")
    if parts[-1] == b"":
        parts.pop()
    return b" ".join(parts).replace(b"\n", b" ") or None

def first_answer(ways, args):
    for way in ways:
        if way is None:
            continue
        try:
            answer = way(*args)
        except Exception:
            continue
        if answer is not None:
            return answer
    return None

def proc_table(osname):
    native = {"darwin": darwin_table, "linux": linux_table}.get(osname)
    return first_answer((ps_table, native), ())

def proc_cmdline(pid, osname):
    native = {"darwin": darwin_cmdline, "linux": linux_cmdline}.get(osname)
    return first_answer((ps_cmdline, native), (pid,))
PY
}

# h_proc list            prints "<pid> <ppid> <pgid> <state>" for every process, one per line
# h_proc cmdline <pid>   prints the command line of the pid on one line, arguments joined by one space
# Exit 0 answered; 1 no way gave an answer (nothing on stdout; this does not mean the pid is gone); 2 usage.
# Only a leading `Z` of the state is contractual (zombie).
h_proc() {
  local ok=0
  case "${1-}" in
    list)
      if [ $# -eq 1 ]; then ok=1; fi
      ;;
    cmdline)
      if [ $# -eq 2 ]; then
        case "${2-}" in
          *[!0-9]*) ;;
          *[1-9]*) ok=1 ;;
        esac
      fi
      ;;
  esac
  if [ "$ok" != 1 ]; then
    echo "usage: h_proc list | h_proc cmdline <pid>" >&2
    return 2
  fi
  python3 -I -c "$(h__proc_src)"'
osname = sys.argv[1]
if sys.argv[2] == "list":
    rows = proc_table(osname)
    if rows is None:
        sys.exit(1)
    for pid in sorted(rows):
        ppid, pgid, state = rows[pid]
        print("%d %d %d %s" % (pid, ppid, pgid, state))
else:
    pid = int(sys.argv[3])
    # A larger number would be wrapped by ctypes into another pid.
    out = proc_cmdline(pid, osname) if pid <= 2147483647 else None
    if not out:
        sys.exit(1)
    sys.stdout.buffer.write(out + b"\n")
' "$(h_os)" "$@"
}

# h_stop_group <pgid> <grace>: stop a process group and report what is still alive.
# Takes a process table snapshot first, sends TERM to the group, waits up to <grace> whole seconds,
# sends KILL, waits at most 2 more seconds, then prints one line per surviving pid on stdout:
#   survivor pid=<pid> ppid=<ppid> pgid=<pgid>
# A survivor is a live (not zombie) process that was in the group or a descendant of a group member
# at snapshot time, or that is in the group now. Survivors are reported, never killed. Diagnostics go
# to stderr. The process table comes from ps, else from sysctl (macOS) or /proc (Linux).
# Returns 0 even when survivors are printed, 1 when the state is unknown because no way could list
# the processes (the signals were still sent, nothing is claimed and nothing is printed on stdout),
# 2 for usage errors or a refused group (0, 1 or the caller's own group).
# A member that belongs to another sandbox cannot be signalled and is reported as a survivor.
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
  python3 -I -c "$(h__proc_src)"'
target = int(sys.argv[1])
grace = int(sys.argv[2])
osname = sys.argv[3]
if target <= 1 or target == os.getpgrp():
    sys.stderr.write("h_stop_group: refusing process group %d\n" % target)
    sys.exit(2)

class Unknown(Exception):
    pass

def table():
    rows = proc_table(osname)
    if rows is None:
        raise Unknown()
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

try:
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
except Unknown:
    # Signals need no list, so the group is still stopped; only the report is impossible.
    send(signal.SIGTERM)
    end = time.monotonic() + grace
    while time.monotonic() < end:
        try:
            os.killpg(target, 0)
        except ProcessLookupError:
            break
        except PermissionError:
            pass
        time.sleep(0.1)
    send(signal.SIGKILL)
    sys.stderr.write("h_stop_group: cannot list processes; the state of process group %d is unknown\n" % target)
    sys.exit(1)  # unknown group state
' "$pgid" "$grace" "$(h_os)"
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
