#!/usr/bin/env bash
# flow-bundle.sh TASK_ID SANDBOX_NAME [--project-root DIR]
#
# One script that copies all context of a task into a single directory and creates every
# file the agent sandbox needs, so that the owner can run one `import` and continue the flow
# (flow-research, flow-spec, flow-build, flow-release) inside the sandbox.
#
# Run it owner-side after `flow-init` is done. It needs no root, runs no sudo, installs
# nothing and makes no network request. It never touches agent-sandbox.sh.
#
# Output: <project root>/bundles/<TASK_ID>/ (a plain, non-hidden directory), containing
#   .agents/                       canon: commands, docs, bin (helper scripts such as serial-run.sh)
#   .claude/commands, .claude/docs real copies of .agents/commands and .agents/docs
#                                  (`import` deletes symlinks, so symlinks cannot be shipped)
#   .claude/agents, settings.json  subagents and permission denies
#   .tasks/<TASK_ID>/              the task directory with the empty stage directories created
#   CLAUDE.md                      sandbox-flavoured project rules (template sandbox-claude.md)
#   BUNDLE-MANIFEST.txt            sha256 of every file
#
# Exit codes: 0 bundle written, 1 refused (message printed), 2 usage error.
set -euo pipefail

die() { echo "flow-bundle: $*" >&2; exit 1; }
usage() { echo "usage: flow-bundle.sh TASK_ID SANDBOX_NAME [--project-root DIR]" >&2; exit 2; }

[ $# -ge 2 ] || usage
TASK_ID=$1; NAME=$2; shift 2
PROJECT_ROOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --project-root) [ $# -ge 2 ] || usage; PROJECT_ROOT=$2; shift 2 ;;
    *) usage ;;
  esac
done

[[ "$TASK_ID" =~ ^[A-Za-z]+-[0-9]{3,}-[a-z0-9-]+$ ]] || die "bad TASK_ID=$TASK_ID (expected <PREFIX>-<NNN>-<en-slug>)"
[[ "$NAME" =~ ^[a-z][a-z0-9-]{0,19}$ ]] || die "bad sandbox name=$NAME (expected ^[a-z][a-z0-9-]{0,19}\$)"

if [ -z "$PROJECT_ROOT" ]; then
  PROJECT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
else
  PROJECT_ROOT=$(cd "$PROJECT_ROOT" && pwd -P)
fi
[ -d "$PROJECT_ROOT/.claude" ] && [ -d "$PROJECT_ROOT/.agents" ] || die "$PROJECT_ROOT has no .claude/ and .agents/"

TASK_DIR="$PROJECT_ROOT/.tasks/$TASK_ID"
OUT_ROOT="$PROJECT_ROOT/bundles"
FINAL="$OUT_ROOT/$TASK_ID"
TEMPLATE="$PROJECT_ROOT/.agents/docs/flow/templates/sandbox-claude.md"

