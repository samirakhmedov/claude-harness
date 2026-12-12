# shellcheck shell=bash
# Host capability measurement, the capability file schema validator, freshness rules and pack probes.
# Sourced by bin/harness-doctor after lib/portable.sh; never executed. Bash 3.2 compatible.
# This file knows no platform: device drivers are discovered by lib/drivers-scan.sh and probes that
# belong to a toolchain live in packs/<name>/pack.json. It never reads the sandbox marker variables;
# the profile is computed by bin/harness-doctor and passed in.
# It also reads the pinned agent CLI list shipped in the plugin (docs/templates/cli-pins.json) through cap_cli_pinned.
#
# Test hooks: HARNESS_FAKE_NOW (see portable.sh), HARNESS_FAKE_HOSTNAME (replaces `uname -n` in the
# host id), HARNESS_MIN_CLAUDE (replaces the minimum Claude Code version).

# shellcheck disable=SC2034 # read by the sourcing script
CAP_SCHEMA=1
CAP_DEFAULT_TTL=86400
# shellcheck disable=SC2034 # read by the sourcing script
CAP_FILE_NAME=host-capabilities.json
CAP_CORE_TOOLS="bash git python3 jq node claude gh brew docker tmux shellcheck timeout shasum sbx adb"
# shellcheck disable=SC2034 # read by the sourcing script
CAP_REQUIRED_TOOLS="bash git python3 jq"
# Tools whose --version output is read. Others are only checked for presence (adb is never executed).
CAP_VERSION_TOOLS="bash git python3 jq node claude gh brew docker tmux shellcheck"
# Hooks onFailure needs this Claude Code release; the plugin manifest cannot declare an engine range.
# shellcheck disable=SC2034 # read by the sourcing script
CAP_MIN_CLAUDE="${HARNESS_MIN_CLAUDE:-2.1.295}"

# cap_data_dir [override]: --data-dir value > HARNESS_HOME > ${XDG_STATE_HOME:-$HOME/.local/state}/harness.
cap_data_dir() {
  local o="${1:-}"
  if [ -n "$o" ]; then
    printf '%s\n' "$o"
    return 0
  fi
  if [ -n "${HARNESS_HOME:-}" ]; then
    printf '%s\n' "$HARNESS_HOME"
    return 0
  fi
  if [ -n "${XDG_STATE_HOME:-}" ]; then
    printf '%s\n' "$XDG_STATE_HOME/harness"
    return 0
  fi
  if [ -z "${HOME:-}" ]; then
    echo "cap_data_dir: HOME is not set" >&2
    return 1
  fi
  printf '%s\n' "$HOME/.local/state/harness"
}

# cap_host_id: hex SHA-256 of "<hostname>|<uname -sm>".
cap_host_id() {
  local hn="${HARNESS_FAKE_HOSTNAME:-}"
  [ -n "$hn" ] || hn="$(uname -n)"
  printf '%s|%s' "$hn" "$(uname -sm)" | h_sha256
}

# cap_os_version: product version on macOS, VERSION_ID on Linux, else the kernel release.
cap_os_version() {
  local v=""
  case "$(h_os)" in
    darwin) v="$(sw_vers -productVersion 2>/dev/null || true)" ;;
    linux)
      if [ -r /etc/os-release ]; then
        # shellcheck source=/dev/null
        v="$(. /etc/os-release >/dev/null 2>&1 || true; printf '%s' "${VERSION_ID:-}")"
      fi
      ;;
  esac
  [ -n "$v" ] || v="$(uname -r)"
  printf '%s\n' "$v"
}

