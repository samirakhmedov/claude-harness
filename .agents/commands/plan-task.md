---
description: Plan a non-trivial task via a research, plan and critique loop. Produces an approved hierarchical plan with parallel-execution waves before any implementation is written.
allowed-tools: Read, Write, Edit, Bash, Agent, AskUserQuestion, Grep, Glob
argument-hint: <free-text task brief, optionally containing a task key such as ABC-123>
model: sonnet
---
> DEPRECATED: use /harness:task. This legacy command is removed in the cutover wave.


# /plan-task

You orchestrate three subagents, **wf-researcher** (sonnet), **wf-planner** (sonnet) and **wf-critique** (opus), to turn a user brief (`$ARGUMENTS`) into an approved plan. No implementation is written here.

All shared contracts (TASK_ID, directory layout, `state.json`, isolation, discovered gates, agent inputs, models and fallback) are defined in `$PROJECT_ROOT/.agents/docs/workflow-conventions.md`. That document wins over this one on any disagreement. Everything you write, and everything the subagents write, is in English.

## Step 0 - Bootstrap

### 0.1 PROJECT_ROOT

`PROJECT_ROOT` is the nearest ancestor of `$PWD` (inclusive) that contains a `.claude/` directory, or `$PWD` when none exists (conventions section 2).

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

### 0.2 TASK_ID

Build `TASK_ID` as `<PREFIX>-<NNN>-<EN_SLUG>` (conventions section 3):

1. If `$ARGUMENTS` contains a token matching `^[A-Z]{2,10}-[0-9]+` (a word of the brief), that token wins: `PREFIX` is its letters and `NNN` its number, zero-padded to at least 3 digits. Do not ask the user for a key; none is required.
2. Otherwise `PREFIX=PERS` and `NNN` is the highest number among existing `$PROJECT_ROOT/.tasks/PERS-*` directories plus 1, zero-padded to 3 digits (`001` when none exist).
3. `EN_SLUG` is 1 to 4 English kebab-case words chosen by the meaning of the brief (lowercase letters, digits, hyphens). Never transliterate; pick semantic English keywords describing what the task does.
4. Create the directory with a plain `mkdir` on the leaf (atomic). If it fails because it exists, increment `NNN` and retry. Never reuse or overwrite an existing task directory.
5. `TASK_BRANCH=$TASK_ID`. Validate against `^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$`; if it fails, stop and report.

Fill `PREFIX_IN`, `NNN_IN` (empty when no explicit token was found) and `EN_SLUG` with the values you derived, then run:

```bash
set -euo pipefail
PROJECT_ROOT="<value from 0.1>"
PREFIX_IN="<explicit prefix or empty>"
NNN_IN="<explicit number or empty>"
EN_SLUG="<english-kebab-slug>"

mkdir -p "$PROJECT_ROOT/.tasks"
if [ -n "$PREFIX_IN" ] && [ -n "$NNN_IN" ]; then
  PREFIX="$PREFIX_IN"
  NNN=$((10#$NNN_IN))
else
  PREFIX="PERS"
  max=0
  for p in "$PROJECT_ROOT"/.tasks/PERS-*; do
    [ -d "$p" ] || continue
    n="$(basename "$p" | sed -E 's/^PERS-([0-9]+).*/\1/')"
    [[ "$n" =~ ^[0-9]+$ ]] || continue
    [ $((10#$n)) -gt "$max" ] && max=$((10#$n))
  done
  NNN=$((max + 1))
fi

while :; do
  TASK_ID="$(printf '%s-%03d-%s' "$PREFIX" "$NNN" "$EN_SLUG")"
  [[ "$TASK_ID" =~ ^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$ ]] || { echo "bad TASK_ID=$TASK_ID"; exit 1; }
  TASK_DIR="$PROJECT_ROOT/.tasks/$TASK_ID"
  if mkdir "$TASK_DIR" 2>/dev/null; then break; fi
  NNN=$((NNN + 1))
done
mkdir "$TASK_DIR/research" "$TASK_DIR/plan" "$TASK_DIR/critique"
TASK_BRANCH="$TASK_ID"
echo "task=$TASK_ID dir=$TASK_DIR"
```

