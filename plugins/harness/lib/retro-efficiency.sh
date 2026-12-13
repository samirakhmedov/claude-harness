# shellcheck shell=bash
# Efficiency collector of the retro entry: eleven efficiency figures per project and overall, computed from
# the usage fragment, the per-launch streams, the driver logs, the critique files and the card plan files.
# Sourced by bin/harness-retro as lib/retro-efficiency.sh; never executed. Bash 3.2 compatible,
# Python 3.9 standard library only. Does no work when sourced.
#
# Bash function:
#   retro_collect_efficiency <out_dir>   reads <out_dir>/usage.json and writes efficiency.json into <out_dir>
#                                        through write_fragment; returns 0 whenever the fragment was written,
#                                        also when usage.json is absent, unreadable or not schema 1 (the
#                                        figures that need it then carry state no-usage-fragment).
#
# Python-only names defined by the module text: MAX_BYTES, STREAM_SUFFIXES, PRICE_FIELDS, PRICE_ENV,
# ROLE_SPELLING, TOOL_NAME, SIX, NINE, LARGE_CHARS, SIZE_USD, SIZE_SOURCE, CapHit, ZstdFailed and the read,
# price, discover, launch, figure and project-scan helpers. The helpers of retro-common.sh (open_ro, list_dir,
# read_text, decimal_sum, decimal_text, short, secret_path, roots_from_env, write_fragment, RetroRefused) are
# prepended by retro_py and are not redefined here.
#
# Reads only: <out_dir>/usage.json, stage streams and card streams below each project of the projects root,
# driver.log files, .tasks/<task>/critique/*.md, .tasks/<task>/plan/decomposition.json and materialized.json,
# and the price file named by the variable HARNESS_RETRO_PRICES. Sealed per-launch files are decompressed
# through the zstd command line tool, given as an argument list with the already opened file as its input; no
# path reaches a command. Paths named inside a stream are counted, never stored and never opened. Nothing is
# written but the fragment. The fragment stores sums, counts, names, token counts and decimal strings only;
# no file line, no tool output text and no absolute path is stored.
#
# Fragment keys (17): cache_read_ratio, constants, cost_per_card_size, critic_iterations, deferred,
# discarded_work, inputs, labels, large_outputs, opus_roles, prefix_cost, prefix_misses, repeated_reads,
# schema, tier_share, unreadable, usage_limit_idle. Every figure has state, reason, projects (one row per
# project) and overall. A missing input leaves the value null with its reason; it never becomes zero.

retro_collect_efficiency() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
import calendar
import shutil
import time
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP, getcontext

MAX_BYTES = 256 * 1024 * 1024
STREAM_SUFFIXES = (".stdout.jsonl", ".stdout.jsonl.zst")
ZST_SUFFIX = ".zst"
PRICE_FIELDS = ("input", "output", "cache_read", "cache_write")
PRICE_ENV = "HARNESS_RETRO_PRICES"
REASON_ABSENT = "HARNESS_RETRO_PRICES is unset or empty"
REASON_INVALID = "price file unreadable or invalid"
RUN_CARD = "run-card"
ROLE_SPELLING = re.compile(r"^([A-Za-z0-9_.-]{1,64}:)?[A-Za-z0-9_.-]{1,64}$")
TOOL_NAME = re.compile(r"^[A-Za-z0-9_.:-]{1,64}$")
CRITICS = ("fl-critic", "wf-critique")
DECOMPOSER = ("fl-decomposer",)
TIERS = ("opus", "sonnet", "haiku", "other")
SIX = Decimal("0.000001")
NINE = Decimal("0.000000001")
MILLION = Decimal(1000000)
LARGE_CHARS = 40000
SIZE_USD = {"S": "1.00", "M": "3.00", "L": "8.00"}
SIZE_SOURCE = "plugins/harness/bin/harness-project:1053"
SIZE_KEYS = ("S", "M", "L", "unsized")
RE_SMOKE = re.compile(r"^\S+ SMOKE (\S+): RED")
RE_REVERT = re.compile(r"^\S+ REVERT (\S+): (done|NOT DONE|FAILED)")
RE_USAGE_WAIT = re.compile(r"waiting for usage limit until (\S+)")
RE_VERDICT = re.compile(r"Verdict:\s*PASS\b")
RE_ROUND = re.compile(r"round\s+([0-9]{1,6})", re.IGNORECASE)
DEC_TEXT = re.compile(r"[0-9]+(\.[0-9]+)?")
TOKEN_KEYS = ("input_tokens", "cache_creation_tokens", "cache_read_tokens")

