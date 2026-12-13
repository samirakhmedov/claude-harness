# shellcheck shell=bash
# Retro coverage collector: reports, per project, which evidence sources exist and how complete they are.
# Sourced by bin/harness-retro after retro-common.sh; never executed. Bash 3.2 compatible, Python 3.9
# standard library only. Does no work when sourced. The collector only lists directory names and takes
# the size of regular files; it never reads the content of a project file.
#
# Bash functions:
#   retro_collect_coverage <out_dir>   writes <out_dir>/coverage.json (the dispatch contract of the entry).
#   retro_coverage_check <json-file>   exits 0 when every project row names all 15 sources with a legal
#                                      value; prints one defect per line to stderr and exits 1 otherwise.
#                                      Accepts the fragment itself or an object holding it under "coverage".
#   retro_coverage_text                prints the Python text shared by both functions (mode switch).
#
# coverage.json keys:
#   schema            1
#   sources           the 15 source names, in a fixed order
#   values            ["present", "partial", "absent"]
#   roots             label -> present or absent, one entry per retro root variable
#   projects          project name -> {"sources": {name: value}, "parts": {source: {part: value}}}
#   transcript_limit  {"setting", "days", "source", "statement"}: the transcript retention limit
#
# Value rules: a file source is present when a matching regular file has a size above 0, partial when
# every matching file is empty, absent when none matches. Aggregating several instances (tasks, inbox
# directories, night directories, parts) gives absent for none or all absent, present when all are
# present, partial otherwise. git history is present when the repository has a commit, partial when it
# has none or cannot be listed, absent without a .git entry. Claude Code transcripts are partial at best
# because the retention limit of one day removes older sessions; they are never present.

