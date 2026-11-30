#!/usr/bin/env bash
# adb-connect.sh [--host HOST] [--port PORT]: connect the VM-local adb server to the host emulator
# (option B of toolchains/android-linux-sbx.md). The adb connect exit code is not trusted; success is
# decided only by `adb -s HOST:PORT get-state` printing "device".
# Exit: 0 device online (prints the serial), 1 no device, 2 bad arguments, 3 adb not installed.
# Part of the Android pack for the sbx profile: the default host name is the sbx host alias.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
plugin_root="$(cd "$here/../../.." && pwd -P)"
# shellcheck source=plugins/harness/lib/portable.sh
. "$plugin_root/lib/portable.sh"

host="host.docker.internal"
port="5555"

usage() {
  echo "usage: adb-connect.sh [--host HOST] [--port PORT]" >&2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --host)
      [ $# -ge 2 ] || { usage; exit 2; }
      host="$2"
      shift 2
      ;;
    --port)
      [ $# -ge 2 ] || { usage; exit 2; }
      port="$2"
      shift 2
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

if ! [[ "$port" =~ ^[0-9]+$ ]]; then
  echo "adb-connect: --port must be numeric" >&2
  exit 2
fi

if ! command -v adb >/dev/null 2>&1; then
  echo "DEFERRED (tool-absent:adb): command -v adb"
  exit 3
fi

lock="$plugin_root/bin/harness-lock"
target="$host:$port"

# Every adb call is bounded to 20 seconds and, when harness-lock exists, runs under the shared "adb" lock.
adb_bounded() {
  if [ -f "$lock" ]; then
    h_timeout 20 bash "$lock" adb -- adb "$@"
  else
    h_timeout 20 adb "$@"
  fi
}

# The connect exit code is ignored on purpose (a denied port can exit 0 and leave an offline device).
adb_bounded connect "$target" >/dev/null 2>&1 || true
state=$(adb_bounded -s "$target" get-state 2>/dev/null || true)

if [ "$state" = "device" ]; then
  echo "$target"
  exit 0
fi

echo "adb-connect: no online device at $target (get-state: ${state:-none})" >&2
echo "fallback A (host adb server): adb -H $host -P 5037 devices" >&2
echo "owner command (host): sbx policy allow network localhost:$port" >&2
exit 1
