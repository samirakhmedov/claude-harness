# shellcheck shell=bash
# Usage collector of the retro entry: tokens and API-equivalent cost per project, task, stage, step, role
# and model, plus two labelled figures per project (the ledger total and the recomputed stage cost).
# Sourced by bin/harness-retro as lib/retro-usage.sh; never executed. Bash 3.2 compatible,
# Python 3.9 standard library only. Does no work when sourced.
#
# Bash function:
#   retro_collect_usage <out_dir>   writes usage.json into <out_dir> through write_fragment; returns 0
#                                   whenever the fragment was written, even when its deferred or
#                                   unreadable lists are not empty.
#
# Python-only names defined by the module text: MAX_BYTES, STREAM_SUFFIXES, FIELDS, PRICE_ENV, LABEL_LEDGER,
# LABEL_RECOMPUTED, CapHit, ZstdFailed and the read, price, discover and accumulate helpers. The helpers of
# retro-common.sh (open_ro, list_dir, read_text, decimal_sum, decimal_text, short, secret_path,
# roots_from_env, write_fragment, RetroRefused) are prepended by retro_py and are not redefined here.
#
# Reads only: .harness/usage.tsv, .night/<date>/spent.tsv, stage streams and card streams below each
# project of the projects root, and the price file named by the variable HARNESS_RETRO_PRICES. Sealed
# per-launch files are decompressed through the zstd command line tool, given as an argument list with the
# already opened file as its input; no path reaches a command. Nothing is written but the fragment.
# The fragment stores sums, counts, names, token counts and decimal strings only; no file line is stored.
# Fragment keys: schema, labels, prices, projects, ledger_groups, stages, steps, models, deferred,
# unreadable. A missing or invalid price file leaves every cost null with its reason; it never becomes zero.

retro_collect_usage() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
import shutil
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP, getcontext

MAX_BYTES = 256 * 1024 * 1024
STREAM_SUFFIXES = (".stdout.jsonl", ".stdout.jsonl.zst")
ZST_SUFFIX = ".zst"
FIELDS = (
    ("inputTokens", "input"),
    ("outputTokens", "output"),
    ("cacheReadInputTokens", "cache_read"),
    ("cacheCreationInputTokens", "cache_write"),
)
OUT_NAMES = {
    "inputTokens": "input_tokens",
    "outputTokens": "output_tokens",
    "cacheReadInputTokens": "cache_read_tokens",
    "cacheCreationInputTokens": "cache_creation_tokens",
}
PRICE_ENV = "HARNESS_RETRO_PRICES"
LABEL_LEDGER = ("ledger total: usage.tsv rows whose stage is not run-card plus all spent.tsv rows, "
                "exact decimal sums of the stored strings")
LABEL_RECOMPUTED = ("recomputed stage cost: per session and model maximum of the token counts of the "
                    "result events, priced at list prices (see prices.retrieved)")
REASON_ABSENT = "HARNESS_RETRO_PRICES is unset or empty"
REASON_INVALID = "price file unreadable or invalid"
RUN_CARD = "run-card"
ROLE_OK = re.compile(r"[A-Za-z0-9_.-]{1,64}")
SIX = Decimal("0.000001")


class CapHit(Exception):
    pass


class ZstdFailed(Exception):
    pass


def new_stage():
    return {"launches": 0, "seen": set(), "steps": {}, "usage": {}, "rwmu": 0, "awid": 0,
            "deferred": False, "bad": False}


def new_file():
    return {"tu": {}, "pending": [], "problems": set()}


def tok(d, key):
    v = d.get(key, 0) if isinstance(d, dict) else 0
    if isinstance(v, bool) or not isinstance(v, int) or v < 0:
        return 0
    return v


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
                if not isinstance(tid, str) or tid in fs["tu"]:
                    continue
                role = None
                if item.get("name") == "Agent":
                    inp = item.get("input")
                    stype = inp.get("subagent_type") if isinstance(inp, dict) else None
                    if isinstance(stype, str) and ROLE_OK.fullmatch(stype):
                        role = stype
                fs["tu"][tid] = role
        mid = msg.get("id") if isinstance(msg, dict) else None
        if not isinstance(mid, str) or not mid:
            st["awid"] += 1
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
    elif typ == "result":
        mu = obj.get("modelUsage")
        sid = obj.get("session_id")
        if not isinstance(mu, dict) or not isinstance(sid, str) or not sid:
            st["rwmu"] += 1
            return
        sess = st["usage"].setdefault(sid, {})
        for model, tokens in mu.items():
            if not isinstance(tokens, dict):
                st["bad"] = True
                fs["problems"].add("modelUsage entry is not an object")
                continue
            slot = sess.setdefault(model, {})
            for key, _name in FIELDS:
                v = tokens.get(key, 0)
                if isinstance(v, bool) or not isinstance(v, int) or v < 0:
                    st["bad"] = True
                    fs["problems"].add("token field is not a non-negative integer")
                    continue
                if v > slot.get(key, 0):
                    slot[key] = v
                else:
                    slot.setdefault(key, 0)


