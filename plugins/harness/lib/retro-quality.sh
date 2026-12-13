# shellcheck shell=bash
# Quality collector of the retro entry: reads the task files below each project of the projects root and
# counts verifier first-pass tasks and fail rounds, critic fail rounds per stage, plan defects and
# decisions, smoke-red and revert results, owner-found defects (bug cards), DEFERRED lines per task and
# rework cards.
# Sourced by bin/harness-retro as lib/retro-quality.sh; never executed. Bash 3.2 compatible,
# Python 3.9 standard library only. Does no work when sourced.
#
# Bash function:
#   retro_collect_quality <out_dir>   writes quality.json into <out_dir> through write_fragment;
#                                     returns 0 whenever the fragment was written, even when its
#                                     unreadable list is not empty.
#
# Python-only names defined by the module text: MAX_FILE_BYTES, STATUS_ORDER, the regular expressions,
# CapHit and the parse, scan and aggregation helpers. The helpers of retro-common.sh (open_ro, list_dir,
# secret_path, roots_from_env, write_fragment, decimal_text, short, RetroRefused) are prepended by
# retro_py and are not redefined here.
#
# Reads only, per task directory: state.json, verification/verification.md, verification/wave-<N>.md,
# critique/critique.md, critique/critique-round<N>.md, critique/<stage>.md, execution/executor-log.md,
# execution/decisions.md and board/cards/*.md; per project: board/cards/*.md and
# .night/<date>/report.md. No version-control command, no network call and no write outside the
# fragment. The fragment stores counts, ids, stage names and citations only; no free text of a file
# is stored.

retro_collect_quality() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
from decimal import ROUND_HALF_UP

MAX_FILE_BYTES = 1048576
STATUS_ORDER = ("new", "planning", "critique", "implementation", "testing", "done")
VERIFY_WORDS = ("PASS-WITH-DEFERRED", "PASS", "FAIL")
CRITIC_WORDS = ("PASS", "FAIL")
STAGE_RE = re.compile(r"^[a-z][a-z0-9-]*$")
ROUND_COPY_RE = re.compile(r"^critique-round[0-9]+\.md$")
WAVE_RE = re.compile(r"^wave-[0-9]+\.md$")
DEF_LINE_RE = re.compile(r"^DEFERRED \([A-Za-z-]+(:[A-Za-z0-9._+${}-]+)?\): \S")
DECISION_RE = re.compile(r"^(?:#{1,6}\s+|[-*]\s+)\*{0,2}D-([0-9]+)\b")
DEFECT_RE = re.compile(r"^Part\b.* - FAIL - plan-defect\b")
SMOKE_RE = re.compile(r"^SMOKE (.+?): (green|RED|skipped)\b")
REVERT_RE = re.compile(r"^REVERT (.+?): (done|NOT DONE|FAILED)\b")
LOG_RE = re.compile(r"^- \S+ (\S+) -> (\S+?)(?::.*)?$")
ROUND_RE = re.compile(r"^#\s.*\bRound\s+([0-9]+)")
HEADING_RE = re.compile(r"^#{1,6}\s")
FRONT_KEY_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_-]*):\s*(.*)$")
DEF_STRIP_RE = re.compile(r"^[\s>|*`\-#0-9.]*")
DEF_TAIL_RE = re.compile(r"[\s`|]+$")

DEFINITIONS = {
    "verifier": "tasks: first-pass tasks over tasks with a verifier verdict; rounds: fail rounds over "
                "rounds, a report counts (round - 1) plus one when its verdict is FAIL",
    "critic": "per stage: fail rounds over rounds, rounds is the highest Round heading of the stage "
              "files and a FAIL verdict in the main file counts one more",
    "plan_defects": "tasks: tasks with a plan-defect line over tasks with an executor log; defects: "
                    "plan-defect lines; decisions: distinct D-<n> entries",
    "smoke": "merges: tasks with a non-empty merge.to; smoke and revert counts are distinct card ids "
             "from the night reports; smoke_red_rate: smoke_red over smoke_runs; revert_rate: reverts "
             "over merges",
    "owner_found_defects": "board cards of type bug (an approximation: the layout does not record "
                           "whether the defect was found after done)",
    "deferred": "distinct canonical DEFERRED lines per task across the verifier reports",
    "rework": "typed: board cards of type rework; stepped_back: cards whose log holds a backward "
              "move between statuses",
}


class CapHit(Exception):
    pass


def rate(num, den):
    if den == 0:
        return {"num": num, "den": den, "rate": None}
    q = (Decimal(num) / Decimal(den)).quantize(Decimal("0.0001"), rounding=ROUND_HALF_UP)
    return {"num": num, "den": den, "rate": decimal_text(q)}


