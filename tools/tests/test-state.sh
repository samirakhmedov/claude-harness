#!/usr/bin/env bash
# Unit tests for plugins/harness/bin/harness-state. Reads only its own fixtures under
# tools/tests/fixtures/state (never a real task directory) plus the shipped ladder.json for
# one smoke check of the default ladder lookup.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
# shellcheck disable=SC1091
. "$here/lib.sh"

S="$root/plugins/harness/bin/harness-state"
FX="$here/fixtures/state"
LAD="$FX/ladder-mini.json"
work="$(t_tmpdir)"
mkdir -p "$work/home"
export HOME="$work/home" HARNESS_HOME="$work/harness-home"

RC=0
OUT=""
run() {
  RC=0
  OUT="$("$@" 2>&1)" || RC=$?
}

new_task() { # name -> prints task dir with a fresh state.json
  local d="$work/$1"
  mkdir -p "$d"
  "$S" init "$d" --task-id "ABC-001-$1" --isolation worktree --branch "ABC-001-$1" --worktree ".worktrees/$1"
  printf '%s\n' "$d"
}

# ---- init skeleton
d="$(new_task skel)"
t_assert_eq planning "$("$S" get "$d" status)" "init status"
t_assert_eq worktree "$("$S" get "$d" isolation)" "init isolation"
t_assert_eq "{}" "$("$S" get "$d" steps)" "init steps empty"
t_assert_eq 0 "$("$S" get "$d" counters.plan_critique_rounds)" "counter plan_critique_rounds"
t_assert_eq 0 "$("$S" get "$d" counters.spec_agent_iterations)" "counter spec_agent_iterations"
t_assert_eq 0 "$("$S" get "$d" counters.decisions)" "counter decisions"
t_assert_eq 0 "$("$S" get "$d" counters.live_attempts)" "counter live_attempts"
case "$("$S" get "$d" created)" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) t__pass ;;
  *) t__fail "created is not a UTC timestamp" ;;
esac
run "$S" init "$d" --task-id ABC-001-skel --isolation worktree
t_assert_eq 4 "$RC" "init never overwrites"
mkdir -p "$work/ip"
run "$S" init "$work/ip" --task-id ABC-002-ip --isolation in-place
t_assert_eq 0 "$RC" "init in-place"
t_assert_eq null "$("$S" get "$work/ip" branch)" "in-place branch null"
run "$S" init "$work/ip2" --task-id ABC-002-ip --isolation in-place
t_assert_eq 3 "$RC" "init on a missing dir"
mkdir -p "$work/bad"
run "$S" init "$work/bad" --task-id bad_id --isolation worktree
t_assert_eq 2 "$RC" "init refuses a malformed task id"

# ---- get: absent key, scalars
run "$S" get "$d" no.such.key
t_assert_eq 3 "$RC" "absent key exits 3"
run "$S" get "$work/nonexistent" status
t_assert_eq 3 "$RC" "absent state.json exits 3"

# ---- set, +=, ?=, JSON versus string
"$S" set "$d" note=hello num=42 flag=true nothing=null lst='[1,2]' obj='{"a":1}' quoted='"7"'
t_assert_eq hello "$("$S" get "$d" note)" "string value"
t_assert_eq 42 "$("$S" get "$d" num)" "number value"
t_assert_eq true "$("$S" get "$d" flag)" "bool value"
t_assert_eq null "$("$S" get "$d" nothing)" "null value present"
t_assert_eq "[1, 2]" "$("$S" get "$d" lst)" "list value"
t_assert_eq 1 "$("$S" get "$d" obj.a)" "dotted read into an object"
t_assert_eq 7 "$(python3 -I -c 'import json,sys; print(type(json.load(open(sys.argv[1]))["quoted"]).__name__ == "str" and 7)' "$d/state.json")" "quoted JSON stays a string"
"$S" set "$d" num+=8 lst+=3 fresh+=5 freshlist+=x
t_assert_eq 50 "$("$S" get "$d" num)" "+= adds numbers"
t_assert_eq "[1, 2, 3]" "$("$S" get "$d" lst)" "+= appends to a list"
t_assert_eq 5 "$("$S" get "$d" fresh)" "+= on an absent number"
t_assert_eq '["x"]' "$("$S" get "$d" freshlist)" "+= on an absent non-number makes a list"
"$S" set "$d" note?=other novel?=first
t_assert_eq hello "$("$S" get "$d" note)" "?= keeps an existing value"
t_assert_eq first "$("$S" get "$d" novel)" "?= sets an absent key"
run "$S" set "$d" note+=1
t_assert_eq 2 "$RC" "+= on a string is refused"
"$S" set "$d" counters.decisions+=1
"$S" set "$d" counters.decisions+=1
t_assert_eq 2 "$("$S" get "$d" counters.decisions)" "set counters.decisions+=1"
run "$S" set "$d" 'bad key=1'
t_assert_eq 2 "$RC" "bad expression is a usage error"

# ---- shell metacharacters stay literal
# shellcheck disable=SC2016
meta='$(touch '"$work"'/pwned); `touch '"$work"'/pwned2` ; "q" '"'"'s'"'"' | & >x'
"$S" set "$d" "meta=$meta"
t_assert_eq "$meta" "$("$S" get "$d" meta)" "metacharacters literal"
if [ ! -e "$work/pwned" ] && [ ! -e "$work/pwned2" ] && [ ! -e "$work/x" ]; then t__pass; else t__fail "a metacharacter value was executed"; fi

# ---- transitions with the fixture ladder
d="$(new_task trans)"
run "$S" set "$d" status=planned
t_assert_eq 2 "$RC" "status set needs --stage"
run "$S" set "$d" status=planned --stage plan --ladder "$LAD"
t_assert_eq 0 "$RC" "planning -> planned at plan"
run "$S" set "$d" status=executing --stage plan --ladder "$LAD"
t_assert_eq 4 "$RC" "wrong stage refused"
run "$S" set "$d" status=executing --stage build --ladder "$LAD"
t_assert_eq 0 "$RC" "planned -> executing at build"
run "$S" set "$d" status=done --stage build --ladder "$LAD"
t_assert_eq 4 "$RC" "executing -> done at build refused"
t_assert_contains "$OUT" "key=status" "refusal names the key"
t_assert_contains "$OUT" "from=executing" "refusal names from"
t_assert_contains "$OUT" "to=done" "refusal names to"
t_assert_contains "$OUT" "stage=build" "refusal names the stage"
t_assert_eq executing "$("$S" get "$d" status)" "refused move leaves the file unchanged"
run "$S" set "$d" phases.execution.status=in_progress --stage build --ladder "$LAD"
t_assert_eq 0 "$RC" "execution in_progress"
run "$S" set "$d" phases.execution.status=done status=done --stage build --ladder "$LAD"
t_assert_eq 4 "$RC" "execution done together with status is refused"
run "$S" set "$d" phases.execution.status=done --stage build --ladder "$LAD"
t_assert_eq 0 "$RC" "execution done accepted"
t_assert_eq executing "$("$S" get "$d" status)" "execution done leaves top-level executing"
run "$S" set "$d" status=done --stage release --ladder "$LAD"
t_assert_eq 0 "$RC" "legal release transition"
t_assert_eq "done" "$("$S" get "$d" status)" "status done after release"
run "$S" set "$d" status=failed --stage whatever --ladder "$LAD"
t_assert_eq 0 "$RC" "any -> failed at any stage"
run "$S" set "$d" phases.flow_init.status=done --stage prepare --ladder "$LAD"
t_assert_eq 4 "$RC" "key without a transition table refused"

