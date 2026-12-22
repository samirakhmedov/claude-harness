#!/usr/bin/env bash
# Test of harness-direction census, manifest part: the six manifest lists over a planted git checkout, the
# unreadable cases, the accepted manifest forms, the secret filter, symlink containment, credential removal,
# no stub call, and five mutants that show the guards can fail.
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

fx="$here/fixtures/direction/census-manifests"
entry="$root/plugins/harness/bin/harness-direction"
module="$root/plugins/harness/lib/direction-census.sh"
w="$(t_tmpdir)"
w="$(cd "$w" && pwd -P)"
io="$w/io"
mkdir -p "$io"
keys="languages,top_level_dirs,dependencies,frameworks,modules,build_plugins,build_settings,platform_targets,tests,ci"

# run_census <entry script> [args...]: sets RC, OUT and ERR.
run_census() {
  local script="$1"
  shift
  RC=0
  "$BASH" "$script" "$@" </dev/null >"$io/out" 2>"$io/err" || RC=$?
  OUT="$(cat "$io/out")"
  ERR="$(cat "$io/err")"
}

# ---- Fixture repository: the planted tree, all of it tracked
base="$(t_tmpdir)"
base="$(cd "$base" && pwd -P)"
repo="$base/census repo"
mkdir "$repo"
cp -pR "$fx/tree/." "$repo/"
git -C "$repo" init -q
git -C "$repo" add .
expected="$io/expected"
jq . "$fx/expected.json" >"$expected"

# fresh_copy: sets copy to a new copy of the planted repository. Call it directly, never in $(...).
fresh_copy() {
  copy="$(t_tmpdir)"
  copy="$(cd "$copy" && pwd -P)"
  cp -pR "$repo/." "$copy/"
}

# ---- Main run, and the same run again
run_census "$entry" census --tree "$repo"
t_assert_eq 0 "$RC" "main run exit"
t_assert_eq "" "$ERR" "main run stderr"
t_assert_exit 0 cmp "$io/out" "$expected"
t_assert_eq "$keys" "$(jq -r 'keys_unsorted|join(",")' "$io/out")" "keys and their order"
t_assert_exit 0 jq -e '[.[][] | .state] | length > 0 and all(. == "fact")' "$io/out"
cp "$io/out" "$io/main.out"

run_census "$entry" census --tree "$repo"
t_assert_exit 0 cmp "$io/main.out" "$io/out"

# ---- Planted values, one assertion per filled field
# main_has <jq filter> <message>
main_has() {
  local rc=0
  jq -e "$1" "$io/main.out" >/dev/null 2>&1 || rc=$?
  t_assert_eq 0 "$rc" "$2"
}
main_has '.dependencies | any(.path == "gradle/libs.versions.toml" and .name == "junit:junit" and .version == "4.13.2"
  and .scope == "libraries")' "catalog dependency"
main_has '.dependencies | any(.path == "package.json" and .name == "express" and .version == "5.3.0"
  and .scope == "dependencies")' "npm dependency"
main_has '([.frameworks[].name] | unique) == ["Android", "Angular", "Django", "Express", "FastAPI", "Flask", "Flutter",
  "Jetpack Compose", "Next.js", "Rails", "React", "Spring Boot", "Vue"]' "framework names"
main_has '.modules | any(.name == ":app" and .depends_on == [":core-lib"])' "edges of :app"
main_has '.modules | any(.name == ":core-lib" and .depends_on == [":legacy"])' "edges of :core-lib"
main_has '.modules | any(.name == "@sample/web" and .depends_on == ["@sample/ui"])' "edges of @sample/web"
main_has '.modules | any(.name == "sample-cli" and .depends_on == ["sample-core"])' "edges of sample-cli"
main_has '.modules | any(.name == "web" and .depends_on == ["domain"])' "edges of web"
main_has '.modules | any(.name == "Tool" and .depends_on == ["Core"])' "edges of Tool"
main_has '.build_plugins | any(.name == "org.jetbrains.kotlin.jvm" and .version == "2.5.0")' "build plugin"
main_has '.build_settings | any(.name == "compileSdk" and .value == "36")' "compileSdk"
main_has '.build_settings | any(.name == "distributionUrl" and .value == "9.9.4")' "distributionUrl"
main_has '.platform_targets | any(.name == "minSdk" and .value == "24")' "minSdk"
main_has '.platform_targets | any(.name == "requires-python" and .value == ">=3.11")' "requires-python"
main_out="$(cat "$io/main.out")"
t_assert_not_contains "$main_out" near-miss "near-miss manifest read"
t_assert_not_contains "$main_out" commented "commented declaration listed"

