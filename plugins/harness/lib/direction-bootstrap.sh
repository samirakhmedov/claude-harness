# shellcheck shell=bash
# Bootstrap module of harness-direction: drafts the first direction pages of an existing project from the census of
# its tracked files and from its past task artefacts. It builds candidate pages in a temporary directory and writes
# them only through `page write`, so it never writes a page itself; it calls no network or model. Sourced by
# bin/harness-direction; never executed.
# Sourcing only defines functions. Bash 3.2 compatible, Python 3.11 standard library only.
#
# Functions:
#   direction_bootstrap <original arguments>
#       the module entry; serves bootstrap. It needs the lookup functions of bin/harness-direction
#       (direction_tree_path, direction_project_dir, direction_pages_dir, direction_scan_pages, direction_bad_usage,
#       direction_tool_absent); call it plainly, so that errexit stays on.
#
# bootstrap --tree DIR [--project-dir DIR]
#   Drafts a page <tree>/<pages dir>/<aspect-id>.md for each aspect that has something to say. The pages dir is the
#   one the project of --project-dir configures, else docs/direction.
#   Census entries: one per census field in ## Decision points, with state inferred, source census, field and value.
#   A field with an unreadable item is left out. The census reads the files of the git index only.
#   Artefact inputs: specs/architecture.md, specs/code-style.md, specs/testing.md, execution/decisions.md and
#   research/answers.md of each directory of <root>/.tasks (names that start with . or _ or name a secret path are
#   skipped), and inbox/archive.md of a directory whose answers hold an inbox line, to look up its point. <root> is
#   what harness-root prints for the tree. Every artefact is read before any is used.
#   Owner answers: a list item of research/answers.md, with its indented lines, is an owner answer when it is an
#   inbox line "- <question id> (<date>): <text>", or when the heading above it (level 2 or deeper) speaks of
#   answers or owner decisions and does not deny it or name another author. Nothing else is one.
#   Placement of an answer: the point of the archived question, else the first point reference of the text, gives a
#   decided entry by owner in ## Decision points, with the chosen option label as rule and its stated field value.
#   Without a point, each spec document of the task that cites research/answers.md:<line> of the item gives a
#   decided entry in ## Direction of its aspect. Else the item is reported unmapped.
#   Statements, all inferred: rows of the stack, rule, gate and test level tables of the spec documents, and the
#   blocks of execution/decisions.md that name a point.
#   Merge: one entry per aspect and entry id; decided beats inferred, then the newer one wins (answer date, task
#   directory, line). A census entry whose id is decided is left out when field and value agree, else it is renamed
#   <entry-id>-in-code.
#   Existing pages: an approved or not-applicable page and a draft of another drafter are left as they are. A draft
#   with drafted_by bootstrap is rebuilt; its superseded entries are carried over line for line, and a new entry
#   with the id of a carried one is left out. A page gets no candidate without a new entry.
#   Page: approval draft, specialist none, governs ["**"], drafted_by bootstrap. Entries are added in order while
#   the page stays within the page_size_limit of its aspect and the byte limit of a page.
#   A member or entry that holds a secret or a secret path is left out and never echoed.
#
# Output on stdout, only after a successful write, grouped in this order and sorted within a group:
#   written <pages dir>/<aspect-id>.md
#   kept <pages dir>/<aspect-id>.md: approved | not-applicable | draft by <drafted_by>
#   ask-inferred <aspect-id>#<entry-id>: <value JSON, else rule, else body> (source: <source>)
#       the new inferred entries of the points whose level is ask
#   older <path>:<line> <aspect-id>#<entry-id>
#   unmapped <path>:<line> | <path>: <count> blocks name no point
#   withheld census <field> | <path>:<line>
#   omitted <aspect-id>: <n> entries over the page size limit
#
# Exit codes: 0 written or nothing to write; 1 a manifest is unreadable (the other pages are written), `page write`
# refused the candidates, or git or jq is absent (a DEFERRED line); 2 usage, missing, refused or unreadable input
# (a tree that is no git checkout and a page that does not parse included) or a failed write. An artefact that is
# present but cannot be read (not a regular file, outside .tasks, protected, too long or not UTF-8) is such an
# input: each one is named on stderr as "unreadable artefact: <path>", nothing is written and the status is 2.
# Errors go to stderr as "harness-direction: bootstrap: <message>"; the lookup functions, the census and
# `page write` report their own.
# Environment: HARNESS_DIRECTION_SELF_ROOT (plugin root, required). HARNESS_DIRECTION_DATA_ROOT is read by the
# aspects loader, HARNESS_PROJECT_ROOT by harness-root, TMPDIR names the place of the temporary directory.
# Contract: lib/portable.sh is sourced first; the caller provides HARNESS_DIRECTION_SELF_ROOT. Python runs
# through retro_py and files are opened with open_ro, both from lib/retro-common.sh.

