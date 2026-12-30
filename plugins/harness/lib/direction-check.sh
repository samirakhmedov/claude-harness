# shellcheck shell=bash
# Check module of harness-direction: the page lint on every page, the report of removed pages, the structure
# diff of the census against the approved pages, the comparison of recorded facts with the census, the native scan
# of imports against their layers and the lint of the documents that the documentation page governs. The only file
# it writes is the findings record, and it calls no network or model. Sourced by bin/harness-direction; never
# executed. Sourcing only defines direction_check. Bash 3.2 compatible, Python 3.11 standard library only.
#
# Usage: harness-direction check --tree DIR [--task-dir DIR [--pending] | --project-dir DIR]
#   --pending needs --task-dir. Only with it are the rows of <task dir>/execution/aspect-decisions.md read. A row is
#   proven when an archived owner answer holds its question and label; it is an agent row when it is not proven and
#   does not need the owner. A structure, recorded fact, rule tool or import finding is covered, and so pending, when
#   it is gone with the rows of its aspect applied to the pages in memory as `record` writes them and stays gone with
#   the rows of every aspect applied. A finding whose level is not decide-and-report, or whose entry is in
#   ## Direction, is covered by proven rows only; any other also by agent rows. A finding that appears only with every
#   row applied is added as blocked. Lint, removal, enforcer and document findings are never pending.
#
# Flow:
#   1. Entry lookups: tree, project, pages directory, and direction_scan_pages for the refusals and the approved list.
#   2. Base: direction_has_commit, direction_base_revision and direction_base_approved give the revision that the
#      branch started from and the pages that were approved there. No checkout, commit, main branch or common
#      ancestor means no base.
#   3. Aspect data through direction_aspects_load; the census through direction_census, only when the tree holds an
#      approved page.
#   4. page_lint on every page directly in the pages directory, with the base copy as the previous page.
#   5. A page that was approved at the base and is not approved in the tree is a removal.
#   6. Structure diff of dependencies, modules, top_level_dirs, languages, build_plugins and platform_targets against
#      the live, non-open entries of the approved pages; a page with a PAGE_PARSE_RULES finding approves nothing.
#      The level comes from effective_level. A compared field with an unreadable census entry is not compared.
#      Recorded facts: every live `state: fact` entry of an approved page that parses is compared with the census
#      list of its field as a set, of names or, for build_settings and platform_targets, of name and value pairs.
#      Each member of either difference is a finding, also when the structure diff names it already.
#   7. Enforcers: the check value of every live, non-open rules entry of the approved pages that parse is a finding
#      when it is not a known enforcer of its aspect. Known are `none exists yet`, `rubric item`, `existing gate`,
#      `native scan`, the enforcer of each check of the aspect data that holds a usable tool object, and
#      `structure diff`, `import rules` and `document lint` for an aspect whose data has a check that names it.
#      For the report, `none exists yet` on a rule that this command checks resolves to its enforcer: that of a check
#      of the aspect data with the same text, when this command runs it, else that of the table of own rules, which
#      finds a rule by its text or its entry id. No finding comes from a resolved value.
#   8. Rule tools (below), for a triggered aspect: its approved page has a layers entry, also an empty one, or a
#      rule that names `native scan` or the enforcer of a check with a tool.
#   9. Native scan, only when an approved page declares a layer: the layers entries of each aspect are merged by
#      layer name, and the imports of the files inside a layer are read as text. An import is a finding when some
#      layer of the importing file is not a layer of the imported file and may import none of its layers. The files
#      are the tracked ones and the untracked ones that git does not ignore. Nothing of the tree is built or run.
#      The languages that a rule tool decides for an aspect are left out of its scan.
#  10. Documentation lint, only when documentation.md is approved, parses and has a non-empty governs list, with or
#      without a rules entry. Documents are the listed files outside the pages directory that a governs glob matches,
#      or a directory above them; .md and .markdown are read as Markdown. Fenced blocks and <!-- --> comments are
#      skipped. A relative link must name a file or directory of the tree; a link with a scheme or a leading // is
#      not looked up. A code span that holds / and starts with a directory of the tree is a named path: it must be in
#      the tree, seen from the root or from the document, unless git ignores it. A code span in call form, with _ or
#      with a camel-case hump is a named symbol: each part must be a word of a listed file that is no document and no
#      page, or the stem of a file or the name of a directory of the tree. Nothing is fetched.
#
# Rule tool: a check of the aspect data can hold a tool object, which needs a non-empty enforcer and all five keys:
#   files      glob of the files that can be the project test of the tool
#   pattern    regular expression searched in the text of those files
#   languages  census language names that the result decides
#   command    the command that writes the result, one line: it is printed in a finding and never run
#   result     glob of the JUnit XML result; {name} stands for the stem of a found test file, and then each test
#              file needs its own result
# A project test is a listed file that files matches and that holds pattern. Without one the tool decides nothing.
# With one, the verdict is the first of these that gives a line, else a silent pass:
#   1. a test file (with {name}) or the tool (without it) has no result file
#   2. a result file is older than the newest listed file of languages
#   3. a result is too large, is not UTF-8, holds <!DOCTYPE, is not XML with a testsuites or testsuite root, or has
#      a failures or errors counter that is not an integer
#   4. a testcase has a failure or error child; in a file without one, a suite counter is above 0
#   5. the results of a test file hold no testcase without a skipped child
# The result files are read from the file system, because git ignores build directories.
#
# Output: one stdout line per finding, lint findings first (by page and line), then removals (by name), then
# structure findings (by field and name), then recorded fact findings (by aspect, entry line, kind and name), then
# unknown enforcers (by page and line), then rule tool findings (by aspect and data order), then import findings (by
# path and line), then documentation findings (by path, line, kind and name), then the not scanned lines (languages,
# then documents by path), then the report lines (by aspect and page line). A repeated line is printed once. A clean
# run prints only the not scanned and report lines. Errors go to stderr.
#   blocked <id> aspect=<aspect-id> level=<level>: <detail>
#   pending <id> aspect=<aspect-id> level=<level>: <detail>          a covered finding, only with --pending
# An unproven row that needs the owner and whose choice the page does not hold is a finding of its own, after the
# documentation findings, in point order, with its point as <id> and <detail>
#   execution/aspect-decisions.md: needs an owner answer and has none
# <id> is the lint rule name (page_parse and page_lint), the page stem for a removal, else <aspect-id>#<entry-id>.
# For a recorded fact, <id> names the fact entry and <detail> is, with <name>=<value> for a pair field,
#   recorded fact differs: <field> not on the page: <name>           the census holds it, the entry does not
#   recorded fact differs: <field> not in the tree: <name>           the entry holds it, the census does not
# For a document, <id> names the first rules entry of the documentation page that the document lint enforces, else
# it is documentation, and <detail> is
#   <path>:<line>: link to a missing file: <destination>             the destination as written
#   <path>:<line>: missing path: <code span>
#   <path>:<line>: missing symbol: <code span>
# For an unknown enforcer, <id> names the rules entry and <detail> is
#   <page>:<line>: unknown enforcer: <value>
# For an import, <id> names the layers entry and <detail> is
#   <path>:<line>: layer <s> may not import layer <t>: <specifier>
# For a rule tool, <id> names the layers entry, else the first rules entry that names an enforcer, and <detail> is
#   <enforcer>: no result for <test file>; run: <command>
#   <enforcer>: result <file> is older than <source file>; run: <command>
#   <enforcer>: failed test in <file>: <classname>.<name>, or for a counter the suite name, else unnamed suite
#   <enforcer>: unreadable result
#   <enforcer>: no executed test
#   <enforcer>: unusable tool data                   tool stands for an enforcer that is not a non-empty string
# A rule that names `native scan` or a tool enforcer while its aspect has no declared layer and no project test is
# a finding, with the layers entry as <id>, else the rules entry:
#   <check value>: no layers declared
# A language of the census map that has a file inside a layer and no import reader is listed, which is no finding:
#   not scanned: <Language> (no import reader): <aspect-id>#<layers entry>
# A governed .rst or .adoc file is listed in the same way, with the <id> of a document finding:
#   not scanned: <path> (no document reader): <id>
# A report line names a live, non-open rules entry of an approved page that parses and whose check value is known. It
# is no finding and does not change the exit code:
#   enforced elsewhere: <aspect-id>#<entry-id> (<check value>)       `rubric item` or `existing gate`
#   unenforced: <aspect-id>#<entry-id>                               `none exists yet` that does not resolve, or
#                                                                      `import rules` while the aspect has no declared
#                                                                      layer and no project test
#
# Native scan: readers exist for Python, Java, Kotlin, JavaScript and TypeScript; the case of an extension does not
# change the language of a file. It does not see: a fully qualified name used without an import, a JVM reference
# inside one package, a Java import of the facade class of Kotlin top-level code (ScreenKt for Screen.kt), a
# tsconfig alias, an import that only a .d.ts file answers, a specifier with a query suffix such as ?raw, a
# string-named import or export, a computed dynamic import, import() with a backtick specifier, a require or
# import() inside ${...} of a template string, importlib, and a require or import( written right after a spread. A
# JavaScript regex literal that holds a comment mark or a backtick can hide what follows, and so can /* in JSX text
# and a quote nested in a Kotlin string template; a regex literal that holds a quote can hide a require on the rest
# of its line. Workspace names come from tracked manifests only and pnpm-workspace.yaml is not read, so a bare
# import between packages that only that file declares is not seen. A tracked file whose name is not UTF-8 is not
# read.
#
# Documentation lint: no CommonMark conformance is claimed. Indented code blocks are read as text. It does not check:
# a code span or link over several lines, HTML href and src, a bare file name without /, and a named path whose first
# directory does not exist. A path below a symlink or a submodule is not looked up. An empty governs list checks
# nothing.
#
# Findings record: with --task-dir, one JSON line per printed finding line, in the same order, is appended to
# <task dir>/execution/direction-findings.jsonl. The keys, in this order: date (UTC, YYYY-MM-DD), task (the base
# name of the task directory), id (the <id> of the line), result (the first word of the line) and, only for a
# finding that rests on an owner answer, question. Without --task-dir or without a finding the file is not opened
# or created. It is only appended to.
#
# Exit codes: 0 no blocked finding, also with pending, not scanned and report lines; 1 blocked findings, DEFERRED
# refusal, or a secret or secret path in the row file (nothing printed or appended); 2 usage or missing input, also a
# malformed row file (nothing printed or appended). After all output, 2 also stands for a failed append to the findings record (stderr: cannot append to the
# findings record) and for a part that could not be checked, each with its own stderr line:
#   unreadable manifest, <field> not compared: <path>                  a structure field
#   unreadable manifest, workspace imports not resolved: <path>        a package.json, when a script file is scanned
#   cannot read imports: <path>                                        a source file in a layer that cannot be read,
#                                                                      is too large or (Python) does not parse, or
#                                                                      a possible project test that cannot be read
#   cannot read document: <path>                                       a governed document that cannot be read or is
#                                                                      too large
#   cannot search symbols: <path>                                      a file that cannot be read while a named
#                                                                      symbol is not found yet
# Environment, read only: HARNESS_DIRECTION_SELF_ROOT (plugin root, required). HARNESS_DIRECTION_DATA_ROOT is read
# by the aspects loader, HARNESS_BOARD_DIR by the project lookup and HARNESS_MAIN_BRANCH by the base lookup.
# HARNESS_FAKE_NOW is read by h_epoch_now and fixes the date of the findings record.
# Contract: lib/portable.sh is sourced first; the caller provides HARNESS_DIRECTION_SELF_ROOT, h_have and the lookup
# functions of bin/harness-direction. Python runs through retro_py and reads base pages with git_run, both from
# lib/retro-common.sh; the file list, the extension map and the glob matcher are the text of
# direction_census_files_py in lib/direction-census.sh. The row file is parsed and judged by direction_page_rows_py
# of lib/direction-page.sh and an owner answer is proved by direction_context_py of lib/direction-context.sh.

