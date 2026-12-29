#!/usr/bin/env bash
# Test of the drafting topic docs/topics/research-direction.md on recorded outputs: the statements and wording of
# the topic, its notation example, a replay of one candidate page per aspect for two projects, `page write`, the
# parser against the census, the research lint with its preference finding, and a kept approved page. Runs offline
# and writes only in scratch. It asserts nothing about shipped aspect data beyond what the loader prints.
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

unset HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
kit_repo

export HARNESS_DIRECTION_SELF_ROOT="$root/plugins/harness"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/portable.sh"
# shellcheck source=/dev/null
. "$root/plugins/harness/lib/direction-page.sh"

topic="$root/plugins/harness/docs/topics/research-direction.md"
direction="$root/plugins/harness/bin/harness-direction"
verify="$root/plugins/harness/bin/harness-verify"
fx="$here/fixtures/direction/drafter"
weblog="$fx/web.jsonl"
io="$(t_tmpdir)"

# capture <command> [args...]: sets RC; stdout goes to $io/out and stderr to $io/err.
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
}

# count_md <directory>: the number of Markdown files directly in it.
count_md() {
  local f n=0
  for f in "$1"/*.md; do
    if [ -f "$f" ]; then n=$((n + 1)); fi
  done
  printf '%s\n' "$n"
}

# md_ids <directory>: the sorted file names without .md, one per line.
md_ids() {
  local f n
  for f in "$1"/*.md; do
    n="${f##*/}"
    printf '%s\n' "${n%.md}"
  done | LC_ALL=C sort
}

# git_tree <directory>: makes the directory a git checkout with every file tracked.
git_tree() {
  git -C "$1" init -q && git -C "$1" add -A
}

# ---- topic presence ----------------------------------------------------------------------------------------

# The literals are text of the topic. H rows and R1 are whole lines.
cat >"$io/literals" <<'EOF'
H1 | # Topic: direction
H2 | ## Purpose
H3 | ## Required questions
H4 | ## Output template
H5 | ## Depth knobs (light/standard/deep)
H6 | ## Sources to cite
P1 | This topic is the input of the step `research.direction`.
P2 | `<plugin>` is `topic_path` without its trailing `/docs/topics/research-direction.md`.
P3 | "<plugin>/bin/harness-direction" aspects
P4 | "<plugin>/bin/harness-direction" census --tree "<project_root>"
P5 | "<plugin>/bin/harness-direction" applicable --tree "<project_root>" --project-dir "<task_dir>" --pages-dir
P6 | a question whose text starts `<aspect-id>#<entry-id>:`
P7 | a specialist that passed its competence check when one serves the aspect, else `fl-topic`
P8 | An aspect that neither set holds is proposed to the owner
R1 | Outside a claim line, a candidate never holds the words preferred, prefer, prefers, preferable, recommended, recommend, recommends, recommendation, recommendations, favoured or favored.
R2 | research/direction/<aspect-id>.md
R3 | Draft no candidate for an aspect whose page there is `approved` or `not-applicable`.
R4 | approval: draft
R5 | "<plugin>/bin/harness-verify" research-lint "<task_dir>/research"
R6 | "<plugin>/bin/harness-direction" page write --tree "<project_root>" --project-dir "<task_dir>" <candidate>...
R7 | No role writes, edits or copies a file in the pages directory.
T1 | Each direction statement has `source:` naming the place in the brief or `proposal: yes`.
T2 | What the census found is `state: fact` with its census field and value, never a question.
T3 | A choice that spends money, adds an external service or contradicts a direction statement is `open` at every level.
T4 | For an `ask` aspect the drafter takes no choice.
T5 | Where the default level of an aspect does not fit, propose another level with its reason.
T6 | A point whose choice the census or a manifest already shows records what the code uses, names its evidence in `- source: <file>:<line>`, holds no option and is not `open`; recording it takes no choice.
T7 | A point stays `open` when the brief asks to change the choice the code makes, with `source:` naming that line of the brief and at least two options; this wins over the rules for a settled point, for what the census found and for a value that the brief states, also when the brief names the replacement.
T8 | A point stays `open` when the code does not settle it, or settles it only in part.
T9 | `data-store` takes `dependencies` as its `fact` when a dependency is a data store or its client, and `build-system` takes `build_plugins` as its `fact` when a build plugin names the build; the value is the whole census list, and the entry text names the member that settles the point.
T10 | A point that a manifest shows and no census field holds is `state: inferred` with `source: <file>:<line>`, and so is `layers` when the modules of the code already form layers.
V1 | Write every value a check compares as `- field:` and `- value:` lines; a value in prose only is not a value.
N1 | Every item of `decision_points` and `checks` gets an entry, also one that a pack adds.
O1 | Each open point of an `ask` aspect has at least two real options.
O2 | the cost of reversing the choice later
O3 | the fit with the existing code
O4 | No option is marked or ordered by merit.
F1 | F-<n>
F2 | Every cited fact is looked up in this run.
G1 | In an attended session, run `gh api` with the full URL
G2 | In a sandboxed session, use WebFetch on the release page
G3 | DEFERRED (owner-consent): gh api
G4 | research/raw/<name>/MANIFEST
G5 | No role reads the configuration of `gh` or a credential.
G6 | Never add `-f`, `-F`, `--input` or `--method`
G7 | A fact that neither way gives is reported as DEFERRED and not stated.
L1 | without `--web-log` this checks the claim form only
L3 | The research web lint then runs on the candidates with the web logs of the run.
L2 | Pages that tried to steer the agent
EOF