def reason_of(exc):
    if isinstance(exc, CapHit):
        return "size cap reached"
    if isinstance(exc, RetroRefused):
        return short(str(exc).split(":", 1)[0])
    return short(getattr(exc, "strerror", None) or "unreadable")


def read_capped(path):
    fh = open_ro(path)
    try:
        data = fh.read(MAX_FILE_BYTES + 1)
    finally:
        fh.close()
    if len(data) > MAX_FILE_BYTES:
        raise CapHit()
    return data.decode("utf-8", errors="replace")


def cit_min(a, b):
    if a is None:
        return b
    if b is None:
        return a
    return a if a <= b else b


def lines_of(text):
    return text.replace("\r\n", "\n").split("\n")


def parse_round(text):
    for line in lines_of(text):
        m = ROUND_RE.match(line)
        if m:
            return int(m.group(1))
    return 1


def section_lines(text, name):
    head = re.compile(r"^#{1,6}\s*" + re.escape(name) + r"\b", re.I)
    out = []
    inside = False
    for line in lines_of(text):
        if inside:
            if HEADING_RE.match(line):
                break
            out.append(line)
        elif head.match(line):
            inside = True
    return out


def parse_verdict(text, words):
    alt = "|".join(words)
    for line in section_lines(text, "Verdict"):
        if line.strip():
            m = re.search("(" + alt + ")", line)
            if m:
                return m.group(1)
    pat = re.compile(r"^\W*verdict\W*[:=]\W*(" + alt + r")\b", re.I)
    for line in lines_of(text):
        m = pat.match(line)
        if m:
            return m.group(1).upper()
    return None


def dir_listing(path, cpath, unreadable):
    try:
        return dict(list_dir(path))
    except (FileNotFoundError, NotADirectoryError):
        return {}
    except OSError as exc:
        unreadable.append({"path": cpath, "reason": reason_of(exc)})
        return {}


def sub_listing(base, cpath, listing, name, unreadable):
    if listing.get(name) != "dir":
        return {}
    return dir_listing(os.path.join(base, name), cpath + "/" + name, unreadable)


def read_entry(dirpath, cdir, listing, name, unreadable):
    kind = listing.get(name)
    if kind is None or kind == "dir":
        return None
    try:
        return read_capped(os.path.join(dirpath, name))
    except (OSError, RetroRefused, CapHit) as exc:
        unreadable.append({"path": cdir + "/" + name, "reason": reason_of(exc)})
        return None


def new_acc():
    return {
        "v_tasks_num": 0, "v_tasks_den": 0, "v_rounds_num": 0, "v_rounds_den": 0,
        "critic": {},
        "pd_num": 0, "pd_den": 0, "defects": 0, "decisions": 0,
        "merges": 0,
        "smoke_runs": {}, "smoke_red": {}, "reverts": {}, "revert_unfinished": {},
        "bug_ids": set(), "rw_typed": set(), "rw_back": set(),
        "deferred": [],
    }


