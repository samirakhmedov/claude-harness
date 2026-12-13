# shellcheck shell=bash
# Permissions collector of the retro entry: counts permission denials per command family, role and project,
# labels each family, and lists the network hosts seen in streams and build files.
# Sourced by bin/harness-retro as lib/retro-permissions.sh; never executed. Bash 3.2 compatible,
# Python 3.9 standard library only. Does no work when sourced.
#
# Bash function:
#   retro_collect_permissions <out_dir>   writes permissions.json into <out_dir> through write_fragment;
#                                         returns 0 whenever the fragment was written, even when its
#                                         deferred or unreadable lists are not empty.
#
# Python-only names defined by the module text: MAX_BYTES, STREAM_SUFFIXES, BUILD_NAMES, BUILD_PATTERNS,
# SKIP_DIRS, MAX_DEPTH, CORRECT_BLOCK, CapHit, ZstdFailed and the scan, merge and family helpers. The
# helpers of retro-common.sh (open_ro, list_dir, read_text, short, secret_path, roots_from_env,
# write_fragment, RetroRefused) are prepended by retro_py and are not redefined here.
#
# Reads only: stage streams, card streams and role logs below each project of the projects root, plus
# the manifests of each project. Sealed per-launch files are decompressed through the zstd command line
# tool, given as an argument list with the already opened file as its input; no path reaches a command.
# The fragment stores counts, family names, role names, host names and citations only; no URL, command
# line, free text of a reason, token or file line is stored.

retro_collect_permissions() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
import fnmatch
import shlex
import shutil

MAX_BYTES = 256 * 1024 * 1024
STREAM_SUFFIXES = (".stdout.jsonl", ".stdout.jsonl.zst")
ZST_SUFFIX = ".zst"
BUILD_NAMES = (
    "package.json", "pyproject.toml", "Cargo.toml", "go.mod", "pom.xml", "gradle-wrapper.properties",
    "pubspec.yaml", "Gemfile", "Makefile", "justfile", "Dockerfile", "Podfile", "Package.swift",
)
BUILD_PATTERNS = ("requirements*.txt", "build.gradle*", "settings.gradle*", "*.sh")
SKIP_DIRS = (
    ".git", "node_modules", "build", ".gradle", "Pods", "vendor", "dist", "target",
    ".worktrees", ".tasks", ".night", ".harness",
)
MAX_DEPTH = 4
MAX_HOPS = 8

LABEL_BASIS = "labels seed owner review and never decide it"

CORRECT_BLOCK = (
    ("Bash:sudo", "privilege elevation is not allowed (hard rule 2)"),
    ("Bash:rm", "destructive removal is forbidden (hard rule 2)"),
    ("Bash:ssh", "remote shell reads keys of ~/.ssh (hard rule 1)"),
    ("Bash:git reset", "history rewrite is forbidden (hard rule 2)"),
    ("Bash:git clean", "untracked file removal is forbidden (hard rule 2)"),
    ("Bash:git push", "outward side effect needs an explicit request (hard rule 3)"),
)

FREE_TEXT_KEYS = ("decision_reason", "message")
SLIM_KEYS = ("command", "file_path", "url", "subagent_type")
AUTO_VALUES = ("no_check_in_session", "no_verdict")
OPT_VALUE = ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "-R", "--repo")

ROLE_LOG = re.compile(r"^[0-9]{8}-[0-9]{6}-(.+)-[0-9]+\.log$")
WORD_OK = re.compile(r"^[A-Za-z0-9._+-]+$")
VERB_OK = re.compile(r"^[a-z][a-z0-9-]*$")
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
TOOL_OK = re.compile(r"^[A-Za-z0-9_.:-]+$")
ROLE_OK = re.compile(r"^[A-Za-z0-9._:-]+$")
HOST_OK = re.compile(r"^[a-z0-9][a-z0-9.-]*[a-z0-9]$")
URL_RE = re.compile(r"""(?i)(?<![A-Za-z0-9])(?:https?|ssh|git)://([^\s/?#"'<>\\()`;,|&$*{}]+)""")
SCP_RE = re.compile(r"(?i)(?<![A-Za-z0-9])git@([A-Za-z0-9][A-Za-z0-9.-]*):")