Remember `TASK_ID`, `TASK_DIR` and `TASK_BRANCH` for the rest of the run.

### 0.3 task.md

Write the original brief verbatim to `$TASK_DIR/task.md` with the Write tool (not through a shell heredoc, so user text is never interpolated). Start the file with a heading `# <TASK_ID>` followed by a blank line, then the brief unchanged.

### 0.4 Isolation (auto-detect)

Invoke the `_workflow-worktree` fragment (contract in conventions section 10) with `NAME=$TASK_ID`, `BASE=<current HEAD>`, `MODE=new-branch`. It applies the rule from conventions section 6:

- If `git rev-parse HEAD` succeeds (a repository with at least one commit), isolation is `worktree`: the task runs in `$PROJECT_ROOT/.worktrees/$TASK_ID` on branch `$TASK_ID`, and `.worktrees/` plus `.tasks/` are added to `.git/info/exclude`.
- Otherwise isolation is `in-place`: `WORKTREE=$PROJECT_ROOT`, no branch is created, and later stages snapshot files before each wave.

Take `WORKTREE`, `BRANCH` and `ISOLATION` from the fragment's outputs. In in-place mode record `branch` and `worktree` as `null` and pass `worktree: none` to subagents. A dirty tree is reported to the user, never discarded.

### 0.5 Initialise state.json

Values go through environment variables only; never interpolate shell values into Python source.

```bash
set -euo pipefail
TASK_DIR="<TASK_DIR>" TASK_ID="<TASK_ID>" ISOLATION="<worktree|in-place>" \
BRANCH="<branch or empty for in-place>" WORKTREE_PATH="<worktree path or empty for in-place>" \
python3 -I -c '
import json, os, datetime
f = os.path.join(os.environ["TASK_DIR"], "state.json")
s = {
    "task_id": os.environ["TASK_ID"],
    "created": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "status": "planning",
    "isolation": os.environ["ISOLATION"],
    "branch": os.environ["BRANCH"] or None,
    "worktree": os.environ["WORKTREE_PATH"] or None,
    "phases": {},
}
json.dump(s, open(f, "w"), indent=2)
'
```

### 0.6 Project discovery

Build `DOCS_PATHS` from files that actually exist, using Glob (never list a missing file). Candidates, relative to `$PROJECT_ROOT`:

- `CLAUDE.md`, `AGENTS.md`
- `README*`, `CONTRIBUTING*`
- `docs/*.md` and `.agents/docs/*.md`

Always include `$PROJECT_ROOT/.agents/docs/workflow-conventions.md`. Convert every entry to an absolute path. If the brief clearly concerns one area, you may prune unrelated `docs/*.md` entries, but never drop the conventions document or `CLAUDE.md`/`AGENTS.md` when present. The stack itself is not assumed here; the researcher builds the discovered project profile (conventions section 7) and the planner takes gate commands only from it.

## Subagent invocation pattern

Try the named agent type first (`wf-researcher`, `wf-planner`, `wf-critique`). If the type is not registered in the current harness, fall back (conventions section 13): invoke the Agent tool with `subagent_type: "general-purpose"` and a prompt that begins with the literal body (without frontmatter) of `$PROJECT_ROOT/.claude/agents/wf-<role>.md`, followed by the per-invocation inputs block. Models: `sonnet` for wf-researcher and wf-planner, `opus` for wf-critique. Pass `project_root` to every agent.

## Step 1 - wf-researcher

Mark the phase started:

```bash
set -euo pipefail
TASK_DIR="<TASK_DIR>" python3 -I -c '
import json, os
f = os.path.join(os.environ["TASK_DIR"], "state.json"); s = json.load(open(f))
p = s["phases"].setdefault("research", {})
p.update({"status": "in_progress", "iter": p.get("iter", 0) + 1})
json.dump(s, open(f, "w"), indent=2)
'
```

