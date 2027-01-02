# shellcheck shell=bash
# Census module of harness-direction: describes the tracked files and manifests of a git checkout.
# Sourced by bin/harness-direction; never executed. Bash 3.2 compatible, Python 3.11 standard library only.
#
# Usage: harness-direction census --tree DIR
#   Prints one JSON object with the keys languages, top_level_dirs, dependencies, frameworks, modules,
#   build_plugins, build_settings, platform_targets, tests and ci. census lists the git index; only check adds the
#   untracked files that git does not ignore, through direction_census_run. The listed manifests are read from the
#   working tree, with no build tool and no network access.
# Exit codes: 0 clean; 1 a manifest is unreadable (the whole JSON is still printed, one line per manifest on
#   stderr) or git is absent (a DEFERRED line on stdout); 2 usage or not a git checkout.
# Contract: the caller provides direction_bad_usage, h_have and HARNESS_DIRECTION_SELF_ROOT.
#   direction_census_files_py prints the shared definitions, with both listings (tracked_paths and scan_files);
#   sourcing only defines the three functions.

# Prints the file list, extension map and glob definitions shared with the check module.
# Place the text after retro_common_py (which retro_py adds) and before the caller's program.
direction_census_files_py() {
  cat <<'PYEOF'
import fnmatch
import posixpath

GIT_DROP = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY")
FILE_MODES = ("100644", "100755")

LANGUAGE_EXT = (
    ("Python", "py"),
    ("Kotlin", "kt kts"),
    ("Java", "java"),
    ("Swift", "swift"),
    ("JavaScript", "js jsx mjs cjs"),
    ("TypeScript", "ts tsx mts cts"),
    ("Go", "go"),
    ("Rust", "rs"),
    ("Ruby", "rb"),
    ("PHP", "php"),
    ("C", "c h"),
    ("C++", "cpp cc cxx hpp hh"),
    ("C#", "cs"),
    ("Objective-C", "m"),
    ("Objective-C++", "mm"),
    ("Dart", "dart"),
    ("Scala", "scala"),
    ("Shell", "sh bash zsh"),
    ("HTML", "html"),
    ("CSS", "css"),
    ("SCSS", "scss"),
    ("SQL", "sql"),
    ("Vue", "vue"),
    ("Svelte", "svelte"),
)
LANGUAGE_OF = {ext: name for name, exts in LANGUAGE_EXT for ext in exts.split()}

MAX_BYTES = 1048576


def refuse(reason, tree):
    sys.stderr.write("%s%s\n" % (reason, short(tree)))
    sys.exit(2)


def census_git(tree, *args):
    drop = GIT_DROP
    # In card mode harness-merge pins the git directory and work tree, because the card writes <tree>/.git.
    if os.environ.get("HARNESS_CARD_ID"):
        drop = tuple(name for name in drop if name not in ("GIT_DIR", "GIT_WORK_TREE"))
    env = {key: value for key, value in os.environ.items() if key not in drop}
    env["GIT_OPTIONAL_LOCKS"] = "0"
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_TERMINAL_PROMPT"] = "0"
    # A repository's own fsmonitor setting names a command that git would run while it lists files.
    cmd = ["git", "--no-pager", "-c", "core.fsmonitor=false", "-C", tree] + list(args)
    return subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, env=env)


def tracked_paths(tree):
    inside = census_git(tree, "rev-parse", "--is-inside-work-tree")
    if inside.returncode != 0 or inside.stdout.strip() != b"true":
        refuse("harness-direction: census: not a git checkout: ", tree)
    shown = census_git(tree, "rev-parse", "--show-prefix")
    listed = census_git(tree, "ls-files", "-z", "-s")
    if shown.returncode != 0 or listed.returncode != 0:
        refuse("harness-direction: census: cannot list tracked files: ", tree)
    # The secret filter sees the whole path, also when the tree is a subdirectory of the checkout.
    prefix = shown.stdout.decode("utf-8", errors="replace").removesuffix("\n")
    seen = set()
    for entry in listed.stdout.decode("utf-8", errors="replace").split("\0"):
        if not entry:
            continue
        meta, path = entry.split("\t", 1)
        # Symlinks and submodule entries are not files of this tree.
        if meta.split(" ", 1)[0] not in FILE_MODES:
            continue
        # A conflicted index lists one path once per stage.
        if path in seen:
            continue
        if secret_path(prefix + path):
            continue
        seen.add(path)
    return seen


def scan_files(tree):
    """The sorted regular files of the tree: tracked, or untracked and not ignored; secret paths dropped."""
    paths = set(tracked_paths(tree))
    shown = census_git(tree, "rev-parse", "--show-prefix")
    others = census_git(tree, "ls-files", "-z", "--others", "--exclude-standard")
    if shown.returncode != 0 or others.returncode != 0:
        refuse("harness-direction: census: cannot list files: ", tree)
    prefix = shown.stdout.decode("utf-8", errors="replace").removesuffix("\n")
    for path in others.stdout.decode("utf-8", errors="replace").split("\0"):
        if path and not secret_path(prefix + path):
            paths.add(path)
    root = os.path.realpath(tree)
    kept = []
    for path in sorted(paths):
        full = os.path.join(tree, path)
        try:
            mode = os.lstat(full).st_mode
        except OSError:
            continue
        # A link on the way, also a linked directory, would lead the read away from the listed path.
        if stat.S_ISREG(mode) and os.path.realpath(full) == os.path.join(root, path):
            kept.append(path)
    return kept


def extension(path):
    return posixpath.splitext(path)[1][1:]


def split_dir(directory):
    return directory.split("/") if directory else []


def glob_match(pattern, parts):
    reach = {0}
    for segment in pattern:
        if segment == "**":
            reach = set(range(min(reach), len(parts) + 1))
        else:
            reach = {n + 1 for n in reach if n < len(parts) and fnmatch.fnmatchcase(parts[n], segment)}
        if not reach:
            return False
    return len(parts) in reach
PYEOF
}