class CapHit(Exception):
    pass


class ZstdFailed(Exception):
    pass


def norm_host(auth):
    a = auth.rsplit("@", 1)[-1]
    if a.startswith("["):
        end = a.find("]")
        if end < 0:
            return None
        h = a[1:end]
    else:
        h = a
        if ":" in h:
            head, tail = h.rsplit(":", 1)
            if tail == "" or tail.isdigit():
                h = head
            else:
                return None
    h = h.lower().rstrip(".")
    if not h or "." not in h or ".." in h:
        return None
    if h == "localhost" or h.startswith("127.") or h == "0.0.0.0":
        return None
    if not HOST_OK.match(h):
        return None
    return h


def hosts_in(text):
    found = set()
    for m in URL_RE.finditer(text):
        h = norm_host(m.group(1))
        if h:
            found.add(h)
    for m in SCP_RE.finditer(text):
        h = norm_host(m.group(1))
        if h:
            found.add(h)
    return sorted(found)


def slim(inp):
    out = {}
    if isinstance(inp, dict):
        for k in SLIM_KEYS:
            v = inp.get(k)
            if isinstance(v, str):
                out[k] = v
    return out


def new_local():
    return {"tu": {}, "den": {}, "hosts": []}


def local_den(loc, tid, n):
    d = loc["den"].get(tid)
    if d is None:
        d = {"tool_name": None, "tool_input": None, "auto": None, "reason_type": None,
             "agent": False, "sys": False, "confirmed": False, "line": n}
        loc["den"][tid] = d
    elif n < d["line"]:
        d["line"] = n
    return d


def handle_line(loc, raw, n):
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
        if not isinstance(content, list):
            return
        parent = obj.get("parent_tool_use_id")
        for item in content:
            if not isinstance(item, dict) or item.get("type") != "tool_use":
                continue
            tid = item.get("id")
            name = item.get("name")
            if not isinstance(tid, str) or not isinstance(name, str):
                continue
            inp = slim(item.get("input"))
            if tid not in loc["tu"]:
                loc["tu"][tid] = (name, inp, parent, n)
            text = None
            if name == "WebFetch":
                text = inp.get("url")
            elif name == "Bash":
                text = inp.get("command")
            if text:
                for h in hosts_in(text):
                    loc["hosts"].append((h, tid, n))
    elif typ == "system" and obj.get("subtype") == "permission_denied":
        for k in FREE_TEXT_KEYS:
            obj.pop(k, None)
        tid = obj.get("tool_use_id")
        if not isinstance(tid, str):
            return
        d = local_den(loc, tid, n)
        d["sys"] = True
        rt = obj.get("decision_reason_type")
        if isinstance(rt, str) and d["reason_type"] is None:
            d["reason_type"] = short(rt, 40)
        if isinstance(obj.get("agent_id"), str):
            d["agent"] = True
        tn = obj.get("tool_name")
        if isinstance(tn, str) and d["tool_name"] is None:
            d["tool_name"] = tn
    elif typ == "result":
        pd = obj.get("permission_denials")
        if not isinstance(pd, list):
            return
        for entry in pd:
            if not isinstance(entry, dict):
                continue
            tid = entry.get("tool_use_id")
            if not isinstance(tid, str):
                continue
            d = local_den(loc, tid, n)
            d["confirmed"] = True
            tn = entry.get("tool_name")
            if isinstance(tn, str):
                d["tool_name"] = tn
            if "tool_input" in entry:
                d["tool_input"] = slim(entry.get("tool_input"))
            auto = entry.get("auto_mode_unchecked")
            if auto not in (None, False, ""):
                d["auto"] = short(auto, 40)


