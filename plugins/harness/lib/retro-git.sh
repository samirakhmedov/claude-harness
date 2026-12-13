# shellcheck shell=bash
# Retro collector "git": reads the history of every repository directly under the projects root,
# read-only, through the shared git_run helper (verbs log and rev-list only).
# Sourced by bin/harness-retro, never executed. Requires retro-common.sh to be loaded first. Bash 3.2
# compatible, Python 3.9 standard library only. Does no work when sourced.
#
# Bash functions:
#   retro_collect_git <out-dir>      writes <out-dir>/git.json: merges, reverts and fix commits that
#                                    follow a done task, per repository (sorted keys, compact JSON).

retro_collect_git() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
import datetime


def isolate_git_env():
    os.environ["GIT_CONFIG_GLOBAL"] = os.devnull
    os.environ["GIT_CONFIG_NOSYSTEM"] = "1"
    for name in ("GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT", "GIT_EXTERNAL_DIFF",
                 "GIT_PAGER", "GIT_DIR", "GIT_WORK_TREE"):
        os.environ.pop(name, None)


HASH_RE = r"^[0-9a-f]{40}$"
REVERT_RE = re.compile(r"This reverts commit ([0-9a-f]{7,40})")
FIX_RE = re.compile(r"^(?:[^:]*:\s+)?(?:fix|fixes|fixed|hotfix|bugfix)\b", re.I)
STAMP_FORMAT = "%Y-%m-%dT%H:%M:%SZ"


def valid_hash(value):
    return isinstance(value, str) and re.match(HASH_RE, value) is not None


def discover(root):
    if not os.path.isdir(root):
        return None
    try:
        entries = list_dir(root)
    except OSError:
        return []
    found = []
    for name, kind in entries:
        if kind != "dir":
            continue
        try:
            if os.path.lexists(os.path.join(root, name, ".git")):
                found.append(name)
        except OSError:
            continue
    return found


def read_history(repo):
    fmt = "--format=%x00%H%x00%P%x00%ct%x00%s%x00%b%x00"
    out = git_run(repo, "log", "--no-show-signature", "--name-only", fmt, "HEAD")
    tokens = out.split("\x00")
    if tokens and tokens[0].strip() == "":
        tokens = tokens[1:]
    commits = []
    by_hash = {}
    pos = 0
    while pos + 5 <= len(tokens):
        group = tokens[pos:pos + 6]
        pos += 6
        while len(group) < 6:
            group.append("")
        chash = group[0].strip()
        if not valid_hash(chash):
            continue
        try:
            ctime = int(group[2].strip())
        except ValueError:
            ctime = 0
        names = [ln.strip() for ln in group[5].splitlines() if ln.strip()]
        item = {
            "hash": chash,
            "parents": group[1].split(),
            "time": ctime,
            "subject": group[3].strip(),
            "body": group[4],
            "files": names,
        }
        commits.append(item)
        by_hash[chash] = item
    return commits, by_hash


def classify_error(text):
    if ("does not have any commits" in text or "bad default revision" in text
            or "ambiguous argument 'HEAD'" in text):
        return "empty", "no commits"
    if "dubious ownership" in text or "safe.directory" in text:
        return "unreadable", "ownership refused"
    if "not a git repository" in text:
        return "unreadable", "not a git repository"
    return "unreadable", "git refused"


def is_fix(subject):
    return FIX_RE.match(subject) is not None


def is_merge(item):
    return len(item["parents"]) >= 2


def is_revert(item):
    return REVERT_RE.search(item["body"]) is not None or item["subject"].startswith('Revert "')


def make_item(name, item):
    return {
        "commit": item["hash"],
        "time": item["time"],
        "subject": short(item["subject"], 120),
        "cite": "projects/%s@%s" % (name, item["hash"]),
    }


def sort_items(items):
    return sorted(items, key=lambda it: (int(it["time"]), it["commit"]))


def merge_items(name, commits):
    return sort_items([make_item(name, c) for c in commits if is_merge(c)])


def resolve_prefix(prefix, by_hash):
    if valid_hash(prefix):
        return prefix if prefix in by_hash else None
    matches = [h for h in by_hash if h.startswith(prefix)]
    if len(matches) == 1:
        return matches[0]
    return None


def revert_items(name, commits, by_hash, merge_to):
    items = []
    for c in commits:
        if not is_revert(c):
            continue
        found = REVERT_RE.search(c["body"])
        reverted = resolve_prefix(found.group(1), by_hash) if found else None
        entry = make_item(name, c)
        entry["reverted"] = reverted
        entry["reverted_task"] = merge_to.get(reverted) if reverted else None
        items.append(entry)
    return sort_items(items)


