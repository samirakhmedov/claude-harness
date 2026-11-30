---
description: Print a read-only table of all workflow tasks from .tasks/*/state.json (optionally one task in detail)
allowed-tools: Bash, Read, Glob
argument-hint: [TASK_ID]
model: haiku
---
> DEPRECATED: use /harness:status. This legacy command is removed in the cutover wave.


# task-status

Read-only status overview of the task workflow. It reads every `.tasks/*/state.json` under the project root and prints one table row per task. With a `TASK_ID` argument it prints that task's row plus its full `state.json`. This command never writes anything: no files are created, modified or deleted, and no state is changed.

## Steps

1. Resolve `PROJECT_ROOT` (conventions section 2): the nearest ancestor of the current directory, inclusive, that contains a `.claude/` directory; otherwise the current directory.

```bash
PROJECT_ROOT=$PWD
d=$PWD
while :; do
  if [ -d "$d/.claude" ]; then PROJECT_ROOT=$d; break; fi
  [ "$d" = "/" ] && break
  d=$(dirname "$d")
done
```

2. Set `TASK_ARG` to the first whitespace-separated token of this command's arguments, or to an empty string when there are none. Pass it as a single-quoted shell literal. The script rejects any value containing characters other than letters, digits and hyphens.

3. Run the reader below. It uses only the `python3` standard library (`json`, `glob`, `os`, `re`), receives every value through environment variables, and only reads files.

```bash
PROJECT_ROOT="$PROJECT_ROOT" TASK_ARG='<first token of arguments, or empty>' python3 -I - <<'PY'
import glob
import json
import os
import re

root = os.environ["PROJECT_ROOT"]
arg = os.environ.get("TASK_ARG", "").strip()
if arg and not re.fullmatch(r"[A-Za-z0-9-]+", arg):
    raise SystemExit("error: TASK_ID may contain only letters, digits and hyphens")

MISSING = "-"
PHASES = ["research", "planning", "critique", "execution", "verification", "flow_init", "flow_research", "flow_spec", "flow_build", "flow_release"]
HEADER = ["task", "status", "phases", "waves done/total", "critique", "verification", "isolation", "worktree"]


def cell(value):
    if value is None or value == "":
        return MISSING
    if isinstance(value, (dict, list)):
        value = json.dumps(value, sort_keys=True)
    return str(value).replace("|", "/").replace("\n", " ")


def phase_status(phases, name):
    info = phases.get(name) if isinstance(phases, dict) else None
    if isinstance(info, dict):
        return cell(info.get("status"))
    return cell(info)


def phase_summary(phases):
    if not isinstance(phases, dict):
        return MISSING
    out = []
    for name in PHASES:
        info = phases.get(name)
        if info is None:
            continue
        if isinstance(info, dict):
            text = str(info.get("status", MISSING))
            if "iter" in info:
                text += " (iter " + str(info["iter"]) + ")"
        else:
            text = str(info)
        out.append(name + " " + text)
    return cell("; ".join(out))


def waves(phases):
    info = phases.get("execution") if isinstance(phases, dict) else None
    if not isinstance(info, dict):
        return MISSING
    done, total = info.get("waves_done"), info.get("waves_total")
    if done is None and total is None:
        return MISSING
    return cell(done) + "/" + cell(total)


records = []
notes = []
for path in sorted(glob.glob(os.path.join(root, ".tasks", "*", "state.json"))):
    folder = os.path.basename(os.path.dirname(path))
    if folder == "_reviews":
        continue
    if arg and not (folder == arg or folder.startswith(arg + "-")):
        continue
    try:
        with open(path, encoding="utf-8") as fh:
            state = json.load(fh)
    except (OSError, ValueError) as exc:
        notes.append(folder + ": state.json unreadable (" + str(exc) + ")")
        state = {}
    if not isinstance(state, dict):
        notes.append(folder + ": state.json is not a JSON object")
        state = {}
    records.append((folder, state))

if not records:
    if arg:
        print("No task matching '" + arg + "' under .tasks/.")
    else:
        print("No tasks found under .tasks/.")
    raise SystemExit(0)

print("| " + " | ".join(HEADER) + " |")
print("|" + "---|" * len(HEADER))
for folder, state in records:
    phases = state.get("phases")
    row = [
        cell(state.get("task_id") or folder),
        cell(state.get("status")),
        phase_summary(phases),
        waves(phases),
        phase_status(phases, "critique"),
        phase_status(phases, "verification"),
        cell(state.get("isolation")),
        cell(state.get("worktree")),
    ]
    print("| " + " | ".join(row) + " |")

if arg and len(records) == 1:
    print()
    print(json.dumps(records[0][1], indent=2, sort_keys=True))

for note in notes:
    print("note: " + note)
PY
```

4. Print the script output as is. Do not write any file, and do not change any state.json.

## Notes

- Missing keys print `-`, so older minimal state files (for example `branch`, `status`, `phases` only) render without errors.
- The `_reviews` folder is skipped because it holds review artifacts, not tasks.
- Column meanings follow the state.json schema in the workflow conventions document (section 5): `critique` and `verification` show the phase status (`pass`, `fail`, `pass_with_deferred`, and so on), and `waves done/total` comes from the `execution` phase.
- This command never writes anything.
