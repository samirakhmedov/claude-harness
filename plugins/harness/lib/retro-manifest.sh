# shellcheck shell=bash
# Manifest module of the retro entry: records which input files a run listed and compares two runs. Sourced
# by bin/harness-retro as lib/retro-manifest.sh; never executed directly. Bash 3.2 compatible, Python 3.9
# standard library only, one embedded python3 -I block per function run through retro_py (the shared helpers
# of retro-common.sh are in scope).
#
#   retro_manifest <out_dir>      writes input-manifest.jsonl into <out_dir> (a temporary file, then rename).
#                                 `harness-retro run` calls it with $HARNESS_RETRO_OUT after retro_report.
#   retro_compare <runA> <runB>   compares two run directories and prints one verdict. Exit codes: 0 equal,
#                                 1 differ, no verdict or refusal. `harness-retro compare` calls it.
#
# Manifest file input-manifest.jsonl: one JSON array per line, [label, relative_path, size, mtime_ns].
#   label          the root label of ROOT_ENV (android claude gradle harness projects xcode)
#   relative_path  path relative to that root, separated by /
#   size           st_size and mtime_ns st_mtime_ns, both from os.lstat
# Lines are written with ensure_ascii and compact separators, sorted bytewise, each ends with a newline; an
# empty root set gives an empty file. The files come from the shared walk: secret names, FIFOs, links and the
# tree HARNESS_RETRO_HOME/retro are never listed, and the writer opens no file (lstat only).
# Two explicit rows follow the roots walk, both taken with lstat and never opened:
#   prices     [ "prices", <value of HARNESS_RETRO_PRICES verbatim>, size, mtime_ns ] only when the variable
#              is non-empty, the value is not a secret name and it is a regular file; the price file may sit
#              outside every root
#   fragments  [ "fragments", "replay-verdicts.json", size, mtime_ns ] only when
#              $out/fragments/replay-verdicts.json is a regular file; the output tree is not walked
# Known unlisted read: the global git configuration read by the git subprocesses of the git collector. An
# equal manifest therefore means equal listed inputs, not a proof of a byte-identical world.
#
# compare reads input-manifest.jsonl and retro-metrics.json of each run directory through open_ro. A file
# that cannot be read gives "retro-manifest: cannot read <name> in run directory <A|B>" and exit 1. Outcomes:
#   equal: input manifests and retro-metrics.json are identical                         exit 0
#   metrics differ: input manifests are identical, retro-metrics.json differs           exit 1
#     then the line: differs: retro-metrics.json
#   no verdict: input manifests differ                                                  exit 1
#     then one line per differing key in sorted order: changed: <label>/<rel>, only-in-A: <label>/<rel> or
#     only-in-B: <label>/<rel>; or "no differing path: the manifests differ in order or format". The metrics
#     files are not compared when the manifests differ. A manifest line that is not [str, str, int, int] is
#     refused as malformed (exit 1).
#
# Owner recipe: a second `run` on the same UTC date overwrites the first output directory, so copy run 1 into
# the excluded output tree first, then compare:
#   cp -R "$HARNESS_HOME/retro/<date>" "$HARNESS_HOME/retro/<date>-run1"
#   harness-retro compare "$HARNESS_HOME/retro/<date>-run1" "$HARNESS_HOME/retro/<date>"
# $HARNESS_HOME/retro is excluded from the walk (see retro-common.sh), so the copy never enters the manifest
# of run 2; a copy under ~/Projects, ~/.claude/projects, ~/.gradle, ~/.android, the Xcode root or elsewhere
# under $HARNESS_HOME would.

