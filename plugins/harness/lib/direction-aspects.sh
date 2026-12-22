# shellcheck shell=bash
# Aspects module of harness-direction: loads, validates and merges the aspect data of the core and of the
# detected packs, and resolves the level of a decision point. Writes no file and calls no network or model.
# Sourced by bin/harness-direction and by other direction modules; never executed. Bash 3.2 compatible,
# Python 3.11 standard library only.
#
# Usage: harness-direction aspects
#   Prints the merged document {"schema": 1, "aspects": [...]} for the git checkout that holds the current
#   directory, else for the current directory. Each aspect keeps its data keys plus source (core or the pack
#   name): core aspects in file order, then pack aspects by pack name and file order.
#
# Data root: ${HARNESS_DIRECTION_DATA_ROOT:-$HARNESS_DIRECTION_SELF_ROOT}. Below it: aspects/core.json
# (required), packs/<name>/pack.json and packs/<name>/aspects.json (optional per pack). Only the packs that
# cap_run_packs detects are read; a detected pack without aspects.json adds nothing.
# HARNESS_DIRECTION_DATA_ROOT is a test hook. It is read from the environment only, never from a project file,
# because the detect commands of the packs below that root are executed.
#
# Data format (JSON, one object per file, schema is the integer 1; any other key is a finding):
#   core file   schema, aspects (list)
#   pack file   schema, aspects (optional list), additions (optional list)
#   aspect      id ([a-z][a-z0-9-]*), title, level, decision_points (non-empty list), page_template,
#               checks (non-empty list), page_size_limit (integer above 0)
#   point       id (unique in its aspect, additions included), title, level (optional)
#   check       check, enforcer (text, or null when none exists yet), tool (optional object, not checked)
#   addition    aspect (id of a loaded aspect), decision_points, checks (at least one of the two non-empty)
# Aspect ids are unique over the core and all detected packs. The core file holds exactly these twelve:
#   product-and-scope, architecture-and-stack, data, interfaces-and-contracts, design-and-user-experience,
#   quality-and-testing, security-and-privacy, build-release-and-operations, performance-and-resources,
#   dependencies-and-tools, documentation, code-style
#
# Levels are ask and decide-and-report. The effective level of a point is the first non-empty of: the owner's
# setting for the point, the owner's setting for the aspect, the point's level in the data, the aspect's level
# in the data.
#
# Functions:
#   direction_aspects aspects
#       the subcommand; rejects further arguments through direction_bad_usage.
#   direction_aspects_load <tree>
#       the one loader for other modules; prints the merged document and returns 0, 1 or 2.
#   direction_aspects_py
#       prints the Python text that defines effective_level(aspect, point, owner_point, owner_aspect), for a
#       module to put before its own program. It accepts {} as the point for a page entry that the data does
#       not name.
#   direction_aspects_level <aspect> <point> <owner point level or ""> <owner aspect level or "">
#       merged document on stdin; prints the effective level; returns 2 for an unknown aspect, point or level.
# A module reads the merged document from stdin or from a file, never as one argument.
#
# Exit codes: 0 clean, 1 findings (one line each on stderr, nothing on stdout), 2 usage or missing or
# unreadable input.
# Contract: lib/portable.sh is sourced first; the caller provides direction_bad_usage, direction_has_git (both
# used by direction_aspects only), h_have and HARNESS_DIRECTION_SELF_ROOT. Python runs through retro_py and
# data files are opened with open_ro, both from lib/retro-common.sh.

direction_aspects_py() {
  cat <<'PYEOF'
def effective_level(aspect, point, owner_point, owner_aspect):
    return owner_point or owner_aspect or point.get("level") or aspect["level"]
PYEOF
}