# cap_version_ge <a> <b>: true when dotted version a >= b (numeric parts, missing parts are 0).
cap_version_ge() {
  local a="$1" b="$2" i x y
  local -a pa pb
  IFS=. read -r -a pa <<<"$a"
  IFS=. read -r -a pb <<<"$b"
  i=0
  while [ "$i" -lt 4 ]; do
    x="${pa[$i]:-0}"
    y="${pb[$i]:-0}"
    x="${x%%[!0-9]*}"
    y="${y%%[!0-9]*}"
    x="${x:-0}"
    y="${y:-0}"
    if [ "$x" -gt "$y" ]; then return 0; fi
    if [ "$x" -lt "$y" ]; then return 1; fi
    i=$((i + 1))
  done
  return 0
}

# cap_tool_version <name> <path>: first dotted version in `<path> --version`, empty when unknown.
cap_tool_version() {
  local name="$1" path="$2" out="" flag="--version" re='([0-9]+(\.[0-9]+)+)'
  case " $CAP_VERSION_TOOLS " in
    *" $name "*) ;;
    *) return 0 ;;
  esac
  if [ "$name" = tmux ]; then flag="-V"; fi
  out="$(h_timeout 5 "$path" "$flag" 2>&1 </dev/null)" || true
  if [[ $out =~ $re ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  fi
  return 0
}

# cap_measure_tools <outfile>: one line per core tool: name TAB present(0|1) TAB path TAB version.
cap_measure_tools() {
  local out="$1" t p v present
  : >"$out"
  for t in $CAP_CORE_TOOLS; do
    p="$(command -v "$t" 2>/dev/null || true)"
    v=""
    present=0
    if [ -n "$p" ]; then
      present=1
      v="$(cap_tool_version "$t" "$p")"
    fi
    printf '%s\t%s\t%s\t%s\n' "$t" "$present" "$p" "$v" >>"$out"
  done
}

# cap_measure_caps <outfile> <net 0|1>: lines "key TAB true|false|null". Network probes run only when net is 1.
cap_measure_caps() {
  local out="$1" net="$2" dd lo ng gs sshout
  if h_have docker && h_timeout 10 docker info >/dev/null 2>&1 </dev/null; then dd=true; else dd=false; fi
  if h_have python3 && h_timeout 5 python3 -I -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(1)
s.close()' >/dev/null 2>&1; then lo=true; else lo=false; fi
  ng=null
  gs=null
  if [ "$net" = 1 ]; then
    if h_have curl && h_timeout 12 curl -fsSI --max-time 8 -o /dev/null https://github.com >/dev/null 2>&1 </dev/null; then ng=true; else ng=false; fi
    gs=false
    if h_have ssh; then
      sshout="$(h_timeout 12 ssh -o BatchMode=yes -o ConnectTimeout=8 -T git@github.com 2>&1 </dev/null || true)"
      case "$sshout" in
        *"successfully authenticated"*) gs=true ;;
      esac
    fi
  fi
  {
    printf 'docker_daemon\t%s\n' "$dd"
    printf 'network_github\t%s\n' "$ng"
    printf 'git_ssh_github\t%s\n' "$gs"
    printf 'loopback_ephemeral\t%s\n' "$lo"
  } >"$out"
}

# cap_plugin_version <plugin_root>: the manifest version, or "unknown".
cap_plugin_version() {
  local root="${1:-}" v=""
  if [ -n "$root" ] && [ -f "$root/.claude-plugin/plugin.json" ] && h_have python3; then
    v="$(python3 -I -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        v = json.load(fh).get("version")
except Exception:
    v = None
print(v if isinstance(v, str) else "")
' "$root/.claude-plugin/plugin.json" 2>/dev/null || true)"
  fi
  printf '%s\n' "${v:-unknown}"
}

IFS= read -r -d '' CAP_PY_CLI_PIN <<'PY' || true
import json, re, sys

path, line = sys.argv[1], sys.argv[2]


def unusable(reason):
    sys.stderr.write("cap_cli_pinned: cannot read pin list " + path + ": " + reason + "\n")
    sys.exit(2)


try:
    with open(path, encoding="utf-8") as fh:
        doc = json.load(fh)