# ---- Unreadable manifests
# One unreadable entry per given field, none of another shape, no fact of that manifest, and other facts stay.
cat >"$io/bad.jq" <<'JQ'
{D: "dependencies", F: "frameworks", M: "modules", B: "build_plugins", S: "build_settings", P: "platform_targets"} as $key
| [to_entries[] | .key as $k | .value[] | select(.state == "unreadable") | {k: $k, e: .}] as $bad
| ([$bad[].k] | sort) == ([$f[] | $key[.]] | sort)
  and all($bad[].e; keys_unsorted == ["name", "path", "state"] and .path == $p and .name == $n)
  and ([.[][] | select(.state == "fact" and .path == $p)] | length == 0)
  and (.dependencies | any(.state == "fact" and .path != $p))
JQ

# bad_case <manifest path> <field letters as a JSON array>: runs on $copy, whose manifest is already spoiled.
bad_case() {
  local path="$1" fields="$2"
  run_census "$entry" census --tree "$copy"
  t_assert_eq 1 "$RC" "exit with unreadable $path"
  t_assert_eq "$keys" "$(jq -r 'keys_unsorted|join(",")' "$io/out")" "keys with unreadable $path"
  t_assert_exit 0 jq -e --arg p "$path" --arg n "${path##*/}" --argjson f "$fields" -f "$io/bad.jq" "$io/out"
  t_assert_eq "harness-direction: census: unreadable manifest: $path" "$ERR" "stderr with unreadable $path"
}

# spoil <manifest path> <fields> <content>: a fresh copy with the manifest replaced by the content.
spoil() {
  fresh_copy
  printf '%s' "$3" >"$copy/$1"
  bad_case "$1" "$2"
}

spoil packages/ui/package.json '["D","F","M","P"]' '{'
spoiled_copy="$copy"
spoil service/pyproject.toml '["D","F","B","S","P"]' '[project'
spoil gradle/libs.versions.toml '["D","F","B"]' '[versions'
spoil java/web/pom.xml '["D","F","M","B","S"]' '<!DOCTYPE project><project/>'
spoil app/build.gradle.kts '["D","F","M","B","S","P"]' 'android {'
spoil crates/cli/Cargo.toml '["D","M","S"]' '[package'
spoil goapp/go.mod '["D","M","S"]' 'require ('
spoil settings.gradle.kts '["M","B"]' 'include(":app'
spoil gradle/wrapper/gradle-wrapper.properties '["S"]' 'distributionBase=GRADLE_USER_HOME'
spoil ruby/Gemfile '["D","F","P"]' 'gem "rails'
spoil ios/Podfile '["D","P"]' 'end'
spoil swift/Package.swift '["D","M","S","P"]' 'let package = Package('
spoil docker/Dockerfile '["S","P"]' 'FROM'

# Bytes that are not UTF-8.
fresh_copy
printf '\377\376' >>"$copy/ruby/Gemfile"
bad_case ruby/Gemfile '["D","F","P"]'

# A tracked file that is gone from the working tree.
fresh_copy
mv "$copy/golib/go.mod" "$copy/golib/go.mod.gone"
bad_case golib/go.mod '["D","M","S"]'

# One byte over the size limit.
fresh_copy
head -c 1048577 /dev/zero | LC_ALL=C tr '\000' '#' >"$copy/service/requirements.txt"
bad_case service/requirements.txt '["D","F"]'

# A tab in the indentation of one line.
fresh_copy
tab="$(printf '\t')"
sed "s/^  sdk:/${tab}sdk:/" "$repo/mobile/ui/pubspec.yaml" >"$copy/mobile/ui/pubspec.yaml"
t_assert_exit 1 cmp -s "$repo/mobile/ui/pubspec.yaml" "$copy/mobile/ui/pubspec.yaml"
bad_case mobile/ui/pubspec.yaml '["D","F","M","P"]'

# ---- Controls: the size limit itself, and a computed gem name
fresh_copy
head -c 1048576 /dev/zero | LC_ALL=C tr '\000' '#' >"$copy/service/requirements.txt"
run_census "$entry" census --tree "$copy"
t_assert_eq 0 "$RC" "exit at the size limit"
t_assert_eq "" "$ERR" "stderr at the size limit"