# requires_keys on the research transition
mkdir -p "$work/rk"
printf '{"task_id": "ABC-009-rk", "status": "planning", "phases": {}}' >"$work/rk/state.json"
run "$S" set "$work/rk" phases.research.status=in_progress --stage research --ladder "$LAD"
t_assert_eq 4 "$RC" "research in_progress refused before isolation"
t_assert_contains "$OUT" "isolation" "refusal names the missing key"
"$S" set "$work/rk" isolation=worktree
run "$S" set "$work/rk" phases.research.status=in_progress --stage research --ladder "$LAD"
t_assert_eq 0 "$RC" "research in_progress accepted after isolation"
mkdir -p "$work/rk2"
printf '{"task_id": "ABC-010-rk2", "status": "planning", "phases": {}}' >"$work/rk2/state.json"
run "$S" set "$work/rk2" isolation=in-place phases.research.status=in_progress --stage research --ladder "$LAD"
t_assert_eq 0 "$RC" "isolation set earlier in the same call counts"

# default ladder (shipped ladder.json) smoke
d="$(new_task shipped)"
"$S" set "$d" status=planned --stage plan
"$S" set "$d" status=executing --stage build
run "$S" set "$d" status=done --stage build
t_assert_eq 4 "$RC" "shipped ladder: executing -> done at build refused"
run "$S" set "$d" status=done --stage release
t_assert_eq 0 "$RC" "shipped ladder: release transition"

# ---- step ledger
d="$(new_task steps)"
st() { "$S" step "$d" "$@" --ladder "$LAD"; }
run st prepare.preflight "done" --stage prepare
t_assert_eq 0 "$RC" "step done"
t_assert_eq "done" "$("$S" get "$d" steps.prepare.preflight.status)" "step record readable by dotted get"
t_assert_eq prepare "$("$S" get "$d" steps.prepare.preflight.stage)" "step stage recorded"
case "$("$S" get "$d" steps.prepare.preflight.at)" in
  *T*Z) t__pass ;;
  *) t__fail "step at is not a UTC timestamp" ;;
esac
run st research.qa skipped --reason "not needed" --stage research
t_assert_eq 0 "$RC" "skippable yes step skipped"
t_assert_eq "not needed" "$("$S" get "$d" steps.research.qa.reason)" "reason recorded"
run st research.qa "done" --stage research
t_assert_eq "done" "$("$S" get "$d" steps.research.qa.status)" "second record keeps the last"
run st research.qa skipped --stage research
t_assert_eq 2 "$RC" "skipped without --reason is a usage error"
run st prepare.preflight skipped --reason r --stage prepare
t_assert_eq 4 "$RC" "never-skip id refused"
t_assert_contains "$OUT" "prepare.preflight" "refusal names the id"
run st plan.extra skipped --reason r --stage plan
t_assert_eq 4 "$RC" "never_skip list beats skippable yes"
run st build.review skipped --reason r --stage build
t_assert_eq 4 "$RC" "skippable no refused"
run st release.uat skipped --reason r --stage release
t_assert_eq 4 "$RC" "skipped refused for a defer row"
run st release.uat deferred --reason "no device" --stage release
t_assert_eq 0 "$RC" "deferred accepted for a defer row"
t_assert_eq deferred "$("$S" get "$d" steps.release.uat.status)" "deferred recorded"
run st research.qa deferred --reason r --stage research
t_assert_eq 4 "$RC" "deferred refused for a yes row"
run st release.uat deferred --stage release
t_assert_eq 2 "$RC" "deferred without --reason is a usage error"
run st build.device-test skipped --reason "no device" --stage build
t_assert_eq 0 "$RC" "conditional step may be skipped"
run st init.harness "done" --stage init
t_assert_eq 4 "$RC" "retired step refused"
run st no.such.step "done" --stage build
t_assert_eq 4 "$RC" "unknown step id refused"
run st research.qa "done" --stage build
t_assert_eq 4 "$RC" "stage mismatch refused"
run st init.scope "done" --stage prepare
t_assert_eq 0 "$RC" "runs_in stage accepted"
run st init.scope "done" --stage init
t_assert_eq 0 "$RC" "own stage accepted"
run "$S" step "$d" prepare.preflight "done" --stage prepare
t_assert_eq 0 "$RC" "step with the shipped ladder default location"

# ---- concurrency: two writers on one file
d="$(new_task conc)"
(for _ in $(seq 1 20); do "$S" set "$d" counters.decisions+=1; done; "$S" set "$d" writer_a=ok) &
pa=$!
(for _ in $(seq 1 20); do "$S" set "$d" counters.decisions+=1; done; "$S" set "$d" writer_b=ok) &
pb=$!
wait "$pa" || t__fail "writer a failed"
wait "$pb" || t__fail "writer b failed"
t_assert_eq ok "$("$S" get "$d" writer_a)" "writer a key survives"
t_assert_eq ok "$("$S" get "$d" writer_b)" "writer b key survives"
t_assert_eq 40 "$("$S" get "$d" counters.decisions)" "no lost increments"
t_assert_eq 0 "$(find "$d" -maxdepth 1 -name '.state.lock' | wc -l | tr -d ' ')" "lock released"

# ---- old files stay readable and byte-stable
mkdir -p "$work/leg"
cp "$FX/legacy-executing-all-done.json" "$work/leg/state.json"
"$S" set "$work/leg" branch=null
if cmp -s "$FX/legacy-executing-all-done.json" "$work/leg/state.json"; then t__pass; else t__fail "no-op set changed the bytes"; fi
"$S" set "$work/leg" added=1
t_assert_eq "done" "$("$S" get "$work/leg" phases.flow_init.status)" "old flow_init key preserved"
t_assert_eq '{"b": 1, "a": 2}' "$("$S" get "$work/leg" zz_unknown)" "unknown key keeps its order"
t_assert_eq "café kept" "$("$S" get "$work/leg" custom_note)" "non-ASCII value preserved"
first_keys="$(python3 -I -c 'import json,sys; print(",".join(json.load(open(sys.argv[1]))))' "$work/leg/state.json")"
t_assert_eq "task_id,created,status,isolation,branch,worktree,phases,zz_unknown,custom_note,added" "$first_keys" "key order preserved"

