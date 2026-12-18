#!/usr/bin/env bash
set -euo pipefail
# Retro replay runner: replays exactly 5 task ids in a scratch project under two arms (old settings and
# new settings) and writes one results file in the format plugins/harness/lib/retro-accept.sh reads.
# It never runs retro_accept itself; the owner feeds the results file to the accept step.
# Usage: TASK_DIR=<task dir> bash tools/e2e/retro-replay.sh --proposal <id> --old-settings <file>
#          --new-settings <file> --set-dir <dir> [--out <dir>] <id1> <id2> <id3> <id4> <id5>
# Options (every option takes a value; `--` ends the options):
#   --proposal <id>       lowercase proposal id (letters, digits, hyphen; starts with a letter); names the results file
#   --old-settings <file> settings of the old arm, copied to the scratch project as .claude/settings.json
#   --new-settings <file> settings of the new arm, copied the same way
#   --set-dir <dir>       directory holding one brief <id>.md per task id
#   --out <dir>           results directory (default: $TASK_DIR/execution/replay/results)
# The 5 task ids are positional and come last; they must be distinct.
# Exit codes: 0 done and results written; 1 refused by a precondition or the run failed (nothing written);
# 2 usage error. Every refusal happens before any request is made and before anything is written.
# Preconditions, first failure wins:
#   1. option parsing (2)
#   2. proposal id pattern (2)
#   3. exactly 5 task ids, pattern-valid and pairwise distinct (2)
#   4. a secret path in --old-settings, --new-settings, --set-dir or --out is refused unread (2)
#   5. both settings files and every <set-dir>/<id>.md exist (2)
#   6. TASK_DIR is an existing directory (2)
#   7. tools claude, jq, python3 and git are on PATH, else a DEFERRED line (1)
#   8. $TASK_DIR/execution/live-budget.json exists, else BUD-MISSING (1)
#   9. $TASK_DIR/research/answers.md has a LIVE-CLAUDE-CALLS line with p46=<n>, n > 0 (1)
#  10. <out>/<proposal>.json does not exist yet; a replay is never repeated automatically (1)
# Request shape: one `claude -p` call per task and arm, preceded by one budget-take with the p46 key.

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
WT="$(cd "$here/../.." && pwd -P)"
P="$WT/plugins/harness"
# shellcheck source=plugins/harness/lib/retro-common.sh
# shellcheck disable=SC1091
. "$P/lib/retro-common.sh"
LC_ALL=C

USAGE="usage: TASK_DIR=<task dir> bash tools/e2e/retro-replay.sh --proposal <id> --old-settings <file> --new-settings <file> --set-dir <dir> [--out <dir>] <id1> <id2> <id3> <id4> <id5>"
usage() {
  echo "$USAGE" >&2
  exit 2
}
die2() {
  echo "retro-replay: $*" >&2
  exit 2
}
die1() {
  echo "retro-replay: $*" >&2
  exit 1
}