Spawn one **wf-researcher**. Inputs: `task_dir`, `brief_path=$TASK_DIR/task.md`, `iteration` (1 on the first run), `critique_path` (only when `iteration` > 1), `project_root`, `worktree` (path or `none`). The agent writes `$TASK_DIR/research/spec.md`, touches only `research/`, and may call `AskUserQuestion` when truly blocked.

When it returns, verify `spec.md` exists and is non-empty, then:

```bash
set -euo pipefail
TASK_DIR="<TASK_DIR>" python3 -I -c '
import json, os
d = os.environ["TASK_DIR"]; f = os.path.join(d, "state.json"); s = json.load(open(f))
s["phases"]["research"].update({"status": "done", "spec_path": os.path.join(d, "research", "spec.md")})
json.dump(s, open(f, "w"), indent=2)
'
```

If the researcher asked the user questions and the answers shift the brief substantially, re-run it with the next `iteration` to fold them in. Do not proceed until `spec.md` exists.

## Step 2 - wf-planner

Mark the phase started (same pattern as Step 1, key `planning`, incrementing `iter`).

Spawn one **wf-planner**. Inputs: `task_dir`, `spec_path`, `brief` (the contents of `task.md`), `docs_paths` (from 0.6), `iteration`, `critique_path` (only when `iteration` > 1). The agent writes `index.md`, `00-overview.md`, `NN-<title>.md` parts, `waves.json` and `_open_issues.md` under `$TASK_DIR/plan/`.

When it returns, verify `plan/index.md` and `plan/waves.json` exist, then record `status=done` and `plan_index=$TASK_DIR/plan/index.md` in `phases.planning` using the same env-var pattern.

## Step 3 - wf-critique loop

Mark `phases.critique` as `in_progress` with `iter` incremented (same pattern).

Spawn one **wf-critique**. Inputs: `task_dir`, `plan_path=$TASK_DIR/plan/index.md`, `spec_path`, `brief`, `docs_paths`, `iteration`. The agent writes `$TASK_DIR/critique/critique.md` with a verdict of PASS or FAIL.

Read `critique.md` and branch on the verdict:

- **PASS**: set `phases.critique.status=pass` and top-level `status=planned` (env-var pattern). Go to Step 4.
- **FAIL**: set `phases.critique.status=fail`. Read the "Required revisions" list:
  - If any revision is tagged `[spec]` (the tag convention defined in wf-critique's "Required revisions before PASS"; untagged or `[plan]` revisions are plan-level), re-spawn **wf-researcher** with `iteration=k+1` and `critique_path=$TASK_DIR/critique/critique.md` to patch the spec, and update `phases.research` the same way as in Step 1.
  - Always re-spawn **wf-planner** with `iteration=k+1` and the same `critique_path` to amend the plan, then re-spawn **wf-critique** with `iteration=k+1`.
  - Repeat. The loop is capped at 5 critique iterations. If the verdict is still FAIL after the fifth, set top-level `status=failed`, and escalate to the user with the list of persistent issues. Do not continue silently.

## Step 4 - Report

Tell the user, concisely:

- `TASK_ID`, isolation mode (`worktree` or `in-place`) and the worktree path (or "in-place")
- Path to the plan index: `$TASK_DIR/plan/index.md`
- Path to the critique and its verdict: `$TASK_DIR/critique/critique.md` (PASS, after how many iterations)
- Wave count and maximum parallelism (read from `waves.json`)
- Open issues left as acceptable (from `plan/_open_issues.md`)
- Next step: `/execute-task <TASK_ID>`, in this or a separate session

## Rules

- Spec-level changes only through wf-researcher. Plan-level changes only through wf-planner. Critique never edits the plan or any implementation file.
- NEVER spawn wf-executor or wf-verifier in this command.
- Update `$TASK_DIR/state.json` at every phase transition so concurrent sessions can observe progress. This command owns the file; agents never modify it.
- Each task has its own directory and isolation, so several `/plan-task` runs in parallel are safe; the atomic `mkdir` prevents id collisions.
- Never commit or push from this command.
- If a subagent reports a fatal error, set that phase and the top-level status to `failed`, and stop with a clear message.
- All artifacts and chat output are English; code identifiers, paths and technical terms stay unchanged.
