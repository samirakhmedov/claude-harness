#!/usr/bin/env bash
set -euo pipefail
# role-evals: the owner-run runner of the behavioural evals of one milestone (plugins/harness/evals/<milestone>)
# and the offline proof of their computed graders. A live run calls `claude plugin eval` and costs money, so it
# needs the owner's line "LIVE-ROLE-EVALS: usd=<budget>" and stays inside the USD budget that line names.
# Usage: bash tools/e2e/role-evals.sh --milestone <name> [--task-dir <project task dir>] [--plugin-root <abs dir>] [--rehearse | --check]
# Options:
#   --milestone <name>    kebab-case name of the case directory under <plugin root>/evals/ (not "results")
#   --task-dir <dir>      project task directory: research/answers.md holds the owner line; results, the ledger
#                         and the rehearsal log go to execution/role-evals/
#   --plugin-root <dir>   absolute path of the plugin under test (default: plugins/harness of this repository);
#                         a live or rehearsal run refuses a path with a .worktrees component
#   --rehearse            offline: the same steps with a generated stub instead of claude, and its own ledger
#   --check               offline: prove every computed grader on recorded/pass and recorded/fail; needs no
#                         consent, no task directory and no claude
# Exit codes: 0 pass; 1 refused, failed, or DEFERRED owner-consent; 2 usage error, or --check input missing;
#             3 DEFERRED because a tool is absent.
# Refusal order of a live or rehearsal run, first failure wins:
#   1. usage (2)
#   2. a secret path in --milestone, --task-dir or --plugin-root, refused unread
#   3. a given --task-dir is not a directory
#   4. no consent: one DEFERRED owner-consent line on stdout; nothing is written, nothing is called
#   -- from here stdout starts with the OWNER-LINE line --
#   5. the plugin root is not absolute, not a directory, or its physical path is under .worktrees
#   6. claude (live only), jq or python3 is absent (3)
#   7. the offline check of the milestone fails
#   8. live only, while the ledger holds no row: the last line of rehearsal.log is not REHEARSAL-PASS
#   9. the ledger has no final newline, a row without exactly five tab-separated fields, a cap that is not a
#      non-negative number, or a cost that is neither a non-negative number nor "-"
#  10. less than 0.05 USD left
# Budget rule: usd= on the owner line is the total for all milestones and runs of the task directory. The ledger
# execution/role-evals/budget.tsv (tab separated: milestone, run, cap given, cost, exit) gets a row with cost
# "-" before each call. The cost replaces it afterwards; a row without a cost counts as its whole cap. A cost
# that cannot be written to its row is an error.

re_here="${BASH_SOURCE[0]%/*}"
[ "$re_here" != "${BASH_SOURCE[0]}" ] || re_here=.
RE_ROOT="$(cd "$re_here/../.." && pwd -P)"

# Sourced for a40_secret_path and a40_ledger_sum; its main is guarded, so sourcing runs nothing.
# shellcheck source=tools/e2e/a40-live.sh
. "$RE_ROOT/tools/e2e/a40-live.sh"
# shellcheck source=plugins/harness/lib/portable.sh
. "$RE_ROOT/plugins/harness/lib/portable.sh"
# shellcheck source=plugins/harness/lib/lock.sh
. "$RE_ROOT/plugins/harness/lib/lock.sh"

RE_USAGE="usage: bash tools/e2e/role-evals.sh --milestone <name> [--task-dir <project task dir>] [--plugin-root <abs dir>] [--rehearse | --check]"
RE_CMD=""
RE_LINE=""
RE_USD=""
RE_LEFT=""
RE_N=""
RE_RUN_DIR=""
RE_RC=0
RE_COST="-"

re_usage() { # <message>
  echo "role-evals: $1" >&2
  echo "$RE_USAGE" >&2
}

re_refuse() {
  echo "role-evals: refused: $*" >&2
  return 1
}

# The exact command for a DEFERRED line: the arguments as received, quoted when needed.
re_command() { # <argument>...
  local a
  printf 'bash tools/e2e/role-evals.sh'
  for a in "$@"; do printf ' %q' "$a"; done
}

# Consent: the first owner line of the answers file, not "none", with a positive usd= number.
re_consent() { # <answers file> ; sets RE_LINE and RE_USD
  local text head tok usd_re
  RE_LINE=""
  RE_USD=""
  [ -f "$1" ] || return 1
  RE_LINE="$(grep -E -m 1 '^[[:space:]]*LIVE-ROLE-EVALS:' "$1" || true)"
  [ -n "$RE_LINE" ] || return 1
  text="${RE_LINE#*LIVE-ROLE-EVALS:}"
  head="$(printf '%s' "$text" | sed 's/^[[:space:]]*//' | tr '[:upper:]' '[:lower:]')"
  case "$head" in
    none*) return 1 ;;
  esac
  set -f
  for tok in $text; do
    case "$tok" in
      usd=*) if [ -z "$RE_USD" ]; then RE_USD="${tok#usd=}"; fi ;;
    esac
  done
  set +f
  usd_re='^[0-9]{1,6}(\.[0-9]{1,6})?$'
  [[ "$RE_USD" =~ $usd_re ]] || return 1
  [[ "$RE_USD" =~ [1-9] ]] || return 1
  return 0
}

