# shellcheck shell=bash
# Shared helper of the retro entry and its modules: one block of Python text plus two bash wrappers.
# Sourced by bin/harness-retro and by the retro-<name>.sh modules; never executed. Bash 3.2 compatible,
# Python 3.9 standard library only. Requires nothing sourced before it and does no work when sourced.
#
# Bash functions:
#   retro_common_py                  prints the shared Python text (one quoted heredoc).
#   retro_py <python-text> [args...] runs the shared text followed by the module text through
#                                    python3 -I -c; the extra arguments become sys.argv[1:].
#
# Python names defined by the shared text: SECRET_DIRS, SECRET_EXT, secret_path, RetroRefused,
# ROOT_ENV, roots_from_env, excluded_dir, is_excluded, list_dir, walk, open_ro, read_text,
# decimal_sum, decimal_text, write_text, write_json, write_fragment, GIT_VERBS, git_run, short.
#
# The secret filter below is a second copy of the guard definitions in bin/harness-guard; a test keeps
# the two byte-identical. The retro output exclusion (HARNESS_RETRO_HOME/retro) is applied by list_dir
# and walk only; open_ro never applies it so the report modules can read the run fragments.

retro_common_py() {
  cat <<'RETRO_PYEOF'
import json
import os
import re
import subprocess
import sys
from decimal import Decimal
import stat

SECRET_DIRS = set(["secrets", ".keys", ".ssh", ".aws", ".kube", ".gnupg"])
SECRET_EXT = (".pem", ".key", ".jks")


def secret_path(p):
    if not isinstance(p, str) or not p:
        return False
    segs = [s for s in p.split("/") if s not in ("", ".", "..")]
    for k, s in enumerate(segs):
        if s.startswith(".env") or s.startswith("id_rsa") or s in SECRET_DIRS:
            return True
        if s == ".config" and k + 1 < len(segs) and segs[k + 1] == "gh":
            return True
    if segs and segs[-1].lower().endswith(SECRET_EXT):
        return True
    return False


class RetroRefused(Exception):
    pass


ROOT_ENV = (
    ("android", "HARNESS_RETRO_ROOT_ANDROID"),
    ("claude", "HARNESS_RETRO_ROOT_CLAUDE"),
    ("gradle", "HARNESS_RETRO_ROOT_GRADLE"),
    ("harness", "HARNESS_RETRO_HOME"),
    ("projects", "HARNESS_RETRO_ROOT_PROJECTS"),
    ("xcode", "HARNESS_RETRO_ROOT_XCODE"),
)


def roots_from_env():
    out = []
    for label, name in ROOT_ENV:
        val = os.environ.get(name, "")
        if val:
            out.append((label, val))
    return sorted(out)


def excluded_dir():
    home = os.environ.get("HARNESS_RETRO_HOME", "")
    if not home:
        return None
    return os.path.realpath(os.path.join(home, "retro"))


def is_excluded(path):
    ex = excluded_dir()
    if ex is None:
        return False
    rp = os.path.realpath(path)
    return rp == ex or rp.startswith(ex + os.sep)


def _rel(path, root):
    return os.path.relpath(path, root).replace(os.sep, "/")


def list_dir(path, root=None):
    if root is None:
        root = path
    with os.scandir(path) as it:
        entries = sorted(it, key=lambda e: os.fsencode(e.name))
    out = []
    for entry in entries:
        rel = _rel(entry.path, root)
        if secret_path(rel):
            continue
        if is_excluded(entry.path):
            continue
        if entry.is_symlink():
            kind = "link"
        elif entry.is_dir(follow_symlinks=False):
            kind = "dir"
        elif entry.is_file(follow_symlinks=False):
            kind = "file"
        else:
            kind = "other"
        out.append((entry.name, kind))
    return out


def walk(root):
    if secret_path(root):
        raise RetroRefused("secret path: %s" % short(root))
    files = []
    skipped = 0
    if is_excluded(root):
        return files, skipped
    stack = [root]
    while stack:
        cur = stack.pop()
        try:
            items = list_dir(cur, root)
        except OSError:
            if cur == root:
                raise
            skipped += 1
            continue
        for name, kind in items:
            full = os.path.join(cur, name)
            if kind == "dir":
                stack.append(full)
            elif kind == "file":
                try:
                    size = os.lstat(full).st_size
                except OSError:
                    skipped += 1
                    continue
                files.append((_rel(full, root), size))
            else:
                skipped += 1
    return sorted(files), skipped


def open_ro(path):
    if secret_path(path):
        raise RetroRefused("secret path: %s" % short(path))
    if not stat.S_ISREG(os.lstat(path).st_mode):
        raise RetroRefused("not a regular file: %s" % short(path))
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0))
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise RetroRefused("not a regular file: %s" % short(path))
        return os.fdopen(fd, "rb")
    except BaseException:
        os.close(fd)
        raise