# ---- check: observed bad end states
mkdir -p "$work/tasks/ABC-001-a" "$work/tasks/ABC-002-b" "$work/tasks/ABC-003-c" "$work/tasks/_reviews/x"
cp "$FX/legacy-executing-all-done.json" "$work/tasks/ABC-001-a/state.json"
cp "$FX/legacy-two-copies-a.json" "$work/tasks/ABC-002-b/state.json"
cp "$FX/legacy-two-copies-b.json" "$work/tasks/ABC-003-c/state.json"
run "$S" check --tasks-dir "$work/tasks"
t_assert_eq 1 "$RC" "check flags the bad end states"
t_assert_contains "$OUT" "INCONSISTENT ABC-001-a" "execution done with top-level executing after release"
t_assert_contains "$OUT" "INCONSISTENT ABC-002-b" "copy a: done with open phases"
t_assert_contains "$OUT" "INCONSISTENT ABC-003-c" "copy b: planned with execution done"
d="$(new_task okay)"
run "$S" check "$d"
t_assert_eq 0 "$RC" "a fresh task is consistent"
# legal interim state: execution done, top-level executing, release not closed yet
d="$(new_task interim)"
"$S" set "$d" status=planned --stage plan --ladder "$LAD"
"$S" set "$d" status=executing --stage build --ladder "$LAD"
"$S" set "$d" phases.execution.status=in_progress --stage build --ladder "$LAD"
"$S" set "$d" phases.execution.status=done --stage build --ladder "$LAD"
run "$S" check "$d"
t_assert_eq 0 "$RC" "execution done, top-level executing before release is legal"
# a step ledger with release.close done but top-level not done
"$S" step "$d" prepare.preflight "done" --stage prepare --ladder "$LAD"
python3 -I -c '
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["steps"]["release.close"] = {"status": "done", "reason": "", "stage": "release", "at": "2026-01-01T00:00:00Z"}
json.dump(s, open(p, "w"), indent=2)
' "$d/state.json"
run "$S" check "$d"
t_assert_eq 1 "$RC" "release.close recorded but status not done is flagged"

# ---- check: stale tasks
mkdir -p "$work/stale/ABC-001-s" "$work/stale/ABC-002-t"
for n in ABC-001-s ABC-002-t; do
  printf '{"task_id": "%s", "status": "planning", "phases": {"research": {"status": "in_progress"}}}' "$n" >"$work/stale/$n/state.json"
  touch -t 202001010000 "$work/stale/$n/state.json"
done
run "$S" check --tasks-dir "$work/stale"
t_assert_eq 1 "$RC" "old in_progress phase is stale"
t_assert_contains "$OUT" "STALE ABC-001-s" "stale task named"
mkdir -p "$work/stale/ABC-002-t/execution/unattended"
printf 'alive\n' >"$work/stale/ABC-002-t/execution/unattended/STATUS.md"
run "$S" check "$work/stale/ABC-002-t"
t_assert_eq 0 "$RC" "fresh STATUS.md heartbeat clears staleness"
run "$S" check "$work/stale/ABC-001-s" --stale-hours 1000000
t_assert_eq 0 "$RC" "stale threshold is configurable"

# ---- decisions
d="$(new_task dec)"
run "$S" decisions "$d"
t_assert_eq 0 "$RC" "decisions without a log exits 0"
t_assert_eq 0 "$OUT" "decisions without a log prints 0"
mkdir -p "$d/execution"
{
  echo "# Decisions"
  for i in 1 2 3; do echo; echo "## D-$i - something"; echo "text mentioning D-99 inline"; done
} >"$d/execution/decisions.md"
run "$S" decisions "$d"
t_assert_eq 0 "$RC" "three decisions below the threshold"
t_assert_eq 3 "$OUT" "three decisions counted"
run "$S" decisions "$d" --threshold 3
t_assert_eq 1 "$RC" "threshold crossed exits 1"
for i in 4 5 6 7 8 9 10; do printf '\n## D-%s - more\n' "$i" >>"$d/execution/decisions.md"; done
run "$S" decisions "$d"
t_assert_eq 1 "$RC" "ten decisions cross the default threshold"

# ---- prune
d="$(new_task prune)"
run "$S" prune --scratch "$d"
t_assert_eq 0 "$RC" "prune without scratch exits 0"
t_assert_contains "$OUT" "total 0" "prune without scratch reports zero"
mkdir -p "$d/execution/scratch/sub"
head -c 3000 /dev/zero >"$d/execution/scratch/sub/big.bin"
head -c 10 /dev/zero >"$d/execution/scratch/small.bin"
run "$S" prune --scratch "$d"
t_assert_eq 0 "$RC" "prune default threshold lists nothing"
t_assert_not_contains "$OUT" "big.bin" "nothing above 50 MB"
run "$S" prune --scratch "$d" --min-bytes 1000
t_assert_contains "$OUT" "big 3000 sub/big.bin" "big file listed"
t_assert_contains "$OUT" "total 3010" "total size reported"
if [ -f "$d/execution/scratch/sub/big.bin" ]; then t__pass; else t__fail "dry run removed a file"; fi
run "$S" prune --scratch "$d" --min-bytes 1000 --apply
t_assert_eq 0 "$RC" "prune --apply"
if [ ! -e "$d/execution/scratch/sub/big.bin" ] && [ -f "$d/execution/scratch/small.bin" ]; then t__pass; else t__fail "apply removed the wrong files"; fi

# helpers for the prune contract: a task holding every protected artefact must come out unchanged
assert_present() { # path message
  if [ -e "$1" ]; then t__pass; else t__fail "$2: $1"; fi
}
assert_absent() { # path message
  if [ ! -e "$1" ] && [ ! -L "$1" ]; then t__pass; else t__fail "$2: $1"; fi
}
tree_sum() { # dir -> listing and checksums of everything except execution/scratch
  (
    cd "$1"
    find . -path ./execution/scratch -prune -o -print | LC_ALL=C sort
    find . -path ./execution/scratch -prune -o -type f -print | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done
  )
}
PROTECTED=(critique/critique.md execution/decisions.md execution/unattended/STATUS.md verification/wave-1.md handoff/build.md release/retro.md research/needs-delta.md .night/day/report.md .harness/usage.tsv)
make_protected() { # dir -> writes every protected artefact (state.json comes from new_task)
  local f
  for f in "${PROTECTED[@]}"; do
    mkdir -p "$1/${f%/*}"
    printf 'keep %s\n' "$f" >"$1/$f"
  done
}