direction_aspects() {
  if [ $# -ne 1 ]; then
    direction_bad_usage "aspects: takes no arguments"
  fi
  local cwd tree
  cwd="$(pwd -P)" || {
    echo "harness-direction: aspects: cannot read the current directory" >&2
    return 2
  }
  tree="$(direction_has_git "$cwd")" || tree="$cwd"
  direction_aspects_load "$tree"
}

# Other modules call this inside `||`, where `set -e` is off, so every command is checked here.
direction_aspects_load() {
  if [ $# -ne 1 ] || [ ! -d "$1" ]; then
    echo "harness-direction: aspects: load: expected a tree directory" >&2
    return 2
  fi
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/capabilities.sh" || return 2
  local root detected py="" rc=0
  root="${HARNESS_DIRECTION_DATA_ROOT:-$HARNESS_DIRECTION_SELF_ROOT}"
  detected="$(cap_run_packs "$root" "$1")" || {
    echo "harness-direction: aspects: pack detection failed" >&2
    return 2
  }
  IFS= read -r -d '' py <<'PYEOF' || true
LIMIT = 1048576
LEVELS = ("ask", "decide-and-report")
ID_PATTERN = r"[a-z][a-z0-9-]*"
CORE_IDS = (
    "product-and-scope",
    "architecture-and-stack",
    "data",
    "interfaces-and-contracts",
    "design-and-user-experience",
    "quality-and-testing",
    "security-and-privacy",
    "build-release-and-operations",
    "performance-and-resources",
    "dependencies-and-tools",
    "documentation",
    "code-style",
)
CORE_KEYS = ("schema", "aspects")
PACK_KEYS = ("schema", "aspects", "additions")
ASPECT_KEYS = ("id", "title", "level", "decision_points", "page_template", "checks", "page_size_limit")
POINT_KEYS = ("id", "title", "level")
CHECK_KEYS = ("check", "enforcer", "tool")
ADDITION_KEYS = ("aspect", "decision_points", "checks")

findings = []


class InputError(Exception):
    pass


def reject_constant(name):
    raise ValueError(name)


def load(root, rel):
    shown = short(rel)
    try:
        with open_ro(os.path.join(root, rel)) as fh:
            data = fh.read(LIMIT + 1)
    except OSError as exc:
        raise InputError("cannot read %s: %s" % (shown, exc.strerror))
    except RetroRefused:
        raise InputError("cannot read %s: not a regular file or a secret path" % shown)
    if len(data) > LIMIT:
        raise InputError("%s: longer than %d bytes" % (shown, LIMIT))
    try:
        doc = json.loads(data.decode("utf-8"), parse_constant=reject_constant)
    except (ValueError, RecursionError):
        raise InputError("%s: not UTF-8 JSON" % shown)
    if not isinstance(doc, dict):
        raise InputError("%s: not one JSON object" % shown)
    if type(doc.get("schema")) is not int or doc["schema"] != 1:
        raise InputError("%s: schema is not 1" % shown)
    return doc


def present(path, rel):
    try:
        os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        return False
    except OSError as exc:
        raise InputError("cannot read %s: %s" % (short(rel), exc.strerror))
    return True


def load_packs(root, detected):
    try:
        names = sorted(os.listdir(os.path.join(root, "packs")))
    except FileNotFoundError:
        return []
    except OSError as exc:
        raise InputError("cannot list packs: %s" % exc.strerror)
    packs = []
    for name in names:
        rel = "packs/%s/aspects.json" % name
        if not present(os.path.join(root, rel), rel):
            continue
        if name not in detected:
            raise InputError("%s: the pack has no valid pack.json" % short(rel))
        if detected[name]["detected"]:
            packs.append((name, load(root, rel)))
    return packs


def finding(label, cause):
    findings.append("harness-direction: aspects: %s: %s" % (label, cause))


def valid_id(value):
    return isinstance(value, str) and re.fullmatch(ID_PATTERN, value) is not None


def filled(value):
    return isinstance(value, str) and value != ""


def unknown_keys(label, where, obj, allowed):
    for key in obj:
        if key not in allowed:
            finding(label, "%sunknown key: %s" % (where, short(key)))


def check_point(label, where, point):
    if not isinstance(point, dict):
        finding(label, "%s: not an object" % where)
        return
    unknown_keys(label, where + ": ", point, POINT_KEYS)
    if not valid_id(point.get("id")):
        finding(label, "%s: id missing or invalid" % where)
    if not filled(point.get("title")):
        finding(label, "%s: title must be a non-empty string" % where)
    if "level" in point and point["level"] not in LEVELS:
        finding(label, "%s: level must be ask or decide-and-report" % where)


def check_check(label, where, item):
    if not isinstance(item, dict):
        finding(label, "%s: not an object" % where)
        return
    unknown_keys(label, where + ": ", item, CHECK_KEYS)
    if not filled(item.get("check")):
        finding(label, "%s: check must be a non-empty string" % where)
    if "enforcer" not in item:
        finding(label, "%s: enforcer is missing" % where)
    elif item["enforcer"] is not None and not filled(item["enforcer"]):
        finding(label, "%s: enforcer must be a non-empty string or null" % where)
    if "tool" in item and not isinstance(item["tool"], dict):
        finding(label, "%s: tool must be an object" % where)


LISTS = (("decision_points", check_point), ("checks", check_check))


def check_aspect(label, aspect):
    unknown_keys(label, "", aspect, ASPECT_KEYS)
    if not valid_id(aspect.get("id")):
        finding(label, "id missing or invalid")
    for key in ("title", "page_template"):
        if not filled(aspect.get(key)):
            finding(label, "%s must be a non-empty string" % key)
    if aspect.get("level") not in LEVELS:
        finding(label, "level must be ask or decide-and-report")
    for key, check in LISTS:
        value = aspect.get(key)
        if not isinstance(value, list) or not value:
            finding(label, "%s must be a non-empty list" % key)
            continue
        for index, item in enumerate(value):
            check(label, "%s[%d]" % (key, index), item)
    limit = aspect.get("page_size_limit")
    if type(limit) is not int or limit <= 0:
        finding(label, "page_size_limit must be an integer above 0")


def file_list(source, doc, key):
    value = doc.get(key, [])
    if not isinstance(value, list):
        finding(short(source), "%s must be a list" % key)
        return []
    return value


def add_aspects(source, items, merged, by_id):
    for index, aspect in enumerate(items):
        where = "%s[%d]" % (short(source), index)
        if not isinstance(aspect, dict):
            finding(where, "aspect is not an object")
            continue
        # The type is checked before the pattern: a list or number as id is a finding, not a crash.
        ident = aspect.get("id")
        usable = valid_id(ident)
        label = short(ident) if usable else where
        check_aspect(label, aspect)
        if usable and ident in by_id:
            finding(label, "duplicate aspect id")
            continue
        entry = dict(aspect)
        entry["source"] = source
        merged.append(entry)
        if usable:
            by_id[ident] = entry


def apply_addition(source, index, addition, by_id):
    where = "%s[%d]" % (short(source), index)
    if not isinstance(addition, dict):
        finding(where, "addition is not an object")
        return
    name = addition.get("aspect")
    label = short(name) if filled(name) else where
    unknown_keys(label, "addition: ", addition, ADDITION_KEYS)
    target = by_id.get(name) if isinstance(name, str) else None
    if target is None:
        finding(label, "addition names no loaded aspect")
    filled_lists = 0
    for key, check in LISTS:
        if key not in addition:
            continue
        value = addition[key]
        if not isinstance(value, list):
            finding(label, "addition %s must be a list" % key)
            continue
        for position, item in enumerate(value):
            check(label, "addition %s[%d]" % (key, position), item)
        if not value:
            continue
        filled_lists += 1
        if target is None:
            continue
        current = target.get(key)
        if not isinstance(current, list):
            finding(label, "cannot add %s: the aspect has no %s list" % (key, key))
            continue
        target[key] = current + value
    if not filled_lists:
        finding(label, "addition has neither decision_points nor checks")


def check_point_ids(aspect):
    points = aspect.get("decision_points")
    if not isinstance(points, list):
        return
    seen = set()
    for point in points:
        ident = point.get("id") if isinstance(point, dict) else None
        if not valid_id(ident):
            continue
        if ident in seen:
            label = short(aspect.get("id")) if valid_id(aspect.get("id")) else short(aspect["source"])
            finding(label, "duplicate decision point id: %s" % short(ident))
        seen.add(ident)


def main(root, detected):
    core = load(root, "aspects/core.json")
    packs = load_packs(root, detected)

    merged = []
    by_id = {}
    unknown_keys("core", "", core, CORE_KEYS)
    if "aspects" not in core:
        finding("core", "aspects must be a list")
    add_aspects("core", file_list("core", core, "aspects"), merged, by_id)
    core_ids = [entry["id"] for entry in merged if valid_id(entry.get("id"))]
    additions = []
    for name, doc in packs:
        unknown_keys(short(name), "", doc, PACK_KEYS)
        add_aspects(name, file_list(name, doc, "aspects"), merged, by_id)
        additions.extend((name, index, item) for index, item in enumerate(file_list(name, doc, "additions")))
    for name, index, addition in additions:
        apply_addition(name, index, addition, by_id)
    for entry in merged:
        check_point_ids(entry)
    for ident in CORE_IDS:
        if ident not in core_ids:
            finding(ident, "core aspect missing")
    for ident in core_ids:
        if ident not in CORE_IDS:
            finding(short(ident), "not a core aspect")

    if findings:
        for line in findings:
            sys.stderr.write(line + "\n")
        return 1
    sys.stdout.write(json.dumps({"schema": 1, "aspects": merged}, indent=2, allow_nan=False) + "\n")
    sys.stdout.flush()
    return 0


# Python exits 1 on a traceback, which would read as findings.
try:
    sys.exit(main(sys.argv[1], json.loads(sys.argv[2])))
except SystemExit:
    raise
except InputError as exc:
    sys.stderr.write("harness-direction: aspects: %s\n" % short(exc))
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: aspects: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$py" "$root" "$detected" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: aspects: the loader failed with status $rc" >&2
  return 2
}

direction_aspects_level() {
  if [ $# -ne 4 ]; then
    echo "harness-direction: aspects: level: expected <aspect> <point> <owner point level> <owner aspect level>" >&2
    return 2
  fi
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  local py="" rc=0
  IFS= read -r -d '' py <<'PYEOF' || true
LEVELS = ("ask", "decide-and-report")


def refuse(cause):
    sys.stderr.write("harness-direction: aspects: %s\n" % cause)
    sys.exit(2)


def by_ident(items, ident, kind):
    for item in items:
        if item["id"] == ident:
            return item
    refuse("unknown %s: %s" % (kind, short(ident)))


def main(aspect_id, point_id, owner_point, owner_aspect):
    for value in (owner_point, owner_aspect):
        if value and value not in LEVELS:
            refuse("unknown owner level: %s" % short(value))
    doc = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    aspect = by_ident(doc["aspects"], aspect_id, "aspect")
    point = by_ident(aspect["decision_points"], point_id, "decision point")
    level = effective_level(aspect, point, owner_point, owner_aspect)
    if level not in LEVELS:
        refuse("unknown level in the data: %s" % short(level))
    print(level)


try:
    main(*sys.argv[1:])
except SystemExit:
    raise
except BaseException:
    refuse("cannot read the merged document on stdin")
PYEOF
  retro_py "$(direction_aspects_py)"$'\n'"$py" "$@" || rc=$?
  case "$rc" in
    0 | 2) return "$rc" ;;
  esac
  echo "harness-direction: aspects: the level lookup failed with status $rc" >&2
  return 2
}