# has_literal <match option> <literal> <file>
# t_assert_exit calls these functions by name, so ShellCheck 0.11.0 reports them as never invoked.
# shellcheck disable=SC2329
has_literal() { grep -q "$1" -e "$2" "$3"; }

t_assert_exit 0 test -s "$topic"
rows=0
while IFS= read -r row; do
  rows=$((rows + 1))
  tag="${row%% | *}"
  literal="${row#* | }"
  how=-F
  case "$tag" in H* | R1) how=-xF ;; esac
  t_assert_exit 0 has_literal "$how" "$literal" "$topic"
  grep -v "$how" -e "$literal" "$topic" >"$io/planted-topic.md" || true
  t_assert_exit 0 test -s "$io/planted-topic.md"
  t_assert_exit 1 has_literal "$how" "$literal" "$io/planted-topic.md"
done <"$io/literals"
t_assert_eq 49 "$rows" "literal rows read"

# ---- topic wording -----------------------------------------------------------------------------------------

r1="$(grep -F -e 'never holds the words' "$topic")"
rank_re='recommend|prefer|favou?red|best option|top choice|rank|before the step|after the step|after `?research\.'
rank_re="$rank_re"'|step [0-9]|^[[:space:]]*[0-9]+\.[[:space:]]'
skip_re='skip|skips|skipped|skippable|skippability|lean'
cred_re='gh (auth|config)|hosts\.yml|GH_TOKEN|GITHUB_TOKEN|\.config/gh|\.netrc|\.ssh/|\.aws/'

# no_match <file> <grep options...>: succeeds only when grep ran and found nothing.
# Reached only through functions that t_assert_exit calls by name.
# shellcheck disable=SC2329
no_match() {
  local f="$1" rc=0
  shift
  grep -q "$@" "$f" || rc=$?
  [ "$rc" -eq 1 ]
}

# wording_ok <file>: no ranking or step order (line R1 apart), no skip or tier word, no credential name.
# t_assert_exit calls it by name, so ShellCheck sees no call.
# shellcheck disable=SC2329
wording_ok() {
  grep -vxF -e "$r1" "$1" >"$io/wording" || return 2
  no_match "$io/wording" -iE -e "$rank_re" || return 1
  no_match "$1" -iwE -e "$skip_re" || return 1
  no_match "$1" -E -e "$cred_re" || return 1
}

