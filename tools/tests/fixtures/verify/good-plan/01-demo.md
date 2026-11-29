# 01 - demo (clean gate)

## Quality gate
```bash
set -euo pipefail
P=plugins/demo
if [ ! -f CLAUDE.md ] || { [ ! -d .agents ] && [ ! -d plugins/demo ]; }; then echo "wrong root"; exit 1; fi
if ! a_cmd && ! b_cmd; then echo x; exit 1; fi
if command -v shellcheck >/dev/null; then shellcheck $P/x.sh; else echo "DEFERRED (tool-absent:shellcheck): shellcheck $P/x.sh"; fi
echo "DEFERRED (owner-consent): bash $P/boot.sh   # starts an emulator"
out=$(cmd_one || true)
grep -q -- 'x' "$P/file" || { echo "missing x"; exit 1; }
echo "text with && and || echo and | grep -q inside quotes"
if [ -n "$out" ]; then echo "has output"; exit 1; fi
for f in a b; do
  grep -q -- "$f" "$P/file"
done
while IFS= read -r l; do
  [ -n "$l" ]
done <<'DOC'
a && b
! not a statement
DOC
if ! grep -q 'k' "$P/file" \
   && [ -d "$P" ]; then
  echo "multi-line condition"; exit 1
fi
case "$out" in
  ok) ;;
  *) echo "bad"; exit 1;;
esac
if [[ -n "$out" && -n "$P" ]]; then echo both; fi
```
