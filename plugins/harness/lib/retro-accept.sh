# shellcheck shell=bash
# Acceptance module of the retro replay: decides per proposal from replay results whether it is accepted and
# writes replay-verdicts.json, the file retro-report.sh reads. Sourced by callers after portable.sh and
# retro-common.sh; never executed directly. Bash 3.2 compatible, Python 3.9 standard library only, one
# embedded python3 -I block run through retro_py (the shared helpers of retro-common.sh are in scope).
#
#   retro_accept <results_dir> <out_dir> [<id> ...]
#                                  reads <results_dir>/<id>.json for every proposal, writes
#                                  <out_dir>/replay-verdicts.json (through write_json: sorted keys, compact,
#                                  temporary file, then rename) and prints one line per proposal, ids sorted:
#                                  <id> TAB <verdict> TAB <reason>.
#
# Proposals: the given <id> arguments plus every <stem>.json entry (regular file or symlink) of <results_dir>
# whose stem matches ^[a-z][a-z0-9-]*$. Return 0 whenever the verdict file was written, all unverified
# included. Return 1 with nothing written when fewer than two arguments are given, <out_dir> is not a
# directory, an <id> argument fails the id pattern, or the write fails. An absent or unreadable <results_dir>
# is not an error: every given id is unverified. Secret rule: a secret-named results directory is never listed
# and never opened; every given id is unverified with the reason unreadable-results.
#
# Results file (JSON object, UTF-8, at most 1 MiB, no duplicate keys, no NaN or Infinity):
#   schema                      integer 1 (not a bool, not a string)
#   proposal                    string equal to the file stem
#   arms.old.total_cost_usd     non-negative decimal: a JSON integer, or a string token matching
#   arms.new.total_cost_usd     ^[0-9]+(\.[0-9]+)?\Z of at most 64 characters (floats are read as text)
#   saving.measured             accepted only for the JSON literal true
#   saving.metric|old|new       optional, informational, never read
#   signals                     object, signal id to {direction, old, new}; old and new are decimals as above
# Only the signals present are evaluated; at least one must exist. Every present signal must be inside the
# margin. The module direction wins: a result carrying another direction is malformed.
#
# Signal table (fixed here):
#   verifier_first_pass_rate    higher
#   verifier_fail_round_rate    lower
#   critic_fail_rate            lower
#   plan_defect_rate            lower
#   smoke_red_rate              lower
#   revert_rate                 lower
#   owner_found_defects         lower
#   deferred_count              lower
#   rework_cards                lower
#
# Margin, exact (fractions.Fraction, boundaries accepted): higher is accepted when new*10 >= old*9 (factor
# 9/10); lower is accepted when new*10 <= old*11 (factor 11/10). Cap: the old and new total_cost_usd together
# must not exceed 50 USD (exactly 50 is accepted).
#
# Verdict file: JSON object, proposal id to the string accepted or unverified, nothing else; reasons are
# printed only. Reasons: inside-margin, no-results, unreadable-results, malformed-results,
# saving-not-measured, missing-cost, no-signals, unknown-signal:<signal id>, signal-outside-margin:<signal
# id>, cost-over-cap. Check order, the first failing check wins: read, parse and schema, saving-not-measured,
# missing-cost, no-signals, the signals in sorted id order, cost-over-cap. Any unexpected failure while
# handling one proposal makes only that proposal unverified with malformed-results.

retro_accept() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
from fractions import Fraction

VERDICT_FILE = "replay-verdicts.json"
ACCEPTED = "accepted"
UNVERIFIED = "unverified"
CAP = Fraction(50)
LIMIT = 1024 * 1024
HIGHER = "higher"
LOWER = "lower"
SIGNALS = {
    "verifier_first_pass_rate": HIGHER,
    "verifier_fail_round_rate": LOWER,
    "critic_fail_rate": LOWER,
    "plan_defect_rate": LOWER,
    "smoke_red_rate": LOWER,
    "revert_rate": LOWER,
    "owner_found_defects": LOWER,
    "deferred_count": LOWER,
    "rework_cards": LOWER,
}
ID_RE = re.compile(r"^[a-z][a-z0-9-]*\Z")
SIG_RE = re.compile(r"^[a-z][a-z0-9_]{0,63}\Z")
NUM_RE = re.compile(r"^[0-9]+(\.[0-9]+)?\Z")


def no_const(text):
    raise ValueError(text)


def no_dupes(pairs):
    out = {}
    for key, val in pairs:
        if key in out:
            raise ValueError("duplicate key")
        out[key] = val
    return out


