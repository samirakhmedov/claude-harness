# Generic device-driver discovery for harness-doctor. Sourced after lib/portable.sh; never executed.
# The core knows no platform: it finds driver directories, runs `driver detect` and records the answer.
#
# Driver contract: a driver directory holds driver.json plus an executable `driver`. `driver detect`
# prints ONE JSON line {"usable":bool,"reason":str,...} and exits 0 even when the driver is unusable.
# Discovery order, first name wins:
#   1. every root in HARNESS_DRIVER_DIRS (colon-separated; each root holds one directory per driver)
#   2. <project>/.harness/drivers/*/
#   3. <data dir>/drivers/*/
#   4. the roots listed one per file in <data dir>/drivers.d/*.path (a missing root is a stale entry:
#      reported on stderr and skipped)
# The result advertises name, usable, reason, platforms and an optional version; paths are never kept.

DRV_DETECT_SECONDS=15

IFS= read -r -d '' DRV_PY <<'PY' || true
import json, re, sys

mode = sys.argv[1]

if mode == "merge":
    out = {}
    with open(sys.argv[2], encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            rec = json.loads(line)
            name = rec.pop("name")
            if name not in out:
                out[name] = rec
    json.dump(out, sys.stdout)
    sys.stdout.write("\n")
    sys.exit(0)

if mode == "counts":
    with open(sys.argv[2], encoding="utf-8") as fh:
        d = json.load(fh)
    usable = sum(1 for v in d.values() if v.get("usable") is True)
    print("%d %d" % (usable, len(d) - usable))
    sys.exit(0)

path, fallback = sys.argv[2], sys.argv[3]

def clean(s):
    return re.sub(r"[^A-Za-z0-9._-]", "-", s).strip("-.")

meta, meta_err = {}, ""
try:
    with open(path, encoding="utf-8") as fh:
        meta = json.load(fh)
    if not isinstance(meta, dict):
        meta, meta_err = {}, "driver.json is not an object"
except Exception:
    meta_err = "driver.json is not valid JSON"
name = clean(meta["name"]) if isinstance(meta.get("name"), str) else ""
name = name or clean(fallback) or "unnamed"
if mode == "name":
    print(name)
    sys.exit(0)

status, out_file = sys.argv[4], sys.argv[5]
with open(out_file, encoding="utf-8", errors="replace") as fh:
    out = fh.read()
det = {}
usable, reason = False, ""
if meta_err:
    reason = meta_err
elif status == "missing":
    reason = "detect failed: driver is not executable"
elif status == "124":
    reason = "detect failed: timeout"
elif status != "0":
    reason = "detect failed: exit %s" % status
else:
    lines = [ln for ln in out.splitlines() if ln.strip()]
    if len(lines) != 1:
        reason = "detect failed: expected one JSON line, got %d" % len(lines)
    else:
        try:
            det = json.loads(lines[0])
        except Exception:
            det = None
        if not isinstance(det, dict):
            reason, det = "detect failed: output is not a JSON object", {}
        elif not isinstance(det.get("usable"), bool) or not isinstance(det.get("reason"), str):
            reason, det = "detect failed: JSON needs boolean usable and string reason", {}
        else:
            usable, reason = det["usable"], det["reason"]

def strlist(v):
    return v if isinstance(v, list) and all(isinstance(x, str) for x in v) else None

rec = {
    "name": name,
    "usable": usable,
    "reason": reason[:300],
    "platforms": strlist(meta.get("platforms")) or strlist(det.get("platforms")) or [],
}
version = det.get("version") if isinstance(det.get("version"), str) else meta.get("version")
if isinstance(version, str) and version:
    rec["version"] = version
print(json.dumps(rec))
PY

# drv_roots <project_root|""> <data_dir>: prints the driver roots in discovery order, one per line.
# A missing root from HARNESS_DRIVER_DIRS or from the registry is reported on stderr and skipped.
drv_roots() {
  local project="$1" data="$2" r f entry rest
  if [ -n "${HARNESS_DRIVER_DIRS:-}" ]; then
    rest="$HARNESS_DRIVER_DIRS:"
    while [ -n "$rest" ]; do
      entry="${rest%%:*}"
      rest="${rest#*:}"
      [ -n "$entry" ] || continue
      if [ -d "$entry" ]; then
        printf '%s\n' "$entry"
      else
        echo "driver root from HARNESS_DRIVER_DIRS is not a directory: $entry" >&2
      fi
    done
  fi
  if [ -n "$project" ] && [ -d "$project/.harness/drivers" ]; then
    printf '%s\n' "$project/.harness/drivers"
  fi
  if [ -d "$data/drivers" ]; then
    printf '%s\n' "$data/drivers"
  fi
  for f in "$data"/drivers.d/*.path; do
    [ -f "$f" ] || continue
    r=""
    IFS= read -r r <"$f" || true
    r="${r%$'\r'}"
    [ -n "$r" ] || continue
    if [ -d "$r" ]; then
      printf '%s\n' "$r"
    else
      echo "stale registry entry ${f##*/}: root does not exist: $r" >&2
    fi
  done
}

# drv_scan <project_root|""> <data_dir> <state_dir>: prints the drivers map as one JSON object on stdout.
# Warnings go to stderr. An unusable driver is data, never an error; zero drivers prints {}.
drv_scan() {
  local project="$1" data="$2" state="$3" roots root d base name seen="" rc out tmp nd
  tmp="$(h_mktemp_dir harness-drivers)"
  nd="$tmp/records.ndjson"
  : >"$nd"
  mkdir -p "$state"
  roots="$(drv_roots "$project" "$data")"
  while IFS= read -r root; do
    [ -n "$root" ] || continue
    for d in "$root"/*/; do
      d="${d%/}"
      [ -f "$d/driver.json" ] || continue
      base="${d##*/}"
      name="$(python3 -I -c "$DRV_PY" name "$d/driver.json" "$base")"
      case "$seen" in
        *"
$name
"*) continue ;;
      esac
      seen="$seen
$name
"
      rc=missing
      : >"$tmp/detect.out"
      if [ -f "$d/driver" ] && [ -x "$d/driver" ]; then
        rc=0
        out="$(h_timeout "$DRV_DETECT_SECONDS" env LC_ALL=C HARNESS_DRIVER_STATE_DIR="$state" \
          HARNESS_DRIVER_TIMEOUT="$DRV_DETECT_SECONDS" "$d/driver" detect 2>/dev/null </dev/null)" || rc=$?
        printf '%s\n' "$out" >"$tmp/detect.out"
      fi
      python3 -I -c "$DRV_PY" record "$d/driver.json" "$base" "$rc" "$tmp/detect.out" >>"$nd"
    done
  done <<EOF
$roots
EOF
  python3 -I -c "$DRV_PY" merge "$nd"
  rm -rf "$tmp"
}

# drv_counts <drivers-json-file>: prints "<usable> <unusable>".
drv_counts() {
  python3 -I -c "$DRV_PY" counts "$1"
}