t_assert_exit 0 wording_ok "$topic"
# The backticks and names are planted text.
for planted in 'Option A is recommended.' 'Run this before the step that follows.' \
  'The light tier may skip an aspect.' 'Run gh auth token.'; do
  cp "$topic" "$io/planted-topic.md"
  printf '%s\n' "$planted" >>"$io/planted-topic.md"
  t_assert_exit 1 wording_ok "$io/planted-topic.md"
done

# ---- topic notation ----------------------------------------------------------------------------------------

t_assert_eq 1 "$(grep -c '^```markdown$' "$topic" || true)" "one markdown fence in the topic"
mkdir -p "$io/notation/tree" "$io/notation/task" "$io/notation/planted"
notation="$io/notation/architecture-and-stack.md"
awk '/^```markdown$/ { on = 1; next } on && /^```$/ { on = 0 } on' "$topic" >"$notation"
git_tree "$io/notation/tree"

for field in dependencies modules top_level_dirs languages build_plugins platform_targets layers frameworks; do
  t_assert_exit 0 grep -qxF -e "- field: $field" "$notation"
  grep -vxF -e "- field: $field" "$notation" >"$io/notation/planted/no-field.md" || true
  t_assert_exit 1 grep -qxF -e "- field: $field" "$io/notation/planted/no-field.md"
done

# A rules entry without its check is refused, so the accepted example is really read.
grep -vxF -e '- check: none exists yet' "$notation" >"$io/notation/planted/architecture-and-stack.md" || true
t_assert_exit 1 "$direction" page write --tree "$io/notation/tree" --project-dir "$io/notation/task" \
  "$io/notation/planted/architecture-and-stack.md"
t_assert_exit 0 "$direction" page write --tree "$io/notation/tree" --project-dir "$io/notation/task" "$notation"
t_assert_exit 0 cmp -s "$notation" "$io/notation/tree/docs/direction/architecture-and-stack.md"

# ---- replay and page write ---------------------------------------------------------------------------------

# page_rows <page> <aspects.json> <brief>: one "ok|fail<TAB>what" row for each statement about a written page.
# assert_rows and rows_clean call the two rows functions by name.
# shellcheck disable=SC2329
page_rows() {
  direction_page_parse "$1" >"$io/page.json" || return 2
  python3 -I - "$io/page.json" "$2" "$3" <<'PY'
import json
import re
import sys

parsed = json.load(open(sys.argv[1], encoding="utf-8"))
aspects = json.load(open(sys.argv[2], encoding="utf-8"))
brief = open(sys.argv[3], encoding="utf-8").read().split("\n")
page = parsed["page"]
entries = parsed["entries"]
aspect = next(item for item in aspects["aspects"] if item["id"] == page["aspect"])


def row(ok, what):
    print("%s\t%s" % ("ok" if ok else "fail", what))


row(page["drafted_by"] == "fl-topic", "drafted_by is fl-topic")
row(page["approval"] == "draft", "approval is draft")
points = {entry["id"] for entry in entries if entry["section"] == "decision-points"}
for item in aspect["decision_points"]:
    row(item["id"] in points, "decision point " + item["id"])
rules = {entry["rule"] for entry in entries if entry["section"] == "rules"}
for item in aspect["checks"]:
    row(item["check"] in rules, "rule of check: " + item["check"])
statements = [entry for entry in entries if entry["section"] == "direction"]
row(bool(statements), "a direction statement")
for entry in statements:
    if entry["source"] is None:
        ok = entry["proposal"] == "yes"
    else:
        match = re.fullmatch(r"task\.md:([1-9][0-9]*)", entry["source"])
        number = int(match.group(1)) if match else 0
        ok = 0 < number <= len(brief) and brief[number - 1].strip() != ""
    row(ok, "trace of " + entry["id"])
PY
}