LABELS = {
    "tier_share": ("share of cost (usage models rows) and of input-side tokens (input + cache creation + "
                   "cache read, usage steps rows) per model tier opus, sonnet, haiku and other"),
    "opus_roles": ("messages and input-side tokens per model tier for critic agents (fl-critic, wf-critique) "
                   "and the decomposer agent (fl-decomposer), with the opus share of each group"),
    "cache_read_ratio": ("cache read tokens divided by input + cache creation + cache read tokens, from the "
                         "usage steps rows"),
    "prefix_misses": ("launches whose first top-level message read nothing from the cache, plus top-level "
                      "messages that read nothing from the cache after an earlier one of the launch did, "
                      "divided by launches"),
    "prefix_cost": ("input-side tokens of the first top-level message of each launch and its cost at list "
                    "prices per million tokens"),
    "critic_iterations": ("critique rounds divided by critique files that carry the line Verdict: PASS, from "
                          ".tasks/<task>/critique/*.md"),
    "discarded_work": ("input-side tokens of reverted cards and of failed launches, each launch counted "
                       "once, with the ledger cost of the reverted cards"),
    "large_outputs": ("tool results whose text length reaches threshold_chars, with the count per tool "
                      "name; no text is kept"),
    "repeated_reads": ("Read tool calls, and files read more than once inside one launch with the extra "
                       "reads; no path is kept"),
    "usage_limit_idle": ("driver.log waits for the usage limit and their seconds, resume time minus line "
                         "time per line"),
    "cost_per_card_size": ("real cost per card size S, M, L and unsized from the spent.tsv ledger groups, "
                           "next to the fixed constants and the difference of the mean to the constant"),
}


class CapHit(Exception):
    pass


class ZstdFailed(Exception):
    pass


def tok(d, key):
    v = d.get(key, 0) if isinstance(d, dict) else 0
    if isinstance(v, bool) or not isinstance(v, int) or v < 0:
        return 0
    return v


def text_len(content):
    if isinstance(content, str):
        return len(content)
    if isinstance(content, list):
        n = 0
        for it in content:
            if isinstance(it, dict) and it.get("type") == "text" and isinstance(it.get("text"), str):
                n += len(it["text"])
        return n
    return 0


def new_stage():
    return {"seen": set()}


def new_file():
    return {"tu": {}, "pending": [], "reads": {}, "results": {}, "result": None}


def handle_line(st, fs, raw):
    if not raw.lstrip().startswith(b"{"):
        return
    try:
        obj = json.loads(raw)
    except (ValueError, RecursionError):
        return
    if not isinstance(obj, dict):
        return
    typ = obj.get("type")
    if typ == "assistant":
        msg = obj.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        if isinstance(content, list):
            for item in content:
                if not isinstance(item, dict) or item.get("type") != "tool_use":
                    continue
                tid = item.get("id")
                if not isinstance(tid, str):
                    continue
                name = item.get("name")
                if not isinstance(name, str):
                    name = None
                inp = item.get("input")
                if not isinstance(inp, dict):
                    inp = {}
                if name == "Read" and tid not in fs["reads"]:
                    fpath = inp.get("file_path")
                    if isinstance(fpath, str) and fpath:
                        fs["reads"][tid] = fpath
                if tid in fs["tu"]:
                    continue
                role = None
                if name == "Agent":
                    stype = inp.get("subagent_type")
                    if isinstance(stype, str) and ROLE_SPELLING.fullmatch(stype):
                        role = stype
                fs["tu"][tid] = (name, role)
        mid = msg.get("id") if isinstance(msg, dict) else None
        if not isinstance(mid, str) or not mid:
            return
        if mid in st["seen"]:
            return
        st["seen"].add(mid)
        model = msg.get("model")
        if not isinstance(model, str) or not model:
            model = "unknown"
        use = msg.get("usage")
        parent = obj.get("parent_tool_use_id")
        if not isinstance(parent, str) or not parent:
            parent = None
        fs["pending"].append((parent, model, tok(use, "input_tokens"),
                              tok(use, "cache_creation_input_tokens"), tok(use, "cache_read_input_tokens")))
    elif typ == "user":
        msg = obj.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        if isinstance(content, list):
            for item in content:
                if not isinstance(item, dict) or item.get("type") != "tool_result":
                    continue
                tid = item.get("tool_use_id")
                if not isinstance(tid, str) or tid in fs["results"]:
                    continue
                fs["results"][tid] = text_len(item.get("content"))
    elif typ == "result":
        fs["result"] = (obj.get("is_error"), obj.get("subtype"))