re_remaining() { # <ledger> ; prints the owner budget minus the recorded spend
  local spent
  spent="$(a40_ledger_sum "$1")" || return 1
  awk -v t="$RE_USD" -v s="$spent" 'BEGIN { printf "%.4f\n", t - s }'
}

re_has_row() { # <ledger> <milestone> <run>
  [ -f "$1" ] || return 1
  awk -F'\t' -v m="$2" -v r="$3" '$1 == m && $2 == r { f = 1 } END { exit !f }' "$1"
}

# The caller holds the ledger lock. A run number with a directory or a row is taken: spend is never overwritten.
re_reserve_locked() { # <ledger dir> <milestone> ; sets RE_LEFT, RE_N and RE_RUN_DIR
  local ledger="$1/budget.tsv" n=1
  # A damaged ledger is refused unchanged: the sum would drop its spend, and an append would join the last row.
  if [ -s "$ledger" ]; then
    if [ "$(tail -c 1 "$ledger" | wc -l)" -ne 1 ]; then
      re_refuse "damaged ledger $ledger: no final newline"
      return 1
    fi
    if ! awk -F'\t' 'NF != 5 { exit 1 }' "$ledger"; then
      re_refuse "damaged ledger $ledger: a row does not have exactly five tab-separated fields"
      return 1
    fi
    # The number pattern of a40_ledger_sum: what passes here is what the sum counts.
    if ! awk -F'\t' 'BEGIN { num = "^[0-9]*[.]?[0-9]+([eE][-+]?[0-9]+)?$" }
      $3 !~ num || ($4 != "-" && $4 !~ num) { exit 1 }' "$ledger"; then
      re_refuse "damaged ledger $ledger: a row has a cap that is not a non-negative number, or a cost that is neither a non-negative number nor -"
      return 1
    fi
  fi
  RE_LEFT="$(re_remaining "$ledger")" || { re_refuse "cannot read $ledger"; return 1; }
  if awk -v l="$RE_LEFT" 'BEGIN { exit !(l < 0.05) }'; then
    re_refuse "less than 0.05 USD left ($RE_LEFT of $RE_USD)"
    return 1
  fi
  while [ -e "$1/$2/run-$n" ] || re_has_row "$ledger" "$2" "$n"; do n=$((n + 1)); done
  RE_N="$n"
  RE_RUN_DIR="$1/$2/run-$n"
  if ! mkdir -p "$1/$2" || ! mkdir "$RE_RUN_DIR"; then
    re_refuse "cannot create $RE_RUN_DIR"
    return 1
  fi
  printf '%s\t%s\t%s\t-\t-\n' "$2" "$n" "$RE_LEFT" >>"$ledger" || { re_refuse "cannot write $ledger"; return 1; }
}

re_reserve() { # <ledger dir> <milestone>
  local lock="$1/.lock" rc=0
  mkdir -p "$1" || { re_refuse "cannot create $1"; return 1; }
  if ! h_lock_acquire "$lock" 30; then
    re_refuse "cannot take the ledger lock $lock"
    return 1
  fi
  re_reserve_locked "$1" "$2" || rc=$?
  h_lock_release "$lock" || true
  return "$rc"
}

re_read_cost() { # <run dir> ; prints costUsd when it is a number that is not negative, else -
  local out num
  num='^[0-9]*[.]?[0-9]+([eE][-+]?[0-9]+)?$'
  out="$(jq -r 'if (.costUsd | type) == "number" and .costUsd >= 0 then .costUsd else "-" end' \
    "$1/aggregate-result.json" 2>/dev/null)" || out="-"
  [[ "$out" =~ $num ]] || out="-"
  printf '%s\n' "$out"
}

re_settle() { # <ledger dir> <milestone> <run> <cost> <exit>
  local ledger="$1/budget.tsv" lock="$1/.lock" tmp="$1/budget.tsv.tmp.$$" rc=0
  if ! h_lock_acquire "$lock" 30; then
    echo "role-evals: cannot take the ledger lock $lock; run $3 keeps its whole cap" >&2
    return 1
  fi
  {
    awk -F'\t' -v OFS='\t' -v m="$2" -v r="$3" -v c="$4" -v e="$5" \
      '$1 == m && $2 == r { $4 = c; $5 = e; f = 1 } { print } END { exit !f }' "$ledger" >"$tmp" && mv "$tmp" "$ledger"
  } || rc=1
  if [ "$rc" != 0 ]; then
    rm -f "$tmp"
    echo "role-evals: cost $4 of $2 run $3 is not recorded: its row is missing or $ledger cannot be rewritten" >&2
  fi
  h_lock_release "$lock" || true
  return "$rc"
}