# fixture task: dry run removes nothing, apply removes only scratch files
d="$(new_task prune-fixture)"
make_protected "$d"
mkdir -p "$d/execution/scratch/sub/deep"
printf 'one\n' >"$d/execution/scratch/a.bin"
printf 'two2\n' >"$d/execution/scratch/sub/b.bin"
printf 'three\n' >"$d/execution/scratch/sub/deep/c.log"
before="$(tree_sum "$d")"
run "$S" prune --scratch "$d" --min-bytes 0
t_assert_eq 0 "$RC" "fixture dry run exits 0"
t_assert_contains "$OUT" "big 4 a.bin" "dry run lists a.bin"
t_assert_contains "$OUT" "big 5 sub/b.bin" "dry run lists sub/b.bin"
t_assert_contains "$OUT" "big 6 sub/deep/c.log" "dry run lists sub/deep/c.log"
t_assert_contains "$OUT" "total 15" "dry run total"
t_assert_not_contains "$OUT" "removed" "dry run prints no removed line"
t_assert_eq "$before" "$(tree_sum "$d")" "dry run leaves the task tree unchanged"
assert_present "$d/execution/scratch/a.bin" "dry run kept a.bin"
assert_present "$d/execution/scratch/sub/b.bin" "dry run kept sub/b.bin"
assert_present "$d/execution/scratch/sub/deep/c.log" "dry run kept sub/deep/c.log"
run "$S" prune --scratch "$d" --min-bytes 0 --apply
t_assert_eq 0 "$RC" "fixture apply exits 0"
t_assert_contains "$OUT" "removed a.bin" "apply reports a.bin"
t_assert_contains "$OUT" "removed sub/b.bin" "apply reports sub/b.bin"
t_assert_contains "$OUT" "removed sub/deep/c.log" "apply reports sub/deep/c.log"
assert_absent "$d/execution/scratch/a.bin" "apply removed a.bin"
assert_absent "$d/execution/scratch/sub/b.bin" "apply removed sub/b.bin"
assert_absent "$d/execution/scratch/sub/deep/c.log" "apply removed sub/deep/c.log"
t_assert_eq "$before" "$(tree_sum "$d")" "apply leaves everything outside scratch unchanged"
order="$(printf '%s\n' "$OUT" | awk '/^removed /{r=1} /^big /{if (r) bad=1} END{print bad+0}')"
t_assert_eq 0 "$order" "every big line precedes the first removed line"
for f in state.json "${PROTECTED[@]}"; do
  assert_present "$d/$f" "protected file survived apply"
done
for f in critique execution/unattended verification handoff .night .harness; do
  if [ -d "$d/$f" ]; then t__pass; else t__fail "protected directory survived apply: $f"; fi
done

# literal default command: no --min-bytes, threshold stays at 50 MiB
d="$(new_task prune-default)"
make_protected "$d"
mkdir -p "$d/execution/scratch"
printf 'tiny\n' >"$d/execution/scratch/small.bin"
dd if=/dev/null of="$d/execution/scratch/huge.bin" bs=1 count=0 seek=52428801 2>/dev/null
before="$(tree_sum "$d")"
run "$S" prune --scratch "$d" --apply
t_assert_eq 0 "$RC" "default apply exits 0"
t_assert_contains "$OUT" "big 52428801 huge.bin" "default threshold lists the file above 50 MiB"
assert_absent "$d/execution/scratch/huge.bin" "default apply removed huge.bin"
assert_present "$d/execution/scratch/small.bin" "default apply kept the small file"
t_assert_eq "$before" "$(tree_sum "$d")" "default apply leaves everything outside scratch unchanged"

# escape (a): scratch is a link to the task directory itself
d="$(new_task prune-escape-self)"
make_protected "$d"
ln -s "$d" "$d/execution/scratch"
before="$(tree_sum "$d")"
run "$S" prune --scratch "$d" --min-bytes 0 --apply
t_assert_eq 4 "$RC" "scratch linked to the task dir is refused"
t_assert_contains "$OUT" "refusing: " "self link refusal text"
t_assert_not_contains "$OUT" "removed" "self link removed nothing"
t_assert_eq "$before" "$(tree_sum "$d")" "self link leaves the task tree unchanged"
assert_present "$d/state.json" "state.json survived the self link case"

# escape (b): execution is a link to a directory outside the task
d="$(new_task prune-escape-exec)"
make_protected "$d"
mv "$d/execution" "$work/out-exec"
mkdir -p "$work/out-exec/scratch"
printf 'victim\n' >"$work/out-exec/scratch/victim.bin"
ln -s "$work/out-exec" "$d/execution"
before="$(tree_sum "$d")"
run "$S" prune --scratch "$d" --min-bytes 0 --apply
t_assert_eq 4 "$RC" "execution linked outside the task is refused"
t_assert_contains "$OUT" "refusing: " "execution link refusal text"
t_assert_not_contains "$OUT" "removed" "execution link removed nothing"
t_assert_eq "$before" "$(tree_sum "$d")" "execution link leaves the task tree unchanged"
assert_present "$d/state.json" "state.json survived the execution link case"
assert_present "$work/out-exec/scratch/victim.bin" "file behind the execution link survived"

# escape (c): scratch is a link to a directory outside the task
d="$(new_task prune-escape-outside)"
make_protected "$d"
mkdir -p "$work/out-scratch"
printf 'victim\n' >"$work/out-scratch/victim.bin"
ln -s "$work/out-scratch" "$d/execution/scratch"
before="$(tree_sum "$d")"
run "$S" prune --scratch "$d" --min-bytes 0 --apply
t_assert_eq 4 "$RC" "scratch linked outside the task is refused"
t_assert_contains "$OUT" "refusing: " "outside link refusal text"
t_assert_not_contains "$OUT" "removed" "outside link removed nothing"
t_assert_eq "$before" "$(tree_sum "$d")" "outside link leaves the task tree unchanged"
assert_present "$d/state.json" "state.json survived the outside link case"
assert_present "$work/out-scratch/victim.bin" "file behind the scratch link survived"

# usage errors
run "$S" prune "$d"
t_assert_eq 2 "$RC" "prune without --scratch is a usage error"
run "$S" prune --scratch "$work/missing-dir"
t_assert_eq 3 "$RC" "prune of a missing directory exits 3"

# the task directory itself reached through a link
d="$(new_task prune-via-link)"
mkdir -p "$d/execution/scratch"
printf 'x\n' >"$d/execution/scratch/x.bin"
ln -s "$d" "$work/task-link"
run "$S" prune --scratch "$work/task-link" --min-bytes 0 --apply
t_assert_eq 0 "$RC" "prune through a linked task dir exits 0"
t_assert_contains "$OUT" "removed x.bin" "prune through a linked task dir removes the file"
assert_absent "$d/execution/scratch/x.bin" "x.bin removed through the linked task dir"

