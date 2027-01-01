# shellcheck shell=bash
# Page module of harness-direction: the parser of a direction page, the page lint, `page write`, `record`,
# `merge-page` and `report`. It writes direction pages, only through `page write`, `record` and `merge-page`, and
# decision records, only through `record`; `report` writes nothing. It calls no network or model. Sourced by
# bin/harness-direction and by other direction modules; never executed. Bash 3.2 compatible, Python 3.11 standard
# library only.
# `merge-page` combines two written versions of one page and writes no content of its own.
#
# Functions:
#   direction_page_py
#       prints the shared Python (read, parser, heading scan, glob check, secret scans, path-like token test) for a
#       module to put before its own program.
#   direction_page_lint_py
#       prints the Python of the lint (aspect size limits, record links, every rule) and the containment check of
#       a directory below the tree, to put after the shared Python. It writes nothing.
#   direction_page_rows_py
#       prints the Python of the row file execution/aspect-decisions.md (parser, value comparison, the
#       written-by-an-earlier-run rule, the needs-owner and no-widening rules of a row), of the holders of the approved
#       pages, of the readers of the inbox archive and of replaced records, and the one verdict per point that `record`
#       and `check` share, to put after the shared Python. It writes nothing. The verdict functions also need the lint,
#       context and aspects text.
#   direction_page_parse <page file>
#       stdout: {"schema": 1, "page": {the seven frontmatter keys}, "entries": [{id, section, line, end_line,
#       state, level, source, proposal, rule, by, record, check, superseded, field, value}]}. section is
#       direction, decision-points or rules; absent values are null; governs and value are decoded JSON. Returns
#       1 with nothing on stdout for a page-format, page-value, page-census-field, page-secret or
#       page-secret-path problem; the other rules do not stop the parser.
#   direction_page_lint <tree> <page file> <pages dir> [<previous page file>]
#       loads the aspect data of <tree> and reports every finding; nothing on stdout. <pages dir> is the
#       directory that holds decisions/. An empty or absent fourth argument means no previous version.
#   direction_page_report <original arguments>
#       serves `report`; prints the direction block on stdout and writes no file. It needs the lookup functions of
#       the entry (below, and direction_scan_pages); call it plainly, so that errexit stays on.
#   direction_page <original arguments>
#       the module entry; serves `page write`, `record`, `merge-page` and `report`. Only promote is not built: it
#       returns 1 and writes nothing. `page write`, `record` and `report` need the lookup functions of the entry
#       (direction_tree_path, direction_project_dir, direction_pages_dir, direction_bad_usage,
#       direction_tool_absent; `record` and `report` also direction_scan_pages); `merge-page` needs
#       direction_bad_usage only.
#
# page write --tree DIR [--task-dir DIR | --project-dir DIR] <candidate>...
#   Writes each candidate to <tree>/<pages dir>/<candidate file name>, which ends in .md. The pages dir is the one
#   the project of --task-dir or --project-dir configures, else docs/direction. Every candidate is linted against
#   the page it replaces, and a draft over an approved or not-applicable page is refused. Any finding or refusal
#   leaves every page as it was. Only then are the pages written, one atomic replace per file. Success prints
#   nothing. Exit 0 written; 1 findings or refusal, or a DEFERRED line when jq is absent; 2 usage, missing or
#   unreadable input (a page to be replaced that does not parse included), or a failed write.
#
# record --tree DIR --task-dir DIR
#   Writes the choices of a task into the pages of --tree and one decision record each below <pages dir>/decisions/.
#   Inputs, read only and each optional: <task dir>/execution/aspect-decisions.md (the rows),
#   <task dir>/inbox/archive.md (the answers of the owner) and the inbox archive of the project of the task, which
#   proves a row that names its question. A proven point also needs the chosen option to state the field and value
#   that its entry will hold: the row's, else the entry's own, when either has a field. Without that it is refused at
#   every level. An unproven row also needs the owner when it adds a member to a list field whose value the owner
#   decided. An entry that already holds its choice is skipped, so a second run changes nothing. All or nothing:
#   a refusal for one point leaves every file as it was; the writes themselves are one atomic replace per file.
#   Success prints nothing. Exit 0 written or nothing to do; 1 refusal (a choice that needs an owner answer and has
#   none, a secret, a lint finding) or a DEFERRED line when jq is absent; 2 usage, missing, unreadable or malformed
#   input, or a failed write.
#
# merge-page <base> <main> <card>
#   A three-way merge of one page by unit: each frontmatter key, the title, each section heading with the text
#   before its first entry, and each entry by its id. A unit changed on one side is taken. A unit changed on both
#   sides is taken when both texts are equal or, for an entry, when both have the same rule, are equal in section,
#   state, field, value and superseded mark, and each field and the prose of the card equals that of the base or of
#   main, except the record link of the card and, in ## Direction, a source equal to it (the text of main stays);
#   else it is a conflict. Entries added under different ids are all kept, those of the card after those of main at
#   the end of their section. As a git merge driver it is called as `merge-page %O %A %B`; an empty base holds no
#   unit. <main> is replaced only on exit 0. Exit 0 merged; 1 conflict, a version that does not parse, a repeated
#   id or an invalid result, one stderr line each; 2 usage, missing, unreadable or over-long input, or a failed
#   write.
#
# report --tree DIR [--task-dir DIR | --project-dir DIR] [--diffs FILE]
#   Prints the direction block of a night report: the agent decisions of the pages, the decision requests that wait
#   in <root>/.tasks/*/inbox, the rules of approved pages whose check is "none exists yet" and, with --diffs, that
#   file. Nothing is printed when the tree holds no approved page. A secret or a secret path is withheld, a private
#   key block of the diffs file as a whole, and control characters are replaced. Exit 0 printed or nothing to print;
#   1 a DEFERRED line when jq is absent; 2 usage, refused or unreadable input, with nothing on stdout.
#
# Exit codes: 0 clean, 1 findings or refusal (direction_page: also a merge conflict or a subcommand that is not
# built), 2 usage or missing or unreadable input. A finding is one stderr line:
#   harness-direction: page: <file>:<line>: <rule>: <fixed message>
# Rules: page-size, page-aspect, page-format, page-state, page-statement-mark, page-duplicate-id, page-value,
# page-census-field, page-secret, page-secret-path, page-superseded-deleted, page-supersedes-missing.
# Environment: HARNESS_DIRECTION_SELF_ROOT (plugin root, required). HARNESS_DIRECTION_DATA_ROOT is read by the
# aspects loader only, HARNESS_BOARD_DIR by the project lookup of the entry only.
# Contract: lib/portable.sh is sourced first; the caller provides HARNESS_DIRECTION_SELF_ROOT. Python runs
# through retro_py and files are opened with open_ro, both from lib/retro-common.sh.
#
# Page: <pages dir>/<aspect-id>.md, where the default pages dir is docs/direction/. An approved entry is cited
# as <aspect-id>#<entry-id>.
#
# Frontmatter: the first line is ---, then one "key: value" line per key at column 0, then ---. No quotes around
# a value, no repeated key, no unknown key, no byte order mark.
#   aspect      the aspect id; equals the file stem
#   level       ask or decide-and-report
#   approval    draft, approved or not-applicable
#   reason      required (non-empty) when approval is not-applicable, else optional
#   specialist  the specialist that serves the aspect, or none
#   governs     one-line JSON array of path globs, may be []. A glob has no comma, brace, backslash, control
#               character, leading slash or .. segment.
#   drafted_by  who drafted the page
# Required: aspect, level, approval, specialist, governs, drafted_by.
#
# Body: one "# " title and blank lines before the first ##. The only ## headings are "## Direction",
# "## Decision points" and "## Rules", each at most once. "### <entry-id>" opens an entry inside a section; ids
# match [a-z][a-z0-9-]* and are unique in the page. In ## Direction no text stands before the first entry.
# Fenced code is body text.
#
# Field block: after the entry heading (blank lines allowed), consecutive "- <key>: <text>" lines.
#   source      where the statement comes from; a ## Direction entry needs source or proposal
#   proposal    yes
#   state       decided, fact, inferred or open; required in ## Decision points
#   level       ask or decide-and-report, optional
#   rule        the rule text
#   by          owner or agent
#   record      the record file stem
#   check       a check name or "none exists yet"; required in ## Rules
#   superseded  the replacing entry id or record stem; its presence marks the entry superseded
#   field       the compared field, always together with value
#   value       one line of JSON
# A body line which starts at column 0 with "- <known key>:" outside the field block is refused, so an option
# list in an open point indents such lines.
#
# Census fields: languages, top_level_dirs, dependencies, frameworks, modules, build_plugins, build_settings,
# platform_targets, tests, ci. A fact entry names one of them; the other states may also name layers.
# build_settings and platform_targets take objects with exactly name and value; layers takes objects with
# exactly name, paths (globs) and imports (layer names of the same value); the other fields take unique
# non-empty strings.
#
# One example per kind:
#   - field: dependencies
#   - value: ["org.slf4j:slf4j-api", "@angular/core"]
#
#   - field: modules
#   - value: [":app", ":core-lib"]
#
#   - field: top_level_dirs
#   - value: ["app", "docs"]
#
#   - field: languages
#   - value: ["Kotlin", "Shell"]
#
#   - field: build_plugins
#   - value: ["com.android.application"]
#
#   - field: platform_targets
#   - value: [{"name": "minSdk", "value": "24"}]
#
#   - field: layers
#   - value: [{"name": "domain", "paths": ["app/domain/**"], "imports": []}]
#
# A fact entry (the whole field block):
#   - state: fact
#   - field: frameworks
#   - value: ["Jetpack Compose"]
#
# Decision record: <pages dir>/decisions/<aspect-id>-<key>.md, where <key> is the inbox question id, else
# <task id>-<entry-id>. The record link is the frontmatter key of the record written "supersedes: <record stem>",
# one per record, omitted when nothing is superseded. A supersedes line in a record body is not read.