# direction_check check <args...>: see the header. A plain call, so errexit is on in this body.
direction_check() {
  local orig tree="" task="" project_arg="" pending="" project="" pages="" scan="" rest="" line="" approved=""
  local repo="" base="" base_names="" aspects="" census="" py="" rc=0
  local task_path="" now="" stamp="" day=""
  orig=("$@")
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --tree | --task-dir | --project-dir)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          direction_bad_usage "check: $1 needs a directory"
        fi
        case "$1" in
          --tree)
            [ -z "$tree" ] || direction_bad_usage "check: repeated option: $1"
            tree="$2"
            ;;
          --task-dir)
            [ -z "$task" ] || direction_bad_usage "check: repeated option: $1"
            task="$2"
            ;;
          --project-dir)
            [ -z "$project_arg" ] || direction_bad_usage "check: repeated option: $1"
            project_arg="$2"
            ;;
        esac
        shift 2
        ;;
      --pending)
        [ -z "$pending" ] || direction_bad_usage "check: repeated option: $1"
        pending=yes
        shift
        ;;
      *) direction_bad_usage "check: unknown argument: $1" ;;
    esac
  done
  [ -n "$tree" ] || direction_bad_usage "check: --tree is required"
  if [ -n "$task" ] && [ -n "$project_arg" ]; then
    direction_bad_usage "check: only one of --task-dir and --project-dir"
  fi
  if [ -n "$pending" ] && [ -z "$task" ]; then
    direction_bad_usage "check: --pending needs --task-dir"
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
  rest="$scan"
  while [ -n "$rest" ]; do
    line="${rest%%$'\n'*}"
    rest="${rest#"$line"}"
    rest="${rest#$'\n'}"
    if [ "${line%% *}" = approved ]; then
      approved="$approved${line##*/}"$'\n'
    fi
  done

  if repo="$(direction_has_git "$tree")"; then
    h_have git || direction_tool_absent git "${orig[@]}"
    direction_has_commit "$tree" "$repo" || rc=$?
    if [ "$rc" -eq 0 ]; then
      base="$(direction_base_revision "$tree" "$task")" || rc=$?
      [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
      [ "$rc" -eq 0 ] || return "$rc"
    elif [ "$rc" -ne 1 ]; then
      return 2
    fi
  fi
  if [ -n "$base" ]; then
    base_names="$(direction_base_approved "$tree" "$pages" "$base")" || return 2
  fi

  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-census.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-page.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-aspects.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-context.sh" || return 2
  aspects="$(direction_aspects_load "$tree")" || return 2
  if [ -n "$approved" ]; then
    h_have git || direction_tool_absent git "${orig[@]}"
    rc=0
    census="$(direction_census census --tree "$tree")" || rc=$?
    # Status 1 with a document is an unreadable manifest; without one the census failed.
    case "$rc" in
      0 | 1) ;;
      *) return 2 ;;
    esac
    if [ -z "$census" ]; then
      echo "harness-direction: check: the census failed" >&2
      return 2
    fi
  fi
  if [ -n "$task" ]; then
    task_path="$(direction_tree_path "$task")" || return 2
    now="$(h_epoch_now)" || return 2
    stamp="$(h_iso_from_epoch "$now")" || return 2
    day="${stamp:0:10}"
  fi

  IFS= read -r -d '' py <<'PYEOF' || true
import ast
import bisect
import codecs
import glob
import urllib.parse
import warnings
import xml.etree.ElementTree


# page_lint resolves page_finding by name when it runs, so this definition replaces the line formatter of the shared
# text and every lint finding arrives here as its parts.
def page_finding(path, line, rule, message):
    return (path, line, rule, message)


CHECK_ASPECT = "architecture-and-stack"
# The compared census fields in output order: field, preferred entry id, what a difference is called.
CHECK_FIELDS = (
    ("dependencies", "dependencies", "new direct dependency"),
    ("modules", "modules", "new module"),
    ("top_level_dirs", "top-level-directories", "new top-level directory"),
    ("languages", "language", "new language"),
    ("build_plugins", "build-plugins", "new build plugin"),
    ("platform_targets", "platform-targets", "changed platform target"),
)
NATIVE = "native scan"
UNCHECKED = "none exists yet"
# The check values of a rule that are known without any aspect data.
FIXED_ENFORCERS = (UNCHECKED, "rubric item", "existing gate", NATIVE)
# The enforcers of this command itself. An aspect knows one only when a check of its data names it.
OWN_ENFORCERS = ("structure diff", "import rules", "document lint")
# (aspect, entry id or None, check text, enforcer) of the rules that this command checks, for pages that hold
# `none exists yet` for them. The entry id also finds a reworded rule; a rule without one is found by its text only.
OWN_RULES = (
    (CHECK_ASPECT, "structure-limits", "No direct dependency, module, top-level directory, language, build plugin or platform target changes beyond the decided values", "structure diff"),
    (CHECK_ASPECT, "layer-imports", "Imports follow the declared layers", "import rules"),
    ("documentation", "links-and-symbols", "Relative links, named paths and named symbols in the governed documents exist", "document lint"),
    (CHECK_ASPECT, None, "Android module and package imports follow the declared layers", "import rules"),
)
TOOL_KEYS = ("files", "pattern", "languages", "command", "result")
# The census language names that have an import reader.
JVM_LANGUAGES = ("Java", "Kotlin")
SCRIPT_LANGUAGES = ("JavaScript", "TypeScript")
READER_LANGUAGES = ("Python",) + JVM_LANGUAGES + SCRIPT_LANGUAGES
JS_SUFFIXES, TS_SUFFIXES = (dict(LANGUAGE_EXT)[name].split() for name in SCRIPT_LANGUAGES)

# A slash or a quote: the only places where a comment or a literal can start.
MASK_START = re.compile(r"""[/"'`]""")
BLOCK_MARK = re.compile(r"/\*|\*/")
BLOCK_QUOTE = re.compile(r'''\\.|"""''', re.S)

JVM_WORD = r"(?:`[^`\r\n]+`|(?:[^\W\d]|\$)[\w$]*)"
JVM_SEGMENT = r"(?:\*|%s)" % JVM_WORD
JVM_DOTTED = r"%s(?:\s*\.\s*%s)*" % (JVM_SEGMENT, JVM_SEGMENT)
JVM_IMPORT = re.compile(r"(?:^|;)[ \t]*import\s+(?:static\s+)?(%s)" % JVM_DOTTED, re.M)
JVM_PACKAGE = re.compile(r"(?:^|;)[ \t]*package\s+(%s)" % JVM_DOTTED, re.M)
JVM_TYPE = re.compile(r"(?<![\w$.:])(?:enum\s+class|class|interface|object|enum|record|typealias)\s+(%s)" % JVM_WORD)
JVM_MEMBER = re.compile(r"(?<![\w$.:])(?:fun|val|var)(?![\w$])")
JVM_NAME = re.compile(JVM_WORD)
JVM_SPACE = re.compile(r"\s*")
JVM_DOT = re.compile(r"\s*\??\s*\.\s*")
# The arrow of a function type is a token of its own, so that it does not close a type parameter list.
JVM_BRACKET = re.compile(r"->|[()<>]")