PROPOSAL=""
OLD_SETTINGS=""
NEW_SETTINGS=""
SET_DIR=""
OUT=""
IDS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --proposal | --old-settings | --new-settings | --set-dir | --out)
      [ $# -ge 2 ] || usage
      case "$1" in
        --proposal) PROPOSAL="$2" ;;
        --old-settings) OLD_SETTINGS="$2" ;;
        --new-settings) NEW_SETTINGS="$2" ;;
        --set-dir) SET_DIR="$2" ;;
        --out) OUT="$2" ;;
      esac
      shift 2
      ;;
    --)
      shift
      while [ $# -gt 0 ]; do
        IDS[${#IDS[@]}]=$1
        shift
      done
      ;;
    -*) usage ;;
    *)
      IDS[${#IDS[@]}]=$1
      shift
      ;;
  esac
done
if [ -z "$PROPOSAL" ] || [ -z "$OLD_SETTINGS" ] || [ -z "$NEW_SETTINGS" ] || [ -z "$SET_DIR" ]; then
  usage
fi

case "$PROPOSAL" in
  '' | *[!a-z0-9-]* | [!a-z]*) die2 "proposal id must match ^[a-z][a-z0-9-]*\$: $PROPOSAL" ;;
esac
if [ "${#IDS[@]}" -ne 5 ]; then
  die2 "exactly 5 task ids are required, got ${#IDS[@]}"
fi
for id in "${IDS[@]}"; do
  case "$id" in
    '' | *[!A-Za-z0-9-]* | -*) die2 "invalid task id: $id" ;;
  esac
done
i=0
while [ "$i" -lt "${#IDS[@]}" ]; do
  j=$((i + 1))
  while [ "$j" -lt "${#IDS[@]}" ]; do
    if [ "${IDS[$i]}" = "${IDS[$j]}" ]; then
      die2 "task ids must be distinct: ${IDS[$i]}"
    fi
    j=$((j + 1))
  done
  i=$((i + 1))
done

read -r -d '' PY <<'PYEOF' || true
import sys
from decimal import Decimal, InvalidOperation

OK_TEXT = re.compile(r"^[0-9]+(\.[0-9]+)?\Z")
PROPOSAL_TEXT = re.compile(r"^[a-z][a-z0-9-]*\Z")


def bad(msg):
    sys.stderr.write(msg + "\n")
    sys.exit(3)


def dec(text):
    try:
        d = Decimal(text)
    except InvalidOperation:
        bad("not a decimal number")
    if not d.is_finite() or d < 0:
        bad("decimal number out of range")
    return d


def cost_rows(path):
    rows = []
    if not os.path.exists(path):
        return rows
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 4 or parts[0] not in ("old", "new") or parts[2] not in ("ok", "error"):
                bad("bad cost row")
            rows.append((parts[0], parts[1], parts[2], dec(parts[3])))
    return rows


def checked(text):
    if not OK_TEXT.match(text) or len(text) > 64:
        bad("bad number text")
    return text


mode = sys.argv[1]
if mode == "secret":
    sys.exit(4 if secret_path(sys.argv[2]) else 0)
elif mode == "capcheck":
    rows = cost_rows(sys.argv[2])
    spent, rejected = decimal_sum([decimal_text(r[3]) for r in rows])
    if rejected != 0:
        bad("unreadable cost in the cost table")
    print("over" if spent + dec(sys.argv[3]) > dec(sys.argv[4]) else "ok")
elif mode == "write":
    out_dir, proposal, costs_path = sys.argv[2], sys.argv[3], sys.argv[4]
    per_arm = int(sys.argv[5])
    if not PROPOSAL_TEXT.match(proposal):
        bad("bad proposal id")
    rows = cost_rows(costs_path)
    arms = {}
    sigs = {}
    for arm in ("old", "new"):
        mine = [r for r in rows if r[0] == arm]
        if len(mine) != per_arm:
            bad("wrong number of rows for arm " + arm)
        total, rejected = decimal_sum([decimal_text(r[3]) for r in mine])
        if rejected != 0:
            bad("unreadable cost for arm " + arm)
        ok = len([r for r in mine if r[2] == "ok"])
        arms[arm] = {
            "total": checked(decimal_text(total)),
            "rate": checked(decimal_text(Decimal(ok) / Decimal(per_arm))),
            "deferred": checked(str(per_arm - ok)),
        }
    obj = {
        "schema": 1,
        "proposal": proposal,
        "arms": {
            "old": {"total_cost_usd": arms["old"]["total"]},
            "new": {"total_cost_usd": arms["new"]["total"]},
        },
        "saving": {
            "measured": True,
            "metric": "total_cost_usd",
            "old": arms["old"]["total"],
            "new": arms["new"]["total"],
        },
        "signals": {
            "verifier_first_pass_rate": {
                "direction": "higher",
                "old": arms["old"]["rate"],
                "new": arms["new"]["rate"],
            },
            "deferred_count": {
                "direction": "lower",
                "old": arms["old"]["deferred"],
                "new": arms["new"]["deferred"],
            },
        },
    }
    path = os.path.join(out_dir, proposal + ".json")
    write_json(path, obj)
    print(path)
else:
    sys.stderr.write("unknown mode\n")
    sys.exit(3)
PYEOF

refuse_secret() { # <label> <path>
  local rc=0
  retro_py "$PY" secret "$2" || rc=$?
  case "$rc" in
    0) ;;
    4) die2 "refusing a secret path for $1; nothing was read" ;;
    *) die1 "path check failed (code $rc)" ;;
  esac
}
refuse_secret --old-settings "$OLD_SETTINGS"
refuse_secret --new-settings "$NEW_SETTINGS"
refuse_secret --set-dir "$SET_DIR"
if [ -n "$OUT" ]; then
  refuse_secret --out "$OUT"
fi
[ -f "$OLD_SETTINGS" ] || die2 "old settings file not found: $OLD_SETTINGS"
[ -f "$NEW_SETTINGS" ] || die2 "new settings file not found: $NEW_SETTINGS"
[ -d "$SET_DIR" ] || die2 "set dir not found: $SET_DIR"
for id in "${IDS[@]}"; do
  [ -f "$SET_DIR/$id.md" ] || die2 "brief not found: $SET_DIR/$id.md"
done

TD="${TASK_DIR:-}"
if [ -z "$TD" ] || [ ! -d "$TD" ]; then
  die2 "TASK_DIR must name the task directory"
fi
TD="$(cd "$TD" && pwd -P)"
RD="$TD/execution/replay"
CALLS="$RD/calls.txt"
REQLOG="$RD/requests.log"
OUT="${OUT:-$RD/results}"
ANSWERS="$TD/research/answers.md"
BUDGET="$TD/execution/live-budget.json"