# One metered call, stdio attached so that the trust prompt of claude can appear.
re_run() { # <claude> <ledger dir> <plugin root> <milestone> ; sets RE_RUN_DIR, RE_RC and RE_COST
  re_reserve "$2" "$4" || return 1
  RE_RC=0
  "$1" plugin eval "$3" --eval-dir "evals/$4" --no-publish --max-cost-usd "$RE_LEFT" \
    --output-dir "$RE_RUN_DIR" --ablation none --allow-tools Write Edit || RE_RC=$?
  RE_COST="$(re_read_cost "$RE_RUN_DIR")"
  re_settle "$2" "$4" "$RE_N" "$RE_COST" "$RE_RC"
}

re_write_stub() { # <rehearsal dir>
  mkdir -p "$1/bin" || return 1
  {
    printf '#!/usr/bin/env bash\n'
    printf 'set -euo pipefail\n'
    printf '# Generated stub claude of the role-evals rehearsal; do not edit.\n'
    printf 'RE_ARGV=%q\n' "$1/argv"
    cat <<'RE_STUB_BODY'
printf '%s\n' "$@" >"$RE_ARGV"
out=""
prev=""
for a in "$@"; do
  if [ "$prev" = --output-dir ]; then out="$a"; fi
  prev="$a"
done
[ -n "$out" ] || exit 1
mkdir -p "$out"
printf '{"schemaVersion":1,"costUsd":0.01,"partial":false}\n' >"$out/aggregate-result.json"
RE_STUB_BODY
  } >"$1/bin/claude" || return 1
  chmod 755 "$1/bin/claude"
}

# The offline rehearsal: a fresh directory with its own ledger, so the real budget is untouched.
re_rehearse() { # <ledger root> <plugin root> <milestone>
  local root="$1" k=1 dir want ok=1 word
  mkdir -p "$root" || { re_refuse "cannot create $root"; return 1; }
  while [ -e "$root/rehearsal-$k" ]; do k=$((k + 1)); done
  dir="$root/rehearsal-$k"
  mkdir "$dir" || { re_refuse "cannot create $dir"; return 1; }
  if re_write_stub "$dir" && re_run "$dir/bin/claude" "$dir" "$2" "$3"; then
    [ "$RE_RC" = 0 ] || ok=0
    [ "$RE_COST" != "-" ] || ok=0
    for want in plugin eval --no-publish --max-cost-usd; do
      grep -qxF -- "$want" "$dir/argv" || ok=0
    done
  else
    ok=0
  fi
  if [ "$ok" = 1 ]; then word=REHEARSAL-PASS; else word=REHEARSAL-FAIL; fi
  printf '%s\n' "$word" >>"$root/rehearsal.log" || { re_refuse "cannot write $root/rehearsal.log"; return 1; }
  printf '%s\n' "$word"
  [ "$ok" = 1 ]
}