direction_bootstrap() {
  local orig candidates extra
  local tree="" project_arg="" project="" pages="" aspects="" census="" root="" tmp="" py="" file=""
  local rc=0 census_rc=0
  orig=("$@")
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --tree | --project-dir)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          direction_bad_usage "bootstrap: $1 needs a directory"
        fi
        case "$1" in
          --tree)
            [ -z "$tree" ] || direction_bad_usage "bootstrap: repeated option: $1"
            tree="$2"
            ;;
          --project-dir)
            [ -z "$project_arg" ] || direction_bad_usage "bootstrap: repeated option: $1"
            project_arg="$2"
            ;;
        esac
        shift 2
        ;;
      -*) direction_bad_usage "bootstrap: unknown option: $1" ;;
      *) direction_bad_usage "bootstrap: unexpected operand" ;;
    esac
  done
  [ -n "$tree" ] || direction_bad_usage "bootstrap: --tree is required"

  tree="$(direction_tree_path "$tree")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  if [ -n "$project_arg" ]; then
    project="$(direction_project_dir --project-dir "$project_arg")" || rc=$?
    [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
    [ "$rc" -eq 0 ] || return "$rc"
  fi
  pages="$(direction_pages_dir "$tree" "$project")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  h_have git || direction_tool_absent git "${orig[@]}"
  # Called for its refusals: a linked, unreadable or secret page stops the run before anything is read.
  direction_scan_pages "$tree" "$pages" >/dev/null || return 2

  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-census.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-aspects.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-page.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-context.sh" || return 2
  aspects="$(direction_aspects_load "$tree")" || return 2

  census="$(direction_census_run "$tree")" || census_rc=$?
  # Status 1 with a document is an unreadable manifest; without one the census failed.
  case "$census_rc" in
    0 | 1) ;;
    *) return 2 ;;
  esac
  if [ -z "$census" ]; then
    echo "harness-direction: bootstrap: the census failed" >&2
    return 2
  fi
  root="$("$HARNESS_DIRECTION_SELF_ROOT/bin/harness-root" --cwd "$tree")" || return 2

  # From here on every path out of the function removes the temporary directory, so no command may trip errexit.
  tmp="$(h_mktemp_dir direction-bootstrap)" || return 2
  if ! printf '%s\n' "$census" >"$tmp/census.json"; then
    echo "harness-direction: bootstrap: cannot write the census" >&2
    rm -rf -- "$tmp"
    return 2
  fi

  IFS= read -r -d '' py <<'PYEOF' || true
BOOTSTRAP_AUTHOR = "bootstrap"
# {aspect id: aspect} of the loaded data, in document order; filled by main.
BOOTSTRAP_ASPECTS = {}
BOOTSTRAP_HEADINGS = {section: heading for heading, section in PAGE_SECTIONS.items()}
# The groups of the report in output order. Each is a set of whole lines, except ask-inferred, which maps
# (aspect id, entry id) to its line, because it is sorted by point and not by text.
BOOTSTRAP_GROUPS = ("written", "kept", "ask-inferred", "older", "unmapped", "withheld", "omitted")
# census field, aspect, entry id, body (None: the title of the decision point), an empty list is a statement
BOOTSTRAP_CENSUS = (
    ("languages", "architecture-and-stack", "language", None, True),
    ("frameworks", "architecture-and-stack", "framework", None, False),
    ("dependencies", "architecture-and-stack", "dependencies", None, True),
    ("modules", "architecture-and-stack", "modules", None, True),
    ("top_level_dirs", "architecture-and-stack", "top-level-directories", None, True),
    ("build_plugins", "architecture-and-stack", "build-plugins", None, True),
    ("platform_targets", "architecture-and-stack", "platform-targets", None, True),
    ("build_settings", "architecture-and-stack", "build-settings", "Build settings.", False),
    ("tests", "quality-and-testing", "existing-tests", "Existing tests.", False),
    ("ci", "build-release-and-operations", "existing-ci", "Existing CI.", False),
)


