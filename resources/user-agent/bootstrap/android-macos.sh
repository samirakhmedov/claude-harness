#!/bin/bash
# =============================================================================
# android-macos.sh - set up a macOS agent sandbox for an Android (Gradle) task, then probe it
#
#   sudo resources/user-agent/bootstrap/android-macos.sh --name NAME --task-id TASK_ID --app-dir DIR
#        [--profile FILE]            default: .tasks/TASK_ID/harness/profile.proposed
#        [--src DIR]                 owner directory to import (default: the project root of this script)
#        [--avd-name NAME]           default: NAME-api36
#        [--avd-device ID]           default: pixel_8 if present, else the last pixel_* device
#        [--system-image PKG]        default: system-images;android-36;google_apis;arm64-v8a
#        [--platform PKG]            default: platforms;android-37.0
#        [--build-tools VER]         default: 37.0.0
#        [--gradle VER --gradle-sha256 SHA --wrapper-jar-sha256 SHA]   generate and check the wrapper
#        [--jdk-tag jdk-21.X.Y+Z]    pin a Temurin release (default: the latest JDK 21 release)
#        [--fetch URL DEST]...       download URL to DIR/DEST inside an install window (repeatable)
#        [--audit]                   also run the slow isolation audit after create and at the end
#        [--probes-only]             only re-run the capability probes (step 7)
#
# Runs on the owner's Apple-silicon Mac, from the owner's admin account, in a terminal. Every step
# skips what is already done, so re-running after a failure is safe. The lessons behind each step
# are in resources/user-agent/toolchains/android-macos.md (read it before changing anything here).
#   1. host checks (arm64, Hypervisor.framework, disk) and the profile check
#   2. create the sandbox (interactive consent gate); refuses TOOLS_BREW=openjdk*: it cannot build
#   3. profile.extra.sb rule for Gradle's UDP wildcard bind (shown, then confirmed)
#   4. import the source directory (or report that it is already imported; see `refresh`)
#   5. as the sandboxed agent: Temurin 21, cmdline-tools, the pre-Android-CLI sdkmanager, SDK
#      licences (owner types ACCEPT), packages, Gradle user properties, ~/.zshenv, AVD, accel-check
#   6. app directory: git init, --fetch downloads, Gradle wrapper and ./gradlew --version
#   7. probes: proxy file limit, JVM to proxy (default and IPv4 stack), loopback ports (ephemeral,
#      Kotlin daemon range, emulator pair), ps/pgrep, JVM attach, Maven hosts. Results go to
#      <import>/HOST-CAPABILITIES.json; a missing capability the build cannot work without stops here.
# Agent-side work runs through agent-sandbox.sh's own as_agent_sb (Seatbelt, proxy, pf), loaded with
# its source-only hook. Not automated: Claude authentication, and any live call the task budgets.
# macOS ships bash 3.2: no bash 4 features below.
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
UA_DIR=$(cd "$SCRIPT_DIR/.." && pwd -P)
AS="$UA_DIR/agent-sandbox.sh"
SRC=$(cd "$UA_DIR/../.." && pwd -P)
NAME=""; TASK_ID=""; APP_REL=""; PROFILE=""; AVD_NAME=""; AVD_DEVICE=""; JDK_TAG=""
SYSIMG="system-images;android-36;google_apis;arm64-v8a"; PLATFORM="platforms;android-37.0"; BUILD_TOOLS="37.0.0"
GRADLE_VER=""; GRADLE_SHA=""; WRAPPER_JAR_SHA=""
FETCHES=""                      # one "URL<TAB>DEST" per line
RUN_AUDIT=0; PROBES_ONLY=0
MIN_FREE_GB=15
MIN_PROXY_FILES=576             # 2 x MAX_CONN (256) + 64