def finish_file(st, fs, file_role):
    for parent, model, in_t, cc_t, cr_t in fs["pending"]:
        if parent is None:
            role = file_role
        else:
            role = fs["tu"].get(parent) or "subagent"
        slot = st["steps"].setdefault((role, model), [0, 0, 0, 0])
        slot[0] += 1
        slot[1] += in_t
        slot[2] += cc_t
        slot[3] += cr_t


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


def read_rows(path):
    fh = open_ro(path)
    try:
        data = fh.read(MAX_BYTES + 1)
    finally:
        fh.close()
    if len(data) > MAX_BYTES:
        raise CapHit()
    rows = []
    for line in data.decode("utf-8", errors="replace").split("\n"):
        line = line.rstrip("\r\n")
        if line == "":
            continue
        rows.append(line.split("\t"))
    return rows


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
            for _key, name in FIELDS:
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
                task, stage, role = base[5:], RUN_CARD, "card"
            else:
                task, stage, role = task_of, base, base
            rel = rel_dir + "/" + name
            out.append((task, stage, role, rel, os.path.join(proj_dir, rel), name.endswith(ZST_SUFFIX)))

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
    out.sort(key=lambda it: it[3])
    return out


def ledger_files(proj_dir):
    out = [("usage", ".harness/usage.tsv")]
    try:
        level = list_dir(os.path.join(proj_dir, ".night"))
    except OSError:
        level = []
    for name, kind in level:
        if kind == "dir":
            out.append(("spent", ".night/" + name + "/spent.tsv"))
    return out


