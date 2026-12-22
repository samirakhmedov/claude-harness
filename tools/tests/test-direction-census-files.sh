#!/usr/bin/env bash
# Test of harness-direction census, file part: the JSON over a planted git checkout (languages, top-level
# directories, tests, CI), the secret filter, no stub call, identical runs, a disabled repository fsmonitor
# command, the exit 2 refusals, an absent git, and two mutants that show the guards can fail.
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

unset HARNESS_DIRECTION_SELF_ROOT
kit_repo

fx="$here/fixtures/direction/census-files"
entry="$root/plugins/harness/bin/harness-direction"
module="$root/plugins/harness/lib/direction-census.sh"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
io="$w/io"
mkdir -p "$io"

# run_census <entry script> [args...]: sets RC, OUT and ERR.
run_census() {
  local script="$1"
  shift
  RC=0
  "$BASH" "$script" "$@" </dev/null >"$io/out" 2>"$io/err" || RC=$?
  OUT="$(cat "$io/out")"
  ERR="$(cat "$io/err")"
}

# ---- Fixture repository: the planted tree plus entries that exist in the index only
base="$(t_tmpdir)"
base="$(cd "$base" && pwd -P)"
repo="$base/census repo"
mkdir "$repo"
cp -pR "$fx/tree/." "$repo/"
git -C "$repo" init -q
git -C "$repo" add .

marker="census-marker-$$-$RANDOM$RANDOM"
blob="$(printf '%s\n' "$marker" | git -C "$repo" hash-object -w --stdin)"
# plant <mode> <path>: an index entry only; nothing of that name is written to disk.
plant() {
  git -C "$repo" update-index --add --cacheinfo "$1,$blob,$2"
}
secret_paths=(
  .env.example .env.d/run.sh secrets/tool.py secrets/test_hidden.py certs/server.pem certs/client.key
  certs/app.jks app/id_rsa_test.py .keys/test_k.py .config/gh/hosts.yml
)
for p in "${secret_paths[@]}"; do
  plant 100644 "$p"
done
plant 100644 indexed/only_index.py
plant 120000 links/alias.py
plant 160000 vendor/module.py

# ---- Main run, repeated, and with an inherited GIT_DIR
run_census "$entry" census --tree "$repo"
t_assert_eq 0 "$RC" "main run exit"
t_assert_exit 0 cmp "$io/out" "$fx/expected.json"
keys="languages,top_level_dirs,dependencies,frameworks,modules,build_plugins,build_settings,platform_targets,tests,ci"
t_assert_eq "$keys" "$(jq -r 'keys_unsorted|join(",")' "$io/out")" "keys and their order"
t_assert_exit 0 jq -e '[.[][] | .state] | length > 0 and all(. == "fact")' "$io/out"
cp "$io/out" "$io/main.out"
cp "$io/err" "$io/main.err"

run_census "$entry" census --tree "$repo"
t_assert_exit 0 cmp "$io/main.out" "$io/out"

other="$(t_tmpdir)/other repo"
mkdir "$other"
printf 'other\n' >"$other/other.txt"
git -C "$other" init -q
git -C "$other" add other.txt
export GIT_DIR="$other/.git"
run_census "$entry" census --tree "$repo"
unset GIT_DIR
t_assert_eq 0 "$RC" "exit with an inherited GIT_DIR"
t_assert_exit 0 cmp "$io/out" "$fx/expected.json"

# ---- Secret paths: the plant is live, and nothing of it reaches either stream
listed=$'\n'"$(git -C "$repo" ls-files)"$'\n'
for p in "${secret_paths[@]}"; do
  t_assert_contains "$listed" $'\n'"$p"$'\n' "planted path not in the index"
done
main_out="$(cat "$io/main.out")"
main_err="$(cat "$io/main.err")"
# No bare ".config" needle: the test entry name jest.config.* holds it.
for needle in "${secret_paths[@]}" secrets .keys .config/ .env certs id_rsa "$marker"; do
  t_assert_not_contains "$main_out" "$needle" "secret text on stdout"
  t_assert_not_contains "$main_err" "$needle" "secret text on stderr"
done
t_assert_exit 0 jq -e '.top_level_dirs | all(.name != ".config")' "$io/main.out"

# ---- No stub was called; the control shows that the planted gradlew records
t_assert_exit 0 test -f "$KIT_CALLS"
t_assert_exit 1 test -s "$KIT_CALLS"
rc=0
"$repo/gradlew" </dev/null >/dev/null 2>&1 || rc=$?
t_assert_eq 99 "$rc" "gradlew stub exit"
t_assert_contains "$(cat "$KIT_CALLS")" gradlew "gradlew call record"

# ---- A subdirectory of the checkout
run_census "$entry" census --tree "$repo/web"
t_assert_eq 0 "$RC" "subtree exit"
t_assert_exit 0 jq -e '.languages | map([.name,.files]) == [["HTML",1],["JavaScript",2],["TypeScript",3]]' "$io/out"
t_assert_exit 0 jq -e '.top_level_dirs | map(.name) == ["__tests__","src"]' "$io/out"
t_assert_exit 0 jq -e '.tests | map(.name) == ["*.spec.*","*.test.*","__tests__/","jest.config.*"]' "$io/out"
t_assert_exit 0 jq -e '.tests | map(select(.name == "jest.config.*") | .dirs) == [["."]]' "$io/out"
t_assert_exit 0 jq -e '.ci == []' "$io/out"

