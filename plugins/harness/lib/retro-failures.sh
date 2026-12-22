# shellcheck shell=bash
# Failures collector of the retro entry: counts failure and stall classes in the project histories and
# writes failures.json. Sourced by bin/harness-retro; never executed directly. Bash 3.2 compatible,
# Python 3.9 standard library only, one embedded python3 -I block run through retro_py (the shared helpers
# of retro-common.sh are in scope).
#
#   retro_collect_failures <out_dir>   writes <out_dir>/failures.json; non-zero return is a failure.
#
# Sources read (root label "projects", every immediate child directory of the projects root is a project;
# names are found only through list_dir, there is no recursion and no guessed path):
#   .tasks/<id>/state.json, critique/*.md, execution/{decisions.md,executor-log.md},
#   execution/unattended/{PARKED.md,driver.log}, verification/*.md, handoff/*.md, release/fixes.md,
#   research/needs-delta.md
#   .night/<date>/{driver.log,spent.tsv,card-*.stdout.jsonl}
# Never visited: scratch, execution/mutation.*, .worktrees, report.md.
#
# Output: one object with "classes" (every class id always present: by, citations, cost, count, outcome,
# root_cause), "projects", "rejected" and "sources". A citation is projects/<project>/<path>:<line>; no file
# text is copied into the output, only fixed vocabulary, class ids, bucket and by keys, project names and
# exit codes.
#
# The class list is fixed: a new class is a new table row plus a test row.

retro_collect_failures() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
import time
import calendar

LIMIT = 16 * 1024 * 1024
CAP = 5

# class id, root cause, outcome kind, outcome reason (static text per class)
CLASSES = [
    ("preflight-exit-10", "capability file missing or stale", "requirement",
     "setup reminder before the night"),
    ("preflight-exit-12", "earlier stage step not recorded", "lesson",
     "the ladder audit of an earlier stage refused the run"),
    ("preflight-exit-other", "other preflight refusal", "no-action",
     "act only when the pattern repeats"),
    ("unregistered-agent", "plugin agent not installed or enabled", "no-action",
     "owner install act"),
    ("critic-cap-reached", "critic cap lower than the needed rounds", "requirement",
     "cap policy"),
    ("identical-revision-loop", "critic and producer disagree on one defect", "lesson",
     "the same revision list came back in consecutive rounds"),
    ("plan-defect", "plan contradicted the code", "requirement",
     "planner check against the code"),
    ("replan-threshold", "too many in-build amendments", "lesson",
     "the decision count reached the re-plan threshold"),
    ("park-reason", "varies per bucket", "lesson",
     "read the bucket of the park entry"),
    ("network-host-block", "host not on the profile allowlist", "requirement",
     "allowlist change is an owner act"),
    ("usage-limit-wait", "plan limits", "no-action",
     "scheduling lesson when it repeats"),
    ("stuck-kill", "silent stream", "lesson",
     "the stage was interrupted after a silent stream"),
    ("result-linger-kill", "process stays alive after its result event", "requirement",
     "driver must end the process after the result"),
    ("stage-timeout", "stage too long", "no-action",
     "the stage timeout interrupted the stage"),
    ("retry-exhaustion", "repeated stage failure", "lesson",
     "the retry budget was spent on one stage"),
    ("smoke-red-merge", "merge broke the smoke test", "requirement",
     "merge gate"),
    ("permission-denial", "rule or classifier block", "requirement",
     "allowlist through the permissions collector"),
    ("deferred-gate", "tool absent, daemon down or owner consent", "no-action",
     "owner act or a requirement per class token"),
    ("owner-defect-after-done", "acceptance missed a user path", "lesson",
     "a fix row was opened after the task was done"),
    ("device-tool-contention", "shared lock or device held", "requirement",
     "serialise the shared resource"),
    ("scope-violation", "executor touched files outside the plan", "lesson",
     "the verifier flagged the diff scope"),
    ("tests-touched-to-pass", "executor changed the oracle", "requirement",
     "verifier sweep for edited tests"),
    ("usd-cap-stop", "cap too low or cost spike", "no-action",
     "the run stopped at the USD cap"),
    ("auth-expired", "login lapsed", "no-action",
     "owner act"),
    ("card-failed", "card ended without a merge", "lesson",
     "the card ended without closing the task"),
    ("session-preflight-refused", "the session preflight refused a card the loop preflight passed",
     "requirement", "the loop and the session must reach the same preflight verdict"),
    ("turn-ended-work-running", "the session ended its turn with work still running", "requirement",
     "the card command must wait for its work inside the turn"),
    ("owner-gate-park", "card parked at an owner gate", "no-action",
     "owner act"),
    ("already-merged", "card still open on the board after its merge", "lesson",
     "the card was finished from the recorded state"),
    ("result-linger-unfinished", "unfinished card whose process stayed alive after its result event",
     "requirement", "find what keeps the process alive after the result"),
]

