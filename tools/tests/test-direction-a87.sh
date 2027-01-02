#!/usr/bin/env bash
# Acceptance test of A87: worktree tasks with planted structure changes go through build.direction-check,
# release.direction-promote, the close line and the merge, with the command lines read from the command files. Each
# condition has assertions and a control (a removed plant, or one guard switched off in a copy of the plugin).
# The new-module and second-language plants are checked untracked, then staged: the direction check counts untracked
# files that git does not ignore, while a tracked file removed from disk counts until the removal is staged.
# Not proven:
#   - the build.direction-check record is tied to a check result only by the text of build.md;
#   - no model call and no card loop run.
# It writes only in scratch and needs no network.
# Exit 0 when every assertion passes, 1 otherwise. A missing jq, git or python3 prints one DEFERRED line.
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
    t_defer "A87 acceptance" "bash tools/tests/test-direction-a87.sh" "$tool"
    t_summary
  fi
done

unset HARNESS_MAIN_BRANCH HARNESS_PRE_VERIFY_CMD HARNESS_MERGE_INNER HARNESS_MERGE_LOCK_TIMEOUT \
  HARNESS_DIRECTION_SELF_ROOT HARNESS_DIRECTION_DATA_ROOT
export HARNESS_LOCK_POLL=0.1 HARNESS_LOCK_WARN=0
# Called directly: its exports must reach this shell.
kit_repo

plugin="$root/plugins/harness"
D="$plugin/bin/harness-direction"
S="$plugin/bin/harness-state"
L="$plugin/bin/harness-ladder"
I="$plugin/bin/harness-inbox"
CM="$plugin/bin/harness-commit"
core="$plugin/aspects/core.json"
fd="$here/fixtures/direction"
a87="$fd/a87"
caps="$here/fixtures/ladder/caps-none.json"
io="$(t_tmpdir)"
io="$(cd "$io" && pwd -P)"
page=docs/direction/architecture-and-stack.md
records=docs/direction/decisions
X=architecture-and-stack
NL=$'\n'
NO_OWNER="execution/aspect-decisions.md: needs an owner answer and has none"

# ---- Helpers ------------------------------------------------------------------------------------------------

# capture <command> [args...]: sets RC, OUT, ERR (without the cache noise of git), FOUND (the finding lines of OUT)
# and BLOCKED (the blocked lines of OUT).
capture() {
  RC=0
  "$@" >"$io/out" 2>"$io/err" </dev/null || RC=$?
  OUT="$(cat "$io/out")"
  ERR="$(grep -v '^git: error: couldn.t create cache file ' "$io/err" || true)"
  FOUND="$(grep -E '^(blocked|pending) ' "$io/out" || true)"
  BLOCKED="$(grep '^blocked ' "$io/out" || true)"
}

# line <command line>: runs a command line of a command file for the current task, with the tools of this tree.
line() {
  local l="$1"
  case "$l" in
    *B/harness-*) l="${l//B\/harness-/$plugin/bin/harness-}" ;;
    *) l="${l//harness-/$plugin/bin/harness-}" ;;
  esac
  l="${l//\"<tree>\"/\"\$WORKTREE\"}"
  capture env -u NIGHT_RUN -u HARNESS_NIGHT_PID WORKTREE="$WT" TASK_DIR="$TD" "$BASH" -c "$l"
}

# one_line <file> <prefix>: sets LINE to the line of the file that starts with the prefix and asserts there is one.
one_line() {
  local n
  LINE="$(awk -v p="$2" 'index($0, p) == 1' "$1")"
  n="$(awk -v p="$2" 'index($0, p) == 1 { n++ } END { print n + 0 }' "$1")"
  t_assert_eq 1 "$n" "setup: ${1##*/}: lines starting [$2]"
}

# read_file <path>: the file, or nothing when a product call did not write it.
read_file() {
  if [ -f "$1" ]; then cat "$1"; fi
}

# read_block <entry>: the block of the entry on the page of the worktree.
read_block() {
  read_file "$WT/$page" >"$io/page-now"
  awk -v h="### $1" '$0 == h { on = 1; print; next } /^##/ { on = 0 } on { print }' "$io/page-now"
}

status() { jq -r '.status' "$TD/state.json" 2>/dev/null || true; }
step_status() { jq -r --arg s "$1" '.steps[$s].status // "none"' "$TD/state.json" 2>/dev/null || true; }
decision_records() {
  if [ -d "$WT/$records" ]; then find "$WT/$records" -type f; fi
}
page_state() {
  if cmp -s "$WT/$page" "$base/$page"; then echo unchanged; else echo changed; fi
}

finding() { # finding <blocked|pending> <entry> <level> <detail>
  printf '%s %s#%s aspect=%s level=%s: %s\n' "$1" "$X" "$2" "$X" "$3" "$4"
}

# expected <blocked|pending> <level>: the finding lines of the planted change of the condition.
expected() {
  local i out=""
  for i in "${!ENTRY[@]}"; do
    out="$out${out:+$NL}$(finding "$1" "${ENTRY[i]}" "$2" "${DETAIL[i]}")"
  done
  printf '%s\n' "$out"
}

