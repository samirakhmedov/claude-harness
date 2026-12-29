# shellcheck shell=bash
# Check module of harness-direction: the page lint on every page, the report of removed pages and the structure
# diff of the census against the approved pages. Writes no file and calls no network or model. Sourced by
# bin/harness-direction; never executed. Sourcing only defines direction_check. Bash 3.2 compatible, Python 3.11
# standard library only.
#
# Usage: harness-direction check --tree DIR [--task-dir DIR [--pending] | --project-dir DIR]
#   --pending is not built yet: it exits 2 before anything is read.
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
#
# Output: one stdout line per finding, lint findings first (by page and line), then removals (by name), then
# structure findings (by field and name). A clean run prints nothing. Errors go to stderr.
#   blocked <id> aspect=<aspect-id> level=<level>: <detail>
# <id> is the lint rule name (page_parse and page_lint), the page stem for a removal, else <aspect-id>#<entry-id>.
#
# Exit codes: 0 clean, 1 findings or DEFERRED refusal, 2 usage or missing input (also a field that could not be
# compared, after the other findings).
# Environment, read only: HARNESS_DIRECTION_SELF_ROOT (plugin root, required). HARNESS_DIRECTION_DATA_ROOT is read
# by the aspects loader, HARNESS_BOARD_DIR by the project lookup and HARNESS_MAIN_BRANCH by the base lookup.
# Contract: lib/portable.sh is sourced first; the caller provides HARNESS_DIRECTION_SELF_ROOT, h_have and the lookup
# functions of bin/harness-direction. Python runs through retro_py and reads base pages with git_run, both from
# lib/retro-common.sh.

# direction_check check <args...>: see the header. A plain call, so errexit is on in this body.
direction_check() {
  local orig tree="" task="" project_arg="" pending="" project="" pages="" scan="" rest="" line="" approved=""
  local repo="" base="" base_names="" aspects="" census="" py="" rc=0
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
  if [ -n "$pending" ]; then
    echo "harness-direction: check: --pending is not built yet" >&2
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
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-page.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-aspects.sh" || return 2
  aspects="$(direction_aspects_load "$tree")" || return 2
  if [ -n "$approved" ]; then
    h_have git || direction_tool_absent git "${orig[@]}"
    # shellcheck source=/dev/null
    . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-census.sh" || return 2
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

  IFS= read -r -d '' py <<'PYEOF' || true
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


def masked(text):
    return "<masked>" if page_has_secret(text) else short(text)


def check_line(ident, stem, level, detail):
    return "blocked %s aspect=%s level=%s: %s" % (ident, masked(stem), level, detail)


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
    """{field: [(stem, page level, entry)]} of the live, non-open entries of the approved pages that parse."""
    held = {}
    for name in sorted(approved_names, key=lambda item: item[:-len(".md")]):
        data = page_read(os.path.join(tree, pages, name), "the page %s" % page_shown("%s/%s" % (pages, name)))
        page, entries, problems, _ = page_parse(data)
        if any(rule in PAGE_PARSE_RULES for _, rule, _ in problems):
            continue
        for entry in entries:
            if entry["field"] is not None and entry["superseded"] is None and entry["state"] != "open":
                held.setdefault(entry["field"], []).append((name[:-len(".md")], page["level"], entry))
    return held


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
        first = (item for item in holders if item[0] == CHECK_ASPECT and item[2]["id"] == preferred)
        stem, page_stated, entry = next(first, holders[0])
        level = effective_level(
            aspects.get(stem, {"level": "unknown"}), {},
            entry["level"] if entry["level"] in PAGE_LEVELS else None,
            page_stated if page_stated in PAGE_LEVELS else None,
        )
        ident = "%s#%s" % (masked(stem), masked(entry["id"]))
        approved = [value for _, _, holder in holders for value in holder["value"]]
        differences = platform_differences if field == "platform_targets" else name_differences
        lines.extend(check_line(ident, stem, level, detail) for detail in differences(label, items, approved))
    return lines, skipped


def main(tree, pages, base, approved_text, base_text):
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
    structure, skipped = structure_lines(census, field_holders(tree, pages, approved_names), aspects)
    lines.extend(structure)

    for field, path in skipped:
        message = "harness-direction: check: unreadable manifest, %s not compared: %s\n"
        sys.stderr.write(message % (field, page_shown(path)))
    # One write at the end: a refusal leaves stdout empty. Bytes, because of the C locale.
    if lines:
        sys.stdout.buffer.write("".join(line + "\n" for line in lines).encode("utf-8", "surrogateescape"))
        sys.stdout.buffer.flush()
    if skipped:
        return 2
    return 1 if lines else 0


# Python exits 1 on a traceback, which would read as findings.
try:
    sys.exit(main(*sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: check: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: check: cannot read an input or write the result\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: check: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  rc=0
  retro_py "$(direction_page_py)"$'\n'"$(direction_page_lint_py)"$'\n'"$(direction_aspects_py)"$'\n'"$py" \
    "$tree" "$pages" "$base" "$approved" "$base_names" <<<"$aspects" 3<<<"$census" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: check: the check failed with status $rc" >&2
  return 2
}