# A statement match ends in front of the quote of its specifier.
JS_BEFORE = r"(?<![.$\w])"
JS_STATEMENTS = (
    re.compile(
        JS_BEFORE + r"(?:import|export)(?![$\w])"
        r"""(?:(?!(?<![$\w])(?:import|export)(?![$\w]))[^;'"()=])*?""" + JS_BEFORE + r"""from\s*(?=['"])"""
    ),
    re.compile(JS_BEFORE + r"""import\s*(?=['"])"""),
)
JS_CALL = re.compile(JS_BEFORE + r"""(?:require|import)\s*\(\s*(?=['"])""")
JS_CALL_END = re.compile(r"\s*[),]")

DOC_ASPECT = "documentation"
DOC_PAGE = DOC_ASPECT + ".md"
MARKDOWN_SUFFIXES = ("md", "markdown")
UNREAD_DOC_SUFFIXES = ("rst", "adoc")
DOC_SUFFIXES = MARKDOWN_SUFFIXES + UNREAD_DOC_SUFFIXES
# The details of a document finding, in the order of the kinds: link, named path, named symbol.
DOC_DETAILS = ("link to a missing file: %s", "missing path: %s", "missing symbol: %s")
# The start of a code span or of a comment.
MD_MARK = re.compile(r"`+|<!--")
MD_TICKS = re.compile(r"`+")
MD_INLINE = re.compile(r"\]\([ \t]*")
# A footnote definition is no reference definition.
MD_REFERENCE = re.compile(r" {0,3}\[(?!\^)(?:\\.|[^\[\]\\])+\]:[ \t]*")
MD_TITLE = r"""(?:[ \t]+(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\((?:\\.|[^()\\])*\)))?[ \t]*"""
MD_INLINE_END = re.compile(MD_TITLE + r"\)")
MD_REFERENCE_END = re.compile(MD_TITLE + r"\Z")
URI_SCHEME = re.compile(r"[A-Za-z][A-Za-z0-9+.-]*:")
LINE_SUFFIX = re.compile(r":[0-9]+(?:-[0-9]+)?\Z")
NAMED_PATH = re.compile(r"[A-Za-z0-9._@+~-]+(?:/[A-Za-z0-9._@+~-]+)*/?")
NAMED_SYMBOL = re.compile(r"[A-Za-z_]\w*(?:(?:\.|::|#)[A-Za-z_]\w*)*(?:\(\))?")
SYMBOL_MARK = re.compile(r"\(\)\Z|_|[a-z0-9][A-Z]")
SYMBOL_SPLIT = re.compile(r"\.|::|#")
# A dotted name that ends in one of these is a file name, not a symbol.
FILE_SUFFIXES = set(LANGUAGE_OF) | set(
    "md markdown json jsonl toml yaml yml xml txt ini cfg conf properties gradle lock sql proto csv".split()
)
WORD = re.compile(r"\w+")
CHUNK_BYTES = 65536


def masked(text):
    return "<masked>" if page_has_secret(text) else short(text)


class Finding(str):
    """A finding line of the output, with its parts as attributes."""


def check_line(ident, stem, level, detail, result="blocked", question=None):
    line = Finding("%s %s aspect=%s level=%s: %s" % (result, ident, masked(stem), level, detail))
    line.ident, line.aspect, line.level, line.detail = ident, stem, level, detail
    line.result, line.question = result, question
    return line


def stated_level(aspects, stem, page):
    """The level of the page when it is valid, else the level of the aspect data."""
    if page["level"] in PAGE_LEVELS:
        return page["level"]
    return aspects.get(stem, {}).get("level", "unknown")


def read_census():
    with os.fdopen(3, "rb") as handle:
        data = handle.read().strip()
    if not data:
        return None
    try:
        return json.loads(data.decode("utf-8"))
    except (ValueError, RecursionError):
        raise PageInputError("the census is not JSON")


def lint_lines(tree, pages, base_names, base_page, aspects):
    directory = os.path.join(tree, pages)
    limits = {ident: aspect["page_size_limit"] for ident, aspect in aspects.items()}
    try:
        names = sorted(os.listdir(directory))
    except FileNotFoundError:
        names = []
    found = {}
    for name in names:
        full = os.path.join(directory, name)
        if name.startswith(".") or not name.endswith(".md") or not os.path.isfile(full):
            continue
        rel = "%s/%s" % (pages, name)
        data = page_read(full, "the page %s" % page_shown(rel))
        previous = base_page(name) if name in base_names else None
        findings, page, _ = page_lint(rel, data, directory, previous, limits)
        stem = name[:-len(".md")]
        level = stated_level(aspects, stem, page)
        for path, line, rule, message in findings:
            # A record link arrives below the absolute pages directory.
            if os.path.isabs(path):
                path = os.path.relpath(path, tree)
            detail = "%s:%d: %s" % (page_shown(path), line, message)
            found.setdefault((path, line, rule), check_line(rule, stem, level, detail))
    return [found[key] for key in sorted(found, key=lambda key: key[:2])]


def removal_lines(pages, approved_names, base_names, base_page, aspects):
    lines = []
    for name in sorted(base_names):
        if name in approved_names:
            continue
        stem = name[:-len(".md")]
        level = stated_level(aspects, stem, page_parse(base_page(name))[0])
        detail = "approved page removed: %s" % page_shown("%s/%s" % (pages, name))
        lines.append(check_line(masked(stem), stem, level, detail))
    return lines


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


def platform_differences(label, items, approved):
    """The details of the platform targets, by name: pairs outside the approved pairs and approved names gone."""
    allowed = {(item["name"], item["value"]) for item in approved}
    outside = {}
    for item in items:
        if (item["name"], item["value"]) not in allowed:
            outside.setdefault(item["name"], []).append((item["path"], item["value"]))
    found = {}
    for name, places in outside.items():
        path, value = min(places)
        found[name] = "%s: %s=%s (%s)" % (label, masked(name), masked(value), page_shown(path))
    for name in {name for name, _ in allowed} - {item["name"] for item in items}:
        found[name] = "platform target no longer declared: %s" % masked(name)
    return [found[name] for name in sorted(found)]


def name_differences(label, items, approved):
    """The details of the census names outside the approved set, by name."""
    allowed = set(approved)
    outside = {}
    for item in items:
        if item["name"] not in allowed:
            paths = outside.setdefault(item["name"], [])
            if "path" in item:
                paths.append(item["path"])
    found = []
    for name in sorted(outside):
        place = " (%s)" % page_shown(min(outside[name])) if outside[name] else ""
        found.append("%s: %s%s" % (label, masked(name), place))
    return found


def entry_level(aspects, stem, page_stated, entry):
    """The effective level of a page entry."""
    return effective_level(
        aspects.get(stem, {"level": "unknown"}), {},
        entry["level"] if entry["level"] in PAGE_LEVELS else None,
        page_stated if page_stated in PAGE_LEVELS else None,
    )


def preferred_holder(holders, preferred_id):
    """The holder of the entry preferred_id in the preferred aspect, else the first holder."""
    first = (item for item in holders if item[0] == CHECK_ASPECT and item[2]["id"] == preferred_id)
    return next(first, holders[0])


def structure_lines(census, held, aspects):
    """(finding lines, (field, manifest path) of every field that cannot be compared)."""
    lines = []
    skipped = []
    for field, preferred, label in CHECK_FIELDS:
        holders = held.get(field)
        if not holders:
            continue
        items = census[field]
        unreadable = sorted({item["path"] for item in items if item.get("state") == "unreadable"})
        if unreadable:
            skipped.extend((field, path) for path in unreadable)
            continue
        stem, page_stated, entry = preferred_holder(holders, preferred)
        level = entry_level(aspects, stem, page_stated, entry)
        ident = "%s#%s" % (masked(stem), masked(entry["id"]))
        approved = [value for _, _, holder in holders for value in holder["value"]]
        differences = platform_differences if field == "platform_targets" else name_differences
        lines.extend(check_line(ident, stem, level, detail) for detail in differences(label, items, approved))
    return lines, skipped


def fact_lines(census, held, aspects):
    """(finding lines, (field, manifest path) of every field that cannot be compared) of the `state: fact` entries."""
    found = []
    skipped = []
    for field in PAGE_CENSUS_FIELDS:
        holders = [holder for holder in held.get(field, []) if holder[2]["state"] == "fact"]
        if not holders:
            continue
        items = census[field]
        unreadable = sorted({item["path"] for item in items if item.get("state") == "unreadable"})
        if unreadable:
            skipped.extend((field, path) for path in unreadable)
            continue
        pairs = field in PAGE_PAIR_FIELDS
        tree = {(item["name"], item["value"]) if pairs else (item["name"],) for item in items}
        for stem, page_stated, entry in holders:
            page = {(item["name"], item["value"]) if pairs else (item,) for item in entry["value"]}
            level = entry_level(aspects, stem, page_stated, entry)
            ident = "%s#%s" % (masked(stem), masked(entry["id"]))
            differences = (
                (tree - page, "recorded fact differs: %s not on the page: %s"),
                (page - tree, "recorded fact differs: %s not in the tree: %s"),
            )
            for kind, (members, literal) in enumerate(differences):
                for member in members:
                    detail = literal % (field, "=".join(masked(part) for part in member))
                    found.append(((stem, entry["line"], kind, member), check_line(ident, stem, level, detail)))
    return [text for _, text in sorted(found)], skipped


def scan_files(tree):
    """The sorted regular files of the tree: tracked, or untracked and not ignored; secret paths dropped."""
    paths = set(tracked_paths(tree))
    shown = census_git(tree, "rev-parse", "--show-prefix")
    others = census_git(tree, "ls-files", "-z", "--others", "--exclude-standard")
    if shown.returncode != 0 or others.returncode != 0:
        raise PageInputError("cannot list files")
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


