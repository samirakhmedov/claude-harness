#!/usr/bin/env bash
set -euo pipefail
date -d "@0" +%s
stat -c %Y "$0"
sed -i 's/a/b/' "$0"
readlink -f "$0"
grep -P 'a+' "$0"
printf 'a\n' | xargs -r echo
printf '%s' "x" | base64 -w0
flock -n 9
gsed 's/a/b/' "$0"
timeout 5 true
gtimeout 5 true