# links and FIFOs inside scratch are left alone
d="$(new_task prune-links)"
make_protected "$d"
mkdir -p "$d/execution/scratch"
printf 'four\n' >"$d/execution/scratch/real.bin"
ln -s ../../state.json "$d/execution/scratch/link-state"
ln -s ../../critique "$d/execution/scratch/link-dir"
mkfifo "$d/execution/scratch/pipe"
before="$(tree_sum "$d")"
run "$S" prune --scratch "$d" --min-bytes 0 --apply
t_assert_eq 0 "$RC" "links and fifo case exits 0"
t_assert_contains "$OUT" "big 5 real.bin" "regular file listed next to links"
t_assert_not_contains "$OUT" "link-state" "file link not listed"
t_assert_not_contains "$OUT" "link-dir" "directory link not listed"
t_assert_not_contains "$OUT" "pipe" "fifo not listed"
assert_absent "$d/execution/scratch/real.bin" "regular file removed next to links"
if [ -L "$d/execution/scratch/link-state" ]; then t__pass; else t__fail "file link was touched"; fi
if [ -L "$d/execution/scratch/link-dir" ]; then t__pass; else t__fail "directory link was touched"; fi
if [ -p "$d/execution/scratch/pipe" ]; then t__pass; else t__fail "fifo was touched"; fi
assert_present "$d/critique/critique.md" "file behind the directory link survived"
t_assert_eq "$before" "$(tree_sum "$d")" "links and fifo case leaves the task tree unchanged"

# failed removal: reported on stderr, exit 1, the other files are still removed
if [ "$(id -u)" = 0 ]; then
  echo "removal-failure case skipped: running as root" >&2
else
  d="$(new_task prune-locked)"
  mkdir -p "$d/execution/scratch/ro"
  printf 'free\n' >"$d/execution/scratch/free.bin"
  printf 'stuck\n' >"$d/execution/scratch/ro/stuck.bin"
  chmod 555 "$d/execution/scratch/ro"
  run "$S" prune --scratch "$d" --min-bytes 0 --apply
  chmod 755 "$d/execution/scratch/ro"
  t_assert_eq 1 "$RC" "failed removal exits 1"
  t_assert_contains "$OUT" "could not remove ro/stuck.bin" "failed removal named"
  t_assert_contains "$OUT" "removed free.bin" "other files still removed after a failure"
  assert_present "$d/execution/scratch/ro/stuck.bin" "locked file still present"
fi

# ---- alloc
tasks="$work/alloc"
run "$S" alloc "$tasks" --prefix PRJ --slug first-one
t_assert_eq PRJ-001-first-one "$OUT" "first allocation starts at 001"
run "$S" alloc "$tasks" --prefix PRJ --slug second
t_assert_eq PRJ-002-second "$OUT" "highest plus one"
mkdir -p "$tasks/PRJ-007-gap"
run "$S" alloc "$tasks" --prefix PRJ --slug after-gap
t_assert_eq PRJ-008-after-gap "$OUT" "highest existing number plus one"
run "$S" alloc "$tasks" --prefix PRJ --slug explicit --number 8
t_assert_eq PRJ-009-explicit "$OUT" "explicit number collision retries upward"
run "$S" alloc "$tasks" --slug default-prefix
t_assert_eq "001-default-prefix" "${OUT#PERS-}" "default prefix number"
t_assert_eq "PERS" "${OUT%%-*}" "default prefix is PERS and numbering is per prefix"
run "$S" alloc "$tasks" --prefix PRJ --slug "Bad Slug"
t_assert_eq 2 "$RC" "slug regex refusal"
run "$S" alloc "$tasks" --prefix "P1" --slug ok
t_assert_eq 2 "$RC" "prefix regex refusal"
run "$S" alloc "$tasks" --prefix PRJ --slug "-lead"
t_assert_eq 2 "$RC" "slug with a leading hyphen refused"
t_assert_eq 0 "$(find "$tasks" -maxdepth 1 -name '.alloc.lock' | wc -l | tr -d ' ')" "alloc lock released"
ctasks="$work/alloc-conc"
mkdir -p "$ctasks"
(for i in 1 2 3 4 5 6; do "$S" alloc "$ctasks" --prefix CON --slug "a$i" >>"$work/ids-a"; done) &
pa=$!
(for i in 1 2 3 4 5 6; do "$S" alloc "$ctasks" --prefix CON --slug "b$i" >>"$work/ids-b"; done) &
pb=$!
wait "$pa" || t__fail "alloc writer a failed"
wait "$pb" || t__fail "alloc writer b failed"
nums="$(cat "$work/ids-a" "$work/ids-b" | cut -d- -f2 | sort | tr '\n' ' ')"
t_assert_eq "001 002 003 004 005 006 007 008 009 010 011 012 " "$nums" "concurrent allocs get distinct numbers"
t_assert_eq 12 "$(find "$ctasks" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" "twelve directories exist"

# ---- alloc --brief-file: byte copy
bt="$work/brief-copy"
bdir="$work/brief-src"
mkdir -p "$bdir"
# one unit of hostile text: CRLF lines, multibyte text, shell syntax and id-like tokens
{
  # shellcheck disable=SC2016
  printf '$(touch %s)\r\n' "$bdir/exec-marker"
  # shellcheck disable=SC2016
  printf '`touch %s` and ${HOME} and $HOME\r\n' "$bdir/exec-marker-bt"
  printf '\320\237\321\200\320\270\320\262\320\265\321\202 \344\270\255 mixed text\r\n'
  printf '# ZZZ-999-other\r\n'
  printf 'ticket ABC-123 mentioned here\r\n'
  printf '\r\n\r\n   indented line with trailing spaces   \r\n'
} >"$bdir/unit"
: >"$bdir/large.txt"
while [ "$(wc -c <"$bdir/large.txt" | tr -d ' ')" -lt 153600 ]; do
  cat "$bdir/unit" >>"$bdir/large.txt"
done
printf '%s' 'last line without a newline' >>"$bdir/large.txt"
sz="$(wc -c <"$bdir/large.txt" | tr -d ' ')"
if [ "$sz" -ge 153600 ]; then t__pass; else t__fail "large brief is only $sz bytes"; fi

check_copy() { # id tasks_dir src label
  local hdr f
  hdr="$(printf '# %s\n\n' "$1" | wc -c | tr -d ' ')"
  for f in project.md task.md; do
    t_assert_eq "# $1" "$(head -n 1 "$2/$1/$f")" "$4: $f heading"
    if tail -c +"$((hdr + 1))" "$2/$1/$f" | cmp -s - "$3"; then t__pass; else t__fail "$4: $f bytes differ"; fi
  done
  if cmp -s "$2/$1/project.md" "$2/$1/task.md"; then t__pass; else t__fail "$4: project.md and task.md differ"; fi
  t_assert_eq 2 "$(find "$2/$1" -mindepth 1 | wc -l | tr -d ' ')" "$4: only the two brief files exist"
}