def scan_task(proj, task, tdir, acc, unreadable):
    ctask = "projects/" + proj + "/.tasks/" + task
    tl = dir_listing(tdir, ctask, unreadable)

    # state.json: merge.to
    text = read_entry(tdir, ctask, tl, "state.json", unreadable)
    if text is not None:
        try:
            state = json.loads(text)
        except (ValueError, RecursionError):
            unreadable.append({"path": ctask + "/state.json", "reason": "not valid JSON"})
            state = None
        else:
            if not isinstance(state, dict):
                unreadable.append({"path": ctask + "/state.json", "reason": "not a JSON object"})
                state = None
        if state is not None:
            merge = state.get("merge")
            if isinstance(merge, dict):
                dest = merge.get("to")
                if isinstance(dest, str) and dest != "":
                    acc["merges"] += 1

    # verifier reports and DEFERRED lines
    vdir = os.path.join(tdir, "verification")
    cver = ctask + "/verification"
    vl = sub_listing(tdir, ctask, tl, "verification", unreadable)
    parsed = []
    deferred_lines = set()
    any_report = False
    for name in sorted(vl):
        if name != "verification.md" and not WAVE_RE.match(name):
            continue
        rtext = read_entry(vdir, cver, vl, name, unreadable)
        if rtext is None:
            continue
        any_report = True
        verdict = parse_verdict(rtext, VERIFY_WORDS)
        if verdict is not None:
            rnd = parse_round(rtext)
            fails = (rnd - 1) + (1 if verdict == "FAIL" else 0)
            acc["v_rounds_num"] += fails
            acc["v_rounds_den"] += rnd
            parsed.append(fails)
        for line in lines_of(rtext):
            cand = DEF_STRIP_RE.sub("", line)
            cand = DEF_TAIL_RE.sub("", cand)
            if DEF_LINE_RE.match(cand):
                deferred_lines.add(cand)
    if parsed:
        acc["v_tasks_den"] += 1
        if all(f == 0 for f in parsed):
            acc["v_tasks_num"] += 1
    if any_report:
        acc["deferred"].append((task, len(deferred_lines)))

    # critic stages
    kdir = os.path.join(tdir, "critique")
    ccrit = ctask + "/critique"
    kl = sub_listing(tdir, ctask, tl, "critique", unreadable)
    stages = {}
    for name in sorted(kl):
        if name == "critique.md":
            stages.setdefault("plan", {"main": None, "copies": []})["main"] = name
        elif ROUND_COPY_RE.match(name):
            stages.setdefault("plan", {"main": None, "copies": []})["copies"].append(name)
        elif name.endswith(".md") and STAGE_RE.match(name[:-3]):
            stages.setdefault(name[:-3], {"main": None, "copies": []})["main"] = name
    for stage in sorted(stages):
        info = stages[stage]
        if info["main"] is None:
            continue
        mtext = read_entry(kdir, ccrit, kl, info["main"], unreadable)
        if mtext is None:
            continue
        verdict = parse_verdict(mtext, CRITIC_WORDS)
        if verdict is None:
            continue
        rounds = parse_round(mtext)
        for cname in info["copies"]:
            ctext = read_entry(kdir, ccrit, kl, cname, unreadable)
            if ctext is not None:
                rounds = max(rounds, parse_round(ctext))
        fails = (rounds - 1) + (1 if verdict == "FAIL" else 0)
        slot = acc["critic"].setdefault(stage, [0, 0])
        slot[0] += fails
        slot[1] += rounds

    # plan defects and decisions
    edir = os.path.join(tdir, "execution")
    cexe = ctask + "/execution"
    el = sub_listing(tdir, ctask, tl, "execution", unreadable)
    etext = read_entry(edir, cexe, el, "executor-log.md", unreadable)
    if etext is not None:
        acc["pd_den"] += 1
        hits = 0
        for line in lines_of(etext):
            if DEFECT_RE.match(line):
                hits += 1
        acc["defects"] += hits
        if hits:
            acc["pd_num"] += 1
    dtext = read_entry(edir, cexe, el, "decisions.md", unreadable)
    if dtext is not None:
        ids = set()
        for line in lines_of(dtext):
            m = DECISION_RE.match(line)
            if m:
                ids.add(m.group(1))
        acc["decisions"] += len(ids)


def parse_card(text, stem):
    lines = lines_of(text)
    marks = [i for i, line in enumerate(lines) if line.strip() == "---"]
    if len(marks) < 2:
        return None
    front = {}
    for line in lines[marks[0] + 1:marks[1]]:
        m = FRONT_KEY_RE.match(line)
        if m:
            front[m.group(1)] = m.group(2).strip().strip("\"'")
    cid = short(front.get("id") or stem, 120)
    ctype = front.get("type", "")
    moves = []
    inside = False
    for line in lines[marks[1] + 1:]:
        if inside:
            if HEADING_RE.match(line):
                inside = False
                continue
            m = LOG_RE.match(line)
            if m:
                moves.append((m.group(1), m.group(2)))
        elif re.match(r"^##\s+Log\b", line):
            inside = True
    return cid, ctype, moves


def scan_card_dir(cards, dirpath, cdir, acc, unreadable):
    for name in sorted(cards):
        if not name.endswith(".md") or name.startswith("."):
            continue
        text = read_entry(dirpath, cdir, cards, name, unreadable)
        if text is None:
            continue
        card = parse_card(text, name[:-3])
        if card is None:
            continue
        cid, ctype, moves = card
        if ctype == "bug":
            acc["bug_ids"].add(cid)
        elif ctype == "rework":
            acc["rw_typed"].add(cid)
        for frm, to in moves:
            if frm in STATUS_ORDER and to in STATUS_ORDER:
                if STATUS_ORDER.index(to) < STATUS_ORDER.index(frm):
                    acc["rw_back"].add(cid)