OWNER_CLS = set(["preflight-exit-10", "preflight-exit-12", "preflight-exit-other",
                 "unregistered-agent", "critic-cap-reached", "park-reason",
                 "network-host-block", "owner-defect-after-done", "auth-expired",
                 "session-preflight-refused", "owner-gate-park"])
EVENTS_CLS = set(["plan-defect", "retry-exhaustion", "permission-denial", "deferred-gate",
                  "device-tool-contention", "scope-violation", "tests-touched-to-pass"])

# park-reason buckets: first row with a substring in the lower-cased entry text wins
BUCKETS = [
    ("critic-cap", ("critic cap",)),
    ("risk-high", ("risk high", "risk: high")),
    ("blocking-question", ("blocking question",)),
    ("usage-limit-wait", ("usage limit",)),
    ("driver-failed", ("failed:",)),
    ("auth-expired", ("auth-expired", "authentication expired", "auth expired")),
    ("network", ("blocked-network", "http 403")),
]

KEY_A = "the card ended without closing the task "
PHRASE_A = KEY_A + "or recording a merge"
KEY_B = "the card ended done but recorded no merg"
PHRASE_B = KEY_B + "e"
PHRASE_CUT = "work was still running when the session ended, after "

RE_PRE = re.compile(r"^\S+ BLOCKED (\S+): preflight refused stage (\S+) \(exit ([0-9]+)\)")
RE_NIGHT_ENDED = re.compile(
    r"^\S+ card (\S+) ended: exit [0-9]+, class ([^,\s]+), reason ([A-Za-z0-9_-]+)")
RE_NIGHT_CARD_END = re.compile(r"^\S+ card (\S+) ended:")
RE_LAUNCH = re.compile(r"^\S+ launch card (\S+)")
RE_TASK_ENDED = re.compile(r"ended: exit [0-9]+, class ([^,\s]+), reason ([A-Za-z0-9_-]+)")
RE_SMOKE = re.compile(r"^\S+ SMOKE (\S+): RED")
RE_REVERT = re.compile(r"^\S+ REVERT (\S+): (done|NOT DONE|FAILED)")
RE_NIGHT_USAGE = re.compile(r"^\S+ STOPPED (\S+): usage limit reached")
RE_NIGHT_AUTH = re.compile(r"^\S+ STOPPED (\S+): authentication expired")
RE_BLOCKQ = re.compile(r"BLOCKED (\S+): a blocking question went to the inbox")
RE_FAILED = re.compile(r"^\S+ FAILED (\S+): (.*)")
RE_SESSION_PRE = re.compile(r"^\S+ BLOCKED (\S+): the session preflight refused the card: ")
RE_RESUME = re.compile(
    r"^\S+ RESUME (\S+): the session ended its turn with work still running; "
    r"continuing the same session \([0-9]+ of [0-9]+\)")
RE_OWNER_GATE = re.compile(r"^\S+ BLOCKED (\S+): parked at an owner gate; the run continues")
RE_ALREADY = re.compile(
    r"^\S+ DONE (\S+): already merged \S+\.\.\S+; finished from the recorded state with no session")