# The offline proof: every computed grader accepts recorded/pass and refuses recorded/fail. The semantics of
# `claude plugin eval` are re-implemented for a subset; whatever cannot be mirrored is refused.
re_check() { # <milestone dir> <milestone>
  python3 -I - "$1" "$2" <<'PYEOF'
import json
import os
import re
import sys

COMPUTED = ("regex", "tool_used", "tool_order", "file_exists")
JUDGE = ("llm", "baseline")
COMMON_KEYS = ("type", "weight", "arm")
TYPE_KEYS = {
    "regex": ("pattern", "flags", "match", "target"),
    "tool_used": ("tool", "input_match", "min", "max"),
    "tool_order": ("before", "after"),
    "file_exists": ("path", "exists"),
    "llm": ("criteria", "focus"),
    "baseline": ("baseline_file", "criteria"),
}
PROMPT_KEYS = (
    "schema_version", "name", "description", "tags", "plugins", "runs", "expected_outcome", "model",
    "max_turns", "timeout_seconds", "allowed_tools", "disallowed_tools", "append_system_prompt", "env",
)
MAP_KEYS = ("target", "focus", "before", "after")
INDICATORS = "-?:,[]{}#&*!|>'\"%@`"
ESCAPES = {"\\": "\\", '"': '"', "/": "/", "n": "\n", "t": "\t", "r": "\r"}
REGEX_ESCAPE_LETTERS = "bBdDwWsSnrtfvx"
NOT_A_STRING = re.compile(
    r"[-+]?(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?|0o[0-7]+|0x[0-9a-fA-F]+|[-+]?\.(inf|Inf|INF)"
    r"|\.(nan|NaN|NAN)|null|Null|NULL|~|true|True|TRUE|false|False|FALSE"
)
WHY = re.compile(r"#\s*why-no-code:\s*\S")


class Refuse(Exception):
    pass


class Plain(str):
    """An unquoted scalar, which a YAML loader may read as a number, a boolean or null."""


def read_text(path, label):
    # Only a regular file is opened: a pipe would block.
    if not os.path.isfile(path):
        raise Refuse("missing " + label)
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return handle.read()
    except UnicodeDecodeError:
        raise Refuse("unreadable %s: not UTF-8" % label)


def drop_newline(text):
    return text[:-1] if text.endswith("\n") else text


def split_frontmatter(text):
    lines = text.split("\n")
    if lines[0].rstrip() != "---":
        return None, text
    for index in range(1, len(lines)):
        if lines[index].rstrip() == "---":
            return lines[1:index], "\n".join(lines[index + 1:])
    raise Refuse("unclosed frontmatter")


def parse_quoted(text, start):
    quote = text[start]
    out = []
    i = start + 1
    while i < len(text):
        char = text[i]
        if char == quote:
            if quote == "'" and text[i + 1:i + 2] == "'":
                out.append("'")
                i += 2
                continue
            return "".join(out), i + 1
        if quote == '"' and char == "\\":
            code = text[i + 1:i + 2]
            if code not in ESCAPES:
                raise Refuse("unknown escape in a double-quoted value")
            out.append(ESCAPES[code])
            i += 2
            continue
        out.append(char)
        i += 1
    raise Refuse("unterminated quoted value")


def parse_plain(text):
    if not text or text[0] in INDICATORS or re.search(r":(\s|$)|\s#", text):
        raise Refuse("unsupported plain value, quote it: " + text)
    return Plain(text)


def parse_map(text):
    out = {}
    entry = re.compile(r"[ \t]*([A-Za-z_][A-Za-z0-9_]*):[ \t]+")
    i = 1
    while text[i:].lstrip()[:1] != "}":
        found = entry.match(text, i)
        if not found or found.group(1) in out:
            raise Refuse("unreadable map value: " + text)
        i = found.end()
        if text[i:i + 1] in ("'", '"'):
            value, i = parse_quoted(text, i)
        else:
            end = i
            while end < len(text) and text[end] not in ",[]{}":
                end += 1
            value = parse_plain(text[i:end].rstrip())
            i = end
        out[found.group(1)] = value
        rest = text[i:].lstrip()
        if rest[:1] == ",":
            i = len(text) - len(rest) + 1
        elif rest[:1] != "}":
            raise Refuse("unreadable map value: " + text)
    if text[i:].lstrip()[1:].strip():
        raise Refuse("text after a map value: " + text)
    return out


def parse_value(text, key):
    if text[0] in "'\"":
        value, end = parse_quoted(text, 0)
        if text[end:].strip():
            raise Refuse("text after a quoted value of key: " + key)
        return value
    if text[0] == "{" and key in MAP_KEYS:
        return parse_map(text)
    return parse_plain(text)


def read_fields(lines):
    fields = {}
    for line in lines:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        found = re.match(r"([A-Za-z_][A-Za-z0-9_-]*):(?:[ \t]+(.*))?$", line)
        if not found:
            raise Refuse("unreadable frontmatter line: " + line.strip())
        key, value = found.group(1), (found.group(2) or "").strip()
        if key in fields:
            raise Refuse("duplicate frontmatter key: " + key)
        if not value or value.startswith("#"):
            raise Refuse("no value on the line of key: " + key)
        fields[key] = value
    return fields


def as_string(value, key):
    if isinstance(value, dict) or (isinstance(value, Plain) and NOT_A_STRING.fullmatch(value)):
        raise Refuse("bad value for %s: not a string" % key)
    return str(value)


def as_scalar(value, key, pattern):
    if not isinstance(value, Plain) or not re.fullmatch(pattern, value):
        raise Refuse("bad value for %s: %s" % (key, value))
    return str(value)


def compile_regex(pattern, flags=""):
    if len(set(flags)) != len(flags) or set(flags) - set("ims"):
        raise Refuse("unsupported regex: flags " + flags)
    out = []
    in_class = False
    i = 0
    repeat = re.compile(r"\{([0-9]*)(,[0-9]*)?\}")
    while i < len(pattern):
        char = pattern[i]
        token = char
        quantifier = False
        if char == "\\":
            code = pattern[i + 1:i + 2]
            if not code:
                raise Refuse("unsupported regex: trailing backslash")
            if code.isascii() and code.isalpha() and code not in REGEX_ESCAPE_LETTERS:
                raise Refuse("unsupported regex: escape \\" + code)
            token = char + code
        elif in_class:
            in_class = char != "]"
        elif char == "[":
            if pattern.startswith("[]", i) or pattern.startswith("[^]", i):
                raise Refuse("unsupported regex: empty class")
            token = "[^" if pattern.startswith("[^", i) else "["
            in_class = True
        elif pattern.startswith("(?", i):
            if not pattern.startswith((":", "=", "!", "<=", "<!"), i + 2):
                raise Refuse("unsupported regex: group " + pattern[i:i + 4])
            token = "(?"
        elif char in "*+?":
            quantifier = True
        elif char == "{":
            found = repeat.match(pattern, i)
            if found:
                if not found.group(1) and found.group(2):
                    raise Refuse("unsupported regex: {,n}")
                token = found.group(0)
                quantifier = bool(found.group(1))
        i += len(token)
        if quantifier and pattern[i:i + 1] == "+":
            raise Refuse("unsupported regex: possessive quantifier")
        # Without flag m, "$" in JavaScript is the end of input only.
        if token == "$" and not in_class and "m" not in flags:
            token = "\\Z"
        out.append(token)
    bits = re.ASCII
    for flag in flags:
        bits |= {"i": re.IGNORECASE, "m": re.MULTILINE, "s": re.DOTALL}[flag]
    try:
        return re.compile("".join(out), bits)
    except (re.error, OverflowError, RecursionError, ValueError) as error:
        raise Refuse("unsupported regex: %s" % error)


def check_relative(path, key):
    if path.startswith("/") or ".." in path.split("/"):
        raise Refuse("bad value for %s: the path must be relative and without .." % key)
    return path


def compile_glob(pattern):
    for char in "{[!\\":
        if char in pattern:
            raise Refuse("unsupported glob: " + char)
    out = []
    i = 0
    while i < len(pattern):
        if pattern.startswith("**", i):
            after = pattern[i + 2:i + 3]
            if (i and pattern[i - 1] != "/") or after not in ("", "/"):
                raise Refuse("unsupported glob: ** inside a segment")
            out.append("(?:.*/)?" if after else ".*")
            i += 2 + len(after)
            continue
        out.append({"*": "[^/]*", "?": "[^/]"}.get(pattern[i], re.escape(pattern[i])))
        i += 1
    return re.compile("".join(out), re.DOTALL)


def build_target(value):
    if isinstance(value, dict):
        if set(value) != {"source", "path"} or as_string(value["source"], "target") != "file":
            raise Refuse("bad value for target: only { source: file, path: <path> }")
        return ("file", check_relative(as_string(value["path"], "path"), "path"))
    name = as_string(value, "target")
    if name == "mock_calls":
        raise Refuse("unsupported target: mock_calls")
    if name not in ("last_message", "trace", "files"):
        raise Refuse("bad value for target: " + name)
    return (name, None)


def build_step(value, key):
    if not isinstance(value, dict):
        return (as_string(value, key), None)
    if "tool" not in value or set(value) - {"tool", "input_match"}:
        raise Refuse("bad value for %s: only a tool name or { tool, input_match }" % key)
    match = None
    if "input_match" in value:
        match = compile_regex(as_string(value["input_match"], "input_match"))
    return (as_string(value["tool"], "tool"), match)


def load_grader(path, label, info):
    lines, body = split_frontmatter(read_text(path, label))
    if lines is None:
        raise Refuse("no frontmatter")
    raw = read_fields(lines)
    if "type" not in raw:
        raise Refuse("no type key")
    kind = as_string(parse_value(raw["type"], "type"), "type")
    if kind not in TYPE_KEYS:
        raise Refuse("unknown grader type: " + kind)
    # Kept in info so that the case-level rules see a grader that fails further down.
    info["type"] = kind
    info["why"] = any(WHY.match(line) for line in lines)
    for key in raw:
        if key not in COMMON_KEYS + TYPE_KEYS[kind]:
            raise Refuse("unknown frontmatter key: " + key)
    fields = {key: parse_value(value, key) for key, value in raw.items()}

    def required(key):
        if key not in fields:
            raise Refuse("missing key: " + key)
        return fields[key]

    if "weight" in fields:
        as_scalar(fields["weight"], "weight", r"[0-9]+(\.[0-9]+)?")
    if "arm" in fields and as_string(fields["arm"], "arm") not in ("with-only", "both"):
        raise Refuse("bad value for arm: " + as_string(fields["arm"], "arm"))
    if kind == "regex":
        text = body.strip()
        if ("pattern" in fields) == bool(text):
            raise Refuse("a regex grader needs exactly one of a pattern key and a body")
        if "pattern" in fields:
            text = as_string(fields["pattern"], "pattern")
        info["regex"] = compile_regex(text, as_string(fields.get("flags", ""), "flags"))
        match = as_string(fields.get("match", "contains"), "match")
        count = re.fullmatch(r"count:([0-9]+)", match)
        if not count and match not in ("contains", "not_contains"):
            raise Refuse("bad value for match: " + match)
        info["match"] = match
        info["count"] = int(count.group(1)) if count else None
        info["target"] = build_target(fields.get("target", "last_message"))
    elif kind == "tool_used":
        info["tool"] = as_string(required("tool"), "tool")
        info["input_match"] = None
        if "input_match" in fields:
            info["input_match"] = compile_regex(as_string(fields["input_match"], "input_match"))
        info["min"] = int(as_scalar(fields["min"], "min", r"[0-9]+")) if "min" in fields else 1
        info["max"] = int(as_scalar(fields["max"], "max", r"[0-9]+")) if "max" in fields else None
    elif kind == "tool_order":
        info["before"] = build_step(required("before"), "before")
        info["after"] = build_step(required("after"), "after")
    elif kind == "file_exists":
        info["glob"] = compile_glob(check_relative(as_string(required("path"), "path"), "path"))
        info["exists"] = True
        if "exists" in fields:
            word = as_scalar(fields["exists"], "exists", r"true|True|TRUE|false|False|FALSE")
            info["exists"] = word.lower() == "true"


class Recording:
    def __init__(self, case, side):
        self.side = side
        self.root = os.path.join(case, "recorded", side)
        self.label = "recorded/%s/" % side

    def read(self, name):
        return read_text(os.path.join(self.root, name), self.label + name)

    def calls(self):
        calls = []
        seen = False
        for number, line in enumerate(self.read("trace.jsonl").split("\n"), 1):
            if not line.strip():
                continue
            bad = "unparseable %strace.jsonl: line %d" % (self.label, number)
            try:
                entry = json.loads(line)
            except ValueError:
                raise Refuse(bad)
            if not isinstance(entry, dict):
                raise Refuse(bad)
            seen = True
            if entry.get("type") != "assistant":
                continue
            message = entry.get("message")
            content = message.get("content") if isinstance(message, dict) else None
            if not isinstance(content, list):
                raise Refuse(bad)
            for block in content:
                if not isinstance(block, dict):
                    raise Refuse(bad)
                if block.get("type") != "tool_use":
                    continue
                if not isinstance(block.get("name"), str) or "input" not in block:
                    raise Refuse(bad)
                encoded = json.dumps(block["input"], separators=(",", ":"), ensure_ascii=False)
                calls.append((block["name"], encoded))
        if not seen:
            raise Refuse("unparseable %strace.jsonl: no JSON line" % self.label)
        return calls

    def files(self):
        def fail(error):
            raise error

        base = os.path.join(self.root, "files")
        found = []
        if os.path.isdir(base):
            for folder, _, names in os.walk(base, onerror=fail):
                for name in names:
                    found.append(os.path.relpath(os.path.join(folder, name), base).replace(os.sep, "/"))
        return sorted(found)


def first_call(calls, step):
    tool, match = step
    for index, (name, encoded) in enumerate(calls):
        if name == tool and (match is None or match.search(encoded)):
            return index
    return None


def evaluate(grader, recording):
    kind = grader["type"]
    if kind == "regex":
        source, path = grader["target"]
        if source == "last_message":
            text = drop_newline(recording.read("last_message.md"))
        elif source == "trace":
            recording.calls()
            text = drop_newline(recording.read("trace.jsonl"))
        elif source == "files":
            text = "\n".join(recording.files())
        else:
            # A file the run did not create fails the grader, also with not_contains.
            if not os.path.isfile(os.path.join(recording.root, "files", path)):
                return False
            text = drop_newline(recording.read("files/" + path))
        found = sum(1 for _ in grader["regex"].finditer(text))
        if grader["count"] is not None:
            # The good output needs exactly N; the planted bad one must stay below N.
            return found == grader["count"] if recording.side == "pass" else found >= grader["count"]
        return found > 0 if grader["match"] == "contains" else found == 0
    if kind == "tool_used":
        match = grader["input_match"]
        found = sum(
            1 for name, encoded in recording.calls()
            if name == grader["tool"] and (match is None or match.search(encoded))
        )
        return grader["min"] <= found and (grader["max"] is None or found <= grader["max"])
    if kind == "tool_order":
        calls = recording.calls()
        before = first_call(calls, grader["before"])
        after = first_call(calls, grader["after"])
        return before is not None and after is not None and before < after
    found = any(grader["glob"].fullmatch(name) for name in recording.files())
    return found == grader["exists"]


def is_secret(name):
    low = name.lower()
    return (
        low.startswith((".env", "id_rsa"))
        or low.endswith((".pem", ".key", ".jks"))
        or low in ("secrets", ".keys")
    )


def walk_case(folder, prefix, fail):
    with os.scandir(folder) as entries:
        for entry in sorted(entries, key=lambda item: item.name):
            relative = prefix + entry.name
            if entry.is_symlink():
                fail(None, "symbolic link: " + relative)
            elif is_secret(entry.name):
                fail(None, "secret file name: " + relative)
            elif entry.is_dir(follow_symlinks=False):
                walk_case(entry.path, relative + "/", fail)


def check_prompt(case, fail):
    path = os.path.join(case, "prompt.md")
    if not os.path.isfile(path):
        fail(None, "no prompt.md")
        return
    try:
        lines, body = split_frontmatter(read_text(path, "prompt.md"))
    except Refuse as error:
        fail(None, "prompt.md: %s" % error)
        return
    keyed = False
    for line in lines or []:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        # Lists and indented lines belong to the key above them.
        if keyed and (line[0] in " \t" or line.rstrip() == "-" or line.startswith("- ")):
            continue
        found = re.match(r"([A-Za-z_][A-Za-z0-9_-]*)[ \t]*:(?:\s|$)", line)
        if not found:
            fail(None, "unreadable prompt.md frontmatter line: " + line.strip())
        elif found.group(1) not in PROMPT_KEYS:
            fail(None, "unknown frontmatter key: " + found.group(1))
        keyed = True
    if not body.strip():
        fail(None, "empty prompt.md body")


def check_case(folder, case, fail):
    # A secret or linked case directory is refused before it is listed.
    if is_secret(case):
        fail(None, "secret file name: " + case)
        return
    if os.path.islink(folder):
        fail(None, "symbolic link: " + case)
        return
    unsafe = []
    walk_case(folder, "", lambda grader, reason: unsafe.append(reason))
    if unsafe:
        for reason in unsafe:
            fail(None, reason)
        return
    if not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)+", case):
        fail(None, "bad case name")
    check_prompt(folder, fail)
    settings = os.path.join(folder, "case.yaml")
    if os.path.exists(settings):
        lines = read_text(settings, "case.yaml").split("\n")
        # Also indented and inside a flow mapping: both can still be the top-level key.
        if any(re.search(r"""(^\s*|[{,]\s*)["']?graders["']?\s*:""", line) for line in lines):
            fail(None, "graders key in case.yaml")

    base = os.path.join(folder, "graders")
    names = sorted(name for name in os.listdir(base) if name.endswith(".md")) if os.path.isdir(base) else []
    if not names:
        fail(None, "no grader under graders/")
    computed = 0
    loaded = []
    for name in names:
        grader = name[:-3]
        info = {}
        try:
            load_grader(os.path.join(base, name), "graders/" + name, info)
            if info["type"] in COMPUTED:
                loaded.append((grader, info))
        except Refuse as error:
            fail(grader, str(error))
        if info.get("type") in COMPUTED:
            computed += 1
        if info.get("type") in JUDGE and not info["why"]:
            fail(grader, 'judge grader without a "# why-no-code:" reason')
    if not computed:
        fail(None, "no computed grader")

    recordings = [Recording(folder, side) for side in ("pass", "fail")]
    missing = False
    for recording in recordings:
        if not os.path.isfile(os.path.join(recording.root, "last_message.md")):
            fail(None, "missing %slast_message.md" % recording.label)
            missing = True
    if missing:
        return
    for name, grader in loaded:
        for recording in recordings:
            try:
                passed = evaluate(grader, recording)
            except Refuse as error:
                # A missing or broken input is an error, never a refusal of the bad output.
                fail(name, str(error))
                continue
            if recording.side == "pass" and not passed:
                fail(name, "refuses the recorded good output")
            if recording.side == "fail" and passed:
                fail(name, "accepts the planted bad output")