def scan_lines(readline):
    loc = new_local()
    total = 0
    n = 0
    while True:
        line = readline(MAX_BYTES - total + 1)
        if not line:
            break
        total += len(line)
        if total > MAX_BYTES:
            raise CapHit()
        n += 1
        handle_line(loc, line, n)
    return loc


def read_plain(path):
    fh = open_ro(path)
    try:
        return scan_lines(fh.readline)
    finally:
        fh.close()


def read_zst(path):
    fh = open_ro(path)
    try:
        proc = subprocess.Popen(["zstd", "-dc"], stdin=fh, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL)
    finally:
        fh.close()
    try:
        loc = scan_lines(proc.stdout.readline)
    except BaseException:
        proc.kill()
        proc.stdout.close()
        proc.wait()
        raise
    proc.stdout.close()
    rc = proc.wait()
    if rc != 0:
        raise ZstdFailed("zstd exit code %d" % rc)
    return loc


def resolve_role(tu_map, tid, agent_present, file_role):
    cur = tu_map.get(tid)
    parent_seen = False
    hops = 0
    while cur is not None and hops < MAX_HOPS:
        pid = cur[2]
        if not isinstance(pid, str) or not pid:
            break
        parent_seen = True
        par = tu_map.get(pid)
        if par is None:
            break
        if par[0] == "Agent":
            st = par[1].get("subagent_type")
            if isinstance(st, str) and ROLE_OK.match(st):
                return st
        cur = par
        hops += 1
    if parent_seen or agent_present:
        return "subagent"
    return file_role


def split_words(cmd):
    try:
        return shlex.split(cmd)
    except ValueError:
        return cmd.split()


def family_of(tool_name, tool_input):
    if not isinstance(tool_name, str) or not TOOL_OK.match(tool_name):
        return "unknown"
    if tool_name != "Bash":
        return tool_name
    cmd = tool_input.get("command") if isinstance(tool_input, dict) else None
    words = split_words(cmd) if isinstance(cmd, str) else []
    while words and ASSIGN.match(words[0]):
        words.pop(0)
    if not words:
        return "Bash"
    base = words[0].rsplit("/", 1)[-1]
    if not WORD_OK.match(base):
        return "Bash"
    fam = "Bash:" + base
    if base in ("git", "gh"):
        rest = words[1:]
        i = 0
        verb = None
        while i < len(rest):
            w = rest[i]
            if w.startswith("-"):
                i += 2 if w in OPT_VALUE else 1
                continue
            verb = w
            break
        if verb is not None and VERB_OK.match(verb):
            fam = fam + " " + verb
    return fam


def reads_secret(tool_input):
    if not isinstance(tool_input, dict):
        return False
    words = []
    cmd = tool_input.get("command")
    if isinstance(cmd, str):
        words.extend(split_words(cmd))
    fp = tool_input.get("file_path")
    if isinstance(fp, str):
        words.append(fp)
    for w in words:
        if secret_path(w) or secret_path(w.split("=", 1)[-1]):
            return True
    return False


def label_of(fam, g):
    for entry, basis in CORRECT_BLOCK:
        if fam == entry or fam.startswith(entry + " "):
            return "correct-block", basis
    if reads_secret(g["tool_input"]):
        return "correct-block", "reads a secret path (hard rule 1)"
    if g["auto"] is not None:
        return "legitimate-need", "auto mode did not check the call"
    if g["reason_type"] in ("rule", "hook") or not g["sys"]:
        return "correct-block", "an explicit rule or hook refused the call"
    return "legitimate-need", "no rule or hook judged the call wrong"