def scan_lines(readline, st, fs):
    total = 0
    while True:
        line = readline(MAX_BYTES - total + 1)
        if not line:
            break
        total += len(line)
        if total > MAX_BYTES:
            raise CapHit()
        handle_line(st, fs, line)


def read_plain(path, st, fs):
    fh = open_ro(path)
    try:
        scan_lines(fh.readline, st, fs)
    finally:
        fh.close()


def read_zst(path, st, fs):
    fh = open_ro(path)
    try:
        proc = subprocess.Popen(["zstd", "-dc"], stdin=fh, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL)
    finally:
        fh.close()
    try:
        scan_lines(proc.stdout.readline, st, fs)
    except BaseException:
        proc.kill()
        proc.stdout.close()
        proc.wait()
        raise
    proc.stdout.close()
    rc = proc.wait()
    if rc != 0:
        raise ZstdFailed("zstd exit code %d" % rc)


def read_raw(path):
    try:
        fh = open_ro(path)
        try:
            data = fh.read(MAX_BYTES + 1)
        finally:
            fh.close()
    except FileNotFoundError:
        return None, "missing"
    except RetroRefused:
        return None, "refused: not a regular file or secret path"
    except OSError as exc:
        return None, short(exc.strerror or "unreadable")
    if len(data) > MAX_BYTES:
        return None, "size cap reached"
    return data, None


def read_file(path, label, unreadable):
    data, problem = read_raw(path)
    if data is None:
        if problem != "missing":
            unreadable.append({"path": label, "reason": problem})
        return None
    return data.decode("utf-8", errors="replace")


def good_price(raw):
    if not isinstance(raw, str):
        return None
    try:
        price = Decimal(raw)
    except InvalidOperation:
        return None
    if not price.is_finite() or price < 0:
        return None
    return price


def load_prices(unreadable):
    path = os.environ.get(PRICE_ENV, "")
    if not path:
        return "absent", REASON_ABSENT, None, None, {}
    table = None
    try:
        fh = open_ro(path)
        try:
            data = fh.read(MAX_BYTES + 1)
        finally:
            fh.close()
        if len(data) <= MAX_BYTES:
            table = json.loads(data.decode("utf-8"))
    except (OSError, RetroRefused, ValueError, RecursionError):
        table = None
    prices = {}
    ok = isinstance(table, dict) and type(table.get("schema")) is int and table.get("schema") == 1
    models = table.get("models") if ok else None
    if ok and not isinstance(models, dict):
        ok = False
    if ok:
        for model in models:
            entry = models[model]
            if not isinstance(entry, dict):
                ok = False
                break
            row = {}
            for name in PRICE_FIELDS:
                price = good_price(entry.get(name))
                if price is None:
                    ok = False
                    break
                row[name] = price
            if not ok:
                break
            prices[model] = row
    if not ok:
        unreadable.append({"path": "prices", "reason": short(REASON_INVALID)})
        return "invalid", REASON_INVALID, None, None, {}
    retrieved = table.get("retrieved")
    unit = table.get("unit")
    return ("ok", None, retrieved if isinstance(retrieved, str) else None,
            unit if isinstance(unit, str) else None, prices)


def discover(proj_dir):
    out = []

    def add_streams(rel_dir, task_of, night):
        try:
            items = list_dir(os.path.join(proj_dir, rel_dir))
        except OSError:
            return
        for name, kind in items:
            if kind != "file":
                continue
            suffix = None
            for s in STREAM_SUFFIXES:
                if name.endswith(s):
                    suffix = s
                    break
            if suffix is None:
                continue
            base = re.sub(r"\.[0-9]+$", "", name[:-len(suffix)])
            if not base:
                continue
            if night and base.startswith("card-") and len(base) > 5:
                task, stage = base[5:], RUN_CARD
                is_card = True
            else:
                task, stage = task_of, base
                is_card = False
            rel = rel_dir + "/" + name
            out.append((task, stage, rel, os.path.join(proj_dir, rel), name.endswith(ZST_SUFFIX), is_card))

    for top in (".tasks", ".night"):
        try:
            level = list_dir(os.path.join(proj_dir, top))
        except OSError:
            continue
        for name, kind in level:
            if kind != "dir":
                continue
            if top == ".tasks":
                add_streams(top + "/" + name + "/execution/unattended", name, False)
            else:
                add_streams(top + "/" + name, name, True)
    out.sort(key=lambda it: it[2])
    return out


