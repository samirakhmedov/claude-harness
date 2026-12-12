# shellcheck shell=bash
# Driver discovery and invocation for the device pool. Sourced, never executed; safe under `set -euo pipefail`.
# Requires lib/portable.sh to be sourced first (h_timeout, h_mtime, h_have).
#
# A driver is a directory with `driver.json` and an executable `driver` (interface 1, see docs/driver-interface.md).
# The pool never branches on a driver name: it discovers drivers, asks `detect` whether they are usable and
# passes every device operation through `drv_run`.
#
# Discovery order, the first name wins:
#   1. every root in $HARNESS_DRIVER_DIRS (colon-separated)
#   2. <project>/.harness/drivers  (project = $HARNESS_PROJECT_DIR, else the git top level of the cwd)
#   3. $HARNESS_HOME/drivers
#   4. every root listed one per file in $HARNESS_HOME/drivers.d/*.path (a missing root is reported and skipped)
#
# Environment given to every driver call: HARNESS_DRIVER_STATE_DIR ($HARNESS_HOME/pool/<name>/state),
# HARNESS_DRIVER_TIMEOUT (default 60 s, the call is killed after it) and HARNESS_BOOT_TIMEOUT (default 240 s,
# the limit for `boot`). Driver-specific variables are read only inside their own driver.

DRV_KNOWN_OPS="detect list attach boot install launch shot ui logs serve release capacity"
DRV_REQUIRED_OPS="detect list attach release capacity"
DRV_TABLE=""
DRV_TABLE_READY=0
DRV_QUIET=0
DRV_USABLE=0
DRV_REASON=""

# drv_home: prints the data directory ($HARNESS_HOME, else ${XDG_STATE_HOME:-$HOME/.local/state}/harness).
drv_home() {
  if [ -n "${HARNESS_HOME:-}" ]; then
    printf '%s\n' "$HARNESS_HOME"
    return 0
  fi
  if [ -n "${XDG_STATE_HOME:-}" ]; then
    printf '%s\n' "$XDG_STATE_HOME/harness"
    return 0
  fi
  [ -n "${HOME:-}" ] || return 1
  printf '%s\n' "$HOME/.local/state/harness"
}

# drv_pool_dir <name>: state directory of one driver's pool.
drv_pool_dir() {
  local home
  home="$(drv_home)" || return 1
  printf '%s\n' "$home/pool/${1:?drv_pool_dir: driver name required}"
}

# drv_project_dir: prints the project root, or nothing.
drv_project_dir() {
  if [ -n "${HARNESS_PROJECT_DIR:-}" ]; then
    printf '%s\n' "$HARNESS_PROJECT_DIR"
    return 0
  fi
  git rev-parse --show-toplevel 2>/dev/null || true
}