# option_rows <page>: the rows of every open point that needs options; "point" rows count those points.
# shellcheck disable=SC2329
option_rows() {
  direction_page_parse "$1" >"$io/options.json" || return 2
  python3 -I - "$io/options.json" "$1" <<'PY'
import json
import re
import sys

parsed = json.load(open(sys.argv[1], encoding="utf-8"))
lines = open(sys.argv[2], encoding="utf-8").read().split("\n")
asks = parsed["page"]["level"] == "ask"


def row(ok, what):
    print("%s\t%s" % ("ok" if ok else "fail", what))


for entry in parsed["entries"]:
    point = entry["section"] == "decision-points" and asks
    if entry["state"] != "open" or not (point or entry["level"] == "ask"):
        continue
    body = lines[entry["line"] - 1:entry["end_line"]]
    options = sum(1 for line in body if line.startswith("Option "))
    counts = (
        ("claim lines", sum(1 for line in body if re.match(r"\s*F-[0-9]+\b", line))),
        ("cost of reversing lines", sum(1 for line in body if "cost of reversing: " in line)),
        ("fit lines", sum(1 for line in body if "fit with the existing code: " in line)),
    )
    row(True, "point " + entry["id"])
    row(options >= 2, "%s: two options" % entry["id"])
    for name, count in counts:
        row(count >= options, "%s: %s for each option" % (entry["id"], name))
PY
}

# rows_clean <rows function> <args...>: 0 all rows ok, 1 a failed row, 2 no result.
# t_assert_exit calls it by name, so ShellCheck sees no call.
# shellcheck disable=SC2329
rows_clean() {
  "$@" >"$io/clean-rows" 2>/dev/null || return 2
  no_match "$io/clean-rows" -e '^fail'
}

# assert_rows <label> <rows function> <args...>: one assertion for each row.
assert_rows() {
  local label="$1" rc=0 verdict what
  shift
  "$@" >"$io/rows" || rc=$?
  t_assert_eq 0 "$rc" "$label: rows"
  while IFS=$'\t' read -r verdict what; do
    t_assert_eq ok "$verdict" "$label: $what"
  done <"$io/rows"
}

replay() { # set brief pages
  local set="$1" brief="$KIT_BRIEFS/$2" want="$3" base id rec rc page points
  base="$io/$set"
  rec="$fx/$set/recorded"
  mkdir -p "$base/task/research/direction"
  cp -R "$fx/$set/tree" "$base/tree"
  git_tree "$base/tree"
  cp "$brief" "$base/task/task.md"

  rc=0
  (cd "$base/tree" && "$direction" aspects >"$base/aspects.json") || rc=$?
  t_assert_eq 0 "$rc" "$set: aspects"
  jq -r '.aspects[].id' "$base/aspects.json" | LC_ALL=C sort >"$base/ids"
  rc=0
  "$direction" census --tree "$base/tree" >"$base/census.json" || rc=$?
  t_assert_eq 0 "$rc" "$set: census"

  while IFS= read -r id; do
    rc=0
    KIT_CLAUDE_REPLAY="$rec/$id.md" claude -p "draft $id" >"$base/task/research/direction/$id.md" || rc=$?
    t_assert_eq 0 "$rc" "$set: replay $id"
  done <"$base/ids"

  t_assert_exit 98 env "KIT_CLAUDE_REPLAY=$rec/no-such-aspect.md" claude -p "draft no-such-aspect"
  t_assert_eq "$(cat "$base/ids")" "$(md_ids "$rec")" "$set: recorded names equal the aspect ids"
  t_assert_exit 0 "$direction" page write --tree "$base/tree" --project-dir "$base/task" \
    "$base/task/research/direction"/*.md
  t_assert_eq "$want" "$(count_md "$base/tree/docs/direction")" "$set: written pages"

  points=0
  for page in "$base/tree/docs/direction"/*.md; do
    id="$set/${page##*/}"
    assert_rows "$id" page_rows "$page" "$base/aspects.json" "$base/task/task.md"
    assert_rows "$id" option_rows "$page"
    points=$((points + $(grep -c "$(printf '\tpoint ')" "$io/rows" || true)))
  done
  t_assert_exit 0 test "$points" -ge 1
}

replay service service.md 12
replay mobile mobile-app.md 14

service_pages="$io/service/tree/docs/direction"
mobile_pages="$io/mobile/tree/docs/direction"