def scan_cards(proj, proj_dir, pl, tasks, acc, unreadable):
    cproj = "projects/" + proj
    bl = sub_listing(proj_dir, cproj, pl, "board", unreadable)
    cards = sub_listing(os.path.join(proj_dir, "board"), cproj + "/board", bl, "cards", unreadable)
    scan_card_dir(cards, os.path.join(proj_dir, "board", "cards"), cproj + "/board/cards", acc, unreadable)
    tasks_dir = os.path.join(proj_dir, ".tasks")
    for task in tasks:
        tdir = os.path.join(tasks_dir, task)
        ctask = cproj + "/.tasks/" + task
        tl = dir_listing(tdir, ctask, unreadable)
        tbl = sub_listing(tdir, ctask, tl, "board", unreadable)
        tcards = sub_listing(os.path.join(tdir, "board"), ctask + "/board", tbl, "cards", unreadable)
        scan_card_dir(tcards, os.path.join(tdir, "board", "cards"), ctask + "/board/cards", acc, unreadable)


def add_count(bucket, ident, cit):
    cur = bucket.get(ident)
    if cur is None or cit < cur:
        bucket[ident] = cit


def scan_reports(proj, proj_dir, pl, acc, unreadable):
    cproj = "projects/" + proj
    nl = sub_listing(proj_dir, cproj, pl, ".night", unreadable)
    night = os.path.join(proj_dir, ".night")
    for date in sorted(nl):
        if nl[date] != "dir" or date.startswith(".") or date.startswith("_"):
            continue
        cdate = cproj + "/.night/" + date
        dl = dir_listing(os.path.join(night, date), cdate, unreadable)
        text = read_entry(os.path.join(night, date), cdate, dl, "report.md", unreadable)
        if text is None:
            continue
        cpath = cdate + "/report.md"
        for n, line in enumerate(lines_of(text), 1):
            m = SMOKE_RE.match(line)
            if m:
                ident = short(m.group(1), 120)
                if m.group(2) in ("green", "RED"):
                    add_count(acc["smoke_runs"], ident, (cpath, n))
                if m.group(2) == "RED":
                    add_count(acc["smoke_red"], ident, (cpath, n))
                continue
            m = REVERT_RE.match(line)
            if m:
                ident = short(m.group(1), 120)
                if m.group(2) == "done":
                    add_count(acc["reverts"], ident, (cpath, n))
                else:
                    add_count(acc["revert_unfinished"], ident, (cpath, n))


def min_cit(bucket):
    best = None
    for cit in bucket.values():
        best = cit_min(best, cit)
    return best


def render_cit(cit):
    if cit is None:
        return None
    return cit[0] + ":" + str(cit[1])


def project_entry(proj, acc):
    ids_back = acc["rw_back"]
    ids_typed = acc["rw_typed"]
    per_task = [{"task": t, "count": c} for t, c in sorted(acc["deferred"])]
    smoke_cits = {
        "smoke_runs": min_cit(acc["smoke_runs"]),
        "smoke_red": min_cit(acc["smoke_red"]),
        "reverts": min_cit(acc["reverts"]),
        "revert_unfinished": min_cit(acc["revert_unfinished"]),
    }
    return {
        "project": proj,
        "verifier": {
            "tasks": rate(acc["v_tasks_num"], acc["v_tasks_den"]),
            "rounds": rate(acc["v_rounds_num"], acc["v_rounds_den"]),
        },
        "critic": dict((s, rate(v[0], v[1])) for s, v in sorted(acc["critic"].items())),
        "plan_defects": {
            "tasks": rate(acc["pd_num"], acc["pd_den"]),
            "defects": acc["defects"],
            "decisions": acc["decisions"],
        },
        "smoke": {
            "merges": acc["merges"],
            "smoke_runs": len(acc["smoke_runs"]),
            "smoke_red": len(acc["smoke_red"]),
            "reverts": len(acc["reverts"]),
            "revert_unfinished": len(acc["revert_unfinished"]),
            "smoke_red_rate": rate(len(acc["smoke_red"]), len(acc["smoke_runs"])),
            "revert_rate": rate(len(acc["reverts"]), acc["merges"]),
            "citations": dict((k, render_cit(v)) for k, v in smoke_cits.items()),
        },
        "owner_found_defects": {"count": len(acc["bug_ids"]), "ids": sorted(acc["bug_ids"])},
        "deferred": {"per_task": per_task, "total": sum(c for _, c in acc["deferred"])},
        "rework": {
            "typed": len(ids_typed),
            "stepped_back": len(ids_back),
            "ids": sorted(ids_typed | ids_back),
        },
        "_cits": smoke_cits,
    }


