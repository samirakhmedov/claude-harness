# shellcheck shell=bash
# Census module of harness-direction: describes the tracked files of a git checkout from their names alone.
# Sourced by bin/harness-direction; never executed. Bash 3.2 compatible, Python 3.11 standard library only.
#
# Usage: harness-direction census --tree DIR
#   Prints one JSON object with the keys languages, top_level_dirs, dependencies, frameworks, modules,
#   build_plugins, build_settings, platform_targets, tests and ci. The git index is the only input: no listed
#   file is read. The six keys that nothing fills yet are empty lists.
# Exit codes: 0 clean, 1 git is absent (a DEFERRED line on stdout), 2 usage or not a git checkout.
# Contract: the caller provides direction_bad_usage, h_have and HARNESS_DIRECTION_SELF_ROOT.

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
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh"
  local py=""
  IFS= read -r -d '' py <<'PYEOF' || true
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


def refuse(reason, tree):
    sys.stderr.write("%s%s\n" % (reason, short(tree)))
    sys.exit(2)


def census_git(tree, *args):
    env = {key: value for key, value in os.environ.items() if key not in GIT_DROP}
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


def extension(path):
    return posixpath.splitext(path)[1][1:]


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


def census(paths):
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
    return {
        "languages": [{"name": name, "files": count, "state": "fact"} for name, count in sorted(languages.items())],
        "top_level_dirs": [{"name": name, "state": "fact"} for name in sorted(top_dirs)],
        "dependencies": [],
        "frameworks": [],
        "modules": [],
        "build_plugins": [],
        "build_settings": [],
        "platform_targets": [],
        "tests": [
            {"name": name, "files": len(dirs), "dirs": sorted(set(dirs)), "state": "fact"}
            for name, dirs in sorted(tests.items())
        ],
        "ci": ci,
    }


doc = census(tracked_paths(sys.argv[1]))
sys.stdout.write(json.dumps(doc, indent=2) + "\n")
PYEOF
  retro_py "$py" "$3"
}
