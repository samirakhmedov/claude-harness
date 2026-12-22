#!/usr/bin/env bash
# Runs every tools/tests/test-*.sh with the bash that runs this script, one PASS or FAIL line per file.
# A file that exits 0 and printed lines starting with "DEFERRED (" is shown as PASS-WITH-DEFERRED with those lines
# under it, and a line before the last one gives the number of such files. A non-zero exit is always FAIL.
# HARNESS_TEST_ONLY=<prefix> keeps only test files whose name starts with the prefix.
# Exit status is non-zero when a test failed or when no test matched.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
prefix="${HARNESS_TEST_ONLY:-}"

ran=0
failed=0
deferred=0
for f in "$here"/test-*.sh; do
  [ -f "$f" ] || continue
  name="${f##*/}"
  case "$name" in
    "$prefix"*) ;;
    *) continue ;;
  esac
  ran=$((ran + 1))
  rc=0
  out="$("${BASH:-bash}" "$f" 2>&1)" || rc=$?
  last="$(printf '%s\n' "$out" | tail -n 1)"
  if [ "$rc" -eq 0 ]; then
    lines="$(printf '%s\n' "$out" | LC_ALL=C sed -n '/^DEFERRED (/p')"
    if [ -n "$lines" ]; then
      deferred=$((deferred + 1))
      echo "PASS-WITH-DEFERRED $name ($last)"
      printf '%s\n' "$lines" | sed 's/^/    /'
    else
      echo "PASS $name ($last)"
    fi
  else
    failed=$((failed + 1))
    echo "FAIL $name (exit $rc)"
    printf '%s\n' "$out" | sed 's/^/    /'
  fi
done

if [ "$ran" -eq 0 ]; then
  echo "FAIL no test matched prefix [$prefix]"
  exit 1
fi
if [ "$deferred" -gt 0 ]; then echo "$deferred file(s) with deferred assertions"; fi
echo "ran $ran file(s), $failed failed"
[ "$failed" -eq 0 ]