direction_census() {
  # An empty DIR is refused here because git -C "" stays in the current directory.
  if [ $# -ne 3 ] || [ "$2" != "--tree" ] || [ -z "$3" ]; then
    direction_bad_usage "census: expected --tree DIR"
  fi
  if ! h_have git; then
    printf 'DEFERRED (tool-absent:git): harness-direction'
    printf ' %q' "$@"
    printf '\n'
    return 1
  fi
  direction_census_run "$3"
}

# direction_census_run <tree> [untracked]: prints the census of the tree. The caller has checked the arguments and
# git. With the second argument the untracked files that git does not ignore are counted too: the new files of a
# task stay untracked until they are staged, and check has to see them. census itself stays on the git index.
direction_census_run() {
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh"
  local py=""
  IFS= read -r -d '' py <<'PYEOF' || true
import tomllib
import xml.etree.ElementTree

PYTEST_FILES = ("pytest.toml", ".pytest.toml", "pytest.ini", ".pytest.ini")
JEST_FILES = tuple("jest.config." + ext for ext in ("js", "ts", "mjs", "mts", "cjs", "cts", "json"))
JS_EXT = ("js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts")
JVM_EXT = ("java", "kt")

CI_FILES = {
    ".gitlab-ci.yml": "gitlab-ci",
    "azure-pipelines.yml": "azure-pipelines",
    ".circleci/config.yml": "circleci",
    "Jenkinsfile": "jenkins",
    ".travis.yml": "travis",
}

TEXT_CAP = 4096
FIELDS = (
    ("D", "dependencies"),
    ("F", "frameworks"),
    ("M", "modules"),
    ("B", "build_plugins"),
    ("S", "build_settings"),
    ("P", "platform_targets"),
)


def test_rule(path):
    parts = path.split("/")
    base = parts[-1]
    dirs = parts[:-1]
    ext = extension(base)
    pairs = list(zip(dirs, dirs[1:]))
    if base in PYTEST_FILES:
        return base
    if base in JEST_FILES:
        return "jest.config.*"
    for pattern in ("test_*.py", "*_test.py", "*_test.go"):
        if fnmatch.fnmatchcase(base, pattern):
            return pattern
    for pattern in ("*.test.*", "*.spec.*"):
        if ext in JS_EXT and fnmatch.fnmatchcase(base, pattern):
            return pattern
    if ext in JS_EXT and "__tests__" in dirs:
        return "__tests__/"
    for source_set in ("test", "androidTest"):
        if ext in JVM_EXT and ("src", source_set) in pairs:
            return "src/%s/" % source_set
    if fnmatch.fnmatchcase(base, "test-*.sh"):
        return "test-*.sh"
    return None


def ci_system(path):
    if posixpath.dirname(path) == ".github/workflows" and path.endswith((".yml", ".yaml")):
        return "github-actions"
    return CI_FILES.get(path)


# --- emitted text ---

AUTHORITY_END = re.compile(r'[/\s"]')
URL_END = re.compile(r'[\s"#]')


def scrub(text):
    """Removes URL userinfo and query strings; linear in the length of the text."""
    # Raw source text can write a slash as backslash and slash; such a URL carries credentials too.
    joined = text.replace("\\/", "/")
    if "://" not in joined:
        return text
    pieces = joined.split("://")
    out = [pieces[0]]
    in_query = False
    for piece in pieces[1:]:
        if in_query:
            # A query that holds a URL of its own runs on past that separator.
            stop = URL_END.search(piece)
            if stop:
                out.append(piece[stop.start():])
                in_query = False
            continue
        stop = AUTHORITY_END.search(piece)
        at = piece.rfind("@", 0, stop.start() if stop else len(piece))
        if at >= 0:
            piece = piece[at + 1:]
        stop = URL_END.search(piece)
        end = stop.start() if stop else len(piece)
        mark = piece.find("?", 0, end)
        if mark >= 0:
            piece = piece[:mark] + piece[end:]
            in_query = stop is None
        out.append("://" + piece)
    return "".join(out)


def clean(text):
    """The one step every emitted string passes: credentials go before the length cap."""
    return short(scrub(text))


# --- records ---

BY_PATH = {}
RECORDS_AT = {}
MEMO = {}


def new_record(path, kind, fields):
    return {
        "path": path,
        "dir": posixpath.dirname(path),
        "kind": kind,
        "fields": fields,
        "data": {},
        "entries": {field: [] for field, _ in FIELDS},
        "modules": [],
        "edges": [],
        "unreadable": False,
    }


def mark_unreadable(record):
    record["unreadable"] = True
    record["entries"] = {field: [] for field, _ in FIELDS}
    record["modules"] = []
    record["edges"] = []
    for field in record["fields"]:
        entry = {"name": posixpath.basename(record["path"]), "path": record["path"], "state": "unreadable"}
        record["entries"][field].append(entry)


def add_dependency(record, name, version, scope):
    entry = {"name": name, "version": version, "scope": scope, "path": record["path"], "state": "fact"}
    record["entries"]["D"].append(entry)


def add_plugin(record, name, version):
    record["entries"]["B"].append({"name": name, "version": version, "path": record["path"], "state": "fact"})


def add_value(record, field, name, value):
    record["entries"][field].append({"name": name, "value": value, "path": record["path"], "state": "fact"})


def add_module(record, name, directory, uses, member=None):
    record["modules"].append({"name": name, "directory": directory, "uses": set(uses), "member": member})


def readable(directory, kind):
    for record in RECORDS_AT.get((directory, kind), []):
        if not record["unreadable"]:
            return record
    return None


def need(value, kind):
    if not isinstance(value, kind):
        raise ValueError("wrong type")
    return value


def table(data, key):
    return need(data.get(key, {}), dict)


def array(data, key):
    return need(data.get(key, []), list)


def strings(data, key):
    return [need(item, str) for item in array(data, key)]


def optional_string(data, key):
    return need(data[key], str) if key in data else None


def join_dir(base, relative):
    joined = posixpath.normpath(posixpath.join(base, relative))
    return "" if joined == "." else joined


def ancestors(directory):
    while True:
        yield directory
        if directory in ("", "/"):
            return
        directory = posixpath.dirname(directory)


def match_dirs(base, patterns, directories):
    included = set()
    excluded = set()
    for pattern in patterns:
        negated = pattern.startswith("!")
        parts = split_dir(join_dir(base, pattern[1:] if negated else pattern))
        hits = {d for d in directories if glob_match(parts, split_dir(d))}
        (excluded if negated else included).update(hits)
    return included - excluded


def kind_dirs(kind):
    if kind not in MEMO:
        MEMO[kind] = {directory for directory, found in RECORDS_AT if found == kind}
    return MEMO[kind]


# --- package.json ---

NPM_KEYS = ("dependencies", "devDependencies", "peerDependencies", "optionalDependencies")


def read_package_json(text, record):
    doc = need(json.loads(text), dict)
    uses = set()
    for key in NPM_KEYS:
        for name, version in table(doc, key).items():
            add_dependency(record, name, need(version, str), key)
            uses.add(name)
    for name, value in table(doc, "engines").items():
        add_value(record, "P", name, need(value, str))
    patterns = None
    if "workspaces" in doc:
        found = doc["workspaces"]
        if isinstance(found, dict):
            found = array(found, "packages")
        patterns = [need(item, str) for item in need(found, list)]
    record["data"] = {"name": optional_string(doc, "name"), "uses": uses, "workspaces": patterns}


def resolve_package_json(record):
    patterns = record["data"]["workspaces"]
    if patterns is None:
        return
    members = {}
    for directory in match_dirs(record["dir"], patterns, kind_dirs("package.json")):
        member = readable(directory, "package.json")
        if member is not None and directory != record["dir"]:
            members[directory] = member
    names = {directory: member["data"]["name"] or directory or "." for directory, member in members.items()}
    known = set(names.values())
    for directory, member in members.items():
        uses = member["data"]["uses"] & known
        add_module(record, names[directory], directory, uses, member["path"])


# --- Python manifests ---

REQUIREMENT_NAME = re.compile(r"\s*([A-Za-z0-9][A-Za-z0-9._-]*)\s*")
REQUIREMENT_AT = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*[ \t]*(?:\[[^\]]*\][ \t]*)?@")
REQUIREMENT_START = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*[ \t]*(?:$|[\[<>=!~;@(])")
MARKER_AFTER_URL = re.compile(r"(?<=\s);")
COMMENT_START = re.compile(r"(?:^|\s)#")
LINE_OPTION = re.compile(r"\s--")


def split_requirement(source):
    text = scrub(source)
    found = REQUIREMENT_NAME.match(text)
    if not found:
        raise ValueError("requirement without a name")
    rest = text[found.end():]
    if rest.startswith("["):
        close = rest.find("]")
        if close < 0:
            raise ValueError("unterminated extras")
        rest = rest[close + 1:].lstrip()
    if rest.startswith("@"):
        marker = MARKER_AFTER_URL.search(rest)
        cut = marker.start() if marker else len(rest)
    else:
        cut = rest.find(";")
        cut = len(rest) if cut < 0 else cut
    return found.group(1), rest[:cut].strip() or None


def poetry_version(spec):
    if isinstance(spec, str):
        return spec
    if isinstance(spec, list):
        for item in spec:
            need(item, dict)
        return None
    return optional_string(need(spec, dict), "version")


def read_pyproject(text, record):
    doc = tomllib.loads(text)
    project = table(doc, "project")
    groups = [("dependencies", array(project, "dependencies"))]
    for group, items in table(project, "optional-dependencies").items():
        groups.append(("optional-dependencies.%s" % group, need(items, list)))
    for group, items in table(doc, "dependency-groups").items():
        kept = [item for item in need(items, list) if not (isinstance(item, dict) and "include-group" in item)]
        groups.append(("dependency-groups.%s" % group, kept))
    for scope, items in groups:
        for item in items:
            name, version = split_requirement(need(item, str))
            add_dependency(record, name, version, scope)
    poetry = table(table(doc, "tool"), "poetry")
    declared = [("tool.poetry.dependencies", table(poetry, "dependencies"))]
    for group, body in table(poetry, "group").items():
        declared.append(("tool.poetry.group.%s.dependencies" % group, table(need(body, dict), "dependencies")))
    for scope, items in declared:
        for name, spec in items.items():
            add_dependency(record, name, poetry_version(spec), scope)
    build = table(doc, "build-system")
    for item in strings(build, "requires"):
        add_plugin(record, *split_requirement(item))
    if "build-backend" in build:
        add_value(record, "S", "build-backend", need(build["build-backend"], str))
    if "requires-python" in project:
        add_value(record, "P", "requires-python", need(project["requires-python"], str))


def joined_lines(text):
    pending = []
    for line in text.split("\n"):
        if line.endswith("\\"):
            pending.append(line[:-1])
            continue
        pending.append(line)
        yield "".join(pending)
        pending = []
    if pending:
        yield "".join(pending)


def read_requirements(text, record):
    for line in joined_lines(text):
        comment = COMMENT_START.search(line)
        if comment:
            line = line[:comment.start()]
        line = line.strip()
        if not line or line.startswith("-"):
            continue
        option = LINE_OPTION.search(line)
        if option:
            line = line[:option.start()].rstrip()
        shown = scrub(line)
        at_form = REQUIREMENT_AT.match(shown)
        located = "://" in shown or shown.startswith((".", "/", "${")) or "/" in shown.split()[0]
        if located and not at_form:
            add_dependency(record, shown, None, "requirements")
            continue
        if not REQUIREMENT_START.match(shown):
            raise ValueError("not a requirement")
        name, version = split_requirement(line)
        add_dependency(record, name, version, "requirements")


# --- Cargo.toml ---

CARGO_TABLES = ("dependencies", "dev-dependencies", "build-dependencies")
CARGO_SETTINGS = ("edition", "rust-version")


def cargo_spec(spec):
    if isinstance(spec, str):
        return {"package": None, "version": spec, "path": None, "inherit": False}
    need(spec, dict)
    return {
        "package": optional_string(spec, "package"),
        "version": optional_string(spec, "version"),
        "path": optional_string(spec, "path"),
        "inherit": need(spec.get("workspace", False), bool),
    }


def cargo_tables(doc):
    for key in CARGO_TABLES:
        yield key, table(doc, key)
    for target, body in table(doc, "target").items():
        need(body, dict)
        for key in CARGO_TABLES:
            yield "target.%s.%s" % (target, key), table(body, key)


def read_cargo(text, record):
    doc = tomllib.loads(text)
    declared = []
    for scope, items in cargo_tables(doc):
        for key, spec in items.items():
            declared.append((scope, key, cargo_spec(spec)))
    workspace = None
    shared = {}
    if "workspace" in doc:
        found = table(doc, "workspace")
        shared = {key: cargo_spec(spec) for key, spec in table(found, "dependencies").items()}
        inherited = table(found, "package")
        for key in CARGO_SETTINGS:
            optional_string(inherited, key)
        workspace = {
            "members": strings(found, "members"),
            "exclude": strings(found, "exclude"),
            "dependencies": shared,
            "package": inherited,
        }
        for key, spec in shared.items():
            add_dependency(record, spec["package"] or key, spec["version"], "workspace.dependencies")
    for scope, key, spec in declared:
        if not spec["inherit"]:
            add_dependency(record, spec["package"] or key, spec["version"], scope)
    name = None
    settings = []
    if "package" in doc:
        package = table(doc, "package")
        name = optional_string(package, "name")
        for key in CARGO_SETTINGS:
            if key not in package:
                continue
            value = package[key]
            if isinstance(value, str):
                add_value(record, "S", key, value)
            elif need(value, dict).get("workspace") is True:
                settings.append(key)
            else:
                raise ValueError("wrong type")
    record["data"] = {
        "declared": declared,
        "workspace": workspace,
        "name": name,
        "package": "package" in doc,
        "settings": settings,
    }


def cargo_workspace(directory):
    for parent in ancestors(directory):
        found = readable(parent, "Cargo.toml")
        if found is not None and found["data"]["workspace"] is not None:
            return found
    return None


def cargo_path_targets(member, root):
    shared = root["data"]["workspace"]["dependencies"]
    for _, key, spec in member["data"]["declared"]:
        if spec["inherit"]:
            base = shared.get(key)
            if base is not None and base["path"] is not None:
                yield join_dir(root["dir"], base["path"])
        elif spec["path"] is not None:
            yield join_dir(member["dir"], spec["path"])


def cargo_modules(record):
    workspace = record["data"]["workspace"]
    root = record["dir"]
    directories = kind_dirs("Cargo.toml")
    excluded = [split_dir(join_dir(root, pattern)) for pattern in workspace["exclude"]]

    def is_excluded_member(directory):
        parts = split_dir(directory)
        return any(glob_match(p, parts[:n]) for p in excluded for n in range(1, len(parts) + 1))

    members = {d for d in match_dirs(root, workspace["members"], directories) if not is_excluded_member(d)}
    if record["data"]["package"]:
        members.add(root)
    queue = list(members)
    while queue:
        member = readable(queue.pop(), "Cargo.toml")
        if member is None:
            continue
        for target in cargo_path_targets(member, record):
            inside = not root or target == root or target.startswith(root + "/")
            if inside and target in directories and target not in members and not is_excluded_member(target):
                members.add(target)
                queue.append(target)
    found = {}
    for directory in members:
        member = readable(directory, "Cargo.toml")
        if member is not None:
            found[directory] = member
    names = {directory: member["data"]["name"] or directory or "." for directory, member in found.items()}
    for directory, member in found.items():
        uses = {names[t] for t in cargo_path_targets(member, record) if t in names}
        add_module(record, names[directory], directory, uses, member["path"])


def resolve_cargo(record):
    data = record["data"]
    root = cargo_workspace(record["dir"])
    shared = root["data"]["workspace"]["dependencies"] if root else {}
    inherited = root["data"]["workspace"]["package"] if root else {}
    for scope, key, spec in data["declared"]:
        if spec["inherit"]:
            base = shared.get(key)
            if base is None:
                add_dependency(record, spec["package"] or key, None, scope)
            else:
                add_dependency(record, base["package"] or key, base["version"], scope)
    for key in data["settings"]:
        if key in inherited:
            add_value(record, "S", key, inherited[key])
    if data["workspace"] is not None:
        cargo_modules(record)


# --- go.mod ---

GO_TOKEN = re.compile(r'\s*(//|"[^"\\]*+(?:\\.[^"\\]*+)*+"|`[^`]*+`|\(|\)|=>|(?:(?!//)[^\s"`()])++)')
GO_ESCAPE = re.compile(r"\\(.)")


def go_tokens(line):
    tokens = []
    line = line.rstrip()
    pos = 0
    while pos < len(line):
        found = GO_TOKEN.match(line, pos)
        if not found:
            raise ValueError("unterminated quote")
        if found.group(1) == "//":
            break
        tokens.append(found.group(1))
        pos = found.end()
    return tokens


def go_value(token):
    if token.startswith('"'):
        return GO_ESCAPE.sub(r"\1", token[1:-1])
    if token.startswith("`"):
        return token[1:-1]
    return token


def read_go_mod(text, record):
    data = {"module": None, "replace": []}
    block = None

    def directive(verb, args):
        if verb == "require":
            if len(args) < 2:
                raise ValueError("require without module and version")
            add_dependency(record, go_value(args[0]), go_value(args[1]), "require")
        elif verb == "replace" and "=>" in args:
            right = args[args.index("=>") + 1:]
            if right:
                data["replace"].append(go_value(right[0]))
        elif verb == "module" and args:
            data["module"] = go_value(args[0])
        elif verb in ("go", "toolchain") and args:
            add_value(record, "S", verb, go_value(args[0]))

    for line in text.split("\n"):
        tokens = go_tokens(line)
        if not tokens:
            continue
        if block is not None:
            if tokens == [")"]:
                block = None
            else:
                directive(block, tokens)
        elif len(tokens) > 1 and tokens[1] == "(":
            if len(tokens) == 2:
                block = tokens[0]
            elif tokens[2:] != [")"]:
                raise ValueError("bad block")
        else:
            directive(tokens[0], tokens[1:])
    if block is not None:
        raise ValueError("unterminated block")
    record["data"] = data


def resolve_go_mod(record):
    name = record["data"]["module"]
    if name is None:
        return
    uses = set()
    for target in record["data"]["replace"]:
        if target.startswith(("./", "../")):
            found = readable(join_dir(record["dir"], target), "go.mod")
            if found is not None and found["data"]["module"] is not None:
                uses.add(found["data"]["module"])
    add_module(record, name, record["dir"], uses)


# --- pom.xml ---

POM_PROPERTIES = ("maven.compiler.release", "maven.compiler.source", "maven.compiler.target")


def xml_value(element, path):
    return (element.findtext(path) or "").strip()


def pom_coordinate(element, default_group):
    group = xml_value(element, "groupId") or default_group
    artifact = xml_value(element, "artifactId")
    if not group or not artifact:
        raise ValueError("coordinate without group or artifact")
    return group, artifact


def read_pom(text, record):
    # A document type can declare entities, so it is refused before the parser sees it.
    if "<!DOCTYPE" in text:
        raise ValueError("document type refused")
    project = xml.etree.ElementTree.fromstring(text)
    for element in project.iter():
        element.tag = element.tag.rpartition("}")[2]
    data = {"group": "", "artifact": "", "deps": [], "modules": []}
    record["data"] = data
    if project.tag != "project":
        return
    data["group"] = xml_value(project, "groupId") or xml_value(project, "parent/groupId")
    data["artifact"] = xml_value(project, "artifactId")
    for element in project.findall("dependencies/dependency"):
        group, artifact = pom_coordinate(element, "")
        data["deps"].append((group, artifact))
        version = xml_value(element, "version") or None
        add_dependency(record, "%s:%s" % (group, artifact), version, xml_value(element, "scope") or "compile")
    for element in project.findall("dependencyManagement/dependencies/dependency"):
        name = "%s:%s" % pom_coordinate(element, "")
        add_dependency(record, name, xml_value(element, "version") or None, "dependencyManagement")
    for path in ("build/plugins/plugin", "build/pluginManagement/plugins/plugin"):
        for element in project.findall(path):
            name = "%s:%s" % pom_coordinate(element, "org.apache.maven.plugins")
            add_plugin(record, name, xml_value(element, "version") or None)
    if project.find("packaging") is not None:
        add_value(record, "S", "packaging", xml_value(project, "packaging"))
    for properties in project.findall("properties"):
        for element in properties:
            if element.tag in POM_PROPERTIES:
                add_value(record, "S", element.tag, (element.text or "").strip())
    data["modules"] = [(m.text or "").strip() for m in project.findall("modules/module")]


def resolve_pom(record):
    members = {}
    for value in record["data"]["modules"]:
        if not value:
            continue
        if value.endswith(".xml"):
            value = posixpath.dirname(value)
        directory = join_dir(record["dir"], value)
        if directory == record["dir"]:
            continue
        member = readable(directory, "pom.xml")
        # An unreadable child keeps its entry here; the merge drops it.
        if member is None and (directory, "pom.xml") in RECORDS_AT:
            continue
        members[directory] = member
    names = {}
    coordinates = {}
    for directory, member in members.items():
        artifact = member["data"]["artifact"] if member else ""
        names[directory] = artifact or directory or "."
        if member:
            coordinates[(member["data"]["group"], artifact)] = names[directory]
    for directory, member in members.items():
        uses = set()
        for group, artifact in member["data"]["deps"] if member else []:
            if group == "${project.groupId}":
                group = member["data"]["group"]
            if (group, artifact) in coordinates:
                uses.add(coordinates[(group, artifact)])
        add_module(record, names[directory], directory, uses, member["path"] if member else None)


# --- version catalog ---

def alias_key(alias):
    return alias.replace("-", ".").replace("_", ".")


def catalog_version(spec, versions):
    if spec is None or isinstance(spec, str):
        return spec
    need(spec, dict)
    if "ref" in spec:
        return catalog_version(versions.get(need(spec["ref"], str)), {})
    for key in ("require", "strictly", "prefer"):
        if key in spec:
            return need(spec[key], str)
    return None


def read_catalog(text, record):
    doc = tomllib.loads(text)
    versions = table(doc, "versions")
    data = {"libraries": {}, "plugins": {}, "bundles": {}, "versions": {}}
    for alias, spec in versions.items():
        value = catalog_version(spec, {})
        if value is not None:
            data["versions"][alias_key(alias)] = value
    for alias, spec in table(doc, "libraries").items():
        version = None
        if isinstance(spec, str):
            parts = scrub(spec).split(":")
            if len(parts) < 2:
                raise ValueError("library without module")
            name = "%s:%s" % (parts[0], parts[1])
            version = parts[2] if len(parts) > 2 else None
        else:
            need(spec, dict)
            if "module" in spec:
                parts = scrub(need(spec["module"], str)).split(":")
                if len(parts) != 2:
                    raise ValueError("bad module")
                name = "%s:%s" % (parts[0], parts[1])
            elif "group" in spec and "name" in spec:
                name = "%s:%s" % (need(spec["group"], str), need(spec["name"], str))
            else:
                raise ValueError("library without module")
            version = catalog_version(spec.get("version"), versions)
        data["libraries"][alias_key(alias)] = (name, version)
        add_dependency(record, name, version, "libraries")
    for alias, spec in table(doc, "plugins").items():
        if isinstance(spec, str):
            name, _, version = scrub(spec).partition(":")
            version = version or None
        else:
            name = need(need(spec, dict).get("id"), str)
            version = catalog_version(spec.get("version"), versions)
        data["plugins"][alias_key(alias)] = (name, version)
        add_plugin(record, name, version)
    for alias, items in table(doc, "bundles").items():
        data["bundles"][alias_key(alias)] = [alias_key(need(item, str)) for item in need(items, list)]
    record["data"] = data


def catalog_of(directory):
    for parent in ancestors(directory):
        found = BY_PATH.get(join_dir(parent, "gradle/libs.versions.toml"))
        if found is not None:
            return {} if found["unreadable"] else found["data"]
    return {}


# --- Gradle and Swift text ---

CLOSER = {"(": ")", "[": "]", "{": "}"}
CODE_WORD = re.compile(r"[^\W\d][\w$]*|\$[\w$]*")
CODE_NUMBER = re.compile(r"\d\w*(?:\.\d\w*)*")
CODE_PUNCT = re.compile(r"\?\.|==|!=|<=|>=|\+\+|--|\+=|-=|->|::|\.\.<|\.\.|=~|&&|\|\||[\s\S]")
STRING_STOP = re.compile(r"""[\\$"'\n]""")
INNER_STOP = re.compile(r"""["'()\[\]{}/]""")
COMMENT_EDGE = re.compile(r"/\*|\*/")
SLASHY_BODY = re.compile(r"[^/\\]*+(?:\\[\s\S][^/\\]*+)*+/")
SWIFT_HASHES = re.compile(r"#++")
SLASHY_AFTER = ("=", "~", "(", ",", ":", "[", "{", "?", "!", "&", "|", ";", "==", "!=", "=~", "&&", "||", "+=")


class Node:
    """A token, a bracket group (items) or a brace block (statements)."""

    __slots__ = ("kind", "value", "start", "end", "items", "statements")

    def __init__(self, kind, value, start, end):
        self.kind = kind
        self.value = value
        self.start = start
        self.end = end
        self.items = []
        self.statements = []


def is_punct(node, *values):
    return node.kind == "p" and node.value in values


def is_word(node, *values):
    return node.kind == "w" and node.value in values


def comment_end(text, pos, nests):
    depth = 0
    for found in COMMENT_EDGE.finditer(text, pos):
        if found.group() == "*/":
            depth -= 1
        elif depth == 0 or nests:
            depth += 1
        if depth == 0:
            return found.end()
    raise ValueError("unterminated comment")


def string_end(text, pos, lang):
    """Returns the position after the string that opens at pos, interpolations included."""
    stack = []

    def open_at(at):
        quote = text[at]
        if text.startswith(quote * 3, at):
            quote = quote * 3
        stack.append(quote)
        return at + len(quote)

    pos = open_at(pos)
    while stack:
        top = stack[-1]
        quoted = top[0] in "\"'"
        found = (STRING_STOP if quoted else INNER_STOP).search(text, pos)
        if not found:
            raise ValueError("unterminated string")
        pos = found.start()
        char = text[pos]
        if quoted:
            raw = lang == "kotlin" and top == '"""'
            if char == "\\" and not raw:
                if lang == "swift" and text.startswith("(", pos + 1):
                    stack.append(")")
                pos += 2
            elif text.startswith(top, pos):
                while raw and text.startswith('"', pos + 3):
                    pos += 1
                pos += len(top)
                stack.pop()
            elif char == "$" and top[0] == '"' and lang != "swift" and text.startswith("{", pos + 1):
                stack.append("}")
                pos += 2
            elif char == "\n" and len(top) == 1:
                raise ValueError("unterminated string")
            else:
                pos += 1
        elif char == '"' or (char == "'" and lang != "swift"):
            pos = open_at(pos)
        elif text.startswith("/*", pos):
            pos = comment_end(text, pos, lang != "groovy")
        elif text.startswith("//", pos):
            pos = text.find("\n", pos)
            if pos < 0:
                raise ValueError("unterminated string")
        elif char in CLOSER:
            stack.append(CLOSER[char])
            pos += 1
        elif char == top:
            stack.pop()
            pos += 1
        elif char in ")]}":
            raise ValueError("wrongly nested")
        else:
            pos += 1
    return pos


def lex_code(text, lang):
    tokens = []
    pos = 0
    size = len(text)
    while pos < size:
        char = text[pos]
        kind = None
        value = None
        end = pos + 1
        if char == "\n":
            kind = "nl"
        elif char.isspace():
            pos = end
            continue
        elif text.startswith("//", pos):
            found = text.find("\n", pos)
            pos = size if found < 0 else found
            continue
        elif text.startswith("/*", pos):
            end = comment_end(text, pos, lang != "groovy")
            if text.find("\n", pos, end) < 0:
                pos = end
                continue
            kind = "nl"
        elif char == '"' or (char == "'" and lang != "swift"):
            end = string_end(text, pos, lang)
            width = 3 if text.startswith(char * 3, pos) else 1
            kind, value = "s", text[pos + width:end - width]
        elif lang == "swift" and char == "#":
            # The whole run is one step: a raw string when a quote follows, else punctuation.
            hashes = SWIFT_HASHES.match(text, pos).group()
            start = pos + len(hashes)
            kind, value, end = "p", hashes, start
            if text.startswith('"', start):
                quote = '"""' if text.startswith('"""', start) else '"'
                found = text.find(quote + hashes, start + len(quote))
                if found < 0:
                    raise ValueError("unterminated string")
                kind, value, end = "s", text[start + len(quote):found], found + len(quote) + len(hashes)
        elif char == "`":
            found = text.find("`", pos + 1)
            if found < 0 or text.find("\n", pos + 1, found) >= 0:
                raise ValueError("unterminated name")
            kind, value, end = "w", text[pos + 1:found], found + 1
        elif lang == "groovy" and text.startswith("$/", pos):
            found = text.find("/$", pos + 2)
            if found < 0:
                raise ValueError("unterminated string")
            kind, value, end = "s", text[pos + 2:found], found + 2
        elif lang == "groovy" and char == "/" and slashy_opens(tokens):
            found = SLASHY_BODY.match(text, pos + 1)
            if not found:
                raise ValueError("unterminated string")
            kind, value, end = "s", text[pos + 1:found.end() - 1], found.end()
        else:
            found = CODE_WORD.match(text, pos)
            kind = "w"
            if not found:
                found = CODE_NUMBER.match(text, pos)
                kind = "n"
            if not found:
                found = CODE_PUNCT.match(text, pos)
                kind = "p"
            value, end = found.group(), found.end()
        tokens.append(Node(kind, value, pos, end))
        pos = end
    return tokens


def slashy_opens(tokens):
    if not tokens or tokens[-1].kind == "nl":
        return True
    return is_punct(tokens[-1], *SLASHY_AFTER) or is_word(tokens[-1], "return")


def end_statement(block):
    if block.items:
        block.statements.append(block.items)
        block.items = []


def code_tree(text, lang):
    tokens = lex_code(text, lang)
    following = [None] * len(tokens)
    upcoming = None
    for index in range(len(tokens) - 1, -1, -1):
        following[index] = upcoming
        if tokens[index].kind != "nl":
            upcoming = tokens[index]
    stack = [Node("{", "{", 0, len(text))]
    for index, token in enumerate(tokens):
        top = stack[-1]
        if token.kind == "p" and token.value in CLOSER:
            stack.append(Node(token.value, token.value, token.start, token.end))
        elif is_punct(token, ")", "]", "}"):
            if len(stack) == 1 or CLOSER[top.kind] != token.value:
                raise ValueError("unbalanced brackets")
            stack.pop()
            if top.kind == "{":
                end_statement(top)
            top.end = token.end
            stack[-1].items.append(top)
        elif token.kind == "nl" or is_punct(token, ";"):
            if top.kind != "{" or not top.items:
                continue
            if token.kind == "nl":
                if is_punct(top.items[-1], ",", "=", ".", "+", "+=", "-=", "==", "!=", "?.", "<=", ">="):
                    continue
                if following[index] is not None and is_punct(following[index], ".", "?."):
                    continue
            end_statement(top)
        else:
            top.items.append(token)
    if len(stack) != 1:
        raise ValueError("unbalanced brackets")
    end_statement(stack[0])
    return stack[0]


def sequences(root):
    """Yields every statement and every group content at any depth."""
    stack = [root]
    while stack:
        node = stack.pop()
        found = node.statements if node.kind == "{" else [node.items]
        for sequence in found:
            yield node.kind, sequence
            stack.extend(child for child in sequence if child.kind in CLOSER)


def statements_of(root):
    for kind, sequence in sequences(root):
        if kind == "{":
            yield sequence


def named_blocks(root, name):
    for statement in statements_of(root):
        for before, node in zip(statement, statement[1:]):
            if node.kind == "{" and is_word(before, name):
                yield node


def split_commas(nodes):
    parts = [[]]
    for node in nodes:
        if is_punct(node, ","):
            parts.append([])
        else:
            parts[-1].append(node)
    return [part for part in parts if part]


def text_of(text, nodes):
    start, end = nodes[0].start, nodes[-1].end
    if end - start <= TEXT_CAP:
        return text[start:end]
    # A long expression is cut at a blank, so no URL is split before its credential is removed.
    head = text[start:start + TEXT_CAP]
    return head[:max(head.rfind(" "), head.rfind("\n"), 0)]


def literal(text, nodes):
    if len(nodes) == 1 and nodes[0].kind == "s":
        return nodes[0].value
    return text_of(text, nodes)


def accessor_chain(nodes):
    if len(nodes) % 2 == 0:
        return None
    if not all(node.kind == "w" for node in nodes[0::2]):
        return None
    if not all(is_punct(node, ".") for node in nodes[1::2]):
        return None
    return [node.value for node in nodes[0::2]]


def labelled(parts):
    found = {}
    for part in parts:
        if len(part) > 2 and part[0].kind == "w" and is_punct(part[1], ":", "="):
            found[part[0].value] = part[2:]
    return found


# --- Gradle build and settings files ---

BUILD_KEYS = {
    "namespace": "S",
    "compileSdk": "S",
    "compileSdkVersion": "S",
    "jvmToolchain": "S",
    "sourceCompatibility": "S",
    "targetCompatibility": "S",
    "jvmTarget": "S",
    "minSdk": "P",
    "minSdkVersion": "P",
    "targetSdk": "P",
    "targetSdkVersion": "P",
}
READ_THROUGH = ("constraints", "if", "else", "for")


def gradle_lang(record):
    return "kotlin" if record["path"].endswith(".kts") else "groovy"


def plugin_version(text, rest):
    for index, node in enumerate(rest):
        if not is_word(node, "version"):
            continue
        value = []
        for following in rest[index + 1:]:
            if is_word(following, "apply") and not (value and is_punct(value[-1], ".")):
                break
            value.append(following)
        while value and is_punct(value[-1], "."):
            value.pop()
        if not value:
            return None
        if value[0].kind == "(":
            parts = split_commas(value[0].items)
            return literal(text, parts[0]) if parts else None
        return literal(text, value)
    return None


def plugin_statement(text, statement):
    """Returns (name, version, catalog accessor) for one statement of a plugins block, or None."""
    head = statement[0]
    if head.kind != "w":
        return None
    if head.value in ("id", "kotlin", "alias"):
        if len(statement) < 2 or statement[1].kind not in ("(", "s", "w"):
            return None
        if statement[1].kind == "(":
            parts = split_commas(statement[1].items)
            if not parts:
                return None
            argument, rest = parts[0], statement[2:]
        else:
            last = 1
            while last + 2 < len(statement) and is_punct(statement[last + 1], "."):
                last += 2
            argument, rest = statement[1:last + 1], statement[last + 1:]
        version = plugin_version(text, rest)
        if head.value == "id":
            return literal(text, argument), version, None
        if head.value == "kotlin":
            return "org.jetbrains.kotlin." + literal(text, argument), version, None
        return text_of(text, argument), version, accessor_chain(argument)
    if len(statement) == 1:
        return head.value, None, None
    hyphenated = all(node.kind == "w" for node in statement[0::2]) and len(statement) % 2 == 1
    hyphenated = hyphenated and all(is_punct(node, "-") for node in statement[1::2])
    if hyphenated and all(a.end == b.start for a, b in zip(statement, statement[1:])):
        return text_of(text, statement), None, None
    return None


def block_plugins(text, root):
    found = []
    for block in named_blocks(root, "plugins"):
        for statement in block.statements:
            plugin = plugin_statement(text, statement)
            if plugin:
                found.append(plugin)
    return found


def applied_plugins(text, root):
    found = []
    for statement in statements_of(root):
        for index, node in enumerate(statement[:-1]):
            if not is_word(node, "apply"):
                continue
            after = statement[index + 1]
            value = None
            if after.kind == "(":
                value = labelled(split_commas(after.items)).get("plugin")
            elif is_word(after, "plugin") and index + 2 < len(statement) and is_punct(statement[index + 2], ":"):
                parts = split_commas(statement[index + 3:])
                value = parts[0] if parts else None
            if value:
                found.append((literal(text, value), None, None))
    return found


def map_dependency(text, arguments):
    values = {key: literal(text, value) for key, value in labelled(arguments).items()}
    name = ":".join(values[key] for key in ("group", "name") if key in values)
    return ("fact", (name, values.get("version"))) if name else None


def dependency_argument(text, argument):
    """Classifies one declaration argument as (kind, payload), or None for one that is not listed."""
    while len(argument) == 2 and is_word(argument[0], "platform", "enforcedPlatform") and argument[1].kind == "(":
        parts = split_commas(argument[1].items)
        if not parts:
            break
        first = labelled(parts[:1])
        if any(key in first for key in ("group", "name", "version")):
            return map_dependency(text, parts)
        argument = parts[0]
    head = argument[0]
    if len(argument) == 1 and head.kind == "s":
        parts = scrub(head.value).split(":")
        if len(parts) < 2:
            return "fact", (head.value, None)
        return "fact", ("%s:%s" % (parts[0], parts[1]), parts[2] if len(parts) > 2 else None)
    if len(argument) > 1 and argument[1].kind == "(" and head.kind == "w":
        parts = split_commas(argument[1].items)
        if head.value in ("files", "fileTree"):
            return None
        if head.value == "project":
            values = labelled(parts)
            path = values.get("path", parts[0] if parts else [])
            if len(path) == 1 and path[0].kind == "s":
                return "project", path[0].value
            return None
        if head.value == "kotlin" and parts:
            version = parts[1][0].value if len(parts) > 1 and parts[1][0].kind == "s" else None
            return "fact", ("org.jetbrains.kotlin:kotlin-" + literal(text, parts[0]), version)
    chain = accessor_chain(argument)
    if chain and len(chain) > 1:
        if chain[0] == "projects":
            return "projects", tuple(chain[1:])
        if chain[0] == "libs":
            return "catalog", (chain[1:], text_of(text, argument))
    return "fact", (text_of(text, argument), None)


def declaration(text, statement):
    head = statement[0]
    if head.kind not in ("w", "s") or len(statement) < 2:
        return None
    after = statement[1]
    if after.kind == "(":
        arguments = split_commas(after.items)
    elif after.kind in ("w", "s"):
        rest = statement[1:]
        while rest and rest[-1].kind == "{":
            rest = rest[:-1]
        arguments = split_commas(rest)
    else:
        return None
    if not arguments:
        return None
    scope = head.value
    if scope == "add":
        if len(arguments) < 2:
            return None
        scope = literal(text, arguments[0])
        arguments = arguments[1:]
    first = labelled(arguments[:1])
    if any(key in first for key in ("group", "name", "version")):
        found = map_dependency(text, arguments)
    else:
        found = dependency_argument(text, arguments[0])
    return (scope,) + found if found else None


def block_dependencies(text, root):
    found = []
    for block in named_blocks(root, "dependencies"):
        queue = list(block.statements)
        while queue:
            statement = queue.pop()
            if is_word(statement[0], *READ_THROUGH):
                blocks = [node for node in statement if node.kind == "{"]
                for inner in blocks:
                    queue.extend(inner.statements)
                if not blocks:
                    skip = 0
                    while skip < len(statement) and is_word(statement[skip], *READ_THROUGH):
                        skip += 2 if is_word(statement[skip], "if", "for") else 1
                    if statement[skip:]:
                        queue.append(statement[skip:])
                continue
            if is_word(statement[0], "val", "var", "def"):
                continue
            if any(is_punct(node, "=", "+=", "-=") for node in statement):
                continue
            item = declaration(text, statement)
            if item:
                found.append(item)
    return found


def released(text, block):
    for statement in block.statements:
        for node, after in zip(statement, statement[1:]):
            if is_word(node, "release") and after.kind == "(":
                parts = split_commas(after.items)
                if parts:
                    return literal(text, parts[0])
    return None


def key_value(text, nodes):
    """Returns (value, catalog version alias or None) for the expression of a setting."""
    if len(nodes) > 1 and is_word(nodes[0], "release") and nodes[1].kind == "(":
        parts = split_commas(nodes[1].items)
        if parts:
            return literal(text, parts[0]), None
    if len(nodes) == 1 and nodes[0].kind in ("s", "n"):
        return nodes[0].value, None
    for index, node in enumerate(nodes):
        if node.kind != "(":
            continue
        chain = accessor_chain(nodes[:index])
        tail = nodes[index + 1:]
        converted = len(tail) == 3 and is_punct(tail[0], ".") and is_word(tail[1], "toInt") and tail[2].kind == "("
        if chain and len(chain) > 3 and chain[:2] == ["libs", "versions"] and chain[-1] == "get":
            if not node.items and (not tail or converted):
                return text_of(text, nodes), alias_key(".".join(chain[2:-1]))
        break
    return text_of(text, nodes), None


def key_statement(text, statement):
    """Returns (field, key, value, alias) when the statement sets one of the listed keys."""
    if statement[0].kind != "w":
        return None
    names = [statement[0]]
    last = 0
    while last + 2 < len(statement) and is_punct(statement[last + 1], ".", "?.") and statement[last + 2].kind == "w":
        last += 2
        names.append(statement[last])
    rest = statement[last + 1:]
    setter = len(names) > 1 and names[-1].value == "set" and rest and rest[0].kind == "("
    if setter:
        names.pop()
    key = names[-1].value
    if key not in BUILD_KEYS or not rest:
        return None
    nodes = []
    if setter:
        parts = split_commas(rest[0].items)
        nodes = parts[0] if parts else []
    elif is_punct(rest[0], "="):
        nodes = rest[1:]
    elif len(names) > 1:
        return None
    elif rest[0].kind == "(":
        parts = split_commas(rest[0].items)
        nodes = rest if len(rest) > 1 and is_punct(rest[1], ".") else (parts[0] if parts else [])
    elif rest[0].kind == "{":
        value = released(text, rest[0])
        return BUILD_KEYS[key], key, text_of(text, rest[:1]) if value is None else value, None
    elif rest[0].kind in ("s", "w", "n"):
        nodes = rest
    if not nodes:
        return None
    return (BUILD_KEYS[key], key) + key_value(text, nodes)


def project_path(value):
    return value if value.startswith(":") else ":" + value


def read_gradle_build(text, record):
    root = code_tree(text, gradle_lang(record))
    values = []
    for statement in statements_of(root):
        found = key_statement(text, statement)
        if found:
            values.append(found)
    record["data"] = {
        "plugins": block_plugins(text, root) + applied_plugins(text, root),
        "dependencies": block_dependencies(text, root),
        "values": values,
    }


def resolve_plugins(record, plugins, catalog):
    for name, version, chain in plugins:
        if chain and len(chain) > 2 and chain[:2] == ["libs", "plugins"]:
            found = catalog.get("plugins", {}).get(alias_key(".".join(chain[2:])))
            if found:
                name, version = found[0], version or found[1]
        add_plugin(record, name, version)


def catalog_libraries(catalog, chain):
    libraries = catalog.get("libraries", {})
    if chain[0] == "bundles":
        aliases = catalog.get("bundles", {}).get(alias_key(".".join(chain[1:])), [])
    else:
        aliases = [alias_key(".".join(chain))]
    return [libraries[alias] for alias in aliases if alias in libraries]


def resolve_gradle_build(record):
    data = record["data"]
    catalog = catalog_of(record["dir"])
    resolve_plugins(record, data["plugins"], catalog)
    for field, key, value, alias in data["values"]:
        if alias is not None:
            value = catalog.get("versions", {}).get(alias, value)
        add_value(record, field, key, value)
    settings = []
    for parent in ancestors(record["dir"]):
        if (parent, "settings.gradle*") in RECORDS_AT:
            settings = [r for r in RECORDS_AT[(parent, "settings.gradle*")] if not r["unreadable"]]
            break
    for scope, kind, payload in data["dependencies"]:
        if kind == "fact":
            add_dependency(record, payload[0], payload[1], scope)
        elif kind == "catalog":
            found = catalog_libraries(catalog, payload[0])
            for name, version in found:
                add_dependency(record, name, version, scope)
            if not found:
                add_dependency(record, payload[1], None, scope)
        else:
            for owner in settings:
                target = project_path(payload) if kind == "project" else owner["data"]["accessors"].get(payload)
                if target is not None:
                    record["edges"].append((owner["path"], record["dir"], target))


def camel(segment):
    head, *rest = re.split(r"[-_]", segment)
    return head + "".join(part[:1].upper() + part[1:] for part in rest)


def read_gradle_settings(text, record):
    root = code_tree(text, gradle_lang(record))
    included = []
    moved = {}
    for statement in statements_of(root):
        if is_word(statement[0], "include") and len(statement) > 1:
            nodes = statement[1].items if statement[1].kind == "(" else statement[1:]
            for part in split_commas(nodes):
                if len(part) == 1 and part[0].kind == "s" and part[0].value.strip(":"):
                    included.append(project_path(part[0].value))
        if len(statement) == 7 and is_word(statement[0], "project") and statement[1].kind == "(":
            shape = is_punct(statement[2], ".") and is_word(statement[3], "projectDir")
            if shape and is_punct(statement[4], "=") and is_word(statement[5], "file") and statement[6].kind == "(":
                name, target = statement[1].items, statement[6].items
                if len(name) == 1 and name[0].kind == "s" and len(target) == 1 and target[0].kind == "s":
                    if "$" not in target[0].value:
                        moved[project_path(name[0].value)] = target[0].value
    modules = {}
    for name in included:
        modules[name] = join_dir(record["dir"], moved.get(name, name.strip(":").replace(":", "/")))
    record["data"] = {
        "modules": modules,
        "accessors": {tuple(camel(part) for part in name.split(":")[1:]): name for name in modules},
        "plugins": block_plugins(text, root),
    }


def resolve_gradle_settings(record):
    resolve_plugins(record, record["data"]["plugins"], catalog_of(record["dir"]))
    for name, directory in record["data"]["modules"].items():
        add_module(record, name, directory, ())


# --- Gradle wrapper ---

PROPERTY = re.compile(r"([^=:\s\\]*+(?:\\.[^=:\s\\]*+)*+)[ \t\f]*[=:]?[ \t\f]*(.*)")


def read_wrapper(text, record):
    url = None
    pending = []
    for line in text.split("\n"):
        line = line.lstrip(" \t\f")
        if not pending and line.startswith(("#", "!")):
            continue
        if (len(line) - len(line.rstrip("\\"))) % 2:
            pending.append(line[:-1])
            continue
        pending.append(line)
        found = PROPERTY.match("".join(pending))
        pending = []
        if found and found.group(1) == "distributionUrl":
            url = found.group(2)
    if url is None:
        raise ValueError("no distribution")
    # The whole URL loses its query before the file name is taken from it.
    name = scrub(url.replace("\\:", ":").strip()).rsplit("/", 1)[-1]
    if not name.startswith("gradle-") or not name.endswith(("-bin.zip", "-all.zip")) or len(name) <= 15:
        raise ValueError("no version")
    add_value(record, "S", "distributionUrl", name[7:-8])


# --- pubspec.yaml ---

PUB_DEPENDENCIES = ("dependencies", "dev_dependencies", "dependency_overrides")
PUB_KEYS = PUB_DEPENDENCIES + ("name", "environment")
YAML_SINGLE = re.compile(r"'[^']*+(?:''[^']*+)*+'")
YAML_DOUBLE = re.compile(r'"[^"\\]*+(?:\\[\s\S][^"\\]*+)*+"')
YAML_ESCAPE = re.compile(r"\\([\s\S])")
YAML_COLON = re.compile(r":(?=[ \t]|$)")
YAML_AFTER_QUOTED = re.compile(r"[ \t]*:(?=\s|$)")
YAML_COMMENT = re.compile(r"[ \t]#")
YAML_BLOCK_HEADER = re.compile(r"[|>][0-9+-]*[ \t]*(?:#.*)?$")
YAML_FLOW = re.compile(
    r"\s+|" + YAML_SINGLE.pattern + "|" + YAML_DOUBLE.pattern + r"""|[{}\[\],:]|[^\s"'{}\[\],:][^{}\[\],:]*+"""
)


def yaml_quoted(source, pos):
    single = source[pos] == "'"
    found = (YAML_SINGLE if single else YAML_DOUBLE).match(source, pos)
    if not found:
        return None
    inner = found.group()[1:-1]
    return inner.replace("''", "'") if single else YAML_ESCAPE.sub(r"\1", inner), found.end()


def yaml_key(source, pos, stop):
    """Returns (key, position after the colon), or None when the text is no mapping entry."""
    if pos >= stop:
        return None
    if source[pos] in "\"'":
        found = yaml_quoted(source, pos)
        if found is None:
            raise ValueError("unterminated quote")
        colon = YAML_AFTER_QUOTED.match(source, found[1])
        return (found[0], colon.end()) if colon else None
    colon = YAML_COLON.search(source, pos, stop)
    return (source[pos:colon.start()].rstrip(), colon.end()) if colon else None


def yaml_flow(source, pos):
    depth = 0
    parts = [[]]
    cursor = pos
    while True:
        found = YAML_FLOW.match(source, cursor)
        if not found:
            raise ValueError("unterminated flow value")
        token = found.group()
        cursor = found.end()
        if token in ("{", "["):
            depth += 1
            if depth == 1:
                continue
        elif token in ("}", "]"):
            depth -= 1
            if depth == 0:
                break
        elif token == "," and depth == 1:
            parts.append([])
            continue
        parts[-1].append(token)
    if source[pos] == "[":
        return "list", None, cursor
    entries = {}
    for part in parts:
        entry = "".join(part).strip()
        key = yaml_key(entry, 0, len(entry))
        if key is None:
            if entry:
                entries[entry] = ("none", None)
        elif entry[key[1]:].lstrip().startswith(("{", "[")):
            entries[key[0]] = ("list", None)
        else:
            entries[key[0]] = yaml_value(entry, key[1], len(entry), [])[:2]
    return "map", entries, cursor


def yaml_value(source, pos, stop, block):
    """Returns (kind, value, end) with kind none, scalar, map or list."""
    while pos < stop and source[pos] in " \t":
        pos += 1
    if pos >= stop or source[pos] == "#":
        return "none", None, stop
    if source[pos] in "\"'":
        found = yaml_quoted(source, pos)
        if found is None:
            raise ValueError("unterminated quote")
        return "scalar", found[0], found[1]
    if source[pos] in "{[":
        return yaml_flow(source, pos)
    rest = source[pos:stop]
    if YAML_BLOCK_HEADER.match(rest):
        return "scalar", " ".join(block).strip(), stop
    comment = YAML_COMMENT.search(rest)
    if comment:
        rest = rest[:comment.start()]
    rest = rest.strip()
    if rest in ("~", "null", "Null", "NULL"):
        return "none", None, stop
    return "scalar", rest, stop


def yaml_opens_block(content):
    if content.startswith("- "):
        content = content[2:].lstrip()
    after = 0
    if content[:1] in ("\"", "'"):
        found = yaml_quoted(content, 0)
        if found is None:
            return False
        after = found[1]
    colon = YAML_COLON.search(content, after)
    value = content[colon.end():].lstrip() if colon else content
    return bool(YAML_BLOCK_HEADER.match(value))


def yaml_rows(text):
    """Returns [indent, content, block scalar lines] for every line that is not blank or a comment."""
    rows = []
    block = None
    for line in text.split("\n"):
        content = line.lstrip(" \t")
        if block is not None:
            if not content or len(line) - len(line.lstrip(" ")) > block[0]:
                block[2].append(content)
                continue
            block = None
        if not content or content.startswith("#"):
            continue
        lead = line[:len(line) - len(content)]
        if "\t" in lead:
            raise ValueError("tab in indentation")
        row = [len(lead), content.rstrip(), []]
        rows.append(row)
        if yaml_opens_block(row[1]):
            block = row
    return rows


def yaml_block(lines):
    """Reads one top-level block of a used key: (key, kind, value, children), or None."""
    source = "\n".join(line[1] for line in lines)
    head = yaml_key(source, 0, len(lines[0][1]))
    if head is None or head[0] not in PUB_KEYS:
        return None
    kind, value, end = yaml_value(source, head[1], len(lines[0][1]), lines[0][2])
    children = {}
    child_indent = None
    nested_indent = None
    current = None
    start = len(lines[0][1]) + 1
    for indent, content, block in lines[1:]:
        begin, stop = start, start + len(content)
        start = stop + 1
        if begin < end:
            continue
        if child_indent is None:
            child_indent = indent
        if indent < child_indent:
            raise ValueError("bad indentation")
        item = content == "-" or content.startswith("- ")
        at = begin
        if item:
            at = begin + 1
            while at < stop and source[at] in " \t":
                at += 1
        entry = yaml_key(source, at, stop)
        found, detail, end = yaml_value(source, entry[1] if entry else at, max(stop, entry[1] if entry else 0), block)
        if item:
            entry = None
        if indent == child_indent:
            if entry is None:
                raise ValueError("wrong type")
            current = {"kind": found, "value": detail, "map": detail if found == "map" else {}}
            children[entry[0]] = current
            nested_indent = None
        elif current is not None and current["kind"] == "none" and entry:
            if nested_indent is None:
                nested_indent = indent
            if indent == nested_indent:
                current["map"][entry[0]] = (found, detail)
    return head[0], kind, value, children


def read_pubspec(text, record):
    blocks = []
    for row in yaml_rows(text):
        content = row[1]
        if row[0] == 0 and content != "-" and not content.startswith(("- ", "---", "...")):
            blocks.append([row])
        elif blocks:
            blocks[-1].append(row)
    data = {"name": None, "paths": [], "flutter": False}
    for lines in blocks:
        parsed = yaml_block(lines)
        if parsed is None:
            continue
        key, kind, value, children = parsed
        if key == "name":
            if kind not in ("none", "scalar") or children:
                raise ValueError("wrong type")
            data["name"] = value
            continue
        if kind == "map":
            children = {
                name: {"kind": found, "value": detail, "map": {}} for name, (found, detail) in value.items()
            }
        elif kind != "none":
            raise ValueError("wrong type")
        for name, child in children.items():
            scalar = child["value"] if child["kind"] == "scalar" else None
            if key == "environment":
                if name in ("sdk", "flutter") and scalar is not None:
                    add_value(record, "P", name, scalar)
                continue
            add_dependency(record, name, scalar, key)
            if child["map"].get("sdk") == ("scalar", "flutter"):
                data["flutter"] = True
            path = child["map"].get("path")
            if path and path[0] == "scalar":
                data["paths"].append(path[1])
    record["data"] = data


def pub_targets(record):
    for path in record["data"]["paths"]:
        directory = join_dir(record["dir"], path)
        if directory != record["dir"] and directory in kind_dirs("pubspec.yaml"):
            yield directory


def resolve_pubspec(record):
    if "pub_targeted" not in MEMO:
        targeted = set()
        for other in list(BY_PATH.values()):
            if other["kind"] == "pubspec.yaml" and not other["unreadable"]:
                targeted.update(pub_targets(other))
        MEMO["pub_targeted"] = targeted
    targets = list(pub_targets(record))
    if not targets and record["dir"] not in MEMO["pub_targeted"]:
        return
    uses = set()
    for directory in targets:
        found = readable(directory, "pubspec.yaml")
        if found is not None:
            uses.add(found["data"]["name"] or directory or ".")
    add_module(record, record["data"]["name"] or record["dir"] or ".", record["dir"], uses)


# --- Ruby text ---

RUBY_WORD = re.compile(r"(?:@@?|\$)?[^\W\d]\w*+(?:[?!](?!=))?")
RUBY_NUMBER = re.compile(r"\d\w*(?:\.\d\w*)*")
RUBY_PUNCT = re.compile(
    r"\|\|=|&&=|===|<=>|==|!=|=~|=>|<=|>=|\|\||&&|<<|\+=|-=|\*=|/=|::|&\.|\.\.\.|\.\.|[\s\S]"
)
RUBY_STRING_STOP = re.compile(r"""[\\#"'`]""")
RUBY_INNER_STOP = re.compile(r"""["'`()\[\]{}]""")
RUBY_HEREDOC = re.compile(r"""<<([~-]?)(?:(["'`])([^"'`\n]*)\2|([A-Z_]\w*))""")
RUBY_PERCENT = re.compile(r"""%([qQwWiIrsx]?)([\[({<|/!"'])""")
RUBY_COMMENT_END = re.compile(r"\n=end(?!\S)[^\n]*")
RUBY_PAIRS = {"[": "]", "(": ")", "{": "}", "<": ">"}
REGEX_AFTER = ("=", "~", "(", ",", ":", "[", "{", "!", "&", "|", ";", "==", "!=", "=~", "=>", "||", "&&", "||=", "&&=")
RUBY_OPENERS = ("if", "unless", "case", "def", "begin", "while", "until", "for", "class", "module")
RUBY_LEADS = ("=", "||", "&&", "(", "[", "{", ",", "|", "||=", "&&=", "+=", "-=")
RUBY_DEPTH = 100


def ruby_string_end(text, pos):
    stack = [text[pos]]
    pos += 1
    while stack:
        top = stack[-1]
        quoted = top in "\"'`"
        found = (RUBY_STRING_STOP if quoted else RUBY_INNER_STOP).search(text, pos)
        if not found:
            raise ValueError("unterminated string")
        pos = found.start()
        char = text[pos]
        if quoted:
            if char == "\\":
                pos += 2
                continue
            if char == top:
                stack.pop()
            elif char == "#" and top != "'" and text.startswith("{", pos + 1):
                stack.append("}")
                pos += 1
        elif char in "\"'`":
            stack.append(char)
        elif char in CLOSER:
            stack.append(CLOSER[char])
        elif char == top:
            stack.pop()
        else:
            raise ValueError("wrongly nested")
        pos += 1
    return pos


def ruby_percent_end(text, pos, opener):
    closer = RUBY_PAIRS.get(opener, opener)
    stop = re.compile("[\\\\%s%s]" % (re.escape(opener), re.escape(closer)))
    depth = 1
    while depth:
        found = stop.search(text, pos)
        if not found:
            raise ValueError("unterminated literal")
        pos = found.end()
        char = found.group()
        if char == "\\":
            pos += 1
        elif char == closer:
            depth -= 1
        else:
            depth += 1
    return pos


def ruby_heredoc_end(text, pos, dashed, word):
    size = len(text)
    while pos < size:
        end = text.find("\n", pos)
        end = size if end < 0 else end
        line = text[pos:end]
        pos = end + 1
        if (line.strip() if dashed else line) == word:
            return pos
    raise ValueError("unterminated heredoc")


def lex_ruby(text):
    tokens = []
    heredocs = []
    pos = 0
    size = len(text)
    while pos < size:
        if pos == 0 or text[pos - 1] == "\n":
            if text.startswith("=begin", pos) and (pos + 6 >= size or text[pos + 6].isspace()):
                found = RUBY_COMMENT_END.search(text, pos)
                if not found:
                    raise ValueError("unterminated comment")
                pos = found.end()
                continue
            if text.startswith("__END__", pos) and (pos + 7 >= size or text[pos + 7] == "\n"):
                break
        char = text[pos]
        kind = None
        value = None
        end = pos + 1
        previous = tokens[-1] if tokens else None
        if char == "\n":
            tokens.append(Node("nl", None, pos, end))
            pos = end
            for dashed, word in heredocs:
                pos = ruby_heredoc_end(text, pos, dashed, word)
            heredocs = []
            continue
        if char.isspace():
            pos = end
            continue
        if char == "#":
            found = text.find("\n", pos)
            pos = size if found < 0 else found
            continue
        percent = RUBY_PERCENT.match(text, pos) if char == "%" else None
        if percent and previous and previous.end == pos:
            if previous.kind in ("w", "n") or is_punct(previous, ")", "]"):
                percent = None
        heredoc = RUBY_HEREDOC.match(text, pos) if char == "<" else None
        opens_regex = previous is None or previous.kind == "nl" or is_punct(previous, *REGEX_AFTER)
        if char in "\"'`":
            end = ruby_string_end(text, pos)
            kind, value = "x" if char == "`" else "s", text[pos + 1:end - 1]
        elif percent:
            end = ruby_percent_end(text, percent.end(), percent.group(2))
            kind = "s" if percent.group(1) in ("", "q", "Q") else "x"
            value = text[percent.end():end - 1]
        elif heredoc:
            heredocs.append((bool(heredoc.group(1)), heredoc.group(3) or heredoc.group(4) or ""))
            kind, end = "x", heredoc.end()
        elif char == "/" and opens_regex:
            found = SLASHY_BODY.match(text, pos + 1)
            if not found:
                raise ValueError("unterminated expression")
            kind, end = "x", found.end()
        else:
            found = RUBY_WORD.match(text, pos)
            kind = "w"
            if not found:
                found = RUBY_NUMBER.match(text, pos)
                kind = "n"
            if not found:
                found = RUBY_PUNCT.match(text, pos)
                kind = "p"
            value, end = found.group(), found.end()
        tokens.append(Node(kind, value, pos, end))
        pos = end
    if heredocs:
        raise ValueError("unterminated heredoc")
    return tokens


def ruby_statements(tokens):
    statements = []
    current = []
    opened = []
    for token in tokens:
        if token.kind == "nl" or is_punct(token, ";"):
            if token.kind == "nl" and current and is_punct(current[-1], "\\"):
                current.pop()
            elif not opened and not (token.kind == "nl" and current and is_punct(current[-1], ",")):
                if current:
                    statements.append(current)
                    current = []
            continue
        if token.kind == "p" and token.value in CLOSER:
            opened.append(CLOSER[token.value])
        elif is_punct(token, ")", "]", "}"):
            if not opened or opened.pop() != token.value:
                raise ValueError("unbalanced brackets")
        current.append(token)
    if opened:
        raise ValueError("unbalanced brackets")
    if current:
        statements.append(current)
    return statements


def ruby_keyword_use(statement, index):
    token = statement[index]
    if index and statement[index - 1].end == token.start and is_punct(statement[index - 1], ".", ":", "&.", "::"):
        return False
    after = statement[index + 1] if index + 1 < len(statement) else None
    return not (after is not None and after.start == token.end and is_punct(after, ":"))


def ruby_endless(statement, index):
    size = len(statement)
    pos = index + 2
    while pos + 1 < size and is_punct(statement[pos], ".", "::"):
        pos += 2
    if pos < size and is_punct(statement[pos], "("):
        depth = 0
        while pos < size:
            depth += 1 if is_punct(statement[pos], "(") else -1 if is_punct(statement[pos], ")") else 0
            pos += 1
            if not depth:
                break
    elif pos + 1 < size and is_punct(statement[pos], "="):
        # A setter definition writes its equals sign against the name.
        if statement[pos].start == statement[pos - 1].end and is_punct(statement[pos + 1], "("):
            return False
    return pos < size and is_punct(statement[pos], "=")


def ruby_segments(statements):
    """Pairs do and end, and yields each statement part with the do parts that enclose it."""
    frames = []
    for statement in statements:
        start = 0
        head = 0
        loop_line = False
        index = 0
        while index < len(statement):
            token = statement[index]
            if token.kind == "w" and ruby_keyword_use(statement, index):
                if token.value in RUBY_OPENERS and (index == head or is_punct(statement[index - 1], *RUBY_LEADS)):
                    if not (token.value == "def" and ruby_endless(statement, index)):
                        loop_line = loop_line or token.value in ("while", "until", "for")
                        frames.append(None)
                elif token.value == "do" and not loop_line:
                    segment = statement[start:index + 1]
                    yield segment, frames
                    frames.append(segment)
                    if index + 1 < len(statement) and is_punct(statement[index + 1], "||"):
                        index += 1
                    elif index + 1 < len(statement) and is_punct(statement[index + 1], "|"):
                        index += 2
                        while index < len(statement) - 1 and not is_punct(statement[index], "|"):
                            index += 1
                    start = head = index + 1
                elif token.value == "end":
                    if start < index:
                        yield statement[start:index], frames
                    if not frames:
                        raise ValueError("end without a block")
                    frames.pop()
                    start = index + 1
                if len(frames) > RUBY_DEPTH:
                    raise ValueError("blocks nested too deeply")
            index += 1
        if start < len(statement):
            yield statement[start:], frames
    if frames:
        raise ValueError("block without end")


def ruby_call(text, segment, name):
    first = segment[0]
    if not is_word(first, name):
        return False
    if len(segment) == 1:
        return True
    if text[first.end:first.end + 1] not in (" ", "\t", "(", "\\"):
        return False
    return not is_punct(segment[1], "=", "||=", "&&=", "+=")


def bracket_step(token):
    if token.kind == "p" and token.value in CLOSER:
        return 1
    return -1 if is_punct(token, ")", "]", "}") else 0


def ruby_args(segment):
    rest = segment[1:]
    if rest and is_punct(rest[0], "("):
        depth = 0
        position = 0
        for position, token in enumerate(rest):
            depth += bracket_step(token)
            if not depth:
                break
        rest = rest[1:position]
    arguments = []
    current = []
    depth = 0
    for index, token in enumerate(rest):
        if not depth and is_word(token, "if", "unless", "do") and ruby_keyword_use(rest, index):
            break
        depth += bracket_step(token)
        if not depth and is_punct(token, ","):
            arguments.append(current)
            current = []
        else:
            current.append(token)
    if current:
        arguments.append(current)
    return [argument for argument in arguments if argument]


def ruby_option(argument):
    """Returns (key, value tokens) for a keyword argument, else None."""
    if len(argument) > 1 and argument[0].kind in ("w", "s") and is_punct(argument[1], ":", "=>"):
        if argument[0].kind == "s" or argument[1].value == "=>" or argument[0].end == argument[1].start:
            return argument[0].value, argument[2:]
    if len(argument) > 2 and is_punct(argument[0], ":") and is_punct(argument[2], "=>"):
        return argument[1].value, argument[3:]
    return None


def ruby_names(text, nodes):
    if not nodes:
        return []
    if is_punct(nodes[0], "[") and is_punct(nodes[-1], "]"):
        found = []
        for part in split_commas(nodes[1:-1]):
            found.extend(ruby_names(text, part))
        return found
    if len(nodes) == 1 and nodes[0].kind == "s":
        return [nodes[0].value]
    if len(nodes) == 2 and is_punct(nodes[0], ":") and nodes[1].kind in ("w", "s"):
        return [nodes[1].value]
    if len(nodes) == 1 and nodes[0].kind == "x" and text[nodes[0].start:nodes[0].start + 2] in ("%i", "%w"):
        return nodes[0].value.split()
    return [text_of(text, nodes)]


def ruby_versions(arguments):
    found = [a[0].value for a in arguments[1:] if len(a) == 1 and a[0].kind == "s"]
    return ", ".join(found) if found else None


def read_gemfile(text, record):
    for segment, frames in ruby_segments(ruby_statements(lex_ruby(text))):
        if ruby_call(text, segment, "gem"):
            arguments = ruby_args(segment)
            if not arguments:
                raise ValueError("gem without an argument")
            scopes = []
            for frame in frames:
                if frame and is_word(frame[0], "group"):
                    for argument in ruby_args(frame):
                        if not ruby_option(argument):
                            scopes.extend(ruby_names(text, argument))
            for argument in arguments[1:]:
                option = ruby_option(argument)
                if option and option[0] in ("group", "groups"):
                    scopes.extend(ruby_names(text, option[1]))
            scope = ", ".join(dict.fromkeys(scopes)) or "default"
            add_dependency(record, literal(text, arguments[0]), ruby_versions(arguments), scope)
        elif ruby_call(text, segment, "ruby"):
            arguments = ruby_args(segment)
            if arguments and not ruby_option(arguments[0]):
                add_value(record, "P", "ruby", literal(text, arguments[0]))


def read_podfile(text, record):
    for segment, frames in ruby_segments(ruby_statements(lex_ruby(text))):
        if ruby_call(text, segment, "pod"):
            arguments = ruby_args(segment)
            if not arguments:
                continue
            scope = "default"
            for frame in reversed(frames):
                if frame and is_word(frame[0], "target") and ruby_args(frame):
                    scope = literal(text, ruby_args(frame)[0])
                    break
            add_dependency(record, literal(text, arguments[0]), ruby_versions(arguments), scope)
        elif ruby_call(text, segment, "platform"):
            arguments = ruby_args(segment)
            if len(arguments) > 1 and not ruby_option(arguments[1]):
                names = ruby_names(text, arguments[0])
                if names:
                    add_value(record, "P", names[0], literal(text, arguments[1]))


# --- Package.swift ---

SWIFT_TOOLS = re.compile(r"//\s*swift-tools-version:\s*([^\s;]+)")
SWIFT_TARGETS = ("target", "executableTarget", "testTarget")


def first_string(nodes):
    stack = list(reversed(nodes))
    while stack:
        node = stack.pop()
        if node.kind == "s":
            return node.value
        if node.kind == "{":
            stack.extend(reversed([child for statement in node.statements for child in statement]))
        else:
            stack.extend(reversed(node.items))
    return None


def dot_call(nodes, names):
    """Returns (name, argument parts) for an element of the form .name(...), else None."""
    if len(nodes) > 2 and is_punct(nodes[0], ".") and nodes[1].kind == "w" and nodes[2].kind == "(":
        if names is None or nodes[1].value in names:
            return nodes[1].value, split_commas(nodes[2].items)
    return None


def array_parts(nodes):
    if nodes and nodes[0].kind == "[":
        return split_commas(nodes[0].items)
    return []


def swift_dependency(text, record, parts):
    values = labelled(parts)
    if "url" in values:
        url = values["url"]
        after = []
        seen = False
        for part in parts:
            if seen:
                after.extend(part)
            seen = seen or (len(part) > 2 and is_word(part[0], "url"))
        if len(url) == 1 and url[0].kind == "s":
            name = scrub(url[0].value).rstrip("/").rsplit("/", 1)[-1].removesuffix(".git")
        else:
            name = text_of(text, url)
        add_dependency(record, name, first_string(after), "package")
    elif "path" in values:
        path = values["path"]
        if len(path) == 1 and path[0].kind == "s":
            name = scrub(path[0].value).rstrip("/").rsplit("/", 1)[-1]
        else:
            name = text_of(text, path)
        add_dependency(record, name, None, "package")


def read_package_swift(text, record):
    root = code_tree(text, "swift")
    tools = SWIFT_TOOLS.match(text.split("\n", 1)[0].strip())
    if tools:
        add_value(record, "S", "swift-tools-version", tools.group(1))
    manifest = {}
    for _, sequence in sequences(root):
        for index in range(len(sequence) - 1):
            node, after = sequence[index], sequence[index + 1]
            if after.kind != "(":
                continue
            if is_word(node, "Package"):
                manifest = labelled(split_commas(after.items))
            elif is_word(node, "package") and index and is_punct(sequence[index - 1], "."):
                swift_dependency(text, record, split_commas(after.items))
    for element in array_parts(manifest.get("platforms")):
        call = dot_call(element, None)
        if call and call[1]:
            argument = call[1][0]
            value = literal(text, argument)
            if is_punct(argument[0], "."):
                value = value[1:]
            add_value(record, "P", call[0], value)
    targets = []
    for element in array_parts(manifest.get("targets")):
        call = dot_call(element, SWIFT_TARGETS)
        values = labelled(call[1]) if call else {}
        if "name" not in values:
            continue
        uses = set()
        for item in array_parts(values.get("dependencies")):
            if len(item) == 1 and item[0].kind == "s":
                uses.add(item[0].value)
                continue
            inner = dot_call(item, ("target", "byName"))
            if inner and "name" in labelled(inner[1]):
                uses.add(literal(text, labelled(inner[1])["name"]))
        targets.append((literal(text, values["name"]), uses))
    record["data"] = {"targets": targets}


def resolve_package_swift(record):
    names = {name for name, _ in record["data"]["targets"]}
    for name, uses in record["data"]["targets"]:
        add_module(record, name, record["dir"], uses & names)


# --- Dockerfile ---

DOCKER_HEREDOC = re.compile(r"""(?<!\S)<<(-?)(["']?)([A-Za-z_]\w*)""")


def docker_lines(text):
    """Yields the instructions: comments dropped, continuations joined, heredoc bodies skipped."""
    pending = []
    parts = []
    for line in text.split("\n"):
        if pending:
            dashed, word = pending[0]
            if (line.lstrip("\t") if dashed else line).rstrip() == word:
                pending.pop(0)
            continue
        if line.lstrip().startswith("#"):
            continue
        stripped = line.rstrip()
        if stripped.endswith("\\"):
            parts.append(stripped[:-1])
            continue
        if parts and not stripped:
            continue
        parts.append(line)
        words = "".join(parts).split()
        if words and words[0].upper() in ("RUN", "COPY", "ADD"):
            pending = [(bool(m.group(1)), m.group(3)) for m in DOCKER_HEREDOC.finditer("".join(parts))]
        parts = []
        yield words
    if parts:
        yield "".join(parts).split()
    if pending:
        raise ValueError("unterminated heredoc")


def read_dockerfile(text, record):
    stages = set()
    for words in docker_lines(text):
        if not words or words[0].upper() != "FROM":
            continue
        arguments = words[1:]
        platforms = []
        while arguments and arguments[0].startswith("--"):
            flag, _, value = arguments.pop(0).partition("=")
            if flag == "--platform":
                platforms.append(value)
        if not arguments:
            raise ValueError("FROM without an image")
        if arguments[0].lower() not in stages:
            add_value(record, "S", "FROM", arguments[0])
        for value in platforms:
            add_value(record, "P", "--platform", value)
        if len(arguments) > 2 and arguments[1].upper() == "AS":
            stages.add(arguments[2].lower())


# --- frameworks ---

NPM_FRAMEWORKS = (
    ("React", "react"),
    ("Next.js", "next"),
    ("Vue", "vue"),
    ("Angular", "@angular/core"),
    ("Express", "express"),
)
PYTHON_FRAMEWORKS = {"django": "Django", "flask": "Flask", "fastapi": "FastAPI"}
NAME_SEPARATORS = re.compile(r"[-_.]++")
ANDROID_PLUGINS = ("com.android.application", "com.android.library")


def framework_names(record):
    kind = record["kind"]
    names = {entry["name"] for entry in record["entries"]["D"]}
    plugins = {entry["name"] for entry in record["entries"]["B"]}
    found = set()
    if kind == "package.json":
        found.update(label for label, name in NPM_FRAMEWORKS if name in names)
    elif kind in ("pyproject.toml", "requirements*.txt"):
        for name in names:
            normal = NAME_SEPARATORS.sub("-", name.lower())
            if normal in PYTHON_FRAMEWORKS:
                found.add(PYTHON_FRAMEWORKS[normal])
    elif kind == "Gemfile":
        if "rails" in names:
            found.add("Rails")
    elif kind == "pubspec.yaml":
        if record["data"]["flutter"]:
            found.add("Flutter")
    elif kind in ("pom.xml", "build.gradle*", "libs.versions.toml"):
        coordinates = names | plugins if kind == "pom.xml" else names
        groups = {name.split(":", 1)[0] for name in coordinates if ":" in name}
        if "org.springframework.boot" in groups or "org.springframework.boot" in plugins:
            found.add("Spring Boot")
        if plugins.intersection(ANDROID_PLUGINS):
            found.add("Android")
        compose = any(g == "androidx.compose" or g.startswith("androidx.compose.") for g in groups)
        if compose or "org.jetbrains.kotlin.plugin.compose" in plugins:
            found.add("Jetpack Compose")
    return found


# --- manifests ---

# Name pattern, reader (None: recognised and never opened) and the fields the kind fills.
MANIFESTS = (
    ("package.json", read_package_json, "DFMP"),
    ("pyproject.toml", read_pyproject, "DFBSP"),
    ("requirements*.txt", read_requirements, "DF"),
    ("Cargo.toml", read_cargo, "DMS"),
    ("go.mod", read_go_mod, "DMS"),
    ("pom.xml", read_pom, "DFMBS"),
    ("libs.versions.toml", read_catalog, "DFB"),
    ("build.gradle*", read_gradle_build, "DFMBSP"),
    ("settings.gradle*", read_gradle_settings, "MB"),
    ("gradle-wrapper.properties", read_wrapper, "S"),
    ("pubspec.yaml", read_pubspec, "DFMP"),
    ("Gemfile", read_gemfile, "DFP"),
    ("Podfile", read_podfile, "DP"),
    ("Package.swift", read_package_swift, "DMSP"),
    ("Dockerfile", read_dockerfile, "SP"),
    ("Makefile", None, ""),
    ("justfile", None, ""),
)
RESOLVERS = {
    "package.json": resolve_package_json,
    "Cargo.toml": resolve_cargo,
    "go.mod": resolve_go_mod,
    "pom.xml": resolve_pom,
    "build.gradle*": resolve_gradle_build,
    "settings.gradle*": resolve_gradle_settings,
    "pubspec.yaml": resolve_pubspec,
    "Package.swift": resolve_package_swift,
}


def manifest_kind(path):
    directory, base = posixpath.split(path)
    for kind, reader, fields in MANIFESTS:
        if not fnmatch.fnmatchcase(base, kind):
            continue
        if kind == "libs.versions.toml" and posixpath.basename(directory) != "gradle":
            return None
        return (kind, reader, fields) if reader else None
    return None


def manifest_text(tree, path):
    full = os.path.join(tree, path)
    real_root = os.path.realpath(tree)
    # No symlink anywhere below the tree root: a manifest never leads outside or into a secret place.
    if os.path.realpath(full) != os.path.join(real_root, path):
        raise ValueError("not a plain path inside the tree")
    with open_ro(os.path.join(real_root, path)) as handle:
        data = handle.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ValueError("too large")
    return data.decode("utf-8-sig").replace("\r\n", "\n")


def load_records(tree, paths):
    records = []
    for path in sorted(paths):
        found = manifest_kind(path)
        if found is None:
            continue
        kind, reader, fields = found
        record = new_record(path, kind, fields)
        try:
            reader(manifest_text(tree, path), record)
        except Exception:
            mark_unreadable(record)
        records.append(record)
    return records


def resolve_manifest(record):
    """Resolves the cross-file parts of one manifest, then derives its frameworks."""
    if record["unreadable"]:
        return
    resolver = RESOLVERS.get(record["kind"])
    if resolver:
        resolver(record)
    if "F" in record["fields"]:
        for name in framework_names(record):
            record["entries"]["F"].append({"name": name, "path": record["path"], "state": "fact"})


def module_entries(records):
    modules = []
    slots = {}
    for record in records:
        for module in record["modules"]:
            if module["member"] is not None and BY_PATH[module["member"]]["unreadable"]:
                continue
            found = dict(module, uses=set(module["uses"]))
            slots.setdefault((record["path"], found["directory"]), []).append(found)
            modules.append(found)
    for record in records:
        for owner, directory, target in record["edges"]:
            for module in slots.get((owner, directory), []):
                module["uses"].add(target)
    listed = {module["name"] for module in modules}
    return [
        {
            "name": module["name"],
            "path": module["directory"] or ".",
            "depends_on": [n for n in module["uses"] if n in listed and n != module["name"]],
            "state": "fact",
        }
        for module in modules
    ]


def emitted(entry):
    out = {}
    for key, value in entry.items():
        if key == "state" or value is None:
            out[key] = value
        elif key == "depends_on":
            out[key] = sorted({clean(item) for item in value})
        else:
            out[key] = clean(value)
    return out


def order_key(entry):
    rest = []
    for key, value in entry.items():
        if key not in ("path", "name"):
            rest.append("\0".join(value) if isinstance(value, list) else value or "")
    return entry["path"], entry["name"], rest


def listing(entries):
    unique = {}
    for entry in entries:
        shown = emitted(entry)
        unique[json.dumps(shown)] = shown
    return sorted(unique.values(), key=order_key)


def manifest_lists(tree, paths):
    records = load_records(tree, paths)
    for record in records:
        BY_PATH[record["path"]] = record
        RECORDS_AT.setdefault((record["dir"], record["kind"]), []).append(record)
    for item in records:
        try:
            resolve_manifest(item)
        except Exception:
            mark_unreadable(item)
    lists = {}
    for field, key in FIELDS:
        entries = [entry for record in records for entry in record["entries"][field]]
        if field == "M":
            entries += module_entries(records)
        lists[key] = listing(entries)
    return lists, sorted(record["path"] for record in records if record["unreadable"])


def census(tree, paths):
    languages = {}
    top_dirs = set()
    tests = {}
    ci = []
    for path in sorted(paths):
        language = LANGUAGE_OF.get(extension(path).lower())
        if language:
            languages[language] = languages.get(language, 0) + 1
        if "/" in path:
            top_dirs.add(path.split("/", 1)[0])
        rule = test_rule(path)
        if rule:
            tests.setdefault(rule, []).append(posixpath.dirname(path) or ".")
        system = ci_system(path)
        if system:
            ci.append({"name": system, "path": path, "state": "fact"})
    lists, unreadable = manifest_lists(tree, paths)
    doc = {
        "languages": [{"name": name, "files": count, "state": "fact"} for name, count in sorted(languages.items())],
        "top_level_dirs": [{"name": name, "state": "fact"} for name in sorted(top_dirs)],
        "dependencies": lists["dependencies"],
        "frameworks": lists["frameworks"],
        "modules": lists["modules"],
        "build_plugins": lists["build_plugins"],
        "build_settings": lists["build_settings"],
        "platform_targets": lists["platform_targets"],
        "tests": [
            {"name": name, "files": len(dirs), "dirs": sorted(set(dirs)), "state": "fact"}
            for name, dirs in sorted(tests.items())
        ],
        "ci": ci,
    }
    return doc, unreadable


tree = sys.argv[1]
paths = tracked_paths(tree)
if sys.argv[2:]:
    paths |= set(scan_files(tree))
doc, failed = census(tree, paths)
sys.stdout.write(json.dumps(doc, indent=2) + "\n")
sys.stdout.flush()
for path in failed:
    sys.stderr.write("harness-direction: census: unreadable manifest: %s\n" % clean(path))
sys.exit(1 if failed else 0)
PYEOF
  retro_py "$(direction_census_files_py)"$'\n'"$py" "$@"
}