# The artefacts of a task directory, in the order in which they are checked.
BOOTSTRAP_DOCUMENTS = (
    "specs/architecture.md", "specs/code-style.md", "specs/testing.md", "execution/decisions.md",
    "research/answers.md",
)
# The spec documents, whose tables are read and which may cite an owner answer, with the aspect of each.
BOOTSTRAP_SPECS = (
    ("specs/architecture.md", "architecture-and-stack"),
    ("specs/code-style.md", "code-style"),
    ("specs/testing.md", "quality-and-testing"),
)
# document, heading (None: any), first header cell, further header cells, section, entry id prefix, body
BOOTSTRAP_TABLES = (
    ("specs/architecture.md", "## Stack and technologies", "technology", ("version",), "direction", "stack",
     "Stack: {technology}. Version: {version}."),
    ("specs/code-style.md", None, "rule_id", ("scope glob", "rule"), "rules", "rule", "Applies to: {scope glob}"),
    ("specs/testing.md", "## Discovered gates", "check", ("command",), "direction", "gate",
     "Gate: {check}. Command: {command}"),
    ("specs/testing.md", "## Test levels", "level", ("scope",), "direction", "level",
     "Test level: {level}. Scope: {scope}"),
)
# A point reference in free text; a URL anchor or a path fragment is not one.
POINT_REF = re.compile(r"(?<![A-Za-z0-9_./#?&=%-])" + ROW_POINT.pattern + r"(?![A-Za-z0-9_#-])")
# The line that `harness-inbox apply` appends for an answer of the owner.
ANSWER_INBOX = re.compile(r"- ([A-Za-z0-9][A-Za-z0-9._-]*-Q[0-9]+) \(([0-9]{4}-[0-9]{2}-[0-9]{2})\): ?")
ANSWER_HEADING = re.compile(r"##+[ \t]+(.*)")
ANSWER_SECTION = re.compile(r"\banswered\b|\banswers\b|\bowner (answer|decision)s?\b", re.IGNORECASE)
ANSWER_NOT_OWNER = re.compile(
    r"\bnot\b|\bno owner\b|\bassum|\bopen\b|\borchestrator\b|\bclaude\b|\bunanswered\b", re.IGNORECASE)
TABLE_SEPARATOR = re.compile(r"\|[ \t:|-]+")
DECISION_HEADING = re.compile(r"## D-([0-9]+)(.*)")
DECISION_LINE = re.compile(r"(?:- )?Decision:[ \t]*(.*)")


def make_entry(aspect, ident, section, state, source, body, by=None, rule=None, check=None, field=None,
               value=None, date=None, task="", line=0, path=""):
    """One new entry of a page. date, task, line and path (relative to the root) name the artefact it comes from."""
    return {
        "aspect": aspect, "ident": ident, "section": section, "state": state, "source": source, "body": body,
        "by": by, "rule": rule, "check": check, "field": field, "value": value,
        "date": date, "task": task, "line": line, "path": path,
    }


def clean(text):
    return PAGE_CONTROL.sub(" ", text).strip()


def head_lines(aspect):
    return [
        "---",
        "aspect: %s" % aspect["id"],
        "level: %s" % aspect["level"],
        "approval: draft",
        "specialist: none",
        'governs: ["**"]',
        "drafted_by: %s" % BOOTSTRAP_AUTHOR,
        "---",
    ]


def render(entry):
    lines = ["### %s" % entry["ident"]]
    for key in ("state", "source", "by", "rule", "check", "field"):
        if entry[key] is not None:
            lines.append("- %s: %s" % (key, entry[key]))
    if entry["value"] is not None:
        lines.append("- value: %s" % json.dumps(entry["value"], ensure_ascii=False))
    lines.append(entry["body"])
    return lines


def withheld(entry):
    """True when the entry holds a secret or a secret path. `page write` would refuse every candidate for one."""
    probe = head_lines(BOOTSTRAP_ASPECTS[entry["aspect"]])
    probe += ["# x", "", BOOTSTRAP_HEADINGS[entry["section"]], ""] + render(entry)
    problems = page_parse(("\n".join(probe) + "\n").encode("utf-8", "replace"))[2]
    rules = {rule for _, rule, _ in problems}
    if rules.intersection(("page-secret", "page-secret-path")):
        return True
    if rules.intersection(PAGE_PARSE_RULES):
        raise PageInputError("cannot render an entry")
    return False


