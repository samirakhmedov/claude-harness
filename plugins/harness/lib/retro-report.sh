# shellcheck shell=bash
# Report module of the retro entry: merges the seven collector fragments, ranks the failure classes, derives
# the recommendations and writes retro-metrics.json and retro.md. Sourced by bin/harness-retro as
# lib/retro-report.sh; never executed directly. Bash 3.2 compatible, Python 3.9 standard library only, one
# embedded python3 -I block run through retro_py (the shared helpers of retro-common.sh are in scope).
#
#   retro_report <fragments_dir>   reads the fragments of <fragments_dir> and writes retro-metrics.json and
#                                  retro.md into $HARNESS_RETRO_OUT, each through write_json and write_text
#                                  (temporary file, then rename); non-zero return is a failure and nothing
#                                  is written. $HARNESS_RETRO_DATE is used for the retro.md title only.
#
# Fragments read (fixed names): coverage.json usage.json failures.json quality.json git.json permissions.json efficiency.json
# An absent fragment is recorded as absent and the report is still written. A fragment that exists but is
# unreadable, larger than the read limit, not a JSON object or fails its validation rule makes the report
# fail closed. Validation: integer schema 1 for coverage, usage, quality, permissions and efficiency; a shape
# check for failures (a classes object) and git (projects object, root key, totals object). Zero fragments
# present is a failure. The optional file replay-verdicts.json (a JSON object, recommendation id to verdict
# string) is read the same bounded way; only the exact verdict string accepted marks a recommendation
# accepted, an absent, unreadable or malformed file and every other value leave it unverified.
#
# Ranking: only classes with count above 0. Per axis (cost.usd, cost.seconds, cost.owner_events) a class
# value is divided by the axis total over all classes, quantised to 6 places half up; the score is the sum
# of the three shares. Order: score descending, count descending, class id ascending. Root cause and outcome
# are read from failures.json; the module keeps no class table.
#
# Recommendation rules (threshold-free: a rule fires only when its evidence figure is present, its state is
# ok and the measured quantity is above 0; a null or non-ok figure fires nothing):
#   id                          fragment figure                                      fires when
#   fewer-opus-critic-rounds    efficiency critic_iterations.overall.rounds and      both above 0
#                               opus_roles.overall.critics.messages.opus
#   executor-tier-mix           efficiency tier_share.overall.tiers.opus             cost_share (else token_share) above 0
#   cache-stable-prefix         efficiency prefix_misses.overall cold_first + breaks above 0
#   log-truncation              efficiency large_outputs.overall.large               above 0
#   parallelism-vs-contention   failures classes device-tool-contention count        above 0
#   wave-sizing                 efficiency discarded_work.overall.input_side_tokens_total above 0
# The proposal text of a rule is fixed vocabulary. Every recommendation is written unverified unless the
# verdict file says accepted. expected_saving is a figure copied from a fragment or the text not measured.
#
# retro.md is rendered from the same object that is serialised. It holds fixed vocabulary, class ids, counts,
# decimal strings and citations; every fragment-derived string passes md_text, so a name cannot forge a table
# row, a heading or a narrative marker. The Narrative section holds the two marker lines and nothing between.

retro_report() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
from decimal import ROUND_HALF_UP, getcontext

LIMIT = 16 * 1024 * 1024
FRAGMENTS = ("coverage.json", "usage.json", "failures.json", "quality.json", "git.json",
             "permissions.json", "efficiency.json")
SCHEMA_ONE = ("coverage.json", "usage.json", "quality.json", "permissions.json", "efficiency.json")
VERDICT_FILE = "replay-verdicts.json"
ACCEPTED = "accepted"
UNVERIFIED = "unverified"
NOT_MEASURED = "not measured"
BEGIN = "<!-- retro:narrative:begin -->"
END = "<!-- retro:narrative:end -->"
SIX = Decimal("0.000001")
AXES = ("usd", "seconds", "owner_events")
OUTCOME_TEXT = {"requirement": "brief requirement", "lesson": "proposed lesson for docs/lessons.md"}
TIERS = ("opus", "sonnet", "haiku", "other")
EFF_FIGS = ("cache_read_ratio", "cost_per_card_size", "critic_iterations", "discarded_work",
            "large_outputs", "opus_roles", "prefix_cost", "prefix_misses", "repeated_reads",
            "tier_share", "usage_limit_idle")