# The entry below .config is secret only together with the path prefix.
mkdir "$repo/.config"
run_census "$entry" census --tree "$repo/.config"
t_assert_eq 0 "$RC" "exit below a secret prefix"
t_assert_exit 0 jq -e '.top_level_dirs == [] and .languages == []' "$io/out"

# ---- A conflicted path is one file
printf '100644 %s %s\tconflict/merge.py\n' "$blob" 1 "$blob" 2 "$blob" 3 |
  git -C "$repo" update-index --index-info
stages="$(git -C "$repo" ls-files -s conflict/merge.py | grep -c .)"
t_assert_eq 3 "${stages// /}" "conflict stages in the index"
run_census "$entry" census --tree "$repo"
t_assert_eq 0 "$RC" "exit with a conflicted index"
t_assert_eq 7 "$(jq -r '.languages[] | select(.name == "Python") | .files' "$io/out")" "Python files with a conflict"
t_assert_exit 0 jq -e '.top_level_dirs | any(.name == "conflict")' "$io/out"

# ---- The repository's fsmonitor command does not run; the control shows that a plain ls-files runs it
fsm="$(t_tmpdir)"
record="$fsm/record"
: >"$record"
printf '#!/bin/sh\necho called >>"%s"\nexit 1\n' "$record" >"$fsm/fsmonitor"
chmod +x "$fsm/fsmonitor"
git -C "$repo" config core.fsmonitor "$fsm/fsmonitor"
run_census "$entry" census --tree "$repo"
t_assert_eq 0 "$RC" "exit with an fsmonitor command set"
t_assert_exit 1 test -s "$record"
git -C "$repo" ls-files >/dev/null 2>&1
t_assert_exit 0 test -s "$record"

# ---- Mutant controls on a scratch copy of the plugin
plug="$w/plug"
mkdir -p "$plug/bin" "$plug/lib"
cp -p "$entry" "$plug/bin/"
for f in "$root"/plugins/harness/lib/*.sh; do
  cp -p "$f" "$plug/lib/"
done
mutant="$plug/lib/direction-census.sh"

# Fault A: no secret filter.
sed 's/secret_path(prefix + path)/False/' "$module" >"$mutant"
t_assert_exit 1 cmp -s "$module" "$mutant"
run_census "$plug/bin/harness-direction" census --tree "$repo"
t_assert_eq 0 "$RC" "exit of the mutant without the filter"
t_assert_exit 0 jq -e '.top_level_dirs | any(.name == "secrets")' "$io/out"

# Fault B: the repository's fsmonitor setting stays in force.
sed 's/core\.fsmonitor=false/core.quotepath=false/' "$module" >"$mutant"
t_assert_exit 1 cmp -s "$module" "$mutant"
: >"$record"
run_census "$plug/bin/harness-direction" census --tree "$repo"
t_assert_exit 0 test -s "$record"

# ---- Exit 2: no checkout, and bad arguments
# refused <stderr text> [args...]: exit 2, nothing on stdout, a prefixed message that holds the text.
refused() {
  local want="$1"
  shift
  run_census "$entry" "$@"
  t_assert_eq 2 "$RC" "exit of: $*"
  t_assert_eq "" "$OUT" "stdout of: $*"
  t_assert_eq "harness-direction:" "${ERR:0:18}" "message prefix of: $*"
  t_assert_contains "$ERR" "$want" "message of: $*"
}

plain="$(t_tmpdir)"
plain="$(cd "$plain" && pwd -P)"
mkdir "$plain/dir"
export GIT_CEILING_DIRECTORIES="$plain"
refused "not a git checkout" census --tree "$plain/dir"
unset GIT_CEILING_DIRECTORIES
refused "not a git checkout" census --tree "$base/missing"
refused "not a git checkout" census --tree "$repo/.git"
refused "usage:" census
refused "usage:" census --tree ""
refused "usage:" census --tree "$repo" --unknown

# ---- git absent
nogit="$w/nogit"
mkdir "$nogit"
for t in bash dirname basename cat env uname sed grep python3; do
  src="$(command -v "$t" || true)"
  case "$src" in
    /*) ln -s "$src" "$nogit/$t" ;;
  esac
done
t_assert_exit 1 env PATH="$nogit" "$BASH" -c 'command -v git'
RC=0
env PATH="$nogit" "$BASH" "$entry" census --tree "$repo" </dev/null >"$io/out" 2>"$io/err" || RC=$?
OUT="$(cat "$io/out")"
ERR="$(cat "$io/err")"
t_assert_eq 1 "$RC" "exit without git"
t_assert_eq "DEFERRED (tool-absent:git): harness-direction$(printf ' %q' census --tree "$repo")" "$OUT" \
  "line without git"
t_assert_not_contains "$OUT" PASS "stdout without git"
t_assert_not_contains "$ERR" PASS "stderr without git"

t_summary
