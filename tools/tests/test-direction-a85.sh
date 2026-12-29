#!/usr/bin/env bash
# Acceptance test of A85: a service project and a mobile project go through the shipped direction tools, from census
# and drafts to card readiness and the owner inbox. Every condition of A85 has a passing assertion and a failing
# control (a planted input, or one product guard switched off in a scratch copy of the plugin).
# It does not prove that a model produces the recordings: the claude stub only replays them.
# Exit 0 when every assertion passes, 1 otherwise. A missing jq, git or python3 prints one DEFERRED line.
# It writes only in scratch and makes no network or model call.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"
# shellcheck source=tools/tests/fixtures/direction/kit/kit.sh
# shellcheck disable=SC1091
. "$here/fixtures/direction/kit/kit.sh"

for tool in jq git python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    t_defer "direction acceptance" "bash tools/tests/test-direction-a85.sh" "$tool"
    t_summary
  fi
done

unset HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT HARNESS_PROJECT_MAX_CARDS HARNESS_MAIN_BRANCH \
  HARNESS_PROJECT_CONTEXT_MAX_BYTES
plugin="$root/plugins/harness"
# Called directly: its exports must reach this shell.
kit_repo

direction="$plugin/bin/harness-direction"
project="$plugin/bin/harness-project"
verify="$plugin/bin/harness-verify"
inbox="$plugin/bin/harness-inbox"
board="$plugin/bin/harness-board"
rubric="$plugin/docs/rubrics/direction.md"
fx="$here/fixtures/direction/drafter"
gates="$here/fixtures/direction/project-gates"
a85="$here/fixtures/direction/a85"
weblog="$fx/web.jsonl"
io="$(t_tmpdir)"
io="$(cd "$io" && pwd -P)"

# The one bash fence under the heading "## Coverage check" of the rubric.
awk '/^## /{on = ($0 == "## Coverage check"); next} on && /^```bash$/{f = 1; next} f && /^```$/{exit} f' \
  "$rubric" >"$io/coverage.sh"
t_assert_exit 0 test -s "$io/coverage.sh"

# ---- helpers -----------------------------------------------------------------------------------------------

# capture <command> [args...]: sets RC, OUT and ERR; stdout goes to $io/out and stderr to $io/err.
RC=0
OUT=""
ERR=""
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out")"
  ERR="$(cat "$io/err")"
}

# parse_page <file>: the parsed page as JSON, from the parser of the plugin.
parse_page() (
  export HARNESS_DIRECTION_SELF_ROOT="$plugin"
  # shellcheck source=/dev/null
  . "$plugin/lib/portable.sh"
  # shellcheck source=/dev/null
  . "$plugin/lib/direction-page.sh"
  direction_page_parse "$1"
)

