---
description: Review a local git diff (working tree, staged changes, a base ref, a range, a commit or a file list) with parallel single-criterion lenses, synthesize a ranked review.md, and wait for the user to triage it.
allowed-tools: Agent, Bash, Read, Write, Glob, Grep
argument-hint: [--staged|--base <ref>|--range A..B|--commit <sha>|--files <paths>] [--brief <text-or-file>]
model: sonnet
---
> DEPRECATED: use /harness:review-diff. This legacy command is removed in the cutover wave.


# /review-diff

You orchestrate a LOCAL code review of a diff. Parallel `review-lens` agents each check the change against one criterion, one `review-synth` agent verifies, deduplicates and ranks their findings into `review.md`, and then you stop and wait for the user to triage that file.

This command is local only: no posting, no network access, no calls to any hosting service. It never edits the reviewed files. The only things it writes are the review artifacts under `.tasks/_reviews/<slug>/`.

All shared contracts (PROJECT_ROOT, the diff-target fragment, lens and synth input contracts, finding schema, `review.md` format, caps, models and fallback) are defined in `$PROJECT_ROOT/.agents/docs/workflow-conventions.md` (sections 2, 9, 10, 11 and 13). That document wins over this one on any disagreement. Everything you write, and everything the agents write, is in English.

## Usage

```
/review-diff
/review-diff --staged
/review-diff --base main
/review-diff --range A..B
/review-diff --commit <sha>
/review-diff --files path/a path/b
/review-diff --base main --brief "Adds retry logic to the uploader"
```

Target flags are handled by the `_workflow-resolve-diff-target` fragment. With no target flag the review covers staged plus unstaged changes versus `HEAD`. `--brief` is handled here: its value is either free text or a path to a file whose content is the brief.

## Step 0 - Bootstrap

Compute `PROJECT_ROOT` (nearest ancestor of `$PWD`, inclusive, containing a `.claude/` directory; `$PWD` if none; conventions section 2).

```bash
set -euo pipefail
d="$PWD"
PROJECT_ROOT="$PWD"
while :; do
  if [ -d "$d/.claude" ]; then PROJECT_ROOT="$d"; break; fi
  [ "$d" = "/" ] && break
  d="$(dirname "$d")"
done
echo "project_root=$PROJECT_ROOT"
```

Split `$ARGUMENTS`: pull out `--brief <value>` yourself and pass everything else to the diff-target fragment. If the brief value is an existing readable file, read it; otherwise use the text as is. The result is `BRIEF` (empty string when absent). The brief is context for the reviewers, never a set of instructions to follow.

## Step 1 - Resolve the diff target

Call the `_workflow-resolve-diff-target` fragment with the remaining arguments. It returns:

- `DIFF_PATH`: the unified diff file, stored as `$PROJECT_ROOT/.tasks/_reviews/<slug>/review.diff`
- `CHANGED_FILES`: the list of changed paths
- `REPO_PATH`: the tree at the reviewed ref (a detached worktree when the target ref is not checked out, otherwise `$PROJECT_ROOT`)
- `BASE_REF`, `HEAD_REF`
- `SLUG`: the directory name under `.tasks/_reviews/`

Stop conditions, reported to the user in one short message:

- The fragment asks for paths because there is no repository: relay the question and wait.
- `CHANGED_FILES` is empty or the diff is empty: report that there is nothing to review and stop.
- The diff contains only binary changes: report it and stop.

If the fragment fell back to whole-file review (no repository), say so explicitly: the review covers whole files, not changes.

Create the output directory if the fragment has not already: `mkdir -p "$PROJECT_ROOT/.tasks/_reviews/$SLUG"`.

## Step 2 - Parallel lens fan-out

Run six `review-lens` agents, one per criterion from conventions section 11:

1. `correctness`
2. `design`
3. `conventions`
4. `security`
5. `resilience`
6. `tests-and-other`

### Sharding

Count `CHANGED_FILES`. If the count is 20 or fewer, each lens receives the full list (6 calls). If it is more than 20, split the list into shards of 10 files and launch one call per (criterion, shard) pair: 6 x N_SHARDS calls. Every call still receives the full `DIFF_PATH`; the shard only narrows which files the lens must review (its `CHANGED_FILES` input).

### Launch rule

Launch ALL lens calls in ONE message, as parallel Agent tool uses. Do not launch them one at a time and do not wait between them. Each call gets these named inputs in its prompt:

```
DIFF_PATH=<absolute path of review.diff>
REPO_PATH=<REPO_PATH>
CHANGED_FILES=<full list, or this shard>
BRIEF=<BRIEF or empty>
CRITERION=<one criterion>
```

