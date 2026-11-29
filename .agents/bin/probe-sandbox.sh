#!/usr/bin/env bash
# probe-sandbox.sh [--out FILE] [--offline] [--x86-docker]
# Measures the sbx VM capabilities read-only and writes HOST-CAPABILITIES.json (keys in
# resources/user-agent/toolchains/android-macos.md, "Capabilities file", plus the keys added for sbx).
# Default --out is $PROJECT_ROOT/HOST-CAPABILITIES.json (the file execute-task Step 0.3 reads).
#   --offline     runs no curl and no docker; network keys are recorded as not-measured.
#   --x86-docker  opt-in: one bounded `docker run --platform linux/amd64` to measure x86_64 execution.
# Network probes make one attempt each (curl -m 10 or one bounded JVM request) and never retry.
# Exit: 0 written, 2 bad arguments.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "$script_dir/../.." && pwd)}"
out="$PROJECT_ROOT/HOST-CAPABILITIES.json"
offline=0
x86_docker=0

usage() {
  echo "usage: probe-sandbox.sh [--out FILE] [--offline] [--x86-docker]" >&2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --out)
      [ $# -ge 2 ] || { usage; exit 2; }
      out="$2"
      shift 2
      ;;
    --offline)
      offline=1
      shift
      ;;
    --x86-docker)
      x86_docker=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

if [ "$offline" = 1 ] && [ "$x86_docker" = 1 ]; then
  echo "probe-sandbox: --offline and --x86-docker are mutually exclusive" >&2
  exit 2
fi

have() {
  command -v "$1" >/dev/null 2>&1
}

# Maps an HTTP status code to reachable, blocked (403 from the sandbox proxy) or unreachable.
classify() {
  case "$1" in
    000|"") echo unreachable ;;
    403) echo blocked ;;
    [1-9][0-9][0-9]) echo reachable ;;
    *) echo unreachable ;;
  esac
}

# Loopback-only TCP connect test with a 2 second bound; nothing leaves the VM.
tcp_loopback() {
  if timeout 2 bash -c "exec 3<>/dev/tcp/127.0.0.1/$1" 2>/dev/null; then
    echo reachable
  else
    echo unreachable
  fi
}

measured_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
arch=$(uname -m 2>/dev/null || echo unknown)
pagesize=$(getconf PAGESIZE 2>/dev/null || echo unknown)

if [ -c /dev/kvm ]; then kvm=present; else kvm=absent; fi

binfmt=absent
if [ -d /proc/sys/fs/binfmt_misc ]; then
  binfmt_entries=$(find /proc/sys/fs/binfmt_misc -mindepth 1 -maxdepth 1 -type f \
    ! -name register ! -name status 2>/dev/null | wc -l | tr -d ' ' || true)
  if [ "${binfmt_entries:-0}" -gt 0 ]; then binfmt="present:$binfmt_entries"; fi
fi

ps_state=absent
if have ps; then
  if ps -e >/dev/null 2>&1; then ps_state=ok; else ps_state=fail; fi
fi

pgrep_state=absent
if have pgrep; then
  # pgrep exits 0 (match) or 1 (no match); anything else means the tool itself does not work.
  rc=0
  pgrep -f . >/dev/null 2>&1 || rc=$?
  if [ "$rc" -le 1 ]; then pgrep_state=ok; else pgrep_state=fail; fi
fi

adb_state=absent
if have adb; then adb_state=present; fi

java_state=absent
if have java; then java_state=present; fi

aapt2=absent
if have dpkg; then
  aapt2=$(dpkg -L aapt android-sdk-build-tools 2>/dev/null | grep '/aapt2$' | paste -sd, - || true)
  if [ -z "$aapt2" ]; then aapt2=not-found; fi
fi

jvm_attach=absent
if have jcmd; then
  if timeout 20 jcmd -l >/dev/null 2>&1; then jvm_attach=available; else jvm_attach=unavailable; fi
fi

required_ok=false
if have jq && have java && have python3; then required_ok=true; fi