t_assert_eq "" "$(LC_ALL=C comm -23 "$io/service/ids" "$io/mobile/ids")" "an aspect of the service set only"
t_assert_eq "devices store-rules " "$(LC_ALL=C comm -13 "$io/service/ids" "$io/mobile/ids" | tr '\n' ' ')" \
  "the aspects of the mobile set only"
for entry in permissions app-signing; do
  t_assert_eq 1 "$(cat "$mobile_pages"/*.md | grep -cxF -e "### $entry" || true)" "mobile: entry $entry"
  t_assert_eq 0 "$(cat "$service_pages"/*.md | grep -cxF -e "### $entry" || true)" "service: entry $entry"
done

# ---- planted pages for the page and option checks ----------------------------------------------------------

recorded_data="$fx/service/recorded/data.md"
mkdir -p "$io/plant"
planted="$io/plant/data.md"
page_args=("$io/service/aspects.json" "$io/service/task/task.md")
t_assert_exit 0 rows_clean page_rows "$recorded_data" "${page_args[@]}"
for edit in 's/^### retention$/### retention-old/' \
  's/^- rule: A change to stored data .*/- rule: Another rule/' \
  's/^- source: task\.md:17$/- source: task.md:2/' \
  's/^- source: task\.md:17$/- source: task.md:999/' \
  '/^- source: task\.md:17$/d' \
  's/^approval: draft$/approval: approved/' \
  's/^drafted_by: fl-topic$/drafted_by: someone-else/'; do
  sed -e "$edit" "$recorded_data" >"$planted"
  t_assert_exit 1 cmp -s "$recorded_data" "$planted"
  t_assert_exit 1 rows_clean page_rows "$planted" "${page_args[@]}"
done

t_assert_exit 0 rows_clean option_rows "$recorded_data"
for edit in '/^Option B: Deletion on request/d' \
  '/^  - cost of reversing: Low, because a period/d' \
  '/^  - fit with the existing code: the booking code returns/d' \
  '/^  F-6 /d'; do
  sed -e "$edit" "$recorded_data" >"$planted"
  t_assert_exit 1 cmp -s "$recorded_data" "$planted"
  t_assert_exit 1 rows_clean option_rows "$planted"
done

# ---- parser acceptance -------------------------------------------------------------------------------------

# assert_stack <page> <census.json>: the parse succeeds, the fact entries hold dependencies, modules and languages,
# and every fact entry equals the de-duplicated census. 1 it does not, 3 the check itself failed.
# t_assert_exit calls it by name, so ShellCheck sees no call.
# shellcheck disable=SC2329
assert_stack() {
  direction_page_parse "$1" >"$io/stack.json" 2>/dev/null || return 1
  python3 -I - "$io/stack.json" "$2" <<'PY'
import json
import os
import sys

sys.excepthook = lambda *error: os._exit(3)

entries = json.load(open(sys.argv[1], encoding="utf-8"))["entries"]
census = json.load(open(sys.argv[2], encoding="utf-8"))
PAIRS = ("build_settings", "platform_targets")
facts = [entry for entry in entries if entry["state"] == "fact"]
for field in ("dependencies", "modules", "languages"):
    if not any(entry["field"] == field for entry in facts):
        sys.exit(1)
for entry in facts:
    field = entry["field"]
    if field in PAIRS:
        have = sorted((item["name"], item["value"]) for item in entry["value"])
        want = sorted({(item["name"], item["value"]) for item in census[field]})
    else:
        have = sorted(entry["value"])
        want = sorted({item["name"] for item in census[field]})
    if have != want:
        sys.exit(1)
PY
}

# fact_values <page> <entry id> <field>: the sorted values of that fact entry of a string field, on one line.
fact_values() {
  direction_page_parse "$1" |
    jq -r --arg i "$2" --arg f "$3" '.entries[] | select(.state == "fact" and .field == $f and .id == $i) | .value[]' |
    LC_ALL=C sort | tr '\n' ' '
}