def point_of(aspect, ident):
    return next((point for point in aspect["decision_points"] if point["id"] == ident), None)


def census_members(field, items):
    """The value of a census field: census order, without duplicates and empty names."""
    members = {}
    for item in items:
        if not item["name"]:
            continue
        if field in PAGE_PAIR_FIELDS:
            member = {"name": item["name"], "value": "" if item["value"] is None else item["value"]}
        else:
            member = item["name"]
        members.setdefault(json.dumps(member, sort_keys=True), member)
    return list(members.values())


def census_entries(census, aspects_by_id, report):
    entries = []
    for field, aspect_id, ident, body, states_empty in BOOTSTRAP_CENSUS:
        aspect = aspects_by_id.get(aspect_id)
        items = census[field]
        # An unreadable manifest leaves the field incomplete, so nothing is said about it.
        if aspect is None or any(item["state"] == "unreadable" for item in items):
            continue
        members = census_members(field, items)
        # Without a single source file an empty list says nothing about the project.
        if not members and not (states_empty and census["languages"]):
            continue
        if body is None:
            point = point_of(aspect, ident)
            if point is None:
                raise PageInputError("the aspect data has no decision point %s#%s" % (aspect_id, ident))
            body = clean(point["title"]) + "."

        def entry(value):
            return make_entry(aspect_id, ident, "decision-points", "inferred", "census", body,
                              field=field, value=value)

        kept = [member for member in members if not withheld(entry([member]))]
        if len(kept) != len(members):
            report["withheld"].add("withheld census %s" % field)
            if not kept:
                continue
        whole = entry(kept)
        if withheld(whole):
            report["withheld"].add("withheld census %s" % field)
            continue
        entries.append(whole)
    return entries


def load_split_cells(self_root):
    """split_cells, compiled from the Python text of harness-project: the one reader of a table row."""
    try:
        with open(os.path.join(self_root, "bin", "harness-project"), "r", encoding="utf-8") as fh:
            lines = fh.read().split("\n")
        start = next(index for index, line in enumerate(lines) if line.endswith("<<'PYEOF'")) + 1
        module = ast.parse("\n".join(lines[start:lines.index("PYEOF", start)]))
        found = [node for node in module.body if isinstance(node, ast.FunctionDef) and node.name == "split_cells"]
        if len(found) != 1:
            raise ValueError("not exactly one definition")
        scope = {}
        exec(compile(ast.Module(body=found, type_ignores=[]), "harness-project", "exec"), scope)
    except (OSError, ValueError, SyntaxError, StopIteration, RecursionError):
        raise PageInputError("cannot load the cell splitter of harness-project")
    return scope["split_cells"]


def slug(value, line):
    text = re.sub(r"[^a-z0-9]+", "-", value.lower()).strip("-")[:48].strip("-")
    return text or "l%d" % line


def artefact_path(name, document):
    return ".tasks/%s/%s" % (name, document)


def artefact_read(base, relative):
    """(readable, text) of the artefact <base>/<relative>; the text is None when nothing is there."""
    path = os.path.join(base, relative)
    try:
        info = os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        return True, None
    except OSError:
        return False, None
    if not stat.S_ISREG(info.st_mode):
        return False, None
    # A linked parent directory must not lead out of .tasks or to a protected file.
    top, real = os.path.realpath(base), os.path.realpath(path)
    if os.path.commonpath((top, real)) != top or secret_path(os.path.relpath(real, top)):
        return False, None
    try:
        with open_ro(real) as fh:
            data = fh.read(PAGE_LIMIT + 1)
        if len(data) > PAGE_LIMIT:
            return False, None
        return True, data.decode("utf-8-sig")
    except (OSError, RetroRefused, UnicodeDecodeError):
        return False, None


def answer_items(text):
    """[(first line, last line, heading above, lines)] of the list items of an answers file, counted from 1."""
    lines = page_lines(text)
    items = []
    heading = ""
    index = 0
    while index < len(lines):
        match = ANSWER_HEADING.match(lines[index])
        if match:
            heading = match.group(1)
        end = index + 1
        if lines[index].startswith("- "):
            while end < len(lines) and lines[end].startswith((" ", "\t")):
                end += 1
            items.append((index + 1, end, heading, lines[index:end]))
        index = end
    return items


