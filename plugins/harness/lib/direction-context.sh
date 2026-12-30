# shellcheck shell=bash
# Context module of harness-direction: the proof rule of an owner answer, the selection of the pages that govern
# paths and the citation check of cards and plan parts. Writes no file and calls no network or model. Sourced by
# bin/harness-direction and by other direction modules; never executed. Sourcing only defines functions. Bash 3.2
# compatible, Python 3.11 standard library only.
#
# Functions:
#   direction_context_py
#       prints the shared Python for a module to put before its own program, after retro_common_py and
#       direction_page_py. It defines answer_proof(task_dir, project_dir, pages_dir, point, claim="", held=None),
#       which returns {"question": <id>, "label": <label>} or None and raises PageInputError on refused or unreadable
#       input, and ProofUnbound when held is given and the chosen option does not state it. For the selection it defines select_rule(plugin root), which returns (areas_overlap, norm_area) as
#       loaded from bin/harness-project, and select_pages(tree, approved, paths, overlap, norm), which returns
#       [(page path, page bytes, entries)] of the approved pages that govern one of the paths. Both raise
#       PageInputError.
#   direction_context_proof <task dir> <project dir> <pages dir> <aspect-id>#<entry-id> [<claimed label>]
#       <task dir> or <project dir> may be empty, not both. <pages dir> holds the page files of the task's tree and
#       need not exist. An empty or absent fifth argument means no claim.
#       stdout on a proof: one JSON line with the keys label and question. Not proved: no output at all.
#   direction_context <original arguments>
#       the module entry; serves context and cite-check. Any other subcommand returns 1 and writes nothing.
#   direction_context_resolve <original arguments>
#       reads the arguments of context or cite-check and resolves them into the caller's locals tree, project,
#       pages, approved, task_dir and open_points and the caller's array operands. Returns 0 or 2; it exits 1 with
#       the DEFERRED line when jq is needed and absent. Needs the lookup functions of bin/harness-direction.
#   direction_context_select context --tree DIR (--task-dir DIR | --project-dir DIR) <path>...
#       prints the approved pages whose governs overlap a path (the path ** selects every approved page), without
#       superseded entries; an open point with proof reads "- answered: <label> (question <id>)". Draft pages are
#       not read. Needs the lookup functions of bin/harness-direction.
#   direction_context_cite cite-check --tree DIR (--task-dir DIR | --project-dir DIR) [--open-points] <file>...
#       checks the <aspect-id>#<entry-id> citations of plan parts and of decomposition files (a name ending in
#       .json); files resolve against the current directory. A plan part is checked on the paths of its
#       "## Files touched" list, each card on its areas. --open-points also reports the cited open ask points of
#       cards. Findings are sorted stdout lines, <subject> being the card id or the file argument:
#         cite <subject> <aspect-id>: no live entry of this governing page is cited
#         cite <subject> <aspect-id>#<entry-id>: cited entry does not exist
#         cite <subject> <aspect-id>#<entry-id>: cited entry is superseded
#         open-point <subject> <aspect-id>#<entry-id>: open ask point with no open decision in deps and no archived question
#       Needs the lookup functions of bin/harness-direction.
#
# Exit codes of direction_context_proof: 0 proved, 1 not proved, 2 usage or refused or unreadable input.
# Exit codes of context: 0 printed or nothing selected, 1 jq needed and absent (DEFERRED line), 2 usage, refused or
# unreadable input, or an approved page that does not parse.
# Exit codes of cite-check: 0 clean and silent, 1 findings on stdout or jq needed and absent (DEFERRED line),
# 2 usage, refused or unreadable input, with empty stdout.
# Exit code of direction_context for any other subcommand: 1.
# A refusal of this module is one stderr line "harness-direction: context: <fixed message>"; the lookup functions
# report their own.
# Environment: HARNESS_DIRECTION_SELF_ROOT (plugin root, required).
# Contract: lib/portable.sh is sourced first; the caller provides HARNESS_DIRECTION_SELF_ROOT. Python runs
# through retro_py and page and archive files are read with page_read.
#
# The rule:
#   - A proof is a block "## <question id> (archived <date>)" of <dir>/inbox/archive.md, as harness-inbox apply
#     and archive write it. research/answers.md, inbox/answers.md and a worker's row are not proof.
#   - The block names the point when its "Question:" line starts with "<aspect-id>#<entry-id>:".
#   - The last naming block of the task archive decides; only without one, the last naming block of the project
#     archive. The deciding block is final, also when it proves nothing.
#   - A project block counts only while <pages dir>/<aspect-id>.md holds the point as open and not superseded.
#     One directory given as task and project is a project.
#   - The answer begins with an option label of the question. The longest such label counts and must be followed
#     by the end of the answer or by a character that is not a letter or digit. Comparison is exact.
#   - A caller that passes held, the field and value that the entry will hold, gets the proof only when the "facts:"
#     line of the option with that label starts with "value: <field> <one line of JSON>", followed by its end or by
#     ";", and that field and value are the held ones (row_canonical). Else ProofUnbound, never a proof.