RE_LINGER = re.compile(
    r"^\S+ BLOCKED (\S+): the process stayed alive after its result event, exit [0-9]+; "
    r"the card is not relaunched")
RE_USAGE_WAIT = re.compile(r"waiting for usage limit until (\S+)")
RE_RETRY = re.compile(r"failed at stage (\S+): retry budget exhausted after")
RE_DEVICE = re.compile(r"gave up after [0-9]+s waiting for")
RE_DEFERRED = re.compile(r"DEFERRED \(([a-z-]+)(:[A-Za-z0-9._-]+)?\)")
RE_DECISION = re.compile(r"^## D-([0-9]+)")
RE_PLAN_DEFECT = re.compile(r"^Part \S+ - FAIL - plan-defect")
RE_PARK_HEAD = re.compile(r"^## [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z ")
RE_STUCK_SILENT = re.compile(r"stream silent for [0-9]+ minutes")
RE_FIX_ROW = re.compile(r"^\| FX-[0-9]+ \|")
RE_FAIL_TOKEN = re.compile(r"\bFAIL\b")
TEST_PHRASES = ("test removed", "test skipped", "test edited", "assertion weakened")

SRC = {"read": 0, "refused": 0, "skipped": 0, "truncated": 0}
REJ = [0]


class Acc(object):
    def __init__(self):
        self.count = 0
        self.by = {}
        self.cost = {"events": 0, "owner_events": 0, "rounds": 0, "seconds": 0}
        self.usd = []
        self.prim = []
        self.sec = []


ACC = dict((row[0], Acc()) for row in CLASSES)


def lines_of(text):
    parts = text.split("\n")
    if parts and parts[-1] == "":
        parts.pop()
    return [p[:-1] if p.endswith("\r") else p for p in parts]


def ts_of(line):
    tok = line.split(" ", 1)[0]
    return ts_tok(tok)


def ts_tok(tok):
    try:
        return calendar.timegm(time.strptime(tok, "%Y-%m-%dT%H:%M:%SZ"))
    except (ValueError, OverflowError):
        return None


def entries(d):
    try:
        return dict(list_dir(d))
    except OSError:
        SRC["skipped"] += 1
        return {}


def load(d, ents, name):
    kind = ents.get(name)
    if kind is None:
        return None
    path = os.path.join(d, name)
    if kind == "dir":
        SRC["skipped"] += 1
        return None
    try:
        if kind == "file":
            text = read_text(path, LIMIT)
            size = os.lstat(path).st_size
        else:
            open_ro(path).close()
            SRC["skipped"] += 1
            return None
    except RetroRefused:
        SRC["refused"] += 1
        return None
    except OSError:
        SRC["skipped"] += 1
        return None
    SRC["read"] += 1
    if size >= LIMIT:
        SRC["truncated"] += 1
    return lines_of(text)


def sub(d, ents, name):
    kind = ents.get(name)
    if kind is None:
        return None
    if kind != "dir":
        SRC["skipped"] += 1
        return None
    p = os.path.join(d, name)
    return p, entries(p)


def family(ents, prefix, suffix):
    names = [n for n in ents if n.startswith(prefix) and n.endswith(suffix)]
    return sorted(names, key=os.fsencode)


def bucket_of(text):
    low = text.lower()
    for key, subs in BUCKETS:
        for s in subs:
            if s in low:
                return key
    return "other"


def bump(a, key):
    a.by[key] = a.by.get(key, 0) + 1


def hit(cls, path, line, by=None):
    a = ACC[cls]
    a.count += 1
    a.prim.append((path, line))
    if by is not None:
        bump(a, by)


def card_seconds(cid, lineno, ended, launch):
    end = None
    for ln, t in ended.get(cid, []):
        if ln <= lineno:
            end = (ln, t)
    if end is None:
        return 0
    start = None
    for ln, t in launch.get(cid, []):
        if ln < end[0]:
            start = (ln, t)
    if start is None or end[1] is None or start[1] is None:
        return 0
    return max(0, end[1] - start[1])