# key from the allocation: the id comes from the prefix, the slug and the counter, never from the brief text
run "$S" alloc "$bt" --prefix BRF --slug big --brief-file "$bdir/large.txt"
t_assert_eq 0 "$RC" "alloc with a large brief"
t_assert_eq "BRF-001-big" "$OUT" "stdout is only the id"
check_copy BRF-001-big "$bt" "$bdir/large.txt" "large brief"
if [ ! -e "$bdir/exec-marker" ] && [ ! -e "$bdir/exec-marker-bt" ]; then t__pass; else t__fail "brief text was executed"; fi
t_assert_not_contains "$(head -n 1 "$bt/BRF-001-big/project.md")" "ZZZ-999" "heading ignores the brief id-like token"
t_assert_not_contains "$(head -n 1 "$bt/BRF-001-big/project.md")" "ABC-123" "heading ignores the brief ticket token"

# key from the command line
run "$S" alloc "$bt" --prefix XYZ --number 41 --slug cli-key --brief-file "$bdir/large.txt"
t_assert_eq 0 "$RC" "alloc with an explicit number"
t_assert_eq "XYZ-041-cli-key" "$OUT" "explicit number gives the id"
check_copy XYZ-041-cli-key "$bt" "$bdir/large.txt" "command line key"

# key tokens in a small brief
printf 'ABC-123 is a ticket\n# ZZZ-999-other\n' >"$bdir/small.txt"
run "$S" alloc "$bt" --prefix BRF --slug small --brief-file "$bdir/small.txt"
t_assert_eq 0 "$RC" "alloc with a small brief"
t_assert_eq "BRF-002-small" "$OUT" "small brief tokens do not change the id"
check_copy BRF-002-small "$bt" "$bdir/small.txt" "small brief"

# no brief flag: behaviour is unchanged
run "$S" alloc "$bt" --prefix BRF --slug plain
t_assert_eq 0 "$RC" "alloc without a brief flag"
t_assert_eq "BRF-003-plain" "$OUT" "id without a brief flag"
assert_absent "$bt/BRF-003-plain/project.md" "no project.md without a brief flag"
assert_absent "$bt/BRF-003-plain/task.md" "no task.md without a brief flag"

# Unicode spaces are deliberately accepted: the whitespace set is the six ASCII bytes only
printf '\302\240' >"$bdir/nbsp.txt"
printf '\343\200\200' >"$bdir/ideo.txt"
run "$S" alloc "$bt" --prefix BRF --slug nbsp --brief-file "$bdir/nbsp.txt"
t_assert_eq 0 "$RC" "no-break space brief is accepted"
check_copy "$OUT" "$bt" "$bdir/nbsp.txt" "no-break space"
run "$S" alloc "$bt" --prefix BRF --slug ideo --brief-file "$bdir/ideo.txt"
t_assert_eq 0 "$RC" "ideographic space brief is accepted"
check_copy "$OUT" "$bt" "$bdir/ideo.txt" "ideographic space"

# one non-whitespace byte among whitespace is enough
printf ' \t\r\n\013\014x \n' >"$bdir/onex.txt"
run "$S" alloc "$bt" --prefix BRF --slug onex --brief-file "$bdir/onex.txt"
t_assert_eq 0 "$RC" "single non-whitespace byte brief is accepted"
check_copy "$OUT" "$bt" "$bdir/onex.txt" "single byte"

# a symlink to a regular file is followed
ln -s "$bdir/small.txt" "$bdir/link.txt"
run "$S" alloc "$bt" --prefix BRF --slug linked --brief-file "$bdir/link.txt"
t_assert_eq 0 "$RC" "symlinked brief is accepted"
check_copy "$OUT" "$bt" "$bdir/small.txt" "symlinked brief"

# ---- alloc --brief-file: refusals allocate nothing
rt="$work/brief-refuse"
rsrc="$work/brief-refuse-src"
mkdir -p "$rt" "$rsrc"
run "$S" alloc "$rt" --prefix BRF --slug seed
t_assert_eq BRF-001-seed "$OUT" "refusal fixture seed allocation"

brief_refused() { # label expected_rc path
  local before
  before="$(tree_sum "$rt")"
  run "$S" alloc "$rt" --prefix BRF --slug probe --brief-file "$3"
  t_assert_eq "$2" "$RC" "$1: exit code"
  t_assert_not_contains "$OUT" "canary-brief-7f3a" "$1: brief text never echoed"
  t_assert_eq "$before" "$(tree_sum "$rt")" "$1: tasks listing unchanged"
  t_assert_eq 0 "$(find "$rt" -maxdepth 1 -name '.alloc.lock' | wc -l | tr -d ' ')" "$1: no lock left behind"
}
counter_next() { # label expected_id
  run "$S" alloc "$rt" --prefix BRF --slug next
  t_assert_eq "$2" "$OUT" "$1: counter did not move"
}

: >"$rsrc/empty.txt"
mkdir -p "$rsrc/adir"
brief_refused missing 3 "$rsrc/absent.txt"
brief_refused empty 4 "$rsrc/empty.txt"
brief_refused directory 4 "$rsrc/adir"
brief_refused empty-path 2 ""
before="$(tree_sum "$rt")"
run "$S" alloc "$rt" --prefix BRF --slug probe --brief-file
t_assert_eq 2 "$RC" "brief flag without a value exits 2"
t_assert_eq "$before" "$(tree_sum "$rt")" "brief flag without a value leaves the listing unchanged"
run "$S" alloc "$work/brief-nodir" --prefix BRF --slug probe --brief-file "$rsrc/absent.txt"
t_assert_eq 3 "$RC" "missing brief with a missing tasks directory exits 3"
assert_absent "$work/brief-nodir" "missing tasks directory stays missing"
counter_next "after missing, empty, directory and usage refusals" BRF-002-next

# unreadable file (root ignores permission bits, so the case is skipped there)
if [ "$(id -u)" = 0 ]; then
  echo "unreadable-file case skipped: running as root" >&2
else
  printf 'canary-brief-7f3a\n' >"$rsrc/noread.txt"
  chmod 000 "$rsrc/noread.txt"
  brief_refused unreadable 4 "$rsrc/noread.txt"
  chmod 644 "$rsrc/noread.txt"
fi