retro_coverage_text() {
  cat <<'PYEOF'
SOURCES = (
    "state.json",
    "critique/*.md",
    "execution/decisions.md",
    "execution/unattended/",
    "verification/wave-*.md",
    "handoff/*.md",
    "release/retro.md",
    "research/needs-delta.md",
    "inbox files",
    ".harness/usage.tsv",
    ".harness/logs/",
    ".night/<date>/",
    "board card logs",
    "git history",
    "Claude Code transcripts",
)
VALUES = ("present", "partial", "absent")
PARTS = (
    ("execution/unattended/", ("STATUS.md", "PARKED.md", "driver.log", "stage streams")),
    (".night/<date>/", ("report.md", "spent.tsv", "smoke logs", "card streams")),
    ("inbox files", ("questions.md", "answers.md", "archive.md")),
)
TRANSCRIPT_LIMIT = {
    "setting": "cleanupPeriodDays",
    "days": 1,
    "source": ".claude/settings.json:7",
    "statement": "This repository keeps Claude Code transcripts for 1 day (cleanupPeriodDays 1, "
                 ".claude/settings.json:7); transcript coverage is therefore partial at best.",
}

WAVE_RE = re.compile(r"^wave-[0-9]+\.md$")
SMOKE_RE = re.compile(r"^smoke-.+\.log$")
STAGE_RE = re.compile(r"^(?!card-)[A-Za-z0-9][A-Za-z0-9_-]*(\.[0-9]{3,})?\.stdout\.jsonl(\.zst)?$")
CARD_RE = re.compile(r"^card-(.+?)(\.[0-9]{3,})?\.stdout\.jsonl(\.zst)?$")
DATE_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$")


def safe_list(path):
    try:
        return list_dir(path)
    except OSError:
        return []


def sizes(path, match):
    out = []
    for name, kind in safe_list(path):
        if kind != "file" or not match(name):
            continue
        try:
            out.append(os.lstat(os.path.join(path, name)).st_size)
        except OSError:
            continue
    return out


def file_value(size_list):
    if not size_list:
        return "absent"
    for size in size_list:
        if size > 0:
            return "present"
    return "partial"


def agg(values):
    if not values or all(v == "absent" for v in values):
        return "absent"
    if all(v == "present" for v in values):
        return "present"
    return "partial"


def exact(want):
    return lambda name: name == want


def md_name(name):
    return name.endswith(".md")


def any_name(name):
    return True


def wave_name(name):
    return WAVE_RE.match(name) is not None


def smoke_name(name):
    return SMOKE_RE.match(name) is not None


def stage_name(name):
    return STAGE_RE.match(name) is not None


def card_name(name):
    return CARD_RE.match(name) is not None


def sub_dirs(path):
    return [os.path.join(path, n) for n, kind in safe_list(path) if kind == "dir"]


def git_value(proj):
    try:
        os.lstat(os.path.join(proj, ".git"))
    except OSError:
        return "absent"
    try:
        text = git_run(proj, "rev-list", "--max-count=1", "--all")
    except RetroRefused:
        return "partial"
    if text.strip():
        return "present"
    return "partial"


def transcript_value(tpath):
    root = os.environ.get("HARNESS_RETRO_ROOT_CLAUDE", "")
    if not root:
        return "absent"
    cands = []
    for cand in (tpath, os.path.realpath(tpath)):
        if cand not in cands:
            cands.append(cand)
    for cand in cands:
        enc = re.sub(r"[^A-Za-z0-9]", "-", cand)
        for name, kind in safe_list(os.path.join(root, enc)):
            if kind == "file" and name.endswith(".jsonl"):
                return "partial"
    return "absent"


def project_row(proj, tpath):
    tasks_dir = os.path.join(proj, ".tasks")
    tasks = [os.path.join(tasks_dir, n) for n, kind in safe_list(tasks_dir)
             if kind == "dir" and not n.startswith(".") and not n.startswith("_")]
    inst = {}
    part_inst = {}

    def add(src, val):
        inst.setdefault(src, []).append(val)

    def add_part(src, part, val):
        part_inst.setdefault(src, {}).setdefault(part, []).append(val)

    for task in tasks:
        add("state.json", file_value(sizes(task, exact("state.json"))))
        add("critique/*.md", file_value(sizes(os.path.join(task, "critique"), md_name)))
        add("handoff/*.md", file_value(sizes(os.path.join(task, "handoff"), md_name)))
        add("execution/decisions.md",
            file_value(sizes(os.path.join(task, "execution"), exact("decisions.md"))))
        add("release/retro.md", file_value(sizes(os.path.join(task, "release"), exact("retro.md"))))
        add("research/needs-delta.md",
            file_value(sizes(os.path.join(task, "research"), exact("needs-delta.md"))))
        add("verification/wave-*.md",
            file_value(sizes(os.path.join(task, "verification"), wave_name)))
        unat = os.path.join(task, "execution", "unattended")
        vals = []
        for part in ("STATUS.md", "PARKED.md", "driver.log"):
            val = file_value(sizes(unat, exact(part)))
            add_part("execution/unattended/", part, val)
            vals.append(val)
        val = file_value(sizes(unat, stage_name))
        add_part("execution/unattended/", "stage streams", val)
        vals.append(val)
        add("execution/unattended/", agg(vals))

    inbox_dirs = [os.path.join(t, "inbox") for t in tasks]
    inbox_dirs.append(os.path.join(proj, "board", "inbox"))
    board_dirs = [os.path.join(proj, "board")]
    for task in tasks:
        tboard = os.path.join(task, "board")
        if os.path.isdir(tboard):
            inbox_dirs.append(os.path.join(tboard, "inbox"))
            board_dirs.append(tboard)
    for idir in inbox_dirs:
        vals = []
        for part in ("questions.md", "answers.md", "archive.md"):
            val = file_value(sizes(idir, exact(part)))
            add_part("inbox files", part, val)
            vals.append(val)
        add("inbox files", agg(vals))
    for bdir in board_dirs:
        add("board card logs", file_value(sizes(os.path.join(bdir, "cards"), md_name)))

    harness = os.path.join(proj, ".harness")
    add(".harness/usage.tsv", file_value(sizes(harness, exact("usage.tsv"))))
    add(".harness/logs/", file_value(sizes(os.path.join(harness, "logs"), any_name)))

    night = os.path.join(proj, ".night")
    for ndir in sub_dirs(night):
        if DATE_RE.match(os.path.basename(ndir)) is None:
            continue
        vals = []
        for part, match in (("report.md", exact("report.md")), ("spent.tsv", exact("spent.tsv")),
                            ("smoke logs", smoke_name), ("card streams", card_name)):
            val = file_value(sizes(ndir, match))
            add_part(".night/<date>/", part, val)
            vals.append(val)
        add(".night/<date>/", agg(vals))

    row = {}
    for src in SOURCES:
        row[src] = agg(inst.get(src, []))
    row["git history"] = git_value(proj)
    row["Claude Code transcripts"] = transcript_value(tpath)
    parts = {}
    for src, names in PARTS:
        parts[src] = {}
        for part in names:
            parts[src][part] = agg(part_inst.get(src, {}).get(part, []))
    return row, parts


def build_object():
    roots = {}
    for label, env in ROOT_ENV:
        val = os.environ.get(env, "")
        roots[label] = "present" if val and os.path.isdir(val) else "absent"
    projects = {}
    base = os.environ.get("HARNESS_RETRO_ROOT_PROJECTS", "")
    if base:
        for name, kind in safe_list(base):
            if kind != "dir" or name.startswith("."):
                continue
            row, parts = project_row(os.path.join(base, name), os.path.join(base, name))
            projects[name] = {"sources": row, "parts": parts}
    return {
        "schema": 1,
        "sources": list(SOURCES),
        "values": list(VALUES),
        "roots": roots,
        "projects": projects,
        "transcript_limit": TRANSCRIPT_LIMIT,
    }


def check_object(obj):
    if isinstance(obj, dict) and "projects" not in obj and isinstance(obj.get("coverage"), dict):
        obj = obj["coverage"]
    projects = obj.get("projects") if isinstance(obj, dict) else None
    if not isinstance(projects, dict):
        return ["no projects table"]
    defects = []
    for proj in sorted(projects):
        label = short(proj)
        row = projects[proj]
        sources = row.get("sources") if isinstance(row, dict) else None
        if not isinstance(sources, dict):
            defects.append("%s: sources is not an object" % label)
            continue
        for name in SOURCES:
            if name not in sources:
                defects.append("%s: missing source %s" % (label, name))
                continue
            if sources[name] not in VALUES:
                defects.append("%s: bad value for %s" % (label, name))
    return defects


def load_for_check(path):
    try:
        fh = open_ro(path)
        try:
            return True, json.load(fh)
        finally:
            fh.close()
    except (RetroRefused, OSError, ValueError):
        return False, None


def report(defects):
    for line in defects:
        sys.stderr.write(line + "\n")


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode not in ("collect", "check") or len(sys.argv) < 3:
        sys.stderr.write("usage: collect <out_dir> | check <json-file>\n")
        sys.exit(2)
    try:
        if mode == "collect":
            obj = build_object()
            defects = check_object(obj)
            if defects:
                report(defects)
                sys.exit(1)
            write_fragment(sys.argv[2], "coverage", obj)
        else:
            ok, obj = load_for_check(sys.argv[2])
            if not ok:
                report(["unreadable or invalid JSON"])
                sys.exit(1)
            defects = check_object(obj)
            if defects:
                report(defects)
                sys.exit(1)
    except (RetroRefused, OSError) as exc:
        sys.stderr.write(short(exc) + "\n")
        sys.exit(1)


main()
PYEOF
}

retro_collect_coverage() {
  retro_py "$(retro_coverage_text)" collect "$1"
}

retro_coverage_check() {
  retro_py "$(retro_coverage_text)" check "$1"
}
