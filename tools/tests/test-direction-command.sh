#!/usr/bin/env bash
# Structure tests for plugins/harness/commands/direction.md and its README entry. Reads repository files only.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"

P="$root/plugins/harness"
F="$P/commands/direction.md"
R="$root/README.md"

if [ -s "$F" ]; then t_assert_eq 0 0 "direction.md exists"; else t_assert_eq 0 1 "direction.md missing or empty"; fi

# ---- command lint and ladder drift check scoped to this file
t_assert_exit 0 bash "$root/tools/check-commands.sh" "$F"
t_assert_exit 0 bash "$P/bin/harness-ladder" check --files "$F" --plugin-root "$P"

# ---- first body line is the exact injection and it is the only line starting with the marker
first="$(awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { fm = 0; next } !fm && NF { print; exit }' "$F")"
# shellcheck disable=SC2016
case "$first" in
  '!`"${CLAUDE_PLUGIN_ROOT}/bin/harness-preflight" --stage any --plugin-root "${CLAUDE_PLUGIN_ROOT}"`') t_assert_eq 0 0 "first body line is the exact injection" ;;
  *) t_assert_eq "injection" "$first" "first body line is the exact injection" ;;
esac
t_assert_eq 1 "$(grep -c '^!`' "$F")" "exactly one injection line"

# ---- the calls, the limits, the commit line and the listing of decided entries
# shellcheck disable=SC2016 # literal sentence with backticks
list_pin='Before the first approval question, list every `decided` entry of each draft page with its `- source:` line'
# shellcheck disable=SC2016 # literal sentence with backticks
ask_pin='Ask one answer of three for each `draft` page'
# shellcheck disable=SC2016 # literal sentences with backticks
direction_pins=(
  'harness-direction bootstrap'
  'harness-direction check'
  'harness-direction page write'
  'harness-direction" bootstrap --tree "<tree>" --project-dir "<P>"'
  'harness-direction" check --tree "<tree>" --project-dir "<P>"'
  'harness-direction" page write --tree "<tree>" --project-dir "<P>"'
  'harness-direction" report --tree "<tree>" --project-dir "<P>"'
  'harness-direction" applicable --tree "<tree>" --project-dir "<P>" --drafts'
  'harness-direction" context --tree "<tree>" --project-dir "<P>" '\''**'\'''
  'follow the list "Direction pages"'
  'At most 4 questions stand in one `AskUserQuestion` call'
  'git -C "<tree>" add -- "<pages dir>" && git -C "<tree>" commit -m "Add the project direction pages" -- "<pages dir>"'
  'This command commits nothing'
  "$list_pin"
  "$ask_pin"
)

# direction_ok <file>: succeeds only when every pin is present.
# shellcheck disable=SC2329 # invoked through t_assert_exit
direction_ok() {
  local f="$1" p
  for p in "${direction_pins[@]}"; do
    grep -qF -- "$p" "$f" || return 1
  done
  return 0
}

pd="$(t_tmpdir)"
t_assert_exit 0 direction_ok "$F"
t_assert_exit 1 direction_ok "$pd/no-such-file.md"
# Planted copies: each drops one pinned line (a line filter, no sed -i), so the checker must fail on it.
i=0
for p in "${direction_pins[@]}"; do
  i=$((i + 1))
  t_assert_eq 1 "$(grep -cF -- "$p" "$F")" "pin is on exactly one line: $p"
  grep -vF -e "$p" "$F" >"$pd/cut-$i.md" || true
  t_assert_exit 1 direction_ok "$pd/cut-$i.md"
done

# ---- the decided entries are listed before the approval question
# order_ok <file>: succeeds only when both lines exist and the listing comes first.
# shellcheck disable=SC2329 # invoked through t_assert_exit
order_ok() {
  local f="$1" a b
  a="$(grep -nF -- "$list_pin" "$f" | head -n 1 | cut -d: -f1 || true)"
  b="$(grep -nF -- "$ask_pin" "$f" | head -n 1 | cut -d: -f1 || true)"
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}

t_assert_exit 0 order_ok "$F"
awk -v a="$list_pin" -v b="$ask_pin" 'index($0, a) { held = $0; next } { print } index($0, b) { print held }' "$F" >"$pd/listing-late.md"
t_assert_exit 0 direction_ok "$pd/listing-late.md"
t_assert_exit 1 order_ok "$pd/listing-late.md"
grep -vF -e "$list_pin" "$F" >"$pd/no-listing.md" || true
t_assert_exit 1 order_ok "$pd/no-listing.md"
grep -vF -e "$ask_pin" "$F" >"$pd/no-question.md" || true
t_assert_exit 1 order_ok "$pd/no-question.md"

# ---- the list of sweep rules that the command follows by reference still exists
t_assert_contains "$(cat "$P/commands/project.md")" 'Direction pages (' "project.md holds the list Direction pages"

# ---- the README names the command and its three uses
readme_pins=(
  '/harness:direction <bootstrap\|check\|report> [--project ID]'
  '/harness:direction bootstrap'
  '/harness:direction check'
  '/harness:direction report'
)

# readme_ok <file>: succeeds only when every README pin is present.
# shellcheck disable=SC2329 # invoked through t_assert_exit
readme_ok() {
  local f="$1" p
  for p in "${readme_pins[@]}"; do
    grep -qF -- "$p" "$f" || return 1
  done
  return 0
}

t_assert_exit 0 readme_ok "$R"
i=0
for p in "${readme_pins[@]}"; do
  i=$((i + 1))
  t_assert_eq 1 "$(grep -cF -- "$p" "$R")" "README pin is on exactly one line: $p"
  grep -vF -e "$p" "$R" >"$pd/readme-cut-$i.md" || true
  t_assert_exit 1 readme_ok "$pd/readme-cut-$i.md"
done

t_summary
