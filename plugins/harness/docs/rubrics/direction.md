# Rubric - direction stage

Applies to the candidates `research/direction/*.md`, the drafter report `research/NN-direction.md` and the pages of the pages directory, which are read even when `artefact_paths` does not list them. This is the gate of the step `research.direction`, and the report is `critique/direction.md`.

## Checks

1. Coverage: every aspect has a kept page, or a draft with a statement under `## Direction`. An aspect that does not apply states its reason there; a frontmatter `reason` alone does not count. The block under `## Coverage check` decides this item.
2. Kept pages: Read every `approved` and `not-applicable` page beside the drafts. No candidate exists for such an aspect, no draft contradicts a kept entry, and a new choice under a kept page is a question starting `<aspect-id>#<entry-id>:`.
3. Options are real: each open point under `## Decision points` of an `ask` aspect, each point with `- level: ask` inside a `decide-and-report` aspect, and each choice that spends money, adds an external service or contradicts a direction statement holds at least two distinct options, each with a label, links, pros, cons, facts, cost of reversing and fit with the existing code. Re-read the evidence of at least two of them (`research/raw/` or the web lint result) without a network call. No choice is taken where the drafter may take none (`state: decided` is never written by the drafter).
4. Facts are cited and current: every external fact is a claim line in the full form `F-<n> <claim>. URL <url>; retrieved <YYYY-MM-DD>; version <x>; release date <YYYY-MM-DD>.` In the candidates and the drafter report of this run, its retrieval date belongs to this run; a kept older page is not failed for its dates. No fact stands in prose and nothing unverified stands in a page. A version presented as current is the one the cited source gives.
5. Existing code is respected: every `state: fact` entry equals the census, a `state: inferred` entry says what its `source:` line says, and every `<file>:<line>` of a "fit with the existing code" line exists and says what is claimed. No statement or `## Rules` entry contradicts the code or the brief without an `open` point.
6. Neutral options: no option is ranked or favoured, also not by indirect wording.
7. Language and secrets: English only, and no secret or token in any artefact.

## Coverage check

Run the block below in one shell call that also exports `TASK_DIR` (the `task_dir` input), `PROJECT_DIR` (the `project_root` of the critic, the tree the drafter used) and `CLAUDE_PLUGIN_ROOT` (`rubric_path` without its trailing `/docs/rubrics/direction.md`). Any non-zero exit is a FAIL of the coverage check, also exit 2 (nothing was checked). Quote the output in the report.