def build_record(proj, task, stage, is_card, fs):
    top = []
    grp = []
    nmsg = 0
    ntok = 0
    for parent, model, in_t, cc_t, cr_t in fs["pending"]:
        nmsg += 1
        ntok += in_t + cc_t + cr_t
        if parent is None:
            top.append((model, in_t, cc_t, cr_t))
            continue
        info = fs["tu"].get(parent)
        spelling = info[1] if info else None
        if spelling is None:
            continue
        base = spelling.split(":", 1)[-1]
        if base in CRITICS:
            group = "critic"
        elif base in DECOMPOSER:
            group = "decomposer"
        else:
            continue
        grp.append((group, spelling, model, in_t + cc_t + cr_t))
    counts = {}
    for path in fs["reads"].values():
        counts[path] = counts.get(path, 0) + 1
    repeated = 0
    extra = 0
    for n in counts.values():
        if n > 1:
            repeated += 1
            extra += n - 1
    large = 0
    large_chars = 0
    by_tool = {}
    for tid, length in fs["results"].items():
        if length < LARGE_CHARS:
            continue
        info = fs["tu"].get(tid)
        name = info[0] if info else None
        if name is None:
            name = "unknown"
        elif not TOOL_NAME.fullmatch(name):
            name = "other"
        large += 1
        large_chars += length
        by_tool[name] = by_tool.get(name, 0) + 1
    res = fs["result"]
    failed = res is None or res[0] is True or res[1] != "success"
    return {"proj": proj, "task": task, "stage": stage, "card": is_card, "top": top, "grp": grp,
            "nmsg": nmsg, "ntok": ntok, "failed": failed,
            "rd": (len(fs["reads"]), repeated, extra),
            "lg": (len(fs["results"]), large, large_chars, by_tool)}


def ratio(num, den):
    if den == 0:
        return None
    return decimal_text((Decimal(num) / Decimal(den)).quantize(SIX, rounding=ROUND_HALF_UP))


def six_text(d):
    return decimal_text(d.quantize(SIX, rounding=ROUND_HALF_UP))


def tier_of(model):
    low = model.lower()
    for t in ("opus", "sonnet", "haiku"):
        if t in low:
            return t
    return "other"


def usage_shape_ok(d):
    if not isinstance(d, dict):
        return False
    if type(d.get("schema")) is not int or d["schema"] != 1:
        return False
    for key in ("steps", "models", "ledger_groups"):
        rows = d.get(key)
        if not isinstance(rows, list):
            return False
        for r in rows:
            if not isinstance(r, dict):
                return False
    for r in d["steps"]:
        if not isinstance(r.get("project"), str) or not isinstance(r.get("model"), str):
            return False
        for k in TOKEN_KEYS:
            v = r.get(k)
            if type(v) is not int or v < 0:
                return False
    for r in d["models"]:
        if not isinstance(r.get("project"), str) or not isinstance(r.get("model"), str):
            return False
        c = r.get("cost")
        if c is not None and not (isinstance(c, str) and DEC_TEXT.fullmatch(c)):
            return False
    for r in d["ledger_groups"]:
        for k in ("project", "source", "task", "stage"):
            if not isinstance(r.get(k), str):
                return False
        t = r.get("total")
        if not (isinstance(t, str) and DEC_TEXT.fullmatch(t)):
            return False
    return True


def load_usage(unreadable):
    data, problem = read_raw(os.path.join(sys.argv[1], "usage.json"))
    if data is None:
        if problem == "missing":
            return "absent", "usage.json not found", None
        unreadable.append({"path": "usage.json", "reason": problem})
        return "unreadable", problem, None
    try:
        doc = json.loads(data.decode("utf-8"))
    except (ValueError, RecursionError):
        unreadable.append({"path": "usage.json", "reason": "not valid JSON"})
        return "unreadable", "not valid JSON", None
    if not usage_shape_ok(doc):
        return "schema-mismatch", "usage.json is not a schema 1 usage fragment", None
    return "ok", None, doc


def tier_row(mrows, srows):
    cost = dict((t, Decimal(0)) for t in TIERS)
    toks = dict((t, 0) for t in TIERS)
    state = "none" if not mrows else "priced"
    for r in mrows:
        if r["cost"] is None:
            state = "unpriced"
        else:
            cost[tier_of(r["model"])] += Decimal(r["cost"])
    for r in srows:
        toks[tier_of(r["model"])] += r["input_tokens"] + r["cache_creation_tokens"] + r["cache_read_tokens"]
    token_total = sum(toks.values())
    cost_total = sum(cost.values(), Decimal(0))
    priced = state == "priced"
    tiers = {}
    for t in TIERS:
        tiers[t] = {"cost": decimal_text(cost[t]) if priced else None,
                    "cost_share": ratio(cost[t], cost_total) if priced else None,
                    "input_side_tokens": toks[t],
                    "token_share": ratio(toks[t], token_total)}
    return {"tiers": tiers, "cost_total": decimal_text(cost_total) if priced else None,
            "cost_state": state, "token_total": token_total}