def discover_streams(proj, proj_dir):
    out = []

    def add_streams(rel_dir):
        full = os.path.join(proj_dir, rel_dir)
        try:
            items = list_dir(full)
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
            role = "card" if base.startswith("card-") else base
            rel = rel_dir + "/" + name
            out.append((proj, rel, os.path.join(proj_dir, rel), name.endswith(ZST_SUFFIX), role))

    for top in (".tasks", ".night"):
        try:
            level = list_dir(os.path.join(proj_dir, top))
        except OSError:
            continue
        for name, kind in level:
            if kind != "dir":
                continue
            if top == ".tasks":
                add_streams(top + "/" + name + "/execution/unattended")
            else:
                add_streams(top + "/" + name)
    logs_rel = ".harness/logs"
    try:
        items = list_dir(os.path.join(proj_dir, logs_rel))
    except OSError:
        items = []
    for name, kind in items:
        if kind != "file":
            continue
        m = ROLE_LOG.match(name)
        if m is None:
            continue
        rel = logs_rel + "/" + name
        out.append((proj, rel, os.path.join(proj_dir, rel), False, m.group(1)))
    return out


def is_build_name(name):
    if name in BUILD_NAMES:
        return True
    for p in BUILD_PATTERNS:
        if fnmatch.fnmatchcase(name, p):
            return True
    return False


def discover_build_files(proj_dir):
    out = []
    stack = [(proj_dir, "", 0)]
    while stack:
        cur, rel, depth = stack.pop()
        try:
            items = list_dir(cur, proj_dir)
        except OSError:
            continue
        for name, kind in items:
            if kind == "dir":
                if name in SKIP_DIRS or depth + 1 > MAX_DEPTH:
                    continue
                stack.append((os.path.join(cur, name), rel + name + "/", depth + 1))
            elif kind == "file" and is_build_name(name):
                out.append(rel + name)
    return sorted(out)