die()  { echo "error: $*" >&2; exit 1; }
info() { echo; echo "==> $*"; }
warn() { echo "WARNING: $*" >&2; }
usage() { awk 'NR > 2 && /^# =====/ {exit} NR > 2 {sub(/^# ?/, ""); print}' "$0"; exit "${1:-1}"; }
need() { [ $# -ge 2 ] || usage; }

while [ $# -gt 0 ]; do
  case "$1" in
    --name) need "$@"; NAME=$2; shift 2;;
    --task-id) need "$@"; TASK_ID=$2; shift 2;;
    --app-dir) need "$@"; APP_REL=$2; shift 2;;
    --profile) need "$@"; PROFILE=$2; shift 2;;
    --src) need "$@"; SRC=$(cd "$2" && pwd -P) || die "bad --src"; shift 2;;
    --avd-name) need "$@"; AVD_NAME=$2; shift 2;;
    --avd-device) need "$@"; AVD_DEVICE=$2; shift 2;;
    --system-image) need "$@"; SYSIMG=$2; shift 2;;
    --platform) need "$@"; PLATFORM=$2; shift 2;;
    --build-tools) need "$@"; BUILD_TOOLS=$2; shift 2;;
    --gradle) need "$@"; GRADLE_VER=$2; shift 2;;
    --gradle-sha256) need "$@"; GRADLE_SHA=$2; shift 2;;
    --wrapper-jar-sha256) need "$@"; WRAPPER_JAR_SHA=$2; shift 2;;
    --jdk-tag) need "$@"; JDK_TAG=$2; shift 2;;
    --fetch) [ $# -ge 3 ] || usage
      FETCHES="$FETCHES$2	$3
"; shift 3;;
    --audit) RUN_AUDIT=1; shift;;
    --probes-only) PROBES_ONLY=1; shift;;
    -h|--help) usage 0;;
    *) usage;;
  esac
done