PROPOSALS = {
    "cache-stable-prefix": "keep the stage prefix stable and smaller so more input is read from the cache",
    "executor-tier-mix": "move part of the opus executor work to a cheaper model tier",
    "fewer-opus-critic-rounds": "run fewer opus critic rounds or move critic rounds to a cheaper tier",
    "log-truncation": "truncate large tool outputs before they enter the context",
    "parallelism-vs-contention": "limit parallel runs where they contend for the same device or tool",
    "wave-sizing": "size waves smaller to reduce work discarded by reverts and failed launches",
}
SIGNALS = {
    "cache-stable-prefix": (),
    "executor-tier-mix": ("rework", "smoke", "verifier"),
    "fewer-opus-critic-rounds": ("critic", "plan_defects"),
    "log-truncation": ("deferred", "verifier"),
    "parallelism-vs-contention": ("rework", "smoke"),
    "wave-sizing": ("rework", "smoke"),
}


def no_const(text):
    raise ValueError(text)


def read_object(path, label):
    try:
        fh = open_ro(path)
    except FileNotFoundError:
        return None
    except RetroRefused:
        raise
    except OSError:
        raise RetroRefused("%s: unreadable" % label)
    try:
        data = fh.read(LIMIT + 1)
    except OSError:
        raise RetroRefused("%s: unreadable" % label)
    finally:
        fh.close()
    if len(data) > LIMIT:
        raise RetroRefused("%s: larger than the read limit" % label)
    try:
        obj = json.loads(data.decode("utf-8"), parse_float=str, parse_constant=no_const)
    except (ValueError, RecursionError):
        raise RetroRefused("%s: not valid JSON" % label)
    if not isinstance(obj, dict):
        raise RetroRefused("%s: not a JSON object" % label)
    return obj


def at(obj, *path):
    cur = obj
    for key in path:
        if not isinstance(cur, dict):
            return None
        cur = cur.get(key)
    return cur


def num(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, int):
        return Decimal(v)
    if isinstance(v, str) and DECIMAL_TOKEN.match(v.strip()):
        return Decimal(v.strip())
    return None


def pos(v):
    n = num(v)
    return n is not None and n > 0


def fig(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, str)):
        return v
    return None


def state_ok(f):
    return isinstance(f, dict) and f.get("state") == "ok" and isinstance(f.get("overall"), dict)


def md_text(v, limit=160):
    t = short(v, limit)
    return t.replace("\\", "\\\\").replace("|", "\\|").replace("`", "'").replace("<", "&lt;")


def figtext(v):
    if v is None:
        return "null"
    return md_text(v)


def validate(name, obj):
    if name in SCHEMA_ONE:
        if not (type(obj.get("schema")) is int and obj["schema"] == 1):
            raise RetroRefused("%s: schema is not 1" % name)
    if name == "failures.json":
        if not isinstance(obj.get("classes"), dict):
            raise RetroRefused("%s: no classes object" % name)
    elif name == "git.json":
        if not (isinstance(obj.get("projects"), dict) and "root" in obj
                and isinstance(obj.get("totals"), dict)):
            raise RetroRefused("%s: projects, root or totals missing" % name)
    elif name == "usage.json":
        if not isinstance(obj.get("projects"), list):
            raise RetroRefused("%s: projects is not a list" % name)
    elif name == "coverage.json":
        if not isinstance(obj.get("transcript_limit"), dict):
            raise RetroRefused("%s: transcript_limit is not an object" % name)
    elif name == "quality.json":
        if not isinstance(obj.get("overall"), dict):
            raise RetroRefused("%s: overall is not an object" % name)