def main():
    base, milestone = sys.argv[1], sys.argv[2]
    sys.stdout.reconfigure(errors="backslashreplace")
    if os.path.islink(base):
        print("FAIL %s: symbolic link: evals/%s" % (milestone, milestone))
        return 1
    if not os.path.isdir(base):
        sys.stderr.write("role-evals: no milestone directory: %s\n" % base)
        return 2
    cases = []
    for name in sorted(os.listdir(base)):
        path = os.path.join(base, name)
        if name != "results" and (os.path.isdir(path) or os.path.islink(path)):
            cases.append(name)
    if not cases:
        sys.stderr.write("role-evals: no case in %s\n" % base)
        return 2
    status = 0
    for case in cases:
        failures = []

        def fail(grader, reason):
            failures.append((grader, reason))

        try:
            check_case(os.path.join(base, case), case, fail)
        except Exception as error:
            fail(None, "unexpected error: %s: %s" % (type(error).__name__, error))
        for grader, reason in failures:
            where = "%s/%s" % (milestone, case) + ("/" + grader if grader else "")
            print("FAIL %s: %s" % (where, reason))
        if failures:
            status = 1
        else:
            print("PASS %s/%s" % (milestone, case))
    return status


sys.exit(main())
PYEOF
}

re_main() {
  local milestone="" task_dir="" plugin_root="" rehearse=0 check=0 pt="" pr root log left rc=0
  local name_re='^[a-z0-9]+(-[a-z0-9]+)*$'
  local args=("$@")
  while [ $# -gt 0 ]; do
    case "$1" in
      --milestone | --task-dir | --plugin-root)
        if [ $# -lt 2 ] || [ -z "$2" ]; then re_usage "missing value for $1"; return 2; fi
        case "$2" in
          --*) re_usage "missing value for $1"; return 2 ;;
        esac
        case "$1" in
          --milestone) milestone="$2" ;;
          --task-dir) task_dir="$2" ;;
          *) plugin_root="$2" ;;
        esac
        shift 2
        ;;
      --rehearse) rehearse=1; shift ;;
      --check) check=1; shift ;;
      *) re_usage "unknown option: $1"; return 2 ;;
    esac
  done
  if [ -z "$milestone" ]; then re_usage "--milestone is required"; return 2; fi
  if ! [[ "$milestone" =~ $name_re ]] || [ "$milestone" = results ]; then
    re_usage "bad milestone name: $milestone"
    return 2
  fi
  if [ "$rehearse" = 1 ] && [ "$check" = 1 ]; then re_usage "--rehearse and --check exclude each other"; return 2; fi
  RE_CMD="$(re_command ${args[@]+"${args[@]}"})"

  # Secret paths are refused unread: first the text, then the physical path of an existing directory.
  if a40_secret_path "$milestone"; then re_refuse "--milestone names a secret path"; return 1; fi
  if [ -z "$plugin_root" ]; then plugin_root="$RE_ROOT/plugins/harness"; fi
  if a40_secret_path "$plugin_root"; then re_refuse "--plugin-root names a secret path"; return 1; fi
  if [ -n "$task_dir" ]; then
    if a40_secret_path "$task_dir"; then re_refuse "--task-dir names a secret path"; return 1; fi
    if [ -d "$task_dir" ]; then
      pt="$(h_realpath "$task_dir")" || { re_refuse "cannot resolve $task_dir"; return 1; }
      if a40_secret_path "$pt"; then re_refuse "--task-dir resolves to a secret path"; return 1; fi
    fi
  fi
  pr=""
  if [ -d "$plugin_root" ]; then
    pr="$(h_realpath "$plugin_root")" || { re_refuse "cannot resolve $plugin_root"; return 1; }
    if a40_secret_path "$pr"; then re_refuse "--plugin-root resolves to a secret path"; return 1; fi
  fi

  # --check: up to the python3 probe only shell builtins and basic text tools may run.
  if [ "$check" = 1 ]; then
    case "$plugin_root" in
      /*) ;;
      *) re_refuse "--plugin-root is not an absolute path: $plugin_root"; return 1 ;;
    esac
    if [ ! -d "$plugin_root" ]; then
      echo "role-evals: no plugin root directory: $plugin_root" >&2
      return 2
    fi
    if ! command -v python3 >/dev/null 2>&1; then
      printf 'DEFERRED (tool-absent:python3): %s\n' "$RE_CMD"
      echo "role-evals: python3 is absent; nothing was checked" >&2
      return 3
    fi
    re_check "$plugin_root/evals/$milestone" "$milestone" || rc=$?
    return "$rc"
  fi

  if [ -n "$task_dir" ] && [ ! -d "$task_dir" ]; then
    re_refuse "--task-dir is not an existing directory: $task_dir"
    return 1
  fi
  # Consent comes before the .worktrees refusal: the bare command run from a worktree must end here.
  if [ -z "$task_dir" ] || ! re_consent "$pt/research/answers.md"; then
    printf 'DEFERRED (owner-consent): %s\n' "$RE_CMD"
    echo "role-evals: no consent: give --task-dir with a line \"LIVE-ROLE-EVALS: usd=<budget>\" in its research/answers.md; nothing was written or called" >&2
    return 1
  fi
  printf 'OWNER-LINE: %s\n' "$RE_LINE"

  case "$plugin_root" in
    /*) ;;
    *) re_refuse "--plugin-root is not an absolute path: $plugin_root"; return 1 ;;
  esac
  if [ -z "$pr" ]; then re_refuse "--plugin-root is not an existing directory: $plugin_root"; return 1; fi
  # Lower case: on a case-insensitive file system h_realpath keeps the typed spelling of a component.
  case "$(printf '%s/' "$pr" | tr '[:upper:]' '[:lower:]')" in
    */.worktrees/*) re_refuse "--plugin-root resolves under a .worktrees directory: $pr"; return 1 ;;
  esac
  if [ "$rehearse" != 1 ]; then
    if ! command -v claude >/dev/null 2>&1; then
      printf 'DEFERRED (tool-absent:claude): %s\n' "$RE_CMD"
      echo "role-evals: claude is absent; nothing was run" >&2
      return 3
    fi
  fi
  if ! command -v jq >/dev/null 2>&1; then
    printf 'DEFERRED (tool-absent:jq): %s\n' "$RE_CMD"
    echo "role-evals: jq is absent; nothing was run" >&2
    return 3
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    printf 'DEFERRED (tool-absent:python3): %s\n' "$RE_CMD"
    echo "role-evals: python3 is absent; nothing was run" >&2
    return 3
  fi
  re_check "$pr/evals/$milestone" "$milestone" || rc=$?
  if [ "$rc" != 0 ]; then
    re_refuse "the offline check of milestone $milestone failed (exit $rc)"
    return 1
  fi

  root="$pt/execution/role-evals"
  if [ "$rehearse" = 1 ]; then
    re_rehearse "$root" "$pr" "$milestone" || return 1
    return 0
  fi
  if [ ! -s "$root/budget.tsv" ]; then
    log="$root/rehearsal.log"
    if [ ! -f "$log" ] || [ "$(tail -n 1 "$log")" != "REHEARSAL-PASS" ]; then
      re_refuse "no rehearsal pass line in $log; run: $RE_CMD --rehearse"
      return 1
    fi
  fi

  re_run claude "$root" "$pr" "$milestone" || return 1
  left="$(re_remaining "$root/budget.tsv")" || { re_refuse "cannot read $root/budget.tsv"; return 1; }
  printf 'REPORT: %s\n' "$RE_RUN_DIR"
  if [ "$RE_COST" = "-" ]; then echo "COST: unknown"; else printf 'COST: %s\n' "$RE_COST"; fi
  printf 'REMAINING: %s\n' "$left"
  if [ "$RE_RC" != 0 ]; then
    echo "role-evals: claude plugin eval exited $RE_RC" >&2
    rc=1
  fi
  if [ "$RE_COST" = "-" ]; then
    echo "role-evals: no aggregate-result.json with a numeric costUsd in $RE_RUN_DIR" >&2
    rc=1
  fi
  return "$rc"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then re_main "$@"; fi
