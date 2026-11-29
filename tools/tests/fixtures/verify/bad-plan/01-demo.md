# 01 - demo (one seeded violation per GAT code)

## Quality gate
```bash
set -euo pipefail
P=plugins/demo
! grep -q 'x' "$P/file"
[ -d "$P" ] && [ -f "$P/file" ]
cat "$P/file" | grep -q 'needle'
cmd_one || echo "ignored failure"
RUN_GRADLE=1
if [ "${RUN_SLOW:-0}" = 1 ]; then echo slow; fi
echo "DEFERRED (tool-absent:shellcheck): shellcheck $P/x.sh"
echo "DEFERRED: shellcheck $P/x.sh"
```