[[ "$NAME" =~ ^[a-z][a-z0-9-]{0,19}$ ]] || die "--name: 1-20 chars a-z, 0-9, '-', starting with a letter"
[[ "$TASK_ID" =~ ^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$ ]] || die "--task-id: <PREFIX>-<NNN>-<slug>"
[[ "$APP_REL" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || die "--app-dir: one directory name under the import root"
[ -n "$AVD_NAME" ] || AVD_NAME="$NAME-api36"
[[ "$AVD_NAME" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || die "bad --avd-name"
[ -z "$AVD_DEVICE" ] || [[ "$AVD_DEVICE" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die "bad --avd-device"
[[ "$SYSIMG" =~ ^system-images\;android-[0-9.]+\;[a-z_]+\;arm64-v8a$ ]] || die "bad --system-image (arm64-v8a only on Apple silicon)"
[[ "$PLATFORM" =~ ^platforms\;android-[0-9.]+$ ]] || die "bad --platform"
[[ "$BUILD_TOOLS" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "bad --build-tools"
[ -z "$JDK_TAG" ] || [[ "$JDK_TAG" =~ ^jdk-21\.[0-9.]+\+[0-9.]+$ ]] || die "bad --jdk-tag (expected e.g. jdk-21.0.9+10)"
if [ -n "$GRADLE_VER" ]; then
  [[ "$GRADLE_VER" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "bad --gradle"
  [[ "$GRADLE_SHA" =~ ^[0-9a-f]{64}$ ]] && [[ "$WRAPPER_JAR_SHA" =~ ^[0-9a-f]{64}$ ]] \
    || die "--gradle needs --gradle-sha256 and --wrapper-jar-sha256 (64 hex chars, from services.gradle.org)"
fi
TAB=$(printf '\t')
while IFS="$TAB" read -r u d; do
  [ -n "$u" ] || continue
  [[ "$u" =~ ^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~%/+-]*$ ]] || die "--fetch URL must be https and URL-encoded: $u"
  case "$d" in ''|/*|..|../*|*/..|*/../*) die "--fetch DEST must be relative to the app dir, without '..': $d";; esac
  [[ "$d" =~ ^[A-Za-z0-9._/-]+$ ]] || die "--fetch DEST has unexpected characters: $d"
done <<EOF
$FETCHES
EOF
[ "$(uname -s)" = Darwin ] || die "macOS only"
[ "$(id -u)" -eq 0 ] || die "run with sudo"
[ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ] || die "run via sudo from your admin account"
[ -t 0 ] && [ -t 1 ] || die "run in an interactive terminal (consent and licence prompts)"
[ -f "$AS" ] || die "missing $AS"
[ -n "$PROFILE" ] || PROFILE="$SRC/.tasks/$TASK_ID/harness/profile.proposed"
[ -f "$PROFILE" ] || die "missing profile $PROFILE"

AGENT_USER="agent-$NAME"
AGENT_HOME="/Users/$AGENT_USER"
STATE="/var/agent-sandbox/$NAME"
IMPORT_BASE="import-$(basename "$SRC" | tr -cd 'A-Za-z0-9._-')"   # same naming as cmd_import
IMPORT_DIR="$AGENT_HOME/workspace/$IMPORT_BASE"
SDK_DIR="$AGENT_HOME/Library/Android/sdk"

# --- agent-side steps --------------------------------------------------------------------
# A static script (no single quotes inside); only "$@" varies: step, import dir, app dir, step args.
AGENT_SH='set -euo pipefail
step=$1; imp="$HOME/workspace/$2"; app="$imp/$3"; shift 3
JH="$HOME/jdk-21/Contents/Home"
export JAVA_HOME="$JH" PATH="$JH/bin:$PATH"
# The JVM opens IPv6 sockets by default and reaches 127.0.0.1 as ::ffff:127.0.0.1, which the sandbox
# refuses ("Operation not permitted"); with the IPv4 stack it reaches the proxy.
export JAVA_TOOL_OPTIONS="-Djava.net.preferIPv4Stack=true"
P="${HTTPS_PROXY##*:}"
SDKM="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
AVDM="$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager"
# cmdline-tools 23 made sdkmanager a shim for the Android CLI, which bypasses the sandbox proxy.
# The pre-23 sdkmanager (step legacy-tools) honours --proxy and takes licence answers on stdin.
if [ -x "$ANDROID_HOME/cmdline-tools/legacy/bin/sdkmanager" ]; then
  SDKM="$ANDROID_HOME/cmdline-tools/legacy/bin/sdkmanager"
  AVDM="$ANDROID_HOME/cmdline-tools/legacy/bin/avdmanager"
fi
sdkm() { "$SDKM" --sdk_root="$ANDROID_HOME" --proxy=http --proxy_host=127.0.0.1 --proxy_port="$P" "$@"; }
case "$step" in
temurin)
  if [ -x "$JH/bin/java" ]; then echo "JDK already at $JH"; exit 0; fi
  rel=https://github.com/adoptium/temurin21-binaries/releases
  tag="${1:-}"
  if [ -z "$tag" ]; then
    tag=$(curl -fsSI "$rel/latest" | tr -d "\r" | sed -n "s|^[Ll]ocation: .*/releases/tag/||p" | tail -1 | sed "s/%2[Bb]/+/g")
  fi
  case "$tag" in jdk-21.*+*) ;; *) echo "unexpected Temurin release tag: ${tag:-<none>}"; exit 1;; esac
  ver=${tag#jdk-}; ver=${ver//+/_}
  asset="OpenJDK21U-jdk_aarch64_mac_hotspot_${ver}.tar.gz"
  url="$rel/download/$(printf "%s" "$tag" | sed "s/+/%2B/g")"
  d="$HOME/tmp/jdk-dl"; rm -rf "$d"; mkdir -p "$d/x"; cd "$d"
  echo "Temurin $tag: $asset"
  curl -fsSL -o "$asset" "$url/$asset"
  curl -fsSL -o "$asset.sha256.txt" "$url/$asset.sha256.txt"
  shasum -a 256 -c "$asset.sha256.txt"
  tar -xzf "$asset" -C x
  top=$(ls x)
  [ -x "x/$top/Contents/Home/bin/java" ] || { echo "unexpected tarball layout: $top"; exit 1; }
  rm -rf "$HOME/jdk-21"; mv "x/$top" "$HOME/jdk-21"; cd "$HOME"; rm -rf "$d"
  "$JH/bin/java" -version 2>&1;;
jdk)
  [ -x "$JH/bin/java" ] || { echo "no JDK at $JH (step temurin installs it)"; exit 1; }
  java -version 2>&1
  t0=$(date +%s); java -XshowSettings:properties -version >/dev/null 2>&1
  echo "java start-up: $(( $(date +%s) - t0 )) s (a multi-second stall points at STRICT_DNS)";;
cmdline-tools)
  if [ -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then echo "cmdline-tools already installed"; exit 0; fi
  d="$HOME/tmp/sdk-dl"; rm -rf "$d"; mkdir -p "$d" "$ANDROID_HOME/cmdline-tools"
  curl -fsSL -o "$d/clt.zip" https://dl.google.com/android/repository/commandlinetools-mac_arm64-16111833_latest.zip
  echo "ad03dc49bfacfd52c110b14104ea548b8a07e830  $d/clt.zip" | shasum -a 1 -c -
  unzip -q "$d/clt.zip" -d "$d"
  mv "$d/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
  rm -rf "$d";;
legacy-tools)
  L="$ANDROID_HOME/cmdline-tools/legacy"
  if [ -x "$L/bin/sdkmanager" ]; then echo "pre-Android-CLI sdkmanager present at $L"; exit 0; fi
  d="$HOME/tmp/clt-legacy"; rm -rf "$d"; mkdir -p "$d"; cd "$d"
  curl -fsSL -o repo.xml https://dl.google.com/android/repository/repository2-3.xml
  set -- $(/usr/bin/python3 -I - repo.xml <<"PY"
import sys
import xml.etree.ElementTree as ET
def name(e): return e.tag.split("}")[-1]
def kid(e, n):
    for c in e:
        if name(c) == n:
            return c
    return None
best = None
for p in ET.parse(sys.argv[1]).getroot().iter():
    if name(p) != "remotePackage" or not p.get("path", "").startswith("cmdline-tools;"):
        continue
    ch = kid(p, "channelRef")
    if ch is not None and ch.get("ref") != "channel-0":
        continue
    r = kid(p, "revision")
    major = int(kid(r, "major").text)
    minor = int(kid(r, "minor").text) if kid(r, "minor") is not None else 0
    if major >= 23:
        continue
    for a in p.iter():
        if name(a) != "archive":
            continue
        os_ = kid(a, "host-os")
        arch = kid(a, "host-arch")
        if os_ is None or os_.text != "macosx" or (arch is not None and arch.text not in ("aarch64", "arm64")):
            continue
        c = kid(a, "complete")
        cand = ((major, minor), kid(c, "url").text, kid(c, "checksum").text)
        if best is None or cand[0] > best[0]:
            best = cand
if best is None:
    sys.exit("no stable pre-23 cmdline-tools archive for macOS in the SDK index")
print(best[1], best[2], "%d.%d" % best[0])
PY
)
  [ $# -eq 3 ] || { echo "could not read the SDK index"; exit 1; }
  echo "cmdline-tools $3 (pre-Android-CLI sdkmanager): $1"
  curl -fsSL -o clt.zip "https://dl.google.com/android/repository/$1"
  echo "$2  clt.zip" | shasum -a 1 -c -
  unzip -q clt.zip
  [ -x cmdline-tools/bin/sdkmanager ] || { echo "unexpected archive layout"; exit 1; }
  mkdir -p "$ANDROID_HOME/cmdline-tools"; mv cmdline-tools "$L"; cd "$HOME"; rm -rf "$d";;
licences-show)
  { yes n 2>/dev/null || true; } | sdkm --licenses || true;;
licences-accept)
  out=$({ yes 2>/dev/null || true; } | sdkm --licenses 2>&1) || true
  printf "%s\n" "$out" | tail -5
  [ -s "$ANDROID_HOME/licenses/android-sdk-license" ] || printf "%s" "$out" | grep -q "no longer needed";;
packages)
  # $1 platform, $2 build-tools version, $3 system image
  export JAVA_TOOL_OPTIONS="$JAVA_TOOL_OPTIONS -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=$P -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=$P -Dhttp.nonProxyHosts=localhost|127.0.0.1"
  { yes 2>/dev/null || true; } | sdkm "platform-tools" "$1" "build-tools;$2" "emulator" "$3"
  missing=""
  img=$(printf "%s" "$3" | tr ";" "/")
  for d in platform-tools/adb emulator/emulator "build-tools/$2" "$img"; do
    [ -e "$ANDROID_HOME/$d" ] || missing="$missing $d"
  done
  ls -d "$ANDROID_HOME"/platforms/* >/dev/null 2>&1 || missing="$missing platforms/*"
  [ -z "$missing" ] || { echo "packages missing after install:$missing"; exit 1; }
  echo "SDK packages present";;
gradle-props)
  mkdir -p "$HOME/.gradle"; f="$HOME/.gradle/gradle.properties"
  want="systemProp.http.proxyHost=127.0.0.1
systemProp.http.proxyPort=$P
systemProp.https.proxyHost=127.0.0.1
systemProp.https.proxyPort=$P
systemProp.http.nonProxyHosts=localhost|127.0.0.1
systemProp.java.net.preferIPv4Stack=true
kotlin.compiler.execution.strategy=in-process"
  if [ -s "$f" ] && [ "$(cat "$f")" = "$want" ]; then echo "gradle.properties already set"; exit 0; fi
  if [ -s "$f" ]; then cp "$f" "$f.bak"; fi
  printf "%s\n" "$want" > "$f"
  echo "wrote $f (proxy port $P, IPv4 stack, in-process Kotlin compiler)";;
shell-env)
  f="$HOME/.zshenv"; touch "$f"
  if grep -q "^# >>> agent toolchain" "$f"; then echo "$f already sets the toolchain"; exit 0; fi
  { echo "# >>> agent toolchain (resources/user-agent/bootstrap/android-macos.sh)"
    echo "export JAVA_HOME=\"\$HOME/jdk-21/Contents/Home\""
    echo "export JAVA_TOOL_OPTIONS=\"-Djava.net.preferIPv4Stack=true\"   # sandbox refuses IPv6-mapped loopback"
    echo "export PATH=\"\$JAVA_HOME/bin:\$ANDROID_HOME/cmdline-tools/legacy/bin:\$ANDROID_HOME/platform-tools:\$ANDROID_HOME/emulator:\$PATH\""
    echo "# <<< agent toolchain"; } >> "$f"
  echo "wrote JAVA_HOME, JAVA_TOOL_OPTIONS and Android tool paths to $f";;
avd)
  # $1 AVD name, $2 system image, $3 device id (optional)
  if "$AVDM" list avd -c 2>/dev/null | grep -qxF "$1"; then echo "AVD $1 exists"; exit 0; fi
  ids=$("$AVDM" list device -c)
  dev="${3:-}"
  if [ -z "$dev" ]; then
    if printf "%s\n" "$ids" | grep -qx pixel_8; then dev=pixel_8; else dev=$(printf "%s\n" "$ids" | grep "^pixel_" | tail -1 || true); fi
  fi
  if [ -z "$dev" ] || ! printf "%s\n" "$ids" | grep -qxF "$dev"; then
    echo "device id not found: ${dev:-<none>}; available:"; printf "%s\n" "$ids"; exit 1
  fi
  echo no | "$AVDM" create avd -n "$1" -k "$2" -d "$dev" --force
  echo "AVD $1 created on device $dev";;
accel)
  "$ANDROID_HOME/emulator/emulator" -accel-check;;
repo)
  mkdir -p "$app"; cd "$app"
  if [ -d .git ]; then echo "git repository already at $app"; else git init -q && echo "git initialised in $app"; fi;;
fetch)
  # $1 URL, $2 destination relative to the app dir
  dst="$app/$2"
  if [ -s "$dst" ]; then echo "already present: $2"; exit 0; fi
  mkdir -p "$(dirname "$dst")"
  curl -fsSL -o "$dst.part" "$1"
  mv "$dst.part" "$dst"
  echo "fetched $2 ($(wc -c < "$dst" | tr -d " ") bytes)";;
wrapper)
  # $1 Gradle version, $2 distribution sha256, $3 wrapper-jar sha256
  mkdir -p "$app"; cd "$app"
  if [ -x ./gradlew ] && [ -s gradle/wrapper/gradle-wrapper.jar ]; then
    echo "wrapper already present"
  else
    g="$HOME/tmp/gradle-$1"
    if [ ! -x "$g/bin/gradle" ]; then
      z="$HOME/tmp/gradle-$1-bin.zip"
      curl -fsSL -o "$z" "https://services.gradle.org/distributions/gradle-$1-bin.zip"
      echo "$2  $z" | shasum -a 256 -c -
      unzip -q "$z" -d "$HOME/tmp"; rm -f "$z"
    fi
    s="$HOME/tmp/wrapper-gen"; rm -rf "$s"; mkdir -p "$s"; : > "$s/settings.gradle.kts"
    (cd "$s" && "$g/bin/gradle" --no-daemon -q wrapper --gradle-version "$1" \
      --distribution-type bin --gradle-distribution-sha256-sum "$2")
    echo "$3  $s/gradle/wrapper/gradle-wrapper.jar" | shasum -a 256 -c -
    mkdir -p gradle/wrapper
    cp "$s/gradlew" "$s/gradlew.bat" .
    cp "$s/gradle/wrapper/gradle-wrapper.jar" "$s/gradle/wrapper/gradle-wrapper.properties" gradle/wrapper/
    chmod +x gradlew; rm -rf "$s"
    echo "wrapper written to $app"
  fi
  ./gradlew --version;;
probes)
  out="$imp/HOST-CAPABILITIES.json"; pd="$HOME/tmp/probes"; rm -rf "$pd"; mkdir -p "$pd"
  cat > "$pd/Fetch.java" <<"JAVA"
import java.io.InputStream;
import java.net.URI;
import java.net.URLConnection;
public class Fetch {
  public static void main(String[] a) throws Exception {
    URLConnection c = URI.create(a[0]).toURL().openConnection();
    c.setConnectTimeout(15000); c.setReadTimeout(15000);
    try (InputStream in = c.getInputStream()) { in.readAllBytes(); }
  }
}
JAVA
  cat > "$pd/Sleep.java" <<"JAVA"
public class Sleep { public static void main(String[] a) throws Exception { Thread.sleep(60000); } }
JAVA
  u=https://dl.google.com/android/repository/repository2-3.xml
  props="-Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=$P"
  v6=false; v4=false; ps_ok=false; pgrep_ok=false; attach=false
  if JAVA_TOOL_OPTIONS= java $props "$pd/Fetch.java" "$u" >/dev/null 2>&1; then v6=true; fi
  if JAVA_TOOL_OPTIONS= java -Djava.net.preferIPv4Stack=true $props "$pd/Fetch.java" "$u" >/dev/null 2>&1; then v4=true; fi
  if ps -p $$ -o pid= >/dev/null 2>&1; then ps_ok=true; fi
  rc=0; pgrep -x no-such-process-name >/dev/null 2>&1 || rc=$?
  if [ "$rc" -le 1 ]; then pgrep_ok=true; fi
  java "$pd/Sleep.java" >/dev/null 2>&1 &
  jp=$!
  sleep 5
  if "$JH/bin/jcmd" "$jp" VM.version >/dev/null 2>&1; then attach=true; fi
  kill "$jp" 2>/dev/null || true
  central=$(curl -sS -o /dev/null -w "%{http_code}" https://repo.maven.apache.org/maven2/org/robolectric/android-all/maven-metadata.xml 2>/dev/null || true)
  repo1=$(curl -sS -o /dev/null -w "%{http_code}" https://repo1.maven.org/maven2/ 2>/dev/null || true)
  /usr/bin/python3 -I - "$out" "${AGENT_EMULATOR_PORT:-0}" "$v6" "$v4" "$ps_ok" "$pgrep_ok" "$attach" "$central" "$repo1" <<"PY"
import json, socket, sys, time
out, emu = sys.argv[1], int(sys.argv[2]) if sys.argv[2].isdigit() else 0
def probe(port):
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", port)); s.listen(1); bound = s.getsockname()[1]
    except OSError as e:
        s.close()
        return {"port": port, "listen": False, "connect": False, "error": str(e)}
    c = socket.socket(); c.settimeout(3)
    try:
        c.connect(("127.0.0.1", bound)); ok, err = True, ""
    except OSError as e:
        ok, err = False, str(e) or e.__class__.__name__
    finally:
        c.close(); s.close()
    return {"port": bound, "listen": True, "connect": ok, "error": err}
b = lambda x: x == "true"
loop = {"ephemeral": probe(0), "kotlin_daemon_17001": probe(17001)}
if emu:
    loop["emulator_console"] = probe(emu); loop["emulator_adb"] = probe(emu + 1)
caps = {
    "measured_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    "by": "resources/user-agent/bootstrap/android-macos.sh probes",
    "jvm_proxy_default_stack": b(sys.argv[3]),
    "jvm_proxy_ipv4_stack": b(sys.argv[4]),
    "ps": b(sys.argv[5]),
    "pgrep": b(sys.argv[6]),
    "jvm_attach": b(sys.argv[7]),
    "http_repo_maven_apache_org": sys.argv[8],
    "http_repo1_maven_org": sys.argv[9],
    "loopback": loop,
    "kotlin_daemon_usable": loop["kotlin_daemon_17001"]["connect"],
}
caps["required_ok"] = caps["jvm_proxy_ipv4_stack"] and loop["ephemeral"]["connect"]
with open(out, "w") as f:
    json.dump(caps, f, indent=2)
print(json.dumps(caps, indent=2))
sys.exit(0 if caps["required_ok"] else 3)
PY
  rm -rf "$pd";;
*) echo "unknown step $step"; exit 2;;
esac'

# agent_step [--window] STEP [ARG...]: one AGENT_SH step as the sandboxed agent, through
# agent-sandbox.sh's own functions (prepare_agent, as_agent_sb, with_install_window, sanitize).
agent_step() {
  local window=0
  if [ "$1" = --window ]; then window=1; shift; fi
  (
    AGENT_SANDBOX_SOURCE_ONLY=1
    # shellcheck disable=SC1090
    . "$AS"
    unset AGENT_SANDBOX_SOURCE_ONLY
    require_root; set_vars "$NAME"; need_user; find_tmux
    if has_session claude; then die "Claude is running in $NAME - stop it first: sudo $AS stop $NAME"; fi
    prepare_agent
    run_step() {
      local st=$1; shift
      as_agent_sb /bin/bash -c "$AGENT_SH" _ "$st" "$IMPORT_BASE" "$APP_REL" ${1+"$@"} 2>&1 | sanitize
    }
    plog="$STATE/var/proxy.log"
    before=$( { [ -f "$plog" ] && wc -l < "$plog"; } || echo 0)
    rc=0
    if [ "$window" = 1 ]; then with_install_window run_step "$@" || rc=$?; else run_step "$@" || rc=$?; fi
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 130 ] && [ -f "$plog" ]; then   # 130: Ctrl+C, no diagnostics
      echo "--- proxy log during step '$1' (last 25 lines; none = traffic never reached the proxy):"
      tail -n +"$((before + 1))" "$plog" | grep -v ' example\.com:\| SNI mismatch: .example\.com' | sanitize | tail -25 || true
    fi
    exit "$rc"
  )
}

confirm() {   # confirm WORD PROMPT
  local a
  read -r -p "$2 Type $1 to continue: " a || a=""
  [ "$a" = "$1" ] || die "not confirmed"
}

run_probes() {
  info "7/7 capability probes (written to ~/workspace/$IMPORT_BASE/HOST-CAPABILITIES.json)"
  local prc=0 lim
  # agent_step starts (and, after an agent-sandbox.sh update, reloads) the proxy first.
  agent_step probes || prc=$?
  [ "$prc" -ne 130 ] || die "interrupted"
  lim=$(grep ' START ' "$STATE/var/proxy.log" 2>/dev/null | tail -1 | sed -n 's/.*open files limit \([0-9][0-9]*\).*/\1/p')
  [ -n "$lim" ] || die "the proxy does not report its file limit: agent-sandbox.sh is older than the descriptor fix"
  [ "$lim" -ge "$MIN_PROXY_FILES" ] || die "proxy open-files limit is $lim (< $MIN_PROXY_FILES): parallel builds will exhaust it"
  echo "proxy open files limit: $lim"
  [ "$prc" -eq 0 ] || die "a required capability is missing (required_ok in HOST-CAPABILITIES.json): the JVM must reach the proxy over IPv4 and loopback must work on an ephemeral port"
}

if [ "$PROBES_ONLY" = 1 ]; then run_probes; exit 0; fi

# --- 1. host checks --------------------------------------------------------------------
info "1/7 host checks and profile check"
[ "$(uname -m)" = arm64 ] || die "this kit pins Apple-silicon packages; uname -m is $(uname -m)"
[ "$(sysctl -n kern.hv_support 2>/dev/null || echo 0)" = 1 ] || die "Hypervisor.framework not supported (kern.hv_support != 1)"
free_kb=$(df -k /Users | awk 'NR == 2 {print $4}')
echo "free on /Users: $((free_kb / 1048576)) GB; RAM: $(( $(sysctl -n hw.memsize) / 1073741824 )) GB"
[ "$free_kb" -ge $((MIN_FREE_GB * 1048576)) ] || die "need at least $MIN_FREE_GB GB free (SDK downloads, unpacked SDK, Gradle caches)"
bash "$UA_DIR/tests/profile-check.sh" "$PROFILE"

# --- 2. create ---------------------------------------------------------------------------
info "2/7 sandbox $NAME"
if dscl . -read "/Users/$AGENT_USER" UniqueID >/dev/null 2>&1; then
  echo "user $AGENT_USER exists; skipping create"
else
  if grep -Eq '^TOOLS_BREW=.*openjdk' "$PROFILE"; then
    die "the profile asks for Homebrew openjdk: it cannot build in the agent's non-default prefix; drop it (step 5 installs Temurin)"
  fi
  echo "Review the profile first:"; sed 's/^/    /' "$PROFILE"
  /bin/bash "$AS" create "$NAME" --profile "$PROFILE"
fi
if [ "$RUN_AUDIT" = 1 ]; then
  /bin/bash "$AS" audit "$NAME" || warn "audit reported failures (see above); continuing"
else
  echo "isolation audit skipped (create runs it once; pass --audit to run it again)"
fi

# --- 3. profile.extra.sb -------------------------------------------------------------------
info "3/7 Seatbelt rule for Gradle's file-lock UDP bind"
EXTRA_SB=';; Gradle binds a UDP socket on the wildcard address for its file-lock communicator
;; (DefaultFileLockCommunicator: new DatagramSocket(0, wildcard)). pf still drops all UDP from the
;; agent, so this only lets the bind succeed; lock-release pings between two Gradle processes time out.
(allow network-bind (local udp "*:*"))'
if [ -f "$STATE/profile.extra.sb" ] && grep -qF '(allow network-bind (local udp "*:*"))' "$STATE/profile.extra.sb"; then
  echo "rule already installed"
else
  [ ! -e "$STATE/profile.extra.sb" ] || { echo "current $STATE/profile.extra.sb:"; sed 's/^/    /' "$STATE/profile.extra.sb"; }
  echo "proposed $STATE/profile.extra.sb:"; printf '%s\n' "$EXTRA_SB" | sed 's/^/    /'
  confirm yes "This widens the Seatbelt profile by one rule."
  if [ -e "$STATE/profile.extra.sb" ]; then cp -p "$STATE/profile.extra.sb" "$STATE/profile.extra.sb.bak"; fi
  printf '%s\n' "$EXTRA_SB" > "$STATE/profile.extra.sb.new"
  chown root:wheel "$STATE/profile.extra.sb.new"; chmod 644 "$STATE/profile.extra.sb.new"
  mv -f "$STATE/profile.extra.sb.new" "$STATE/profile.extra.sb"
fi
if ! /bin/bash "$AS" lock "$NAME"; then
  mv -f "$STATE/profile.extra.sb" "$STATE/profile.extra.sb.rejected"
  /bin/bash "$AS" lock "$NAME" || true
  die "Seatbelt profile did not compile with the rule; moved it to $STATE/profile.extra.sb.rejected"
fi

# --- 4. import ---------------------------------------------------------------------------
info "4/7 import $SRC -> $IMPORT_DIR"
if [ -e "$IMPORT_DIR" ]; then
  echo "already imported. To bring owner-side changes in: sudo $AS refresh $NAME $SRC <PATH...>"
else
  /bin/bash "$AS" import "$NAME" "$SRC"
fi
[ -d "$IMPORT_DIR/.tasks/$TASK_ID" ] || die "the import has no .tasks/$TASK_ID"

# --- 5. Android toolchain as the agent -------------------------------------------------------
info "5/7 JDK 21 (Eclipse Temurin tarball)"
agent_step temurin "$JDK_TAG" || die "Temurin download or checksum failed"
agent_step jdk || die "JDK check failed"
info "5/7 cmdline-tools and the pre-Android-CLI sdkmanager"
agent_step cmdline-tools || die "cmdline-tools install failed"
agent_step legacy-tools || die "legacy cmdline-tools install failed"
LIC_MARK="$STATE/sdk-licences-accepted"   # owner decision record (root-owned)
if [ -s "$SDK_DIR/licenses/android-sdk-license" ] || [ -s "$LIC_MARK" ]; then
  echo "SDK licences already accepted"
else
  info "5/7 Android SDK licences (also at https://developer.android.com/studio/terms); nothing is accepted yet"
  agent_step licences-show || true
  confirm ACCEPT "Accept all Android SDK licences shown above (or prompted during the package install) for $AGENT_USER."
  agent_step licences-accept || die "licence acceptance failed"
  echo "accepted by $SUDO_USER on $(date '+%Y-%m-%d %H:%M:%S')" > "$LIC_MARK"
  chown root:wheel "$LIC_MARK"; chmod 644 "$LIC_MARK"
fi
info "5/7 SDK packages (a system image alone is about 1.9 GB; let it run)"
prc=0
agent_step packages "$PLATFORM" "$BUILD_TOOLS" "$SYSIMG" || prc=$?
[ "$prc" -ne 130 ] || die "interrupted (Ctrl+C); re-run to continue, finished packages are kept"
[ "$prc" -eq 0 ] || die "sdkmanager packages failed; step 7 (--probes-only) shows whether the JVM reaches the proxy"
info "5/7 Gradle user properties and ~/.zshenv (agent home, never in the repository)"
agent_step gradle-props || die "gradle.properties failed"
agent_step shell-env || die "~/.zshenv failed"
info "5/7 AVD $AVD_NAME and emulator acceleration"
agent_step avd "$AVD_NAME" "$SYSIMG" "$AVD_DEVICE" || die "AVD creation failed (pick an id with --avd-device)"
agent_step accel || warn "emulator -accel-check failed: emulator-based checks will be DEFERRED"

# --- 6. app directory ------------------------------------------------------------------------
info "6/7 app directory ~/workspace/$IMPORT_BASE/$APP_REL"
agent_step repo || die "git init failed"
while IFS="$TAB" read -r u d; do
  [ -n "$u" ] || continue
  agent_step --window fetch "$u" "$d" </dev/null || die "download failed: $u"
done <<EOF
$FETCHES
EOF
if [ -n "$GRADLE_VER" ]; then
  agent_step wrapper "$GRADLE_VER" "$GRADLE_SHA" "$WRAPPER_JAR_SHA" \
    || die "wrapper or ./gradlew --version failed (see toolchains/android-macos.md, 'Gradle IPC')"
else
  echo "no --gradle given: wrapper step skipped"
fi

# --- 7. probes -------------------------------------------------------------------------------
run_probes
if [ "$RUN_AUDIT" = 1 ]; then /bin/bash "$AS" audit "$NAME" || warn "audit reported failures (see above)"; fi

cat <<EOF

Setup done for $AGENT_USER.
  workspace (PROJECT_ROOT)   $IMPORT_DIR
  app repository (APP_ROOT)  $IMPORT_DIR/$APP_REL
  host capabilities          $IMPORT_DIR/HOST-CAPABILITIES.json (flows read it at Step 0)
  Android SDK / AVD          $SDK_DIR / $AVD_NAME

Next:
1. Once: sudo $AS shell $NAME, then 'claude setup-token'; from a second terminal: sudo $AS token $NAME
2. sudo $AS run $NAME     (starts Claude in the import that holds .claude/agents; watch: sudo $AS watch $NAME)
   then in Claude:  /flow-<stage> $TASK_ID
3. After the first full build:  sudo grep -E ' (DENY|FAIL) ' $STATE/var/proxy.log | tail
EOF
