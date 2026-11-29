#!/bin/bash
# serial-run.sh LOCK -- CMD...: run CMD while holding the named lock, so tools that share one cache
# (Gradle user home, emulator, adb) never run concurrently from parallel executors.
# Waits up to SERIAL_RUN_MAX_WAIT seconds (default 10800), prints wait and run time on stderr and
# warns when the run exceeds SERIAL_RUN_WARN seconds (default 600). Exit status is CMD's; 75 when
# the lock was never obtained. Portable: bash 3.2, no flock (macOS has none).
set -uo pipefail
name=${1:-}
if [ "${2:-}" != "--" ] || [ $# -lt 3 ]; then echo "usage: serial-run.sh LOCK -- CMD..." >&2; exit 2; fi
shift 2
[[ "$name" =~ ^[A-Za-z0-9._-]{1,40}$ ]] || { echo "serial-run: bad lock name '$name'" >&2; exit 2; }
dir="${SERIAL_RUN_DIR:-${TMPDIR:-/tmp}}"
dir="${dir%/}/serial-run.$name.lock"
max=${SERIAL_RUN_MAX_WAIT:-10800}
warn=${SERIAL_RUN_WARN:-600}
t0=$(date +%s)
while ! mkdir "$dir" 2>/dev/null; do
  holder=$(cat "$dir/pid" 2>/dev/null || true)
  if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then   # holder gone: stale lock
    rm -f "$dir/pid"; rmdir "$dir" 2>/dev/null || true
    continue
  fi
  if [ $(( $(date +%s) - t0 )) -ge "$max" ]; then
    echo "serial-run: gave up after ${max}s waiting for lock '$name' (held by pid ${holder:-unknown})" >&2
    exit 75
  fi
  sleep 3
done
echo $$ > "$dir/pid"
trap 'rm -f "$dir/pid"; rmdir "$dir" 2>/dev/null || true' EXIT
t1=$(date +%s)
[ $((t1 - t0)) -eq 0 ] || echo "serial-run: waited $((t1 - t0))s for lock '$name'" >&2
rc=0
"$@" || rc=$?
t2=$(date +%s)
echo "serial-run: '$name' ran $((t2 - t1))s, exit $rc" >&2
if [ $((t2 - t1)) -ge "$warn" ]; then
  echo "serial-run: WARNING: '$name' took $((t2 - t1))s (over ${warn}s); report it in the part log as a slow build" >&2
fi
exit "$rc"
