# shellcheck shell=bash
# Context module of harness-direction: the proof rule of an owner answer and the selection of the pages that
# govern paths. Writes no file and calls no network or model. Sourced by bin/harness-direction and by other
# direction modules; never executed. Sourcing only defines functions. Bash 3.2 compatible, Python 3.11 standard
# library only. Only the subcommand cite-check is not built yet and will live here.
#
# Functions:
#   direction_context_py
#       prints the shared Python for a module to put before its own program, after retro_common_py and
#       direction_page_py. It defines answer_proof(task_dir, project_dir, pages_dir, point, claim=""), which
#       returns {"question": <id>, "label": <label>} or None and raises PageInputError on refused or unreadable
#       input. For the selection it defines select_rule(plugin root), which returns (areas_overlap, norm_area) as
#       loaded from bin/harness-project, and select_pages(tree, approved, paths, overlap, norm), which returns
#       [(page path, page bytes, entries)] of the approved pages that govern one of the paths. Both raise
#       PageInputError.
#   direction_context_proof <task dir> <project dir> <pages dir> <aspect-id>#<entry-id> [<claimed label>]
#       <task dir> or <project dir> may be empty, not both. <pages dir> holds the page files of the task's tree and
#       need not exist. An empty or absent fifth argument means no claim.
#       stdout on a proof: one JSON line with the keys label and question. Not proved: no output at all.
#   direction_context <original arguments>
#       the module entry; serves context. Any other subcommand returns 1 and writes nothing.
#   direction_context_select context --tree DIR (--task-dir DIR | --project-dir DIR) <path>...
#       prints the approved pages whose governs overlap a path (the path ** selects every approved page), without
#       superseded entries; an open point with proof reads "- answered: <label> (question <id>)". Draft pages are
#       not read. Needs the lookup functions of bin/harness-direction.
#
# Exit codes of direction_context_proof: 0 proved, 1 not proved, 2 usage or refused or unreadable input.
# Exit codes of context: 0 printed or nothing selected, 1 jq needed and absent (DEFERRED line), 2 usage, refused or
# unreadable input, or an approved page that does not parse.
# Exit code of direction_context for a subcommand that is not built: 1.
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

direction_context_py() {
  cat <<'PYEOF'
import ast

PROOF_HEADING = re.compile(r"##[ \t]+(\S.*?)[ \t]*")
PROOF_ARCHIVED = re.compile(r"([A-Za-z0-9][A-Za-z0-9._-]*-Q[0-9]+) \(archived [0-9]{4}-[0-9]{2}-[0-9]{2}\)")
PROOF_OPTIONS = re.compile(r"Options:[ \t]*")
PROOF_LABEL = re.compile(r"- label:(.*)")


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


def proof_named(body, point):
    """Returns (option labels, answer) when the block names the point, else None."""
    try:
        start = body.index("### Question")
        end = body.index("### Answer", start + 1)
    except ValueError:
        return None
    question = body[start + 1:end]
    asked = [line[len("Question:"):].strip() for line in question if line.startswith("Question:")]
    if not asked or not asked[0].startswith(point + ":"):
        return None
    labels = []
    options = False
    for line in question:
        if PROOF_OPTIONS.fullmatch(line):
            options = True
            continue
        match = PROOF_LABEL.fullmatch(line)
        if options and match and match.group(1).strip():
            labels.append(match.group(1).strip())
    return labels, "\n".join(body[end + 1:]).strip()


def proof_deciding(folder, point):
    """(question id, labels, answer) of the last block of the directory's archive that names the point, else None."""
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


def answer_proof(task_dir, project_dir, pages_dir, point, claim=""):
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
    question_id, labels, answer = found
    if from_project and not proof_open(pages_dir, *ids):
        return None

    label = max((item for item in labels if answer.startswith(item)), key=len, default="")
    rest = answer[len(label):]
    if not label or (rest and rest[0].isalnum()) or (claim and claim != label):
        return None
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

# direction_context_select context <args...>: see the header. A plain call, so errexit is on in this body.
direction_context_select() {
  local orig tree="" task="" project_arg="" kind dir rc project pages scan rest line approved="" task_dir="" py=""
  local -a paths=()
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
      -*)
        echo "harness-direction: context: unknown option" >&2
        return 2
        ;;
      *)
        paths[${#paths[@]}]="$1"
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
  if [ "${#paths[@]}" -eq 0 ]; then
    echo "harness-direction: context: at least one path is required" >&2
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
    "$pages" "$task_dir" "$project" "${approved%$'\n'}" ${paths[@]+"${paths[@]}"} || rc=$?
  case "$rc" in
    0 | 2) return "$rc" ;;
  esac
  echo "harness-direction: context: the selection failed with status $rc" >&2
  return 2
}

direction_context() {
  case "${1:-}" in
    context) direction_context_select "$@" ;;
    *)
      printf 'harness-direction: context: %s is not built yet\n' "${1:-}" >&2
      return 1
      ;;
  esac
}