service_stack="$fx/service/recorded/architecture-and-stack.md"
mobile_stack="$fx/mobile/recorded/architecture-and-stack.md"
t_assert_exit 0 assert_stack "$service_stack" "$io/service/census.json"
t_assert_exit 0 assert_stack "$mobile_stack" "$io/mobile/census.json"
# The census of the other project is a planted input too.
t_assert_exit 1 assert_stack "$service_stack" "$io/mobile/census.json"
t_assert_exit 1 assert_stack "$mobile_stack" "$io/service/census.json"

prose="$fx/planted/architecture-and-stack-free-prose.md"
t_assert_exit 0 direction_page_parse "$prose"
t_assert_exit 1 assert_stack "$prose" "$io/service/census.json"

stack_plant="$io/plant/architecture-and-stack.md"
for edit in 's/^\(- value: \["@booking\/notify", "express"\), "pg"\]$/\1]/' \
  's/^- value: \["@booking\/api", "@booking\/notify"\]$/- value: ["@booking\/api"]/' \
  's/"value": ">=20"/"value": ">=18"/'; do
  sed -e "$edit" "$service_stack" >"$stack_plant"
  t_assert_exit 1 cmp -s "$service_stack" "$stack_plant"
  t_assert_exit 0 direction_page_parse "$stack_plant"
  t_assert_exit 1 assert_stack "$stack_plant" "$io/service/census.json"
done

t_assert_eq "@booking/notify express pg " "$(fact_values "$service_stack" dependencies dependencies)" \
  "service dependencies"
t_assert_eq "@booking/api @booking/notify " "$(fact_values "$service_stack" modules modules)" "service modules"
t_assert_eq "JavaScript " "$(fact_values "$service_stack" language languages)" "service languages"
t_assert_eq "androidx.room:room-runtime " "$(fact_values "$mobile_stack" dependencies dependencies)" \
  "mobile dependencies"
t_assert_eq ":app :core-storage " "$(fact_values "$mobile_stack" modules modules)" "mobile modules"
t_assert_eq "Kotlin " "$(fact_values "$mobile_stack" language languages)" "mobile languages"

# ---- research lint -----------------------------------------------------------------------------------------

# lint <args...>: sets RC and CODES, the sorted RSL codes of the output, each followed by a space.
lint() {
  capture "$verify" research-lint "$@"
  CODES="$(sed -n 's/^\(RSL-[A-Z-]*\):.*/\1/p' "$io/out" | LC_ALL=C sort -u | tr '\n' ' ')"
}

: >"$io/empty.jsonl"
for set in service mobile; do
  lint "$fx/$set/recorded" --web-log "$weblog"
  t_assert_eq 0 "$RC" "$set: lint exit"
  t_assert_eq "" "$CODES" "$set: lint codes"
  claims="$(sed -n 's/^PASS research-lint: [0-9]* file(s), \([0-9]*\) claim(s).*/\1/p' "$io/out")"
  t_assert_exit 0 test "${claims:-0}" -gt 0

  lint "$fx/$set/recorded" --web-log "$io/empty.jsonl"
  t_assert_eq 1 "$RC" "$set, empty web log: lint exit"
  t_assert_eq "RSL-NOFETCH " "$CODES" "$set, empty web log: lint codes"
done

lint "$fx/planted/data-uncited.md" --web-log "$weblog"
t_assert_eq 1 "$RC" "uncited plant: lint exit"
t_assert_eq "RSL-NOURL " "$CODES" "uncited plant: lint codes"
lint "$fx/planted/data-preferred.md" --web-log "$weblog"
t_assert_eq 1 "$RC" "preferred plant: lint exit"
t_assert_eq "RSL-PREFERRED " "$CODES" "preferred plant: lint codes"
lint "$io/absent.md"
t_assert_eq 2 "$RC" "missing input: lint exit"

# ---- preference scope --------------------------------------------------------------------------------------

words=(preferred prefer prefers preferable recommended recommend recommends recommendation recommendations
  favoured favored)
