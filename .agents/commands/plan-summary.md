---
description: Write a human-readable summary of a task's plan to .tasks/<TASK_ID>/plan-summary.md (what changes, where, which checks, wave schedule, risks)
allowed-tools: Read, Write, Bash, Glob
argument-hint: <TASK_ID>
model: sonnet
---
> DEPRECATED: use /harness:plan-summary. This legacy command is removed in the cutover wave.


# /plan-summary

Produce a short, human-readable summary of an approved plan so a reviewer can grasp the intent without opening every part file.

**Output language is English. The output is saved locally only, at `.tasks/<TASK_ID>/plan-summary.md`. It is never published or sent anywhere.** This command makes no network calls and no commits.

## Arguments

- `<TASK_ID>` (required): task directory name under `.tasks/`, for example `PERS-002-add-backup-script`.

## Step 0: Validate inputs

```bash
TASK_ID="<first positional arg from $ARGUMENTS>"
PROJECT_ROOT="$(pwd)"
while [ "$PROJECT_ROOT" != "/" ] && [ ! -d "$PROJECT_ROOT/.claude" ]; do PROJECT_ROOT="$(dirname "$PROJECT_ROOT")"; done
[ -d "$PROJECT_ROOT/.claude" ] || PROJECT_ROOT="$(pwd)"
TASK_DIR="$PROJECT_ROOT/.tasks/$TASK_ID"
```

- Validate `TASK_ID` against `^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$`. If it fails, stop and report.
- If `$TASK_DIR/plan/index.md` does not exist, stop with the message: "No plan found for <TASK_ID>. Run /plan-task first." Do not write any file.

## Step 1: Read the plan

- Read `$TASK_DIR/plan/index.md` for the part list and one-line summary of each part.
- Read `$TASK_DIR/plan/waves.json` if present, for the wave schedule.
- For each part file listed in the index, read only these sections: `## Goal`, `## Files touched` (or `## Files Touched`), and `## Quality gate`. Also read `## Risks / open issues` if present.
- Read `$TASK_DIR/plan/_open_issues.md` if present.

## Step 2: Write the summary

Write `$TASK_DIR/plan-summary.md` with the Write tool. Use these sections:

1. **What is added or changed**: one short paragraph per goal, in plain English.
2. **Where**: the file paths from `Files touched`, grouped by part.
3. **Which checks verify it**: the quality gate commands from each part, listed per part.
4. **Wave schedule**: the waves from `waves.json` (wave number and part ids), and which parts run in parallel.
5. **Risks and open questions**: the risks from each part and the entries of `_open_issues.md`.

Keep it short. Do not copy whole part files.

## Step 3: Report

Print the resolved path of `plan-summary.md` and one line stating that it is a local file and has not been published or sent anywhere.

## Safety

- Writes only `$TASK_DIR/plan-summary.md`.
- Does not modify any `plan/` artifact, `state.json`, or implementation file.
- Never writes secrets or credentials into the summary.