def read_tasks(repo):
    try:
        entries = list_dir(os.path.join(repo, ".tasks"))
    except OSError:
        return []
    out = []
    for task, kind in entries:
        if kind != "dir":
            continue
        path = os.path.join(repo, ".tasks", task, "state.json")
        try:
            text = read_text(path, 1048576)
            state = json.loads(text)
        except (RetroRefused, ValueError, OSError):
            continue
        if isinstance(state, dict):
            out.append((task, state, text))
    return sorted(out, key=lambda t: t[0])


def parse_instant(value):
    try:
        moment = datetime.datetime.strptime(value, STAMP_FORMAT)
    except (ValueError, TypeError):
        return None
    return int(moment.replace(tzinfo=datetime.timezone.utc).timestamp())


def cite_line(text):
    lines = text.splitlines()
    for marker in ('"merge"', '"release.close"'):
        for number, line in enumerate(lines):
            if marker in line:
                return number + 1
    return 1


def as_dict(value):
    return value if isinstance(value, dict) else {}


def task_record(repo, name, task, state, text, by_hash, commits):
    merge = as_dict(state.get("merge"))
    close = as_dict(as_dict(state.get("steps")).get("release.close"))
    instant = parse_instant(close.get("at"))
    target = merge.get("to")
    origin = merge.get("from")
    anchor = "none"
    anchor_commit = None
    after = set()
    files = None
    if valid_hash(target) and target in by_hash:
        try:
            after = set(git_run(repo, "rev-list", target + "..HEAD", "--").split())
            files = set()
            if valid_hash(origin) and origin in by_hash:
                span = git_run(repo, "rev-list", "--no-merges", origin + ".." + target, "--")
                for h in span.split():
                    if h in by_hash:
                        files.update(by_hash[h]["files"])
            anchor = "merge"
            anchor_commit = target
        except RetroRefused:
            after = set()
            files = None
    if anchor == "none" and instant is not None:
        anchor = "time"
        after = set(c["hash"] for c in commits if c["time"] > instant)
    record = {
        "task": task,
        "anchor": anchor,
        "anchor_commit": anchor_commit,
        "cite": "projects/%s/.tasks/%s/state.json:%d" % (name, task, cite_line(text)),
    }
    return {"record": record, "after": after, "files": files, "anchor": anchor}


def fix_items(name, commits_by_hash, parts):
    attributed = {}
    for task in sorted(parts):
        part = parts[task]
        if part["anchor"] == "none":
            continue
        for h in part["after"]:
            item = commits_by_hash.get(h)
            if item is None or is_merge(item) or is_revert(item):
                continue
            if not is_fix(item["subject"]):
                continue
            if part["anchor"] == "merge":
                if part["files"] is None or not (part["files"] & set(item["files"])):
                    continue
            attributed.setdefault(h, []).append(task)
    items = []
    for h in attributed:
        entry = make_item(name, commits_by_hash[h])
        entry["tasks"] = sorted(set(attributed[h]))
        items.append(entry)
    return sort_items(items)


def bucket(items):
    return {"count": len(items), "items": items}


def collect_project(root, name):
    repo = os.path.join(root, name)
    try:
        commits, by_hash = read_history(repo)
    except RetroRefused as exc:
        status, reason = classify_error(str(exc))
        return {
            "status": status,
            "reason": reason,
            "merges": bucket([]),
            "reverts": bucket([]),
            "fix_after_done": bucket([]),
            "tasks": [],
        }
    parts = {}
    merge_to = {}
    for task, state, text in read_tasks(repo):
        if state.get("status") != "done":
            continue
        target = as_dict(state.get("merge")).get("to")
        if valid_hash(target) and target not in merge_to:
            merge_to[target] = task
        parts[task] = task_record(repo, name, task, state, text, by_hash, commits)
    return {
        "status": "ok",
        "merges": bucket(merge_items(name, commits)),
        "reverts": bucket(revert_items(name, commits, by_hash, merge_to)),
        "fix_after_done": bucket(fix_items(name, by_hash, parts)),
        "tasks": [parts[t]["record"] for t in sorted(parts)],
    }


def main():
    root = os.environ.get("HARNESS_RETRO_ROOT_PROJECTS", "")
    isolate_git_env()
    names = discover(root)
    projects = {}
    for name in (names or []):
        projects[name] = collect_project(root, name)
    totals = {
        "projects": len(projects),
        "repos": len([p for p in projects.values() if p["status"] == "ok"]),
        "unreadable": len([p for p in projects.values() if p["status"] == "unreadable"]),
        "merges": sum(p["merges"]["count"] for p in projects.values()),
        "reverts": sum(p["reverts"]["count"] for p in projects.values()),
        "fix_after_done": sum(p["fix_after_done"]["count"] for p in projects.values()),
    }
    result = {
        "root": "absent" if names is None else "present",
        "totals": totals,
        "projects": projects,
    }
    write_fragment(sys.argv[1], "git", result)


try:
    main()
except SystemExit:
    raise
except Exception as exc:
    sys.stderr.write("retro-git: %s\n" % short(exc))
    sys.exit(1)
PYEOF
  retro_py "$PY" "$1"
}
