#!/usr/bin/env bash
# Tests for tools/sync-shared.sh on a scratch copy of the repository files it touches.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

scratch="$(t_tmpdir)"
mkdir -p "$scratch/tools" "$scratch/plugins/harness" "$scratch/plugins/harness-testing"
cp "$root/tools/sync-shared.sh" "$root/tools/shared-lib.list" "$scratch/tools/"
# copy every source file the real list names, so any list entry works in the scratch tree
listed=0
while IFS= read -r line; do
  case "$line" in
    '' | '#'* | targets:*) continue ;;
  esac
  mkdir -p "$scratch/plugins/harness/${line%/*}"
  cp "$root/plugins/harness/$line" "$scratch/plugins/harness/$line"
  listed=$((listed + 1))
done <"$root/tools/shared-lib.list"
t_assert_eq 1 "$((listed > 0))" "shared-lib.list names at least one source file"
sync="$scratch/tools/sync-shared.sh"
copy="$scratch/plugins/harness-testing/lib/portable.sh"

t_assert_exit 1 bash "$sync" --check
out=0
res="$(bash "$sync" --check 2>&1)" || out=$?
t_assert_contains "$res" "DRIFT plugins/harness-testing/lib/portable.sh" "missing copy is drift"

t_assert_exit 0 bash "$sync"
t_assert_exit 0 bash "$sync" --check
t_assert_exit 0 cmp -s "$scratch/plugins/harness/lib/portable.sh" "$copy"
while IFS= read -r line; do
  case "$line" in
    '' | '#'* | targets:*) continue ;;
  esac
  t_assert_exit 0 cmp -s "$scratch/plugins/harness/$line" "$scratch/plugins/harness-testing/$line"
done <"$root/tools/shared-lib.list"

printf '# local edit\n' >>"$copy"
out=0
res="$(bash "$sync" --check 2>&1)" || out=$?
t_assert_eq 1 "$out" "edited copy fails the check"
t_assert_contains "$res" "DRIFT plugins/harness-testing/lib/portable.sh"

t_assert_exit 0 bash "$sync"
t_assert_exit 0 bash "$sync" --check
t_assert_exit 2 bash "$sync" --bogus

# the real tree is in sync (the source and its vendored copy)
t_assert_exit 0 bash "$root/tools/sync-shared.sh" --check

t_summary