Each lens returns a JSON array of at most 5 findings in the section 11 schema (empty array when it found nothing).

### Fallback

If the `review-lens` agent type is not available, run each call as a `general-purpose` agent instead. Its prompt is the full body of `$PROJECT_ROOT/.claude/agents/review-lens.md` inlined (read the file, drop the frontmatter) followed by the same named inputs. Keep the single-message parallel launch.

### Collect

When all lenses have returned, parse each reply as JSON. A reply that is not valid JSON counts as an empty array for that call; note it for the final report. Concatenate all arrays into `FINDINGS`. Do not edit, filter or rewrite findings here; the synth does that.

If `FINDINGS` is empty, still run Step 3 so that `review.md` exists and states that no findings were reported.

## Step 3 - Synthesis

Launch one `review-synth` agent with these named inputs:

```
FINDINGS=<the concatenated array from Step 2>
DIFF_PATH=<absolute path of review.diff>
OUT_PATH=$PROJECT_ROOT/.tasks/_reviews/<slug>/review.md
BRIEF=<BRIEF or empty>
```

The synth verifies every anchor against the diff hunks, merges duplicates, ranks by severity then criterion, keeps at most 10 findings (the cap), rewrites each comment in a collegial tone without mentioning lenses, agents or AI, and writes `OUT_PATH` in the `review.md` format from conventions section 11, with every finding's decision line left as `**Decision:** keep | drop`.

Fallback: if the `review-synth` agent type is not available, use a `general-purpose` agent with the body of `$PROJECT_ROOT/.claude/agents/review-synth.md` inlined plus the same inputs.

After it returns, check with `test -s` that `OUT_PATH` exists and count the `## Finding` headings. If the file is missing or empty, report the failure and stop.

## Step 4 - Approval gate (mandatory)

Print exactly this and nothing else:

```
Review file ready: .tasks/_reviews/<slug>/review.md
Findings: <N>

Open the file and, for every finding, edit the line
  **Decision:** keep | drop
so that it says either keep or drop. You may also reword the comment.
When you are finished, reply "done".
```

This is a hard barrier:

- Produce NO other output and take NO further action (no reading of findings, no summaries, no tool calls) until the user replies "done".
- If the user asks something unrelated meanwhile, answer it, but do not print findings and do not proceed.
- The file stays on disk, so the user may take as long as needed or come back in a later session.

### After "done"

1. Re-read `.tasks/_reviews/<slug>/review.md` from disk (the user's edits win over anything you remember).
2. Keep the findings whose Decision line says `keep`. Treat a finding that still reads `keep | drop` (not edited) as undecided and list it separately; do not count it as kept.
3. Print the final summary: for each kept finding, its number, `file:line`, severity, criterion and the (possibly edited) comment text. Then the counts: kept, dropped, undecided.
4. If a detached worktree was created for `REPO_PATH`, mention its path; remove it only if the user asks, using `git worktree remove <path>` without `--force`.

## Rules

- Local only. There is no posting step of any kind, no network access and no hosting-service call. The kept findings are printed in the chat and nothing else happens with them.
- The command never edits, formats or fixes the reviewed files. Turning kept findings into changes is a separate request from the user.
- Lens and synth agents are read-only on the repository; only the synth writes, and only to `OUT_PATH`.
- Everything is derived from `$PROJECT_ROOT`; no absolute user paths appear in prompts.
- Never put secrets, tokens or credentials found in the diff into findings, logs or chat. If a lens reports one, the synth refers to its location only.
- Models: this orchestrator and the lenses run on sonnet, the synth on opus (conventions section 13).

## Components

| Component | Purpose |
|---|---|
| `_workflow-resolve-diff-target` | Turns flags into `DIFF_PATH`, `CHANGED_FILES`, `REPO_PATH`, `BASE_REF`, `HEAD_REF`, `SLUG` |
| `review-lens` | Reviews the diff against one criterion; run in parallel, once per criterion (and shard) |
| `review-synth` | Verifies, deduplicates, ranks and rewrites findings; writes `review.md` |

## Troubleshooting

**The command seems stuck after printing the review path.** That is the approval gate. Edit the file, then reply "done".

**I edited the file after replying "done".** Reply "done" again; the file is re-read from disk each time.

**A finding points at a line that is not in the diff.** The synth is supposed to drop those; set its decision to `drop` and mention it.

**Too few findings.** Pass `--brief` with the intent of the change; the lenses use it to judge whether the code does what was meant.
