# worktree

Fragment included by `/harness:task`, `/harness:worktree-open` and `/harness:review-diff` (when the reviewed ref is not checked out). Creates, reuses or removes a plain-git worktree for isolated edits. It is the single source of isolation logic. Not a standalone slash command.

Shared contracts (isolation modes, `ISOLATION` values, fragment I/O) are defined in `${CLAUDE_PLUGIN_ROOT}/docs/conventions.md`, sections 6 and 10. This fragment only implements them with `git` and the built-in `EnterWorktree` / `ExitWorktree` tools.

## Inputs

- `NAME` - branch and worktree name (for example a task id).
- `BASE` - start point for `new-branch` and `detached` (for example `HEAD` or a commit SHA). Ignored for `existing-branch`.
- `MODE` - one of `new-branch | existing-branch | detached`.

## Outputs

- `WORKTREE` - absolute path of the directory where edits happen.
- `BRANCH` - branch checked out in `WORKTREE`, or `none` when detached or when no repository exists.
- `ISOLATION` - `worktree` or `in-place`.

Run every command from the repository top-level (`git rev-parse --show-toplevel`). Never build paths from user home directories; use `$PROJECT_ROOT` (the path printed by `"${CLAUDE_PLUGIN_ROOT}/bin/harness-root"`) or the top-level path. Pass `NAME`, `BASE` and every other user-supplied value as a separate quoted argument, never spliced into a command string.

## Step 1: Detect repository

```bash
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1 \
   || ! git rev-parse --verify -q HEAD >/dev/null 2>&1; then
  echo "No git repository with commits: using in-place isolation at $PROJECT_ROOT"
  ISOLATION=in-place
  WORKTREE=$PROJECT_ROOT
  BRANCH=none
  # Stop here. No branch is created and no git rules apply.
fi
```

## Step 2: Ensure local excludes (idempotent)

Runs only when a repository exists.

```bash
EXCLUDE=$(git rev-parse --git-path info/exclude)
mkdir -p "$(dirname "$EXCLUDE")"
touch "$EXCLUDE"
for entry in .worktrees/ .tasks/; do
  grep -qxF "$entry" "$EXCLUDE" || printf '%s\n' "$entry" >> "$EXCLUDE"
done
```

## Step 3: In-place when the checkout already is the target

```bash
CURRENT=$(git symbolic-ref --short -q HEAD || true)
if [ "$CURRENT" = "$NAME" ] && [ "$MODE" != "detached" ]; then
  WORKTREE=$(git rev-parse --show-toplevel)
  BRANCH=$NAME
  ISOLATION=in-place
  # Dirty tree: report the changes, never discard them.
  git status --porcelain
fi
```

When this branch matches, no worktree is created. Stop after reporting.

## Step 4: Choose the effective mode

- If `git show-ref --verify --quiet refs/heads/$NAME` succeeds and `MODE` is `new-branch`, switch to `existing-branch` automatically. The branch is never recreated.
- `detached` is never switched.

## Step 5: Reuse or create the worktree

```bash
TOP=$(git rev-parse --show-toplevel)
WT=".worktrees/$NAME"
ABS="$TOP/$WT"

if git worktree list --porcelain | grep -qxF "worktree $ABS"; then
  # Already registered: reuse as-is. Report its status; do not reset it.
  git -C "$ABS" status --porcelain
elif [ -e "$ABS" ]; then
  echo "Path $ABS exists but is not a registered worktree: stop and report."
  exit 1
else
  case "$MODE" in
    new-branch)      git worktree add -b "$NAME" "$WT" "$BASE" ;;
    existing-branch) git worktree add "$WT" "$NAME" ;;
    detached)        git worktree add --detach "$WT" "$BASE" ;;
  esac
fi

WORKTREE=$ABS
ISOLATION=worktree
BRANCH=$NAME   # set to none when MODE is detached
```

A dirty main checkout does not block `git worktree add`; report its status and continue. Switch the session context with `EnterWorktree` (path `WORKTREE`) when the caller needs subsequent `Read`, `Edit` and `Bash` calls to resolve inside the worktree.

## Step 6: Listing

```bash
git worktree list
```

## Step 7: Removal (manual, caller-driven)

1. If the session was entered with `EnterWorktree`, call `ExitWorktree` with `action: keep` first. Never use `action: remove` for a worktree created by this fragment.
2. Remove the worktree:

   ```bash
   git worktree remove .worktrees/<NAME>
   ```

   Removal runs without `--force` by default. If git refuses because of uncommitted or untracked files, report git's message and stop. Do not add `--force` on your own; forced removal happens only on an explicit user request.
3. Optional: `git worktree prune` clears stale registrations.
4. The branch is kept. Delete it only on an explicit user request, and only with `git branch -d`.

## Guards

- A dirty tree is reported, never discarded: no `reset --hard`, no `git clean -f`, no `git checkout -- .`.
- Never remove a worktree and its branch in the same step.
- Never write credentials into logs or chat.
