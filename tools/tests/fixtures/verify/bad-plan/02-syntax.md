# 02 - broken gate (does not parse)

## Quality gate
```bash
set -euo pipefail
if true; then
  echo "no fi"
```