# secret-path names are refused without being opened
printf 'canary-brief-7f3a\n' >"$rsrc/.env.brief"
mkdir -p "$rsrc/secrets"
printf 'canary-brief-7f3a\n' >"$rsrc/secrets/brief.txt"
printf 'canary-brief-7f3a\n' >"$rsrc/cert.PEM"
printf 'canary-brief-7f3a\n' >"$rsrc/id_rsa_brief"
ln -s "$rsrc/.env.brief" "$rsrc/innocent.txt"
brief_refused secret-env 4 "$rsrc/.env.brief"
t_assert_contains "$OUT" "secret-path guard" "secret-path refusal names the guard"
brief_refused secret-dir 4 "$rsrc/secrets/brief.txt"
brief_refused secret-pem 4 "$rsrc/cert.PEM"
brief_refused secret-key 4 "$rsrc/id_rsa_brief"
brief_refused secret-link 4 "$rsrc/innocent.txt"
before="$(tree_sum "$rt")"
run env HARNESS_GUARD=off "$S" alloc "$rt" --prefix BRF --slug probe --brief-file "$rsrc/.env.brief"
t_assert_eq 4 "$RC" "owner bypass does not weaken the secret-path refusal"
t_assert_not_contains "$OUT" "canary-brief-7f3a" "owner bypass: brief text never echoed"
t_assert_eq "$before" "$(tree_sum "$rt")" "owner bypass: tasks listing unchanged"

# FIFOs are refused without being opened: a writer is attached, so an open by the
# implementation would return and the writer would finish. The writer may linger as a
# zombie when kill -0 runs, so the exit code asserted in brief_refused is the real guard
# and kill -0 is a second signal.
mkfifo "$rsrc/secrets/pipe"
printf x >"$rsrc/secrets/pipe" &
wp=$!
brief_refused secret-fifo 4 "$rsrc/secrets/pipe"
if kill -0 "$wp" 2>/dev/null; then t__pass; else t__fail "secret FIFO was opened"; fi
kill "$wp" 2>/dev/null || true
wait "$wp" 2>/dev/null || true
mkfifo "$rsrc/plain-pipe"
printf x >"$rsrc/plain-pipe" &
wp=$!
brief_refused plain-fifo 4 "$rsrc/plain-pipe"
if kill -0 "$wp" 2>/dev/null; then t__pass; else t__fail "plain FIFO was opened"; fi
kill "$wp" 2>/dev/null || true
wait "$wp" 2>/dev/null || true

# whitespace-only files: each of the six bytes alone and all six mixed
printf '\040\040\040\040' >"$rsrc/ws-1.txt"
printf '\011\011\011\011' >"$rsrc/ws-2.txt"
printf '\012\012\012\012' >"$rsrc/ws-3.txt"
printf '\013\013\013\013' >"$rsrc/ws-4.txt"
printf '\014\014\014\014' >"$rsrc/ws-5.txt"
printf '\015\015\015\015' >"$rsrc/ws-6.txt"
printf '\040\011\012\013\014\015' >"$rsrc/ws-7.txt"
for n in 1 2 3 4 5 6 7; do
  if [ "$(wc -c <"$rsrc/ws-$n.txt" | tr -d ' ')" -gt 0 ]; then t__pass; else t__fail "ws-$n is empty"; fi
  brief_refused "ws-$n" 4 "$rsrc/ws-$n.txt"
done
counter_next "after every refusal group" BRF-003-next

# the same files with one trailing non-whitespace byte are accepted
for n in 1 2 3 4 5 6 7; do
  { cat "$rsrc/ws-$n.txt"; printf x; } >"$rsrc/ws-$n-x.txt"
  run "$S" alloc "$rt" --prefix BRF --slug "ws-$n" --brief-file "$rsrc/ws-$n-x.txt"
  t_assert_eq 0 "$RC" "ws-$n with a trailing byte is accepted"
  check_copy "$OUT" "$rt" "$rsrc/ws-$n-x.txt" "ws-$n with a trailing byte"
done

# a write failure after allocation is undone and the number is reused
wt="$work/brief-limit"
run "$S" alloc "$wt" --prefix BRF --slug seed
t_assert_eq BRF-001-seed "$OUT" "limit fixture seed allocation"
before="$(tree_sum "$wt")"
lim_alloc() {
  (
    ulimit -f 100
    exec "$S" alloc "$wt" --prefix BRF --slug lim --brief-file "$bdir/large.txt"
  )
}
run lim_alloc
case "$RC" in
  1)
    t_assert_contains "$OUT" "could not write the brief files; allocation undone" "write failure reports the undo"
    t_assert_not_contains "$OUT" "here document" "wrapper started before the limit hit"
    t_assert_eq "$before" "$(tree_sum "$wt")" "write failure leaves the tasks tree unchanged"
    t_assert_eq 0 "$(find "$wt" -name '*.tmp.*' | wc -l | tr -d ' ')" "write failure leaves no temp file"
    run "$S" alloc "$wt" --prefix BRF --slug after
    t_assert_eq BRF-002-after "$OUT" "number reused after the undone allocation"
    ;;
  0)
    echo "write-failure case skipped: file size limit not enforced" >&2
    ;;
  *)
    t__fail "write-failure case: unexpected exit $RC"
    ;;
esac

# ---- alloc --exact
et="$work/brief-exact"
mkdir -p "$et"
run "$S" alloc "$et" --prefix BRF --slug a
t_assert_eq BRF-001-a "$OUT" "exact fixture first allocation"
run "$S" alloc "$et" --prefix BRF --slug b
t_assert_eq BRF-002-b "$OUT" "exact fixture second allocation"

# a free exact id is created as given, not moved to the next free number
run "$S" alloc "$et" --prefix BRF --number 9 --slug typo-free --exact
t_assert_eq 0 "$RC" "exact free id exits 0"
t_assert_eq BRF-009-typo-free "$OUT" "exact free id is created as given"
assert_present "$et/BRF-009-typo-free" "exact directory exists"
assert_absent "$et/BRF-003-typo-free" "exact id is not moved to the next free number"
# numbering is per prefix
run "$S" alloc "$et" --prefix QQQ --number 9 --slug other-prefix --exact
t_assert_eq 0 "$RC" "exact id of another prefix exits 0"
t_assert_eq QQQ-009-other-prefix "$OUT" "exact id of another prefix with the same number"