direction_context_py() {
  cat <<'PYEOF'
import ast

PROOF_HEADING = re.compile(r"##[ \t]+(\S.*?)[ \t]*")
PROOF_ARCHIVED = re.compile(r"([A-Za-z0-9][A-Za-z0-9._-]*-Q[0-9]+) \(archived [0-9]{4}-[0-9]{2}-[0-9]{2}\)")
PROOF_OPTIONS = re.compile(r"Options:[ \t]*")
PROOF_LABEL = re.compile(r"- label:(.*)")
PROOF_FACTS = re.compile(r"[ \t]+facts:(.*)")
PROOF_VALUE = re.compile(r"value: ([a-z_]+) ")


class ProofUnbound(Exception):
    """A label proof whose chosen option does not state the value that the entry will hold."""


def proof_exists(path, what):
    """False only when nothing is at the path."""
    try:
        os.lstat(path)
    except FileNotFoundError:
        return False
    except OSError:
        raise PageInputError("cannot read %s" % what)
    return True


def proof_blocks(lines):
    """Returns [(question id, body lines)] for the archived blocks, in file order."""
    blocks = []
    body = None
    for line in lines:
        heading = PROOF_HEADING.fullmatch(line)
        if heading:
            archived = PROOF_ARCHIVED.fullmatch(heading.group(1))
            body = [] if archived else None
            if archived:
                blocks.append((archived.group(1), body))
        elif body is not None:
            body.append(line)
    return blocks


def proof_value(text):
    """(field, value) that the facts text of an option states, else None."""
    match = PROOF_VALUE.match(text)
    if not match or (match.group(1) != "layers" and match.group(1) not in PAGE_CENSUS_FIELDS):
        return None
    rest = text[match.end():]
    try:
        end = json.JSONDecoder().raw_decode(rest)[1]
    except (ValueError, RecursionError):
        return None
    ok, value = page_decode(rest[:end])
    if rest[end:end + 1] not in ("", ";") or not ok or not page_value_ok(match.group(1), value):
        return None
    return match.group(1), value


def proof_named(body, point):
    """Returns (option labels, answer, stated value or None per label) when the block names the point, else None."""
    try:
        start = body.index("### Question")
        end = body.index("### Answer", start + 1)
    except ValueError:
        return None
    question = body[start + 1:end]
    asked = [line[len("Question:"):].strip() for line in question if line.startswith("Question:")]
    if not asked or not asked[0].startswith(point + ":"):
        return None
    labels, stated = [], []
    options = labelled = False
    for line in question:
        if PROOF_OPTIONS.fullmatch(line):
            options = True
            continue
        match = PROOF_LABEL.fullmatch(line)
        if options and match:
            labelled = bool(match.group(1).strip())
            if labelled:
                labels.append(match.group(1).strip())
                stated.append(None)
            continue
        facts = PROOF_FACTS.fullmatch(line)
        if labelled and facts:
            stated[-1] = proof_value(facts.group(1).strip())
    return labels, "\n".join(body[end + 1:]).strip(), stated


def proof_deciding(folder, point):
    """(question id, labels, answer, stated values) of the last block of the directory's archive that names the point, else None."""
    path = os.path.join(folder, "inbox", "archive.md")
    if not proof_exists(path, "the inbox archive"):
        return None
    try:
        text = page_read(path, "the inbox archive").decode("utf-8")
    except UnicodeDecodeError:
        raise PageInputError("the inbox archive is not UTF-8 text")
    for question_id, body in reversed(proof_blocks(page_lines(text))):
        named = proof_named(body, point)
        if named is not None:
            return (question_id,) + named
    return None


def proof_open(pages_dir, aspect, ident):
    """True when the page has the entry and every entry with its id is open and not superseded."""
    path = os.path.join(pages_dir, aspect + ".md")
    if not proof_exists(path, "the page"):
        return False
    _, entries, problems, _ = page_parse(page_read(path, "the page"))
    if any(rule in PAGE_PARSE_RULES for _, rule, _ in problems):
        raise PageInputError("the page does not parse")
    found = [(entry["state"], entry["superseded"]) for entry in entries if entry["id"] == ident]
    return bool(found) and all(item == ("open", None) for item in found)


def answer_proof(task_dir, project_dir, pages_dir, point, claim="", held=None):
    ids = point.split("#")
    if len(ids) != 2 or not all(PAGE_ID.fullmatch(part) for part in ids):
        raise PageInputError("the point must be <aspect-id>#<entry-id>")
    if not (task_dir or project_dir) or not pages_dir:
        raise PageInputError("a task or project directory and a pages directory are needed")
    if any(folder and not os.path.isdir(folder) for folder in (task_dir, project_dir)):
        raise PageInputError("a task or project directory is not a directory")
    if task_dir and project_dir and os.path.samefile(task_dir, project_dir):
        task_dir = ""

    from_project = False
    found = proof_deciding(task_dir, point) if task_dir else None
    if found is None and project_dir:
        from_project = True
        found = proof_deciding(project_dir, point)
    if found is None:
        return None
    question_id, labels, answer, stated = found
    if from_project and not proof_open(pages_dir, *ids):
        return None

    label = max((item for item in labels if answer.startswith(item)), key=len, default="")
    rest = answer[len(label):]
    if not label or (rest and rest[0].isalnum()) or (claim and claim != label):
        return None
    # row_canonical is defined only in the programs that pass held: record and check.
    if held is not None:
        chosen = [item for name, item in zip(labels, stated) if name == label]
        if None in chosen or any(item != chosen[0] for item in chosen):
            raise ProofUnbound("the chosen option names no value")
        field, value = chosen[0]
        if field != held[0] or row_canonical(field, value) != row_canonical(field, held[1]):
            raise ProofUnbound(
                "the row states another value than the chosen option" if held[2]
                else "the page holds another value than the chosen option"
            )
    return {"question": question_id, "label": label}


def select_rule(root):
    """(areas_overlap, norm_area), compiled from the Python text of harness-project: the one definition of the
    overlap rule. It raises when the rule cannot be loaded, so that this never reads as "no overlap"."""
    names = ("norm_area", "glob_prefix", "areas_overlap")
    try:
        with open(os.path.join(root, "bin", "harness-project"), "r", encoding="utf-8") as fh:
            lines = fh.read().split("\n")
        start = next(index for index, line in enumerate(lines) if line.endswith("<<'PYEOF'")) + 1
        module = ast.parse("\n".join(lines[start:lines.index("PYEOF", start)]))
        found = [node for node in module.body if isinstance(node, ast.FunctionDef) and node.name in names]
        if sorted(node.name for node in found) != sorted(names):
            raise ValueError("not exactly one definition of each name")
        rule = {}
        exec(compile(ast.Module(body=found, type_ignores=[]), "harness-project", "exec"), rule)
    except (OSError, ValueError, SyntaxError, StopIteration, RecursionError):
        raise PageInputError("cannot load the overlap rule of harness-project")
    return rule["areas_overlap"], rule["norm_area"]


def select_pages(tree, approved, paths, overlap, norm):
    """[(page path, page bytes, entries)] of the approved pages that govern one of the paths, in the given order."""
    # A page with no glob has nothing to overlap, so ** needs its own test.
    every = any(norm(path) == "**" for path in paths)
    selected = []
    for rel in approved:
        data = page_read(os.path.join(tree, rel), "an approved page")
        page, entries, problems, _ = page_parse(data)
        # A page that does not parse may govern a path, so it is never skipped.
        if any(rule in PAGE_PARSE_RULES for _, rule, _ in problems):
            raise PageInputError("an approved page does not parse")
        if every or any(overlap(path, glob) for path in paths for glob in page["governs"]):
            selected.append((rel, data, entries))
    return selected
PYEOF
}