def load_fragments(fdir):
    frags = {}
    for name in FRAGMENTS:
        obj = read_object(os.path.join(fdir, name), name)
        if obj is not None:
            validate(name, obj)
        frags[name] = obj
    if all(frags[n] is None for n in FRAGMENTS):
        raise RetroRefused("no fragment present in the fragments directory")
    return frags


def read_verdicts(fdir):
    try:
        obj = read_object(os.path.join(fdir, VERDICT_FILE), VERDICT_FILE)
    except Exception:
        return {}
    if obj is None:
        return {}
    return dict((k, v) for k, v in obj.items() if isinstance(v, str))


def build_classes(failures):
    raw = failures["classes"]
    entries = {}
    values = {}
    totals = dict((ax, Decimal(0)) for ax in AXES)
    for cid in sorted(raw):
        c = raw[cid]
        if not isinstance(c, dict):
            raise RetroRefused("failures.json: class %s is not an object" % short(cid))
        count = c.get("count")
        if type(count) is not int or count < 0:
            raise RetroRefused("failures.json: class %s has no valid count" % short(cid))
        outcome = c.get("outcome")
        kind = outcome.get("kind") if isinstance(outcome, dict) else None
        if kind not in ("requirement", "lesson", "no-action"):
            raise RetroRefused("failures.json: class %s has no valid outcome" % short(cid))
        reason = short(outcome.get("reason", ""))
        cost = c.get("cost") if isinstance(c.get("cost"), dict) else {}
        vals = {}
        for ax in AXES:
            n = num(cost.get(ax))
            vals[ax] = n if n is not None else Decimal(0)
            totals[ax] += vals[ax]
        cites = c.get("citations")
        by = c.get("by")
        entries[cid] = {
            "by": by if isinstance(by, dict) else {},
            "citations": [x for x in cites if isinstance(x, str)] if isinstance(cites, list) else [],
            "cost": cost,
            "count": count,
            "outcome": {"kind": kind, "reason": reason},
            "root_cause": short(c.get("root_cause", "")),
            "outcome_text": OUTCOME_TEXT.get(kind, "no action: " + reason),
        }
        values[cid] = vals
    scores = {}
    for cid in entries:
        if entries[cid]["count"] <= 0:
            continue
        score = Decimal(0)
        for ax in AXES:
            if totals[ax] > 0:
                score += (values[cid][ax] / totals[ax]).quantize(SIX, rounding=ROUND_HALF_UP)
        scores[cid] = score.quantize(SIX, rounding=ROUND_HALF_UP)
    ranking = sorted(scores, key=lambda cid: (-scores[cid], -entries[cid]["count"], cid))
    rank_of = dict((cid, i + 1) for i, cid in enumerate(ranking))
    for cid in entries:
        e = entries[cid]
        e["axes"] = dict((ax, decimal_text(values[cid][ax])) for ax in AXES)
        e["rank"] = rank_of.get(cid)
        e["score"] = decimal_text(scores[cid]) if cid in scores else None
    axis_totals = dict((ax, decimal_text(totals[ax])) for ax in AXES)
    return entries, ranking, axis_totals


def evidence(pairs):
    return dict((k, fig(v)) for k, v in pairs)