fresh_copy
printf 'gem helper_name\n' >"$copy/ruby/Gemfile"
run_census "$entry" census --tree "$copy"
t_assert_eq 0 "$RC" "exit with a computed gem name"
t_assert_exit 0 jq -e '.dependencies | any(.path == "ruby/Gemfile" and .name == "helper_name" and .state == "fact")' \
  "$io/out"

# ---- Valid forms: every one is read
fresh_copy
mkdir "$copy/forms"
cat >"$copy/forms/Gemfile" <<'EOF'
=begin
it's a note with end
=end
flag = if ENV["X"]
  "a"
end
until flag
end
names = %w[end if it's]
def helper = "x"
note = 'it\'s'
puts note.gsub(/"/, "")
text = <<~TXT
  don't end
TXT
gem(
  "multi",
  "~> 1.0"
)
group :extra do
  if flag
  end
  gem "grouped"
end
gem "after"
EOF
cat >"$copy/forms/Podfile" <<'EOF'
post_install do |installer|
  x = if installer
    1
  end
  y = "a".gsub(/'/, '')
end
pod 'Kept'
EOF
cat >"$copy/forms/build.gradle" <<'EOF'
def pattern = /["{(]/
def url = "${file("//x")}"
def quoted = "\"("
def block = """a \""" ("""
dependencies {
    implementation "com.example:kept:1.0"
}
EOF
cat >"$copy/forms/build.gradle.kts" <<'EOF'
val a = """"q""""
val b = '{'
val `it's` = 1
/* a /* b */ it's */
EOF
cat >"$copy/forms/Package.swift" <<'EOF'
// swift-tools-version: 6.0
/* outer /* inner */ it's ( */
let note = #"a "{" b"#
let package = Package(
    name: "F",
    dependencies: [.package(name: "N", url: "https://host.example.invalid/acme/named/", from: "2.0.0")]
)
EOF
cat >"$copy/forms/Dockerfile" <<'DOCKERFILE'
FROM scratch
RUN <<EOF
FROM
EOF
DOCKERFILE
printf 'module example.invalid/forms\r\nrequire(\r\n\texample.invalid/x v1.0.0\r\n)\r\n' >"$copy/forms/go.mod"
cat >"$copy/forms/pubspec.yaml" <<'EOF'
name: forms_pkg
description: |
  It's "open
dependencies:
  kept: ^1.0.0 # it's
  quoted: 'a''b'
EOF
printf 'requests >= 2.0\n' >"$copy/forms/requirements.txt"
cat >"$copy/forms/pyproject.toml" <<'EOF'
[tool.poetry.dependencies]
multi = [{version = "1.0", python = "<3.12"}, {version = "2.0", python = ">=3.12"}]
EOF
cat >"$copy/forms/gradle-wrapper.properties" <<'EOF'
distributionUrl = https\://host.example.invalid/gradle-9.9.4-all.zip?x=1
EOF
git -C "$copy" add forms
run_census "$entry" census --tree "$copy"
t_assert_eq 0 "$RC" "exit with the valid forms"
t_assert_eq "" "$ERR" "stderr with the valid forms"
t_assert_exit 0 jq -e '[.[][] | .state] | all(. == "fact")' "$io/out"
cp "$io/out" "$io/forms.out"

# forms_deps <path> <[name, version, scope] rows in output order>
forms_deps() {
  local got
  got="$(jq -c --arg p "$1" '[.dependencies[] | select(.path == $p) | [.name, .version, .scope]]' "$io/forms.out")"
  t_assert_eq "$2" "$got" "dependencies of $1"
}
forms_deps forms/Gemfile '[["after",null,"default"],["grouped",null,"extra"],["multi","~> 1.0","default"]]'
forms_deps forms/Podfile '[["Kept",null,"default"]]'
forms_deps forms/build.gradle '[["com.example:kept","1.0","implementation"]]'
forms_deps forms/Package.swift '[["named","2.0.0","package"]]'
forms_deps forms/go.mod '[["example.invalid/x","v1.0.0","require"]]'
forms_deps forms/requirements.txt '[["requests",">= 2.0","requirements"]]'
forms_deps forms/pyproject.toml '[["multi",null,"tool.poetry.dependencies"]]'
t_assert_exit 0 jq -e '.dependencies | any(.path == "forms/pubspec.yaml" and .name == "kept" and .version == "^1.0.0")' \
  "$io/forms.out"
t_assert_exit 0 jq -e '.build_settings | any(.path == "forms/Dockerfile" and .name == "FROM" and .value == "scratch")' \
  "$io/forms.out"
t_assert_exit 0 jq -e '.build_settings | any(.path == "forms/gradle-wrapper.properties"
  and .name == "distributionUrl" and .value == "9.9.4")' "$io/forms.out"

# ---- Secret paths: index entries only; nothing of these names is written to disk
fresh_copy
secret_copy="$copy"
marker="${$}${RANDOM}${RANDOM}"
blob="$(printf '{"dependencies": {"marker-%s": "1.0.0"}}\n' "$marker" |
  git -C "$secret_copy" hash-object -w --stdin)"
secret_paths=(
  secrets/package.json .env.d/build.gradle .keys/go.mod id_rsa_dir/pom.xml .config/gh/package.json
)
for p in "${secret_paths[@]}"; do
  git -C "$secret_copy" update-index --add --cacheinfo "100644,$blob,$p"
done
listed=$'\n'"$(git -C "$secret_copy" ls-files 2>/dev/null)"$'\n'
for p in "${secret_paths[@]}"; do
  t_assert_contains "$listed" $'\n'"$p"$'\n' "planted path not in the index"
done
run_census "$entry" census --tree "$secret_copy"
t_assert_eq 0 "$RC" "exit with secret paths"
t_assert_exit 0 cmp "$io/out" "$expected"
for needle in "${secret_paths[@]}" "$marker"; do
  t_assert_not_contains "$OUT" "$needle" "secret text on stdout"
  t_assert_not_contains "$ERR" "$needle" "secret text on stderr"
done

# ---- Containment: a tracked manifest whose directory became a symlink, inside and outside the tree
# contain <target directory>: runs on $copy, which holds no linked/ directory yet.
contain() {
  local target="$1"
  mkdir "$copy/linked"
  printf '{"dependencies": {"harmless": "1.0.0"}}\n' >"$copy/linked/package.json"
  git -C "$copy" add linked/package.json
  mv "$copy/linked" "$copy/linked.moved"
  mkdir -p "$target"
  printf '{"dependencies": {"marker-%s": "1.0.0"}}\n' "$marker" >"$target/package.json"
  ln -s "$target" "$copy/linked"
  bad_case linked/package.json '["D","F","M","P"]'
  t_assert_not_contains "$OUT" "$marker" "linked content on stdout"
  t_assert_not_contains "$ERR" "$marker" "linked content on stderr"
}
fresh_copy
contain "$copy/linked-target"
fresh_copy
outside="$(t_tmpdir)"
outside="$(cd "$outside" && pwd -P)"
contain "$outside"
contain_copy="$copy"

# ---- Credentials: userinfo and query strings never reach a stream
fresh_copy
cred_copy="$copy"
mkdir -p "$copy/cred/gradle"
# cred <path>: writes stdin to the copy with the marker put in.
cred() {
  sed "s/__M__/$marker/g" >"$cred_copy/$1"
}
cred cred/requirements.txt <<'EOF'
https://user:__M__@host.example.invalid/pkg/a.tar.gz?token=__M__
EOF
cred cred/package.json <<'EOF'
{"dependencies": {"repo": "git+https://user:__M__@host.example.invalid/repo.git?token=__M__",
  "apos": "https://user:pa'__M__@host.example.invalid/a.tgz?token=x'__M__"}}
EOF
cred cred/Package.swift <<'EOF'
// swift-tools-version: 6.0
let package = Package(name: "C", dependencies: [.package(url: "https://user:__M__@host.example.invalid/acme/kit.git?token=__M__", from: "1.0.0")])
EOF
cred cred/build.gradle <<'EOF'
dependencies {
implementation "https://user:__M__@host.example.invalid/a.jar?token=__M__"
}
EOF
cred cred/gradle/libs.versions.toml <<'EOF'
[libraries]
leak = "https://user:__M__@host.example.invalid/b.jar?token=__M__"
EOF
cred cred/gradle-wrapper.properties <<'EOF'
distributionUrl=https\://user\:__M__@host.example.invalid/gradle-9.9.4-bin.zip?token=__M__
EOF
t_assert_contains "$(cat "$cred_copy/cred/package.json")" "$marker" "marker not planted"
git -C "$cred_copy" add cred
run_census "$entry" census --tree "$cred_copy"
t_assert_eq 0 "$RC" "exit with credentials"
t_assert_not_contains "$OUT" "$marker" "credential on stdout"
t_assert_not_contains "$ERR" "$marker" "credential on stderr"
t_assert_contains "$OUT" host.example.invalid "host removed with the credential"
# cred_has <jq filter> <message>
cred_has() {
  local rc=0
  jq -e "$1" "$io/out" >/dev/null 2>&1 || rc=$?
  t_assert_eq 0 "$rc" "$2"
}
cred_has '[.dependencies[] | select(.path == "cred/requirements.txt")]
  | length == 1 and (.[0].name | contains("host.example.invalid"))' "requirements URL"
cred_has '[.dependencies[] | select(.path == "cred/package.json") | .name] == ["apos", "repo"]' "npm URL versions"
cred_has '.dependencies | any(.path == "cred/Package.swift" and .name == "kit" and .version == "1.0.0")' \
  "Swift package URL"
cred_has '.dependencies | any(.path == "cred/build.gradle" and .name == "https://host.example.invalid/a.jar"
  and .version == null)' "Gradle coordinate URL"
cred_has '.dependencies | any(.path == "cred/gradle/libs.versions.toml"
  and .name == "https://host.example.invalid/b.jar" and .version == null)' "catalog URL"