for tool in claude jq python3 git; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "DEFERRED (tool-absent:$tool): command -v $tool"
    exit 1
  }
done
[ -f "$BUDGET" ] || {
  echo "retro-replay: BUD-MISSING: $BUDGET is absent; no request was made" >&2
  exit 1
}

OWNER_LINE="$(grep '^LIVE-CLAUDE-CALLS:' "$ANSWERS" 2>/dev/null | head -n 1 || true)"
P46="$(printf '%s\n' "$OWNER_LINE" | sed -n 's/.*p46=\([0-9][0-9]*\).*/\1/p')"
if [ -z "$P46" ] || [ "$P46" -le 0 ]; then
  die1 "research/answers.md has no LIVE-CLAUDE-CALLS line with p46=<n>; no request was made"
fi
if [ -e "$OUT/$PROPOSAL.json" ]; then
  die1 "results already exist for $PROPOSAL; a replay is never repeated automatically"
fi

mkdir -p "$RD/streams" "$OUT"
# shellcheck source=plugins/harness/lib/portable.sh
# shellcheck disable=SC1091
. "$P/lib/portable.sh"
CALL_CAP=5
TOTAL_CAP=50

# ---- scratch environment
W=""
# shellcheck disable=SC2329 # invoked through trap
cleanup() {
  case "$W" in
    "$RD"/work.??????*) [ ! -L "$W" ] && rm -rf "$W" ;;
  esac
  return 0
}
trap cleanup EXIT
W="$(mktemp -d "$RD/work.XXXXXX")"
W="$(cd "$W" && pwd -P)"
mkdir -p "$W/harness-home"
COSTS="$W/costs.tsv"
: >"$COSTS"

build_arm() { # <arm> <settings>
  local arm="$1" settings="$2" d
  d="$W/proj-$arm"
  mkdir -p "$d/.claude"
  cp "$settings" "$d/.claude/settings.json"
  git -C "$d" init -q
  git -C "$d" -c user.name=replay -c user.email=replay@example.invalid commit -q --allow-empty -m init
}
build_arm old "$OLD_SETTINGS"
build_arm new "$NEW_SETTINGS"

run_request() { # <arm> <id>; returns non-zero on any refusal or failure
  local arm="$1" id="$2" state msg prompt stream res status cost
  state="$(retro_py "$PY" capcheck "$COSTS" "$CALL_CAP" "$TOTAL_CAP")" || return 1
  if [ "$state" != ok ]; then
    echo "retro-replay: cost cap reached ($TOTAL_CAP USD for both arms); stopping before the next request" >&2
    return 1
  fi
  if ! msg="$("$P/bin/harness-verify" budget-take "$TD" --key p46 --file "$CALLS" 2>&1)"; then
    printf '%s\n' "$msg" >&2
    return 1
  fi
  printf 'request arm=%s task=%s\n' "$arm" "$id" >>"$REQLOG" || return 1
  prompt="Replay task $id. $(cat "$SET_DIR/$id.md")" || return 1
  stream="$RD/streams/$PROPOSAL-$arm-$id.jsonl"
  (cd "$W/proj-$arm" && unset WORKTREE TASK_DIR && export HARNESS_HOME="$W/harness-home" && h_timeout 600 claude -p "$prompt" --max-budget-usd "$CALL_CAP" --output-format stream-json --verbose) >"$stream" 2>"$stream.err" </dev/null || true
  res="$(jq -cnR '[inputs | fromjson? | select(type == "object" and .type == "result")] | last // empty' "$stream" 2>/dev/null || true)"
  if [ -z "$res" ]; then
    echo "retro-replay: no result event for $arm $id; nothing written" >&2
    return 1
  fi
  status="$(printf '%s\n' "$res" | jq -r 'if (.is_error // false) == false and (.subtype // "") == "success" then "ok" else "error" end')" || return 1
  cost="$(printf '%s\n' "$res" | jq -r 'if (.total_cost_usd | type) == "number" then .total_cost_usd else empty end')" || return 1
  if [ -z "$cost" ]; then
    echo "retro-replay: missing cost for $arm $id; nothing written" >&2
    return 1
  fi
  printf '%s\t%s\t%s\t%s\n' "$arm" "$id" "$status" "$cost" >>"$COSTS" || return 1
}

for arm in old new; do
  for id in "${IDS[@]}"; do
    run_request "$arm" "$id" || exit 1
  done
done

RESULT_PATH="$(retro_py "$PY" write "$OUT" "$PROPOSAL" "$COSTS" 5)" || die1 "could not write results"
NREQ="$(wc -l <"$REQLOG" | tr -d ' ')"
echo "PASS retro-replay: $NREQ requests; results at $RESULT_PATH"
exit 0