# typo case: the number is taken, so nothing is allocated and the existing files stay byte-equal
printf 'keep project\n' >"$et/BRF-009-typo-free/project.md"
printf 'keep task\n' >"$et/BRF-009-typo-free/task.md"
cp "$et/BRF-009-typo-free/project.md" "$work/exact-p.copy"
cp "$et/BRF-009-typo-free/task.md" "$work/exact-t.copy"
before="$(tree_sum "$et")"
run "$S" alloc "$et" --prefix BRF --number 9 --slug typo-fre --exact --brief-file "$bdir/small.txt"
t_assert_eq 4 "$RC" "exact id with a taken number exits 4"
t_assert_contains "$OUT" "BRF-009-typo-free" "refusal names the existing entry"
t_assert_eq "$before" "$(tree_sum "$et")" "exact refusal leaves the listing unchanged"
if cmp -s "$et/BRF-009-typo-free/project.md" "$work/exact-p.copy"; then t__pass; else t__fail "exact refusal changed project.md"; fi
if cmp -s "$et/BRF-009-typo-free/task.md" "$work/exact-t.copy"; then t__pass; else t__fail "exact refusal changed task.md"; fi
t_assert_eq 0 "$(find "$et" -maxdepth 1 -name '.alloc.lock' | wc -l | tr -d ' ')" "exact refusal leaves no lock behind"

exact_refused() { # label number slug expected_name
  local snap
  snap="$(tree_sum "$et")"
  run "$S" alloc "$et" --prefix BRF --number "$2" --slug "$3" --exact
  t_assert_eq 4 "$RC" "$1: exit code"
  t_assert_contains "$OUT" "$4" "$1: refusal names the existing entry"
  t_assert_eq "$snap" "$(tree_sum "$et")" "$1: listing unchanged"
  t_assert_eq 0 "$(find "$et" -maxdepth 1 -name '.alloc.lock' | wc -l | tr -d ' ')" "$1: no lock left behind"
}
exact_refused "same number and same slug" 9 typo-free BRF-009-typo-free
exact_refused "same number and unrelated slug" 9 unrelated BRF-009-typo-free
printf 'note\n' >"$et/BRF-005-note"
exact_refused "plain file entry" 5 fresh BRF-005-note
mkdir -p "$et/BRF-0007-wide"
exact_refused "wider number spelling" 7 narrow BRF-0007-wide

# the counter did not move, and the non-exact behaviour is unchanged
run "$S" alloc "$et" --prefix BRF --slug after
t_assert_eq BRF-010-after "$OUT" "counter is the highest existing number plus one after the refusals"
run "$S" alloc "$et" --prefix BRF --number 9 --slug moves-on
t_assert_eq BRF-011-moves-on "$OUT" "without the exact flag a used number moves to the next free one"

# exact together with a brief
run "$S" alloc "$et" --prefix BRF --number 30 --slug exact-brief --exact --brief-file "$bdir/large.txt"
t_assert_eq 0 "$RC" "exact with a brief exits 0"
t_assert_eq BRF-030-exact-brief "$OUT" "exact with a brief creates the given id"
check_copy BRF-030-exact-brief "$et" "$bdir/large.txt" "exact with brief"

# usage errors: the exact flag needs both the prefix and the number
before="$(tree_sum "$et")"
run "$S" alloc "$et" --prefix BRF --slug x --exact
t_assert_eq 2 "$RC" "exact without a number exits 2"
t_assert_eq "$before" "$(tree_sum "$et")" "exact without a number leaves the listing unchanged"
run "$S" alloc "$et" --slug x --number 40 --exact
t_assert_eq 2 "$RC" "exact without a prefix exits 2"
t_assert_eq "$before" "$(tree_sum "$et")" "exact without a prefix leaves the listing unchanged"
assert_absent "$et/BRF-040-x" "no entry for the refused exact calls"
t_assert_eq 0 "$(find "$et" -maxdepth 1 -name 'BRF-040-*' | wc -l | tr -d ' ')" "no BRF-040 entry of any slug"

# the usage text names both new flags
run "$S" alloc
t_assert_eq 2 "$RC" "alloc without arguments is a usage error"
t_assert_contains "$OUT" "--exact" "usage names the exact flag"
t_assert_contains "$OUT" "--brief-file" "usage names the brief flag"

# ---- usage
run "$S"
t_assert_eq 2 "$RC" "no command is a usage error"
run "$S" frobnicate
t_assert_eq 2 "$RC" "unknown command is a usage error"

# ---- project profile: stage ids, phase transitions and project keys on the shipped ladder
d="$(new_task proj)"
for pair in decompose.decomposer:decompose decompose.lint:decompose decompose.coverage:decompose \
  decompose.critic:decompose sweep.questions:sweep sweep.access:sweep sweep.readiness:sweep \
  launch.approve:launch launch.materialize:launch launch.line:launch; do
  run "$S" step "$d" "${pair%%:*}" "done" --stage "${pair##*:}"
  t_assert_eq 0 "$RC" "project step ${pair%%:*} accepted at its stage"
  t_assert_eq "done" "$("$S" get "$d" "steps.${pair%%:*}.status")" "project step ${pair%%:*} recorded"
done
run "$S" step "$d" decompose.lint "done" --stage sweep
t_assert_eq 4 "$RC" "project step refused with a wrong stage"
run "$S" step "$d" sweep.access "done" --stage launch
t_assert_eq 4 "$RC" "sweep step refused at launch"
run "$S" step "$d" launch.line skipped --reason r --stage launch
t_assert_eq 4 "$RC" "project step with skippable no refused"
for ph in flow_decompose:decompose flow_sweep:sweep flow_launch:launch; do
  key="phases.${ph%%:*}.status"
  stg="${ph##*:}"
  run "$S" set "$d" "$key=in_progress" --stage "$stg"
  t_assert_eq 0 "$RC" "$key null to in_progress"
  run "$S" set "$d" "$key=failed" --stage "$stg"
  t_assert_eq 0 "$RC" "$key in_progress to failed"
  run "$S" set "$d" "$key=in_progress" --stage "$stg"
  t_assert_eq 0 "$RC" "$key failed to in_progress"
  run "$S" set "$d" "$key=done" --stage "$stg"
  t_assert_eq 0 "$RC" "$key in_progress to done"
done
run "$S" set "$d" phases.flow_launch.status=in_progress --stage launch
t_assert_eq 4 "$RC" "done back to in_progress refused"
run "$S" set "$d" phases.flow_nothing.status=in_progress --stage launch
t_assert_eq 4 "$RC" "status key without a transitions table refused"
t_assert_eq planning "$("$S" get "$d" status)" "top-level status stays planning after flow_launch done"
run "$S" set "$d" project.board_dir=board project.lane_prefix=PRJ project.max_cards=40 project.cards_total=12
t_assert_eq 0 "$RC" "project keys accepted without a stage"
t_assert_eq board "$("$S" get "$d" project.board_dir)" "project.board_dir stored"
t_assert_eq PRJ "$("$S" get "$d" project.lane_prefix)" "project.lane_prefix stored"
t_assert_eq 40 "$("$S" get "$d" project.max_cards)" "project.max_cards stored"
t_assert_eq 12 "$("$S" get "$d" project.cards_total)" "project.cards_total stored"

t_summary