def build_recommendations(frags, classes, verdicts):
    eff = frags["efficiency.json"]
    qual = frags["quality.json"]
    git = frags["git.json"]
    found = []

    def add(rid, ev, saving):
        found.append((rid, ev, saving))

    def saving_of(name, value):
        if pos(value):
            return "%s=%s" % (name, value)
        return NOT_MEASURED

    if eff is not None:
        crit = eff.get("critic_iterations")
        roles = eff.get("opus_roles")
        if state_ok(crit) and state_ok(roles):
            opus_c = at(roles, "overall", "critics")
            rounds = at(crit, "overall", "rounds")
            msgs = at(opus_c, "messages", "opus")
            if at(opus_c, "state") == "ok" and pos(rounds) and pos(msgs):
                toks = at(opus_c, "input_side_tokens", "opus")
                add("fewer-opus-critic-rounds", evidence([
                    ("critic_iterations.iterations_per_pass", at(crit, "overall", "iterations_per_pass")),
                    ("critic_iterations.pass_count", at(crit, "overall", "pass_count")),
                    ("critic_iterations.rounds", rounds),
                    ("opus_roles.critics.messages.opus", msgs),
                    ("opus_roles.critics.opus_share_messages", at(opus_c, "opus_share_messages")),
                ]), saving_of("opus_roles.critics.input_side_tokens.opus", toks))
        tier = eff.get("tier_share")
        if state_ok(tier):
            opus_t = at(tier, "overall", "tiers", "opus")
            cshare = at(opus_t, "cost_share")
            tshare = at(opus_t, "token_share")
            if pos(cshare) or (num(cshare) is None and pos(tshare)):
                add("executor-tier-mix", evidence([
                    ("tier_share.cost_state", at(tier, "overall", "cost_state")),
                    ("tier_share.cost_total", at(tier, "overall", "cost_total")),
                    ("tier_share.opus.cost", at(opus_t, "cost")),
                    ("tier_share.opus.cost_share", cshare),
                    ("tier_share.opus.token_share", tshare),
                ]), saving_of("tier_share.opus.cost", at(opus_t, "cost")))
        miss = eff.get("prefix_misses")
        if state_ok(miss):
            cold = num(at(miss, "overall", "cold_first"))
            brk = num(at(miss, "overall", "breaks"))
            if (cold or Decimal(0)) + (brk or Decimal(0)) > 0:
                pcost = eff.get("prefix_cost")
                cache = eff.get("cache_read_ratio")
                add("cache-stable-prefix", evidence([
                    ("cache_read_ratio.ratio", at(cache, "overall", "ratio") if state_ok(cache) else None),
                    ("prefix_cost.tokens_mean", at(pcost, "overall", "tokens_mean") if state_ok(pcost) else None),
                    ("prefix_misses.breaks", at(miss, "overall", "breaks")),
                    ("prefix_misses.cold_first", at(miss, "overall", "cold_first")),
                    ("prefix_misses.launches", at(miss, "overall", "launches")),
                    ("prefix_misses.miss_rate", at(miss, "overall", "miss_rate")),
                ]), saving_of("prefix_cost.cost_usd",
                              at(pcost, "overall", "cost_usd") if state_ok(pcost) else None))
        large = eff.get("large_outputs")
        if state_ok(large) and pos(at(large, "overall", "large")):
            add("log-truncation", evidence([
                ("large_outputs.large", at(large, "overall", "large")),
                ("large_outputs.large_chars", at(large, "overall", "large_chars")),
                ("large_outputs.results", at(large, "overall", "results")),
                ("large_outputs.threshold_chars", large.get("threshold_chars")),
            ]), saving_of("large_outputs.large_chars", at(large, "overall", "large_chars")))
        disc = eff.get("discarded_work")
        if state_ok(disc) and pos(at(disc, "overall", "input_side_tokens_total")):
            ledger = at(disc, "overall", "reverted_cards", "ledger_cost")
            add("wave-sizing", evidence([
                ("discarded_work.failed_launches", at(disc, "overall", "failed_launches", "launches")),
                ("discarded_work.input_side_tokens_total", at(disc, "overall", "input_side_tokens_total")),
                ("discarded_work.reverted_cards", at(disc, "overall", "reverted_cards", "cards")),
                ("discarded_work.reverted_ledger_cost", ledger),
                ("git.reverts", at(git, "totals", "reverts")),
            ]), saving_of("discarded_work.reverted_ledger_cost", ledger)
                if pos(ledger) else saving_of("discarded_work.input_side_tokens_total",
                                              at(disc, "overall", "input_side_tokens_total")))
    contention = classes.get("device-tool-contention")
    if contention is not None and contention["count"] > 0:
        secs = contention["cost"].get("seconds")
        add("parallelism-vs-contention", evidence([
            ("failures.device-tool-contention.count", contention["count"]),
            ("failures.device-tool-contention.events", contention["cost"].get("events")),
            ("failures.device-tool-contention.seconds", secs),
        ]), saving_of("failures.device-tool-contention.seconds", secs))
    names = sorted(at(qual, "overall").keys()) if qual is not None else []
    recs = []
    for rid, ev, saving in sorted(found, key=lambda t: t[0]):
        recs.append({
            "id": rid,
            "proposal": PROPOSALS[rid],
            "evidence": ev,
            "signals": [s for s in SIGNALS[rid] if s in names],
            "expected_saving": saving,
            "status": ACCEPTED if verdicts.get(rid) == ACCEPTED else UNVERIFIED,
        })
    return recs