```bash
bash <<'COVERAGE'
set -euo pipefail
coverage() {
  local name pages doc ids id kept kept_json json head approval aspect draft ranges range covered rc
  local count=0 findings=0
  for name in TASK_DIR PROJECT_DIR CLAUDE_PLUGIN_ROOT; do
    if [ -z "${!name:-}" ]; then
      echo "coverage-input: $name is empty or unset" >&2
      return 2
    fi
    if [ ! -d "${!name}" ]; then
      echo "coverage-input: $name is not a directory: ${!name}" >&2
      return 2
    fi
  done
  if ! pages="$("$CLAUDE_PLUGIN_ROOT/bin/harness-direction" applicable --tree "$PROJECT_DIR" \
    --project-dir "$TASK_DIR" --pages-dir)"; then
    echo "coverage-input: no pages directory: $pages" >&2
    return 2
  fi
  if ! doc="$(cd "$PROJECT_DIR" && "$CLAUDE_PLUGIN_ROOT/bin/harness-direction" aspects)"; then
    echo "coverage-input: the aspect loader failed: $doc" >&2
    return 2
  fi
  if ! ids="$(printf '%s\n' "$doc" | jq -r '.aspects[].id')"; then
    echo "coverage-input: the aspect ids cannot be read" >&2
    return 2
  fi
  if [ -z "$ids" ]; then
    echo "coverage-input: the aspect set is empty" >&2
    return 2
  fi
  export HARNESS_DIRECTION_SELF_ROOT="$CLAUDE_PLUGIN_ROOT"
  # shellcheck source=/dev/null
  . "$CLAUDE_PLUGIN_ROOT/lib/portable.sh" || return 2
  # shellcheck source=/dev/null
  . "$CLAUDE_PLUGIN_ROOT/lib/direction-page.sh" || return 2
  for id in $ids; do
    count=$((count + 1))
    kept="$PROJECT_DIR/$pages/$id.md"
    kept_json=""
    approval=""
    aspect=""
    if [ -f "$kept" ]; then
      rc=0
      kept_json="$(direction_page_parse "$kept")" || rc=$?
      if [ "$rc" = 1 ]; then
        echo "coverage: $id: page does not parse"
        findings=1
        continue
      fi
      if [ "$rc" != 0 ]; then
        echo "coverage-input: cannot read the page $kept" >&2
        return 2
      fi
      if ! head="$(printf '%s\n' "$kept_json" | jq -r '"\(.page.approval) \(.page.aspect)"')"; then
        echo "coverage-input: cannot read the parsed page $kept" >&2
        return 2
      fi
      approval="${head%% *}"
      aspect="${head#* }"
      if [ "$aspect" = "$id" ]; then
        if [ "$approval" = approved ] || [ "$approval" = not-applicable ]; then
          continue
        fi
      fi
    fi
    draft="$TASK_DIR/research/direction/$id.md"
    if [ -f "$draft" ]; then
      rc=0
      json="$(direction_page_parse "$draft")" || rc=$?
      if [ "$rc" = 1 ]; then
        echo "coverage: $id: page does not parse"
        findings=1
        continue
      fi
      if [ "$rc" != 0 ]; then
        echo "coverage-input: cannot read the candidate $draft" >&2
        return 2
      fi
      if ! head="$(printf '%s\n' "$json" | jq -r '"\(.page.approval) \(.page.aspect)"')"; then
        echo "coverage-input: cannot read the parsed candidate $draft" >&2
        return 2
      fi
      approval="${head%% *}"
      aspect="${head#* }"
      if [ "$approval" != draft ]; then
        echo "coverage: $id: candidate approval is not draft"
        findings=1
        continue
      fi
    elif [ "$approval" = draft ]; then
      draft="$kept"
      json="$kept_json"
    else
      echo "coverage: $id: no direction and no stated reason"
      findings=1
      continue
    fi
    if [ "$aspect" != "$id" ]; then
      echo "coverage: $id: aspect differs from the file name"
      findings=1
      continue
    fi
    if ! ranges="$(printf '%s\n' "$json" | jq -r '.entries[]
      | select(.section == "direction" and .superseded == null) | "\(.line):\(.end_line)"')"; then
      echo "coverage-input: cannot read the entries of $draft" >&2
      return 2
    fi
    covered=0
    for range in $ranges; do
      if awk -v first="${range%:*}" -v last="${range#*:}" '
        NR > first && NR <= last && /[^[:space:]]/ &&
          !/^- (source|proposal|state|level|rule|by|record|check|superseded|field|value):/ { found = 1 }
        END { exit !found }' "$draft"; then
        covered=1
      fi
    done
    if [ "$covered" = 0 ]; then
      echo "coverage: $id: no direction and no stated reason"
      findings=1
    fi
  done
  if [ "$findings" != 0 ]; then
    return 1
  fi
  echo "coverage: all $count aspects covered"
}
coverage </dev/null
COVERAGE
```

## Falsification commands

```bash
"${CLAUDE_PLUGIN_ROOT}/bin/harness-verify" research-lint "$TASK_DIR/research"
"${CLAUDE_PLUGIN_ROOT}/bin/harness-direction" census --tree "$PROJECT_DIR"
grep -n 'fit with the existing code' "$TASK_DIR"/research/direction/*.md
grep -nE '^- state: decided' "$TASK_DIR"/research/direction/*.md
```

Lint lines for files that are neither candidates nor the drafter report are listed and not charged to this gate. A `decided` hit needs an explanation (a candidate over an existing draft keeps superseded entries).

## What a first pass would miss

- A `## Direction` heading with no statement text.
- A `reason` that explains a level change and not non-applicability.
- A kept page that a candidate silently restates.
- One choice listed as two options.
- A cited file or line that does not exist.
- A pack aspect missing because the check ran in another tree.
- A stale release presented as current.