except (OSError, ValueError, RecursionError) as exc:
    unusable(str(exc))

if not isinstance(doc, dict) or not isinstance(doc.get("pins"), list):
    unusable("expected an object with a pins list")
for ent in doc["pins"]:
    if not (
        isinstance(ent, dict)
        and isinstance(ent.get("cli"), str)
        and isinstance(ent.get("versions"), list)
        and all(isinstance(v, str) for v in ent["versions"])
    ):
        unusable("each pins entry needs a string cli and a list of string versions")

m = re.fullmatch(r"(\S+) \((.+)\)", line.strip())
if m:
    for ent in doc["pins"]:
        if ent["cli"] == m.group(2) and m.group(1) in ent["versions"]:
            sys.exit(0)
sys.stderr.write("cap_cli_pinned: " + (line.strip() or "(empty version line)") + " is not in the pin list " + path + "\n")
sys.exit(1)
PY

# cap_cli_pinned <plugin_root> <version line>: exit 0 when the line is pinned, 1 when it is not, 2 when the pin list is missing or unusable (message on stderr names the list path).
cap_cli_pinned() {
  local root="${1:-}" list
  if [ -z "$root" ]; then
    echo "cap_cli_pinned: plugin root argument is required (pin list docs/templates/cli-pins.json)" >&2
    return 2
  fi
  list="$root/docs/templates/cli-pins.json"
  if ! h_have python3; then
    echo "cap_cli_pinned: cannot read pin list $list: python3 is absent" >&2
    return 2
  fi
  python3 -I -c "$CAP_PY_CLI_PIN" "$list" "${2:-}"
}

IFS= read -r -d '' CAP_PY_ASSEMBLE <<'PY' || true
import json, os, sys

def rows(path):
    out = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if line:
                out.append((line.split("\t") + ["", "", "", ""])[:4])
    return out

env = os.environ
tools = {}
for name, present, path, version in rows(env["CAP_TOOLS_FILE"]):
    ent = {"present": present == "1", "path": path if (present == "1" and path) else None}
    if version:
        ent["version"] = version
    tools[name] = ent

caps = {}
for key, value, _a, _b in rows(env["CAP_CAPS_FILE"]):
    caps[key] = {"true": True, "false": False}.get(value)

with open(env["CAP_DRIVERS_FILE"], encoding="utf-8") as fh:
    drivers = json.load(fh)
with open(env["CAP_PACKS_FILE"], encoding="utf-8") as fh:
    packs = json.load(fh)

doc = {
    "schema": 1,
    "measured_utc": env["CAP_MEASURED_UTC"],
    "host_id": env["CAP_HOST_ID"],
    "profile": env["CAP_PROFILE"],
    "os": env["CAP_OS"],
    "os_version": env["CAP_OS_VERSION"],
    "arch": env["CAP_ARCH"],
    "shell": {"bash_version": env["CAP_BASH_VERSION"]},
    "tools": tools,
    "capabilities": caps,
    "claude": {
        "version": tools.get("claude", {}).get("version") or "unknown",
        "plugin_version": env["CAP_PLUGIN_VERSION"],
    },
    "drivers": drivers,
    "packs": packs,
    "ttl_seconds": int(env["CAP_TTL"]),
}
json.dump(doc, sys.stdout, indent=2)
sys.stdout.write("\n")
PY

IFS= read -r -d '' CAP_PY_VALIDATE <<'PY' || true
import json, re, sys

errs = []

def err(msg):
    errs.append(msg)

def is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)