def scan_night(project, date, npath):
    ents = entries(npath)
    base = project + "/.night/" + date + "/"
    spent = {}
    total = Decimal(0)
    rows = load(npath, ents, "spent.tsv")
    if rows is not None:
        for ln in rows:
            cols = ln.split("\t")
            if len(cols) < 2:
                continue
            val, rej = decimal_sum([cols[1]])
            if rej:
                REJ[0] += 1
                continue
            spent[cols[0]] = spent.get(cols[0], Decimal(0)) + val
        total, _ = decimal_sum([decimal_text(v) for v in spent.values()])
    lines = load(npath, ents, "driver.log")
    if lines is not None:
        path = base + "driver.log"
        ended = {}
        launch = {}
        for i, ln in enumerate(lines, 1):
            m = RE_NIGHT_CARD_END.match(ln)
            if m:
                ended.setdefault(m.group(1), []).append((i, ts_of(ln)))
            m = RE_LAUNCH.match(ln)
            if m:
                launch.setdefault(m.group(1), []).append((i, ts_of(ln)))

        def card_hit(cls, cid, i, by=None):
            hit(cls, path, i, by)
            a = ACC[cls]
            a.cost["seconds"] += card_seconds(cid, i, ended, launch)
            a.usd.append(spent.get(cid, Decimal(0)))

        cut_cards = set()

        def cut_hit(cid, i, by):
            # every line counts; the cost of the card is charged once per night log
            if cid in cut_cards:
                hit("turn-ended-work-running", path, i, by)
            else:
                cut_cards.add(cid)
                card_hit("turn-ended-work-running", cid, i, by)

        cap_lines = 0
        for i, ln in enumerate(lines, 1):
            m = RE_PRE.match(ln)
            if m:
                code = m.group(3)
                if code == "10":
                    hit("preflight-exit-10", path, i, m.group(2))
                elif code == "12":
                    hit("preflight-exit-12", path, i, m.group(2))
                else:
                    hit("preflight-exit-other", path, i, code)
            m = RE_NIGHT_ENDED.match(ln)
            if m:
                reason = m.group(3)
                if reason == "result-linger":
                    card_hit("result-linger-kill", m.group(1), i, m.group(2))
                elif reason == "stuck":
                    card_hit("stuck-kill", m.group(1), i)
                elif reason == "stage-timeout":
                    card_hit("stage-timeout", m.group(1), i)
            m = RE_SMOKE.match(ln)
            if m:
                cid = m.group(1)
                result = "none"
                for ln2 in lines[i:]:
                    m2 = RE_REVERT.match(ln2)
                    if m2 and m2.group(1) == cid:
                        result = {"done": "done", "NOT DONE": "not-done",
                                  "FAILED": "failed"}[m2.group(2)]
                        break
                card_hit("smoke-red-merge", cid, i, result)
            if RE_NIGHT_USAGE.match(ln):
                hit("usage-limit-wait", path, i)
            if "USD cap reached" in ln:
                hit("usd-cap-stop", path, i)
                cap_lines += 1
            if RE_NIGHT_AUTH.match(ln):
                hit("auth-expired", path, i)
            m = RE_SESSION_PRE.match(ln)
            if m:
                card_hit("session-preflight-refused", m.group(1), i)
            m = RE_RESUME.match(ln)
            if m:
                cut_hit(m.group(1), i, "resumed")
            m = RE_OWNER_GATE.match(ln)
            if m:
                card_hit("owner-gate-park", m.group(1), i)
            if RE_ALREADY.match(ln):
                hit("already-merged", path, i)
            m = RE_LINGER.match(ln)
            if m:
                card_hit("result-linger-unfinished", m.group(1), i)
            m = RE_FAILED.match(ln)
            if m:
                reason = m.group(2).rstrip()
                if reason.startswith(PHRASE_CUT):
                    cut_hit(m.group(1), i, "exhausted")
                elif not ("(result-linger)" in reason or "(stuck)" in reason
                          or "(stage-timeout)" in reason):
                    if reason == PHRASE_A:
                        key = KEY_A
                    elif reason == PHRASE_B:
                        key = KEY_B
                    else:
                        key = "other"
                    card_hit("card-failed", m.group(1), i, key)
            if RE_BLOCKQ.search(ln):
                hit("park-reason", path, i, bucket_of(ln))
            if "blocked-agent-not-registered" in ln:
                hit("unregistered-agent", path, i)
            if RE_DEVICE.search(ln):
                hit("device-tool-contention", path, i)
        if cap_lines:
            ACC["usd-cap-stop"].usd.append(total)
    for name in family(ents, "card-", ".stdout.jsonl"):
        slines = load(npath, ents, name)
        if slines is None:
            continue
        for i, ln in enumerate(slines, 1):
            if '"permission_denials"' not in ln:
                continue
            try:
                obj = json.loads(ln)
            except (ValueError, RecursionError):
                continue
            if not isinstance(obj, dict) or obj.get("type") != "result":
                continue
            pd = obj.get("permission_denials")
            if not isinstance(pd, list) or not pd:
                continue
            a = ACC["permission-denial"]
            a.count += len(pd)
            a.prim.append((base + name, i))
            flagged = len([e for e in pd if isinstance(e, dict) and "auto_mode_unchecked" in e])
            if flagged:
                a.by["auto_mode_unchecked"] = a.by.get("auto_mode_unchecked", 0) + flagged