def artefact_scan(root):
    """[(directory name, {document: text}, archive blocks)] of the tasks below <root>/.tasks. Every artefact is
    read before any is used; each one that cannot be read is named, and then the run ends."""
    base = os.path.join(root, ".tasks")
    unreadable = []
    names = []
    try:
        names = sorted(os.listdir(base))
    except FileNotFoundError:
        pass
    except OSError:
        unreadable.append(".tasks")
    tasks = []
    for name in names:
        folder = os.path.join(base, name)
        if name.startswith((".", "_")) or secret_path(name) or PAGE_CONTROL.search(name) or not os.path.isdir(folder):
            continue
        texts = {}
        for document in BOOTSTRAP_DOCUMENTS:
            readable, text = artefact_read(base, "%s/%s" % (name, document))
            if not readable:
                unreadable.append(artefact_path(name, document))
            elif text is not None:
                texts[document] = text
        blocks = []
        # The archive only serves to look up the point of an inbox answer.
        if any(ANSWER_INBOX.match(item[3][0]) for item in answer_items(texts.get("research/answers.md", ""))):
            readable, text = artefact_read(base, "%s/inbox/archive.md" % name)
            if not readable:
                unreadable.append(artefact_path(name, "inbox/archive.md"))
            elif text is not None:
                blocks = record_blocks(folder)
        tasks.append((name, texts, blocks))
    if unreadable:
        for path in unreadable:
            sys.stderr.write("harness-direction: bootstrap: unreadable artefact: %s\n" % page_shown(path))
        sys.exit(2)
    return tasks


def keep_entry(entry, report, found, cut=False):
    """Appends an artefact entry to found unless it holds a secret or a secret path; cut shortens its body."""
    refused = withheld(entry)
    if cut and not refused:
        # The uncut body is tested first, because the cut can shorten a secret so that no test sees it. The cut
        # body is tested again, because the cut can turn a harmless path into a protected one.
        entry["body"] = entry["body"][:400].rstrip(" ")
        refused = withheld(entry)
    if refused:
        report["withheld"].add("withheld %s:%d" % (page_shown(entry["path"]), entry["line"]))
    else:
        found.append(entry)


def first_point(text, aspects_by_id):
    """The first point reference of a text whose aspect is loaded, else None."""
    points = (match.group(0) for match in POINT_REF.finditer(text))
    return next((point for point in points if point.split("#")[0] in aspects_by_id), None)


def answer_choice(block, point, text):
    """(rule, field, value) of an owner answer to a point: the option of the archive block that the answer starts
    with, else the text of the answer."""
    named = None if block is None else proof_named(block, point)
    if named is None:
        return text, None, None
    labels, _, stated = named
    label = max((item for item in labels if text.startswith(item)), key=len, default="")
    rest = text[len(label):]
    if not label or (rest and rest[0].isalnum()):
        return text, None, None
    chosen = [item for name, item in zip(labels, stated) if name == label]
    if None in chosen or any(item != chosen[0] for item in chosen):
        return label, None, None
    return (label,) + chosen[0]


def answer_entries(name, texts, blocks, aspects_by_id, report, found):
    path = artefact_path(name, "research/answers.md")
    cite = re.compile(r"(?<![A-Za-z0-9_./-])(?:\.tasks/%s/)?research/answers\.md:([0-9]+)(?![0-9]|-[0-9])"
                      % re.escape(name))
    cited = [(aspect_id, [int(number) for number in cite.findall(texts.get(document, ""))])
             for document, aspect_id in BOOTSTRAP_SPECS if aspect_id in aspects_by_id]
    # The last block of a question id wins.
    asked = dict(blocks)
    for start, end, heading, lines in answer_items(texts.get("research/answers.md", "")):
        inbox = ANSWER_INBOX.match(lines[0])
        if inbox is None and (ANSWER_SECTION.search(heading) is None or ANSWER_NOT_OWNER.search(heading)):
            continue
        parts = [lines[0][inbox.end() if inbox else len("- "):]]
        parts += [line.strip() for line in lines[1:] if line.strip()]
        text = clean(" ".join(parts))
        if not text:
            continue
        block = asked.get(inbox.group(1)) if inbox else None
        point = None if block is None else record_asked(block)
        if point is None or point.split("#")[0] not in aspects_by_id:
            point = first_point(text, aspects_by_id)

        def entry(aspect_id, ident, section, **fields):
            return make_entry(aspect_id, ident, section, "decided", "%s:%d" % (path, start),
                              "Owner answer: %s" % text, by="owner", date=inbox.group(2) if inbox else None,
                              task=name, line=start, path=path, **fields)

        if point is not None:
            aspect_id, ident = point.split("#")
            rule, field, value = answer_choice(block, point, text)
            keep_entry(entry(aspect_id, ident, "decision-points", rule=rule, field=field, value=value),
                       report, found)
            continue
        citing = [aspect_id for aspect_id, numbers in cited if any(start <= number <= end for number in numbers)]
        for aspect_id in citing:
            ident = "answer-%s-l%d" % (slug(name, start), start)
            keep_entry(entry(aspect_id, ident, "direction"), report, found)
        if not citing:
            report["unmapped"].add("unmapped %s:%d" % (page_shown(path), start))