case "$FINAL/" in
  */.*) die "bundle path contains a hidden component ($FINAL); import refuses those. Use a project root without one." ;;
  */Library/*) die "bundle path is inside Library ($FINAL); import refuses it." ;;
esac

# --- preconditions: flow-init must be complete ------------------------------------------------
for f in task.md state.json research/00-scope.md research/needs.md harness/profile.proposed handoff/init.md; do
  [ -s "$TASK_DIR/$f" ] || die "missing or empty $TASK_DIR/$f (finish flow-init first)"
done
[ -s "$TEMPLATE" ] || die "missing template $TEMPLATE"
[ ! -e "$FINAL" ] && [ ! -L "$FINAL" ] || die "$FINAL exists; remove it after checking, or move it aside"

TASK_DIR="$TASK_DIR" python3 -I -c '
import json, os, sys
s = json.load(open(os.path.join(os.environ["TASK_DIR"], "state.json")))
st = s.get("phases", {}).get("flow_init", {}).get("status")
sys.exit(0 if st == "done" else "phases.flow_init.status is %r, expected done" % st)
' || die "flow-init is not done for $TASK_ID"

# --- profile pre-check with the real parser (optional, exit 3 means it cannot run here) -------
CHECK="$PROJECT_ROOT/resources/user-agent/tests/profile-check.sh"
if [ -x "$CHECK" ]; then
  rc=0
  "$CHECK" "$TASK_DIR/harness/profile.proposed" || rc=$?
  case "$rc" in
    0) ;;
    3) echo "flow-bundle: DEFERRED profile check (parser needs macOS): $CHECK $TASK_DIR/harness/profile.proposed" >&2 ;;
    *) die "profile.proposed rejected by the parser" ;;
  esac
else
  echo "flow-bundle: DEFERRED profile check (no $CHECK)" >&2
fi

# --- stage in a temporary directory; publish with one atomic mv --------------------------------
mkdir -p "$OUT_ROOT"
STAGE=$(mktemp -d "$OUT_ROOT/.stage-$TASK_ID.XXXXXX")
trap 'rc=$?; [ $rc -eq 0 ] || echo "flow-bundle: failed; the incomplete stage directory $STAGE is left for you to inspect and delete" >&2' EXIT

SECRET_EXCLUDES=(
  --exclude='.env*' --exclude='secrets' --exclude='*.pem' --exclude='*.key' --exclude='*.jks'
  --exclude='*.p12' --exclude='.keys' --exclude='id_rsa*' --exclude='id_ed25519*'
  --exclude='id_ecdsa*' --exclude='id_dsa*' --exclude='.ssh' --exclude='.aws' --exclude='.kube'
  --exclude='.gnupg' --exclude='.config/gh' --exclude='.netrc' --exclude='.git' --exclude='.DS_Store'
)

# copy_tree SRC DST [extra tar options...]: copies SRC contents into DST; symlinks are checked later.
copy_tree() {
  local src=$1 dst=$2; shift 2
  [ -d "$src" ] && [ ! -L "$src" ] || die "$src is not a real directory"
  mkdir -p "$dst"
  tar -C "$src" "${SECRET_EXCLUDES[@]}" ${1+"$@"} -cf - . | tar -C "$dst" -xf -
}

copy_tree "$PROJECT_ROOT/.agents"          "$STAGE/.agents"
copy_tree "$PROJECT_ROOT/.agents/commands" "$STAGE/.claude/commands"
copy_tree "$PROJECT_ROOT/.agents/docs"     "$STAGE/.claude/docs"
copy_tree "$PROJECT_ROOT/.claude/agents"   "$STAGE/.claude/agents"
if [ -f "$PROJECT_ROOT/.claude/settings.json" ] && [ ! -L "$PROJECT_ROOT/.claude/settings.json" ]; then
  cp "$PROJECT_ROOT/.claude/settings.json" "$STAGE/.claude/settings.json"
fi
copy_tree "$TASK_DIR" "$STAGE/.tasks/$TASK_ID" --exclude='execution/snapshots' --exclude='research/raw'

# Every stage directory the later stages write to exists up front.
for d in research specs plan critique handoff harness verification release; do
  mkdir -p "$STAGE/.tasks/$TASK_ID/$d"
done

# Sandbox-flavoured CLAUDE.md from the template (TASK_ID and NAME are regex-validated above).
tpl=$(cat "$TEMPLATE")
tpl=${tpl//@TASK_ID@/$TASK_ID}
tpl=${tpl//@NAME@/$NAME}
printf '%s\n' "$tpl" > "$STAGE/CLAUDE.md"

# --- safety checks on the staged tree ----------------------------------------------------------
if [ -n "$(find "$STAGE" -type l -print -quit)" ]; then
  find "$STAGE" -type l -print >&2
  die "symlinks in the bundle (import would delete them)"
fi
hit=$(find "$STAGE" \( -name '.env*' -o -name '*.pem' -o -name '*.key' -o -name '*.jks' -o -name '*.p12' \
  -o -name 'id_rsa*' -o -name 'id_ed25519*' -o -name '.netrc' -o -name secrets -o -name .keys \) -print -quit)
[ -z "$hit" ] || die "secret-looking file in the bundle: $hit"
leak=$(grep -rIlE -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'ghp_[A-Za-z0-9]{20,}' -e 'sk-ant-[A-Za-z0-9_-]{20,}' \
  -e 'AKIA[0-9A-Z]{16}' "$STAGE" 2>/dev/null | head -1 || true)
[ -z "$leak" ] || die "token or key pattern found in ${leak#"$STAGE"/}; remove it from the task and retry"

LIMIT_KB=$(grep -m1 '^IMPORT_MAX_KB=' "$PROJECT_ROOT/resources/user-agent/agent-sandbox.sh" 2>/dev/null | cut -d= -f2 || true)
[[ "${LIMIT_KB:-}" =~ ^[0-9]+$ ]] || LIMIT_KB=1048576
SIZE_KB=$(du -sk "$STAGE" | awk '{print $1}')
[ "$SIZE_KB" -le "$LIMIT_KB" ] || die "bundle is ${SIZE_KB} KB, over the import limit of ${LIMIT_KB} KB"

# --- manifest ----------------------------------------------------------------------------------
if command -v sha256sum >/dev/null 2>&1; then SHA=(sha256sum); else SHA=(shasum -a 256); fi
{
  echo "# flow-bundle manifest"
  echo "task: $TASK_ID"
  echo "sandbox: $NAME"
  echo "created: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "profile.proposed: $("${SHA[@]}" "$TASK_DIR/harness/profile.proposed" | awk '{print $1}')"
  echo "# sha256  path"
  (cd "$STAGE" && find . -type f ! -name BUNDLE-MANIFEST.txt -print0 | LC_ALL=C sort -z | xargs -0 "${SHA[@]}")
} > "$STAGE/BUNDLE-MANIFEST.txt"
FILES=$(find "$STAGE" -type f | wc -l | tr -d ' ')

mv "$STAGE" "$FINAL"
trap - EXIT

cat <<EOF
Bundle ready: $FINAL  (${SIZE_KB} KB, ${FILES} files, import limit ${LIMIT_KB} KB)

Owner steps, on the host, in order. The flow never runs sudo or agent-sandbox.sh itself.
  1. sudo ./agent-sandbox.sh create $NAME --profile $TASK_DIR/harness/profile.proposed
     (type the sandbox name at the consent prompt; skip when the sandbox already exists)
  2. sudo ./agent-sandbox.sh audit  $NAME
  3. sudo ./agent-sandbox.sh import $NAME $FINAL
  4. sudo ./agent-sandbox.sh lock   $NAME
  5. sudo ./agent-sandbox.sh run    $NAME
     (starts Claude in ~/workspace/import-$TASK_ID, the import holding .claude/agents; --dir chooses
     another; bypass mode only while pf, the anchor and the proxy are active)
  6. in Claude, as a slash command:  /flow-research $TASK_ID
     owner-side edits made later:   sudo ./agent-sandbox.sh refresh $NAME <project root> <PATH>...
  7. after the last stage:  sudo ./agent-sandbox.sh export $NAME
Hosts the sandbox turns out to need later: sudo ./agent-sandbox.sh allow $NAME <host>
EOF