def required_items(lines):
    head = None
    for i, ln in enumerate(lines, 1):
        if ln.startswith("## Required revisions"):
            head = i
            break
    if head is None:
        return None
    items = []
    for ln in lines[head:]:
        if ln.startswith("## "):
            break
        s = ln.strip()
        if s:
            items.append(s)
    return head, items


def scan_task(project, tid, tdir):
    ents = entries(tdir)
    base = project + "/.tasks/" + tid + "/"
    prim_cls = set()
    sec = {}

    def thit(cls, rel, line, by=None):
        hit(cls, base + rel, line, by)
        prim_cls.add(cls)

    def tsec(cls, rel, line):
        sec.setdefault(cls, []).append((base + rel, line))

    status = None
    rounds = 0
    slines = load(tdir, ents, "state.json")
    if slines is not None:
        try:
            obj = json.loads("\n".join(slines))
        except (ValueError, RecursionError):
            obj = None
        if isinstance(obj, dict):
            status = obj.get("status")
            counters = obj.get("counters")
            if isinstance(counters, dict):
                r = counters.get("plan_critique_rounds")
                if isinstance(r, int) and not isinstance(r, bool):
                    rounds = r
        for i, ln in enumerate(slines, 1):
            if '"plan_critique_rounds"' in ln:
                tsec("critic-cap-reached", "state.json", i)
            if '"status": "deferred"' in ln:
                tsec("deferred-gate", "state.json", i)

    # critique rounds: consecutive files with equal, non-empty required revisions
    centry = sub(tdir, ents, "critique")
    if centry is not None:
        cdir, cents = centry
        names = sorted([n for n in cents if n.endswith(".md") and n != "critique.md"],
                       key=os.fsencode)
        if "critique.md" in cents:
            names.append("critique.md")
        prev = None
        for name in names:
            clines = load(cdir, cents, name)
            cur = required_items(clines) if clines is not None else None
            if prev is not None and cur is not None and cur[1] and prev[1] == cur[1]:
                thit("identical-revision-loop", "critique/" + name, cur[0])
                ACC["identical-revision-loop"].cost["rounds"] += 1
            prev = cur

    dec = elog = parked = drv = None
    eentry = sub(tdir, ents, "execution")
    if eentry is not None:
        edir, eents = eentry
        dec = load(edir, eents, "decisions.md")
        elog = load(edir, eents, "executor-log.md")
        uentry = sub(edir, eents, "unattended")
        if uentry is not None:
            udir, uents = uentry
            parked = load(udir, uents, "PARKED.md")
            drv = load(udir, uents, "driver.log")

    replan = []
    seen = set()
    if dec is not None:
        rel = "execution/decisions.md"
        for i, ln in enumerate(dec, 1):
            m = RE_DECISION.match(ln)
            if m:
                tsec("plan-defect", rel, i)
                n = int(m.group(1))
                if n not in seen:
                    seen.add(n)
                    if len(seen) == 10:
                        replan.append((base + rel, i))
            if RE_DEVICE.search(ln):
                thit("device-tool-contention", rel, i)

    if elog is not None:
        rel = "execution/executor-log.md"
        for i, ln in enumerate(elog, 1):
            if RE_PLAN_DEFECT.match(ln):
                thit("plan-defect", rel, i, "executor-log")
            low = ln.lower()
            if any(p in low for p in TEST_PHRASES):
                thit("tests-touched-to-pass", rel, i)

    if parked is not None:
        rel = "execution/unattended/PARKED.md"
        heads = [i for i, ln in enumerate(parked, 1) if RE_PARK_HEAD.match(ln)]
        if heads:
            for k, h in enumerate(heads):
                end = heads[k + 1] - 1 if k + 1 < len(heads) else len(parked)
                text = "\n".join(parked[h - 1:end])
                thit("park-reason", rel, h, bucket_of(text))
        elif parked and parked[0].startswith("# Parked"):
            thit("park-reason", rel, 1, bucket_of("\n".join(parked)))
        critic_done = False
        for i, ln in enumerate(parked, 1):
            low = ln.lower()
            if "critic cap reached" in low and not critic_done:
                critic_done = True
                thit("critic-cap-reached", rel, i)
                ACC["critic-cap-reached"].cost["rounds"] += rounds
            if "identical" in low and "revision" in low:
                thit("identical-revision-loop", rel, i)
            if "re-plan threshold" in ln:
                replan.append((base + rel, i))
            if "blocked-network" in ln or "HTTP 403" in ln:
                thit("network-host-block", rel, i)
            if "blocked-agent-not-registered" in ln:
                thit("unregistered-agent", rel, i)
            if "FAILED: retry budget exhausted" in ln:
                tsec("retry-exhaustion", rel, i)
            if RE_DEVICE.search(ln):
                thit("device-tool-contention", rel, i)

    if drv is not None:
        rel = "execution/unattended/driver.log"
        for i, ln in enumerate(drv, 1):
            line_no = i
            m = RE_USAGE_WAIT.search(ln)
            if m:
                thit("usage-limit-wait", rel, line_no)
                t0 = ts_of(ln)
                t1 = ts_tok(m.group(1))
                if t0 is not None and t1 is not None:
                    ACC["usage-limit-wait"].cost["seconds"] += max(0, t1 - t0)
            m = RE_TASK_ENDED.search(ln)
            if m:
                reason = m.group(2)
                if reason == "stuck":
                    thit("stuck-kill", rel, line_no)
                elif reason == "stage-timeout":
                    thit("stage-timeout", rel, line_no)
                elif reason == "result-linger":
                    thit("result-linger-kill", rel, line_no, m.group(1))
            if RE_STUCK_SILENT.search(ln):
                tsec("stuck-kill", rel, line_no)
            if RE_RETRY.search(ln):
                thit("retry-exhaustion", rel, line_no)
            if "auth expired at stage" in ln:
                thit("auth-expired", rel, line_no)
            if "blocked-agent-not-registered" in ln:
                thit("unregistered-agent", rel, line_no)
            if RE_DEVICE.search(ln):
                thit("device-tool-contention", rel, line_no)

    if len(seen) >= 10 or replan:
        a = ACC["replan-threshold"]
        a.count += 1
        a.prim.extend(replan)
        a.cost["events"] += len(seen)
        prim_cls.add("replan-threshold")

    ventry = sub(tdir, ents, "verification")
    if ventry is not None:
        vdir, vents = ventry
        for name in family(vents, "", ".md"):
            vlines = load(vdir, vents, name)
            if vlines is None:
                continue
            rel = "verification/" + name
            for i, ln in enumerate(vlines, 1):
                m = RE_DEFERRED.search(ln)
                if m:
                    thit("deferred-gate", rel, i, m.group(1))
                if RE_DEVICE.search(ln):
                    thit("device-tool-contention", rel, i)
                if ("diff scope" in ln.lower() and RE_FAIL_TOKEN.search(ln)) \
                        or "outside the union" in ln:
                    thit("scope-violation", rel, i)
                low = ln.lower()
                if any(p in low for p in TEST_PHRASES):
                    thit("tests-touched-to-pass", rel, i)

    hentry = sub(tdir, ents, "handoff")
    if hentry is not None:
        hdir, hents = hentry
        for name in family(hents, "", ".md"):
            hlines = load(hdir, hents, name)
            if hlines is None:
                continue
            rel = "handoff/" + name
            for i, ln in enumerate(hlines, 1):
                m = RE_DEFERRED.search(ln)
                if m:
                    thit("deferred-gate", rel, i, m.group(1))
                if "blocked-agent-not-registered" in ln:
                    thit("unregistered-agent", rel, i)

    rentry = sub(tdir, ents, "release")
    if rentry is not None:
        rdir, rents = rentry
        flines = load(rdir, rents, "fixes.md")
        if flines is not None and status == "done":
            for i, ln in enumerate(flines, 1):
                if RE_FIX_ROW.match(ln):
                    thit("owner-defect-after-done", "release/fixes.md", i)

    nentry = sub(tdir, ents, "research")
    if nentry is not None:
        ndir, nents = nentry
        nlines = load(ndir, nents, "needs-delta.md")
        if nlines is not None:
            i = 0
            while i < len(nlines):
                if nlines[i].startswith("| host |"):
                    j = i + 2
                    while j < len(nlines) and nlines[j].startswith("|"):
                        thit("network-host-block", "research/needs-delta.md", j + 1)
                        j += 1
                    i = j
                else:
                    i += 1

    for cls, cands in sec.items():
        if cls in prim_cls:
            ACC[cls].sec.extend(cands)