# parse_pages <pages dir> <out file>: a JSON array of the parsed pages of the directory.
parse_pages() {
  local page
  : >"$io/parsed-stream"
  for page in "$1"/*.md; do
    parse_page "$page" >>"$io/parsed-stream" || return 2
  done
  jq -s . "$io/parsed-stream" >"$2" || return 2
}

# open_asks: page text on stdin, one aspect#entry line for each open entry whose level (its own, else the page
# level) is ask.
open_asks() {
  awk '
    function flush() {
      if (id != "" && state == "open" && (own != "" ? own : level) == "ask") print aspect "#" id
      id = ""; state = ""; own = ""
    }
    /^aspect: / { flush(); aspect = $2; level = ""; next }
    /^level: / { level = $2; next }
    /^### / { flush(); id = $2; next }
    /^## / { flush(); next }
    /^- state: / { if (id != "") state = $3; next }
    /^- level: / { if (id != "") own = $3; next }
    END { flush() }
  ' | LC_ALL=C sort
}

# count_md <directory>: the number of Markdown files directly in it.
count_md() {
  local f n=0
  for f in "$1"/*.md; do
    if [ -f "$f" ]; then n=$((n + 1)); fi
  done
  printf '%s\n' "$n"
}

# no_match <file> <grep options...>: succeeds only when grep ran and found nothing.
# shellcheck disable=SC2329 # called by name through t_assert_exit and other such functions
no_match() {
  local f="$1" rc=0
  shift
  grep -q "$@" "$f" || rc=$?
  [ "$rc" -eq 1 ]
}

# trace_ok <pages dir> <brief>: every direction statement is a proposal or names a non-blank line of the brief.
# 1 it does not, 3 the check itself failed.
# shellcheck disable=SC2329 # called by name through t_assert_exit
trace_ok() {
  parse_pages "$1" "$io/trace.json" || return 2
  python3 -I - "$io/trace.json" "$2" <<'PY'
import json
import os
import re
import sys

sys.excepthook = lambda *error: os._exit(3)

pages = json.load(open(sys.argv[1], encoding="utf-8"))
brief = open(sys.argv[2], encoding="utf-8").read().split("\n")
statements = 0
for parsed in pages:
    for entry in parsed["entries"]:
        if entry["section"] != "direction":
            continue
        statements += 1
        if entry["proposal"] == "yes":
            continue
        match = re.fullmatch(r"task\.md:([1-9][0-9]*)", entry["source"] or "")
        number = int(match.group(1)) if match else 0
        if not 0 < number <= len(brief) or not brief[number - 1].strip():
            sys.exit(1)
sys.exit(0 if statements else 1)
PY
}

# options_ok <pages dir>: every open ask point has two or more options, and each option has one claim line with a
# URL, one cost of reversing and one fit with the existing code. 1 it does not, 3 the check itself failed.
# shellcheck disable=SC2329 # called by name through t_assert_exit
options_ok() {
  parse_pages "$1" "$io/options.json" || return 2
  python3 -I - "$io/options.json" "$1" <<'PY'
import json
import os
import re
import sys

sys.excepthook = lambda *error: os._exit(3)

points = 0
for parsed in json.load(open(sys.argv[1], encoding="utf-8")):
    page = parsed["page"]
    path = os.path.join(sys.argv[2], page["aspect"] + ".md")
    lines = open(path, encoding="utf-8").read().split("\n")
    for entry in parsed["entries"]:
        if entry["state"] != "open" or (entry["level"] or page["level"]) != "ask":
            continue
        points += 1
        blocks = []
        for line in lines[entry["line"] - 1:entry["end_line"]]:
            if re.match(r"Option [A-Z]: ", line):
                blocks.append([])
            elif blocks:
                blocks[-1].append(line)
        if len(blocks) < 2:
            sys.exit(1)
        for block in blocks:
            counts = (
                sum(1 for line in block if re.match(r"\s*F-[0-9]+ ", line) and "URL " in line),
                sum(1 for line in block if "cost of reversing: " in line),
                sum(1 for line in block if "fit with the existing code: " in line),
            )
            if counts != (1, 1, 1):
                sys.exit(1)
sys.exit(0 if points else 1)
PY
}

# facts_match_census <pages dir> <census.json>: the fact entries hold dependencies, modules and languages, and every
# fact entry equals the census. 1 it does not, 3 the check itself failed.
# shellcheck disable=SC2329 # called by name through t_assert_exit
facts_match_census() {
  parse_pages "$1" "$io/stack.json" || return 2
  python3 -I - "$io/stack.json" "$2" <<'PY'
import json
import os
import sys

sys.excepthook = lambda *error: os._exit(3)

pages = json.load(open(sys.argv[1], encoding="utf-8"))
census = json.load(open(sys.argv[2], encoding="utf-8"))
facts = [entry for parsed in pages for entry in parsed["entries"] if entry["state"] == "fact"]
for field in ("dependencies", "modules", "languages"):
    if not any(entry["field"] == field for entry in facts):
        sys.exit(1)
for entry in facts:
    field = entry["field"]
    if field in ("build_settings", "platform_targets"):
        have = sorted((item["name"], item["value"]) for item in entry["value"])
        want = sorted({(item["name"], item["value"]) for item in census[field]})
    else:
        have = sorted(entry["value"])
        want = sorted({item["name"] for item in census[field]})
    if have != want:
        sys.exit(1)
PY
}

# settled_ok <pages dir> <tree> <aspect#entry>...: every named point exists, is live, is a fact or inferred, holds no
# option and names a non-blank line of a file of the tree as its source. 1 it does not or no point is named, 2 the
# pages cannot be parsed, 3 the check itself failed.
# shellcheck disable=SC2329 # called by name through t_assert_exit
settled_ok() {
  parse_pages "$1" "$io/settled.json" || return 2
  python3 -I - "$io/settled.json" "$1" "$2" "${@:3}" <<'PY'
import json
import os
import re
import sys

sys.excepthook = lambda *error: os._exit(3)

pages = json.load(open(sys.argv[1], encoding="utf-8"))
tree = sys.argv[3]
named = sys.argv[4:]
for point in named:
    aspect, _, ident = point.partition("#")
    found = [
        entry
        for parsed in pages
        if parsed["page"]["aspect"] == aspect
        for entry in parsed["entries"]
        if entry["id"] == ident
    ]
    if len(found) != 1:
        sys.exit(1)
    entry = found[0]
    if entry["superseded"] is not None or entry["state"] not in ("fact", "inferred"):
        sys.exit(1)
    lines = open(os.path.join(sys.argv[2], aspect + ".md"), encoding="utf-8").read().split("\n")
    if any(re.match(r"Option [A-Z]: ", line) for line in lines[entry["line"] - 1:entry["end_line"]]):
        sys.exit(1)
    match = re.fullmatch(r"(.+):([1-9][0-9]*)", entry["source"] or "")
    if not match or os.path.isabs(match.group(1)) or ".." in match.group(1).split("/"):
        sys.exit(1)
    target = os.path.join(tree, match.group(1))
    if not os.path.isfile(target):
        sys.exit(1)
    text = open(target, encoding="utf-8").read().split("\n")
    number = int(match.group(2))
    if number > len(text) or not text[number - 1].strip():
        sys.exit(1)
sys.exit(0 if named else 1)
PY
}

# census_projection <census.json>: the planted facts of a census in one stable line.
census_projection() {
  jq -cS '{languages: ([.languages[].name] | unique), dependencies: ([.dependencies[].name] | unique),
    frameworks: ([.frameworks[].name] | unique), modules: ([.modules[] | {name, depends_on}] | sort_by(.name)),
    platform_targets: ([.platform_targets[] | {name, value}] | sort_by(.name))}' "$1"
}

# census_modules <census.json>: the module graph of a census in one stable line.
census_modules() { jq -cS '[.modules[] | {name, depends_on}] | sort_by(.name)' "$1"; }

# coverage: runs the coverage block of the rubric on the candidates and pages of the current project.
# shellcheck disable=SC2329 # called by name through capture
coverage() {
  env TASK_DIR="$proj" PROJECT_DIR="$KIT_REPO" CLAUDE_PLUGIN_ROOT="$plugin" bash "$io/coverage.sh"
}

# project_setup <set> <brief>: the fixture tree committed in KIT_REPO, and the project directory in proj.
proj=""
project_setup() {
  cp -R "$fx/$1/tree/." "$KIT_REPO/"
  git -C "$KIT_REPO" add -A
  git -C "$KIT_REPO" commit -q -m tree
  proj="$KIT_REPO/.tasks/ABC-001-shop"
  mkdir -p "$proj/plan" "$proj/research/direction"
  cp "$KIT_BRIEFS/$2" "$proj/task.md"
  cp "$gates/features.json" "$proj/features.json"
  cp "$gates/spec.md" "$proj/research/spec.md"
}

# approve_copies <set>: each replayed candidate with its approval changed, under the same file name.
approve_copies() {
  local f
  mkdir -p "$io/approved-$1"
  for f in "$proj/research/direction"/*.md; do
    sed 's/^approval: draft$/approval: approved/' "$f" >"$io/approved-$1/${f##*/}"
  done
}

# write_pages <candidate>...: page write into the current project, which has to succeed.
write_pages() {
  capture "$direction" page write --tree "$KIT_REPO" --project-dir "$proj" "$@"
  t_assert_eq 0 "$RC" "page write ${1##*/}: [$ERR]"
}

# open_list: the open ask points of the approved pages of the current project, into $io/open.
open_list() {
  capture "$direction" context --tree "$KIT_REPO" --project-dir "$proj" '**'
  t_assert_eq 0 "$RC" "context of every approved page: [$ERR]"
  open_asks <"$io/out" >"$io/open"
}

readiness() { capture "$project" readiness --project-dir "$proj" "$@"; }