cred_has '.build_settings | any(.path == "cred/gradle-wrapper.properties" and .name == "distributionUrl"
  and .value == "9.9.4")' "wrapper URL"

# ---- Mutant controls on a scratch copy of the plugin
plug="$w/plug"
mkdir -p "$plug/bin" "$plug/lib"
cp -p "$entry" "$plug/bin/"
for f in "$root"/plugins/harness/lib/*.sh; do
  cp -p "$f" "$plug/lib/"
done
mutant="$plug/lib/direction-census.sh"

# mutate <sed expression> <tree>: writes the faulty module, shows that it differs, and runs it on the tree.
mutate() {
  sed "$1" "$module" >"$mutant"
  t_assert_exit 1 cmp -s "$module" "$mutant"
  run_census "$plug/bin/harness-direction" census --tree "$2"
}

# Fault A: no secret filter.
mutate 's/secret_path(prefix + path)/False/' "$secret_copy"
t_assert_contains "$OUT" secrets/package.json "mutant without the secret filter"

# Fault B: no containment check.
mutate 's/if os\.path\.realpath(full) != os\.path\.join(real_root, path):/if False:/' "$contain_copy"
t_assert_contains "$OUT" "$marker" "mutant without the containment check"

# Fault C: an unreadable manifest no longer changes the exit code.
mutate 's/sys\.exit(1 if failed else 0)/sys.exit(0)/' "$spoiled_copy"
t_assert_eq 0 "$RC" "mutant with exit 0"
t_assert_exit 0 jq -e '.dependencies | any(.state == "unreadable")' "$io/out"

# Fault D: no credential removal in the last step.
mutate 's/return short(scrub(text))/return short(text)/' "$cred_copy"
t_assert_contains "$OUT" "$marker" "mutant without credential removal"

# Fault E: the cross-file step fails for every manifest.
fresh_copy
mutate 's/resolve_manifest(item)$/raise ValueError("planted")/' "$copy"
t_assert_eq 1 "$RC" "exit when the cross-file step fails"
t_assert_eq "$keys" "$(jq -r 'keys_unsorted|join(",")' "$io/out")" "keys when the cross-file step fails"
t_assert_exit 0 jq -e '.modules | any(.state == "unreadable" and .path == "package.json")' "$io/out"
t_assert_exit 0 jq -e '[.dependencies[] | select(.state == "fact" and .path == "package.json")] | length == 0' \
  "$io/out"

# ---- No stub was called in any run; the control shows that the planted gradlew records
t_assert_exit 0 test -f "$KIT_CALLS"
t_assert_exit 1 test -s "$KIT_CALLS"
rc=0
(cd "$repo" && ./gradlew) </dev/null >/dev/null 2>&1 || rc=$?
t_assert_eq 99 "$rc" "gradlew stub exit"
t_assert_contains "$(cat "$KIT_CALLS")" gradlew "gradlew call record"

t_summary