def finish(cid, cause, kind, reason):
    a = ACC[cid]
    cand = set()
    for p, line in a.prim + a.sec:
        cand.add((p.encode("utf-8", "surrogateescape"), line))
    cites = []
    for pb, line in sorted(cand)[:CAP]:
        cites.append("projects/" + pb.decode("utf-8", "surrogateescape") + ":" + str(line))
    cost = dict(a.cost)
    if cid in OWNER_CLS:
        cost["owner_events"] = a.count
    if cid in EVENTS_CLS:
        cost["events"] = a.count
    if cid == "park-reason" or cid == "critic-cap-reached":
        cost["owner_events"] = a.count
    cost["usd"] = decimal_text(sum(a.usd, Decimal(0)))
    return {
        "by": dict((k, v) for k, v in a.by.items() if v > 0),
        "citations": cites,
        "cost": cost,
        "count": a.count,
        "outcome": {"kind": kind, "reason": reason},
        "root_cause": cause,
    }


def main():
    roots = dict(roots_from_env())
    proot = roots.get("projects")
    projects = []
    if proot:
        try:
            projects = [n for n, k in list_dir(proot) if k == "dir"]
        except OSError:
            SRC["skipped"] += 1
    for project in projects:
        pdir = os.path.join(proot, project)
        pents = entries(pdir)
        night = sub(pdir, pents, ".night")
        if night is not None:
            ndir, nents = night
            for date in sorted(n for n, k in nents.items() if k == "dir"):
                scan_night(project, date, os.path.join(ndir, date))
        tasks = sub(pdir, pents, ".tasks")
        if tasks is not None:
            tdir, tents = tasks
            for tid in sorted(n for n, k in tents.items() if k == "dir"):
                scan_task(project, tid, os.path.join(tdir, tid))
    classes = {}
    for cid, cause, kind, reason in CLASSES:
        classes[cid] = finish(cid, cause, kind, reason)
    write_fragment(sys.argv[1], "failures", {
        "classes": classes,
        "projects": projects,
        "rejected": REJ[0],
        "sources": SRC,
    })


main()
PYEOF
  retro_py "$PY" "$1"
}