# mutant <name> <file of the plugin> <sed program>: a copy of the plugin in $io/<name> with one guard switched off.
mutant() {
  cp -R "$plugin" "$io/$1"
  sed "$3" "$plugin/$2" >"$io/$1/$2"
  t_assert_exit 1 cmp -s "$plugin/$2" "$io/$1/$2"
}

# ---- census, drafts and the checks on the drafts -----------------------------------------------------------

# draft_checks <set> <number of aspects> <census literal>: runs on the project of project_setup.
draft_checks() {
  local set="$1" count="$2" want="$3" rec="$fx/$1/recorded" pages="$KIT_REPO/docs/direction"
  local census="$io/census-$1.json" ids="$io/ids-$1" id rc moved plant claims f

# condition: census-facts
  capture "$direction" census --tree "$KIT_REPO"
  t_assert_eq 0 "$RC" "$set: census [$ERR]"
  cp "$io/out" "$census"
  t_assert_eq "$want" "$(census_projection "$census")" "$set: planted census facts"
  t_assert_exit 0 jq -e '[.. | objects | select(has("state")) | .state] | length > 0 and all(. == "fact")' "$census"

# condition: drafts-for-every-aspect
  rc=0
  (cd "$KIT_REPO" && "$direction" aspects >"$io/aspects-$set.json") || rc=$?
  t_assert_eq 0 "$rc" "$set: aspects"
  jq -r '.aspects[].id' "$io/aspects-$set.json" | LC_ALL=C sort >"$ids"
  t_assert_eq "$count" "$(grep -c '' "$ids" || true)" "$set: number of aspects"
  while IFS= read -r id; do
    rc=0
    KIT_CLAUDE_REPLAY="$rec/$id.md" claude -p "draft $id" >"$proj/research/direction/$id.md" || rc=$?
    t_assert_eq 0 "$rc" "$set: replay $id"
  done <"$ids"
  t_assert_exit 98 env "KIT_CLAUDE_REPLAY=$rec/no-such-aspect.md" claude -p "draft no-such-aspect"
  : >"$io/recorded-names"
  for f in "$rec"/*.md; do
    f="${f##*/}"
    printf '%s\n' "${f%.md}" >>"$io/recorded-names"
  done
  t_assert_eq "$(cat "$ids")" "$(LC_ALL=C sort "$io/recorded-names")" "$set: recorded names equal the aspect ids"

  capture coverage
  t_assert_eq 0 "$RC" "$set: coverage [$ERR]"
  t_assert_contains "$OUT" "coverage: all $count aspects covered"
  moved=data
  if [ "$set" = mobile ]; then moved=devices; fi
  mv "$proj/research/direction/$moved.md" "$io/moved.md"
  capture coverage
  t_assert_eq 1 "$RC" "$set: coverage without $moved"
  t_assert_contains "$OUT" "coverage: $moved: no direction and no stated reason"
  mv "$io/moved.md" "$proj/research/direction/$moved.md"

  write_pages "$proj/research/direction"/*.md
  t_assert_eq "$count" "$(count_md "$pages")" "$set: written pages"
  capture "$direction" applicable --tree "$KIT_REPO" --project-dir "$proj" --drafts
  t_assert_eq 0 "$RC" "$set: drafts [$ERR]"
  t_assert_eq "$(cat "$ids")" "$(printf '%s\n' "$OUT" | LC_ALL=C sort)" "$set: every page is a draft"

# condition: settled-points-are-not-asked
  local -a settled
  local point entry kind
  if [ "$set" = mobile ]; then
    settled=('architecture-and-stack#data-store' 'architecture-and-stack#build-system' 'architecture-and-stack#layers')
  else
    settled=('architecture-and-stack#data-store')
  fi
  t_assert_exit 0 settled_ok "$pages" "$fx/$set/tree" "${settled[@]}"
  for point in "${settled[@]}"; do
    entry="${point#*#}"
    plant="$io/settled-$set-$entry"
    mkdir -p "$plant/state" "$plant/option"
    awk -v head="### $entry" '/^##/ { on = ($0 == head) } on && /^- state: (fact|inferred)$/ { $0 = "- state: open" }
      { print }' "$pages/architecture-and-stack.md" >"$plant/state/architecture-and-stack.md"
    awk -v head="### $entry" '/^##/ { if (on) print "Option A: x"; on = ($0 == head) } { print }
      END { if (on) print "Option A: x" }' "$pages/architecture-and-stack.md" >"$plant/option/architecture-and-stack.md"
    for kind in state option; do
      t_assert_exit 1 cmp -s "$pages/architecture-and-stack.md" "$plant/$kind/architecture-and-stack.md"
      t_assert_exit 1 settled_ok "$plant/$kind" "$fx/$set/tree" "$point"
    done
  done
  mkdir -p "$io/settled-empty-$set"
  t_assert_exit 2 settled_ok "$io/settled-empty-$set" "$fx/$set/tree" "${settled[@]}"

# condition: open-ask-points-reach-owner
  open_list
  t_assert_eq "" "$(cat "$io/open")" "$set: no point of a draft page reaches the open list"

# condition: statements-traced-or-proposed
  t_assert_exit 0 trace_ok "$pages" "$proj/task.md"
  plant="$io/trace-$set"
  mkdir -p "$plant/tree" "$plant/task" "$plant/recorded" "$plant/nosource" "$plant/line"
  cp -R "$fx/$set/tree/." "$plant/tree/"
  git -C "$plant/tree" init -q
  git -C "$plant/tree" add -A
  cp "$rec/data.md" "$plant/recorded/data.md"
  t_assert_exit 0 trace_ok "$plant/recorded" "$proj/task.md"
  t_assert_exit 0 "$direction" page write --tree "$plant/tree" --project-dir "$plant/task" "$plant/recorded/data.md"
  sed '/^- source: task\.md:17$/d' "$rec/data.md" >"$plant/nosource/data.md"
  t_assert_exit 1 cmp -s "$rec/data.md" "$plant/nosource/data.md"
  capture "$direction" page write --tree "$plant/tree" --project-dir "$plant/task" "$plant/nosource/data.md"
  t_assert_eq 1 "$RC" "$set: a statement without a mark: exit"
  t_assert_contains "$ERR" "page-statement-mark"
  sed 's/^- source: task\.md:17$/- source: task.md:999/' "$rec/data.md" >"$plant/line/data.md"
  t_assert_exit 1 cmp -s "$rec/data.md" "$plant/line/data.md"
  t_assert_exit 1 trace_ok "$plant/line" "$proj/task.md"

# condition: open-ask-points-have-cited-options
  t_assert_exit 0 options_ok "$pages"
  plant="$io/options-$set"
  mkdir -p "$plant/recorded" "$plant/option" "$plant/claim" "$plant/cost"
  cp "$rec/data.md" "$plant/recorded/data.md"
  t_assert_exit 0 options_ok "$plant/recorded"
  awk '!done && /^Option B: / { done = 1; next } { print }' "$rec/data.md" >"$plant/option/data.md"
  sed '/^  F-6 /d' "$rec/data.md" >"$plant/claim/data.md"
  awk '!done && /cost of reversing: / { done = 1; next } { print }' "$rec/data.md" >"$plant/cost/data.md"
  for f in option claim cost; do
    t_assert_exit 1 cmp -s "$rec/data.md" "$plant/$f/data.md"
    t_assert_exit 1 options_ok "$plant/$f"
  done

# condition: census-facts
  t_assert_exit 0 facts_match_census "$pages" "$census"
  plant="$io/facts-$set"
  mkdir -p "$plant"
  cp "$pages"/*.md "$plant/"
  awk 'prev == "- field: dependencies" { sub(/\[/, "[\"invented-library\", ") } { print; prev = $0 }' \
    "$pages/architecture-and-stack.md" >"$plant/architecture-and-stack.md"
  t_assert_exit 1 cmp -s "$pages/architecture-and-stack.md" "$plant/architecture-and-stack.md"
  t_assert_exit 1 facts_match_census "$plant" "$census"

  plant="$io/census-plant-$set"
  cp -R "$fx/$set/tree" "$plant"
  if [ "$set" = service ]; then
    t_assert_exit 0 test -f "$plant/packages/notify/package.json"
    rm "$plant/packages/notify/package.json"
    t_assert_exit 1 test -e "$plant/packages/notify/package.json"
  else
    grep -vF -e 'project(":core-storage")' "$fx/$set/tree/app/build.gradle.kts" >"$plant/app/build.gradle.kts" || true
    t_assert_exit 1 cmp -s "$fx/$set/tree/app/build.gradle.kts" "$plant/app/build.gradle.kts"
  fi
  git -C "$plant" init -q
  git -C "$plant" add -A
  capture "$direction" census --tree "$plant"
  t_assert_eq 0 "$RC" "$set: census of the planted tree [$ERR]"
  if [ "$set" = service ]; then
    t_assert_eq '[{"depends_on":[],"name":"@booking/api"}]' "$(census_modules "$io/out")" \
      "service: without the second manifest"
  else
    t_assert_eq '[{"depends_on":[],"name":":app"},{"depends_on":[],"name":":core-storage"}]' \
      "$(census_modules "$io/out")" "mobile: without the module dependency"
  fi

# condition: sources-looked-up
  capture "$verify" research-lint "$rec" --web-log "$weblog"
  t_assert_eq 0 "$RC" "$set: research lint [$OUT]"
  claims="$(sed -n 's/^PASS research-lint: [0-9]* file(s), \([0-9]*\) claim(s).*/\1/p' "$io/out")"
  t_assert_exit 0 test "${claims:-0}" -gt 0

  # Only now: the assertions above are about drafts.
  approve_copies "$set"
}

