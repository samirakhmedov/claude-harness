#!/usr/bin/env bash
# Static check of the direction-page rules in the spec topics: each names the citation form, says that an open ask
# point is listed and not decided, and applies only when a page exists. Reads files only; no model or network call.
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

# The backticks are literal text of the topics, not a command substitution.
# shellcheck disable=SC2016
sentence='Cite each page entry the document relies on as `<aspect-id>#<entry-id>`; an open `ask` point is listed as open and not decided.'
# t_assert_exit calls this function by name, so ShellCheck 0.11.0 reports it as never invoked.
# shellcheck disable=SC2329
states_listing() { grep -qF -- "$sentence" "$1"; }

topics=("$root"/plugins/harness/docs/topics/spec-*.md)
t_assert_eq 6 "${#topics[@]}" "six spec topics"
scratch="$(t_tmpdir)"

for f in "${topics[@]}"; do
  t_assert_exit 0 states_listing "$f"

  # Planted copy: without the sentence the same check must fail.
  copy="$scratch/${f##*/}"
  grep -vF -e "$sentence" "$f" >"$copy" || true
  t_assert_exit 1 cmp -s "$f" "$copy"
  t_assert_exit 1 states_listing "$copy"
  t_assert_exit 0 test -s "$copy"

  t_assert_exit 0 grep -qF -- 'When the pages directory holds no page' "$f"
  t_assert_exit 0 grep -qF -- '<aspect-id>#<entry-id>' "$f"
  t_assert_exit 0 grep -qF -- 'docs/direction/' "$f"
  t_assert_exit 0 grep -qxF -- '## Direction pages' "$f"
done

# A missing topic is an error (grep exit 2), not a passing or a plain failing check.
t_assert_exit 2 states_listing "$scratch/absent.md"

t_assert_exit 0 grep -qF -- 'List every open point of every page in that table' \
  "$root/plugins/harness/docs/topics/spec-requirements.md"
t_assert_exit 0 grep -qxF -- 'Design: not applicable (the brief has no user interface).' \
  "$root/plugins/harness/docs/topics/spec-design.md"

t_summary