# drv_roots: prints "<tag><TAB><root>" per discovery root; tag d = listed in drivers.d (a missing root is stale).
drv_roots() {
  local rest r proj home f
  rest="${HARNESS_DRIVER_DIRS:-}"
  while [ -n "$rest" ]; do
    r="${rest%%:*}"
    if [ "$r" = "$rest" ]; then rest=""; else rest="${rest#*:}"; fi
    if [ -n "$r" ]; then printf 'r\t%s\n' "$r"; fi
  done
  proj="$(drv_project_dir)"
  if [ -n "$proj" ]; then printf 'r\t%s\n' "$proj/.harness/drivers"; fi
  home="$(drv_home)" || return 0
  printf 'r\t%s\n' "$home/drivers"
  for f in "$home"/drivers.d/*.path; do
    [ -f "$f" ] || continue
    r=""
    IFS= read -r r <"$f" || true
    r="${r%$'\r'}"
    if [ -n "$r" ]; then printf 'd\t%s\n' "$r"; fi
  done
}

# drv_load: fills DRV_TABLE once per process with "<name><TAB><dir><TAB><ops,comma-separated>" rows.
# Invalid drivers are reported on stderr and skipped; a duplicate name is shadowed silently.
drv_load() {
  if [ "$DRV_TABLE_READY" = 1 ]; then return 0; fi
  DRV_TABLE="$(drv_roots | python3 -I -c '
import json, os, re, sys

known = set(sys.argv[1].split())
required = sys.argv[2].split()
seen = set()


def warn(msg):
    sys.stderr.write("harness-lease: " + msg + "\n")


for line in sys.stdin:
    line = line.rstrip("\n")
    if not line:
        continue
    tag, _, root = line.partition("\t")
    if not os.path.isdir(root):
        if tag == "d":
            warn("stale driver root (missing, skipped): " + root)
        continue
    for entry in sorted(os.listdir(root)):
        d = os.path.join(root, entry)
        meta = os.path.join(d, "driver.json")
        if not os.path.isfile(meta):
            continue
        d = os.path.realpath(d)
        try:
            with open(meta, encoding="utf-8") as fh:
                data = json.load(fh)
        except (OSError, ValueError) as exc:
            warn("skipping %s: driver.json unreadable (%s)" % (d, exc))
            continue
        problem = None
        name = ops = None
        if not isinstance(data, dict):
            problem = "driver.json is not an object"
        else:
            name = data.get("name")
            ops = data.get("ops")
            iface = data.get("interface")
            exe = os.path.join(d, "driver")
            if not isinstance(name, str) or not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", name):
                problem = "bad driver name"
            elif type(iface) is not int or iface != 1:
                problem = "unknown interface version"
            elif not isinstance(ops, list) or not all(isinstance(o, str) for o in ops):
                problem = "ops must be a list of strings"
            elif any(o not in known for o in ops):
                problem = "unknown op in ops"
            elif any(o not in ops for o in required):
                problem = "a required op is missing from ops"
            elif not (os.path.isfile(exe) and os.access(exe, os.X_OK)):
                problem = "driver is missing or not executable"
        if problem:
            warn("skipping %s: %s" % (d, problem))
            continue
        if name in seen:
            continue
        seen.add(name)
        print("%s\t%s\t%s" % (name, d, ",".join(ops)))
' "$DRV_KNOWN_OPS" "$DRV_REQUIRED_OPS")"
  DRV_TABLE_READY=1
}

# drv_names: discovered driver names, one per line, in discovery order.
drv_names() {
  drv_load
  [ -z "$DRV_TABLE" ] || printf '%s\n' "$DRV_TABLE" | awk -F'\t' '{print $1}'
}

# drv_dir <name>: directory of a discovered driver, empty when unknown.
drv_dir() {
  drv_load
  [ -z "$DRV_TABLE" ] || printf '%s\n' "$DRV_TABLE" | awk -F'\t' -v n="${1:?drv_dir: driver name required}" '$1 == n {print $2; exit}'
}

# drv_declares <name> <op>: true when the driver lists the op in driver.json.
drv_declares() {
  local ops
  drv_load
  [ -n "$DRV_TABLE" ] || return 1
  ops="$(printf '%s\n' "$DRV_TABLE" | awk -F'\t' -v n="${1:?drv_declares: name required}" '$1 == n {print $3; exit}')"
  case ",$ops," in
    *",${2:?drv_declares: op required},"*) return 0 ;;
  esac
  return 1
}

# drv_detect <name>: runs `detect`; sets DRV_USABLE (1 or 0) and DRV_REASON. Never fails for an unusable driver.
drv_detect() {
  local name="$1" dir out rc=0 parsed
  DRV_USABLE=0
  DRV_REASON=""
  dir="$(drv_dir "$name")"
  if [ -z "$dir" ]; then
    DRV_REASON="driver not found"
    return 2
  fi
  out="$(h_timeout 15 env LC_ALL=C HARNESS_DRIVER_STATE_DIR="$(drv_pool_dir "$name")/state" "$dir/driver" detect 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 124 ]; then
    DRV_REASON="detect timed out after 15 s"
    return 0
  elif [ "$rc" -ne 0 ]; then
    DRV_REASON="detect failed (exit $rc)"
    return 0
  fi
  parsed="$(printf '%s\n' "$out" | python3 -I -c '
import json, sys

line = sys.stdin.readline()
try:
    data = json.loads(line)
    usable = data.get("usable") is True
    reason = str(data.get("reason", ""))
except (ValueError, AttributeError):
    usable, reason = False, "detect output is not one JSON line"
reason = " ".join(reason.split())
print(("1" if usable else "0") + "\t" + reason)
')" || parsed=""
  if [ -z "$parsed" ]; then
    DRV_REASON="detect output could not be read"
    return 0
  fi
  DRV_USABLE="${parsed%%$'\t'*}"
  DRV_REASON="${parsed#*$'\t'}"
  return 0
}

# drv_deferred <name> <reason>: prints the canonical DEFERRED line for an unusable driver on stderr.
drv_deferred() {
  if [ "$DRV_QUIET" = 1 ]; then return 0; fi
  echo "DEFERRED: driver $1 unusable: ${2:-no reason given}" >&2
}

# drv_ensure_usable <name>: returns 0 when usable; otherwise prints the DEFERRED line and returns 12.
drv_ensure_usable() {
  drv_detect "$1" || return 2
  if [ "$DRV_USABLE" = 1 ]; then return 0; fi
  drv_deferred "$1" "$DRV_REASON"
  return 12
}

# drv_run <name> <op> [args...]: runs one driver op with the caller environment and a time limit.
# Returns the driver's exit code; 11 when the limit was hit; 12 (after the DEFERRED line) when the driver is
# unusable; 2 for an unknown driver.
drv_run() {
  local name="${1:?drv_run: driver name required}" op="${2:?drv_run: op required}" dir state tmo dt bt rc=0
  shift 2
  dir="$(drv_dir "$name")"
  if [ -z "$dir" ]; then
    [ "$DRV_QUIET" = 1 ] || echo "harness-lease: unknown driver: $name" >&2
    return 2
  fi
  state="$(drv_pool_dir "$name")/state"
  mkdir -p "$state"
  dt="${HARNESS_DRIVER_TIMEOUT:-60}"
  bt="${HARNESS_BOOT_TIMEOUT:-240}"
  case "$dt" in '' | *[!0-9]*) dt=60 ;; esac
  case "$bt" in '' | *[!0-9]*) bt=240 ;; esac
  tmo="$dt"
  if [ "$op" = boot ]; then tmo="$bt"; fi
  h_timeout "$tmo" env LC_ALL=C HARNESS_DRIVER_STATE_DIR="$state" HARNESS_DRIVER_TIMEOUT="$dt" HARNESS_BOOT_TIMEOUT="$bt" \
    "$dir/driver" "$op" "$@" || rc=$?
  case "$rc" in
    124)
      [ "$DRV_QUIET" = 1 ] || echo "harness-lease: driver $name $op timed out after ${tmo}s" >&2
      return 11
      ;;
    12)
      drv_detect "$name" || true
      drv_deferred "$name" "$DRV_REASON"
      return 12
      ;;
  esac
  return "$rc"
}
