#!/usr/bin/env bash
# Tests for plugins/harness/docs/hard-rules.md and lessons.md: line caps, contiguous rule numbering,
# a byte-stable top section (no digits-as-dates, no absolute home path, no task-id marker), and every
# "enforced by" target existing under plugins/harness. Banned literals are spelled in bracket form so
# this file never matches the repository-wide scans; the negative case reads a seeded fixture.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
repo_root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

P="$repo_root/plugins/harness"
RULES="$P/docs/hard-rules.md"
LESSONS="$P/docs/lessons.md"
BAD="$here/fixtures/hard-rules/bad-top.md"

# top_section <file>: everything before the pointers heading.
top_section() {
  awk '/^## Pointers/ { exit } { print }' "$1"
}

# top_violations <file>: prints one line per volatile or forbidden item in the top section.
top_violations() {
  local pat_path='/U[s]ers/|/h[o]me/[a-z]'
  local pat_date='[0-9]{4}-[0-9]{2}|[0-9]{4}'
  local pat_marker='PE[R]S-[0-9]{3}'
  local pat_var='IS_SAND[B]OX'
  top_section "$1" | grep -nE "$pat_path|$pat_date|$pat_marker|$pat_var" || true
}

# ---- line caps
rules_lines="$(wc -l <"$RULES" | tr -d ' ')"
lessons_lines="$(wc -l <"$LESSONS" | tr -d ' ')"
if [ "$rules_lines" -le 60 ]; then t_assert_eq ok ok "hard-rules <= 60 lines"; else t_assert_eq "<=60" "$rules_lines" "hard-rules line cap"; fi
if [ "$lessons_lines" -le 60 ]; then t_assert_eq ok ok "lessons <= 60 lines"; else t_assert_eq "<=60" "$lessons_lines" "lessons line cap"; fi

# ---- rules numbered 1.. contiguously
nums="$(top_section "$RULES" | sed -n 's/^\([0-9][0-9]*\)\. .*/\1/p' | tr '\n' ' ')"
count="$(printf '%s' "$nums" | wc -w | tr -d ' ')"
expected=""
i=1
while [ "$i" -le "$count" ]; do
  expected="$expected$i "
  i=$((i + 1))
done
t_assert_eq "$expected" "$nums" "rules numbered contiguously from 1"
if [ "$count" -ge 6 ]; then t_assert_eq ok ok "at least six rules"; else t_assert_eq ">=6" "$count" "rule count"; fi

# ---- required content
rules_text="$(cat "$RULES")"
t_assert_contains "$rules_text" "Never remove or edit a test" "test-integrity rule"
t_assert_contains "$rules_text" "HARNESS_GUARD" "guard bypass pointer"
t_assert_contains "$rules_text" "HARNESS_PREFLIGHT" "preflight bypass pointer"

# ---- the top section is stable and the documents carry no forbidden literal
t_assert_eq "" "$(top_violations "$RULES")" "volatile content in the top section"
hits="$(grep -nE '[0-9]{4}-[0-9]{2}|/U[s]ers/|/h[o]me/[a-z]|PE[R]S-[0-9]{3}|IS_SAND[B]OX' "$RULES" "$LESSONS" || true)"
t_assert_eq "" "$hits" "forbidden literal in the rules documents"

# ---- negative case: the seeded fixture must be flagged for both the path and the date
bad_hits="$(top_violations "$BAD")"
t_assert_contains "$bad_hits" "someone" "fixture path flagged"
t_assert_contains "$bad_hits" "reviewed on" "fixture date flagged"

# ---- every "enforced by" target exists
targets="$(top_section "$RULES" | sed -n 's/.*enforced by: //p' | tr ',' '\n' | sed 's/^ *//; s/ *$//; s/\.$//')"
n_targets=0
while IFS= read -r tgt; do
  [ -n "$tgt" ] || continue
  n_targets=$((n_targets + 1))
  if [ -f "$P/$tgt" ]; then t_assert_eq ok ok "enforced-by target $tgt"; else t_assert_eq "exists" "missing" "enforced-by target $tgt"; fi
done <<EOF
$targets
EOF
if [ "$n_targets" -ge 1 ]; then t_assert_eq ok ok "enforced-by lines present"; else t_assert_eq ">=1" "$n_targets" "enforced-by lines"; fi

# ---- lessons entries: numbered, with evidence
bad_entries="$(grep -E '^L-' "$LESSONS" | grep -vE '^L-[0-9]+ .*\(evidence: [^)]+\)$' || true)"
t_assert_eq "" "$bad_entries" "lesson entries without evidence"
n_lessons="$(grep -cE '^L-[0-9]+ ' "$LESSONS" || true)"
if [ "$n_lessons" -ge 1 ]; then t_assert_eq ok ok "lessons present"; else t_assert_eq ">=1" "$n_lessons" "lessons count"; fi

t_summary