def read_source(tree, path):
    """The bytes of a source file, or None when it cannot be read or is over the read bound."""
    try:
        with open_ro(os.path.join(tree, path)) as handle:
            data = handle.read(MAX_BYTES + 1)
    except (OSError, RetroRefused):
        return None
    return None if len(data) > MAX_BYTES else data


def language_of(path):
    return LANGUAGE_OF.get(extension(path).lower())


def line_end(text, index):
    end = text.find("\n", index)
    return len(text) if end < 0 else end


def line_numbers(text):
    """A function that gives the line number of a position of text."""
    breaks = [mark.start() for mark in re.finditer("\n", text)]
    return lambda position: bisect.bisect_left(breaks, position) + 1


def block_comment_end(text, index, nests):
    """The index after the mark that closes the block comment opened at index."""
    if not nests:
        end = text.find("*/", index + 2)
        return len(text) if end < 0 else end + 2
    depth = 0
    for mark in BLOCK_MARK.finditer(text, index):
        depth += 1 if mark.group() == "/*" else -1
        if depth == 0:
            return mark.end()
    return len(text)


def text_block_end(text, index, raw):
    """The index after a three-quote block; a raw (Kotlin) block has no escapes and may end in more quotes."""
    if raw:
        end = text.find('"""', index + 3)
        if end < 0:
            return len(text)
        end += 3
        while text.startswith('"', end):
            end += 1
        return end
    for mark in BLOCK_QUOTE.finditer(text, index + 3):
        if mark.group() == '"""':
            return mark.end()
    return len(text)


def quote_close(text, index):
    """(position, closed) for the quote opened at index: its closing quote, else the end of its line."""
    quote = text[index]
    size = len(text)
    index += 1
    while index < size:
        char = text[index]
        if char == "\\":
            index += 3 if text.startswith("\r\n", index + 1) else 2
            continue
        if char == quote or char == "\n":
            return index, char == quote
        index += 1
    return size, False


def template_end(text, index):
    """The index after the backtick that closes the template literal opened at index."""
    # One entry per open template (None) or substitution (its count of open braces).
    stack = [None]
    size = len(text)
    index += 1
    while index < size and stack:
        char = text[index]
        depth = stack[-1]
        if depth is None:
            if char == "\\":
                index += 1
            elif char == "`":
                stack.pop()
            elif text.startswith("${", index):
                stack.append(0)
                index += 1
        elif char == "`":
            stack.append(None)
        elif char in "'\"":
            close, closed = quote_close(text, index)
            index = close + 1 if closed else close
            continue
        elif text.startswith("//", index):
            index = line_end(text, index)
            continue
        elif text.startswith("/*", index):
            index = block_comment_end(text, index, False)
            continue
        elif char == "{":
            stack[-1] = depth + 1
        elif char == "}":
            if depth:
                stack[-1] = depth - 1
            else:
                stack.pop()
        index += 1
    return min(index, size)


def blank_literals(text, language):
    """text with comments and literal contents as spaces: the same length, every line break kept."""
    script = language in SCRIPT_LANGUAGES
    kotlin = language == "Kotlin"
    out = list(text)
    index = 0
    while True:
        found = MASK_START.search(text, index)
        if found is None:
            return "".join(out)
        index = found.start()
        char = text[index]
        # start to end is blanked and the scan goes on at after.
        start, end, after = index, index, index + 1
        if text.startswith("//", index):
            end = after = line_end(text, index)
        elif text.startswith("/*", index):
            end = after = block_comment_end(text, index, kotlin)
        elif not script and text.startswith('"""', index):
            end = after = text_block_end(text, index, kotlin)
        elif char in "'\"":
            close, closed = quote_close(text, index)
            after = close + 1 if closed else close
            # A script specifier is found again by its quotes, so they stay.
            start, end = (index + 1, close) if script else (index, after)
        elif char == "`" and script:
            end = after = template_end(text, index)
        elif char == "`" and kotlin:
            # A backtick name is code, whatever characters it holds.
            close = text.find("`", index + 1, line_end(text, index))
            after = index + 1 if close < 0 else close + 1
        for position in range(start, end):
            if out[position] not in "\r\n":
                out[position] = " "
        index = after


def python_imports(data):
    """(line, level, module, name) of every import, or None when the source does not parse. Runs nothing."""
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            nodes = list(ast.walk(ast.parse(data)))
    except (SyntaxError, ValueError, RecursionError, MemoryError):
        return None
    found = []
    for node in nodes:
        if isinstance(node, ast.Import):
            found.extend((node.lineno, 0, alias.name, None) for alias in node.names)
        elif isinstance(node, ast.ImportFrom):
            found.extend((node.lineno, node.level, node.module or "", alias.name) for alias in node.names)
    return found


def dotted_name(written):
    """A JVM dotted name without spaces and backticks."""
    return ".".join(segment.strip("`") for segment in re.findall(JVM_SEGMENT, written))


def jvm_imports(code):
    """(line, name) of every import of a masked Java or Kotlin source."""
    number = line_numbers(code)
    return [(number(found.start(1)), dotted_name(found.group(1))) for found in JVM_IMPORT.finditer(code)]


def js_imports(code, text):
    """(line, specifier) of every import of a JavaScript or TypeScript source; code is text masked."""
    places = {}
    for pattern in JS_STATEMENTS + (JS_CALL,):
        for found in pattern.finditer(code):
            quote = found.end()
            close = code.find(code[quote], quote + 1, line_end(code, quote))
            if close < 0 or (pattern is JS_CALL and not JS_CALL_END.match(code, close + 1)):
                continue
            places[quote] = (found.start(), close)
    number = line_numbers(code)
    return [(number(start), text[quote + 1:close]) for quote, (start, close) in sorted(places.items())]


def group_end(code, index):
    """The index after the group that ( or < opens at index."""
    opened = code[index]
    closing = ")" if opened == "(" else ">"
    depth = 0
    for mark in JVM_BRACKET.finditer(code, index):
        if mark.group() == opened:
            depth += 1
        elif mark.group() == closing:
            depth -= 1
            if depth == 0:
                return mark.end()
    return len(code)


def member_name(code, index):
    """The name declared after fun, val or var; a type parameter list and a receiver are not the name."""
    index = JVM_SPACE.match(code, index).end()
    if code.startswith("<", index):
        index = JVM_SPACE.match(code, group_end(code, index)).end()
    while True:
        if code.startswith("(", index):
            name, index = None, group_end(code, index)
        else:
            found = JVM_NAME.match(code, index)
            if found is None:
                return None
            name, index = found.group().strip("`"), found.end()
        if code.startswith("<", index):
            index = group_end(code, index)
        dot = JVM_DOT.match(code, index)
        if dot is None:
            return name
        index = dot.end()


def declared_names(code):
    names = {found.group(1).strip("`") for found in JVM_TYPE.finditer(code)}
    names.update(member_name(code, found.end()) for found in JVM_MEMBER.finditer(code))
    names.discard(None)
    return names


def jvm_index(tree, files):
    """{package: [(path, file stem, declared names)]} of the Java and Kotlin files."""
    packages = {}
    for path in files:
        language = language_of(path)
        if language not in JVM_LANGUAGES:
            continue
        data = read_source(tree, path)
        # An unreadable file inside a layer is reported when it is scanned as an importing file.
        if data is None:
            continue
        code = blank_literals(data.decode("utf-8-sig", errors="replace"), language)
        found = JVM_PACKAGE.search(code)
        stem = posixpath.splitext(posixpath.basename(path))[0]
        package = dotted_name(found.group(1)) if found else ""
        packages.setdefault(package, []).append((path, stem, declared_names(code)))
    return packages


def resolve_jvm(packages, name):
    """(specifier, target path) of one Java or Kotlin import."""
    parts = name.split(".")
    if parts[-1] == "*":
        parts.pop()
        members = packages.get(".".join(parts))
        if members:
            return [(name, path) for path, _, _ in members]
    # Only the longest declared package counts: a generated name must not match a whole package.
    for size in range(len(parts) - 1, -1, -1):
        members = packages.get(".".join(parts[:size]))
        if members is None:
            continue
        wanted = parts[size]
        hits = [path for path, stem, _ in members if stem == wanted]
        hits = hits or [path for path, _, declared in members if wanted in declared]
        return [(name, path) for path in hits]
    return []


def python_index(files):
    """{directory: the Python files directly in it}."""
    directories = {}
    for path in files:
        if language_of(path) == "Python":
            directories.setdefault(posixpath.dirname(path), []).append(path)
    return directories


def python_bases(listed, path):
    """The directories an absolute module of this file can start in, nearest first."""
    bases = []
    directory = posixpath.dirname(path)
    while directory:
        if posixpath.join(directory, "__init__.py") not in listed:
            bases.append(directory)
        directory = posixpath.dirname(directory)
    return bases + ["", "src"]


def python_hits(listed, directories, base, parts):
    """The files that parts name below base; without parts, the package base itself."""
    stem = "/".join(([base] if base else []) + parts)
    if parts and stem + ".py" in listed:
        return [stem + ".py"]
    package = posixpath.join(stem, "__init__.py")
    if package in listed:
        return [package]
    return directories.get(stem, [])


def resolve_python(listed, directories, path, level, module, name):
    """(specifier, target path) of one imported name of a Python file."""
    if level:
        above = split_dir(posixpath.dirname(path))
        if level - 1 > len(above):
            return []
        bases = ["/".join(above[:len(above) - level + 1])]
    else:
        bases = python_bases(listed, path)
    dots = "." * level
    parts = module.split(".") if module else []
    wanted = [(parts, dots + module)]
    if name is not None and name != "*":
        specifier = "%s%s.%s" % (dots, module, name) if module else dots + name
        wanted.insert(0, (parts + [name], specifier))
    for names, specifier in wanted:
        for base in bases:
            hits = python_hits(listed, directories, base, names)
            if hits:
                return [(specifier, target) for target in hits]
    return []


