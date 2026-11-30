#!/usr/bin/env bash
set -euo pipefail
# mapfile and date -d are only mentioned in this comment
a=()
printf '%s\n' ${a[@]+"${a[@]}"}
stat -f %m "$0" || true
sed 's/a/b/' "$0" >/dev/null
printf 'a\0b\0' | xargs -0 printf '%s,'
grep -E 'a+' "$0" >/dev/null
v=Abc; echo "$v" | tr '[:upper:]' '[:lower:]'
h_timeout 5 true
command -v timeout >/dev/null || true