def cache_row(srows):
    i_sum = sum(r["input_tokens"] for r in srows)
    cc_sum = sum(r["cache_creation_tokens"] for r in srows)
    cr_sum = sum(r["cache_read_tokens"] for r in srows)
    den = i_sum + cc_sum + cr_sum
    return {"input_tokens": i_sum, "cache_creation_tokens": cc_sum, "cache_read_tokens": cr_sum,
            "denominator": den, "ratio": ratio(cr_sum, den)}


def role_row(recs):
    out = {}
    spellings = set()
    for gname, gkey in (("critics", "critic"), ("decomposer", "decomposer")):
        msgs = dict((t, 0) for t in TIERS)
        toks = dict((t, 0) for t in TIERS)
        for rec in recs:
            for group, spelling, model, n_tok in rec["grp"]:
                if group != gkey:
                    continue
                tier = tier_of(model)
                msgs[tier] += 1
                toks[tier] += n_tok
                spellings.add(spelling)
        n_msgs = sum(msgs.values())
        out[gname] = {"state": "ok" if n_msgs else "no-role-messages", "messages": msgs,
                      "input_side_tokens": toks,
                      "opus_share_messages": ratio(msgs["opus"], n_msgs),
                      "opus_share_tokens": ratio(toks["opus"], sum(toks.values()))}
    out["spellings"] = sorted(spellings)
    return out


def prefix_miss_row(recs):
    launches = 0
    cold = 0
    breaks = 0
    for rec in recs:
        top = rec["top"]
        if not top:
            continue
        launches += 1
        warm = False
        for idx, (_model, _in, _cc, cr_t) in enumerate(top):
            if cr_t > 0:
                warm = True
            elif idx == 0:
                cold += 1
            elif warm:
                breaks += 1
    return {"launches": launches, "cold_first": cold, "breaks": breaks,
            "miss_rate": ratio(cold + breaks, launches)}


def prefix_cost_row(recs, pstate, table):
    sizes = []
    total = Decimal(0)
    reason = None
    if pstate == "absent":
        reason = "prices-absent"
    elif pstate == "invalid":
        reason = "prices-invalid"
    for rec in recs:
        if not rec["top"]:
            continue
        model, in_t, cc_t, cr_t = rec["top"][0]
        sizes.append(in_t + cc_t + cr_t)
        if reason is None:
            price = table.get(model)
            if price is None:
                reason = "model-unpriced"
            else:
                total += (Decimal(in_t) * price["input"] + Decimal(cc_t) * price["cache_write"]
                          + Decimal(cr_t) * price["cache_read"])
    n = len(sizes)
    known = reason is None and n > 0
    usd = total / MILLION
    return {"launches": n, "tokens_total": sum(sizes),
            "tokens_min": min(sizes) if n else None, "tokens_max": max(sizes) if n else None,
            "tokens_mean": six_text(Decimal(sum(sizes)) / Decimal(n)) if n else None,
            "cost_usd": decimal_text(usd.quantize(NINE, rounding=ROUND_HALF_UP)) if known else None,
            "cost_usd_mean": (decimal_text((usd / Decimal(n)).quantize(NINE, rounding=ROUND_HALF_UP))
                              if known else None),
            "cost_reason": reason}


def large_row(recs):
    results = 0
    large = 0
    chars = 0
    by_tool = {}
    for rec in recs:
        n_res, n_large, n_chars, tools = rec["lg"]
        results += n_res
        large += n_large
        chars += n_chars
        for name in tools:
            by_tool[name] = by_tool.get(name, 0) + tools[name]
    return {"results": results, "large": large, "large_chars": chars, "by_tool": by_tool}


def reads_row(recs):
    return {"reads": sum(r["rd"][0] for r in recs), "files_repeated": sum(r["rd"][1] for r in recs),
            "extra_reads": sum(r["rd"][2] for r in recs)}


def critic_row(raw):
    return {"tasks": raw["tasks"], "critique_files": raw["files"], "pass_count": raw["passes"],
            "rounds": raw["rounds"],
            "iterations_per_pass": ratio(raw["rounds"], raw["passes"])}


def idle_row(raw):
    return {"waits": raw["waits"], "seconds": raw["seconds"]}