direction_page_py() {
  cat <<'PYEOF'
PAGE_LIMIT = 1048576
PAGE_HEAD_KEYS = ("aspect", "level", "approval", "reason", "specialist", "governs", "drafted_by")
PAGE_REQUIRED_KEYS = ("aspect", "level", "approval", "specialist", "governs", "drafted_by")
PAGE_LEVELS = ("ask", "decide-and-report")
PAGE_APPROVALS = ("draft", "approved", "not-applicable")
PAGE_STATES = ("decided", "fact", "inferred", "open")
PAGE_TAKERS = ("owner", "agent")
PAGE_SECTIONS = {"## Direction": "direction", "## Decision points": "decision-points", "## Rules": "rules"}
PAGE_FIELD_KEYS = (
    "source", "proposal", "state", "level", "rule", "by", "record", "check", "superseded", "field", "value",
)
PAGE_STRING_FIELDS = (
    "languages", "top_level_dirs", "dependencies", "frameworks", "modules", "build_plugins", "tests", "ci",
)
PAGE_PAIR_FIELDS = ("build_settings", "platform_targets")
PAGE_CENSUS_FIELDS = PAGE_STRING_FIELDS + PAGE_PAIR_FIELDS
PAGE_PARSE_RULES = ("page-format", "page-value", "page-census-field", "page-secret", "page-secret-path")
PAGE_ID = re.compile(r"[a-z][a-z0-9-]*")
PAGE_STEM = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
PAGE_HEAD_LINE = re.compile(r"([a-z_]+):(.*)")
PAGE_FIELD_LINE = re.compile(r"- ([a-z_]+):(?:[ \t]+(.*))?")
PAGE_KNOWN_FIELD = re.compile(r"- (?:%s):" % "|".join(PAGE_FIELD_KEYS))
PAGE_FENCE = re.compile(r"[ \t]*(`{3,}|~{3,})")
PAGE_WORD_SPLIT = re.compile(r"""[\s`"'()\[\]{}<>,;|=:]+""")
PAGE_CONTROL = re.compile(r"[\x00-\x1f\x7f]")
# The two bare prefixes are written split so that this source does not match itself.
PAGE_SECRETS = tuple(re.compile(pattern) for pattern in (
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----",
    r"AKIA[0-9A-Z]{16}",
    r"ghp_[A-Za-z0-9]{20,}",
    "github_" "pat_",
    "glpat" "-",
    r"xox[abp]-",
    r"sk-[A-Za-z0-9]{20,}",
    r"""(password|passwd|secret|api[_-]?key|token)\s*[:=]\s*['"][^'"]{8,}['"]""",
))


class PageInputError(Exception):
    pass


def page_read(path, what):
    try:
        with open_ro(path) as fh:
            data = fh.read(PAGE_LIMIT + 1)
    except (OSError, RetroRefused):
        raise PageInputError("cannot read %s" % what)
    if len(data) > PAGE_LIMIT:
        raise PageInputError("%s is longer than %d bytes" % (what, PAGE_LIMIT))
    return data


def page_lines(text):
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return [line[:-1] if line.endswith("\r") else line for line in lines]


def page_head_end(lines):
    """Index of the closing --- of a head that opens on the first line, else None."""
    for index in range(1, len(lines)):
        if lines[index].strip(" \t") == "---":
            return index
    return None


def page_unique_keys(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicate key")
    return obj


def page_constant(name):
    raise ValueError(name)


def page_decode(text):
    """Returns (ok, value) for one line of strict JSON."""
    try:
        return True, json.loads(text, object_pairs_hook=page_unique_keys, parse_constant=page_constant)
    except (ValueError, RecursionError):
        return False, None


def page_strings(value):
    """Every string of a decoded value, object keys included."""
    stack = [value]
    while stack:
        item = stack.pop()
        if isinstance(item, str):
            yield item
        elif isinstance(item, list):
            stack.extend(item)
        elif isinstance(item, dict):
            stack.extend(item.keys())
            stack.extend(item.values())


def page_glob_ok(glob):
    if not isinstance(glob, str) or not glob or glob.startswith("/"):
        return False
    if any(char in glob for char in ",{}\\") or PAGE_CONTROL.search(glob):
        return False
    return ".." not in glob.split("/")


def page_filled(value):
    return isinstance(value, str) and value != ""


def page_value_ok(field, value):
    """The shape of the value of a known field."""
    if not isinstance(value, list):
        return False
    if field in PAGE_STRING_FIELDS:
        return all(page_filled(item) for item in value) and len(set(value)) == len(value)
    if field in PAGE_PAIR_FIELDS:
        return all(
            isinstance(item, dict) and set(item) == {"name", "value"}
            and page_filled(item["name"]) and isinstance(item["value"], str)
            for item in value
        )
    names = []
    for item in value:
        if not isinstance(item, dict) or set(item) != {"name", "paths", "imports"}:
            return False
        paths = item["paths"]
        if not page_filled(item["name"]) or not isinstance(paths, list) or not paths:
            return False
        if not all(page_glob_ok(path) for path in paths) or not isinstance(item["imports"], list):
            return False
        names.append(item["name"])
    declared = set(names)
    if len(declared) != len(names):
        return False
    return all(isinstance(name, str) and name in declared for item in value for name in item["imports"])


def page_declared_paths(field, value):
    """The strings of a value that are paths as a whole."""
    if not isinstance(value, list):
        return []
    if field == "top_level_dirs":
        return value
    paths = []
    if field == "layers":
        for item in value:
            if isinstance(item, dict) and isinstance(item.get("paths"), list):
                paths.extend(item["paths"])
    return paths


def page_has_secret(text):
    return any(pattern.search(text) for pattern in PAGE_SECRETS)


def page_names_secret_path(text):
    # Only a path-like token is tested: a plain word such as a directory name in prose is not a path.
    for word in PAGE_WORD_SPLIT.split(text):
        word = word.rstrip(".!?").strip("*_")
        path_like = "/" in word or word.startswith((".", "~", "id_rsa")) or word.lower().endswith(SECRET_EXT)
        if path_like and secret_path(word):
            return True
    return False


def page_shown(path):
    """The form in which a message names a path."""
    return "<page>" if page_has_secret(path) else short(path)


def page_finding(path, line, rule, message):
    return "harness-direction: page: %s:%d: %s: %s\n" % (page_shown(path), line, rule, message)


def page_head(lines, report):
    """Returns (page, line of each key, index of the first body line or None)."""
    page = dict.fromkeys(PAGE_HEAD_KEYS)
    at = {}
    if not lines or lines[0].strip(" \t") != "---":
        report(1, "page-format", "the first line does not open the frontmatter")
        return page, at, None
    end = page_head_end(lines)
    if end is None:
        report(1, "page-format", "the frontmatter is not closed")
        return page, at, None
    for index in range(1, end):
        line = lines[index]
        number = index + 1
        if not line.strip(" \t"):
            continue
        match = PAGE_HEAD_LINE.fullmatch(line)
        if match is None:
            report(number, "page-format", "a frontmatter line is not 'key: value' at column 0")
            continue
        key = match.group(1)
        if key not in PAGE_HEAD_KEYS:
            report(number, "page-format", "unknown frontmatter key")
            continue
        if key in at:
            report(number, "page-format", "repeated frontmatter key: %s" % key)
        # Only spaces and tabs are stripped: the reader of `applicable` keeps every other Unicode space.
        value = match.group(2).strip(" \t")
        if value.startswith(('"', "'")):
            report(number, "page-format", "quoted frontmatter value: %s" % key)
        page[key] = value
        at[key] = number
    close = end + 1
    for key in PAGE_REQUIRED_KEYS:
        if key not in at:
            report(close, "page-format", "missing frontmatter key: %s" % key)
    if page["aspect"] == "":
        report(at["aspect"], "page-format", "aspect is empty")
    if page["level"] is not None and page["level"] not in PAGE_LEVELS:
        report(at["level"], "page-format", "level must be ask or decide-and-report")
    if page["approval"] is not None and page["approval"] not in PAGE_APPROVALS:
        report(at["approval"], "page-format", "approval must be draft, approved or not-applicable")
    if page["approval"] == "not-applicable" and not page["reason"]:
        report(at["approval"], "page-format", "approval not-applicable needs a reason")
    if page["governs"] is not None:
        ok, globs = page_decode(page["governs"])
        page["governs"] = globs
        if not ok or not isinstance(globs, list) or not all(page_glob_ok(glob) for glob in globs):
            report(at["governs"], "page-format", "governs is not a one-line JSON array of valid globs")
    return page, at, close


def page_body(lines, start, report):
    """Returns (entries, for each entry the line of each of its field keys)."""
    entries = []
    places = []
    seen = set()
    section = None
    started = False
    titled = False
    entry = None
    block = False
    block_started = False
    fence = None

    def close(last):
        if entry is not None:
            entry["end_line"] = last

    for index in range(start, len(lines)):
        number = index + 1
        line = lines[index]
        if fence is not None:
            match = PAGE_FENCE.fullmatch(line.rstrip(" \t"))
            if match and match.group(1)[0] == fence[0] and len(match.group(1)) >= fence[1]:
                fence = None
            continue
        if line.startswith("## "):
            close(number - 1)
            entry = None
            block = False
            started = True
            section = PAGE_SECTIONS.get(line.rstrip(" \t"))
            if section is None:
                report(number, "page-format", "the only ## headings are Direction, Decision points and Rules")
            elif section in seen:
                report(number, "page-format", "repeated section heading")
            else:
                seen.add(section)
            continue
        if line.startswith("### "):
            close(number - 1)
            entry = None
            block = False
            if section is None:
                report(number, "page-format", "an entry heading outside a section")
                continue
            ident = line[4:].strip(" \t")
            if not PAGE_ID.fullmatch(ident):
                report(number, "page-format", "an entry id must match [a-z][a-z0-9-]*")
            entry = dict.fromkeys(("id", "section", "line", "end_line") + PAGE_FIELD_KEYS)
            entry.update(id=ident, section=section, line=number)
            entries.append(entry)
            places.append({})
            block = True
            block_started = False
            continue
        opening = PAGE_FENCE.match(line)
        if opening:
            fence = (opening.group(1)[0], len(opening.group(1)), number)
        blank = not line.strip(" \t")
        if block:
            if blank and not block_started:
                continue
            match = PAGE_FIELD_LINE.fullmatch(line)
            if match:
                block_started = True
                key = match.group(1)
                if key not in PAGE_FIELD_KEYS:
                    report(number, "page-format", "unknown field key")
                elif key in places[-1]:
                    report(number, "page-format", "repeated field key: %s" % key)
                else:
                    entry[key] = (match.group(2) or "").strip(" \t")
                    places[-1][key] = number
                continue
            block = False
        if PAGE_KNOWN_FIELD.match(line):
            report(number, "page-format", "a field line outside the field block of an entry")
        elif not started:
            if line.startswith("# ") and not titled:
                titled = True
            elif not blank:
                report(number, "page-format", "only one title stands before the first ## heading")
        elif entry is None and section == "direction" and not blank:
            report(number, "page-format", "text before the first entry of ## Direction")
    if fence is not None:
        report(fence[2], "page-format", "a code fence is not closed")
    close(len(lines))
    return entries, places


def page_check_entry(entry, at, report, secrets, paths):
    head = entry["line"]
    state = entry["state"]
    if state is None:
        if entry["section"] == "decision-points":
            report(head, "page-state", "a decision point needs a state")
    elif state not in PAGE_STATES:
        report(at["state"], "page-state", "state must be decided, fact, inferred or open")
    if entry["proposal"] is not None and entry["proposal"] != "yes":
        report(at["proposal"], "page-format", "proposal must be yes")
    if entry["level"] is not None and entry["level"] not in PAGE_LEVELS:
        report(at["level"], "page-format", "level must be ask or decide-and-report")
    if entry["by"] is not None and entry["by"] not in PAGE_TAKERS:
        report(at["by"], "page-format", "by must be owner or agent")
    if entry["record"] is not None and not PAGE_STEM.fullmatch(entry["record"]):
        report(at["record"], "page-format", "record must be a record file stem")
    if entry["superseded"] == "":
        report(at["superseded"], "page-format", "superseded is empty")
    if entry["section"] == "rules" and not entry["check"]:
        report(at.get("check", head), "page-format", "a rule needs a check or 'none exists yet'")

    field = entry["field"]
    text = entry["value"]
    ok, value = (False, None) if text is None else page_decode(text)
    entry["value"] = value
    where = at.get("value", at.get("field", head))
    for item in page_strings(value):
        if page_has_secret(item):
            secrets.add(where)
        if page_names_secret_path(item):
            paths.add(where)
    if any(secret_path(path) for path in page_declared_paths(field, value)):
        paths.add(where)

    if state == "fact" and field is None:
        report(head, "page-census-field", "a fact entry needs a census field")
    elif state == "fact" and field not in PAGE_CENSUS_FIELDS:
        report(at["field"], "page-census-field", "the field of a fact entry is not a census field")
        if not ok:
            report(where, "page-value", "value is missing or is not JSON")
    elif field is None and text is None:
        return
    elif field is None or text is None:
        report(where, "page-value", "field and value stand only together")
    elif field != "layers" and field not in PAGE_CENSUS_FIELDS:
        report(at["field"], "page-value", "unknown field")
    elif not ok:
        report(where, "page-value", "value is not JSON")
    elif not page_value_ok(field, value):
        report(where, "page-value", "value does not have the shape of its field")


def page_parse(data):
    """Returns (page, entries, problems as (line, rule, message), line of each frontmatter key)."""
    problems = []

    def report(line, rule, message):
        problems.append((line, rule, message))

    try:
        text = data.decode("utf-8")
        readable = True
    except UnicodeDecodeError as exc:
        report(data.count(b"\n", 0, exc.start) + 1, "page-format", "the page is not UTF-8 text")
        text = data.decode("utf-8", "replace")
        readable = False
    if text.startswith("\ufeff"):
        report(1, "page-format", "the page starts with a byte order mark")
        text = text[1:]
    lines = page_lines(text)

    secrets = set()
    paths = set()
    for number, line in enumerate(lines, 1):
        if page_has_secret(line):
            secrets.add(number)
        if page_names_secret_path(line):
            paths.add(number)

    page = dict.fromkeys(PAGE_HEAD_KEYS)
    head_at = {}
    entries = []
    if readable:
        page, head_at, body = page_head(lines, report)
        if page["governs"] is not None:
            where = head_at["governs"]
            if any(page_has_secret(item) for item in page_strings(page["governs"])):
                secrets.add(where)
            if isinstance(page["governs"], list) and any(secret_path(glob) for glob in page["governs"]):
                paths.add(where)
        if body is not None:
            entries, places = page_body(lines, body, report)
            for entry, at in zip(entries, places):
                page_check_entry(entry, at, report, secrets, paths)

    for number in sorted(secrets):
        report(number, "page-secret", "a secret-shaped string")
    for number in sorted(paths):
        report(number, "page-secret-path", "a path that must not be read")
    problems.sort(key=lambda problem: problem[0])
    return page, entries, problems, head_at


def record_shown(point):
    return "<id>" if page_has_secret(point) else short(point)


def record_bare(line):
    return line[:-1] if line.endswith("\r") else line


def record_field_block(lines, entry):
    """(start, end) of the field lines of an entry; empty and right after the heading without any."""
    last = entry["end_line"]
    start = entry["line"]
    while start < last and not record_bare(lines[start]).strip(" \t"):
        start += 1
    end = start
    while end < last and PAGE_FIELD_LINE.fullmatch(record_bare(lines[end])):
        end += 1
    if end == start:
        return entry["line"], entry["line"]
    return start, end


def record_headings(lines):
    """[(index, section)] of the ## headings of the body; a heading inside a code fence is not one."""
    found = []
    fence = None
    bare = [record_bare(line) for line in lines]
    for index in range(page_head_end(bare) + 1, len(bare)):
        line = bare[index]
        if fence is not None:
            match = PAGE_FENCE.fullmatch(line.rstrip(" \t"))
            if match and match.group(1)[0] == fence[0] and len(match.group(1)) >= len(fence):
                fence = None
        elif line.startswith("## "):
            found.append((index, PAGE_SECTIONS.get(line.rstrip(" \t"))))
        else:
            opening = PAGE_FENCE.match(line)
            if opening:
                fence = opening.group(1)
    return found
PYEOF
}

direction_page_rows_py() {
  cat <<'PYEOF'
# Shared text: every later reader of the row file must parse it and compare values by these same rules.
ROW_KEYS = ("what", "why", "option", "where", "rule", "field", "value", "question", "label", "owner-only")
ROW_LINE = re.compile(r"- ([a-z]+(?:-[a-z]+)*):(?:[ \t]+(.*))?")
ROW_POINT = re.compile(r"[a-z][a-z0-9-]*#[a-z][a-z0-9-]*")


class RowRefused(Exception):
    """A secret or a secret path in the row file: a refusal, not a malformed input."""


def row_parse(data, path):
    """Returns {point: row}; the last block of a point wins. A row maps a key to its text, "option" to a list and
    "value" to the decoded JSON. No message holds the text of a line."""
    def bad(number, message):
        raise PageInputError("%s:%d: %s" % (page_shown(path), number, message))

    try:
        lines = page_lines(data.decode("utf-8"))
    except UnicodeDecodeError as exc:
        bad(data.count(b"\n", 0, exc.start) + 1, "the row file is not UTF-8 text")
    for number, line in enumerate(lines, 1):
        if page_has_secret(line) or page_names_secret_path(line):
            raise RowRefused("%s:%d: a secret or a secret path" % (page_shown(path), number))

    blocks = []
    for number, line in enumerate(lines, 1):
        if line.startswith("### "):
            point = line[4:].strip(" \t")
            if not ROW_POINT.fullmatch(point):
                bad(number, "a block heading is not ### <aspect-id>#<entry-id>")
            blocks.append((point, number, {}, {}))
            continue
        if not line.strip(" \t"):
            continue
        if not blocks:
            if not line.startswith("# "):
                bad(number, "only blank lines and titles stand before the first block")
            continue
        match = ROW_LINE.fullmatch(line)
        if match is None:
            bad(number, "a line of a block is not '- <key>: <text>'")
        key = match.group(1)
        text = (match.group(2) or "").strip(" \t")
        row, at = blocks[-1][2], blocks[-1][3]
        if key not in ROW_KEYS:
            bad(number, "unknown key")
        if key != "option" and key in row:
            bad(number, "repeated key: %s" % key)
        if not text:
            bad(number, "a key has an empty value")
        if key == "option":
            row.setdefault(key, []).append(text)
        else:
            row[key] = text
        at[key] = number

    rows = {}
    for point, head, row, at in blocks:
        for key in ("what", "why", "where", "option"):
            if key not in row:
                bad(head, "a block needs the key %s" % key)
        for first, second in (("field", "value"), ("question", "label")):
            if (first in row) != (second in row):
                bad(at.get(first, at.get(second)), "%s and %s stand only together" % (first, second))
        if "rule" not in row and "field" not in row:
            bad(head, "a block needs rule, or field with value")
        if "field" in row:
            if row["field"] != "layers" and row["field"] not in PAGE_CENSUS_FIELDS:
                bad(at["field"], "unknown field")
            ok, value = page_decode(row["value"])
            if not ok or not page_value_ok(row["field"], value):
                bad(at["value"], "value is not JSON of the shape of its field")
            row["value"] = value
        if "question" in row and not PAGE_STEM.fullmatch(row["question"]):
            bad(at["question"], "question is not a question id")
        if "owner-only" in row and row["owner-only"] != "yes":
            bad(at["owner-only"], "owner-only must be yes")
        rows[point] = row
    return rows


def row_canonical(field, value):
    """The form in which two values of a field are compared: string lists and pair lists have no order."""
    if not page_value_ok(field, value):
        return value
    if field in PAGE_STRING_FIELDS:
        return sorted(value)
    if field in PAGE_PAIR_FIELDS:
        return sorted((item["name"], item["value"]) for item in value)
    return value


def row_holds(entry, rule, field, value):
    """True when the entry is not open and holds the rule and the field value; None states no demand."""
    if entry["state"] == "open":
        return False
    if rule is not None and rule != entry["rule"]:
        return False
    if field is None:
        return True
    return entry["field"] == field and row_canonical(field, entry["value"]) == row_canonical(field, value)


def row_held(row, live):
    """(field, value, from the row) that the entry holds once the point is applied, else None."""
    if "field" in row:
        return row["field"], row["value"], True
    if live is not None and live["field"] is not None:
        return live["field"], live["value"], False
    return None


def row_written(live, aspect, claim, field, value):
    """True when the entry holds what an earlier run wrote for the claimed answer {"question", "label"}."""
    return bool(
        claim and live and live["state"] != "open"
        and live["record"] == "%s-%s" % (aspect, claim["question"]) and live["rule"] == claim["label"]
        and (field is None or row_holds(live, None, field, value))
    )


def row_decided(entry):
    """True when the entry holds a choice of the owner."""
    return entry["by"] != "agent" and entry["state"] != "open" and (entry["state"] == "decided" or entry["by"] == "owner")


def row_needs_owner(aspects, aspect, ident, page, live, row, own, widens=False):
    """Returns (level, needs): the effective level of the point, and whether only the owner may take its choice."""
    # The caller puts the text of direction_aspects_py, which holds the level rule, into the same program.
    shipped = aspects.get(aspect, {"level": "ask"})
    data_point = next((item for item in shipped.get("decision_points", []) if item["id"] == ident), {})
    level = effective_level(
        shipped, data_point, live["level"] if live else "",
        page["level"] if page["approval"] == "approved" else "",
    )
    needs = bool(
        level != "decide-and-report" or (live and live["section"] == "direction")
        or "owner-only" in row or (live and row_decided(live)) or own or widens
    )
    return level, needs


def field_holders(tree, pages, approved_names):
    """({field: [(stem, page level, entry)]}, [(stem, page level, rules entry)]).

    Both hold the live, non-open entries of the approved pages that parse.
    """
    held = {}
    rules = []
    for name in sorted(approved_names, key=lambda item: item[:-len(".md")]):
        data = page_read(os.path.join(tree, pages, name), "the page %s" % page_shown("%s/%s" % (pages, name)))
        page, entries, problems, _ = page_parse(data)
        if any(rule in PAGE_PARSE_RULES for _, rule, _ in problems):
            continue
        for entry in entries:
            if entry["superseded"] is not None or entry["state"] == "open":
                continue
            holder = (name[:-len(".md")], page["level"], entry)
            if entry["field"] is not None:
                held.setdefault(entry["field"], []).append(holder)
            if entry["section"] == "rules":
                rules.append(holder)
    return held, rules


def overlaid(held, aspect, items):
    """A copy of held with the rows of one aspect applied as record writes them."""
    held = {field: list(holders) for field, holders in held.items()}
    for item in items:
        row, live = item["row"], item["live"]
        old = live or {}
        held_pair = row_held(row, live)
        entry = {
            "id": item["ident"],
            "state": "decided" if live is None or live["section"] == "decision-points" or live["state"] else None,
            "level": old.get("level"),
            "section": old.get("section", "decision-points"),
            "field": held_pair[0] if held_pair else None,
            "value": held_pair[1] if held_pair else None,
            "superseded": None,
            "line": old.get("line", 0),
        }
        position = None
        for field, holders in held.items():
            kept = []
            for holder in holders:
                if holder[0] != aspect or holder[2]["id"] != item["ident"]:
                    kept.append(holder)
                elif field == entry["field"] and position is None:
                    position = len(kept)
            held[field] = kept
        if entry["field"] is not None:
            holders = held.setdefault(entry["field"], [])
            holders.insert(len(holders) if position is None else position, (aspect, item["level"], entry))
    return held


def row_after(holders, rows, verdicts, approved_names):
    """(holders with the proven points applied, the (aspect, field) pairs they write); verdicts holds only those."""
    written, applied = [], {}
    for point, verdict in verdicts.items():
        if verdict["kind"] != "apply":
            continue
        aspect, ident = point.split("#")
        row = rows.get(point, {})
        held = row_held(row, verdict["live"])
        if held:
            written.append((aspect, held[0]))
        if verdict["parses"] and not verdict["superseded"] and aspect + ".md" in approved_names:
            item = {"ident": ident, "row": row, "live": verdict["live"], "level": verdict["page"]["level"]}
            applied.setdefault(aspect, []).append(item)
    for aspect, items in applied.items():
        holders = overlaid(holders, aspect, items)
    return holders, written


def row_widens(aspect, row, before, after, written):
    """True when the row adds a member to a list that the owner decided; layers is compared inside the aspect."""
    field = row.get("field")

    def entries(holders):
        return [entry for stem, _, entry in holders.get(field, []) if field != "layers" or stem == aspect]

    if field is None or not (
        any(entry["section"] == "direction" or row_decided(entry) for entry in entries(before))
        or any(name == field and (field != "layers" or stem == aspect) for stem, name in written)
    ):
        return False
    listed = [entry["value"] for entry in entries(after)]
    if field == "layers":
        layers = [item for value in listed + [row["value"]] for item in value]
        imported = {name for item in layers for name in item["imports"]}
        starts = [(item["name"], re.split(r"[*?\[]", path)[0]) for item in layers for path in item["paths"]]

        # A path matters when its layer may be imported or when it may hold a file of another layer.
        def matters(layer, path):
            start = re.split(r"[*?\[]", path)[0]
            return layer in imported or any(
                name != layer and (start.startswith(other) or other.startswith(start)) for name, other in starts
            )

        def members(value):
            pairs = {(item["name"], "imports", name) for item in value for name in item["imports"]}
            return pairs | {
                (item["name"], "paths", path) for item in value for path in item["paths"] if matters(item["name"], path)
            }
    elif field in PAGE_PAIR_FIELDS:
        def members(value):
            return {(item["name"], item["value"]) for item in value}
    else:
        members = set
    return bool(members(row["value"]).difference(*map(members, listed)))


# The functions below call the context and lint text, which the record and check programs put before this one.
def record_text(path, what):
    try:
        return page_read(path, what).decode("utf-8")
    except UnicodeDecodeError:
        raise PageInputError("%s is not UTF-8 text" % what)


def record_blocks(folder):
    """The archived blocks of the inbox archive of a directory; none without an archive."""
    path = os.path.join(folder, "inbox", "archive.md")
    if not proof_exists(path, "the inbox archive"):
        return []
    return proof_blocks(page_lines(record_text(path, "the inbox archive")))


def record_question(body):
    """The question lines of an archive block, else an empty list."""
    try:
        start = body.index("### Question")
        end = body.index("### Answer", start + 1)
    except ValueError:
        return []
    return body[start + 1:end]


def record_asked(body):
    """The point that the question of an archive block names, else None."""
    for line in record_question(body):
        if line.startswith("Question:"):
            text = line[len("Question:"):].strip()
            match = ROW_POINT.match(text)
            return match.group(0) if match and text.startswith(":", match.end()) else None
    return None


def record_replaced(path):
    """True when the record file exists and carries the mark of a later record."""
    return is_record_file(path) and any(
        line.startswith("- superseded by:") for line in page_lines(record_text(path, "a decision record"))
    )


def row_own_folder(task, project):
    """The project argument of the proof of an own answer: one directory as task and project is a project."""
    same = bool(project) and os.path.isdir(project) and os.path.samefile(project, task)
    return task if same else ""


def row_own_answers(task, project, page_dir):
    """{point: proof} of the answers that the inbox archive of the task itself proves."""
    folder = row_own_folder(task, project)
    owns = {}
    for point in sorted({record_asked(body) for _, body in record_blocks(task)} - {None}):
        found = answer_proof(task, folder, page_dir, point)
        if found is not None:
            owns[point] = found
    return owns


def row_repeated(record_dir, stem, point, entries, claim, own, rule, field, value):
    """True when an unproven item only repeats an older copy: what a newer record replaced must not come back."""
    aspect, ident = point.split("#")
    repeated = False
    if claim and record_replaced(os.path.join(record_dir, "%s-%s.md" % (aspect, claim["question"]))):
        written = "%s-%s" % (aspect, claim["question"])
        repeated = (own is None or own["question"] == claim["question"]) and any(
            copy["superseded"] == ident and copy["record"] == written and copy["rule"] == claim["label"]
            and (field is None or row_holds(copy, None, field, value)) for copy in entries
        )
    # The row of a claim that proved nothing was written under the record of this task.
    if not repeated and own is None and record_replaced(os.path.join(record_dir, stem + ".md")):
        repeated = any(
            copy["superseded"] == ident and copy["record"] == stem and row_holds(copy, rule, field, value)
            for copy in entries
        )
    return repeated


def row_verdicts(aspects, tree, pages, approved_names, rows, owns, task, project, unreadable):
    """{point: verdict} in point order for every point with a row or an own answer, from the pages on disk. kind is
    skip, refuse, unbound or apply. A page with a rule of unreadable has no entries. Writes nothing."""
    page_dir = os.path.join(tree, pages)
    record_dir = page_directory(tree, os.path.join(pages, "decisions"))
    task_id = os.path.basename(task)
    own_folder = row_own_folder(task, project)
    claims = {}
    for point in sorted(set(rows) | set(owns)):
        row = rows.get(point, {})
        # A row that names no question claims nothing and never takes the id of the own answer.
        claim = None if row else owns.get(point)
        proof = claim
        if "question" in row:
            claim = {"question": row["question"], "label": row["label"]}
            found = answer_proof(task, project, page_dir, point, row["label"])
            if found is not None and found["question"] == row["question"]:
                proof = found
        claims[point] = claim, proof

    before = after = field_holders(tree, pages, approved_names)[0]
    written = []
    # Proven points come first: what they write bounds what an unproven row may list.
    order = sorted(claims, key=lambda point: not claims[point][1])
    unproven = next((point for point in order if not claims[point][1]), None)
    books, verdicts = {}, {}
    for point in order:
        if point == unproven:
            after, written = row_after(before, rows, verdicts, approved_names)
        aspect, ident = point.split("#")
        if aspect not in books:
            books[aspect] = {"approval": None, "level": None}, [], False
            path = os.path.join(page_dir, aspect + ".md")
            if proof_exists(path, "the page"):
                what = "the page %s" % page_shown("%s/%s.md" % (pages, aspect))
                parsed = page_parse(page_read(path, what))
                broken = {rule for _, rule, _ in parsed[2]}
                if not broken.intersection(unreadable):
                    books[aspect] = parsed[0], parsed[1], not broken.intersection(PAGE_PARSE_RULES)
        page, entries, parses = books[aspect]
        with_id = [entry for entry in entries if entry["id"] == ident]
        live = next((entry for entry in with_id if entry["superseded"] is None), None)

        row = rows.get(point, {})
        own = owns.get(point)
        claim, proof = claims[point]
        field = row.get("field")
        value = row.get("value")
        if proof:
            key, rule = proof["question"], proof["label"]
        else:
            key, rule = "%s-%s" % (task_id, ident), row.get("rule")
        stem = "%s-%s" % (aspect, key)
        target = os.path.join(record_dir, stem + ".md")
        widens = not proof and row_widens(aspect, row, before, after, written)
        level, needs = row_needs_owner(aspects, aspect, ident, page, live, row, own, widens)

        kind, message = "skip", None
        held = row_held(row, live) if proof else None
        unbound = None
        if held:
            folder = project if row else own_folder
            try:
                answer_proof(task, folder, page_dir, point, proof["label"], held)
            except ProofUnbound as exc:
                unbound = "needs an owner answer and has none: %s" % exc
        # The answer was recorded and has been replaced since.
        if proof and record_replaced(target):
            pass
        # Before the skips below: an untied value is never accepted silently.
        elif unbound:
            kind, message = "unbound", unbound
        # Written by an earlier run. A project answer proves nothing once the point is no longer open.
        elif row_written(live, aspect, claim, field, value) and (own is None or own["question"] == claim["question"]):
            pass
        # The entry holds the choice already; a proved answer still replaces the mark of an agent.
        elif live and row_holds(live, rule, field, value) and (live["by"] != "agent" if proof else own is None):
            pass
        elif not proof and row_repeated(record_dir, stem, point, entries, claim, own, rule, field, value):
            pass
        # A changed row of a replaced record is neither dropped silently nor written over that record.
        elif not proof and own is None and record_replaced(target):
            kind, message = "refuse", "the record of this task was replaced and the row states another value"
        elif not proof and needs:
            kind, message = "refuse", "needs an owner answer and has none"
        else:
            kind = "apply"
        verdicts[point] = {
            "kind": kind, "message": message, "level": level, "proof": proof, "key": key, "rule": rule,
            "stem": stem, "target": target, "page": page, "live": live, "parses": parses,
            "superseded": bool(with_id) and live is None,
        }
    return dict(sorted(verdicts.items()))
PYEOF
}

# The lint on top of the shared Python: the lint program and the write program put it after direction_page_py.
direction_page_lint_py() {
  cat <<'PYEOF'
def is_record_file(path):
    try:
        return stat.S_ISREG(os.lstat(path).st_mode)
    except FileNotFoundError:
        return False


def broken_links(pages, aspect):
    """(record path, line) for every supersedes link of the aspect's records that names no record."""
    found = []
    # An aspect that is not an id must not become part of a file name.
    if not PAGE_ID.fullmatch(aspect or ""):
        return found
    folder = os.path.join(pages, "decisions")
    try:
        os.lstat(folder)
    except FileNotFoundError:
        return found
    for name in sorted(os.listdir(folder)):
        if not (name.startswith(aspect + "-") and name.endswith(".md")):
            continue
        path = os.path.join(folder, name)
        data = page_read(path, "a decision record")
        try:
            lines = page_lines(data.decode("utf-8-sig"))
        except UnicodeDecodeError:
            raise PageInputError("a decision record is not UTF-8")
        if not lines or lines[0].strip(" \t") != "---":
            continue
        end = page_head_end(lines)
        if end is None:
            raise PageInputError("a decision record has an unclosed frontmatter")
        for index in range(1, end):
            if not lines[index].startswith("supersedes:"):
                continue
            stem = lines[index][len("supersedes:"):].strip(" \t")
            if PAGE_STEM.fullmatch(stem) and is_record_file(os.path.join(folder, stem + ".md")):
                continue
            found.append((path, index + 1))
    return found


def page_directory(tree, rel):
    """The directory rel below the tree, checked so that a write below it stays in the tree."""
    directory = os.path.join(tree, rel)
    # A linked pages directory must not lead a write out of the tree, for example into the main checkout.
    real = os.path.realpath(directory)
    if os.path.commonpath([tree, real]) != tree or secret_path(os.path.relpath(real, tree)):
        raise PageInputError("the pages directory is outside the tree or is a secret path")
    if os.path.lexists(directory) and not os.path.isdir(directory):
        raise PageInputError("the pages directory is not a directory")
    return directory


def page_limits():
    """{aspect id: page_size_limit} of the aspect document on stdin."""
    doc = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    return {aspect["id"]: aspect["page_size_limit"] for aspect in doc["aspects"]}


def page_lint(path, data, pages, previous, limits):
    """Returns (finding lines, head of data, head of previous or None); previous is bytes or None."""
    page, entries, problems, head_at = page_parse(data)
    old_page = None
    old = []
    # An empty previous page is b"": it is a page that does not parse, not an absent one.
    if previous is not None:
        old_page, old, broken, _ = page_parse(previous)
        if any(rule == "page-format" for _, rule, _ in broken):
            raise PageInputError("the previous page does not parse")

    # A missing, empty or quoted aspect is a format finding already.
    aspect = page["aspect"]
    if aspect and not aspect.startswith(('"', "'")):
        stem = os.path.splitext(os.path.basename(path))[0]
        if aspect not in limits or aspect != stem:
            message = "aspect is not in the aspect data or differs from the file name"
            problems.append((head_at["aspect"], "page-aspect", message))
        if aspect in limits:
            count = data.count(b"\n") + (1 if data and not data.endswith(b"\n") else 0)
            if count > limits[aspect]:
                message = "more lines than the page_size_limit of the aspect"
                problems.append((limits[aspect] + 1, "page-size", message))

    first_lines = {}
    marked = set()
    for entry in entries:
        ident = entry["id"]
        if entry["section"] == "direction" and not entry["source"] and entry["proposal"] is None:
            problems.append((entry["line"], "page-statement-mark", "a statement needs source or proposal"))
        if ident in first_lines:
            problems.append((entry["line"], "page-duplicate-id", "repeated entry id"))
        else:
            first_lines[ident] = entry["line"]
        if entry["superseded"] is not None:
            marked.add(ident)
    for ident in dict.fromkeys(entry["id"] for entry in old if entry["superseded"] is not None):
        if ident not in marked:
            message = "a superseded entry of the previous page is missing or no longer marked"
            problems.append((first_lines.get(ident, 1), "page-superseded-deleted", message))

    problems.sort(key=lambda problem: problem[0])
    findings = [page_finding(path, line, rule, message) for line, rule, message in problems]
    for record, line in broken_links(pages, aspect):
        message = "supersedes names no record"
        findings.append(page_finding(record, line, "page-supersedes-missing", message))
    return findings, page, old_page
PYEOF
}

direction_page_parse() {
  if [ $# -ne 1 ]; then
    echo "harness-direction: page: parse: expected <page file>" >&2
    return 2
  fi
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  local py="" rc=0
  IFS= read -r -d '' py <<'PYEOF' || true
def main(path):
    page, entries, problems, _ = page_parse(page_read(path, "the page"))
    blocking = [problem for problem in problems if problem[1] in PAGE_PARSE_RULES]
    if blocking:
        for line, rule, message in blocking:
            sys.stderr.write(page_finding(path, line, rule, message))
        return 1
    sys.stdout.write(json.dumps({"schema": 1, "page": page, "entries": entries}, indent=2) + "\n")
    sys.stdout.flush()
    return 0


# Python exits 1 on a traceback, which would read as findings.
try:
    sys.exit(main(sys.argv[1]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: page: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: page: cannot read an input or write the result\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: page: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$(direction_page_py)"$'\n'"$py" "$@" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: page: the parser failed with status $rc" >&2
  return 2
}

# Callers use `||`, where `set -e` is off, so every command is checked here.
direction_page_lint() {
  if [ $# -lt 3 ] || [ $# -gt 4 ]; then
    echo "harness-direction: page: lint: expected <tree> <page file> <pages dir> [<previous page file>]" >&2
    return 2
  fi
  local tree="$1" page="$2" pages="$3" previous="${4:-}"
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-aspects.sh" || return 2
  local aspects="" py="" rc=0
  aspects="$(direction_aspects_load "$tree")" || return 2
  IFS= read -r -d '' py <<'PYEOF' || true
def main(path, pages, previous):
    if not os.path.isdir(pages):
        raise PageInputError("the pages directory is not a directory")
    limits = page_limits()
    data = page_read(path, "the page")
    old = page_read(previous, "the previous page") if previous else None
    findings = page_lint(path, data, pages, old, limits)[0]
    for finding in findings:
        sys.stderr.write(finding)
    return 1 if findings else 0


# Python exits 1 on a traceback, which would read as findings.
try:
    sys.exit(main(*sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: page: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: page: cannot read an input\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: page: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$(direction_page_py)"$'\n'"$(direction_page_lint_py)"$'\n'"$py" "$page" "$pages" "$previous" \
    <<<"$aspects" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: page: the lint failed with status $rc" >&2
  return 2
}

# direction_page_write page write <args...>: see the header. A plain call, so errexit is on in this body.
direction_page_write() {
  local orig candidates
  local tree="" task="" project_arg="" project="" pages="" aspects="" py="" rc=0
  orig=("$@")
  shift 2
  candidates=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --tree | --task-dir | --project-dir)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          direction_bad_usage "page write: $1 needs a directory"
        fi
        case "$1" in
          --tree)
            [ -z "$tree" ] || direction_bad_usage "page write: repeated option: $1"
            tree="$2"
            ;;
          --task-dir)
            [ -z "$task" ] || direction_bad_usage "page write: repeated option: $1"
            task="$2"
            ;;
          --project-dir)
            [ -z "$project_arg" ] || direction_bad_usage "page write: repeated option: $1"
            project_arg="$2"
            ;;
        esac
        shift 2
        ;;
      -*) direction_bad_usage "page write: unknown option: $1" ;;
      *)
        [ -n "$1" ] || direction_bad_usage "page write: an empty candidate"
        candidates[${#candidates[@]}]="$1"
        shift
        ;;
    esac
  done
  [ -n "$tree" ] || direction_bad_usage "page write: --tree is required"
  if [ -n "$task" ] && [ -n "$project_arg" ]; then
    direction_bad_usage "page write: only one of --task-dir and --project-dir"
  fi
  [ "${#candidates[@]}" -gt 0 ] || direction_bad_usage "page write: a candidate is required"

  tree="$(direction_tree_path "$tree")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  if [ -n "$task" ]; then
    project="$(direction_project_dir --task-dir "$task")" || rc=$?
  elif [ -n "$project_arg" ]; then
    project="$(direction_project_dir --project-dir "$project_arg")" || rc=$?
  fi
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  pages="$(direction_pages_dir "$tree" "$project")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"

  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-aspects.sh" || return 2
  aspects="$(direction_aspects_load "$tree")" || return 2
  IFS= read -r -d '' py <<'PYEOF' || true
PAGE_WRITE_KEPT = ("approved", "not-applicable")


def main(tree, pages, candidates):
    limits = page_limits()
    names = [os.path.basename(candidate) for candidate in candidates]
    if len(set(names)) != len(names):
        raise PageInputError("two candidates have the same file name")
    directory = page_directory(tree, pages)

    refused = []
    writes = []
    for candidate, name in zip(candidates, names):
        shown = page_shown(candidate)
        if not name.endswith(".md"):
            refused.append("harness-direction: page: %s: a page file name ends in .md\n" % shown)
            continue
        data = page_read(candidate, "the candidate %s" % shown)
        target = os.path.join(directory, name)
        # Only a missing name is an absent page; a link or a directory there is refused by page_read.
        try:
            os.lstat(target)
        except FileNotFoundError:
            previous = None
        else:
            previous = page_read(target, "the page %s" % page_shown(target))
        findings, head, old = page_lint(candidate, data, directory, previous, limits)
        refused.extend(findings)
        if head["approval"] == "draft" and old is not None and old["approval"] in PAGE_WRITE_KEPT:
            message = "a draft does not replace a page that is approved or not-applicable"
            refused.append("harness-direction: page: %s: %s\n" % (shown, message))
        # The linted bytes are the written bytes: a candidate is read once.
        writes.append((target, data))
    if refused:
        sys.stderr.write("".join(refused))
        return 1
    os.makedirs(directory, exist_ok=True)
    for target, data in writes:
        write_text(target, data.decode("utf-8"))
    return 0


# Python exits 1 on a traceback, which would read as findings.
try:
    sys.exit(main(sys.argv[1], sys.argv[2], sys.argv[3:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: page: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: page: cannot read an input or write a page\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: page: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$(direction_page_py)"$'\n'"$(direction_page_lint_py)"$'\n'"$py" "$tree" "$pages" "${candidates[@]}" \
    <<<"$aspects" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: page: the write failed with status $rc" >&2
  return 2
}

# direction_page_record record <args...>: see the header. A plain call, so errexit is on in this body.
direction_page_record() {
  local orig
  local tree="" task="" project="" pages="" aspects="" py="" rc=0
  local scan="" rest="" line="" approved=""
  orig=("$@")
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --tree | --task-dir)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          direction_bad_usage "record: $1 needs a directory"
        fi
        case "$1" in
          --tree)
            [ -z "$tree" ] || direction_bad_usage "record: repeated option: $1"
            tree="$2"
            ;;
          --task-dir)
            [ -z "$task" ] || direction_bad_usage "record: repeated option: $1"
            task="$2"
            ;;
        esac
        shift 2
        ;;
      -*) direction_bad_usage "record: unknown option: $1" ;;
      *) direction_bad_usage "record: unexpected operand" ;;
    esac
  done
  [ -n "$tree" ] || direction_bad_usage "record: --tree is required"
  [ -n "$task" ] || direction_bad_usage "record: --task-dir is required"

  tree="$(direction_tree_path "$tree")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  project="$(direction_project_dir --task-dir "$task")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  pages="$(direction_pages_dir "$tree" "$project")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  task="$(direction_tree_path "$task")" || return 2
  scan="$(direction_scan_pages "$tree" "$pages")" || return 2
  rest="$scan"
  while [ -n "$rest" ]; do
    line="${rest%%$'\n'*}"
    rest="${rest#"$line"}"
    rest="${rest#$'\n'}"
    if [ "${line%% *}" = approved ]; then
      approved="$approved${line##*/}"$'\n'
    fi
  done

  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-aspects.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-context.sh" || return 2
  aspects="$(direction_aspects_load "$tree")" || return 2
  IFS= read -r -d '' py <<'PYEOF' || true
RECORD_EVIDENCE = re.compile(r"[ \t]+(links|facts):(.*)")


def record_options(body):
    """One "label - evidence" text per option of an archive block, the evidence being its facts, else its links."""
    options = []
    option = None
    listed = False
    for line in record_question(body):
        if PROOF_OPTIONS.fullmatch(line):
            listed = True
            continue
        if not listed:
            continue
        label = PROOF_LABEL.fullmatch(line)
        if label:
            option = {"label": label.group(1).strip()}
            if option["label"]:
                options.append(option)
            continue
        evidence = RECORD_EVIDENCE.fullmatch(line)
        if evidence and option is not None:
            option[evidence.group(1)] = evidence.group(2).strip()
    return "; ".join(
        "%s - %s" % (item["label"], item.get("facts") or item.get("links") or "unverified") for item in options
    )


def record_answer(folders, question_id, point):
    """(body, answer) of the block that proves the point: of the first folder whose archive has one."""
    for folder in folders:
        if not folder:
            continue
        for ident, body in reversed(record_blocks(folder)):
            named = proof_named(body, point)
            if ident == question_id and named is not None:
                return body, named[1]
    raise PageInputError("the block of an answer is gone from the inbox archive")


def record_page(page_dir, aspect, point):
    """The page of an aspect: its path, its bytes on disk and the text to edit."""
    path = os.path.join(page_dir, aspect + ".md")
    try:
        os.lstat(path)
    except FileNotFoundError:
        raise PageInputError("%s: no page for the aspect" % record_shown(point))
    data = page_read(path, "the page %s" % page_shown(path))
    if any(rule == "page-format" for _, rule, _ in page_parse(data)[2]):
        raise PageInputError("the page does not parse")
    return {"path": path, "data": data, "text": data.decode("utf-8")}


def record_insert(lines, block, eol):
    """Appends the block to ## Decision points, which is created before ## Rules, else at the end, when missing.
    Returns True when the block went to the end of the file."""
    headings = record_headings(lines)
    own = [index for index, section in headings if section == "decision-points"]
    if own:
        at = next((index for index, _ in headings if index > own[0]), len(lines))
    else:
        at = next((index for index, section in headings if section == "rules"), len(lines))
        block = ["## Decision points", ""] + block
    if at and record_bare(lines[at - 1]).strip(" \t"):
        block = [""] + block
    last = at == len(lines)
    if not last:
        block = block + [""]
    lines[at:at] = [line + eol for line in block]
    return last


def record_head(text):
    """The frontmatter block of a record text with its newline, else an empty string."""
    lines = page_lines(text)
    if not lines or lines[0].strip(" \t") != "---":
        return ""
    end = page_head_end(lines)
    return "" if end is None else "\n".join(text.split("\n")[:end + 1]) + "\n"


def record_mark(path, stem, records, marks):
    """Adds the superseded by line to a record, once; two marks on one file accumulate."""
    pending = records if path in records else marks
    text = pending.get(path)
    if text is None:
        text = record_text(path, "a decision record")
    mark = "- superseded by: %s" % stem
    if mark in page_lines(text):
        return
    # Without its own line the mark would not be found by a later run.
    if text and not text.endswith("\n"):
        text += "\n"
    pending[path] = text + mark + "\n"


def record_differs(path, data):
    try:
        os.lstat(path)
    except FileNotFoundError:
        return True
    return page_read(path, "an output file") != data


def main(tree, pages, task, project, approved_text):
    document = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    aspects = {aspect["id"]: aspect for aspect in document["aspects"]}
    limits = {ident: aspects[ident]["page_size_limit"] for ident in aspects}
    page_dir = page_directory(tree, pages)
    record_dir = page_directory(tree, os.path.join(pages, "decisions"))

    row_path = os.path.join(task, "execution", "aspect-decisions.md")
    rows = {}
    if proof_exists(row_path, "the row file"):
        rows = row_parse(page_read(row_path, "the row file"), row_path)
    owns = row_own_answers(task, project, page_dir)
    if not rows and not owns:
        return 0
    # Every verdict is taken from the pages on disk, before the first edit.
    approved_names = [name for name in approved_text.split("\n") if name]
    verdicts = row_verdicts(aspects, tree, pages, approved_names, rows, owns, task, project, ("page-format",))

    books = {}
    records = {}
    marks = {}
    refused = []
    for point in sorted(set(rows) | set(owns)):
        aspect, ident = point.split("#")
        shown = record_shown(point)
        book = books.get(aspect)
        if book is None:
            book = books[aspect] = record_page(page_dir, aspect, point)
        entries = page_parse(book["text"].encode("utf-8"))[1]
        with_id = [entry for entry in entries if entry["id"] == ident]
        live = next((entry for entry in with_id if entry["superseded"] is None), None)
        if with_id and live is None:
            refused.append("%s: every entry with this id is superseded" % shown)
            continue

        verdict = verdicts[point]
        if verdict["kind"] == "skip":
            continue
        if verdict["kind"] in ("refuse", "unbound"):
            refused.append("%s: %s" % (shown, verdict["message"]))
            continue
        row = rows.get(point, {})
        held = row_held(row, live)
        proof, key, rule, stem, target = (verdict[name] for name in ("proof", "key", "rule", "stem", "target"))
        taker = "owner" if proof else "agent"

        old = live or {}
        fields = {
            "state": "decided" if live is None or live["section"] == "decision-points" or live["state"] else None,
            "level": old.get("level"),
            "rule": rule or old.get("rule"),
            "by": taker,
            "record": stem,
            "check": old.get("check"),
            "source": stem if old.get("section") == "direction" else old.get("source"),
            "field": held[0] if held else None,
        }
        if held:
            fields["value"] = json.dumps(held[1], ensure_ascii=False)
        new = ["- %s: %s" % (name, content) for name, content in fields.items() if content]

        # Lines keep their "\r", so that an untouched line keeps its bytes.
        lines = book["text"].split("\n")
        newline = lines[-1] == ""
        if newline:
            lines.pop()
        eol = "\r" if lines[0].endswith("\r") else ""
        if live is None:
            if record_insert(lines, ["### " + ident] + new, eol):
                newline = True
        else:
            start, end = record_field_block(lines, live)
            block = [line + eol for line in new]
            if live["state"] == "open" or live["record"] == stem:
                lines[start:end] = block
            else:
                # The id comes from the key, not from a counter: two branches never give one id to two texts.
                copy = "%s-before-%s" % (ident, re.sub(r"[^a-z0-9-]", "-", key.lower()))
                if any(entry["id"] == copy for entry in entries):
                    refused.append("%s: the superseded copy id is already used" % shown)
                    continue
                head = live["line"]
                lines[head:end] = (
                    block + [eol, "### " + copy + eol] + lines[head:end] + ["- superseded: " + ident + eol]
                )
        book["text"] = "\n".join(lines) + ("\n" if newline else "")

        # The record of an answer holds nothing of the task or the tree: two branches write the same bytes.
        if proof:
            body, answer = record_answer((task, project), key, point)
            parts = (rule, "%s: %s" % (key, " ".join(answer.split())), record_options(body), taker, key)
        else:
            parts = (row["what"], row["why"], "; ".join(row["option"]), taker, row["where"])
        text = "# %s\n\n- what: %s\n- why: %s\n- options: %s\n- taken by: %s\n- where: %s\n" % ((point,) + parts)
        if any(page_has_secret(line) or page_names_secret_path(line) for line in page_lines(text)):
            refused.append("%s: the record text holds a secret or a secret path" % shown)
            continue
        previous = live["record"] if live else None
        if previous and previous != stem and PAGE_STEM.fullmatch(previous):
            older = os.path.join(record_dir, previous + ".md")
            if is_record_file(older):
                text = "---\nsupersedes: %s\n---\n%s" % (previous, text)
                record_mark(older, stem, records, marks)
        elif previous == stem and is_record_file(target):
            text = record_head(record_text(target, "a decision record")) + text
        records[target] = text

    if refused:
        for message in refused:
            sys.stderr.write("harness-direction: record: %s\n" % message)
        return 1
    outputs = [(path, text.encode("utf-8")) for path, text in list(records.items()) + list(marks.items())]
    findings = []
    for book in books.values():
        data = book["text"].encode("utf-8")
        if data == book["data"]:
            continue
        findings.extend(page_lint(book["path"], data, page_dir, book["data"], limits)[0])
        outputs.append((book["path"], data))
    if findings:
        sys.stderr.write("".join(findings))
        return 1
    # Every output is read before the first write, so that an unreadable one stops the run with nothing written.
    # The order, new records, marks, pages, lets a run after a crash finish the work.
    outputs = [(path, data) for path, data in outputs if record_differs(path, data)]
    if any(path in records for path, _ in outputs):
        os.makedirs(record_dir, exist_ok=True)
    for path, data in outputs:
        write_text(path, data.decode("utf-8"))
    return 0


# Python exits 1 on a traceback, which would read as findings.
try:
    sys.exit(main(*sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: record: %s\n" % exc)
    sys.exit(2)
except RowRefused as exc:
    sys.stderr.write("harness-direction: record: %s\n" % exc)
    sys.exit(1)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: record: cannot read an input or write a page\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: record: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$(direction_page_py)"$'\n'"$(direction_page_lint_py)"$'\n'"$(direction_context_py)"$'\n'"$(direction_aspects_py)"$'\n'"$(direction_page_rows_py)"$'\n'"$py" \
    "$tree" "$pages" "$task" "$project" "$approved" <<<"$aspects" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: record: the program failed with status $rc" >&2
  return 2
}

# direction_page_merge merge-page <base> <main> <card>: see the header. A plain call, so errexit is on in this body.
direction_page_merge() {
  [ $# -eq 4 ] || direction_bad_usage "merge-page: expected <base> <main> <card>"
  shift
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  local py="" rc=0
  IFS= read -r -d '' py <<'PYEOF' || true
def merge_say(text):
    sys.stderr.write("harness-direction: merge-page: %s\n" % text)


def merge_parse(side, data):
    """Returns (page, entries, line of each frontmatter key), else None after one line per reason to refuse."""
    page, entries, problems, head_at = page_parse(data)
    refusals = [problem for problem in problems if problem[1] in PAGE_PARSE_RULES]
    seen = set()
    for entry in entries:
        if entry["id"] in seen:
            refusals.append((entry["line"], "page-duplicate-id", "repeated entry id"))
        seen.add(entry["id"])
    for line, rule, message in sorted(refusals, key=lambda refusal: refusal[0]):
        merge_say("%s version: line %d: %s: %s" % (side, line, rule, message))
    return None if refusals else (page, entries, head_at)


def merge_split(data, parsed):
    """A version that parses, cut into units. Lines keep their "\r". "head" maps a frontmatter key to its line.
    "blocks" maps ("title",), ("section", name) and ("entry", id) to their lines, in page order."""
    page, entries, head_at = parsed
    lines = data.decode("utf-8").split("\n")
    newline = lines[-1] == ""
    if newline:
        lines.pop()
    eol = "\r" if lines[0].endswith("\r") else ""
    lone_cr = not newline and lines[-1].endswith("\r")
    # A last line without its newline has no CR either, and it may move up in the result.
    if not newline and eol and not lone_cr:
        lines[-1] += eol
    end = page_head_end([record_bare(line) for line in lines])
    headings = record_headings(lines)
    blocks = {("title",): lines[end + 1:headings[0][0] if headings else len(lines)]}
    for position, (start, section) in enumerate(headings):
        stop = headings[position + 1][0] if position + 1 < len(headings) else len(lines)
        own = [entry for entry in entries if start < entry["line"] - 1 < stop]
        blocks["section", section] = lines[start:own[0]["line"] - 1 if own else stop]
        for entry in own:
            blocks["entry", entry["id"]] = lines[entry["line"] - 1:entry["end_line"]]
    return {
        "aspect": page["aspect"], "lines": lines, "end": end, "newline": newline, "eol": eol, "lone_cr": lone_cr,
        "head_at": head_at, "head": {key: lines[number - 1] for key, number in head_at.items()},
        "blocks": blocks, "entries": {entry["id"]: entry for entry in entries},
    }


def merge_trimmed(block):
    """(content, trailing blank lines) of a block."""
    end = len(block)
    while end and not record_bare(block[end - 1]).strip(" \t"):
        end -= 1
    return block[:end], block[end:]


def merge_value(version, unit):
    """What the unit rule compares; None for an absent unit."""
    if unit[0] == "head":
        line = version["head"].get(unit[1])
        return None if line is None else record_bare(line)
    block = version["blocks"].get(unit)
    if block is None:
        return None
    text = [record_bare(line) for line in merge_trimmed(block)[0]]
    return (version["entries"][unit[1]]["section"], text) if unit[0] == "entry" else text


def merge_pick(base, main, card):
    """The side a unit is taken from, "main" or "card"; None when the two changed it in different ways."""
    if main == card:
        return "main"
    if main == base:
        return "card"
    if card == base:
        return "main"
    return None


def merge_same_choice(main, card):
    """The equality exception: two entries that hold one choice under one rule, so the text of main stays."""
    if main is None or card is None or not main["rule"]:
        return False
    if any(main[name] != card[name] for name in ("section", "state", "rule", "field", "superseded")):
        return False
    return row_canonical(main["field"], main["value"]) == row_canonical(card["field"], card["value"])


def merge_prose(version, ident):
    """The lines of an entry besides its heading and field block, without blank edges; none for an absent entry."""
    entry = version["entries"].get(ident)
    if entry is None:
        return []
    start, end = record_field_block(version["lines"], entry)
    lines = version["lines"][entry["line"]:start] + version["lines"][end:entry["end_line"]]
    text = [record_bare(line) for line in merge_trimmed(lines)[0]]
    while text and not text[0].strip(" \t"):
        del text[0]
    return text


def merge_card_held(base, main, card, ident):
    """True when the whole change that the card made to an entry is in main, apart from its link to its record."""
    b, m, c = (version["entries"].get(ident) for version in (base, main, card))

    def held(entry, key):
        if entry is None:
            return None
        return row_canonical(entry["field"], entry["value"]) if key == "value" else entry[key]

    for key in PAGE_FIELD_KEYS:
        if held(c, key) == held(b, key) or held(c, key) == held(m, key):
            continue
        if key == "record" and c["record"]:
            continue
        if key == "source" and c["section"] == "direction" and c["source"] and c["source"] == c["record"]:
            continue
        return False
    return merge_prose(card, ident) in (merge_prose(base, ident), merge_prose(main, ident))


def merge_units(base, main, card):
    """Returns ({unit of the result: side it is taken from}, conflict messages)."""
    sides = {"main": main, "card": card}
    sections = list(PAGE_SECTIONS.values())
    idents = dict.fromkeys(ident for version in (main, card, base) for ident in version["entries"])
    units = [("head", key) for key in PAGE_HEAD_KEYS] + [("title",)]
    units += [("section", name) for name in sections] + [("entry", ident) for ident in idents]

    chosen = {}
    conflicted = set()
    for unit in units:
        side = merge_pick(*(merge_value(version, unit) for version in (base, main, card)))
        if side is None and unit[0] == "entry":
            # record names the task only through record and, in ## Direction, source; every other change that only
            # the card made would be lost without a conflict.
            same = merge_same_choice(main["entries"].get(unit[1]), card["entries"].get(unit[1]))
            if same and merge_card_held(base, main, card, unit[1]):
                side = "main"
        if side is None:
            conflicted.add(unit)
        elif merge_value(sides[side], unit) is not None:
            chosen[unit] = side

    needed = {sides[side]["entries"][unit[1]]["section"] for unit, side in chosen.items() if unit[0] == "entry"}
    aspect = record_shown(main["aspect"])
    messages = []
    for unit in units:
        if unit[0] == "entry":
            name = record_shown("%s#%s" % (main["aspect"], unit[1]))
        elif unit[0] == "head":
            name = "%s: frontmatter key %s" % (aspect, unit[1])
        elif unit[0] == "section":
            name = "%s: section %s" % (aspect, unit[1])
        else:
            name = "%s: title" % aspect
        if unit in conflicted:
            messages.append("%s: changed on both sides" % name)
        elif unit[0] == "section" and unit not in chosen and unit[1] in needed:
            messages.append("%s: removed on one side while an entry of it is kept" % name)
    return chosen, messages


def merge_assemble(main, card, chosen):
    """The bytes of the result: main is the skeleton."""
    sides = {"main": main, "card": card}
    eol = main["eol"]

    def from_card(lines):
        return [record_bare(line) + eol for line in lines]

    out = [main["lines"][0]]
    keys = {number - 1: key for key, number in main["head_at"].items()}
    for index in range(1, main["end"]):
        key = keys.get(index)
        if key is None or chosen.get(("head", key)) == "main":
            out.append(main["lines"][index])
        elif ("head", key) in chosen:
            out += from_card([card["head"][key]])
    out += from_card([line for key, line in card["head"].items() if key not in main["head"] and ("head", key) in chosen])
    out.append(main["lines"][main["end"]])

    rank = list(PAGE_SECTIONS.values()).index
    sections = [unit[1] for unit in main["blocks"] if unit[0] == "section" and unit in chosen]
    for unit in card["blocks"]:
        if unit[0] == "section" and unit in chosen and unit[1] not in sections:
            at = next((i for i, name in enumerate(sections) if rank(name) > rank(unit[1])), len(sections))
            sections.insert(at, unit[1])

    def kept(version, name):
        """The entries of the result that stand in this section, in the order of the version."""
        return [
            unit for unit in version["blocks"]
            if unit[0] == "entry" and unit in chosen and version["entries"][unit[1]]["section"] == name
            and sides[chosen[unit]]["entries"][unit[1]]["section"] == name
        ]

    order = [("title",)]
    for name in sections:
        stayed = kept(main, name)
        order += [("section", name)] + stayed + [unit for unit in kept(card, name) if unit not in stayed]

    # The pairs of blocks that are neighbours in main; they stay as main has them.
    neighbours = set(zip(main["blocks"], list(main["blocks"])[1:]))
    previous = None
    blanks = []
    for unit in order:
        if previous is not None and not blanks and (previous, unit) not in neighbours:
            out.append(eol)
        content = merge_trimmed(sides[chosen[unit]]["blocks"][unit])[0]
        out += from_card(content) if chosen[unit] == "card" else content
        if unit in main["blocks"]:
            blanks = merge_trimmed(main["blocks"][unit])[1]
        else:
            blanks = from_card(merge_trimmed(card["blocks"][unit])[1])
        if unit != order[-1] or unit == list(main["blocks"])[-1]:
            out += blanks
        previous = unit

    newline = main["newline"] or order[-1] not in main["blocks"]
    if not newline and eol and not main["lone_cr"]:
        out[-1] = record_bare(out[-1])
    return ("\n".join(out) + ("\n" if newline else "")).encode("utf-8")


def main(base_path, main_path, card_path):
    inputs = (("base", base_path), ("main", main_path), ("card", card_path))
    data = {side: page_read(path, "the %s version" % side) for side, path in inputs}
    versions = {}
    for side, raw in data.items():
        # An empty base is an add/add: it holds no unit and is not a page.
        if side == "base" and not raw:
            versions[side] = {"head": {}, "blocks": {}, "entries": {}}
            continue
        parsed = merge_parse(side, raw)
        if parsed is not None:
            versions[side] = merge_split(raw, parsed)
    if len(versions) != len(data):
        return 1

    chosen, conflicts = merge_units(versions["base"], versions["main"], versions["card"])
    for message in conflicts:
        merge_say(message)
    if conflicts:
        return 1
    result = merge_assemble(versions["main"], versions["card"], chosen)
    if merge_parse("merged", result) is None:
        return 1
    if result != data["main"]:
        write_text(main_path, result.decode("utf-8"))
    return 0


# Python exits 1 on a traceback, which would read as a conflict.
try:
    sys.exit(main(*sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    merge_say(exc)
    sys.exit(2)
except (OSError, RetroRefused):
    merge_say("cannot read an input or write the result")
    sys.exit(2)
except BaseException as exc:
    merge_say("unexpected %s" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$(direction_page_py)"$'\n'"$(direction_page_rows_py)"$'\n'"$py" "$@" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: merge-page: the program failed with status $rc" >&2
  return 2
}

# direction_page_report report <args...>: see the header. A plain call, so errexit is on in this body.
direction_page_report() {
  local orig
  local tree="" task="" project_arg="" diffs="" project="" pages="" scan="" root="" dir="" listed="" requests=""
  local py="" rc=0
  orig=("$@")
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --tree | --task-dir | --project-dir)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          direction_bad_usage "report: $1 needs a directory"
        fi
        case "$1" in
          --tree)
            [ -z "$tree" ] || direction_bad_usage "report: repeated option: $1"
            tree="$2"
            ;;
          --task-dir)
            [ -z "$task" ] || direction_bad_usage "report: repeated option: $1"
            task="$2"
            ;;
          --project-dir)
            [ -z "$project_arg" ] || direction_bad_usage "report: repeated option: $1"
            project_arg="$2"
            ;;
        esac
        shift 2
        ;;
      --diffs)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          direction_bad_usage "report: $1 needs a file"
        fi
        [ -z "$diffs" ] || direction_bad_usage "report: repeated option: $1"
        diffs="$2"
        shift 2
        ;;
      -*) direction_bad_usage "report: unknown option: $1" ;;
      *) direction_bad_usage "report: unexpected operand" ;;
    esac
  done
  [ -n "$tree" ] || direction_bad_usage "report: --tree is required"
  if [ -n "$task" ] && [ -n "$project_arg" ]; then
    direction_bad_usage "report: only one of --task-dir and --project-dir"
  fi
  if [ -n "$diffs" ] && { [ ! -f "$diffs" ] || [ ! -r "$diffs" ]; }; then
    echo "harness-direction: report: cannot read the diffs file" >&2
    return 2
  fi

  tree="$(direction_tree_path "$tree")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  if [ -n "$task" ]; then
    project="$(direction_project_dir --task-dir "$task")" || rc=$?
  elif [ -n "$project_arg" ]; then
    project="$(direction_project_dir --project-dir "$project_arg")" || rc=$?
  fi
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  pages="$(direction_pages_dir "$tree" "$project")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"

  scan="$(direction_scan_pages "$tree" "$pages")" || return 2
  case $'\n'"$scan" in
    *$'\napproved '*) ;;
    *) return 0 ;;
  esac

  # .tasks/ exists only in the main checkout, so the inboxes are looked up there and not in the tree.
  root="$("$HARNESS_DIRECTION_SELF_ROOT/bin/harness-root" --cwd "$tree")" || return 2
  for dir in "$root"/.tasks/*/inbox; do
    [ -d "$dir" ] || continue
    if ! listed="$("$HARNESS_DIRECTION_SELF_ROOT/bin/harness-inbox" list --task-dir "${dir%/inbox}")"; then
      printf 'harness-direction: report: cannot list the inbox %q\n' "$dir" >&2
      return 2
    fi
    requests="$requests$listed"$'\n'
  done

  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  IFS= read -r -d '' py <<'PYEOF' || true
REPORT_WITHHELD = "<withheld: a secret or a secret path>"
REPORT_DIFF_CONTROL = re.compile(r"[\x00-\x08\x0a-\x1f\x7f]")
# The markers of a private key block. The lookahead also finds two markers that share their dashes.
REPORT_KEY_MARKER = re.compile(r"(?=-----(BEGIN|END) ([A-Z ]*PRIVATE KEY)-----)")


def report_shown(text, control=PAGE_CONTROL):
    """The form in which the report prints a text that an agent or a file name supplied."""
    if page_has_secret(text) or page_names_secret_path(text):
        return REPORT_WITHHELD
    return control.sub(" ", text)


def report_diff_lines(lines):
    """The diff lines as printed. A private key block is withheld as a whole, closed or not: the secret pattern
    matches only its BEGIN line, so the body cannot be filtered line by line."""
    shown = []
    open_blocks = set()  # the labels of the key blocks that have no END marker yet
    for line in lines:
        held = bool(open_blocks)
        for edge, label in REPORT_KEY_MARKER.findall(line):
            if edge == "BEGIN":
                open_blocks.add(label)
                held = True
            else:
                open_blocks.discard(label)
        shown.append("    " + (REPORT_WITHHELD if held else report_shown(line, REPORT_DIFF_CONTROL)))
    return shown


def report_pages(tree, pages, scan):
    """[(aspect, approval, entries)] of every listed page, in aspect order."""
    page_directory(tree, pages)
    found = []
    for line in scan.split("\n"):
        approval, _, rel = line.partition(" ")
        if approval not in ("approved", "draft"):
            raise PageInputError("a page file name holds a line break")
        path = os.path.join(tree, rel)
        _, entries, problems, _ = page_parse(page_read(path, "the page %s" % page_shown(path)))
        if any(rule in PAGE_PARSE_RULES for _, rule, _ in problems):
            raise PageInputError("the page %s does not parse" % page_shown(path))
        found.append((os.path.splitext(os.path.basename(rel))[0], approval, entries))
    return sorted(found, key=lambda item: item[0])


def report_decision(records, entry):
    """The what line of the record of the entry, else its rule."""
    record = entry["record"]
    if record and PAGE_STEM.fullmatch(record):
        path = os.path.join(records, record + ".md")
        if is_record_file(path):
            try:
                lines = page_lines(page_read(path, "a decision record").decode("utf-8"))
            except UnicodeDecodeError:
                raise PageInputError("a decision record is not UTF-8")
            for line in lines:
                if line.startswith("- what: "):
                    return line[len("- what: "):]
    return entry["rule"] or ""


def report_requests(listing):
    """{aspect: [(point, question id, question)]} of the lines of `harness-inbox list` that name a point."""
    waiting = {}
    for line in listing.split("\n"):
        fields = line.split("\t", 3)
        if len(fields) != 4:
            continue
        match = ROW_POINT.match(fields[3])
        if match is None or not fields[3].startswith(":", match.end()):
            continue
        point = match.group(0)
        item = (point, fields[0], fields[3][match.end() + 1:].strip())
        waiting.setdefault(point.partition("#")[0], []).append(item)
    return waiting


def report_grouped(title, groups):
    """A section with one #### heading per aspect."""
    out = ["", title]
    for aspect in sorted(groups):
        out.append("#### " + report_shown(aspect))
        out.extend(groups[aspect])
    return out if groups else out + ["none"]


def main(tree, pages, scan, diffs):
    found = report_pages(tree, pages, scan)
    records = page_directory(tree, os.path.join(pages, "decisions"))

    decisions = {}
    unenforced = []
    for aspect, approval, entries in found:
        for entry in entries:
            if entry["superseded"] is not None or entry["state"] == "open":
                continue
            point = report_shown("%s#%s" % (aspect, entry["id"]))
            if entry["by"] == "agent":
                item = "- %s: %s" % (point, report_shown(report_decision(records, entry)))
                if entry["record"]:
                    item += " (record %s)" % report_shown(entry["record"])
                decisions.setdefault(aspect, []).append(item)
            if approval == "approved" and entry["section"] == "rules" and entry["check"] == "none exists yet":
                unenforced.append("- unenforced: %s" % point)

    listing = sys.stdin.buffer.read().decode("utf-8", "replace")
    waiting = {
        aspect: [
            "- %s: %s: %s" % (report_shown(point), report_shown(ident), report_shown(question))
            for point, ident, question in items
        ]
        for aspect, items in report_requests(listing).items()
    }

    applied = []
    if diffs:
        lines = page_lines(page_read(diffs, "the diffs file").decode("utf-8", "replace"))
        applied = report_diff_lines(lines)

    out = ["", "## Direction (%s)" % report_shown(pages)]
    out += report_grouped("### Agent decisions", decisions)
    out += report_grouped("### Decision requests waiting", waiting)
    out += ["", "### Unenforced rules"] + (unenforced or ["none"])
    if applied:
        out += ["", "### Applied review diffs"] + applied
    # One write at the end: a failure above leaves stdout empty.
    sys.stdout.buffer.write(("\n".join(out) + "\n").encode("utf-8", "replace"))
    sys.stdout.flush()
    return 0


# Python exits 1 on a traceback, which would read as a DEFERRED line.
try:
    sys.exit(main(*sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: report: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: report: cannot read an input or write the result\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: report: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$(direction_page_py)"$'\n'"$(direction_page_rows_py)"$'\n'"$(direction_page_lint_py)"$'\n'"$py" \
    "$tree" "$pages" "$scan" "$diffs" <<<"$requests" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: report: the program failed with status $rc" >&2
  return 2
}

direction_page() {
  local what="${1:-}"
  if [ "$what" = report ]; then
    direction_page_report "$@"
    return
  fi
  if [ "$what" = page ]; then
    # Not tested with `||` or `if`: that would switch errexit off inside the write path.
    direction_page_write "$@"
    return
  fi
  if [ "$what" = record ]; then
    direction_page_record "$@"
    return
  fi
  if [ "$what" = merge-page ]; then
    direction_page_merge "$@"
    return
  fi
  printf 'harness-direction: page: %s is not built yet\n' "$what" >&2
  return 1
}