STR = ("t", lambda v: isinstance(v, str), "string")
NSTR = ("t", lambda v: v is None or isinstance(v, str), "string or null")
BOOL = ("t", lambda v: isinstance(v, bool), "boolean")
NBOOL = ("t", lambda v: v is None or isinstance(v, bool), "boolean or null")
UTC = ("t", lambda v: isinstance(v, str) and re.match(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$", v) is not None, "UTC timestamp")
SCHEMA = ("t", lambda v: is_int(v) and v == 1, "integer 1")
TTL = ("t", lambda v: is_int(v) and v > 0, "positive integer")
PROFILE = ("t", lambda v: v in ("host", "sbx"), "host or sbx")
STRLIST = ("t", lambda v: isinstance(v, list) and all(isinstance(x, str) for x in v), "list of strings")

def obj(keys, required):
    return ("obj", keys, required)

def mapof(spec):
    return ("map", spec)

SPEC = obj(
    {
        "schema": SCHEMA,
        "measured_utc": UTC,
        "host_id": STR,
        "profile": PROFILE,
        "os": STR,
        "os_version": STR,
        "arch": STR,
        "shell": obj({"bash_version": STR}, ["bash_version"]),
        "tools": mapof(obj({"present": BOOL, "path": NSTR, "version": STR}, ["present", "path"])),
        "capabilities": obj(
            {"docker_daemon": NBOOL, "network_github": NBOOL, "git_ssh_github": NBOOL, "loopback_ephemeral": NBOOL},
            ["docker_daemon", "network_github", "git_ssh_github", "loopback_ephemeral"],
        ),
        "claude": obj({"version": STR, "plugin_version": STR}, ["version", "plugin_version"]),
        "drivers": mapof(obj({"usable": BOOL, "reason": STR, "platforms": STRLIST, "version": STR}, ["usable", "reason", "platforms"])),
        "packs": mapof(obj({"detected": BOOL, "probes": mapof(obj({"ok": BOOL, "value": STR}, ["ok", "value"]))}, ["detected", "probes"])),
        "ttl_seconds": TTL,
    },
    ["schema", "measured_utc", "host_id", "profile", "os", "os_version", "arch", "shell", "tools", "capabilities", "claude", "drivers", "packs", "ttl_seconds"],
)

def check(v, spec, path):
    kind = spec[0]
    if kind == "t":
        if not spec[1](v):
            err("%s: wrong type or value (expected %s)" % (path, spec[2]))
    elif kind == "obj":
        if not isinstance(v, dict):
            err("%s: expected an object" % path)
            return
        for k in v:
            if k not in spec[1]:
                err("%s.%s: unknown key" % (path, k))
            else:
                check(v[k], spec[1][k], "%s.%s" % (path, k))
        for k in spec[2]:
            if k not in v:
                err("%s: missing key %s" % (path, k))
    elif kind == "map":
        if not isinstance(v, dict):
            err("%s: expected an object" % path)
            return
        for k, x in v.items():
            check(x, spec[1], "%s.%s" % (path, k))

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        doc = json.load(fh)
except Exception as exc:
    print("invalid JSON: %s" % exc)
    sys.exit(1)
check(doc, SPEC, "$")
for e in errs:
    print(e)
sys.exit(1 if errs else 0)
PY

IFS= read -r -d '' CAP_PY_FIELD <<'PY' || true
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    print(json.load(fh)[sys.argv[2]])
PY

IFS= read -r -d '' CAP_PY_FINGERPRINT <<'PY' || true
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    doc = json.load(fh)
tools = doc.get("tools", {}) if isinstance(doc, dict) else {}
for name in sys.argv[2:]:
    ent = tools.get(name)
    if not isinstance(ent, dict):
        ent = {}
    path = ent.get("path") if ent.get("present") else ""
    print("%s=%s" % (name, path or ""))
PY

IFS= read -r -d '' CAP_PY_SNAPSHOT <<'PY' || true
import json, sys

with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
task = sys.argv[2]
print("# Host capabilities (%s)" % task)
print()
print("Measured %s by `harness-doctor --snapshot` on a `%s` profile host (%s %s, %s, bash %s)." % (
    d["measured_utc"], d["profile"], d["os"], d["os_version"], d["arch"], d["shell"]["bash_version"]))
print("Executors and verifiers use this file, not the spec `available` column. A gate may print DEFERRED only when its tool is absent here.")
print()
print("| tool | available here | version | path |")
print("|---|---|---|---|")
for name, ent in d["tools"].items():
    print("| `%s` | %s | %s | %s |" % (name, "yes" if ent["present"] else "no", ent.get("version", "-"), ent.get("path") or "-"))
print()
print("| capability | value |")
print("|---|---|")
for name, val in d["capabilities"].items():
    print("| %s | %s |" % (name, "not probed" if val is None else ("yes" if val else "no")))
print()
print("Claude Code `%s`, plugin `%s`." % (d["claude"]["version"], d["claude"]["plugin_version"]))
print()
print("| driver | usable | platforms | reason |")
print("|---|---|---|---|")
if not d["drivers"]:
    print("| (none discovered) | - | - | device tests are DEFERRED |")
for name, ent in d["drivers"].items():
    print("| `%s` | %s | %s | %s |" % (name, "yes" if ent["usable"] else "no (DEFERRED)", ", ".join(ent["platforms"]) or "-", ent["reason"].replace("|", "/")))
if d["packs"]:
    print()
    print("| pack | detected | probes |")
    print("|---|---|---|")
    for name, ent in d["packs"].items():
        probes = ", ".join("%s=%s" % (k, v["value"] or ("ok" if v["ok"] else "no")) for k, v in ent["probes"].items())
        print("| `%s` | %s | %s |" % (name, "yes" if ent["detected"] else "no", probes or "-"))
PY

IFS= read -r -d '' CAP_PY_PACKS <<'PY' || true
import json, os, re, signal, subprocess, sys

packs_dir, project = sys.argv[1], sys.argv[2]
NAME = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
VERSION = re.compile(r"[0-9]+(?:\.[0-9]+)+")

def run(cmd, cwd, secs):
    try:
        p = subprocess.Popen(["bash", "-c", cmd], cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        return 127, ""
    try:
        out, _ = p.communicate(timeout=secs)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        p.communicate()
        return 124, ""
    return p.returncode, out.decode("utf-8", "replace")

def warn(msg):
    sys.stderr.write(msg + "\n")

result = {}
names = sorted(os.listdir(packs_dir)) if os.path.isdir(packs_dir) else []
for dirname in names:
    pj = os.path.join(packs_dir, dirname, "pack.json")
    if not os.path.isfile(pj):
        continue
    try:
        with open(pj, encoding="utf-8") as fh:
            pack = json.load(fh)
    except Exception:
        warn("pack %s: pack.json is not valid JSON; skipped" % dirname)
        continue
    probes = pack.get("probes") if isinstance(pack, dict) else None
    ok = (
        isinstance(pack, dict)
        and pack.get("name") == dirname
        and NAME.match(dirname) is not None
        and isinstance(pack.get("detect"), str) and pack["detect"].strip() != ""
        and isinstance(probes, list)
        and all(isinstance(p, dict) and isinstance(p.get("id"), str) and isinstance(p.get("command"), str)
                and p.get("kind") in ("bool", "version") for p in probes)
        and ("installs" not in pack or isinstance(pack["installs"], list))
    )
    if not ok:
        warn("pack %s: pack.json does not match {name, detect, probes[{id, command, kind}], installs?}; skipped" % dirname)
        continue
    entry = {"detected": False, "probes": {}}
    if project and os.path.isdir(project):
        rc, _out = run(pack["detect"], project, 10)
        if rc == 0:
            entry["detected"] = True
            for p in probes:
                rc, out = run(p["command"], project, 15)
                if p["kind"] == "bool":
                    entry["probes"][p["id"]] = {"ok": rc == 0, "value": "true" if rc == 0 else "false"}
                else:
                    m = VERSION.search(out)
                    entry["probes"][p["id"]] = {"ok": rc == 0 and m is not None, "value": m.group(0) if m else ""}
    result[dirname] = entry
json.dump(result, sys.stdout)
sys.stdout.write("\n")
PY

# cap_run_packs <plugin_root> <project_root>: JSON map of pack results on stdout; warnings on stderr.
# Packs are read only from <plugin_root>/packs, never from the project.
cap_run_packs() {
  python3 -I -c "$CAP_PY_PACKS" "${1:-}/packs" "${2:-}"
}

# cap_assemble: prints the capability document. Inputs by argument, in this order:
# profile measured_utc host_id os os_version arch bash_version plugin_version tools_file caps_file drivers_file packs_file
cap_assemble() {
  CAP_PROFILE="$1" CAP_MEASURED_UTC="$2" CAP_HOST_ID="$3" CAP_OS="$4" CAP_OS_VERSION="$5" CAP_ARCH="$6" \
    CAP_BASH_VERSION="$7" CAP_PLUGIN_VERSION="$8" CAP_TOOLS_FILE="$9" CAP_CAPS_FILE="${10}" \
    CAP_DRIVERS_FILE="${11}" CAP_PACKS_FILE="${12}" CAP_TTL="$CAP_DEFAULT_TTL" \
    python3 -I -c "$CAP_PY_ASSEMBLE"
}

# cap_validate <file>: prints one line per schema violation; exit 1 when any (unknown keys, wrong types).
cap_validate() {
  python3 -I -c "$CAP_PY_VALIDATE" "$1"
}

# cap_field <file> <top-level key>: prints the value of a top-level key.
cap_field() {
  python3 -I -c "$CAP_PY_FIELD" "$1" "$2"
}

# cap_fingerprint_live: SHA-256 over "name=<command -v>" for the core tool list.
cap_fingerprint_live() {
  local t
  for t in $CAP_CORE_TOOLS; do
    printf '%s=%s\n' "$t" "$(command -v "$t" 2>/dev/null || true)"
  done | h_sha256
}

# cap_fingerprint_file <file>: the same hash computed from the tools map of a capability file.
cap_fingerprint_file() {
  # shellcheck disable=SC2086 # the core list is a fixed word list
  python3 -I -c "$CAP_PY_FINGERPRINT" "$1" $CAP_CORE_TOOLS | h_sha256
}

# cap_snapshot_md <file> <label>: renders the capability file as the per-task Markdown snapshot.
cap_snapshot_md() {
  python3 -I -c "$CAP_PY_SNAPSHOT" "$1" "$2"
}

# cap_require_status <file>: prints nothing and returns 0 when the file is valid and fresh for this host;
# otherwise prints the reason (absent, invalid, from another host, expired, tools changed) and returns 1.
cap_require_status() {
  local f="$1" errs meas ttl mep now age fp_file fp_live
  if [ ! -f "$f" ]; then
    echo "absent"
    return 1
  fi
  if ! errs="$(cap_validate "$f" 2>&1)"; then
    echo "invalid (${errs%%$'\n'*})"
    return 1
  fi
  if [ "$(cap_field "$f" host_id)" != "$(cap_host_id)" ]; then
    echo "from another host"
    return 1
  fi
  meas="$(cap_field "$f" measured_utc)"
  ttl="$(cap_field "$f" ttl_seconds)"
  mep="$(h_epoch_from_iso "$meas")" || {
    echo "invalid (measured_utc is not a timestamp)"
    return 1
  }
  now="$(h_epoch_now)"
  age=$((now - mep))
  if [ "$age" -gt "$ttl" ]; then
    echo "expired (age ${age}s, ttl ${ttl}s)"
    return 1
  fi
  fp_file="$(cap_fingerprint_file "$f")"
  fp_live="$(cap_fingerprint_live)"
  if [ "$fp_file" != "$fp_live" ]; then
    echo "stale (the set of installed tools changed)"
    return 1
  fi
  return 0
}