def read_text(path, limit=65536):
    fh = open_ro(path)
    try:
        data = fh.read(limit)
    finally:
        fh.close()
    return data.decode("utf-8", errors="replace")


DECIMAL_TOKEN = re.compile(r"^[0-9]+(\.[0-9]+)?$")


def decimal_sum(values):
    total = Decimal(0)
    rejected = 0
    for v in values:
        tok = str(v).strip()
        if DECIMAL_TOKEN.match(tok):
            total += Decimal(tok)
        else:
            rejected += 1
    return total, rejected


def decimal_text(d):
    return format(d, "f")


def write_text(path, text):
    d = os.path.dirname(path) or "."
    tmp = os.path.join(d, "." + os.path.basename(path) + "." + str(os.getpid()) + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o666)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(text)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def write_json(path, obj):
    write_text(path, json.dumps(obj, sort_keys=True, separators=(",", ":")) + "\n")


COLLECTOR_NAME = re.compile(r"^[a-z][a-z0-9_-]*$")


def write_fragment(out_dir, collector, obj):
    if not isinstance(collector, str) or not COLLECTOR_NAME.match(collector):
        raise RetroRefused("bad collector name")
    write_json(os.path.join(out_dir, collector + ".json"), obj)


GIT_VERBS = ("log", "rev-list", "show")
GIT_BAD_ARGS = ("--output", "--ext-diff", "--textconv", "--open-files-in-pager")


def git_run(repo, verb, *args):
    if verb not in GIT_VERBS:
        raise RetroRefused("git verb not allowed: %s" % short(verb))
    if secret_path(repo):
        raise RetroRefused("secret path: %s" % short(repo))
    sargs = [str(a) for a in args]
    for a in sargs:
        if a.startswith(GIT_BAD_ARGS):
            raise RetroRefused("git argument not allowed: %s" % short(a))
    env = dict(os.environ)
    env["GIT_OPTIONAL_LOCKS"] = "0"
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_TERMINAL_PROMPT"] = "0"
    # In card mode harness-merge pins the git directory and work tree, because the card writes <tree>/.git.
    if not os.environ.get("HARNESS_CARD_ID"):
        env.pop("GIT_DIR", None)
        env.pop("GIT_WORK_TREE", None)
    cmd = ["git", "--no-pager", "-c", "core.fsmonitor=false", "-C", repo, verb] + sargs
    try:
        res = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, env=env)
    except OSError as exc:
        raise RetroRefused("git not runnable: %s" % short(exc.strerror))
    if res.returncode != 0:
        err = res.stderr.decode("utf-8", errors="replace").strip().splitlines()
        raise RetroRefused(short(err[0] if err else "git failed"))
    return res.stdout.decode("utf-8", errors="replace")


def short(text, limit=160):
    return re.sub(r"[\x00-\x1f\x7f]", " ", str(text))[:limit]
RETRO_PYEOF
}

retro_py() {
  local text="$1"
  shift
  python3 -I -c "$(retro_common_py)"$'\n'"$text" "$@"
}