def main():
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

    items = []
    for proj in projects:
        items.extend(discover_streams(proj, os.path.join(root, proj)))
    items.sort(key=lambda it: (it[0], it[1]))

    den = {}
    host_acc = {}

    def add_host(key, ident, cit):
        e = host_acc.get(key)
        if e is None:
            e = {"ids": set(), "cit": cit}
            host_acc[key] = e
        e["ids"].add(ident)
        if cit < e["cit"]:
            e["cit"] = cit

    for proj, rel, path, zst, frole in items:
        cpath = label + "/" + proj + "/" + rel
        if zst and not have_zstd:
            deferred.append("DEFERRED (tool-absent:zstd): zstd -dc " + cpath)
            continue
        try:
            loc = read_zst(path) if zst else read_plain(path)
        except CapHit:
            unreadable.append({"path": cpath, "reason": "size cap reached"})
            continue
        except ZstdFailed as exc:
            unreadable.append({"path": cpath, "reason": short(exc)})
            continue
        except (OSError, RetroRefused) as exc:
            unreadable.append({"path": cpath, "reason": short(getattr(exc, "strerror", None) or exc)})
            continue
        for tid in sorted(loc["den"]):
            d = loc["den"][tid]
            tu = loc["tu"].get(tid)
            if tu is not None:
                if d["tool_name"] is None:
                    d["tool_name"] = tu[0]
                if d["tool_input"] is None:
                    d["tool_input"] = tu[1]
            cit = cpath + ":" + str(d["line"])
            role = resolve_role(loc["tu"], tid, d["agent"], frole)
            g = den.get((proj, tid))
            if g is None:
                g = {"tool_name": None, "tool_input": None, "auto": None, "reason_type": None,
                     "sys": False, "confirmed": False, "cit": cit, "role": role}
                den[(proj, tid)] = g
            for k in ("tool_name", "tool_input", "auto", "reason_type"):
                if g[k] is None and d[k] is not None:
                    g[k] = d[k]
            g["sys"] = g["sys"] or d["sys"]
            g["confirmed"] = g["confirmed"] or d["confirmed"]
            if cit < g["cit"]:
                g["cit"] = cit
                g["role"] = role
        for h, tid, n in loc["hosts"]:
            add_host((h, proj, "stream"), tid, cpath + ":" + str(n))

    for proj in projects:
        proj_dir = os.path.join(root, proj)
        for rel in discover_build_files(proj_dir):
            cpath = label + "/" + proj + "/" + rel
            try:
                text = read_text(os.path.join(proj_dir, rel))
            except (OSError, RetroRefused) as exc:
                unreadable.append({"path": cpath, "reason": short(getattr(exc, "strerror", None) or exc)})
                continue
            for n, line in enumerate(text.split("\n"), 1):
                for h in hosts_in(line):
                    add_host((h, proj, "build-file"), (rel, n), cpath + ":" + str(n))

    fam_info = {}
    rows = {}
    by_role = {}
    by_project = {}
    tally = {"no_check_in_session": 0, "no_verdict": 0}
    unconfirmed = 0
    for key in sorted(den):
        g = den[key]
        proj = key[0]
        fam = family_of(g["tool_name"], g["tool_input"])
        lab, basis = label_of(fam, g)
        fam_info.setdefault(fam, []).append((lab, basis))
        rk = (proj, g["role"], fam)
        r = rows.get(rk)
        if r is None:
            r = {"project": proj, "role": g["role"], "family": fam, "count": 0,
                 "decision_reason_types": set(), "auto_mode_unchecked": set(),
                 "unconfirmed": 0, "citation": g["cit"]}
            rows[rk] = r
        r["count"] += 1
        if g["reason_type"] is not None:
            r["decision_reason_types"].add(g["reason_type"])
        if g["auto"] is not None:
            r["auto_mode_unchecked"].add(g["auto"])
            if g["auto"] in AUTO_VALUES:
                tally[g["auto"]] += 1
        if not g["confirmed"]:
            r["unconfirmed"] += 1
            unconfirmed += 1
        if g["cit"] < r["citation"]:
            r["citation"] = g["cit"]
        by_role[g["role"]] = by_role.get(g["role"], 0) + 1
        by_project[proj] = by_project.get(proj, 0) + 1

    families = []
    for fam in sorted(fam_info):
        entries = fam_info[fam]
        labels = set(e[0] for e in entries)
        if labels == set(["correct-block"]):
            lab, basis = "correct-block", entries[0][1]
        elif "correct-block" in labels:
            lab, basis = "legitimate-need", "mixed: at least one denial was a legitimate need"
        else:
            lab, basis = "legitimate-need", entries[0][1]
        families.append({"family": fam, "count": len(entries), "label": lab, "basis": short(basis)})

    row_list = []
    for rk in sorted(rows):
        r = rows[rk]
        r["decision_reason_types"] = sorted(r["decision_reason_types"])
        r["auto_mode_unchecked"] = sorted(r["auto_mode_unchecked"])
        row_list.append(r)

    host_list = []
    for hk in sorted(host_acc):
        e = host_acc[hk]
        host_list.append({"host": hk[0], "project": hk[1], "kind": hk[2],
                          "count": len(e["ids"]), "citation": e["cit"]})

    frag = {
        "schema": 1,
        "label_basis": LABEL_BASIS,
        "totals": {"denials": len(den), "unconfirmed": unconfirmed,
                   "auto_mode_unchecked": {"no_check_in_session": tally["no_check_in_session"],
                                           "no_verdict": tally["no_verdict"]}},
        "families": families,
        "by_role": [{"role": k, "count": by_role[k]} for k in sorted(by_role)],
        "by_project": [{"project": k, "count": by_project[k]} for k in sorted(by_project)],
        "rows": row_list,
        "hosts": host_list,
        "deferred": sorted(deferred),
        "unreadable": sorted(unreadable, key=lambda u: (u["path"], u["reason"])),
    }
    write_fragment(sys.argv[1], "permissions", frag)


main()
PYEOF
  retro_py "$PY" "$1"
}