def build_overall(entries):
    tot = {"v_tn": 0, "v_td": 0, "v_rn": 0, "v_rd": 0, "pd_n": 0, "pd_d": 0, "defects": 0,
           "decisions": 0, "merges": 0, "runs": 0, "red": 0, "reverts": 0, "unfinished": 0,
           "bugs": 0, "typed": 0, "back": 0, "deferred": 0}
    critic = {}
    cits = {"smoke_runs": None, "smoke_red": None, "reverts": None, "revert_unfinished": None}
    for e in entries:
        tot["v_tn"] += e["verifier"]["tasks"]["num"]
        tot["v_td"] += e["verifier"]["tasks"]["den"]
        tot["v_rn"] += e["verifier"]["rounds"]["num"]
        tot["v_rd"] += e["verifier"]["rounds"]["den"]
        for stage, r in e["critic"].items():
            slot = critic.setdefault(stage, [0, 0])
            slot[0] += r["num"]
            slot[1] += r["den"]
        tot["pd_n"] += e["plan_defects"]["tasks"]["num"]
        tot["pd_d"] += e["plan_defects"]["tasks"]["den"]
        tot["defects"] += e["plan_defects"]["defects"]
        tot["decisions"] += e["plan_defects"]["decisions"]
        sm = e["smoke"]
        tot["merges"] += sm["merges"]
        tot["runs"] += sm["smoke_runs"]
        tot["red"] += sm["smoke_red"]
        tot["reverts"] += sm["reverts"]
        tot["unfinished"] += sm["revert_unfinished"]
        for k in cits:
            cits[k] = cit_min(cits[k], e["_cits"][k])
        tot["bugs"] += e["owner_found_defects"]["count"]
        tot["typed"] += e["rework"]["typed"]
        tot["back"] += e["rework"]["stepped_back"]
        tot["deferred"] += e["deferred"]["total"]
    return {
        "verifier": {"tasks": rate(tot["v_tn"], tot["v_td"]), "rounds": rate(tot["v_rn"], tot["v_rd"])},
        "critic": dict((s, rate(v[0], v[1])) for s, v in sorted(critic.items())),
        "plan_defects": {"tasks": rate(tot["pd_n"], tot["pd_d"]), "defects": tot["defects"],
                         "decisions": tot["decisions"]},
        "smoke": {
            "merges": tot["merges"],
            "smoke_runs": tot["runs"],
            "smoke_red": tot["red"],
            "reverts": tot["reverts"],
            "revert_unfinished": tot["unfinished"],
            "smoke_red_rate": rate(tot["red"], tot["runs"]),
            "revert_rate": rate(tot["reverts"], tot["merges"]),
            "citations": dict((k, render_cit(v)) for k, v in cits.items()),
        },
        "owner_found_defects": {"count": tot["bugs"]},
        "deferred": {"total": tot["deferred"]},
        "rework": {"typed": tot["typed"], "stepped_back": tot["back"]},
    }


def main():
    label = "projects"
    root = None
    for lab, val in roots_from_env():
        if lab == "projects":
            root = val
    unreadable = []
    projects = []
    if root:
        if secret_path(root):
            unreadable.append({"path": label, "reason": "secret path"})
        else:
            try:
                for name, kind in list_dir(root):
                    if kind == "dir":
                        projects.append(name)
            except FileNotFoundError:
                pass
            except OSError as exc:
                unreadable.append({"path": label, "reason": reason_of(exc)})
    projects = sorted(projects)

    entries = []
    for proj in projects:
        proj_dir = os.path.join(root, proj)
        cproj = label + "/" + proj
        acc = new_acc()
        pl = dir_listing(proj_dir, cproj, unreadable)
        tl = sub_listing(proj_dir, cproj, pl, ".tasks", unreadable)
        tasks = [n for n in sorted(tl)
                 if tl[n] == "dir" and not n.startswith("_") and not n.startswith(".")]
        tasks_dir = os.path.join(proj_dir, ".tasks")
        for task in tasks:
            scan_task(proj, task, os.path.join(tasks_dir, task), acc, unreadable)
        scan_cards(proj, proj_dir, pl, tasks, acc, unreadable)
        scan_reports(proj, proj_dir, pl, acc, unreadable)
        entries.append(project_entry(proj, acc))

    unique = dict(((u["path"], u["reason"]), u) for u in unreadable)
    unreadable = [unique[k] for k in sorted(unique)]
    overall = build_overall(entries)
    for e in entries:
        del e["_cits"]
    frag = {
        "schema": 1,
        "definitions": DEFINITIONS,
        "overall": overall,
        "projects": entries,
        "deferred": [],
        "unreadable": unreadable,
    }
    write_fragment(sys.argv[1], "quality", frag)


main()
PYEOF
  retro_py "$PY" "$1"
}