def coverage_block(cov):
    if cov is None:
        return {"transcript_limit": None, "projects": None, "source_states": {}}
    projects = cov.get("projects")
    states = {}
    count = None
    if isinstance(projects, dict):
        count = len(projects)
        for p in projects.values():
            srcs = at(p, "sources")
            if not isinstance(srcs, dict):
                continue
            for src, val in srcs.items():
                slot = states.setdefault(src, {"present": 0, "partial": 0, "absent": 0})
                if val in slot:
                    slot[val] += 1
    return {"transcript_limit": cov["transcript_limit"], "projects": count, "source_states": states}


def efficiency_block(eff):
    if eff is None:
        return None
    figs = {}
    for name in EFF_FIGS:
        f = eff.get(name)
        if isinstance(f, dict):
            figs[name] = {"state": f.get("state"), "reason": f.get("reason"), "overall": f.get("overall")}
        else:
            figs[name] = None
    return {"inputs": eff.get("inputs"), "figures": figs}


def build_metrics(frags, verdicts):
    classes, ranking, axis_totals = build_classes(frags["failures.json"]) if frags["failures.json"] is not None \
        else ({}, [], dict((ax, "0") for ax in AXES))
    usage = frags["usage.json"]
    qual = frags["quality.json"]
    git = frags["git.json"]
    perm = frags["permissions.json"]
    eff = frags["efficiency.json"]
    by_class = []
    for cid in ranking:
        cost = classes[cid]["cost"]
        by_class.append({"class": cid, "events": fig(cost.get("events")), "owner_events": classes[cid]["axes"]["owner_events"],
                         "rounds": fig(cost.get("rounds")), "seconds": classes[cid]["axes"]["seconds"],
                         "usd": classes[cid]["axes"]["usd"]})
    return {
        "schema": 1,
        "fragments": dict((n, "absent" if frags[n] is None else "present") for n in FRAGMENTS),
        "classes": classes,
        "ranking": ranking,
        "recommendations": build_recommendations(frags, classes, verdicts),
        "coverage": coverage_block(frags["coverage.json"]),
        "usage": {"projects": usage["projects"] if usage is not None else []},
        "quality": {"overall": qual["overall"]} if qual is not None else None,
        "git": {"root": git["root"], "totals": git["totals"]} if git is not None else None,
        "permissions": ({"totals": perm.get("totals"), "by_role": perm.get("by_role")}
                        if perm is not None else None),
        "efficiency": efficiency_block(eff),
        "cost_breakdown": {"axis_totals": axis_totals, "by_class": by_class},
    }


def row(cells):
    return "| " + " | ".join(cells) + " |"


def table(head, rows):
    out = [row(head), row(["---"] * len(head))]
    for r in rows:
        out.append(row(r))
    return out


def rate_text(r):
    if not isinstance(r, dict):
        return "null"
    return "%s/%s rate %s" % (figtext(r.get("num")), figtext(r.get("den")), figtext(r.get("rate")))