def size_row(items, without_cost):
    acc = dict((k, [0, Decimal(0)]) for k in SIZE_KEYS)
    for size, cost in items:
        acc[size][0] += 1
        acc[size][1] += cost
    sizes = {}
    for k in SIZE_KEYS:
        n, total = acc[k]
        const = SIZE_USD.get(k)
        mean = total / Decimal(n) if n else None
        sizes[k] = {"cards": n, "total": decimal_text(total),
                    "mean": six_text(mean) if mean is not None else None,
                    "constant": const,
                    "difference": (six_text(mean - Decimal(const))
                                   if mean is not None and const is not None else None)}
    return {"sizes": sizes, "cards_without_cost": sorted(without_cost)}


def ts_tok(text):
    try:
        return calendar.timegm(time.strptime(text, "%Y-%m-%dT%H:%M:%SZ"))
    except (ValueError, OverflowError):
        return None


def log_lines(text):
    parts = text.split("\n")
    if parts and parts[-1] == "":
        parts.pop()
    return [p[:-1] if p.endswith("\r") else p for p in parts]


def scan_idle(text, raw):
    for ln in log_lines(text):
        m = RE_USAGE_WAIT.search(ln)
        if not m:
            continue
        t0 = ts_tok(ln.split(" ", 1)[0])
        t1 = ts_tok(m.group(1))
        if t0 is None or t1 is None:
            continue
        raw["waits"] += 1
        raw["seconds"] += max(0, t1 - t0)


def scan_reverts(text, found):
    red = set()
    for ln in log_lines(text):
        m = RE_SMOKE.match(ln)
        if m:
            red.add(m.group(1))
            continue
        m = RE_REVERT.match(ln)
        if m and m.group(2) == "done" and m.group(1) in red:
            found.add(m.group(1))


def list_kind(path, want):
    try:
        return [n for n, k in list_dir(path) if k == want]
    except OSError:
        return []


def scan_project(proj, proj_dir, unreadable):
    out = {"critic": {"tasks": 0, "files": 0, "passes": 0, "rounds": 0},
           "idle": {"waits": 0, "seconds": 0}, "reverted": set(), "sizes": {}}
    base = "projects/" + proj + "/"
    tasks = list_kind(os.path.join(proj_dir, ".tasks"), "dir")
    nights = list_kind(os.path.join(proj_dir, ".night"), "dir")
    for task in tasks:
        cdir = ".tasks/" + task + "/critique"
        nfiles = 0
        npass = 0
        max_round = 0
        try:
            items = list_dir(os.path.join(proj_dir, cdir))
        except OSError:
            items = []
        for name, kind in items:
            if kind != "file" or not name.endswith(".md"):
                continue
            text = read_file(os.path.join(proj_dir, cdir, name), base + cdir + "/" + name, unreadable)
            if text is None:
                continue
            nfiles += 1
            passed = False
            for ln in text.split("\n"):
                if RE_VERDICT.match(ln):
                    passed = True
                if ln.startswith("#"):
                    for m in RE_ROUND.finditer(ln):
                        max_round = max(max_round, int(m.group(1)))
            if passed:
                npass += 1
        if nfiles:
            out["critic"]["tasks"] += 1
            out["critic"]["files"] += nfiles
            out["critic"]["passes"] += npass
            out["critic"]["rounds"] += max(nfiles, max_round)
        rel = ".tasks/" + task + "/execution/unattended/driver.log"
        text = read_file(os.path.join(proj_dir, rel), base + rel, unreadable)
        if text is not None:
            scan_idle(text, out["idle"])
    for night in nights:
        rel = ".night/" + night + "/driver.log"
        text = read_file(os.path.join(proj_dir, rel), base + rel, unreadable)
        if text is not None:
            scan_idle(text, out["idle"])
            scan_reverts(text, out["reverted"])
    for task in tasks:
        pdir = ".tasks/" + task + "/plan"
        dec_text = read_file(os.path.join(proj_dir, pdir, "decomposition.json"),
                             base + pdir + "/decomposition.json", unreadable)
        mat_text = read_file(os.path.join(proj_dir, pdir, "materialized.json"),
                             base + pdir + "/materialized.json", unreadable)
        if dec_text is None or mat_text is None:
            continue
        try:
            dec = json.loads(dec_text)
            mat = json.loads(mat_text)
        except (ValueError, RecursionError):
            dec = None
            mat = None
        cards = dec.get("cards") if isinstance(dec, dict) else None
        mapping = mat.get("cards") if isinstance(mat, dict) else None
        if not isinstance(cards, list) or not isinstance(mapping, dict):
            unreadable.append({"path": base + pdir, "reason": "plan files do not parse"})
            continue
        for card in cards:
            if not isinstance(card, dict):
                continue
            did = card.get("id")
            size = card.get("size")
            board = mapping.get(did) if isinstance(did, str) else None
            if isinstance(board, str) and size in ("S", "M", "L") and board not in out["sizes"]:
                out["sizes"][board] = size
    return out


