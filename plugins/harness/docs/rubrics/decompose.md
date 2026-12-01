# Rubric - decompose stage

Applies to `plan/decomposition.json`, `plan/decomposition.md`, `research/spec.md`, `features.json` and the lint and coverage output of `harness-project` (the lint rule ids and the `COVER`, `GAP`, `BADREF` and `GAP-SOURCE` lines are the shared feedback vocabulary of the decomposer, the critic and the owner).

## Checks

1. Coverage: every requirement of `features.json` is reachable from a card. The coverage output has no `GAP`, `BADREF` or `GAP-SOURCE` line and ends at 100 percent.
2. Card size and profile: each card fits the light profile and one worktree, stays under the 50-changed-files limit, and has size `S`, `M` or `L`. An `XL` card or a `too-large` finding is a FAIL.
3. Acceptance: every acceptance bullet of every card is testable, meaning it names a command or an observable result that can fail. A bullet that states an intent ("should be fast", "is clean") with no check is a FAIL.
4. Overlap order: where the areas of two cards overlap, the cards are ordered by their deps, and the lint rule `overlap-unordered` reports none.
5. Foundation first: the foundation cards (scaffold, CI, test harness) come first in the dependency graph, and every other card depends on them, directly or through other cards.
6. Cross-cutting decisions: no card reopens an architecture, stack, data-model or module-interface decision that `research/spec.md` settles. A card that proposes a different one is a FAIL.
7. Owner questions: every open question of the scoping, research, decomposer or pre-mortem stage is a decision in `decisions` (with `status` `open` or `answered`), never a silent assumption inside a card goal or acceptance bullet.
8. Lint: the lint output of `harness-project lint` has no `LINT` line. Every rule id of the shared vocabulary is either absent or reported with its subject: `schema id-format dup-id bad-type bad-lane unknown-module module-cycle unknown-dep self-dep cycle overlap-unordered empty-acceptance bad-size too-large bad-area bad-need bad-spec-ref max-cards decision-ref`.
9. Human view: `plan/decomposition.md` lists the same cards, deps and decisions as `plan/decomposition.json`; no card or decision is in one file only.

## Falsification commands

```bash
jq '.cards | length' "$TASK_DIR/plan/decomposition.json"
jq -r '.cards[] | select(.size == "XL" or ((.acceptance | length) == 0)) | .id' "$TASK_DIR/plan/decomposition.json"
jq -r '.decisions[] | select(.status == "open") | "\(.id) \(.inbox_id // "-")"' "$TASK_DIR/plan/decomposition.json"
jq -r '.cards[] | select((.deps | length) == 0) | .id' "$TASK_DIR/plan/decomposition.json"
grep -n '^## \|^### ' "$TASK_DIR/plan/decomposition.md"
grep -niE 'assum|tbd|open question' "$TASK_DIR/plan/decomposition.md"
"${CLAUDE_PLUGIN_ROOT}/bin/harness-project" coverage --project-dir "$PROJECT_DIR"
"${CLAUDE_PLUGIN_ROOT}/bin/harness-project" lint --project-dir "$PROJECT_DIR"
```

Run the coverage and lint lines and quote their final lines (`coverage: <covered>/<total>` and `lint: N finding(s)`). Quote the `jq` output for at least the card count, the open decisions and the cards with no deps, and state for each card with no deps whether it is a foundation card.

## What a first pass would miss

- A card whose acceptance bullet is a command that cannot fail (an unconditional `echo`, a `grep` with an `|| true` tail).
- A requirement covered only by a card whose `spec_refs` names a section (`sec:<n>`) rather than the requirement id.
- Two cards that touch the same area with no dep between them, which the overlap check reports only when no other finding blocks it.
- An open question that appears only in `plan/decomposition.md` prose and never as a `decisions` entry.
- A foundation card that depends on a feature card (the order is reversed although the graph is acyclic).
- A card goal that quietly chooses a library or a data model the spec leaves open.
- A coverage line read as passing while a `BADREF` or `GAP-SOURCE` line is still printed; the exit code is 1 in that case and the line must be reported.