def js_modules(census):
    """{workspace module name: its directories} of the modules that a bare specifier can name."""
    modules = {}
    for entry in census["modules"]:
        name, path = entry.get("name"), entry.get("path")
        if name and path and path != "." and entry.get("state") != "unreadable":
            modules.setdefault(name, set()).add(path)
    return modules


def js_file(listed, base):
    """The listed file that a script path without a fixed form names, or None."""
    candidates = []
    if base:
        candidates.append(base)
        candidates.extend("%s.%s" % (base, suffix) for suffix in JS_SUFFIXES + TS_SUFFIXES)
        stem, suffix = posixpath.splitext(base)
        if suffix[1:] in JS_SUFFIXES:
            candidates.extend("%s.%s" % (stem, other) for other in TS_SUFFIXES)
    candidates.extend(posixpath.join(base, "index." + suffix) for suffix in JS_SUFFIXES + TS_SUFFIXES)
    return next((path for path in candidates if path in listed), None)


def js_path(listed, directory, relative):
    """The listed file that relative names from directory; nothing outside the tree."""
    base = posixpath.normpath(posixpath.join(directory, relative))
    if base == ".." or base.startswith(("../", "/")):
        return None
    return js_file(listed, "" if base == "." else base)


def resolve_js(listed, modules, path, specifier):
    """(specifier, target path) of one JavaScript or TypeScript import."""
    if specifier in (".", "..") or specifier.startswith(("./", "../")):
        hits = [js_path(listed, posixpath.dirname(path), specifier)]
    else:
        names = [name for name in modules if specifier == name or specifier.startswith(name + "/")]
        if not names:
            return []
        name = max(names, key=len)
        if specifier == name:
            below = tuple(directory + "/" for directory in modules[name])
            hits = sorted(target for target in listed if target.startswith(below))
        else:
            rest = specifier[len(name) + 1:]
            hits = [js_path(listed, directory, rest) for directory in sorted(modules[name])]
    return [(specifier, target) for target in hits if target is not None]


def file_imports(tree, path, language, listed, directories, packages, modules):
    """(line, specifier, target path) of the resolved imports of one file, or None when it cannot be read."""
    data = read_source(tree, path)
    if data is None:
        return None
    found = []
    if language == "Python":
        imports = python_imports(data)
        if imports is None:
            return None
        for line, level, module, name in imports:
            pairs = resolve_python(listed, directories, path, level, module, name)
            found.extend((line, specifier, target) for specifier, target in pairs)
        return found
    text = data.decode("utf-8-sig", errors="replace")
    code = blank_literals(text, language)
    if language in JVM_LANGUAGES:
        for line, name in jvm_imports(code):
            found.extend((line, specifier, target) for specifier, target in resolve_jvm(packages, name))
        return found
    for line, written in js_imports(code, text):
        found.extend((line, specifier, target) for specifier, target in resolve_js(listed, modules, path, written))
    return found


def layer_sets(held, aspects):
    """Per aspect with a layers entry: (ident, stem, level, {layer name: {"paths": set, "imports": set}})."""
    by_stem = {}
    for holder in held.get("layers", []):
        by_stem.setdefault(holder[0], []).append(holder)
    sets = []
    for stem in sorted(by_stem):
        _, page_stated, entry = preferred_holder(by_stem[stem], "layers")
        layers = {}
        for _, _, holder in by_stem[stem]:
            for item in holder["value"]:
                layer = layers.setdefault(item["name"], {"paths": set(), "imports": set()})
                layer["paths"].update(item["paths"])
                layer["imports"].update(item["imports"])
        ident = "%s#%s" % (masked(stem), masked(entry["id"]))
        sets.append((ident, stem, entry_level(aspects, stem, page_stated, entry), layers))
    return sets


def layers_of(layers, path):
    """The names of the layers that hold path."""
    parts = split_dir(path)
    return {
        name for name, layer in layers.items()
        if any(glob_match(split_dir(pattern), parts) for pattern in layer["paths"])
    }


def tool_ok(check):
    """True when the check has an enforcer and a tool object with all five keys in a usable form."""
    tool = check.get("tool")
    if not isinstance(tool, dict) or not isinstance(check.get("enforcer"), str) or not check["enforcer"]:
        return False
    files, pattern, languages, command, result = (tool.get(key) for key in TOOL_KEYS)
    if not isinstance(result, str) or not page_glob_ok(result.replace("{name}", "")) or not page_glob_ok(files):
        return False
    if not isinstance(pattern, str) or not isinstance(languages, list) or not languages:
        return False
    names = dict(LANGUAGE_EXT)
    if not all(isinstance(language, str) and language in names for language in languages):
        return False
    if not isinstance(command, str) or not command or PAGE_CONTROL.search(command) or page_has_secret(command):
        return False
    try:
        re.compile(pattern)
    except (re.error, ValueError, OverflowError, RecursionError):
        return False
    return True


def tool_checks(aspects, stem):
    """The checks of an aspect that have a tool key, in data order."""
    return [check for check in aspects.get(stem, {}).get("checks", []) if "tool" in check]


def enforced_rules(aspects, stem, rules):
    """The rules of stem that name the native scan or the enforcer of a check with a tool."""
    names = {NATIVE} | {check["enforcer"] for check in tool_checks(aspects, stem)}
    return [rule for rule in rules if rule[0] == stem and rule[2]["check"] in names]


def triggered_stems(aspects, sets, rules):
    """The sorted aspects that have a layers entry, also an empty one, or one of the enforced_rules."""
    stems = {stem for _, stem, _, _ in sets}
    stems.update(stem for stem, _, _ in rules if enforced_rules(aspects, stem, rules))
    return sorted(stems)


def rule_place(aspects, rule):
    """(id, level) of a rules entry."""
    stem, page_stated, entry = rule
    return "%s#%s" % (masked(stem), masked(entry["id"])), entry_level(aspects, stem, page_stated, entry)


def known_enforcer(aspects, stem, value):
    """True when a rule of the aspect stem may name value as its check."""
    return value in FIXED_ENFORCERS or any(
        check.get("enforcer") == value and (value in OWN_ENFORCERS or tool_ok(check))
        for check in aspects.get(stem, {}).get("checks", [])
    )


def resolved_check(aspects, stem, entry):
    """The check value of a rules entry; `none exists yet` gives way to the enforcer that this command runs for it."""
    if entry["check"] != UNCHECKED:
        return entry["check"]
    for check in aspects.get(stem, {}).get("checks", []):
        enforcer = check.get("enforcer")
        if check.get("check") != entry["rule"]:
            continue
        if enforcer in OWN_ENFORCERS or enforcer == NATIVE or tool_ok(check):
            return enforcer
    for aspect, ident, text, enforcer in OWN_RULES:
        if aspect == stem and (text == entry["rule"] or ident == entry["id"]):
            return enforcer
    return UNCHECKED


def enforcer_lines(pages, aspects, rules):
    """The finding of every rule whose check names no enforcer that is known for its aspect."""
    lines = []
    for rule in sorted(rules, key=lambda item: (item[0], item[2]["line"])):
        stem, _, entry = rule
        if known_enforcer(aspects, stem, entry["check"]):
            continue
        ident, level = rule_place(aspects, rule)
        page = page_shown("%s/%s.md" % (pages, stem))
        detail = "%s:%d: unknown enforcer: %s" % (page, entry["line"], masked(entry["check"]))
        lines.append(check_line(ident, stem, level, detail))
    return lines


def report_lines(aspects, sets, rules, decided):
    """The rules that are enforced elsewhere or by nothing, by aspect and page line. None of these is a finding."""
    layered = {stem for _, stem, _, layers in sets if layers}
    lines = []
    for rule in sorted(rules, key=lambda item: (item[0], item[2]["line"])):
        stem, _, entry = rule
        # An unknown value is a finding of enforcer_lines already.
        if not known_enforcer(aspects, stem, entry["check"]):
            continue
        value = resolved_check(aspects, stem, entry)
        ident = rule_place(aspects, rule)[0]
        if value in ("rubric item", "existing gate"):
            lines.append("enforced elsewhere: %s (%s)" % (ident, value))
        elif value == UNCHECKED or (value == "import rules" and stem not in layered and stem not in decided):
            lines.append("unenforced: %s" % ident)
    return lines


def project_tests(tree, files, tool, unreadable):
    """The listed files that are project tests of the tool. A possible one that cannot be read goes to unreadable."""
    places = tool["files"].split("/")
    found = []
    for path in files:
        if not glob_match(places, path.split("/")):
            continue
        data = read_source(tree, path)
        if data is None:
            unreadable.append(path)
        elif re.search(tool["pattern"], data.decode("utf-8", errors="replace")):
            found.append(path)
    return found


def result_files(tree, pattern):
    """The sorted regular files of the tree that pattern matches; no secret path and nothing outside the tree."""
    root = os.path.realpath(tree)
    found = []
    for path in glob.glob(pattern, root_dir=tree, recursive=True):
        full = os.path.join(tree, path)
        try:
            mode = os.lstat(full).st_mode
        except OSError:
            continue
        real = os.path.realpath(full)
        if not stat.S_ISREG(mode) or os.path.commonpath([root, real]) != root:
            continue
        # A linked directory can give a harmless name to a secret path.
        if not secret_path(path) and not secret_path(os.path.relpath(real, root)):
            found.append(path)
    return sorted(set(found))