retro_manifest() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
def main():
    out = sys.argv[1]
    if not os.path.isdir(out):
        raise RetroRefused("output directory missing")
    lines = []
    for label, root in roots_from_env():
        if not os.path.isdir(root):
            continue
        files, _skipped = walk(root)
        for rel, _size in files:
            try:
                st = os.lstat(os.path.join(root, rel))
            except OSError:
                continue
            if not stat.S_ISREG(st.st_mode):
                continue
            lines.append(json.dumps([label, rel, st.st_size, st.st_mtime_ns],
                                    ensure_ascii=True, separators=(",", ":")))
    prices = os.environ.get("HARNESS_RETRO_PRICES", "")
    if prices and not secret_path(prices):
        try:
            st = os.lstat(prices)
        except OSError:
            st = None
        if st is not None and stat.S_ISREG(st.st_mode):
            lines.append(json.dumps(["prices", prices, st.st_size, st.st_mtime_ns],
                                    ensure_ascii=True, separators=(",", ":")))
    try:
        st = os.lstat(os.path.join(out, "fragments", "replay-verdicts.json"))
    except OSError:
        st = None
    if st is not None and stat.S_ISREG(st.st_mode):
        lines.append(json.dumps(["fragments", "replay-verdicts.json", st.st_size, st.st_mtime_ns],
                                ensure_ascii=True, separators=(",", ":")))
    lines.sort()
    write_text(os.path.join(out, "input-manifest.jsonl"), "".join(l + "\n" for l in lines))


try:
    main()
except SystemExit:
    raise
except Exception as exc:
    sys.stderr.write("retro-manifest: %s\n" % short(exc))
    sys.exit(1)
PYEOF
  retro_py "$PY" "$1"
}

retro_compare() {
  local PY
  IFS= read -r -d '' PY <<'PYEOF' || true
def read_run(run, tag):
    if not os.path.isdir(run):
        raise RetroRefused("run directory %s not found" % tag)
    got = []
    for name in ("input-manifest.jsonl", "retro-metrics.json"):
        try:
            fh = open_ro(os.path.join(run, name))
            try:
                got.append(fh.read())
            finally:
                fh.close()
        except (OSError, RetroRefused):
            raise RetroRefused("cannot read %s in run directory %s" % (name, tag))
    return got[0], got[1]


def parse_manifest(data, tag):
    rows = {}
    for line in data.decode("utf-8", errors="replace").splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            raise RetroRefused("malformed manifest in run %s" % tag)
        ok = isinstance(row, list) and len(row) == 4
        if ok:
            ok = (isinstance(row[0], str) and isinstance(row[1], str)
                  and isinstance(row[2], int) and not isinstance(row[2], bool)
                  and isinstance(row[3], int) and not isinstance(row[3], bool))
        if not ok:
            raise RetroRefused("malformed manifest in run %s" % tag)
        rows[(row[0], row[1])] = (row[2], row[3])
    return rows


def main():
    run_a = sys.argv[1]
    run_b = sys.argv[2]
    man_a, met_a = read_run(run_a, "A")
    man_b, met_b = read_run(run_b, "B")
    if man_a == man_b:
        if met_a == met_b:
            print("equal: input manifests and retro-metrics.json are identical")
            return 0
        print("metrics differ: input manifests are identical, retro-metrics.json differs")
        print("differs: retro-metrics.json")
        return 1
    rows_a = parse_manifest(man_a, "A")
    rows_b = parse_manifest(man_b, "B")
    print("no verdict: input manifests differ")
    found = 0
    for key in sorted(set(rows_a) | set(rows_b)):
        text = key[0] + "/" + key[1]
        if key not in rows_b:
            print(short("only-in-A: " + text, 400))
        elif key not in rows_a:
            print(short("only-in-B: " + text, 400))
        elif rows_a[key] != rows_b[key]:
            print(short("changed: " + text, 400))
        else:
            continue
        found += 1
    if found == 0:
        print("no differing path: the manifests differ in order or format")
    return 1


try:
    rc = main()
except SystemExit:
    raise
except Exception as exc:
    sys.stderr.write("retro-manifest: %s\n" % short(exc))
    sys.exit(1)
sys.exit(rc)
PYEOF
  retro_py "$PY" "$1" "$2"
}