def markdown_tables(text):
    """[(# or ## heading above, [(line number, stripped row)])] of the tables outside fenced code."""
    tables = []
    heading = ""
    fence = None
    rows = None
    for number, line in enumerate(page_lines(text), 1):
        if fence is not None:
            match = PAGE_FENCE.fullmatch(line.rstrip(" \t"))
            if match and match.group(1)[0] == fence[0] and len(match.group(1)) >= len(fence):
                fence = None
            continue
        row = line.strip()
        if row.startswith("|"):
            if rows is None:
                rows = []
                tables.append((heading, rows))
            rows.append((number, row))
            continue
        rows = None
        if line.startswith(("# ", "## ")):
            heading = line.rstrip()
            continue
        opening = PAGE_FENCE.match(line)
        if opening:
            fence = opening.group(1)
    return tables


def table_entries(name, texts, aspects_by_id, split_cells, report, found):
    def cells_of(row):
        return split_cells(row[1:-1] if len(row) >= 2 and row.endswith("|") else row[1:])

    for document, aspect_id in BOOTSTRAP_SPECS:
        if document not in texts or aspect_id not in aspects_by_id:
            continue
        path = artefact_path(name, document)
        for heading, rows in markdown_tables(texts[document]):
            if len(rows) < 2 or not TABLE_SEPARATOR.fullmatch(rows[1][1]):
                continue
            header = [clean(cell) for cell in cells_of(rows[0][1])]
            shape = next((
                item for item in BOOTSTRAP_TABLES
                if item[0] == document and item[1] in (None, heading) and header[0] == item[2]
                and all(column in header for column in item[3])
            ), None)
            if shape is None:
                continue
            _, _, key, columns, section, prefix, body = shape
            for number, row in rows[2:]:
                cells = cells_of(row)
                named = {}
                if len(cells) >= len(header):
                    named = {column: clean(cells[header.index(column)]) for column in (key,) + columns}
                # A short row and a rule without its text say nothing.
                if not named or (section == "rules" and not named["rule"]):
                    report["unmapped"].add("unmapped %s:%d" % (page_shown(path), number))
                    continue
                entry = make_entry(
                    aspect_id, "%s-%s" % (prefix, slug(named[key], number)), section, "inferred",
                    "%s:%d" % (path, number), body.format_map(named), task=name, line=number, path=path)
                if section == "rules":
                    entry.update(rule=named["rule"], check="none exists yet")
                keep_entry(entry, report, found, cut=True)


def decision_entries(name, text, aspects_by_id, report, found):
    path = artefact_path(name, "execution/decisions.md")
    blocks = []
    block = None
    for number, line in enumerate(page_lines(text), 1):
        if line.startswith("## "):
            heading = DECISION_HEADING.match(line)
            block = [line] if heading else None
            if heading:
                blocks.append((number, heading, block))
        elif block is not None:
            block.append(line)
    unnamed = 0
    for number, heading, lines in blocks:
        point = first_point("\n".join(lines), aspects_by_id)
        if point is None:
            unnamed += 1
            continue
        said = next((match.group(1) for match in map(DECISION_LINE.match, lines) if match), "")
        title = heading.group(2).strip(" \t:-\u2013\u2014")
        said = clean(said) or clean(title) or "D-%s" % heading.group(1)
        keep_entry(make_entry(
            point.split("#")[0], "decision-%s-%s" % (slug(name, number), heading.group(1)), "decision-points",
            "inferred", "%s:%d" % (path, number), "Decision: %s" % said, task=name, line=number, path=path),
            report, found)
    if unnamed:
        report["unmapped"].add("unmapped %s: %d blocks name no point" % (page_shown(path), unnamed))