def read_result(tree, path):
    """(testcases, suites with a counter above 0) of a JUnit XML result, or None when it cannot be read as one."""
    data = read_source(tree, path)
    if data is None:
        return None
    try:
        text = data.decode("utf-8-sig")
        # A document type can declare entities that expand without bound.
        if "<!DOCTYPE" in text:
            return None
        root = xml.etree.ElementTree.fromstring(text)
        if root.tag not in ("testsuites", "testsuite"):
            return None
        suites = list(root.iter("testsuite"))
        if root.tag == "testsuites":
            suites.insert(0, root)
        # Both counters of every suite are converted, so that a bad one is never skipped.
        counts = [(suite, int(suite.get("failures", "0")), int(suite.get("errors", "0"))) for suite in suites]
    except (xml.etree.ElementTree.ParseError, ValueError, RecursionError, LookupError):
        return None
    return list(root.iter("testcase")), [suite for suite, failures, errors in counts if failures > 0 or errors > 0]


def modified(tree, path):
    return os.lstat(os.path.join(tree, path)).st_mtime_ns


def tool_verdict(tree, files, tool, tests):
    """The details of the first stage of the verdict that yields any; none when the result passes."""
    pattern = tool["result"]
    if "{name}" in pattern:
        groups = []
        for test in tests:
            stem = posixpath.splitext(posixpath.basename(test))[0]
            groups.append((test, result_files(tree, pattern.replace("{name}", glob.escape(stem)))))
    else:
        groups = [(tests[0], result_files(tree, pattern))]
    run = "; run: %s" % tool["command"]
    missing = ["no result for %s%s" % (page_shown(test), run) for test, found in groups if not found]
    if missing:
        return missing

    results = sorted({path for _, found in groups for path in found})
    sources = [path for path in files if language_of(path) in tool["languages"]]
    if sources:
        newest = max(sources, key=lambda path: modified(tree, path))
        limit = modified(tree, newest)
        stale = next((path for path in results if modified(tree, path) < limit), None)
        if stale is not None:
            return ["result %s is older than %s%s" % (page_shown(stale), page_shown(newest), run)]

    parsed = {path: read_result(tree, path) for path in results}
    if None in parsed.values():
        return ["unreadable result"]

    failed = []
    for path in results:
        cases, counted = parsed[path]
        broken = sorted(
            (case.get("classname", ""), case.get("name", "")) for case in cases
            if case.find("failure") is not None or case.find("error") is not None
        )
        names = ["%s.%s" % (masked(classname), masked(name)) for classname, name in broken]
        if not names and counted:
            names = [masked(counted[0].get("name") or "unnamed suite")]
        failed.extend("failed test in %s: %s" % (page_shown(path), name) for name in names)
    if failed:
        return failed

    for _, found in groups:
        if all(case.find("skipped") is not None for path in found for case in parsed[path][0]):
            return ["no executed test"]
    return []


def tool_lines(tree, files, aspects, sets, rules, unreadable):
    """(finding lines, {aspect stem: language names that the result of a rule tool decides})."""
    lines = []
    decided = {}
    declared = {stem: (ident, level, layers) for ident, stem, level, layers in sets}
    for stem in triggered_stems(aspects, sets, rules):
        named = enforced_rules(aspects, stem, rules)
        if stem in declared:
            ident, level, layers = declared[stem]
        else:
            (ident, level), layers = rule_place(aspects, named[0]), {}
        known = {NATIVE}
        tested = False
        for check in tool_checks(aspects, stem):
            enforcer = check.get("enforcer")
            if not tool_ok(check):
                name = enforcer if isinstance(enforcer, str) and enforcer else "tool"
                lines.append(check_line(ident, stem, level, "%s: unusable tool data" % masked(name)))
                continue
            known.add(enforcer)
            tool = check["tool"]
            tests = project_tests(tree, files, tool, unreadable)
            if not tests:
                continue
            tested = True
            decided.setdefault(stem, set()).update(tool["languages"])
            for detail in tool_verdict(tree, files, tool, tests):
                lines.append(check_line(ident, stem, level, "%s: %s" % (masked(enforcer), detail)))
        if layers or tested:
            continue
        for rule in named:
            value = rule[2]["check"]
            if value in known:
                place = (ident, level) if stem in declared else rule_place(aspects, rule)
                lines.append(check_line(place[0], stem, place[1], "%s: no layers declared" % masked(value)))
    return lines, decided


def import_scan(tree, files, sets, census, decided, unreadable):
    """(finding lines, not scanned lines, unresolved manifests) of the files inside the layers of sets.

    decided is {aspect stem: language names} to leave out. Sources that cannot be read go to unreadable.
    """
    listed = set(files)
    directories = python_index(files)
    packages = jvm_index(tree, files)
    modules = js_modules(census)
    imported = {}
    findings = set()
    unscanned = set()
    scripts = False
    for ident, stem, level, layers in sets:
        member = {path: layers_of(layers, path) for path in files}
        for path in files:
            source = member[path]
            language = language_of(path)
            if not source or language is None or language in decided.get(stem, ()):
                continue
            if language not in READER_LANGUAGES:
                unscanned.add((language, ident))
                continue
            scripts = scripts or language in SCRIPT_LANGUAGES
            if path not in imported:
                imported[path] = file_imports(tree, path, language, listed, directories, packages, modules)
                if imported[path] is None:
                    unreadable.append(path)
            for line, specifier, target in imported[path] or ():
                aimed = member[target]
                if not aimed:
                    continue
                for name in sorted(source - aimed):
                    if layers[name]["imports"] & aimed:
                        continue
                    detail = "%s:%d: layer %s may not import layer %s: %s" % (
                        page_shown(path), line, masked(name), masked(min(aimed)), masked(specifier),
                    )
                    findings.add((path, line, check_line(ident, stem, level, detail)))
    unresolved = []
    if scripts:
        # The census names an unreadable manifest by its file name, and its workspace names are missing.
        unresolved = sorted({
            entry["path"] for entry in census["modules"]
            if entry.get("state") == "unreadable" and entry.get("name") == "package.json"
        })
    not_scanned = ["not scanned: %s (no import reader): %s" % pair for pair in sorted(unscanned)]
    return [text for _, _, text in sorted(findings)], not_scanned, unresolved


def documentation_page(tree, pages, approved_names):
    """(stated page level, governs list) of the approved documentation page that parses and governs a glob, else None."""
    if DOC_PAGE not in approved_names:
        return None
    what = "the page %s" % page_shown("%s/%s" % (pages, DOC_PAGE))
    page, _, problems, _ = page_parse(page_read(os.path.join(tree, pages, DOC_PAGE), what))
    if any(rule in PAGE_PARSE_RULES for _, rule, _ in problems) or not page["governs"]:
        return None
    return page["level"], page["governs"]


def documentation_place(aspects, rules, page_stated):
    """(id, level) of a document finding: the first rules entry that the document lint enforces, else the page."""
    for rule in sorted((item for item in rules if item[0] == DOC_ASPECT), key=lambda item: item[2]["line"]):
        if resolved_check(aspects, DOC_ASPECT, rule[2]) == "document lint":
            return rule_place(aspects, rule)
    return DOC_ASPECT, stated_level(aspects, DOC_ASPECT, {"level": page_stated})


def governed_documents(files, inside, governs):
    """(Markdown documents, documents without a reader): the files that a governs glob matches, not below inside."""
    areas = []
    for area in governs:
        while "//" in area:
            area = area.replace("//", "/")
        areas.append(split_dir(area.removeprefix("./").rstrip("/")))
    documents = []
    unread = []
    for path in files:
        suffix = extension(path).lower()
        if suffix not in DOC_SUFFIXES or path.startswith(inside):
            continue
        parts = split_dir(path)
        # A glob that names a directory governs the files below it.
        if any(glob_match(area, parts) or glob_match(area + ["**"], parts) for area in areas):
            (documents if suffix in MARKDOWN_SUFFIXES else unread).append(path)
    return documents, unread


def markdown_inline(line, comment):
    """(line with comments and code spans as spaces, code span texts, whether a comment stays open)."""
    out = list(line)
    spans = []
    index = 0
    while index < len(line):
        if comment:
            start = index
            end = line.find("-->", index)
            comment = end < 0
            index = len(line) if comment else end + 3
        else:
            found = MD_MARK.search(line, index)
            if found is None:
                break
            start, index = found.span()
            if found.group() == "<!--":
                comment = True
                # The closing mark may share the two hyphens of the opening one.
                index = start + 2
            else:
                size = index - start
                close = next((run for run in MD_TICKS.finditer(line, index) if len(run.group()) == size), None)
                # A run without a partner is text.
                if close is None:
                    continue
                spans.append(line[index:close.start()])
                index = close.end()
        out[start:index] = " " * (index - start)
    return "".join(out), spans, comment


def markdown_lines(text):
    """(number, blanked line, code span texts) of every line outside a fenced block."""
    fence = None
    comment = False
    for number, line in enumerate(page_lines(text), 1):
        if fence is not None:
            closing = PAGE_FENCE.fullmatch(line.rstrip(" \t"))
            if closing and closing.group(1)[0] == fence[0] and len(closing.group(1)) >= len(fence):
                fence = None
            continue
        if not comment:
            opening = PAGE_FENCE.match(line)
            if opening and not (opening.group(1)[0] == "`" and "`" in line[opening.end():]):
                fence = opening.group(1)
                continue
        blanked, spans, comment = markdown_inline(line, comment)
        yield number, blanked, spans


def link_destination(line, index):
    """(destination, index after it) of the destination that starts at index, or None."""
    if line.startswith("<", index):
        end = line.find(">", index + 1)
        return None if end < 0 else (line[index + 1:end], end + 1)
    depth = 0
    end = index
    while end < len(line) and line[end] not in " \t":
        if line[end] == "(":
            depth += 1
        elif line[end] == ")":
            if depth == 0:
                break
            depth -= 1
        end += 1
    return None if depth else (line[index:end], end)