# spec_of <condition>: sets the plant of the condition and, per entry to accept, the entry, the field, the accepted
# value, the option label, the finding detail and the row file.
spec_of() {
  STAGED=no
  QIDS=()
  case "$1" in
    C1)
      PLANT=dependency
      ENTRY=(dependencies)
      FIELD=(dependencies)
      VALUE=('["left-pad","right-pad"]')
      LABEL=('Allow right-pad')
      DETAIL=('new direct dependency: right-pad (packages/web/package.json)')
      ROWS=("$fd/check-pending/rows/dependencies-claimed.md")
      ;;
    C2)
      PLANT=import
      ENTRY=(layers)
      FIELD=(layers)
      VALUE=('[{"name":"web","paths":["packages/web/**"],"imports":["util"]},{"name":"util","paths":["packages/util/**"],"imports":[]}]')
      LABEL=('Allow the import')
      DETAIL=('packages/web/uses.js:1: layer web may not import layer util: ../util/helper.js')
      ROWS=("$fd/check-pending/rows/layers.md")
      ;;
    C3)
      PLANT=module
      STAGED=yes
      ENTRY=(modules top-level-directories)
      FIELD=(modules top_level_dirs)
      VALUE=('["api","web"]' '["api","docs","packages"]')
      LABEL=('Allow the api module' 'Allow the api directory')
      DETAIL=('new module: api (api)' 'new top-level directory: api')
      ROWS=("$a87/rows/modules.md" "$a87/rows/top-level-directories.md")
      ;;
    C4)
      PLANT=language
      STAGED=yes
      ENTRY=(language)
      FIELD=(languages)
      VALUE=('["JavaScript","Python"]')
      LABEL=('Allow Python')
      DETAIL=('new language: Python')
      ROWS=("$a87/rows/language.md")
      ;;
  esac
}

# plant <name>: lays the planted files over the worktree.
plant() { cp -R "$a87/plant/$1/." "$WT/"; }