def read_result(results_dir, pid):
    if secret_path(results_dir):
        return None, "unreadable-results"
    if not os.path.isdir(results_dir):
        return None, "no-results"
    path = os.path.join(results_dir, pid + ".json")
    try:
        fh = open_ro(path)
    except FileNotFoundError:
        return None, "no-results"
    except RetroRefused:
        return None, "unreadable-results"
    except OSError:
        return None, "unreadable-results"
    try:
        data = fh.read(LIMIT + 1)
    except OSError:
        return None, "unreadable-results"
    finally:
        fh.close()
    if len(data) > LIMIT:
        return None, "unreadable-results"
    try:
        obj = json.loads(data.decode("utf-8"), parse_float=str, parse_constant=no_const,
                         object_pairs_hook=no_dupes)
    except (ValueError, RecursionError, UnicodeDecodeError):
        return None, "malformed-results"
    if not isinstance(obj, dict):
        return None, "malformed-results"
    schema = obj.get("schema")
    if isinstance(schema, bool) or not isinstance(schema, int) or schema != 1:
        return None, "malformed-results"
    if obj.get("proposal") != pid:
        return None, "malformed-results"
    return obj, ""


def num(value):
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        if value < 0:
            return None
        return Fraction(value)
    if isinstance(value, str) and len(value) <= 64 and NUM_RE.match(value):
        return Fraction(value)
    return None


def cost(arms, name):
    arm = arms.get(name)
    if not isinstance(arm, dict):
        return None
    return num(arm.get("total_cost_usd"))


def evaluate(obj):
    saving = obj.get("saving")
    if not isinstance(saving, dict) or saving.get("measured") is not True:
        return UNVERIFIED, "saving-not-measured"
    arms = obj.get("arms")
    if not isinstance(arms, dict):
        return UNVERIFIED, "missing-cost"
    old_cost = cost(arms, "old")
    new_cost = cost(arms, "new")
    if old_cost is None or new_cost is None:
        return UNVERIFIED, "missing-cost"
    signals = obj.get("signals")
    if not isinstance(signals, dict) or not signals:
        return UNVERIFIED, "no-signals"
    for sid in sorted(signals):
        if not isinstance(sid, str) or not SIG_RE.match(sid):
            return UNVERIFIED, "malformed-results"
        if sid not in SIGNALS:
            return UNVERIFIED, "unknown-signal:" + sid
        entry = signals[sid]
        if not isinstance(entry, dict) or entry.get("direction") != SIGNALS[sid]:
            return UNVERIFIED, "malformed-results"
        old = num(entry.get("old"))
        new = num(entry.get("new"))
        if old is None or new is None:
            return UNVERIFIED, "malformed-results"
        if SIGNALS[sid] == HIGHER:
            inside = new * 10 >= old * 9
        else:
            inside = new * 10 <= old * 11
        if not inside:
            return UNVERIFIED, "signal-outside-margin:" + sid
    if old_cost + new_cost > CAP:
        return UNVERIFIED, "cost-over-cap"
    return ACCEPTED, "inside-margin"


def result_ids(results_dir):
    if secret_path(results_dir):
        return []
    try:
        items = list_dir(results_dir)
    except OSError:
        return []
    out = []
    for name, kind in items:
        if kind not in ("file", "link") or not name.endswith(".json"):
            continue
        stem = name[:-5]
        if ID_RE.match(stem):
            out.append(stem)
    return out


def main():
    args = sys.argv[1:]
    if len(args) < 2:
        raise RetroRefused("usage: retro_accept <results_dir> <out_dir> [<id> ...]")
    results_dir = args[0]
    out_dir = args[1]
    given = args[2:]
    if not os.path.isdir(out_dir):
        raise RetroRefused("output directory missing")
    for pid in given:
        if not ID_RE.match(pid):
            raise RetroRefused("bad proposal id")
    ids = sorted(set(given) | set(result_ids(results_dir)))
    verdicts = {}
    reasons = {}
    for pid in ids:
        try:
            obj, reason = read_result(results_dir, pid)
            if obj is None:
                verdict = UNVERIFIED
            else:
                verdict, reason = evaluate(obj)
        except Exception:
            verdict, reason = UNVERIFIED, "malformed-results"
        verdicts[pid] = verdict
        reasons[pid] = reason
    write_json(os.path.join(out_dir, VERDICT_FILE), verdicts)
    for pid in ids:
        sys.stdout.write("%s\t%s\t%s\n" % (pid, verdicts[pid], reasons[pid]))


try:
    main()
except SystemExit:
    raise
except Exception as exc:
    sys.stderr.write("retro-accept: %s\n" % short(exc))
    sys.exit(1)
PYEOF
  retro_py "$PY" "$@"
}
