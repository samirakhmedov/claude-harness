---
description: "Open a git worktree at .worktrees/<name> for a branch or task, creating it or reusing an existing one"
allowed-tools: Bash, Read
argument-hint: --branch <name> | --task <TASK_ID>
model: haiku
---

# /harness:worktree-open

Create or reuse a git worktree at `.worktrees/<name>` through the shared `worktree` fragment (`${CLAUDE_PLUGIN_ROOT}/commands/_fragments/worktree.md`, conventions section 10). Nothing else is changed.

## Arguments

- `--branch <name>`: use `<name>` as both the worktree name and the branch name.
- `--task <TASK_ID>`: use the task id as the worktree name and the branch name. `TASK_ID` must match `^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$` (conventions section 3). If it does not match, stop and report the invalid id.

Exactly one of the two options must be given. If both or neither are given, print a usage line and stop.

## Steps

1. **Parse arguments.** Read the arguments as data:
   - `--branch <name>` sets `NAME=<name>`.
   - `--task <TASK_ID>` validates `TASK_ID` against the regex above, then sets `NAME=<TASK_ID>`.
   Pass `NAME` to every command as a separate quoted argument, never spliced into a command string.
2. **Resolve the base.** Run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-root"` through the Bash tool and keep the printed path as `PROJECT_ROOT`. `BASE` is the current `HEAD` commit (`git rev-parse HEAD`). If `git rev-parse HEAD` fails, go to step 4.
3. **Create or reuse the worktree.** Run the `worktree` fragment with:
   - `NAME` from step 1,
   - `BASE` from step 2,
   - `MODE=new-branch`. The fragment switches to `existing-branch` on its own when `refs/heads/<NAME>` already exists.
   Take `WORKTREE` and `BRANCH` from the fragment outputs.
4. **Report.** Print `WORKTREE=<path>` and `BRANCH=<name>`. If there is no git repository or no commit, print `worktree unavailable: no git history` and exit without making any changes.