# approve_all <set> <expected open ask points>: every page approved, then the points the owner is asked about.
approve_all() {
  write_pages "$io/approved-$1"/*.md
  capture "$direction" applicable --tree "$KIT_REPO" --project-dir "$proj" --drafts
  t_assert_eq 0 "$RC" "$1: drafts after approval [$ERR]"
  t_assert_eq "" "$OUT" "$1: no draft is left"
# condition: open-ask-points-reach-owner
  open_list
  t_assert_eq "$2" "$(cat "$io/open")" "$1: the open ask points"
}

# ---- the service project -----------------------------------------------------------------------------------

project_setup service service.md
draft_checks service 12 '{"dependencies":["@booking/notify","express","pg"],"frameworks":["Express"],"languages":["JavaScript"],"modules":[{"depends_on":["@booking/notify"],"name":"@booking/api"},{"depends_on":[],"name":"@booking/notify"}],"platform_targets":[{"name":"node","value":">=20"}]}'

service_data="$fx/service/recorded/data.md"
mkdir -p "$io/lint-url" "$io/lint-nourl" "$io/lint-preferred"

# condition: sources-looked-up
capture "$verify" research-lint "$a85/report-extra-aspect.md" --web-log "$weblog"
t_assert_eq 0 "$RC" "the drafter report: research lint [$OUT]"
sed 's#URL https://example\.org/service/data/data-model-a;#URL https://example.org/service/data/never-fetched;#' \
  "$service_data" >"$io/lint-url/data.md"
t_assert_exit 1 cmp -s "$service_data" "$io/lint-url/data.md"
capture "$verify" research-lint "$io/lint-url/data.md" --web-log "$weblog"
t_assert_eq 1 "$RC" "a URL that was not fetched: exit"
t_assert_contains "$OUT" "RSL-NOFETCH"
# The switched-off control: without the web log the same file passes.
capture "$verify" research-lint "$io/lint-url/data.md"
t_assert_eq 0 "$RC" "a URL that was not fetched, without the web log [$OUT]"
sed 's#URL https://example\.org/service/data/data-model-a; ##' "$service_data" >"$io/lint-nourl/data.md"
t_assert_exit 1 cmp -s "$service_data" "$io/lint-nourl/data.md"
capture "$verify" research-lint "$io/lint-nourl/data.md" --web-log "$weblog"
t_assert_eq 1 "$RC" "a claim without a URL: exit"
t_assert_contains "$OUT" "RSL-NOURL"

# condition: no-option-preferred
capture "$verify" research-lint "$service_data" --web-log "$weblog"
t_assert_eq 0 "$RC" "the recorded page marks no option [$OUT]"
sed 's/^Option A: Current bookings with a separate change log$/& (recommended)/' "$service_data" \
  >"$io/lint-preferred/data.md"
t_assert_exit 1 cmp -s "$service_data" "$io/lint-preferred/data.md"
capture "$verify" research-lint "$io/lint-preferred/data.md" --web-log "$weblog"
t_assert_eq 1 "$RC" "a preferred option: exit"
t_assert_contains "$OUT" "RSL-PREFERRED"

approve_all service 'architecture-and-stack#build-system
architecture-and-stack#layers
data#data-model
data#retention
data#schema-changes
dependencies-and-tools#messaging-provider
security-and-privacy#authentication
security-and-privacy#secret-handling'
service_pages="$KIT_REPO/docs/direction"

# ---- the mobile project: drafts bind nobody ----------------------------------------------------------------

kit_repo
project_setup mobile mobile-app.md
draft_checks mobile 14 '{"dependencies":["androidx.room:room-runtime"],"frameworks":["Android"],"languages":["Kotlin"],"modules":[{"depends_on":[":core-storage"],"name":":app"},{"depends_on":[],"name":":core-storage"}],"platform_targets":[{"name":"minSdk","value":"26"},{"name":"targetSdk","value":"35"}]}'

mobile_open='data#data-model
data#retention
data#schema-changes
data#sync-method
security-and-privacy#permissions
security-and-privacy#personal-data
security-and-privacy#secret-handling'
pages="$KIT_REPO/docs/direction"
decomposition="$proj/plan/decomposition.json"
fixture_cards="$a85/decomposition-mobile.json"
demo="$KIT_REPO/.tasks/DEMO-002-plan"
part="$demo/plan/01.md"
mkdir -p "$demo/plan"
jq '.cards[0].goal="Store the list."' "$fixture_cards" >"$decomposition"
printf '\n## Goal\n\nA goal.\n\n## Acceptance\n\n- One bullet\n' >"$io/body.md"
"$board" --board-dir "$HARNESS_BOARD_DIR" add plain ABC-910-store "Store the list" --set project=ABC-001-shop \
  --set spec_refs=FR-1 --set areas=app/src --body-file "$io/body.md" >/dev/null
# shellcheck disable=SC2016 # literal Markdown backticks around the path, not a command substitution
printf '# 01\n\n## Files touched\n- `app/src/Store.kt`\n\n## Steps\n\nStore the list.\n' >"$part"

# card_context <plugin dir>, cite_part <plugin dir>, lint_cards <plugin dir>: the three places a page binds.
card_context() {
  capture "$1/bin/harness-project" card-context ABC-910-store --root "$KIT_REPO" --tree "$KIT_REPO"
}
cite_part() { capture "$1/bin/harness-direction" cite-check --tree "$KIT_REPO" --task-dir "$demo" "$part"; }
lint_cards() { capture "$1/bin/harness-project" lint --project-dir "$proj"; }
cite_line() { printf 'LINT cite store %s: no live entry of this governing page is cited' "$1"; }

# Drafts only.
# condition: unapproved-binds-no-card-context
card_context "$plugin"
t_assert_eq 0 "$RC" "drafts: card context [$ERR]"
t_assert_contains "$OUT" "Store the list"
t_assert_not_contains "$OUT" "## Direction context"

# condition: unapproved-binds-no-plan-check
cite_part "$plugin"
t_assert_eq 0 "$RC" "drafts: plan check [$OUT$ERR]"
t_assert_eq "" "$OUT" "drafts: no plan finding"

# condition: unapproved-binds-no-lint
lint_cards "$plugin"
t_assert_eq 0 "$RC" "drafts: lint [$OUT$ERR]"
t_assert_exit 0 grep -qxF -e 'lint: 0 finding(s)' "$io/out"

# condition: drafts-stop-readiness
readiness
t_assert_eq 1 "$RC" "drafts: readiness exit [$ERR]"
t_assert_eq 14 "$(grep -c '^LINT draft-page ' "$io/out" || true)" "drafts: one line for each draft page"
while IFS= read -r id; do
  t_assert_exit 0 grep -qxF -e "LINT draft-page $id" "$io/out"
done <"$io/ids-mobile"
mutant plug-drafts bin/harness-project 's/"--drafts")\]$/"--drafts") if False]/'
capture "$io/plug-drafts/bin/harness-project" readiness --project-dir "$proj"
t_assert_eq 0 "$RC" "draft list switched off: readiness exit [$OUT$ERR]"
t_assert_exit 0 grep -qxF -e 'CARD store READY' "$io/out"
t_assert_not_contains "$OUT" "LINT draft-page"

# One approved page, the others still drafts.
write_pages "$io/approved-mobile/code-style.md"

# condition: unapproved-binds-no-card-context
card_context "$plugin"
t_assert_eq 0 "$RC" "one approved page: card context [$ERR]"
t_assert_contains "$OUT" "aspect: code-style"
t_assert_not_contains "$OUT" "aspect: data"

# condition: unapproved-binds-no-plan-check
cite_part "$plugin"
t_assert_eq 1 "$RC" "one approved page: plan check [$ERR]"
t_assert_eq 1 "$(grep -c '' "$io/out" || true)" "one approved page: one plan finding"
t_assert_contains "$OUT" "code-style: no live entry of this governing page is cited"

# condition: unapproved-binds-no-lint
lint_cards "$plugin"
t_assert_eq 1 "$RC" "one approved page: lint [$ERR]"
t_assert_exit 0 grep -qxF -e "$(cite_line code-style)" "$io/out"
t_assert_exit 0 grep -qxF -e 'lint: 1 finding(s)' "$io/out"

# shellcheck disable=SC2016 # a literal sed program: the dollar signs belong to the product source
mutant plug-approved lib/direction-context.sh \
  's/if \[ "${line%% \*}" = approved \]; then/if [ -n "$line" ]; then/; s/approved="$approved${line#approved }"/approved="$approved${line#* }"/'

# condition: unapproved-binds-no-card-context
card_context "$io/plug-approved"
t_assert_contains "$OUT" "aspect: data"

# condition: unapproved-binds-no-plan-check
cite_part "$io/plug-approved"
t_assert_eq 1 "$RC" "approved filter switched off: plan check [$ERR]"
t_assert_contains "$OUT" " data: no live entry of this governing page is cited"

# condition: unapproved-binds-no-lint
lint_cards "$io/plug-approved"
t_assert_exit 0 grep -qxF -e "$(cite_line data)" "$io/out"

# The data page approved with the real tool.
write_pages "$io/approved-mobile/data.md"

# condition: unapproved-binds-no-card-context
card_context "$plugin"
t_assert_contains "$OUT" "aspect: code-style"
t_assert_contains "$OUT" "aspect: data"

# condition: unapproved-binds-no-plan-check
cite_part "$plugin"
t_assert_eq 1 "$RC" "two approved pages: plan check [$ERR]"
t_assert_contains "$OUT" " data: no live entry of this governing page is cited"

# condition: unapproved-binds-no-lint
lint_cards "$plugin"
t_assert_exit 0 grep -qxF -e "$(cite_line data)" "$io/out"

# ---- the mobile project: approved pages, open points and card readiness ------------------------------------

approve_all mobile "$mobile_open"

# condition: drafts-stop-readiness
readiness
t_assert_not_contains "$OUT" "LINT draft-page"

# condition: open-ask-point-blocks-card
cp "$fixture_cards" "$decomposition"
readiness
t_assert_eq 1 "$RC" "open point cited: readiness exit [$ERR]"
t_assert_contains "$OUT" "LINT open-point store data#sync-method:"
t_assert_exit 0 grep -qxF -e 'lint: 1 finding(s)' "$io/out"
jq '.cards[0].goal |= sub(" data#sync-method"; "")' "$fixture_cards" >"$decomposition"
t_assert_exit 1 cmp -s "$fixture_cards" "$decomposition"
readiness
t_assert_exit 0 grep -qxF -e 'CARD store READY' "$io/out"
readiness --require-ready
t_assert_eq 0 "$RC" "open point not cited: every card is ready [$OUT$ERR]"

# condition: no-question-on-facts
jq '.cards[0].goal |= sub("data#sync-method$"; "architecture-and-stack#dependencies")' "$fixture_cards" \
  >"$decomposition"
t_assert_exit 1 cmp -s "$fixture_cards" "$decomposition"
readiness
t_assert_exit 0 grep -qxF -e 'CARD store READY' "$io/out"
parse_pages "$pages" "$io/facts.json"
jq -r '.[] | .page.aspect as $a | .entries[] | select(.state == "fact") | $a + "#" + .id' "$io/facts.json" \
  >"$io/fact-ids"
t_assert_exit 0 grep -qxF -e 'architecture-and-stack#dependencies' "$io/fact-ids"
open_list
t_assert_exit 0 no_match "$io/open" -xF -f "$io/fact-ids"

mkdir -p "$io/stack-open"
awk '/^##/ { on = ($0 == "### dependencies") } on && /^- (field|value):/ { next }
  on && $0 == "- state: fact" { $0 = "- state: open" } { print }' \
  "$io/approved-mobile/architecture-and-stack.md" >"$io/stack-open/architecture-and-stack.md"
t_assert_exit 1 cmp -s "$io/approved-mobile/architecture-and-stack.md" "$io/stack-open/architecture-and-stack.md"
write_pages "$io/stack-open/architecture-and-stack.md"
open_list
t_assert_eq 8 "$(grep -c '' "$io/open" || true)" "a fact rewritten as open: open ask points"
t_assert_exit 1 no_match "$io/open" -xF -f "$io/fact-ids"
readiness
t_assert_contains "$OUT" "LINT open-point store architecture-and-stack#dependencies:"
write_pages "$io/approved-mobile/architecture-and-stack.md"

# condition: open-ask-point-blocks-card
cp "$fixture_cards" "$decomposition"
mkdir -p "$io/sync-inferred" "$io/data-report"
awk '/^##/ { on = ($0 == "### sync-method") } on && $0 == "- state: open" { $0 = "- state: inferred" } { print }' \
  "$io/approved-mobile/data.md" >"$io/sync-inferred/data.md"
t_assert_exit 1 cmp -s "$io/approved-mobile/data.md" "$io/sync-inferred/data.md"
write_pages "$io/sync-inferred/data.md"
readiness
t_assert_exit 0 grep -qxF -e 'CARD store READY' "$io/out"
open_list
t_assert_eq 6 "$(grep -c '' "$io/open" || true)" "a settled point: open ask points"
sed 's/^level: ask$/level: decide-and-report/' "$io/approved-mobile/data.md" >"$io/data-report/data.md"
t_assert_exit 1 cmp -s "$io/approved-mobile/data.md" "$io/data-report/data.md"
write_pages "$io/data-report/data.md"
readiness
t_assert_exit 0 grep -qxF -e 'CARD store READY' "$io/out"
write_pages "$io/approved-mobile/data.md"
open_list
t_assert_eq "$mobile_open" "$(cat "$io/open")" "the approved pages are restored"

mutant plug-open lib/direction-context.sh 's/if not open_points or titles is None or not any/if True or not any/'
capture "$io/plug-open/bin/harness-project" readiness --project-dir "$proj" --require-ready
t_assert_eq 0 "$RC" "open gate switched off: readiness exit [$OUT$ERR]"
t_assert_exit 0 grep -qxF -e 'CARD store READY' "$io/out"

# The cited point is filed for the owner.
# condition: open-ask-points-reach-owner
capture "$direction" cite-check --tree "$KIT_REPO" --project-dir "$proj" --open-points "$decomposition"
t_assert_eq 1 "$RC" "unfiled point: cite check exit [$ERR]"
t_assert_contains "$OUT" "open-point store data#sync-method:"
t_assert_exit 3 "$inbox" list --task-dir "$proj"
claim_a='F-7 Recorded fixture claim about this option. URL https://example.org/mobile/data/sync-method-a; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.'
claim_b='F-8 Recorded fixture claim about this option. URL https://example.org/mobile/data/sync-method-b; retrieved 2026-01-15; version 1.0.0; release date 2025-11-02.'
option_a='A queue of single changes sent by a background job|https://example.org/mobile/data/sync-method-a'
option_a="$option_a|little data per send, and retries are per change|the order of changes and conflicts must be handled"
option_b='An exchange of the whole habit list when a connection returns|https://example.org/mobile/data/sync-method-b'
option_b="$option_b|simple logic on the device|more data per send and coarse conflict handling"
capture "$inbox" ask --task-dir "$proj" --id-prefix ABC-001-shop-sync-method --blocking --parked store \
  --text 'data#sync-method: how offline changes are sent. Begin the answer with one option label.' \
  --option "$option_a|$claim_a" --option "$option_b|$claim_b"
t_assert_eq 0 "$RC" "file the point: ask [$ERR]"
t_assert_eq "ABC-001-shop-sync-method-Q1" "$OUT" "file the point: question id"
t_assert_exit 0 grep -qF -e "$claim_a" "$proj/inbox/questions.md"
t_assert_exit 0 grep -qF -e "$claim_b" "$proj/inbox/questions.md"
capture "$project" decide add --project-dir "$proj" --id sync-method \
  --title 'data#sync-method: how offline changes are sent' --blocks store --inbox-id ABC-001-shop-sync-method-Q1
t_assert_eq 0 "$RC" "file the point: decide add [$OUT$ERR]"
capture "$inbox" list --task-dir "$proj"
t_assert_eq 0 "$RC" "filed point: list [$ERR]"
t_assert_eq 1 "$(grep -c '' "$io/out" || true)" "filed point: one question"
t_assert_eq 1 "$(awk -F '\t' '$2 == "open" && index($4, "data#sync-method:") == 1 { n++ } END { print n + 0 }' \
  "$io/out")" "filed point: the question is open and starts with the point"

# condition: open-ask-point-blocks-card
readiness --require-ready
t_assert_eq 3 "$RC" "filed point: readiness exit [$OUT$ERR]"
t_assert_exit 0 grep -qxF -e 'CARD store NEEDS-ANSWER decision sync-method' "$io/out"
t_assert_exit 0 grep -qxF -e 'CARD notes READY' "$io/out"

# ---- the two projects compared -----------------------------------------------------------------------------

# condition: pack-aspects-differ
t_assert_eq "" "$(LC_ALL=C comm -23 "$io/ids-service" "$io/ids-mobile")" "an aspect of the service set only"
t_assert_eq "devices store-rules " "$(LC_ALL=C comm -13 "$io/ids-service" "$io/ids-mobile" | tr '\n' ' ')" \
  "the aspects of the mobile set only"
for entry in permissions app-signing; do
  t_assert_eq 1 "$(cat "$pages"/*.md | grep -cxF -e "### $entry" || true)" "mobile: entry $entry"
  t_assert_eq 0 "$(cat "$service_pages"/*.md | grep -cxF -e "### $entry" || true)" "service: entry $entry"
done
nogradle="$io/nogradle"
cp -R "$fx/mobile/tree" "$nogradle"
for f in gradlew settings.gradle.kts app/build.gradle.kts core-storage/build.gradle.kts; do
  t_assert_exit 0 test -f "$nogradle/$f"
  rm "$nogradle/$f"
  t_assert_exit 1 test -e "$nogradle/$f"
done
git -C "$nogradle" init -q
git -C "$nogradle" add -A
rc=0
(cd "$nogradle" && "$direction" aspects >"$io/aspects-nogradle.json") || rc=$?
t_assert_eq 0 "$rc" "tree without gradle files: aspects"
t_assert_eq 12 "$(jq '.aspects | length' "$io/aspects-nogradle.json")" "tree without gradle files: no pack aspect"

# condition: census-facts
t_assert_exit 1 facts_match_census "$service_pages" "$io/census-mobile.json"

# ---- an aspect that neither set holds ----------------------------------------------------------------------

notices="$KIT_REPO/.tasks/ABC-002-notices"
report="$notices/research/08-direction.md"
mkdir -p "$notices/research"
cp "$KIT_BRIEFS/extra-aspect.md" "$notices/task.md"
rc=0
KIT_CLAUDE_REPLAY="$a85/report-extra-aspect.md" claude -p "draft report" >"$report" || rc=$?
t_assert_eq 0 "$rc" "replay the drafter report"

# proposal_ok <report> <brief>: the report asks the owner once to add or drop the further aspect of the brief.
# 1 it does not, 3 the check itself failed.
# shellcheck disable=SC2329 # called by name through t_assert_exit
proposal_ok() {
  python3 -I - "$1" "$2" <<'PY'
import json
import os
import re
import sys

sys.excepthook = lambda *error: os._exit(3)

text = open(sys.argv[1], encoding="utf-8").read()
brief = open(sys.argv[2], encoding="utf-8").read().split("\n")
blocks = re.findall(r"^```json\n(.*?)^```$", text, re.M | re.S)
if len(blocks) != 1:
    sys.exit(1)
found = [item for item in json.loads(blocks[0]) if "Content moderation" in item["question"]]
if len(found) != 1:
    sys.exit(1)
question = found[0]
if question["blocking"] is not False or "adds or drops" not in question["question"]:
    sys.exit(1)
if [option["label"] for option in question["options"]] != ["Add the aspect", "Drop the aspect"]:
    sys.exit(1)
match = re.search(r"task\.md:([1-9][0-9]*)", question["question"])
number = int(match.group(1)) if match else 0
if not 0 < number <= len(brief) or brief[number - 1] != "## Content moderation":
    sys.exit(1)
PY
}

# no_fact_question <report> <fact ids file>: no question of the report starts with the id of a fact point.
# 1 one does, 3 the check itself failed.
# shellcheck disable=SC2329 # called by name through t_assert_exit
no_fact_question() {
  python3 -I - "$1" "$2" <<'PY'
import json
import os
import re
import sys

sys.excepthook = lambda *error: os._exit(3)

text = open(sys.argv[1], encoding="utf-8").read()
facts = [line for line in open(sys.argv[2], encoding="utf-8").read().split("\n") if line]
if not facts:
    sys.exit(3)
for block in re.findall(r"^```json\n(.*?)^```$", text, re.M | re.S):
    for item in json.loads(block):
        if item["question"].startswith(tuple(facts)):
            sys.exit(1)
PY
}

# condition: further-aspect-proposed
t_assert_exit 0 proposal_ok "$report" "$notices/task.md"
awk '/^```json$/{print; print "[]"; skip = 1; next} skip && /^```$/{skip = 0} !skip' "$report" >"$io/no-proposal.md"
t_assert_exit 1 cmp -s "$report" "$io/no-proposal.md"
t_assert_exit 1 proposal_ok "$io/no-proposal.md" "$notices/task.md"
sed '/^## Content moderation$/,$d' "$notices/task.md" >"$io/no-section.md"
t_assert_exit 1 cmp -s "$notices/task.md" "$io/no-section.md"
t_assert_exit 1 proposal_ok "$report" "$io/no-section.md"

# condition: no-question-on-facts
t_assert_exit 0 no_fact_question "$report" "$io/fact-ids"
sed 's/"question": "/&architecture-and-stack#dependencies: /' "$report" >"$io/fact-question.md"
t_assert_exit 1 cmp -s "$report" "$io/fact-question.md"
t_assert_exit 1 no_fact_question "$io/fact-question.md" "$io/fact-ids"

# condition: further-aspect-proposed
mkdir -p "$io/unknown"
sed 's/^aspect: data$/aspect: content-moderation/' "$fx/mobile/recorded/data.md" >"$io/unknown/content-moderation.md"
t_assert_exit 1 cmp -s "$fx/mobile/recorded/data.md" "$io/unknown/content-moderation.md"
capture "$direction" page write --tree "$KIT_REPO" --project-dir "$proj" "$io/unknown/content-moderation.md"
t_assert_eq 1 "$RC" "a page for an aspect of neither set: exit"
t_assert_contains "$ERR" "page-aspect"
t_assert_exit 1 test -e "$pages/content-moderation.md"

# condition: proposal-reaches-sweep
number=2
for answer in 'Add the aspect' 'Drop the aspect'; do
  name="ABC-00$number-notices"
  dir="$KIT_REPO/.tasks/$name"
  id="$name-direction-Q1"
  mkdir -p "$dir/research"
  t_assert_exit 3 "$inbox" list --task-dir "$dir"
  capture "$inbox" ask --task-dir "$dir" --id-prefix "$name-direction" --parked sweep.questions --blocking \
    --text 'Direction page content-moderation: add or drop the proposed aspect Content moderation' \
    --option 'Add the aspect||Moderation rules get a place of their own|One more page to keep|' \
    --option 'Drop the aspect||No further page to keep|Moderation rules stay in the brief only|'
  t_assert_eq 0 "$RC" "$answer: ask [$ERR]"
  t_assert_eq "$id" "$OUT" "$answer: question id"
  capture "$inbox" list --task-dir "$dir"
  t_assert_eq 0 "$RC" "$answer: list [$ERR]"
  t_assert_eq 1 "$(awk -F '\t' -v id="$id" '$1 == id && $2 == "open" { n++ } END { print n + 0 }' "$io/out")" \
    "$answer: the proposal is open"
  t_assert_exit 1 test -e "$dir/research/answers.md"
  printf '## %s\n\n%s\n' "$id" "$answer" >"$dir/inbox/answers.md"
  capture "$inbox" apply --task-dir "$dir" --locks-dir "$io/locks" --board-dir "$HARNESS_BOARD_DIR"
  t_assert_eq 0 "$RC" "$answer: apply [$OUT$ERR]"
  t_assert_exit 0 grep -qE -e "^- $id \([0-9]{4}-[0-9]{2}-[0-9]{2}\): $answer\$" "$dir/research/answers.md"
  number=$((number + 1))
done

# ---- the brief asks to replace a choice of the code --------------------------------------------------------

# condition: replace-request-stays-open
# replace_kept <pages dir>: every open ask point holds its options, and data-store is open on the line of the brief
# that asks to replace it. 1 it does not, 3 the option check itself failed.
# shellcheck disable=SC2329 # called by name through t_assert_exit
replace_kept() {
  options_ok "$1" || return $?
  parse_page "$1/architecture-and-stack.md" |
    jq -e '[.entries[] | select(.id == "data-store" and .state == "open" and .source == "task.md:34")]
      | length == 1' >/dev/null
}

{ cat "$KIT_BRIEFS/service.md"
  printf '\n## Data store\n\nReplace the current data store. The replacing store is not chosen yet.\n'
} >"$io/replace-brief.md"
t_assert_eq 'Replace the current data store. The replacing store is not chosen yet.' \
  "$(sed -n '34p' "$io/replace-brief.md")" "replace brief: line 34"
kit_repo
project_setup service service.md
cp "$io/replace-brief.md" "$proj/task.md"

replace_page="$a85/replace-store/architecture-and-stack.md"
rc=0
KIT_CLAUDE_REPLAY="$replace_page" claude -p "draft architecture-and-stack" \
  >"$proj/research/direction/architecture-and-stack.md" || rc=$?
t_assert_eq 0 "$rc" "replace: replay architecture-and-stack"
write_pages "$proj/research/direction/architecture-and-stack.md"
capture "$verify" research-lint "$proj/research/direction/architecture-and-stack.md" --web-log "$weblog"
t_assert_eq 0 "$RC" "replace: research lint [$OUT]"
t_assert_exit 0 replace_kept "$KIT_REPO/docs/direction"

approve_copies replace
write_pages "$io/approved-replace"/*.md
open_list
t_assert_eq 'architecture-and-stack#build-system
architecture-and-stack#data-store
architecture-and-stack#layers' "$(cat "$io/open")" "replace: the open ask points"

# Failing controls: the point taken as a fact, one option only, and no line of the brief.
mkdir -p "$io/replace-fact" "$io/replace-option" "$io/replace-source"
awk '/^##/ { on = ($0 == "### data-store"); drop = 0 }
  on && /^Option A: / { drop = 1 }
  drop { next }
  on && $0 == "- state: open" { print "- state: fact"; next }
  on && /^- source: / {
    print; print "- field: dependencies"; print "- value: [\"@booking/notify\", \"express\", \"pg\"]"; next
  }
  { print }' "$replace_page" >"$io/replace-fact/architecture-and-stack.md"
awk '!done && /^Option B: / { done = 1; next } { print }' "$replace_page" \
  >"$io/replace-option/architecture-and-stack.md"
sed '/^- source: task\.md:34$/d' "$replace_page" >"$io/replace-source/architecture-and-stack.md"
for kind in fact option source; do
  t_assert_exit 1 cmp -s "$replace_page" "$io/replace-$kind/architecture-and-stack.md"
  t_assert_exit 1 replace_kept "$io/replace-$kind"
done

# ---- no other program was called ---------------------------------------------------------------------------

# only_claude <call record>: the record holds calls, and each is a call of the claude stub.
# shellcheck disable=SC2329 # called by name through t_assert_exit
only_claude() {
  if [ ! -s "$1" ]; then return 2; fi
  no_match "$1" -v -e '^claude '
}

t_assert_exit 0 only_claude "$KIT_CALLS"
cp "$KIT_CALLS" "$io/calls-planted"
printf '%s\n' 'curl https://example.org/' >>"$io/calls-planted"
t_assert_exit 1 only_claude "$io/calls-planted"

t_summary