def read_ledger(proj, proj_dir, unreadable, groups):
    counted = []
    spent = []
    excluded = 0
    short_rows = 0
    spent_rows = 0
    usage_counted = 0
    for kind, rel in ledger_files(proj_dir):
        try:
            rows = read_rows(os.path.join(proj_dir, rel))
        except FileNotFoundError:
            continue
        except CapHit:
            unreadable.append({"path": "projects/" + proj + "/" + rel, "reason": "size cap reached"})
            continue
        except (OSError, RetroRefused) as exc:
            unreadable.append({"path": "projects/" + proj + "/" + rel,
                               "reason": short(getattr(exc, "strerror", None) or exc)})
            continue
        for cols in rows:
            if kind == "usage":
                if len(cols) < 5:
                    short_rows += 1
                    continue
                if cols[4] == "total_cost_usd":
                    continue
                if cols[2] == RUN_CARD:
                    excluded += 1
                    continue
                usage_counted += 1
                counted.append(cols[4])
                g = groups.setdefault((proj, "usage.tsv", cols[1], cols[2]), [])
                g.append(cols[4])
            else:
                if len(cols) < 2:
                    short_rows += 1
                    continue
                spent_rows += 1
                spent.append(cols[1])
                g = groups.setdefault((proj, "spent.tsv", cols[0], RUN_CARD), [])
                g.append(cols[1])
    total, rejected = decimal_sum(counted + spent)
    return {"label": LABEL_LEDGER, "total": decimal_text(total), "usage_rows_counted": usage_counted,
            "usage_rows_excluded_run_card": excluded, "spent_rows": spent_rows,
            "rejected": rejected + short_rows}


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

    groups = {}
    ledgers = {}
    stages = {}
    for proj in projects:
        proj_dir = os.path.join(root, proj)
        ledgers[proj] = read_ledger(proj, proj_dir, unreadable, groups)
        for task, stage, frole, rel, path, zst in discover(proj_dir):
            st = stages.get((proj, task, stage))
            if st is None:
                st = new_stage()
                stages[(proj, task, stage)] = st
            st["launches"] += 1
            cpath = label + "/" + proj + "/" + rel
            if zst and not have_zstd:
                deferred.append("DEFERRED (tool-absent:zstd): zstd -dc " + cpath)
                st["deferred"] = True
                continue
            fs = new_file()
            try:
                if zst:
                    read_zst(path, st, fs)
                else:
                    read_plain(path, st, fs)
            except CapHit:
                unreadable.append({"path": cpath, "reason": "size cap reached"})
                st["bad"] = True
                continue
            except (ZstdFailed, OSError, RetroRefused) as exc:
                unreadable.append({"path": cpath, "reason": short(getattr(exc, "strerror", None) or exc)})
                st["bad"] = True
                continue
            for problem in sorted(fs["problems"]):
                unreadable.append({"path": cpath, "reason": problem})
            finish_file(st, fs, frole)

    stage_rows = []
    step_rows = []
    model_rows = []
    for key in sorted(stages):
        proj, task, stage = key
        st = stages[key]
        usage = st["usage"]
        if st["bad"]:
            state = "unreadable"
        elif st["deferred"]:
            state = "deferred-zstd"
        elif not usage:
            state = "no-model-usage"
        elif pstate != "ok":
            state = "price-missing"
        else:
            state = "priced"
            for sid in usage:
                for model in usage[sid]:
                    if model not in table:
                        state = "model-unpriced"
        cost = None
        if state == "priced":
            total = Decimal(0)
            for sid in sorted(usage):
                for model in sorted(usage[sid]):
                    for fkey, name in FIELDS:
                        total += Decimal(usage[sid][model][fkey]) * table[model][name]
            cost = (total / Decimal(1000000)).quantize(SIX, rounding=ROUND_HALF_UP)
        stage_rows.append({
            "project": proj, "task": task, "stage": stage, "step": stage, "state": state,
            "cost": decimal_text(cost) if cost is not None else None,
            "launches": st["launches"], "sessions": len(usage),
            "results_without_model_usage": st["rwmu"], "assistant_without_id": st["awid"],
        })
        for (role, model) in sorted(st["steps"]):
            v = st["steps"][(role, model)]
            step_rows.append({
                "project": proj, "task": task, "stage": stage, "step": stage, "role": role,
                "model": model, "messages": v[0], "input_tokens": v[1],
                "cache_creation_tokens": v[2], "cache_read_tokens": v[3],
            })
        if st["bad"] or st["deferred"] or not usage:
            continue
        sums = {}
        for sid in usage:
            for model in usage[sid]:
                slot = sums.setdefault(model, {})
                for fkey, _name in FIELDS:
                    slot[fkey] = slot.get(fkey, 0) + usage[sid][model].get(fkey, 0)
        for model in sorted(sums):
            mcost = None
            if state == "priced":
                mtotal = Decimal(0)
                for fkey, name in FIELDS:
                    mtotal += Decimal(sums[model][fkey]) * table[model][name]
                mcost = (mtotal / Decimal(1000000)).quantize(SIX, rounding=ROUND_HALF_UP)
            row = {"project": proj, "task": task, "stage": stage, "step": stage, "model": model,
                   "cost": decimal_text(mcost) if mcost is not None else None}
            for fkey, _name in FIELDS:
                row[OUT_NAMES[fkey]] = sums[model][fkey]
            model_rows.append(row)

    project_rows = []
    for proj in projects:
        mine = [r for r in stage_rows if r["project"] == proj]
        priced = [r for r in mine if r["state"] == "priced"]
        others = sorted(set(r["state"] for r in mine if r["state"] != "priced"))
        if not mine:
            fstate, ftotal, freason = "none", None, None
        elif not priced:
            fstate, ftotal, freason = "unpriced", None, ",".join(others)
        else:
            psum, _rej = decimal_sum([r["cost"] for r in priced])
            ftotal = decimal_text(psum)
            if others:
                fstate, freason = "incomplete", ",".join(others)
            else:
                fstate, freason = "complete", None
        project_rows.append({
            "project": proj,
            "ledger_total": ledgers[proj],
            "recomputed_stage_cost": {
                "label": LABEL_RECOMPUTED, "state": fstate, "reason": freason, "total": ftotal,
                "stages_priced": len(priced), "stages_unpriced": len(mine) - len(priced),
            },
        })

    group_rows = []
    for gkey in sorted(groups):
        gproj, gsource, gtask, gstage = gkey
        gsum, _rej = decimal_sum(groups[gkey])
        group_rows.append({"project": gproj, "source": gsource, "task": gtask, "stage": gstage,
                           "rows": len(groups[gkey]), "total": decimal_text(gsum)})

    frag = {
        "schema": 1,
        "labels": {"ledger_total": LABEL_LEDGER, "recomputed_stage_cost": LABEL_RECOMPUTED},
        "prices": {"state": pstate, "reason": preason, "retrieved": pretrieved, "unit": punit,
                   "source": PRICE_ENV},
        "projects": project_rows,
        "ledger_groups": group_rows,
        "stages": stage_rows,
        "steps": step_rows,
        "models": model_rows,
        "deferred": sorted(deferred),
        "unreadable": sorted(unreadable, key=lambda u: (u["path"], u["reason"])),
    }
    write_fragment(sys.argv[1], "usage", frag)


main()
PYEOF
  retro_py "$PY" "$1"
}
