#!/usr/bin/env bash
# Owner-run on the macOS host: prints the headless Android emulator command and
# the matching network-policy line for the adb port. Without --print-only it
# starts the emulator. This script never calls sbx; the owner runs the printed
# sbx line by hand after reviewing it.
set -euo pipefail

usage() {
  echo "usage: android-emulator-host.sh <avd> [--port EVEN_PORT] [--print-only]" >&2
}

avd=""
port=5554
print_only=0

while [ $# -gt 0 ]; do
  case "$1" in
    --port)
      [ $# -ge 2 ] || { usage; exit 2; }
      port="$2"
      shift 2
      ;;
    --print-only)
      print_only=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "unknown option: $1" >&2
      usage
      exit 2
      ;;
    *)
      [ -z "$avd" ] || { echo "only one AVD name is accepted" >&2; exit 2; }
      avd="$1"
      shift
      ;;
  esac
done

[ -n "$avd" ] || { usage; exit 2; }
if ! [[ "$avd" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "invalid AVD name: use letters, digits, dot, underscore or hyphen" >&2
  exit 2
fi
if ! [[ "$port" =~ ^[1-9][0-9]*$ ]]; then
  echo "port must be a positive number without leading zeros" >&2
  exit 2
fi
if [ "$port" -lt 1024 ] || [ "$port" -gt 65534 ]; then
  echo "port must be between 1024 and 65534" >&2
  exit 2
fi
if [ $((port % 2)) -ne 0 ]; then
  echo "port must be even: the adb port is port+1" >&2
  exit 2
fi
adb_port=$((port + 1))

cmd=(emulator -avd "$avd" -port "$port" -no-window -no-audio -no-snapshot-save -no-boot-anim -gpu swiftshader_indirect)

printf 'Emulator command: %s\n' "${cmd[*]}"
printf 'adb port: %s\n' "$adb_port"
printf 'Network policy line (owner runs it on the host after review):\n'
printf 'sbx policy allow network localhost:%s\n' "$adb_port"

if [ "$print_only" -eq 1 ]; then
  exit 0
fi

command -v emulator >/dev/null 2>&1 || { echo "emulator not found on PATH" >&2; exit 1; }
exec "${cmd[@]}"