direction_context_proof() {
  if [ $# -lt 4 ] || [ $# -gt 5 ]; then
    echo "harness-direction: context: proof: expected <task dir> <project dir> <pages dir> <aspect-id>#<entry-id> [<claimed label>]" >&2
    return 2
  fi
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-page.sh" || return 2
  local py="" rc=0
  IFS= read -r -d '' py <<'PYEOF' || true
def main(args):
    found = answer_proof(*args)
    if found is None:
        return 1
    sys.stdout.write(json.dumps(found, sort_keys=True) + "\n")
    sys.stdout.flush()
    return 0


# Python exits 1 on a traceback, which would read as "not proved".
try:
    sys.exit(main(sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: context: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: context: cannot read an input or write the result\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: context: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  retro_py "$(direction_page_py)"$'\n'"$(direction_context_py)"$'\n'"$py" "$@" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: context: the proof check failed with status $rc" >&2
  return 2
}

# direction_context_resolve <original arguments>: see the header. Callers use it inside `||`, where `set -e` is
# off, so every command that can fail is checked here.
direction_context_resolve() {
  local orig task="" project_arg="" kind dir rc scan rest line
  orig=("$@")
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --tree | --task-dir | --project-dir)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          echo "harness-direction: context: $1 needs a directory" >&2
          return 2
        fi
        case "$1" in
          --tree)
            if [ -n "$tree" ]; then
              echo "harness-direction: context: repeated option: $1" >&2
              return 2
            fi
            tree="$2"
            ;;
          --task-dir)
            if [ -n "$task" ]; then
              echo "harness-direction: context: repeated option: $1" >&2
              return 2
            fi
            task="$2"
            ;;
          --project-dir)
            if [ -n "$project_arg" ]; then
              echo "harness-direction: context: repeated option: $1" >&2
              return 2
            fi
            project_arg="$2"
            ;;
        esac
        shift 2
        ;;
      --open-points)
        if [ "${orig[0]}" != cite-check ]; then
          echo "harness-direction: context: unknown option" >&2
          return 2
        fi
        if [ -n "$open_points" ]; then
          echo "harness-direction: context: repeated option: $1" >&2
          return 2
        fi
        open_points=yes
        shift
        ;;
      -*)
        echo "harness-direction: context: unknown option" >&2
        return 2
        ;;
      *)
        if [ "${orig[0]}" = cite-check ] && [ -z "$1" ]; then
          echo "harness-direction: context: a file argument is empty" >&2
          return 2
        fi
        operands[${#operands[@]}]="$1"
        shift
        ;;
    esac
  done
  if [ -z "$tree" ]; then
    echo "harness-direction: context: --tree is required" >&2
    return 2
  fi
  if [ -n "$task" ] && [ -z "$project_arg" ]; then
    kind=--task-dir
    dir="$task"
  elif [ -z "$task" ] && [ -n "$project_arg" ]; then
    kind=--project-dir
    dir="$project_arg"
  else
    echo "harness-direction: context: exactly one of --task-dir and --project-dir is required" >&2
    return 2
  fi
  if [ "${#operands[@]}" -eq 0 ]; then
    if [ "${orig[0]}" = cite-check ]; then
      echo "harness-direction: context: at least one file is required" >&2
    else
      echo "harness-direction: context: at least one path is required" >&2
    fi
    return 2
  fi

  rc=0
  tree="$(direction_tree_path "$tree")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  rc=0
  project="$(direction_project_dir "$kind" "$dir")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  rc=0
  pages="$(direction_pages_dir "$tree" "$project")" || rc=$?
  [ "$rc" -ne 1 ] || direction_tool_absent jq "${orig[@]}"
  [ "$rc" -eq 0 ] || return "$rc"
  scan="$(direction_scan_pages "$tree" "$pages")" || return 2

  # Only approved pages go on, so that no draft page is read.
  rest="$scan"
  while [ -n "$rest" ]; do
    line="${rest%%$'\n'*}"
    rest="${rest#"$line"}"
    rest="${rest#$'\n'}"
    if [ "${line%% *}" = approved ]; then
      approved="$approved${line#approved }"$'\n'
    fi
  done
  if [ "$kind" = --task-dir ]; then
    task_dir="$(direction_tree_path "$dir")" || return 2
  fi
}

# direction_context_select context <args...>: see the header. A plain call, so errexit is on in this body.
direction_context_select() {
  local tree="" project="" pages="" approved="" task_dir="" open_points="" rc=0 py=""
  local -a operands=()
  direction_context_resolve "$@" || return $?

  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-page.sh" || return 2
  IFS= read -r -d '' py <<'PYEOF' || true
def main(args):
    root, tree, pages, task_dir, project_dir, approved = args[:6]
    paths = args[6:]
    overlap, norm = select_rule(root)
    # An empty path would overlap every glob and an absolute one none.
    for path in paths:
        if path.startswith("/") or ".." in path.split("/") or not norm(path):
            raise PageInputError("a path must be relative to the tree, not empty and without a .. segment")

    texts = []
    for rel, data, entries in select_pages(tree, approved.split("\n") if approved else [], paths, overlap, norm):
        lines = page_lines(data.decode("utf-8"))
        aspect = os.path.basename(rel)[:-len(".md")]
        dropped = set()
        for entry in entries:
            span = range(entry["line"] - 1, entry["end_line"])
            if entry["superseded"] is not None:
                dropped.update(span)
                continue
            if entry["state"] != "open":
                continue
            point = "%s#%s" % (aspect, entry["id"])
            found = answer_proof(task_dir, project_dir, os.path.join(tree, pages), point)
            if found is None:
                continue
            for index in span:
                field = PAGE_FIELD_LINE.fullmatch(lines[index])
                if field and field.group(1) == "state":
                    lines[index] = "- answered: %s (question %s)" % (found["label"], found["question"])
                    break
        kept = [line for index, line in enumerate(lines) if index not in dropped]
        while kept and not kept[-1].strip(" \t"):
            kept.pop()
        texts.append("\n".join(kept) + "\n")

    # One write after every page is done: a refusal leaves stdout empty. Bytes, because of the C locale.
    if texts:
        sys.stdout.buffer.write("\n".join(texts).encode("utf-8"))
        sys.stdout.buffer.flush()
    return 0


# Python exits 1 on a traceback, which would read as a finding.
try:
    sys.exit(main(sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: context: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: context: cannot read an input or write the result\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: context: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  rc=0
  retro_py "$(direction_page_py)"$'\n'"$(direction_context_py)"$'\n'"$py" "$HARNESS_DIRECTION_SELF_ROOT" "$tree" \
    "$pages" "$task_dir" "$project" "${approved%$'\n'}" ${operands[@]+"${operands[@]}"} || rc=$?
  case "$rc" in
    0 | 2) return "$rc" ;;
  esac
  echo "harness-direction: context: the selection failed with status $rc" >&2
  return 2
}

# direction_context_cite cite-check <args...>: see the header. A plain call, so errexit is on in this body.
direction_context_cite() {
  local tree="" project="" pages="" approved="" task_dir="" open_points="" aspects="" rc=0 py=""
  local -a operands=()
  direction_context_resolve "$@" || return $?

  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/retro-common.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-page.sh" || return 2
  # shellcheck source=/dev/null
  . "$HARNESS_DIRECTION_SELF_ROOT/lib/direction-aspects.sh" || return 2
  aspects="$(direction_aspects_load "$tree")" || return 2
  IFS= read -r -d '' py <<'PYEOF' || true
CITE = re.compile(r"(?<![A-Za-z0-9_./#{$-])([a-z][a-z0-9-]*)#([a-z][a-z0-9-]*)(?![A-Za-z0-9_-])")
CITE_SECTION = re.compile(r"## Files [Tt]ouched[ \t]*")
CITE_BULLET = re.compile(r"[ \t]*(?:[-*+]|[0-9]+[.)])[ \t]+(.*)")
CITE_NONE = re.compile(r"(?i)none(?![A-Za-z0-9_/-]|\.[A-Za-z0-9_])")
CITE_TICKS = re.compile(r"`+")


def cite_aspects(tree, pages):
    """The ids that make a token a#b a citation: the aspect data on stdin and the page files of the tree."""
    document = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    known = set(aspect["id"] for aspect in document["aspects"])
    try:
        names = os.listdir(os.path.join(tree, pages))
    except FileNotFoundError:
        names = []
    for name in names:
        stem = name[:-len(".md")]
        if name.endswith(".md") and PAGE_ID.fullmatch(stem):
            known.add(stem)
    return known


def cite_input(path):
    """(name for messages, text) of one input file."""
    name = page_shown(path)
    data = page_read(path, "the input file %s" % name)
    try:
        return name, data.decode("utf-8")
    except UnicodeDecodeError:
        raise PageInputError("%s is not UTF-8 text" % name)


def cite_strings(value):
    return isinstance(value, list) and all(isinstance(item, str) for item in value)


def cite_cards(text, name, norm):
    """One check per card of a decomposition file: (id, areas, text, titles of the open decisions in its deps)."""
    ok, plan = page_decode(text)
    if not ok or not isinstance(plan, dict):
        raise PageInputError("%s is not one JSON object with unique keys" % name)
    cards = plan.get("cards")
    decisions = plan.get("decisions")
    if not isinstance(cards, list) or not isinstance(decisions, list):
        raise PageInputError("%s: cards and decisions must be arrays" % name)
    for index, decision in enumerate(decisions):
        if not isinstance(decision, dict) or not all(
            isinstance(decision.get(key), str) for key in ("id", "title", "status")
        ):
            raise PageInputError("%s: decisions[%d] needs string id, title and status" % (name, index))

    checks = []
    for index, card in enumerate(cards):
        if not (
            isinstance(card, dict)
            and isinstance(card.get("id"), str)
            and card["id"]
            and isinstance(card.get("goal"), str)
            and all(cite_strings(card.get(key)) for key in ("areas", "acceptance", "deps"))
        ):
            raise PageInputError(
                "%s: cards[%d] needs a non-empty id, a string goal and string arrays areas, acceptance and deps"
                % (name, index))
        for area in card["areas"]:
            if area.startswith("/") or ".." in area.split("/") or not norm(area):
                raise PageInputError(
                    "%s: cards[%d]: an area must be relative to the tree, not empty and without a .. segment"
                    % (name, index))
        titles = [item["title"] for item in decisions if item["status"] == "open" and item["id"] in card["deps"]]
        checks.append((card["id"], card["areas"], "\n".join([card["goal"]] + card["acceptance"]), titles))
    return checks


def cite_tokens(text):
    """The path tokens of one bullet: its backtick spans outside parentheses, else its first word. None when a
    backtick run or a parenthesis stays open, because either one could hide a path."""
    spans = []
    depth = 0
    index = 0
    while index < len(text):
        opening = CITE_TICKS.match(text, index)
        if opening:
            size = len(opening.group())
            later = CITE_TICKS.finditer(text, opening.end())
            closing = next((run for run in later if len(run.group()) == size), None)
            if closing is None:
                return None
            if depth == 0:
                spans.append(text[opening.end():closing.start()])
            index = closing.end()
            continue
        if text[index] == "(":
            depth += 1
        elif text[index] == ")" and depth:
            depth -= 1
        index += 1
    if depth:
        return None
    if spans:
        return spans
    words = text.split()
    first = words[0].rstrip(",:;") if words else ""
    return [first] if "/" in first or "." in first else []


def cite_listed(text, name):
    """The path tokens of the Files touched sections of a plan part, as written."""
    tokens = []
    fence = None
    inside = False
    found = False
    for line in page_lines(text):
        if fence is not None:
            match = PAGE_FENCE.fullmatch(line.rstrip(" \t"))
            if match and match.group(1)[0] == fence[0] and len(match.group(1)) >= fence[1]:
                fence = None
            continue
        opening = PAGE_FENCE.match(line)
        if opening:
            fence = (opening.group(1)[0], len(opening.group(1)))
            continue
        if CITE_SECTION.fullmatch(line):
            inside = found = True
            continue
        if line.startswith(("# ", "## ")):
            inside = False
            continue
        bullet = CITE_BULLET.fullmatch(line) if inside else None
        if bullet is None or CITE_NONE.match(bullet.group(1)):
            continue
        spans = cite_tokens(bullet.group(1))
        if spans is None:
            raise PageInputError("an unclosed backtick run or parenthesis in a Files touched bullet of %s" % name)
        tokens.extend(spans)
    if fence is not None:
        raise PageInputError("an unclosed code fence in %s" % name)
    if not found:
        raise PageInputError("no Files touched section in %s" % name)
    return tokens


def cite_paths(text, name, known, tree, skipped, norm):
    """The paths of a plan part relative to the tree. skipped holds the task and project directories."""
    paths = []
    for token in cite_listed(text, name):
        token = token.strip()
        citation = CITE.fullmatch(token)
        if re.search(r"\s", token) or (citation and citation.group(1) in known):
            continue
        for prefix in ("$WORKTREE/", "${WORKTREE}/", "$PROJECT_ROOT/", "${PROJECT_ROOT}/", tree + "/"):
            if token.startswith(prefix):
                token = token[len(prefix):]
                break
        if token.startswith(("$", "<")) or not norm(token):
            continue
        if any(token == folder or token.startswith(folder + "/") for folder in skipped):
            continue
        if token.startswith("/") or ".." in token.split("/"):
            raise PageInputError("a path of %s is absolute or has a .. segment" % name)
        paths.append(token)
    return paths


def cite_page(cache, tree, pages, aspect):
    """(page, entries) of the page of an aspect whatever its approval, None when there is no page."""
    if aspect not in cache:
        path = os.path.join(tree, pages, aspect + ".md")
        cache[aspect] = None
        if proof_exists(path, "a cited page"):
            page, entries, problems, _ = page_parse(page_read(path, "a cited page"))
            if any(rule in PAGE_PARSE_RULES for _, rule, _ in problems):
                raise PageInputError("a cited page does not parse")
            cache[aspect] = (page, entries)
    return cache[aspect]


def cite_subject(value):
    """The subject word of a finding line: the form of subject_of in harness-project, never truncated."""
    if page_has_secret(value):
        return "<subject>"
    return re.sub(r"\s", "_", PAGE_CONTROL.sub("?", value))


def cite_id(value):
    return "<id>" if page_has_secret(value) else value


def cite_asks(page, entry):
    if entry["state"] != "open":
        return False
    return effective_level({"level": page["level"]}, {}, entry["level"], page["level"]) == "ask"


def main(args):
    root, tree, pages, task_dir, project_dir, approved, open_points = args[:7]
    known = cite_aspects(tree, pages)
    overlap, norm = select_rule(root)
    skipped = [folder for folder in (task_dir, project_dir) if folder]

    # Every input is read before the first check: one bad file refuses the whole call.
    checks = []
    for path in args[7:]:
        name, text = cite_input(path)
        if path.endswith(".json"):
            checks.extend(cite_cards(text, name, norm))
        else:
            checks.append((path, cite_paths(text, name, known, tree, skipped, norm), text, None))

    cache = {}
    found = set()
    for subject, paths, text, titles in checks:
        shown = cite_subject(subject)
        live = set()
        for match in CITE.finditer(text):
            aspect, ident = match.groups()
            if aspect not in known:
                continue
            point = "%s#%s" % (aspect, ident)
            loaded = cite_page(cache, tree, pages, aspect)
            entries = [entry for entry in loaded[1] if entry["id"] == ident] if loaded else []
            if not entries:
                found.add("cite %s %s: cited entry does not exist" % (shown, cite_id(point)))
                continue
            if any(entry["superseded"] is not None for entry in entries):
                found.add("cite %s %s: cited entry is superseded" % (shown, cite_id(point)))
                continue
            live.add(aspect)
            # Only a card has deps, so titles is None for a plan part.
            if not open_points or titles is None or not any(cite_asks(loaded[0], entry) for entry in entries):
                continue
            if any(title.startswith(point + ":") for title in titles):
                continue
            if project_dir and proof_deciding(project_dir, point) is not None:
                continue
            found.add("open-point %s %s: open ask point with no open decision in deps and no archived question"
                      % (shown, cite_id(point)))
        for rel, _, _ in select_pages(tree, approved.split("\n") if approved else [], paths, overlap, norm):
            aspect = os.path.basename(rel)[:-len(".md")]
            if aspect not in live:
                found.add("cite %s %s: no live entry of this governing page is cited" % (shown, cite_id(aspect)))

    if not found:
        return 0
    # One write at the end: a refusal leaves stdout empty. Bytes, because of the C locale.
    sys.stdout.buffer.write("".join(line + "\n" for line in sorted(found)).encode("utf-8", "surrogateescape"))
    sys.stdout.buffer.flush()
    return 1


# Python exits 1 on a traceback, which would read as a finding.
try:
    sys.exit(main(sys.argv[1:]))
except SystemExit:
    raise
except PageInputError as exc:
    sys.stderr.write("harness-direction: context: %s\n" % exc)
    sys.exit(2)
except (OSError, RetroRefused):
    sys.stderr.write("harness-direction: context: cannot read an input or write the result\n")
    sys.exit(2)
except BaseException as exc:
    sys.stderr.write("harness-direction: context: unexpected %s\n" % type(exc).__name__)
    sys.exit(2)
PYEOF
  rc=0
  retro_py "$(direction_page_py)"$'\n'"$(direction_context_py)"$'\n'"$(direction_aspects_py)"$'\n'"$py" \
    "$HARNESS_DIRECTION_SELF_ROOT" "$tree" "$pages" "$task_dir" "$project" "${approved%$'\n'}" "$open_points" \
    ${operands[@]+"${operands[@]}"} <<<"$aspects" || rc=$?
  case "$rc" in
    0 | 1 | 2) return "$rc" ;;
  esac
  echo "harness-direction: context: the citation check failed with status $rc" >&2
  return 2
}

direction_context() {
  case "${1:-}" in
    context) direction_context_select "$@" ;;
    cite-check) direction_context_cite "$@" ;;
    *)
      printf 'harness-direction: context: %s is not built yet\n' "${1:-}" >&2
      return 1
      ;;
  esac
}