def artefact_entries(root, aspects_by_id, self_root, report):
    """The entries of the past artefacts below the root, newest first."""
    split_cells = load_split_cells(self_root)
    found = []
    for name, texts, blocks in artefact_scan(root):
        answer_entries(name, texts, blocks, aspects_by_id, report, found)
        table_entries(name, texts, aspects_by_id, split_cells, report, found)
        decision_entries(name, texts.get("execution/decisions.md", ""), aspects_by_id, report, found)
    # One total order, so that a dated answer is newer than anything undated.
    return sorted(found, key=lambda e: (e["date"] or "", e["task"], e["line"], e["path"], e["aspect"], e["ident"]),
                  reverse=True)


def merge_entries(census_list, artefact_list, report):
    """One entry per (aspect, entry id): the census entries, then the decided and the inferred artefact entries."""
    winners = {}
    for state in ("decided", "inferred"):
        for entry in artefact_list:
            if entry["state"] != state:
                continue
            point = (entry["aspect"], entry["ident"])
            winner = winners.setdefault(point, entry)
            if winner is entry:
                continue
            if state == "decided" or (entry["rule"], entry["body"]) != (winner["rule"], winner["body"]):
                report["older"].add("older %s:%d %s#%s" % ((page_shown(entry["path"]), entry["line"]) + point))
    census = []
    for entry in census_list:
        winner = winners.get((entry["aspect"], entry["ident"]))
        if winner is not None and winner["state"] == "decided":
            field = entry["field"]
            if winner["field"] == field and row_canonical(field, winner["value"]) == row_canonical(field, entry["value"]):
                continue
            # The owner decided otherwise than the code says, so both are shown.
            entry = dict(entry, ident=entry["ident"] + "-in-code")
            if (entry["aspect"], entry["ident"]) in winners:
                continue
        census.append(entry)
    return census + list(winners.values())


def existing_page(directory, pages, aspect_id):
    """(label or None without a page, writable, [(section, entry id, lines)] to carry) of the page of an aspect."""
    path = os.path.join(directory, aspect_id + ".md")
    try:
        os.lstat(path)
    except FileNotFoundError:
        return None, True, []
    shown = page_shown("%s/%s.md" % (pages, aspect_id))
    data = page_read(path, "the page %s" % shown)
    page, entries, problems, _ = page_parse(data)
    # Without a readable head the approval is unknown, so the page is never taken for a draft.
    if any(rule == "page-format" for _, rule, _ in problems):
        raise PageInputError("the page %s does not parse" % shown)
    if page["approval"] != "draft":
        return page["approval"], False, []
    if page["drafted_by"] != BOOTSTRAP_AUTHOR:
        return "draft by %s" % page_shown(page["drafted_by"]), False, []
    lines = data.decode("utf-8").split("\n")
    carried = []
    for entry in entries:
        if entry["superseded"] is None:
            continue
        block = lines[entry["line"] - 1:entry["end_line"]]
        while block and not block[-1].strip(" \t\r"):
            block.pop()
        carried.append((entry["section"], entry["id"], block))
    return "draft by %s" % BOOTSTRAP_AUTHOR, True, carried


def page_text(aspect, blocks):
    """The page of an aspect from (section, lines) blocks, which keep their order inside a section."""
    lines = head_lines(aspect) + ["# %s" % clean(aspect["title"])]
    for section, heading in BOOTSTRAP_HEADINGS.items():
        chosen = [block for name, block in blocks if name == section]
        if not chosen:
            continue
        lines += ["", heading]
        for block in chosen:
            lines.append("")
            lines.extend(block)
    # A file name that is not UTF-8 reaches the census as a lone surrogate, which cannot be written.
    return ("\n".join(lines) + "\n").encode("utf-8", "replace").decode("utf-8")


def page_fits(aspect, text):
    data = text.encode("utf-8")
    return data.count(b"\n") <= aspect["page_size_limit"] and len(data) <= PAGE_LIMIT