# Loopback keys. The ephemeral check listens, connects and accepts on 127.0.0.1 port 0.
loop_ephemeral=absent
if have python3; then
  loop_ephemeral=$(python3 -I -c '
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(1)
c = socket.create_connection(s.getsockname(), timeout=2)
a, _ = s.accept()
c.close()
a.close()
s.close()
print("reachable")
' 2>/dev/null || echo unreachable)
fi
loop_kotlin_17001=$(tcp_loopback 17001)
loop_emulator_console=$(tcp_loopback 5554)
loop_emulator_adb=$(tcp_loopback 5555)

host_docker_internal=not-measured
if [ "$offline" = 0 ] && have getent; then
  host_docker_internal=$(timeout 5 getent hosts host.docker.internal 2>/dev/null | awk 'NR==1 {print $1}' || true)
  if [ -z "$host_docker_internal" ]; then host_docker_internal=unresolved; fi
fi

jvm_probe_source='import java.net.HttpURLConnection;
import java.net.URI;

public class Probe {
    public static void main(String[] args) throws Exception {
        HttpURLConnection c = (HttpURLConnection) URI.create(args[0]).toURL().openConnection();
        c.setConnectTimeout(10000);
        c.setReadTimeout(10000);
        c.setInstanceFollowRedirects(false);
        System.out.println(c.getResponseCode());
    }
}
'

# One JVM request through the default JVM proxy settings. $1 = ipv4|default, $2 = URL.
jvm_probe() {
  if ! have java; then
    echo absent
    return 0
  fi
  local dir code
  local -a flags=()
  dir=$(mktemp -d "${TMPDIR:-/tmp}/probe-jvm.XXXXXX")
  printf '%s' "$jvm_probe_source" > "$dir/Probe.java"
  if [ "$1" = ipv4 ]; then flags=(-Djava.net.preferIPv4Stack=true); fi
  code=$(timeout 40 java "${flags[@]}" "$dir/Probe.java" "$2" 2>/dev/null || true)
  rm -f "$dir/Probe.java"
  rmdir "$dir" 2>/dev/null || true
  classify "$code"
}

# One curl request, no retry. $1 = URL.
http_probe() {
  if ! have curl; then
    echo absent
    return 0
  fi
  local code
  code=$(curl -m 10 -s -o /dev/null -w '%{http_code}' "$1" 2>/dev/null || true)
  classify "$code"
}

jvm_proxy_ipv4_stack=not-measured
jvm_proxy_default_stack=not-measured
http_repo_maven_apache_org=not-measured
http_repo1_maven_org=not-measured
x86_exec=not-measured

if [ "$offline" = 0 ]; then
  jvm_proxy_ipv4_stack=$(jvm_probe ipv4 "https://repo.maven.apache.org/maven2/")
  jvm_proxy_default_stack=$(jvm_probe default "https://repo.maven.apache.org/maven2/")
  http_repo_maven_apache_org=$(http_probe "https://repo.maven.apache.org/maven2/")
  http_repo1_maven_org=$(http_probe "https://repo1.maven.org/maven2/")
fi

if [ "$x86_docker" = 1 ]; then
  if have docker; then
    x86_exec=$(timeout 300 docker run --rm --platform linux/amd64 alpine uname -m 2>/dev/null || true)
    if [ -z "$x86_exec" ]; then x86_exec=failed; fi
  else
    x86_exec=absent
  fi
fi

mkdir -p "$(dirname "$out")"

MEASURED_UTC="$measured_utc" REQUIRED_OK="$required_ok" ARCH="$arch" PAGESIZE="$pagesize" \
KVM="$kvm" BINFMT="$binfmt" X86_EXEC="$x86_exec" ADB="$adb_state" AAPT2="$aapt2" JAVA="$java_state" \
HOST_DOCKER_INTERNAL="$host_docker_internal" JVM_ATTACH="$jvm_attach" PS="$ps_state" PGREP="$pgrep_state" \
JVM_PROXY_IPV4="$jvm_proxy_ipv4_stack" JVM_PROXY_DEFAULT="$jvm_proxy_default_stack" \
HTTP_REPO_APACHE="$http_repo_maven_apache_org" HTTP_REPO1="$http_repo1_maven_org" \
LOOP_EPHEMERAL="$loop_ephemeral" LOOP_KOTLIN_17001="$loop_kotlin_17001" \
LOOP_EMULATOR_CONSOLE="$loop_emulator_console" LOOP_EMULATOR_ADB="$loop_emulator_adb" \
OUT_PATH="$out" \
python3 -I - <<'PY'
import json
import os

e = os.environ
doc = {
    "measured_utc": e["MEASURED_UTC"],
    "required_ok": e["REQUIRED_OK"] == "true",
    "arch": e["ARCH"],
    "pagesize": e["PAGESIZE"],
    "kvm": e["KVM"],
    "binfmt": e["BINFMT"],
    "x86_exec": e["X86_EXEC"],
    "adb": e["ADB"],
    "aapt2": e["AAPT2"],
    "java": e["JAVA"],
    "host_docker_internal": e["HOST_DOCKER_INTERNAL"],
    "jvm_attach": e["JVM_ATTACH"],
    "ps": e["PS"],
    "pgrep": e["PGREP"],
    "jvm_proxy_ipv4_stack": e["JVM_PROXY_IPV4"],
    "jvm_proxy_default_stack": e["JVM_PROXY_DEFAULT"],
    "http_repo_maven_apache_org": e["HTTP_REPO_APACHE"],
    "http_repo1_maven_org": e["HTTP_REPO1"],
    "loopback": {
        "ephemeral": e["LOOP_EPHEMERAL"],
        "kotlin_daemon_17001": e["LOOP_KOTLIN_17001"],
        "kotlin_daemon_usable": "not-measured",
        "emulator_console": e["LOOP_EMULATOR_CONSOLE"],
        "emulator_adb": e["LOOP_EMULATOR_ADB"],
    },
}
out = e["OUT_PATH"]
tmp = out + ".tmp"
with open(tmp, "w", encoding="utf-8") as handle:
    json.dump(doc, handle, indent=2)
    handle.write("\n")
os.replace(tmp, out)
PY

echo "probe-sandbox: wrote $out (offline=$offline, x86-docker=$x86_docker)"