listed="${r1#*never holds the words }"
listed="${listed%.}"
listed="${listed// or /, }"
listed="${listed//, / }"
t_assert_eq "${words[*]}" "$listed" "the words of line R1 are the words tried here"

mkdir -p "$io/scope"
scope="$io/scope/page.md"

# scope_page <body line...>: a page with an aspect key in its frontmatter.
scope_page() {
  printf '%s\n' '---' 'aspect: data' '---' '# Data' '' "$@" >"$scope"
}

for word in "${words[@]}"; do
  scope_page "This choice is $word here."
  lint "$scope"
  t_assert_eq 1 "$RC" "word $word: lint exit"
  t_assert_eq "RSL-PREFERRED " "$CODES" "word $word: lint codes"
done

# expect_quiet <label>: the last lint run found nothing.
expect_quiet() {
  t_assert_eq 0 "$RC" "$1: lint exit"
  t_assert_eq "" "$CODES" "$1: lint codes"
}

claim='F-1 The vendor page calls it recommended. URL https://example.org/a; retrieved 2026-01-15;'
claim="$claim version 1.0.0; release date 2025-11-02."
scope_page 'The preferences screen keeps the settings.'
lint "$scope"
expect_quiet preferences
scope_page 'The style sheet reads prefers-color-scheme.'
lint "$scope"
expect_quiet prefers-color-scheme
scope_page '  - links: https://example.org/docs/recommendations/page'
lint "$scope"
expect_quiet "URL path"
scope_page "$claim"
lint "$scope"
expect_quiet "claim line"
scope_page '```text' 'This choice is recommended here.' '```'
lint "$scope"
expect_quiet "fenced line"
printf '%s\n' '# Notes' '' 'This choice is recommended here.' >"$scope"
lint "$scope"
expect_quiet "no page frontmatter"

# ---- a second project keeps its approved page --------------------------------------------------------------

second="$io/second"
pages="$second/tree/docs/direction"
mkdir -p "$second/task"
cp -R "$fx/service/tree" "$second/tree"
git_tree "$second/tree"
cp "$KIT_BRIEFS/service.md" "$second/task/task.md"
mkdir -p "$pages"
sed -e 's/^approval: draft$/approval: approved/' "$recorded_data" >"$pages/data.md"
cp "$pages/data.md" "$second/data.approved"
t_assert_exit 0 grep -qxF -e 'approval: approved' "$second/data.approved"

candidates=("$io/service/task/research/direction"/*.md)
t_assert_eq 12 "${#candidates[@]}" "twelve candidates"
capture "$direction" page write --tree "$second/tree" --project-dir "$second/task" "${candidates[@]}"
t_assert_eq 1 "$RC" "a draft over an approved page: exit"
t_assert_contains "$(cat "$io/err")" "data.md: a draft does not replace a page that is approved or not-applicable"
t_assert_exit 0 cmp -s "$second/data.approved" "$pages/data.md"
t_assert_eq 1 "$(count_md "$pages")" "a refused call writes no page"

others=()
for f in "${candidates[@]}"; do
  [ "${f##*/}" = data.md ] || others[${#others[@]}]="$f"
done
t_assert_eq 11 "${#others[@]}" "eleven other candidates"
t_assert_exit 0 "$direction" page write --tree "$second/tree" --project-dir "$second/task" "${others[@]}"
t_assert_eq 12 "$(count_md "$pages")" "pages of the second project"
t_assert_exit 0 cmp -s "$second/data.approved" "$pages/data.md"

# ---- no other program was called ---------------------------------------------------------------------------

# only_claude <call record>: the record holds calls, and each is a call of the claude stub.
# t_assert_exit calls it by name, so ShellCheck sees no call.
# shellcheck disable=SC2329
only_claude() {
  [ -s "$1" ] && no_match "$1" -v -e '^claude '
}

t_assert_exit 0 only_claude "$KIT_CALLS"
cp "$KIT_CALLS" "$io/calls-planted"
printf '%s\n' 'curl https://example.org/' >>"$io/calls-planted"
t_assert_exit 1 only_claude "$io/calls-planted"

t_summary