def evidence_text(ev):
    return ", ".join("%s=%s" % (md_text(k), figtext(ev[k])) for k in sorted(ev))


def render(metrics, date):
    classes = metrics["classes"]
    ranking = metrics["ranking"]
    recs = metrics["recommendations"]
    frag_state = metrics["fragments"]
    absent = [n for n in FRAGMENTS if frag_state[n] == "absent"]
    L = ["# Retro report " + md_text(date), ""]

    L.append("## Findings")
    L.append("")
    L.append("- fragments present: %d of %d" % (len(FRAGMENTS) - len(absent), len(FRAGMENTS)))
    L.append("- fragments absent: " + (", ".join(absent) if absent else "none"))
    L.append("- failure classes with occurrences: %d of %d" % (len(ranking), len(classes)))
    if ranking:
        top = classes[ranking[0]]
        L.append("- ranked first: %s (count %d, score %s)" % (md_text(ranking[0]), top["count"], top["score"]))
    n_acc = len([r for r in recs if r["status"] == ACCEPTED])
    L.append("- recommendations: %d total, %d %s, %d %s" % (len(recs), len(recs) - n_acc, UNVERIFIED, n_acc,
                                                           ACCEPTED))
    ver = at(metrics["quality"], "overall", "verifier", "tasks")
    if ver is not None:
        L.append("- verifier first-pass tasks: " + rate_text(ver))
    gt = at(metrics["git"], "totals")
    if isinstance(gt, dict):
        L.append("- git: merges %s, reverts %s, fix after done %s" % (
            figtext(gt.get("merges")), figtext(gt.get("reverts")), figtext(gt.get("fix_after_done"))))
    pt = at(metrics["permissions"], "totals")
    if isinstance(pt, dict):
        L.append("- permission denials: %s (unconfirmed %s)" % (figtext(pt.get("denials")),
                                                              figtext(pt.get("unconfirmed"))))
    L.append("")

    L.append("## Coverage")
    L.append("")
    cov = metrics["coverage"]
    tl = cov["transcript_limit"]
    if isinstance(tl, dict):
        L.append("- transcript limit: " + md_text(tl.get("statement"), 400))
        L.append("- transcript limit setting: %s, days %s, source %s" % (
            figtext(tl.get("setting")), figtext(tl.get("days")), figtext(tl.get("source"))))
    else:
        L.append("- transcript limit: not available (coverage.json absent)")
    if cov["projects"] is not None:
        L.append("- projects in coverage: %d" % cov["projects"])
    L.append("")
    L.extend(table(["fragment", "state"], [[n, frag_state[n]] for n in FRAGMENTS]))
    if cov["source_states"]:
        L.append("")
        L.extend(table(["source", "present", "partial", "absent"],
                       [[md_text(s), str(v["present"]), str(v["partial"]), str(v["absent"])]
                        for s, v in sorted(cov["source_states"].items())]))
    L.append("")

    L.append("## Ranked problems")
    L.append("")
    if ranking:
        rows = []
        for cid in ranking:
            c = classes[cid]
            rows.append([str(c["rank"]), md_text(cid), str(c["count"]), figtext(c["score"]),
                         md_text(c["root_cause"]), md_text(c["outcome_text"]),
                         "; ".join(md_text(x) for x in c["citations"])])
        L.extend(table(["rank", "class", "count", "score", "root cause", "outcome", "citations"], rows))
    else:
        L.append("- none: no failure class has a count above 0")
    L.append("")

    L.append("## Cost breakdown")
    L.append("")
    cb = metrics["cost_breakdown"]
    L.append("- axis totals over all classes: usd %s, seconds %s, owner_events %s" % (
        md_text(cb["axis_totals"]["usd"]), md_text(cb["axis_totals"]["seconds"]),
        md_text(cb["axis_totals"]["owner_events"])))
    L.append("")
    if cb["by_class"]:
        L.extend(table(["class", "usd", "seconds", "owner_events", "events", "rounds"],
                       [[md_text(b["class"]), md_text(b["usd"]), md_text(b["seconds"]),
                         md_text(b["owner_events"]), figtext(b["events"]), figtext(b["rounds"])]
                        for b in cb["by_class"]]))
        L.append("")
    uproj = [p for p in metrics["usage"]["projects"] if isinstance(p, dict)]
    if uproj:
        L.append("- the ledger total and the recomputed stage cost are two separate figures and are never summed")
        L.append("")
        urows = []
        for p in uproj:
            rec = p.get("recomputed_stage_cost")
            urows.append([figtext(p.get("project")), figtext(at(p, "ledger_total", "total")),
                          figtext(at(rec, "total")), figtext(at(rec, "state")), figtext(at(rec, "reason"))])
        L.extend(table(["project", "ledger_total", "recomputed_stage_cost", "recomputed state",
                        "recomputed reason"], urows))
    elif frag_state["usage.json"] == "absent":
        L.append("- usage.json: absent")
    else:
        L.append("- usage.json: no project rows")
    L.append("")
    eff = metrics["efficiency"]
    if eff is None:
        L.append("- efficiency.json: absent")
    else:
        figs = eff["figures"]
        tiers = at(figs.get("tier_share"), "overall", "tiers")
        if isinstance(tiers, dict):
            trows = []
            for t in TIERS:
                tv = tiers.get(t)
                trows.append([t, figtext(at(tv, "cost")), figtext(at(tv, "cost_share")),
                              figtext(at(tv, "token_share"))])
            L.extend(table(["tier", "cost", "cost share", "token share"], trows))
            L.append("")
        L.append("- cache read ratio: " + figtext(at(figs.get("cache_read_ratio"), "overall", "ratio")))
        pc = figs.get("prefix_cost")
        L.append("- prefix cost usd: %s (reason %s)" % (figtext(at(pc, "overall", "cost_usd")),
                                                        figtext(at(pc, "overall", "cost_reason"))))
        L.append("- usage limit idle seconds: " + figtext(at(figs.get("usage_limit_idle"), "overall", "seconds")))
        L.append("")
        L.extend(table(["figure", "state", "reason"],
                       [[n, figtext(at(figs.get(n), "state")), figtext(at(figs.get(n), "reason"))]
                        for n in EFF_FIGS]))
    L.append("")

    L.append("## Recommendations")
    L.append("")
    if recs:
        L.extend(table(["id", "status", "proposal", "evidence", "signals", "expected saving"],
                       [[md_text(r["id"]), md_text(r["status"]), md_text(r["proposal"]),
                         evidence_text(r["evidence"]), ", ".join(md_text(s) for s in r["signals"]),
                         md_text(r["expected_saving"])] for r in recs]))
    else:
        L.append("- none: no fragment figure supports a proposal")
    L.append("")

    L.append("## Narrative")
    L.append(BEGIN)
    L.append(END)
    return "\n".join(L) + "\n"


def main():
    getcontext().prec = 60
    fdir = sys.argv[1]
    out = os.environ.get("HARNESS_RETRO_OUT", "")
    date = os.environ.get("HARNESS_RETRO_DATE", "")
    if not out or not date:
        raise RetroRefused("HARNESS_RETRO_OUT and HARNESS_RETRO_DATE are required")
    if not os.path.isdir(out):
        raise RetroRefused("output directory missing")
    frags = load_fragments(fdir)
    verdicts = read_verdicts(fdir)
    metrics = build_metrics(frags, verdicts)
    text = render(metrics, date)
    write_json(os.path.join(out, "retro-metrics.json"), metrics)
    write_text(os.path.join(out, "retro.md"), text)


try:
    main()
except SystemExit:
    raise
except Exception as exc:
    sys.stderr.write("retro-report: %s\n" % short(exc))
    sys.exit(1)
PYEOF
  retro_py "$PY" "$1"
}