def no_usage(reason):
    return {"state": "no-usage-fragment", "reason": reason, "projects": [], "overall": None}


def main():
    getcontext().prec = 60
    label = "projects"
    root = None
    for lab, val in roots_from_env():
        if lab == "projects":
            root = val
    deferred = []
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
            except OSError as exc:
                unreadable.append({"path": label, "reason": short(exc.strerror or "unreadable")})
    projects = sorted(projects)
    have_zstd = shutil.which("zstd") is not None
    pstate, preason, pretrieved, punit, table = load_prices(unreadable)
    ustate, ureason, usage = load_usage(unreadable)

    stages = {}
    recs = []
    scans = {}
    night_cards = {}
    for proj in projects:
        proj_dir = os.path.join(root, proj)
        night_cards[proj] = set()
        for task, stage, rel, path, zst, is_card in discover(proj_dir):
            if is_card:
                night_cards[proj].add(task)
            st = stages.get((proj, task, stage))
            if st is None:
                st = new_stage()
                stages[(proj, task, stage)] = st
            cpath = label + "/" + proj + "/" + rel
            if zst and not have_zstd:
                deferred.append("DEFERRED (tool-absent:zstd): zstd -dc " + cpath)
                continue
            fs = new_file()
            try:
                if zst:
                    read_zst(path, st, fs)
                else:
                    read_plain(path, st, fs)
            except CapHit:
                unreadable.append({"path": cpath, "reason": "size cap reached"})
                continue
            except (ZstdFailed, OSError, RetroRefused) as exc:
                unreadable.append({"path": cpath, "reason": short(getattr(exc, "strerror", None) or exc)})
                continue
            recs.append(build_record(proj, task, stage, is_card, fs))
        scans[proj] = scan_project(proj, proj_dir, unreadable)

    by_proj = dict((p, []) for p in projects)
    for rec in recs:
        by_proj[rec["proj"]].append(rec)

    def stream_figure(fn):
        rows = []
        for p in projects:
            row = fn(by_proj[p])
            row["project"] = p
            rows.append(row)
        return {"state": "ok", "reason": None, "projects": rows, "overall": fn(recs)}

    def raw_figure(fn, key, merge):
        rows = []
        total = merge([scans[p][key] for p in projects])
        for p in projects:
            row = fn(scans[p][key])
            row["project"] = p
            rows.append(row)
        return {"state": "ok", "reason": None, "projects": rows, "overall": fn(total)}

    def crit_merge(items):
        out = {"tasks": 0, "files": 0, "passes": 0, "rounds": 0}
        for it in items:
            for k in out:
                out[k] += it[k]
        return out

    def idle_merge(items):
        out = {"waits": 0, "seconds": 0}
        for it in items:
            for k in out:
                out[k] += it[k]
        return out

    # prefix cost: projects, stages, overall
    pc_rows = []
    for p in projects:
        row = prefix_cost_row(by_proj[p], pstate, table)
        row["project"] = p
        pc_rows.append(row)
    stage_keys = sorted(set((r["proj"], r["stage"]) for r in recs))
    pc_stages = []
    for p, s in stage_keys:
        row = prefix_cost_row([r for r in by_proj[p] if r["stage"] == s], pstate, table)
        row["project"] = p
        row["stage"] = s
        pc_stages.append(row)
    prefix_cost = {"state": "ok", "reason": None, "projects": pc_rows, "stages": pc_stages,
                   "overall": prefix_cost_row(recs, pstate, table)}

    opus_roles = stream_figure(role_row)
    opus_roles["roles"] = {"critics": list(CRITICS), "decomposer": list(DECOMPOSER)}
    large_outputs = stream_figure(large_row)
    large_outputs["threshold_chars"] = LARGE_CHARS

    # discarded work
    ledger_by_card = dict((p, {}) for p in projects)
    if ustate == "ok":
        for g in usage["ledger_groups"]:
            if g["project"] in ledger_by_card and g["source"] == "spent.tsv" and g["stage"] == RUN_CARD:
                slot = ledger_by_card[g["project"]]
                slot[g["task"]] = slot.get(g["task"], Decimal(0)) + Decimal(g["total"])

    def discarded_raw(p):
        rev = scans[p]["reverted"]
        r_msgs = 0
        r_tok = 0
        f_n = 0
        f_msgs = 0
        f_tok = 0
        for rec in by_proj[p]:
            if rec["card"] and rec["task"] in rev:
                r_msgs += rec["nmsg"]
                r_tok += rec["ntok"]
            elif rec["failed"]:
                f_n += 1
                f_msgs += rec["nmsg"]
                f_tok += rec["ntok"]
        ledger = Decimal(0)
        for card in rev:
            ledger += ledger_by_card[p].get(card, Decimal(0))
        return {"cards": len(rev), "r_msgs": r_msgs, "r_tok": r_tok, "f_n": f_n, "f_msgs": f_msgs,
                "f_tok": f_tok, "ledger": ledger}

    def discarded_row(raw):
        if ustate == "ok" and raw["cards"] > 0:
            cost = decimal_text(raw["ledger"])
        else:
            cost = None
        return {"reverted_cards": {"cards": raw["cards"], "messages": raw["r_msgs"],
                                   "input_side_tokens": raw["r_tok"], "ledger_cost": cost},
                "failed_launches": {"launches": raw["f_n"], "messages": raw["f_msgs"],
                                    "input_side_tokens": raw["f_tok"]},
                "input_side_tokens_total": raw["r_tok"] + raw["f_tok"]}

    d_raw = dict((p, discarded_raw(p)) for p in projects)
    d_total = {"cards": 0, "r_msgs": 0, "r_tok": 0, "f_n": 0, "f_msgs": 0, "f_tok": 0, "ledger": Decimal(0)}
    for p in projects:
        for k in d_total:
            d_total[k] += d_raw[p][k]
    d_rows = []
    for p in projects:
        row = discarded_row(d_raw[p])
        row["project"] = p
        d_rows.append(row)
    discarded_work = {"state": "ok", "reason": None, "projects": d_rows, "overall": discarded_row(d_total)}

    if ustate == "ok":
        mrows = usage["models"]
        srows = usage["steps"]
        pset = set(projects)
        tier_rows = []
        cache_rows = []
        for p in projects:
            row = tier_row([r for r in mrows if r["project"] == p], [r for r in srows if r["project"] == p])
            row["project"] = p
            tier_rows.append(row)
            row = cache_row([r for r in srows if r["project"] == p])
            row["project"] = p
            cache_rows.append(row)
        tier_share = {"state": "ok", "reason": None, "projects": tier_rows,
                      "overall": tier_row([r for r in mrows if r["project"] in pset],
                                          [r for r in srows if r["project"] in pset])}
        cache_read_ratio = {"state": "ok", "reason": None, "projects": cache_rows,
                            "overall": cache_row([r for r in srows if r["project"] in pset])}
        size_rows = []
        all_items = []
        all_without = set()
        for p in projects:
            items = []
            for card in sorted(ledger_by_card[p]):
                items.append((scans[p]["sizes"].get(card, "unsized"), ledger_by_card[p][card]))
            without = night_cards[p] - set(ledger_by_card[p])
            row = size_row(items, without)
            row["project"] = p
            size_rows.append(row)
            all_items.extend(items)
            all_without.update(without)
        cost_per_card_size = {"state": "ok", "reason": None, "projects": size_rows,
                              "overall": size_row(all_items, all_without)}
    else:
        tier_share = no_usage(ustate)
        cache_read_ratio = no_usage(ustate)
        cost_per_card_size = no_usage(ustate)

    frag = {
        "schema": 1,
        "labels": LABELS,
        "constants": dict((k, {"usd": SIZE_USD[k], "source": SIZE_SOURCE}) for k in ("S", "M", "L")),
        "inputs": {"usage_fragment": {"state": ustate, "reason": ureason},
                   "prices": {"state": pstate, "reason": preason, "retrieved": pretrieved, "unit": punit,
                              "source": PRICE_ENV}},
        "tier_share": tier_share,
        "opus_roles": opus_roles,
        "cache_read_ratio": cache_read_ratio,
        "prefix_misses": stream_figure(prefix_miss_row),
        "prefix_cost": prefix_cost,
        "critic_iterations": raw_figure(critic_row, "critic", crit_merge),
        "discarded_work": discarded_work,
        "large_outputs": large_outputs,
        "repeated_reads": stream_figure(reads_row),
        "usage_limit_idle": raw_figure(idle_row, "idle", idle_merge),
        "cost_per_card_size": cost_per_card_size,
        "deferred": sorted(deferred),
        "unreadable": sorted(unreadable, key=lambda u: (u["path"], u["reason"])),
    }
    write_fragment(sys.argv[1], "efficiency", frag)


main()
PYEOF
  retro_py "$PY" "$1"
}
