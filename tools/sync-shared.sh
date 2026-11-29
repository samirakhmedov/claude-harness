#!/usr/bin/env bash
# Copies the shared libraries listed in tools/shared-lib.list from plugins/harness into every target plugin.
# Usage: tools/sync-shared.sh [--check]
#   --check  copy nothing; exit 1 when any vendored copy is missing or differs byte-wise.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
root="$(cd "$here/.." && pwd -P)"
list="$root/tools/shared-lib.list"
src_plugin="$root/plugins/harness"

check=0
case "${1:-}" in
  '') ;;
  --check) check=1 ;;
  *) echo "usage: tools/sync-shared.sh [--check]" >&2; exit 2 ;;
esac
[ $# -le 1 ] || { echo "usage: tools/sync-shared.sh [--check]" >&2; exit 2; }
[ -f "$list" ] || { echo "sync-shared: missing $list" >&2; exit 2; }

targets=""
files=""
while IFS= read -r line; do
  case "$line" in
    '' | '#'*) continue ;;
    targets:*) targets="$targets ${line#targets:}" ;;
    *) files="$files $line" ;;
  esac
done <"$list"
[ -n "$targets" ] || { echo "sync-shared: no targets in $list" >&2; exit 2; }
[ -n "$files" ] || { echo "sync-shared: no files in $list" >&2; exit 2; }

drift=0
for f in $files; do
  [ -f "$src_plugin/$f" ] || { echo "sync-shared: missing source plugins/harness/$f" >&2; exit 2; }
  for t in $targets; do
    dest="$root/plugins/$t/$f"
    if [ "$check" = 1 ]; then
      if [ ! -f "$dest" ] || ! cmp -s "$src_plugin/$f" "$dest"; then
        echo "DRIFT plugins/$t/$f"
        drift=$((drift + 1))
      fi
    else
      mkdir -p "${dest%/*}"
      cp "$src_plugin/$f" "$dest"
      echo "synced plugins/$t/$f"
    fi
  done
done

if [ "$drift" -gt 0 ]; then
  echo "FAIL shared-lib: $drift drifted copy(ies); run tools/sync-shared.sh" >&2
  exit 1
fi
if [ "$check" = 1 ]; then echo "PASS shared-lib: copies match"; fi
