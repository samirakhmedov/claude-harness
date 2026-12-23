#!/usr/bin/env bash
# Static check of the spike rule in the drafting topic. Reads files, writes only in scratch; no model or network call.
# It matches text, so a permission to merge that avoids the letters `merg` is not detected.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
# shellcheck disable=SC1091
. "$here/fixtures/direction/kit/kit.sh"

kit_stubs

topic="$root/plugins/harness/docs/topics/research-direction.md"

merge_rule='- A spike is a scratch branch that is never merged.'
rules=(
  '- A choice that research cannot separate may get one time-boxed spike.'
  '- The cap is 75 minutes and 8 USD per spike, whichever is reached first.'
  '- At the cap the spike stops, and the choice goes to the owner with what is known.'
  "$merge_rule"
  '- A spike produces evidence only and takes no choice.'
  '- The owner takes the choice, also when the spike ends before the cap.'
  '- The spike and its cost are named in the evidence of the option.'
)

# Returns 2 for an unreadable file, 1 for a missing rule line or another line that speaks of a merge, else 0.
# t_assert_exit calls this function by name with `set -e` off, so every failure returns explicitly.
# shellcheck disable=SC2329
spike_ok() {
  local f="$1" line out
  [ -r "$f" ] || return 2
  for line in "${rules[@]}"; do
    grep -qxF -e "$line" "$f" || return 1
  done
  out="$(grep -i -e 'merg' "$f" | grep -vxF -e "$merge_rule" || true)"
  [ -z "$out" ] || return 1
  return 0
}

t_assert_exit 0 spike_ok "$topic"
scratch="$(t_tmpdir)"

# A planted copy must differ from the topic, hold text and fail the check.
refused() {
  t_assert_exit 1 cmp -s "$topic" "$1"
  t_assert_exit 0 test -s "$1"
  t_assert_exit 1 spike_ok "$1"
}

# Removal plants: each rule line is needed.
for line in "${rules[@]}"; do
  grep -vxF -e "$line" "$topic" >"$scratch/planted.md" || true
  refused "$scratch/planted.md"
done

# Value plants: each changed value or actor is refused.
sed -e 's/75 minutes/90 minutes/' "$topic" >"$scratch/planted.md"
refused "$scratch/planted.md"
sed -e 's/8 USD/9 USD/' "$topic" >"$scratch/planted.md"
refused "$scratch/planted.md"
sed -e 's/whichever is reached first/whichever is reached last/' "$topic" >"$scratch/planted.md"
refused "$scratch/planted.md"
sed -e 's/and the choice goes to the owner/and the spike takes the choice/' "$topic" >"$scratch/planted.md"
refused "$scratch/planted.md"
sed -e 's/the spike stops, and //' "$topic" >"$scratch/planted.md"
refused "$scratch/planted.md"
sed -e 's/The owner takes the choice/The spike takes the choice/' "$topic" >"$scratch/planted.md"
refused "$scratch/planted.md"

# Merge plants: the rule turned into a merge, then a permission to merge next to the unchanged rule.
sed -e 's/never merged/merged/' "$topic" >"$scratch/planted.md"
refused "$scratch/planted.md"
sed -e 's/never merged/merged after the cap/' "$topic" >"$scratch/planted.md"
refused "$scratch/planted.md"
cp "$topic" "$scratch/planted.md"
printf '%s\n' 'A spike may be merged.' >>"$scratch/planted.md"
refused "$scratch/planted.md"
cp "$topic" "$scratch/planted.md"
printf '%s\n' 'Merge the spike branch when it passes.' >>"$scratch/planted.md"
refused "$scratch/planted.md"

# A missing topic is an error, not a passing or a plain failing check.
t_assert_exit 2 spike_ok "$scratch/absent.md"

t_summary