def link_destinations(line):
    """The destinations, as written, of the links, images and reference definition of a blanked line."""
    starts = [(found.end(), MD_INLINE_END) for found in MD_INLINE.finditer(line)]
    reference = MD_REFERENCE.match(line)
    if reference:
        starts.append((reference.end(), MD_REFERENCE_END))
    for start, ending in starts:
        found = link_destination(line, start)
        if found and ending.match(line, found[1]):
            yield found[0]


def tree_names(tree):
    """(held names, directories, opaque names) of what git lists in the tree and the file system holds."""
    staged = census_git(tree, "ls-files", "-z", "-s")
    others = census_git(tree, "ls-files", "-z", "--others", "--exclude-standard")
    if staged.returncode != 0 or others.returncode != 0:
        raise PageInputError("cannot list files")
    listed = []
    for entry in staged.stdout.decode("utf-8", errors="surrogateescape").split("\0"):
        if entry:
            meta, path = entry.split("\t", 1)
            listed.append((path, meta.split(" ", 1)[0] in ("120000", "160000")))
    for path in others.stdout.decode("utf-8", errors="surrogateescape").split("\0"):
        if path:
            # A name that ends in / is a repository inside this one.
            name = path.rstrip("/")
            listed.append((name, name != path or os.path.islink(os.path.join(tree, name))))
    held = set()
    directories = set()
    opaque = set()
    for name, closed in listed:
        if not os.path.lexists(os.path.join(tree, name)):
            continue
        held.add(name)
        if closed:
            opaque.add(name)
        parts = name.split("/")
        directories.update("/".join(parts[:size]) for size in range(1, len(parts)))
    return held | directories, directories, opaque


def leaves_tree(path):
    return path == ".." or path.startswith("../")


def below_opaque(opaque, path):
    parts = path.split("/")
    return any("/".join(parts[:size]) in opaque for size in range(1, len(parts)))


def beyond_link(tree, path):
    """True when a directory of path is a symlink on disk; with a trailing / the last name is a directory too."""
    parts = path.split("/")
    return any(os.path.islink(os.path.join(tree, *parts[:size])) for size in range(1, len(parts)))


def git_ignores(tree, path):
    status = census_git(tree, "check-ignore", "-q", "--", path).returncode
    if status not in (0, 1):
        raise PageInputError("cannot tell whether git ignores a named path")
    return status == 0


def link_holds(names, directory, written):
    """True when a link destination of a document in directory gives no finding."""
    held, _, opaque = names
    if not written or written.startswith(("#", "//")) or URI_SCHEME.match(written):
        return True
    path = urllib.parse.unquote(re.split(r"[#?]", written, maxsplit=1)[0])
    if path.startswith("/"):
        directory, path = "", path.lstrip("/")
    target = posixpath.normpath(posixpath.join(directory, path))
    # Nothing outside the tree is looked up.
    if leaves_tree(target):
        return False
    return secret_path(target) or below_opaque(opaque, target) or target == "." or target in held


def path_holds(tree, names, directory, span):
    """True when a code span of a document in directory is no named path or gives no finding."""
    held, directories, opaque = names
    name = LINE_SUFFIX.sub("", span)
    if "/" not in name or name.startswith(("/", "~")) or not NAMED_PATH.fullmatch(name):
        return True
    first = name.split("/", 1)[0]
    if first not in (".", "..") and first not in directories and posixpath.join(directory, first) not in directories:
        return True
    candidates = dict.fromkeys(posixpath.normpath(posixpath.join(base, name)) for base in ("", directory))
    candidates = [path for path in candidates if not leaves_tree(path)]
    if not candidates or any(path == "." or path in held for path in candidates):
        return True
    if any(secret_path(path) or below_opaque(opaque, path) for path in candidates):
        return True
    slash = "/" if name.endswith("/") else ""
    # git check-ignore fails on a path that goes through a symlink.
    if any(beyond_link(tree, path + slash) for path in candidates):
        return True
    return any(git_ignores(tree, path + slash) for path in candidates)


def symbol_parts(span):
    """The names that a named symbol is made of; none when the code span is no named symbol."""
    if not NAMED_SYMBOL.fullmatch(span) or not SYMBOL_MARK.search(span):
        return []
    if span.endswith("()"):
        return SYMBOL_SPLIT.split(span[:-2])
    if "." in span and span.rsplit(".", 1)[1].lower() in FILE_SUFFIXES:
        return []
    return SYMBOL_SPLIT.split(span)


def remove_words(handle, chunk, wanted):
    """Removes from wanted the words of an open file whose first chunk is read."""
    decoder = codecs.getincrementaldecoder("utf-8")(errors="replace")
    keep = max(len(word) for word in wanted) + 1
    carry = ""
    while wanted:
        text = carry + decoder.decode(chunk, not chunk)
        words = WORD.findall(text)
        # A word at the end of a chunk can go on. A cut one stays longer than every wanted word.
        carry = words.pop()[-keep:] if chunk and words and WORD.match(text[-1]) else ""
        wanted.difference_update(words)
        if not chunk:
            return
        chunk = handle.read(CHUNK_BYTES)


def search_words(tree, files, wanted):
    """Removes from wanted every word of the text files; returns the files that cannot be read."""
    unsearched = []
    for path in files:
        if not wanted:
            break
        try:
            with open_ro(os.path.join(tree, path)) as handle:
                chunk = handle.read(CHUNK_BYTES)
                # A NUL marks a binary file.
                if b"\0" not in chunk:
                    remove_words(handle, chunk, wanted)
        except (OSError, RetroRefused):
            unsearched.append(path)
    return unsearched


def document_lint(tree, pages, files, aspects, rules, page):
    """(finding lines, not scanned lines, unread documents, unsearched files) of the governed documents."""
    page_stated, governs = page
    ident, level = documentation_place(aspects, rules, page_stated)
    inside = posixpath.normpath(pages) + "/"
    documents, unread_formats = governed_documents(files, inside, governs)
    not_scanned = ["not scanned: %s (no document reader): %s" % (page_shown(path), ident) for path in unread_formats]
    if not documents:
        return [], not_scanned, [], []
    names = tree_names(tree)
    found = []
    symbols = []
    unread = []
    for document in documents:
        data = read_source(tree, document)
        if data is None:
            unread.append(document)
            continue
        directory = posixpath.dirname(document)
        for number, line, spans in markdown_lines(data.decode("utf-8-sig", errors="replace")):
            for written in link_destinations(line):
                if not link_holds(names, directory, written):
                    found.append((document, number, 0, written))
            for span in spans:
                if not path_holds(tree, names, directory, span):
                    found.append((document, number, 1, span))
                parts = symbol_parts(span)
                if parts:
                    symbols.append((document, number, span, parts))

    held, directories, _ = names
    wanted = {part for _, _, _, parts in symbols for part in parts}
    wanted -= {posixpath.splitext(posixpath.basename(path))[0] for path in held - directories}
    wanted -= {posixpath.basename(path) for path in directories}
    # A document is no evidence for a symbol.
    sources = [path for path in files if extension(path).lower() not in DOC_SUFFIXES and not path.startswith(inside)]
    unsearched = search_words(tree, sources, wanted)
    found.extend((document, number, 2, span) for document, number, span, parts in symbols if wanted & set(parts))

    lines = []
    for document, number, kind, name in sorted(found):
        detail = "%s:%d: %s" % (page_shown(document), number, DOC_DETAILS[kind] % masked(name))
        lines.append(check_line(ident, DOC_ASPECT, level, detail))
    return lines, not_scanned, unread, unsearched


COMPARED = ("structure", "facts", "tool", "imports")


def compare(tree, census, held, rules, aspects, files):
    """The comparisons that a row can change, on held; files() gives the listed files of the tree."""
    structure, skipped = structure_lines(census, held, aspects)
    facts, uncompared = fact_lines(census, held, aspects)
    sets = layer_sets(held, aspects)
    tool, imports, not_scanned, unreadable, unresolved, decided = [], [], [], [], [], {}
    if triggered_stems(aspects, sets, rules):
        tool, decided = tool_lines(tree, files(), aspects, sets, rules, unreadable)
        if any(layers for _, _, _, layers in sets):
            imports, not_scanned, unresolved = import_scan(tree, files(), sets, census, decided, unreadable)
    return {
        "structure": structure, "facts": facts, "tool": tool, "imports": imports,
        "skipped": skipped + uncompared, "unreadable": unreadable, "unresolved": unresolved,
        "not_scanned": not_scanned, "decided": decided, "sets": sets,
    }


def union(passes, name):
    """The items of every compare result, so that an overlay cannot hide a part that could not be checked."""
    return list(dict.fromkeys(item for result in passes for item in result[name]))


