#!/usr/bin/env bash
# Validate the marketplace and both plugins: shell syntax, JSON, component paths, claude plugin validate.
# Usage: tools/check-plugins.sh [--smoke] [--strict]
#   --strict  append --strict to every `claude plugin validate` call (use once every component exists)
#   --smoke   also run the live doctor command through claude (a model call; owner or live-budget runs only)
set -euo pipefail

smoke=0
strict=""
for arg in "$@"; do
  case "$arg" in
    --smoke) smoke=1 ;;
    --strict) strict="--strict" ;;
    *) echo "usage: tools/check-plugins.sh [--smoke] [--strict]" >&2; exit 2 ;;
  esac
done

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
cd "$root"

fail() {
  echo "FAIL $1: $2" >&2
  exit 1
}

# Print the existing directories among the given patterns' expansions, one per line.
existing_dirs() {
  local d
  for d in "$@"; do
    if [ -d "$d" ]; then
      printf '%s\n' "$d"
    fi
  done
}

# V1: bash -n over every shell file in the directories that exist.
dirs=()
while IFS= read -r d; do
  dirs+=("$d")
done < <(existing_dirs plugins/*/bin plugins/*/lib plugins/*/drivers/* tools tools/tests tools/e2e)

v1_count=0
for d in ${dirs[@]+"${dirs[@]}"}; do
  case "$d" in
    plugins/*/drivers/*)
      if [ -f "$d/driver" ]; then
        bash -n "$d/driver" || fail V1 "$d/driver"
        v1_count=$((v1_count + 1))
      fi
      ;;
    tools|tools/tests|tools/e2e)
      while IFS= read -r -d '' f; do
        bash -n "$f" || fail V1 "$f"
        v1_count=$((v1_count + 1))
      done < <(find "$d" -maxdepth 1 -type f -name '*.sh' -print0)
      ;;
    *)
      while IFS= read -r -d '' f; do
        bash -n "$f" || fail V1 "$f"
        v1_count=$((v1_count + 1))
      done < <(find "$d" -maxdepth 1 -type f -print0)
      ;;
  esac
done
echo "PASS V1: bash -n over $v1_count file(s)"

# V2: every JSON file parses.
v2_count=0
jdirs=()
while IFS= read -r d; do
  jdirs+=("$d")
done < <(existing_dirs plugins .claude-plugin)
for d in ${jdirs[@]+"${jdirs[@]}"}; do
  while IFS= read -r -d '' f; do
    jq empty "$f" || fail V2 "$f"
    v2_count=$((v2_count + 1))
  done < <(find "$d" -type f -name '*.json' -print0)
done
echo "PASS V2: jq empty over $v2_count file(s)"

# Component paths: every ${CLAUDE_PLUGIN_ROOT}/<path> token must exist under its plugin.
cp_count=0
for plugin in plugins/*/; do
  [ -d "$plugin" ] || continue
  plugin="${plugin%/}"
  srcs=()
  if [ -f "$plugin/hooks/hooks.json" ]; then
    srcs+=("$plugin/hooks/hooks.json")
  fi
  for sub in commands agents; do
    if [ -d "$plugin/$sub" ]; then
      while IFS= read -r -d '' f; do
        srcs+=("$f")
      done < <(find "$plugin/$sub" -type f -name '*.md' -print0)
    fi
  done
  for src in ${srcs[@]+"${srcs[@]}"}; do
    while IFS= read -r token; do
      [ -n "$token" ] || continue
      rel="${token#\$\{CLAUDE_PLUGIN_ROOT\}/}"
      case "$rel" in
        *'<' | *'*')
          # Placeholder reference (<name> or *): at least one path must match the prefix.
          prefix="${rel%?}"
          if ! compgen -G "$plugin/$prefix*" >/dev/null; then
            fail COMPONENT-PATH "$src references \${CLAUDE_PLUGIN_ROOT}/$prefix<...> but no path matches that prefix"
          fi
          ;;
        *)
          rel="${rel%%[.,:;]}"
          if [ ! -e "$plugin/$rel" ]; then
            fail COMPONENT-PATH "$src references missing \${CLAUDE_PLUGIN_ROOT}/$rel"
          fi
          ;;
      esac
      cp_count=$((cp_count + 1))
    done < <(grep -oE '\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9_./-]+[<*]?' "$src" || true)
  done
done
echo "PASS COMPONENT-PATH: $cp_count reference(s) resolved"

# V3: claude plugin validate.
if command -v claude >/dev/null 2>&1; then
  for plugin in plugins/*/; do
    [ -d "$plugin" ] || continue
    plugin="${plugin%/}"
    # shellcheck disable=SC2086
    claude plugin validate "$plugin" $strict || fail V3 "claude plugin validate $plugin $strict"
  done
  # shellcheck disable=SC2086
  claude plugin validate . $strict || fail V3 "claude plugin validate . $strict"
  echo "PASS V3: claude plugin validate${strict:+ $strict}"
else
  echo "DEFERRED (tool-absent:claude): claude plugin validate . ${strict}"
fi

# V9: live smoke (model call), only with --smoke.
if [ "$smoke" -eq 1 ]; then
  smoke_cmd='claude --plugin-dir plugins/harness -p "/harness:doctor --json" --output-format stream-json --verbose'
  if command -v claude >/dev/null 2>&1 && claude auth status >/dev/null 2>&1; then
    claude --plugin-dir plugins/harness -p "/harness:doctor --json" --output-format stream-json --verbose || fail V9 "$smoke_cmd"
    echo "PASS V9: doctor smoke"
  else
    echo "DEFERRED (login:claude): $smoke_cmd"
  fi
fi