# plant_paths <name>: sets PATHS to the planted files, relative to the worktree.
plant_paths() {
  local dir="$a87/plant/$1" f
  PATHS=()
  while IFS= read -r f; do
    PATHS[${#PATHS[@]}]="${f#"$dir"/}"
  done < <(find "$dir" -type f | LC_ALL=C sort)
}

# unplant <name>: restores the baseline copy of every planted path, or removes the file. Worktree files only.
unplant() {
  local dir="$a87/plant/$1" f rel
  while IFS= read -r f; do
    rel="${f#"$dir"/}"
    if [ -f "$base/$rel" ]; then cp "$base/$rel" "$WT/$rel"; else rm -f "$WT/$rel"; fi
  done < <(find "$dir" -type f)
}

# stage: C3 and C4 only. A tracked plant removed from disk still counts until the removal is staged.
stage() {
  if [ "$STAGED" = yes ]; then git -C "$WT" add -A -- .; fi
}

state() {
  capture "$S" "$@"
  t_assert_eq 0 "$RC" "setup: $ID: harness-state $* [$ERR]"
}

# Page edits of a case, made on main before the worktree exists.
# shellcheck disable=SC2329 # called by name through new_case
dar_level() {
  awk '$0 == "level: ask" { $0 = "level: decide-and-report" } { print }' "$1" >"$io/edit"
  cat "$io/edit" >"$1"
}
# shellcheck disable=SC2329 # called by name through new_case
fact_state() {
  awk '/^### / { at = $0 } at == "### dependencies" && $0 == "- state: inferred" { $0 = "- state: fact" } { print }' \
    "$1" >"$io/edit"
  cat "$io/edit" >"$1"
}

# new_case <task id> [page edit]: a fresh copy of the baseline repository with a worktree task of that id, in the state
# in which the release stage starts. Sets ID, c, TD and WT.
new_case() {
  ID="$1"
  c="$(t_tmpdir)"
  c="$(cd "$c" && pwd -P)"
  cp -Rp "$base/." "$c/"
  if [ -n "${2:-}" ]; then
    "$2" "$c/$page"
    git -C "$c" commit -q --allow-empty -a -m "Change the page"
  fi
  TD="$c/.tasks/$ID"
  WT="$c/.worktrees/$ID"
  mkdir -p "$TD/execution" "$TD/verification"
  printf 'Verdict: PASS\n' >"$TD/verification/verification.md"
  git -C "$c" worktree add -q -b "$ID" "$WT"
  state init "$TD" --task-id "$ID" --isolation worktree --branch "$ID" --worktree "$WT"
  state set "$TD" profile=light
  state set "$TD" status=planned --stage plan
  state set "$TD" status=executing --stage build
  state set "$TD" phases.flow_release.status=in_progress --stage release
}

# commit <label> <subject> <path>...: commits the paths on the task branch with harness-commit.
commit() {
  local label="$1" subject="$2"
  shift 2
  capture "$CM" "$TD" --message "$subject" -- "$@"
  t_assert_eq 0 "$RC" "$label: harness-commit [$ERR]"
}

# refused <label>: the merge line fails on the direction check and main stays where it was.
refused() {
  local before
  before="$(git -C "$c" rev-parse main)"
  line "$MERGE"
  t_assert_eq 1 "$RC" "$1: merge exit [$ERR]"
  t_assert_contains "$ERR" "the direction check failed (exit 1)" "$1: merge message"
  t_assert_eq "$before" "$(git -C "$c" rev-parse main)" "$1: main is unchanged"
}

# held <label>: the record line fails, and the close line cannot set the task done.
held() {
  local nonzero=no
  line "$RECORD"
  if [ "$RC" != 0 ]; then nonzero=yes; fi
  t_assert_eq yes "$nonzero" "$1: the record line fails (exit $RC)"
  line "$CLOSE"
  t_assert_eq 1 "$RC" "$1: close line exit [$ERR]"
  t_assert_contains "$OUT" "AUDIT-MISSING release.direction-promote" "$1: close line audit"
  t_assert_eq executing "$(status)" "$1: the status stays executing"
}

# write_rows <worker|claimed> <index>...: writes the row file of the task. A worker row names no question; a claimed
# row names the question of the owner and the option label.
write_rows() {
  local mode="$1" f="$TD/execution/aspect-decisions.md" i
  shift
  printf '# Aspect decisions\n' >"$f"
  for i in "$@"; do
    printf '\n' >>"$f"
    if [ "$mode" = worker ]; then
      sed -e '/^# /d' -e '/^$/d' -e '/^- question: /d' -e '/^- label: /d' "${ROWS[i]}" >>"$f"
    else
      sed -e '/^# /d' -e '/^$/d' -e "s/@QID@/${QIDS[i]:-}/" -e "s/@LABEL@/${LABEL[i]}/" "${ROWS[i]}" >>"$f"
      if ! grep -q '^- question: ' "${ROWS[i]}"; then
        printf -- '- question: %s\n- label: %s\n' "${QIDS[i]:-}" "${LABEL[i]}" >>"$f"
      fi
    fi
  done
}

# accept <condition> <index>: asks the owner, answers with the option label, applies the answer; sets QIDS[index].
accept() {
  local cid="$1" i="$2"
  capture "$I" ask --task-dir "$TD" --id-prefix "$ID" --blocking \
    --text "$X#${ENTRY[i]}: accept? Begin the answer with one option label." \
    --option "${LABEL[i]}||||value: ${FIELD[i]} ${VALUE[i]}" --option "Change the code||||value: ${FIELD[i]} []"
  t_assert_eq 0 "$RC" "$cid accept: ${ENTRY[i]}: the question is filed [$ERR]"
  QIDS[i]="$OUT"
  mkdir -p "$TD/inbox"
  printf '## %s\n%s.\n' "${QIDS[i]}" "${LABEL[i]}" >"$TD/inbox/answers.md"
  capture "$I" apply --task-dir "$TD" --locks-dir "$io/locks" --board-dir "$HARNESS_BOARD_DIR"
  t_assert_eq 0 "$RC" "$cid accept: ${ENTRY[i]}: the answer is applied [$ERR]"
  t_assert_contains "$(read_file "$TD/inbox/archive.md")" "${LABEL[i]}." \
    "$cid accept: ${ENTRY[i]}: the answer is archived"
}

audit_build() { # audit_build <harness-ladder> <plugin root>
  capture "$1" audit --task-dir "$TD" --stage build --profile light --capabilities "$caps" --plugin-root "$2"
}

# ---- The command lines of the command files ------------------------------------------------------------------

cmds="$plugin/commands"
# shellcheck disable=SC2016 # backticks and dollar names are the literal text of the command file
BUILD_CHECK="$(sed -n 's/^1\. Run `\(B\/harness-direction check [^`]*\)`.*/\1/p' "$cmds/build.md")"
# shellcheck disable=SC2016 # backticks and dollar names are the literal text of the command file
BUILD_RECORD="$(sed -n 's/.*`\(B\/harness-state step "\$TASK_DIR" build\.direction-check done [^`]*\)`.*/\1/p' "$cmds/build.md")"
# shellcheck disable=SC2016 # backticks and dollar names are the literal text of the command file
MERGE="$(sed -n 's/^Then run `\(harness-merge "\$TASK_DIR"\)`.*/\1/p' "$cmds/run-card.md")"
one_line "$cmds/release.md" 'harness-direction record '
RECORD="$LINE"
one_line "$cmds/run-card.md" 'harness-direction record '
t_assert_eq "$RECORD" "$LINE" "setup: the record line is equal in release.md and run-card.md"
one_line "$cmds/release.md" 'harness-verify owner-checks '
CLOSE="$LINE"
one_line "$cmds/run-card.md" 'harness-verify owner-checks '
t_assert_eq "$CLOSE" "$LINE" "setup: the close line is equal in release.md and run-card.md"
for name in BUILD_CHECK BUILD_RECORD RECORD CLOSE MERGE; do
  found=no
  if [ -n "${!name}" ]; then found=yes; fi
  t_assert_eq yes "$found" "setup: the command line $name is read from the command files"
done

# ---- Baseline: the fixture tree and the approved page, on main -----------------------------------------------

# fill_page: the shipped page template on stdout with every placeholder replaced by its fixture value, literally.
fill_page() {
  jq -j '.aspects[] | select(.id == "architecture-and-stack") | .page_template' "$core" |
    jq -j -R -s --slurpfile values "$fd/check-pending/values.json" \
      'reduce ($values[0] | to_entries[]) as $e
         (.; split("<" + $e.key + ">") | join($e.value | if type == "string" then . else tojson end))'
}

base="$KIT_REPO"
cp -R "$fd/check-structure/tree/." "$base/"
cp -R "$a87/tree/." "$base/"
mkdir -p "$base/docs/direction"
fill_page >"$io/filled"
awk '$0 == "approval: draft" { $0 = "approval: approved" } { print }' "$io/filled" >"$base/$page"
printf '\n### names-are-short\n- rule: Names stay short.\n- check: none exists yet\n' >>"$base/$page"
git -C "$base" add package.json packages docs
git -C "$base" commit -q -m baseline
t_assert_contains "$(cat "$base/$page")" "approval: approved" "setup: the page is approved"

# ---- C1 to C4: blocked, cleared by a code change, refused for a worker row (C6), accepted, done and merged ----

n=100
for cid in C1 C2 C3 C4; do
  spec_of "$cid"
  n=$((n + 1))
  new_case "ABC-$n-planted"
  every=("${!ENTRY[@]}")

  plant "$PLANT"
  if [ "$STAGED" = yes ]; then
    line "$BUILD_CHECK"
    t_assert_eq 1 "$RC" "$cid untracked: build check exit [$ERR]"
    t_assert_eq "$(expected blocked ask)" "$FOUND" "$cid untracked: build check lines"
  fi
  stage
  line "$BUILD_CHECK"
  t_assert_eq 1 "$RC" "$cid blocked: build check exit [$ERR]"
  t_assert_eq "$(expected blocked ask)" "$FOUND" "$cid blocked: build check lines"
  if [ "$cid" = C1 ]; then
    audit_build "$L" "$plugin"
    t_assert_contains "$OUT" "AUDIT-MISSING build.direction-check" "$cid blocked: the build step is unrecorded"
  fi

  unplant "$PLANT"
  stage
  line "$BUILD_CHECK"
  t_assert_eq 0 "$RC" "$cid code-change: build check exit [$ERR]"
  t_assert_eq "" "$BLOCKED" "$cid code-change: no blocked line"
  plant "$PLANT"
  stage
  if [ "$cid" = C1 ]; then
    ids=""
    if [ -f "$TD/execution/direction-findings.jsonl" ]; then
      ids="$(jq -r 'select(.result == "blocked") | .id' "$TD/execution/direction-findings.jsonl" || true)"
    fi
    t_assert_contains "$ids" "$X#dependencies" "$cid code-change: the findings record keeps the blocked line"
  fi

  state set "$TD" phases.flow_release.status=in_progress --stage release
  held "$cid blocked"
  plant_paths "$PLANT"
  commit "$cid merge: the planted change" "Plant the change" ${PATHS[@]+"${PATHS[@]}"}
  refused "$cid merge: not accepted"

  # C6: a worker row without an owner answer covers nothing.
  write_rows worker "${every[@]}"
  line "$BUILD_CHECK"
  t_assert_eq 1 "$RC" "C6 blocked: $cid worker row: build check exit [$ERR]"
  for i in "${every[@]}"; do
    t_assert_contains "$FOUND" "$(finding blocked "${ENTRY[i]}" ask "${DETAIL[i]}")" \
      "C6 blocked: $cid worker row: the planted line of ${ENTRY[i]}"
    t_assert_contains "$FOUND" "$(finding blocked "${ENTRY[i]}" ask "$NO_OWNER")" \
      "C6 blocked: $cid worker row: the row line of ${ENTRY[i]}"
  done
  capture "$D" record --tree "$WT" --task-dir "$TD"
  t_assert_eq 1 "$RC" "C6 blocked: $cid worker row: record exit [$ERR]"
  t_assert_eq "" "$(decision_records)" "C6 blocked: $cid worker row: no decision record"
  t_assert_eq unchanged "$(page_state)" "C6 blocked: $cid worker row: the page"

  # Owner acceptance. C3 has two entries: with only the first accepted, the second stays blocked.
  if [ "$cid" = C3 ]; then
    accept "$cid" 0
    write_rows claimed 0
    line "$BUILD_CHECK"
    t_assert_eq 1 "$RC" "$cid blocked: only modules accepted: build check exit [$ERR]"
    t_assert_contains "$BLOCKED" "$(finding blocked "${ENTRY[1]}" ask "${DETAIL[1]}")" \
      "$cid blocked: only modules accepted: the directory stays blocked"
    t_assert_contains "$FOUND" "$(finding pending "${ENTRY[0]}" ask "${DETAIL[0]}")" \
      "$cid blocked: only modules accepted: the module is pending"
    t_assert_not_contains "$BLOCKED" "${DETAIL[0]}" "$cid blocked: only modules accepted: the module is not blocked"
    accept "$cid" 1
  else
    accept "$cid" 0
  fi
  write_rows claimed "${every[@]}"

  line "$BUILD_CHECK"
  t_assert_eq 0 "$RC" "$cid accept: build check exit [$ERR]"
  t_assert_eq "$(expected pending ask)" "$FOUND" "$cid accept: build check lines"
  refused "$cid merge: accepted but unrecorded"
  line "$BUILD_RECORD"
  t_assert_eq 0 "$RC" "$cid accept: build record line [$ERR]"
  t_assert_eq "done" "$(step_status build.direction-check)" "$cid accept: the build step is recorded"
  audit_build "$L" "$plugin"
  t_assert_contains "$OUT" "AUDIT-MISSING build.executors" "$cid accept: the build audit ran"
  t_assert_not_contains "$OUT" "AUDIT-MISSING build.direction-check" "$cid accept: the audit has the build step"

  line "$RECORD"
  t_assert_eq 0 "$RC" "$cid accept: record line [$ERR]"
  pages=("$page")
  for i in "${every[@]}"; do
    qid="${QIDS[i]:-}"
    lower="$(printf '%s' "$qid" | tr '[:upper:]' '[:lower:]')"
    pages[${#pages[@]}]="$records/$X-$qid.md"
    block="$(read_block "${ENTRY[i]}")"
    t_assert_contains "$block" "- by: owner" "$cid accept: ${ENTRY[i]}: the page names the owner"
    t_assert_contains "$block" "- record: $X-$qid" "$cid accept: ${ENTRY[i]}: the page names the record"
    # compared as JSON, because the writer of the page has its own spacing
    t_assert_eq "$(jq -c . <<<"${VALUE[i]}")" "$(sed -n 's/^- value: //p' <<<"$block" | jq -c . 2>/dev/null || true)" \
      "$cid accept: ${ENTRY[i]}: the page holds the new value"
    t_assert_contains "$(read_block "${ENTRY[i]}-before-$lower")" "- superseded: ${ENTRY[i]}" \
      "$cid accept: ${ENTRY[i]}: the old entry is superseded"
    t_assert_contains "$(read_file "$WT/$records/$X-$qid.md")" "- taken by: owner" \
      "$cid accept: ${ENTRY[i]}: the decision record"
  done

  line "$CLOSE"
  t_assert_eq 0 "$RC" "$cid done: close line exit [$ERR] [$OUT]"
  t_assert_eq "done" "$(status)" "$cid done: the status"
  t_assert_eq "done" "$(step_status release.close)" "$cid done: the close step"

  line "$MERGE"
  t_assert_eq 2 "$RC" "$cid merge: page files uncommitted: exit [$ERR]"
  t_assert_contains "$ERR" "uncommitted or untracked page files" "$cid merge: page files uncommitted: message"
  commit "$cid merge: the page files" "Record the accepted decision" "${pages[@]}"
  line "$MERGE"
  t_assert_eq 0 "$RC" "$cid merge: exit [$ERR]"
  t_assert_contains "$OUT" "merged $ID into main" "$cid merge: message"
  for i in "${every[@]}"; do
    present=no
    if git -C "$c" cat-file -e "main:$records/$X-${QIDS[i]:-}.md" 2>/dev/null; then present=yes; fi
    t_assert_eq yes "$present" "$cid merge: the decision record of ${ENTRY[i]} is on main"
  done
done

# ---- C5: a decide-and-report finding blocks until the worker records its decision -----------------------------

spec_of C1
new_case ABC-105-report dar_level
t_assert_contains "$(read_file "$WT/$page")" "level: decide-and-report" "setup: C5 page level"
plant "$PLANT"
line "$BUILD_CHECK"
t_assert_eq 1 "$RC" "C5 blocked: no row: build check exit [$ERR]"
t_assert_eq "$(expected blocked decide-and-report)" "$FOUND" "C5 blocked: no row: build check lines"
write_rows worker 0
line "$BUILD_CHECK"
t_assert_eq 0 "$RC" "C5 blocked: worker row: build check exit [$ERR]"
t_assert_eq "$(expected pending decide-and-report)" "$FOUND" "C5 blocked: worker row: build check lines"
plant_paths "$PLANT"
commit "C5 blocked: the planted change" "Plant the change" ${PATHS[@]+"${PATHS[@]}"}
refused "C5 blocked: decision not recorded on the page"
line "$BUILD_RECORD"
t_assert_eq 0 "$RC" "C5 accept: build record line [$ERR]"
line "$RECORD"
t_assert_eq 0 "$RC" "C5 accept: record line [$ERR]"
line "$CLOSE"
t_assert_eq 0 "$RC" "C5 accept: close line exit [$ERR] [$OUT]"
t_assert_eq "done" "$(status)" "C5 accept: the status"
t_assert_contains "$(read_block dependencies)" "- by: agent" "C5 accept: the page names the agent"
t_assert_contains "$(read_file "$WT/$records/$X-$ID-dependencies.md")" "- taken by: agent" \
  "C5 accept: the decision record"
commit "C5 merge: the page files" "Record the worker decision" "$page" "$records/$X-$ID-dependencies.md"
line "$MERGE"
t_assert_eq 0 "$RC" "C5 merge: exit [$ERR]"
t_assert_contains "$OUT" "merged $ID into main" "C5 merge: message"

# ---- C7: a changed fact with an untouched page cannot be done -------------------------------------------------

new_case ABC-106-fact fact_state
t_assert_contains "$(read_block dependencies)" "- state: fact" "setup: C7 entry state"
plant fact
line "$BUILD_CHECK"
t_assert_eq 1 "$RC" "C7 blocked: build check exit [$ERR]"
t_assert_eq "$(finding blocked dependencies ask 'recorded fact differs: dependencies not in the tree: left-pad')" \
  "$FOUND" "C7 blocked: build check lines"
held "C7 blocked"
plant_paths fact
commit "C7 blocked: the planted change" "Change a recorded fact" ${PATHS[@]+"${PATHS[@]}"}
refused "C7 blocked: merge"
mkdir -p "$io/c7"
awk '/^### / { at = $0 } at == "### dependencies" && /^- value: / { $0 = "- value: []" } { print }' \
  "$WT/$page" >"$io/c7/$X.md"
capture "$D" page write --tree "$WT" --task-dir "$TD" "$io/c7/$X.md"
t_assert_eq 0 "$RC" "C7 accept: page write exit [$ERR]"
capture "$D" check --tree "$WT" --task-dir "$TD"
t_assert_eq 0 "$RC" "C7 accept: check exit with the updated page [$ERR] [$OUT]"
line "$MERGE"
t_assert_eq 2 "$RC" "C7 accept: merge with the page uncommitted: exit [$ERR]"
commit "C7 accept: the page" "Update the recorded fact" "$page"
line "$MERGE"
t_assert_eq 0 "$RC" "C7 accept: merge exit [$ERR]"
t_assert_contains "$OUT" "merged $ID into main" "C7 accept: merge message"

# ---- C8 and C9: a change inside the pages reports nothing; a rule with no check is listed as unenforced -------

new_case ABC-107-inside
plant inside
line "$BUILD_CHECK"
t_assert_eq 0 "$RC" "C8 clean: build check exit [$ERR]"
t_assert_eq "" "$FOUND" "C8 clean: no blocked or pending line"
present=no
if [ -e "$TD/execution/direction-findings.jsonl" ]; then present=yes; fi
t_assert_eq no "$present" "C8 clean: no findings record"
t_assert_contains "$OUT" "unenforced: $X#names-are-short" "C9 unenforced: the check names the rule"
t_assert_contains "$OUT" "enforced elsewhere: $X#stack-decisions (rubric item)" \
  "C9 unenforced: the check names a rule enforced elsewhere"

# unenforced_section: the lines of the section of the report in OUT.
unenforced_section() {
  printf '%s\n' "$OUT" | awk '$0 == "### Unenforced rules" { on = 1; next } /^##/ { on = 0 } on { print }'
}
capture "$D" report --tree "$WT" --task-dir "$TD"
t_assert_eq 0 "$RC" "C9 unenforced: report exit [$ERR]"
t_assert_contains "$(unenforced_section)" "- unenforced: $X#names-are-short" "C9 unenforced: the report lists the rule"

line "$RECORD"
t_assert_eq 0 "$RC" "C8 done: record line [$ERR]"
line "$CLOSE"
t_assert_eq 0 "$RC" "C8 done: close line exit [$ERR] [$OUT]"
t_assert_eq "done" "$(status)" "C8 done: the status"
plant_paths inside
commit "C8 done: the change" "Change inside the pages" ${PATHS[@]+"${PATHS[@]}"}
line "$MERGE"
t_assert_eq 0 "$RC" "C8 done: merge exit [$ERR]"
t_assert_contains "$OUT" "merged $ID into main" "C8 done: merge message"

# ---- A missing input is an error, never a pass ---------------------------------------------------------------

mkdir -p "$io/no-pages"
printf '%s\n' '{"pages_dir":"docs/nothing"}' >"$io/no-pages/flow-config.json"
capture "$D" check --tree "$WT" --project-dir "$io/no-pages"
t_assert_eq 2 "$RC" "input: a missing pages directory: exit"
t_assert_contains "$ERR" "pages directory not found in the tree: docs/nothing" "input: a missing pages directory: message"

# ---- Switch-off controls: one guard removed in a copy of the plugin gives the opposite result ----------------

# switch_off <id> <copy> <file> <sed program>: changes a file of the copy and asserts that it changed.
switch_off() {
  local same=yes
  sed "$4" "$io/$2/$3" >"$io/mutated"
  cmp -s "$io/$2/$3" "$io/mutated" || same=no
  t_assert_eq no "$same" "$1 control: $2: the sed program changes $3"
  cat "$io/mutated" >"$io/$2/$3"
}
# mutant <id> <copy> <file> <sed program>: a new copy of the plugin in $io/<copy> with one guard switched off.
mutant() {
  cp -R "$plugin" "$io/$2"
  switch_off "$@"
}
# mutant_check <copy>: the check of the build step, run from the copy.
mutant_check() { capture "$io/$1/bin/harness-direction" check --tree "$WT" --task-dir "$TD" --pending; }

dc=lib/direction-check.sh
dp=lib/direction-page.sh

# C1: the dependency comparison; the same case serves the ladder condition.
spec_of C1
new_case ABC-201-control
plant "$PLANT"
line "$BUILD_CHECK"
t_assert_eq 1 "$RC" "C1 blocked: the control case is blocked by the product [$ERR]"
mutant C1 m-dep "$dc" '/^    ("dependencies", "dependencies", "new direct dependency"),$/d'
mutant_check m-dep
t_assert_eq 0 "$RC" "C1 control: without the dependency comparison the check passes [$ERR]"
t_assert_eq "" "$FOUND" "C1 control: without the dependency comparison no finding line"
audit_build "$L" "$plugin"
t_assert_contains "$OUT" "AUDIT-MISSING build.direction-check" "C1 blocked: the product applies the build step"
mutant C1 m-ladder bin/harness-ladder 's/answer = direction.has_direction()$/answer = False/'
audit_build "$io/m-ladder/bin/harness-ladder" "$io/m-ladder"
t_assert_contains "$OUT" "AUDIT-NOT-APPLICABLE build.direction-check" \
  "C1 control: without the direction condition the build step does not apply"

# C2: the import scan.
spec_of C2
new_case ABC-202-control
plant "$PLANT"
line "$BUILD_CHECK"
t_assert_eq 1 "$RC" "C2 blocked: the control case is blocked by the product [$ERR]"
mutant C2 m-import "$dc" 's/if any(layers for _, _, _, layers in sets):$/if False:/'
mutant_check m-import
t_assert_eq 0 "$RC" "C2 control: without the import scan the check passes [$ERR]"
t_assert_eq "" "$FOUND" "C2 control: without the import scan no finding line"

# C3: the module comparison and the directory comparison, each alone.
spec_of C3
new_case ABC-203-control
plant "$PLANT"
stage
line "$BUILD_CHECK"
t_assert_eq "$(expected blocked ask)" "$FOUND" "C3 blocked: the control case is blocked by the product"
mutant C3 m-module "$dc" '/^    ("modules", "modules", "new module"),$/d'
mutant_check m-module
t_assert_eq 1 "$RC" "C3 control: without the module comparison: exit [$ERR]"
t_assert_not_contains "$FOUND" "${DETAIL[0]}" "C3 control: without the module comparison the module line is gone"
t_assert_contains "$FOUND" "${DETAIL[1]}" "C3 control: without the module comparison the directory line stays"
mutant C3 m-top "$dc" '/^    ("top_level_dirs", "top-level-directories", "new top-level directory"),$/d'
mutant_check m-top
t_assert_eq 1 "$RC" "C3 control: without the directory comparison: exit [$ERR]"
t_assert_not_contains "$FOUND" "${DETAIL[1]}" "C3 control: without the directory comparison the directory line is gone"
t_assert_contains "$FOUND" "${DETAIL[0]}" "C3 control: without the directory comparison the module line stays"

# C4: the language comparison.
spec_of C4
new_case ABC-204-control
plant "$PLANT"
stage
line "$BUILD_CHECK"
t_assert_eq 1 "$RC" "C4 blocked: the control case is blocked by the product [$ERR]"
mutant C4 m-language "$dc" '/^    ("languages", "language", "new language"),$/d'
mutant_check m-language
t_assert_eq 0 "$RC" "C4 control: without the language comparison the check passes [$ERR]"
t_assert_eq "" "$FOUND" "C4 control: without the language comparison no finding line"

# C5: a worker row covers a decide-and-report finding.
spec_of C1
new_case ABC-205-control dar_level
plant "$PLANT"
write_rows worker 0
line "$BUILD_CHECK"
t_assert_eq 0 "$RC" "C5 blocked: the product lets the worker row cover the finding [$ERR]"
mutant C5 m-cover "$dc" \
  's/or line.level != "decide-and-report" or line.ident in direction$/or True or line.ident in direction/'
mutant_check m-cover
t_assert_eq 1 "$RC" "C5 control: when a worker row covers nothing the check fails [$ERR]"
t_assert_contains "$BLOCKED" "${DETAIL[0]}" "C5 control: when a worker row covers nothing the line is blocked"

# C6: both places that keep an ask point with the owner, switched off in one copy.
spec_of C1
new_case ABC-206-control
plant "$PLANT"
write_rows worker 0
line "$BUILD_CHECK"
t_assert_eq 1 "$RC" "C6 blocked: the control case is blocked by the product [$ERR]"
mutant C6 m-owner "$dp" 's/^    return level, needs$/    return level, False/'
switch_off C6 m-owner "$dc" 's/or line.level != "decide-and-report" or line.ident in direction$/or line.ident in direction/'
mutant_check m-owner
t_assert_eq 0 "$RC" "C6 control: without the owner requirement the worker row passes [$ERR]"
t_assert_contains "$FOUND" "$(finding pending dependencies ask "${DETAIL[0]}")" \
  "C6 control: without the owner requirement the ask line is pending"

# C7: the comparison of recorded facts.
new_case ABC-207-control fact_state
plant fact
line "$BUILD_CHECK"
t_assert_eq 1 "$RC" "C7 blocked: the control case is blocked by the product [$ERR]"
mutant C7 m-fact "$dc" 's/facts, uncompared = fact_lines(census, held, aspects)$/facts, uncompared = [], []/'
mutant_check m-fact
t_assert_eq 0 "$RC" "C7 control: without the fact comparison the check passes [$ERR]"
t_assert_eq "" "$FOUND" "C7 control: without the fact comparison no finding line"

# C8 and C9: the approved set, and the two places that name an unenforced rule.
new_case ABC-208-control
plant inside
mutant C8 m-allowed "$dc" 's/^    allowed = set(approved)$/    allowed = set()/'
mutant_check m-allowed
t_assert_eq 1 "$RC" "C8 control: without the approved set the inside change fails [$ERR]"
t_assert_contains "$OUT" "blocked $X#dependencies " "C8 control: without the approved set the inside change is reported"
mutant C9 m-unenforced "$dc" 's/lines.append("unenforced: %s" % ident)$/pass/'
mutant_check m-unenforced
t_assert_eq 0 "$RC" "C9 control: check without the unenforced line: exit [$ERR]"
t_assert_contains "$OUT" "enforced elsewhere: $X#stack-decisions" "C9 control: the switched-off check still reports"
t_assert_not_contains "$OUT" "unenforced: $X#names-are-short" "C9 control: the check line is gone"
mutant C9 m-report "$dp" 's/unenforced.append("- unenforced: %s" % point)$/pass/'
capture "$io/m-report/bin/harness-direction" report --tree "$WT" --task-dir "$TD"
t_assert_eq 0 "$RC" "C9 control: report without the unenforced line: exit [$ERR]"
t_assert_eq none "$(unenforced_section)" "C9 control: the report section says none"

# C1, acceptance: the decision record and the page, each alone, on an accepted and unrecorded case.
# accepted_case <task id>: C1 planted, accepted by the owner, not recorded.
accepted_case() {
  spec_of C1
  new_case "$1"
  plant "$PLANT"
  accept C1 0
  write_rows claimed 0
}
accepted_case ABC-209-control
mutant C1 m-norecord "$dp" 's/for path, text in list(records.items()) + list(marks.items())\]$/for path, text in []]/'
capture "$io/m-norecord/bin/harness-direction" record --tree "$WT" --task-dir "$TD"
t_assert_eq 0 "$RC" "C1 control: record without the record output: exit [$ERR]"
t_assert_eq changed "$(page_state)" "C1 control: record without the record output changes the page"
t_assert_eq "" "$(decision_records)" "C1 control: no decision record is written"

accepted_case ABC-210-control
mutant C1 m-nopage "$dp" 's/^        outputs.append((book\["path"\], data))$/        pass/'
capture "$io/m-nopage/bin/harness-direction" record --tree "$WT" --task-dir "$TD"
t_assert_eq 0 "$RC" "C1 control: record without the page output: exit [$ERR]"
t_assert_contains "$(decision_records)" "$records/$X-${QIDS[0]:-}.md" \
  "C1 control: record without the page output writes the record"
t_assert_eq unchanged "$(page_state)" "C1 control: the page is unchanged"

# C1, merge: the direction check of harness-merge.
spec_of C1
new_case ABC-211-control
plant "$PLANT"
plant_paths "$PLANT"
commit "C1 merge: the planted change of the control case" "Plant the change" ${PATHS[@]+"${PATHS[@]}"}
refused "C1 merge: the product refuses the control case"
mutant C1 m-merge bin/harness-merge 's/direction_ask check >&2 || crc=\$?$/true/'
before="$(git -C "$c" rev-parse main)"
capture env -u NIGHT_RUN -u HARNESS_NIGHT_PID "$io/m-merge/bin/harness-merge" "$TD"
t_assert_eq 0 "$RC" "C1 control: without the merge gate the violation merges [$ERR]"
moved=no
if [ "$(git -C "$c" rev-parse main)" != "$before" ]; then moved=yes; fi
t_assert_eq yes "$moved" "C1 control: without the merge gate main moves"

t_summary