def build_pages(directory, pages, aspects_by_id, entries, out_dir, report):
    """Writes one candidate per page that gets a new entry into out_dir, and fills the report."""
    for aspect_id, aspect in aspects_by_id.items():
        label, writable, carried = existing_page(directory, pages, aspect_id)
        shown = page_shown("%s/%s.md" % (pages, aspect_id))
        added = []
        if writable:
            carried_ids = {ident for _, ident, _ in carried}
            new = []
            for entry in entries:
                if entry["aspect"] != aspect_id:
                    continue
                if entry["ident"] not in carried_ids:
                    new.append(entry)
                elif entry["path"]:
                    report["older"].add("older %s:%d %s#%s" % (
                        page_shown(entry["path"]), entry["line"], aspect_id, entry["ident"]))
            blocks = [(section, block) for section, _, block in carried]
            for index, entry in enumerate(new):
                trial = blocks + [(entry["section"], render(entry))]
                if not page_fits(aspect, page_text(aspect, trial)):
                    report["omitted"].add("omitted %s: %d entries over the page size limit" % (
                        aspect_id, len(new) - index))
                    break
                blocks = trial
                added.append(entry)
        if not added:
            if label is not None:
                report["kept"].add("kept %s: %s" % (shown, label))
            continue
        write_text(os.path.join(out_dir, aspect_id + ".md"), page_text(aspect, blocks))
        report["written"].add("written %s" % shown)
        for entry in added:
            if entry["state"] != "inferred":
                continue
            if effective_level(aspect, point_of(aspect, entry["ident"]) or {}, None, None) != "ask":
                continue
            if entry["value"] is not None:
                said = json.dumps(entry["value"], ensure_ascii=False)
            elif entry["rule"] is not None:
                said = entry["rule"]
            else:
                said = entry["body"]
            report["ask-inferred"][(aspect_id, entry["ident"])] = "ask-inferred %s#%s: %s (source: %s)" % (
                aspect_id, entry["ident"], said, entry["source"])


def main(tree, pages, root, census_file, out_dir, self_root):
    for aspect in json.loads(sys.stdin.buffer.read().decode("utf-8"))["aspects"]:
        BOOTSTRAP_ASPECTS[aspect["id"]] = aspect
    with open_ro(census_file) as fh:
        census = json.loads(fh.read().decode("utf-8"))
    report = {group: set() for group in BOOTSTRAP_GROUPS}
    report["ask-inferred"] = {}

    directory = page_directory(tree, pages)
    from_census = census_entries(census, BOOTSTRAP_ASPECTS, report)
    from_artefacts = artefact_entries(root, BOOTSTRAP_ASPECTS, self_root, report)
    entries = merge_entries(from_census, from_artefacts, report)
    build_pages(directory, pages, BOOTSTRAP_ASPECTS, entries, out_dir, report)

    lines = []
    for group in BOOTSTRAP_GROUPS:
        found = report[group]
        if group == "ask-inferred":
            lines.extend(found[point] for point in sorted(found))
        else:
            lines.extend(sorted(found))
    text = "".join(line + "\n" for line in lines)
    write_text(os.path.join(out_dir, "report"), text.encode("utf-8", "replace").decode("utf-8"))


# Python exits 1 on a traceback, which would read as findings.
try:
    main(*sys.argv[1:])
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: bootstrap: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: bootstrap: cannot read an input or write the result\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: bootstrap: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$(direction_page_py)"$'\n'"$(direction_page_lint_py)"$'\n'"$(direction_page_rows_py)"$'\n'"$(direction_context_py)"$'\n'"$(direction_aspects_py)"$'\n'"$py" \
    "$tree" "$pages" "$root" "$tmp/census.json" "$tmp" "$HARNESS_DIRECTION_SELF_ROOT" <<<"$aspects" || rc=$?
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -eq 2 ] || echo "harness-direction: bootstrap: the builder failed with status $rc" >&2
    rm -rf -- "$tmp"
    return 2
  fi

  candidates=()
  for file in "$tmp"/*.md; do
    [ -f "$file" ] || continue
    candidates[${#candidates[@]}]="$file"
  done
  extra=()
  [ -z "$project" ] || extra=(--project-dir "$project")
  if [ "${#candidates[@]}" -gt 0 ]; then
    # Never behind `||` or `if`: that would switch errexit off inside the write path.
    set +e
    (
      set -e
      direction_page page write --tree "$tree" ${extra[@]+"${extra[@]}"} "${candidates[@]}"
    )
    rc=$?
    set -e
  fi

  if [ "$rc" -eq 0 ] && ! cat -- "$tmp/report"; then
    echo "harness-direction: bootstrap: cannot print the report" >&2
    rc=2
  fi
  rm -rf -- "$tmp"
  [ "$rc" -eq 0 ] || return "$rc"
  [ "$census_rc" -ne 1 ] || return 1
  return 0
}