def row_states(aspects, tree, pages, approved_names, task, project):
    """({aspect: [row to apply]}, [row finding]) of the row file of the task, both in point order."""
    applied, found = {}, []
    path = os.path.join(task, "execution", "aspect-decisions.md")
    if not proof_exists(path, "the row file"):
        return applied, found
    rows = row_parse(page_read(path, "the row file"), path)
    page_dir = os.path.join(tree, pages)
    # One directory as task and project is a project for the proof rule.
    same = bool(project) and os.path.isdir(project) and os.path.samefile(project, task)
    for point in sorted(rows):
        row = rows[point]
        aspect, ident = point.split("#")
        name = aspect + ".md"
        page_path = os.path.join(page_dir, name)
        page, entries, parses = {"approval": None, "level": None}, [], False
        if proof_exists(page_path, "the page"):
            what = "the page %s" % page_shown("%s/%s" % (pages, name))
            parsed = page_parse(page_read(page_path, what))
            if not any(rule in PAGE_PARSE_RULES for _, rule, _ in parsed[2]):
                page, entries, parses = parsed[0], parsed[1], True
        with_id = [entry for entry in entries if entry["id"] == ident]
        live = next((entry for entry in with_id if entry["superseded"] is None), None)
        own = answer_proof(task, task if same else "", page_dir, point)
        question = None
        if "question" in row:
            answer = answer_proof(task, project, page_dir, point, row["label"])
            if answer is not None and answer["question"] == row["question"]:
                question = row["question"]
        if question is None:
            field, value = row.get("field"), row.get("value")
            claim = {"question": row["question"], "label": row["label"]} if "question" in row else None
            # The page holds the choice already, or an earlier run of record wrote it.
            if live and row_holds(live, row.get("rule"), field, value):
                continue
            if row_written(live, aspect, claim, field, value) and (own is None or own["question"] == claim["question"]):
                continue
            level, needs = row_needs_owner(aspects, aspect, ident, page, live, row, own)
            if needs:
                point_id = "%s#%s" % (masked(aspect), masked(ident))
                detail = "execution/aspect-decisions.md: needs an owner answer and has none"
                found.append(check_line(point_id, aspect, level, detail))
                continue
        # record refuses a point whose entries are all superseded.
        if parses and name in approved_names and not (with_id and live is None):
            item = {"ident": ident, "row": row, "live": live, "level": page["level"], "question": question}
            applied.setdefault(aspect, []).append(item)
    return applied, found


def overlaid(held, aspect, items):
    """A copy of held with the rows of one aspect applied as record writes them."""
    held = {field: list(holders) for field, holders in held.items()}
    for item in items:
        row, live = item["row"], item["live"]
        old = live or {}
        entry = {
            "id": item["ident"],
            "state": "decided" if live is None or live["section"] == "decision-points" or live["state"] else None,
            "level": old.get("level"),
            "section": old.get("section", "decision-points"),
            "field": row.get("field") or old.get("field"),
            "value": row["value"] if "field" in row else old.get("value"),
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


def finding_key(line):
    """What makes two comparison findings the same one. Not the id of a structure finding: a row that adds an entry
    can change the preferred holder."""
    return (line.ident if line.detail.startswith("recorded fact differs: ") else line.aspect, line.detail)


def finding_keys(result):
    return {finding_key(line) for kind in COMPARED for line in result[kind]}


def cover_lines(applied, held, plain, run):
    """The lines of each compared kind: those of plain, as pending when the rows cover them, then as blocked what
    only the applied rows break. run(held) compares changed entries."""
    if not applied:
        return {kind: plain[kind] for kind in COMPARED}
    proven, with_proof, with_all, singles = {}, {}, {}, {}
    everything = held
    for aspect, items in applied.items():
        proven[aspect] = [item for item in items if item["question"]]
        if proven[aspect]:
            with_proof[aspect] = finding_keys(run(overlaid(held, aspect, proven[aspect])))
        with_all[aspect] = finding_keys(run(overlaid(held, aspect, items)))
        everything = overlaid(everything, aspect, items)
    # The closing check after record sees every applied row.
    full = run(everything)
    before, after = finding_keys(plain), finding_keys(full)

    def single(aspect, index):
        if (aspect, index) not in singles:
            singles[aspect, index] = finding_keys(run(overlaid(held, aspect, [proven[aspect][index]])))
        return singles[aspect, index]

    direction = {
        "%s#%s" % (masked(stem), masked(entry["id"]))
        for holders in held.values() for stem, _, entry in holders if entry["section"] == "direction"
    }
    kinds = {}
    for kind in COMPARED:
        lines = []
        for line in plain[kind]:
            key, aspect = finding_key(line), line.aspect
            question = None
            if key not in after and aspect in with_proof and key not in with_proof[aspect]:
                items = proven[aspect]
                removing = (item for index, item in enumerate(items) if key not in single(aspect, index))
                question = next(removing, items[0])["question"]
            elif (
                key in after or aspect not in with_all or key in with_all[aspect]
                or line.level != "decide-and-report" or line.ident in direction
            ):
                lines.append(line)
                continue
            lines.append(check_line(line.ident, aspect, line.level, line.detail, "pending", question))
        kinds[kind] = lines + [line for line in full[kind] if finding_key(line) not in before]
    return kinds


def append_record(task, day, findings):
    """Appends one JSON line per finding to the findings record of the task; False when that fails."""
    records = []
    for line in findings:
        obj = {"date": day, "task": os.path.basename(task), "id": line.ident, "result": line.result}
        if line.question:
            obj["question"] = line.question
        records.append(json.dumps(obj) + "\n")
    data = "".join(records).encode("utf-8")
    try:
        os.makedirs(os.path.join(task, "execution"), exist_ok=True)
        path = os.path.join(task, "execution", "direction-findings.jsonl")
        # O_NONBLOCK: a FIFO at the path must not make the open wait for a reader.
        handle = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o666)
        try:
            if not stat.S_ISREG(os.fstat(handle).st_mode):
                return False
            while data:
                data = data[os.write(handle, data):]
        finally:
            os.close(handle)
    except OSError:
        return False
    return True


def main(tree, pages, base, approved_text, base_text, task, day, project, pending):
    document = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    aspects = {aspect["id"]: aspect for aspect in document["aspects"]}
    census = read_census()
    directory = os.path.join(tree, pages)
    # A linked pages directory must not lead a read out of the tree.
    real = os.path.realpath(directory)
    if os.path.commonpath([tree, real]) != tree or secret_path(os.path.relpath(real, tree)):
        raise PageInputError("the pages directory is outside the tree or is a secret path")
    if os.path.lexists(directory) and not os.path.isdir(directory):
        raise PageInputError("the pages directory is not a directory")
    approved_names = [name for name in approved_text.split("\n") if name]
    base_names = [name for name in base_text.split("\n") if name]

    def base_page(name):
        return git_run(tree, "show", "%s:./%s/%s" % (base, pages, name)).encode("utf-8")

    lines = lint_lines(tree, pages, base_names, base_page, aspects)
    lines.extend(removal_lines(pages, approved_names, base_names, base_page, aspects))
    held, rules = field_holders(tree, pages, approved_names)
    scanned, passes = [], []

    def files():
        # One scan, and only when a comparison or the document lint reads files.
        if not scanned:
            scanned.append(scan_files(tree))
        return scanned[0]

    def run(entries):
        passes.append(compare(tree, census, entries, rules, aspects, files))
        return passes[-1]

    plain = run(held)
    applied, row_findings = row_states(aspects, tree, pages, approved_names, task, project) if pending else ({}, [])
    kinds = cover_lines(applied, held, plain, run)
    lines.extend(kinds["structure"])
    lines.extend(kinds["facts"])
    lines.extend(enforcer_lines(pages, aspects, rules))
    lines.extend(kinds["tool"])
    lines.extend(kinds["imports"])
    unscanned, unread, unsearched = [], [], []
    documentation = documentation_page(tree, pages, approved_names)
    if documentation:
        findings, unscanned, unread, unsearched = document_lint(tree, pages, files(), aspects, rules, documentation)
        lines.extend(findings)
    lines.extend(row_findings)
    skipped, unreadable = union(passes, "skipped"), union(passes, "unreadable")
    unresolved, not_scanned = union(passes, "unresolved"), union(passes, "not_scanned") + unscanned

    for field, path in skipped:
        message = "harness-direction: check: unreadable manifest, %s not compared: %s\n"
        sys.stderr.write(message % (field, page_shown(path)))
    for path in unresolved:
        message = "harness-direction: check: unreadable manifest, workspace imports not resolved: %s\n"
        sys.stderr.write(message % page_shown(path))
    for path in sorted(set(unreadable)):
        sys.stderr.write("harness-direction: check: cannot read imports: %s\n" % page_shown(path))
    for path in unread:
        sys.stderr.write("harness-direction: check: cannot read document: %s\n" % page_shown(path))
    for path in unsearched:
        sys.stderr.write("harness-direction: check: cannot search symbols: %s\n" % page_shown(path))
    # One write at the end: a refusal leaves stdout empty. Bytes, because of the C locale.
    output = list(dict.fromkeys(lines + not_scanned + report_lines(aspects, plain["sets"], rules, plain["decided"])))
    if output:
        sys.stdout.buffer.write("".join(line + "\n" for line in output).encode("utf-8", "surrogateescape"))
        sys.stdout.buffer.flush()
    findings = [line for line in output if isinstance(line, Finding)]
    recorded = not (task and findings) or append_record(task, day, findings)
    if not recorded:
        sys.stderr.write("harness-direction: check: cannot append to the findings record\n")
    if skipped or unreadable or unresolved or unread or unsearched or not recorded:
        return 2
    return 1 if any(line.result == "blocked" for line in findings) else 0


# Python exits 1 on a traceback, which would read as findings.
try:
    sys.exit(main(*sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: check: %s\n" % exc)
    sys.exit(2)
except RowRefused as exc:
    sys.stderr.write("harness-direction: check: %s\n" % exc)
    sys.exit(1)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: check: cannot read an input or write the result\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: check: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  rc=0
  retro_py "$(direction_census_files_py)"$'\n'"$(direction_page_py)"$'\n'"$(direction_page_lint_py)"$'\n'"$(direction_context_py)"$'\n'"$(direction_aspects_py)"$'\n'"$(direction_page_rows_py)"$'\n'"$py" \
    "$tree" "$pages" "$base" "$approved" "$base_names" "$task_path" "$day" "$project" "$pending" \
    <<<"$aspects" 3<<<"$census" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: check: the check failed with status $rc" >&2
  return 2
}
