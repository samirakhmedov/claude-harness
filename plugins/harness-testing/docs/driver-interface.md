# Device driver interface (version 1)

A driver is the only place that knows how to reach one kind of device. The pool, the lease commands and the device-test agent call drivers through the contract below and never branch on a driver name. Android, iOS and Web are only the first drivers; a new kind of device is a new directory plus a passing run of `harness-driver-check`.

## Layout

```
<driver_dir>/
  driver.json   metadata (below)
  driver        executable, called as: driver <op> [args...]
```

`driver.json`:

```json
{
  "name": "loopback",
  "interface": 1,
  "description": "one line",
  "platforms": ["darwin", "linux", "any"],
  "ops": ["detect", "list", "attach", "release", "capacity"],
  "needs": ["adb"]
}
```

- `name`: lowercase letters, digits, `_`, `-`. Unique across all discovery roots.
- `interface`: the integer `1`. A later incompatible change bumps it and the pool refuses versions it does not know.
- `platforms`: host operating systems the driver runs on (`darwin`, `linux`) or `any`.
- `ops`: every op the driver implements. All required ops must be listed.
- `needs`: tool names the driver calls (informational; `detect` is the authority on whether they work).

## Environment given by the caller

| Variable | Meaning |
|---|---|
| `HARNESS_DRIVER_STATE_DIR` | writable directory owned by the caller for this driver; the driver keeps every file it needs there (pid files, served directories, markers) |
| `HARNESS_DRIVER_TIMEOUT` | per-op limit in seconds (default 60); the caller kills a call that exceeds it |
| `HARNESS_BOOT_TIMEOUT` | limit for `boot` in seconds (default 240) |
| `LC_ALL=C` | locale for stable parsing |

Driver-specific variables (for example `DEVICE_BOOT_TIMEOUT`, `DEVICE_MAX_EMULATORS`, `DEVICE_HOST_RESERVE_MB`, `DEVICE_HOST_RESERVE_CORES`, `DEVICE_EMU_*`, `DEVICE_SHOT_WIDTH`, `HARNESS_IOS_*`, `HARNESS_WEB_*`) are read only inside their own driver. They tune that driver's internal waits and capacity maths and never widen the caller's outer timeouts. The pool's own `HARNESS_MAX_DEVICES` caps the total number of devices whatever a driver's `capacity` says. `HARNESS_FAKE_NOW` (integer epoch) replaces the wall clock where a driver prints or compares times.

stdout is machine output only. Human text, progress and warnings go to stderr.

## Operations

Required ops (`detect`, `list`, `attach`, `release`, `capacity`) must be implemented. Optional ops are declared in `ops` only when implemented.

| Op | Required | Arguments | stdout on success | Notes |
|---|---|---|---|---|
| `detect` | yes | none | ONE JSON line `{"usable":true\|false,"reason":"...","version":"..."?,"platforms":[...]?}` | read-only; finishes within 15 s; exit 0 even when unusable |
| `list` | yes | none | lines `id<TAB>state<TAB>label`, `state` is `online` or `offline`; no lines when there is none | read-only; `label` may be empty |
| `attach` | yes | `<id>` | the id | verifies the device is reachable; exit 10 when it is not |
| `release` | yes | `<id>` | nothing | idempotent; stops servers and instances this driver itself started; devices it did not start are left running; an unknown id is exit 0 |
| `capacity` | yes | none | one non-negative integer | how many ADDITIONAL instances this host can sustain; 0 when none |
| `boot` | no | `[--spec S]` | the new id | starts a new instance; exit 11 on timeout |
| `install` | no | `<id> <artifact>` | nothing | installs the artifact on the device |
| `launch` | no | `<id> <target> [args...]` | nothing | starts the app or page `target` |
| `shot` | no | `<id> <outfile> [--width W]` | nothing | writes an image to `outfile`; `--width` downscales |
| `ui` | no | `<id>` | compact text dump of the foreground UI | preferred over screenshots (far fewer tokens) |
| `logs` | no | `<id> [--since EPOCH]` | log lines | `--since` keeps lines at or after that epoch second |
| `serve` | no | `<id> <dir>` | ONE URL line starting `http://` or `file://` | background process (if any) is recorded in the state dir and stopped by `release` |

Ids are `[A-Za-z0-9._-]+` and do not start with `-`.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | ok |
| 1 | the op failed (reason on stderr), for example `boot` with no capacity left |
| 2 | usage: unknown op, unknown option, missing or invalid argument (including a path that does not exist) |
| 3 | op not declared in `driver.json`, OR declared but not supported for this particular target (for example `shot` on a real iOS device) |
| 10 | `DEVICE_UNREACHABLE`: the id is unknown, offline or cannot be reached |
| 11 | timeout |
| 12 | driver unusable on this host: `detect` says `usable:false` |

Order of the checks inside a driver: unknown op (2), op not declared (3), unusable host (12), then argument validation (2) and the work itself. Every declared op except `detect` exits 12 with EMPTY stdout when `detect` says `usable:false`; callers then report the work as DEFERRED with the `reason` from `detect`. `detect` itself never exits 12.

An op that exits 3 because the target does not support it is a normal answer, not a failure: callers pick another way (for example `ui` instead of `shot`) or report DEFERRED.

## State directory rule

A driver writes only under `HARNESS_DRIVER_STATE_DIR` (plus the files the caller names as arguments, such as the `shot` outfile). It never writes into its own directory, the project or the user's home. Anything it starts in the background is recorded there so `release` can stop exactly those processes and nothing else.

## Discovery

The first match by `name` wins, in this order:

1. every root listed in `$HARNESS_DRIVER_DIRS` (colon-separated; each root holds one directory per driver)
2. `<project>/.harness/drivers/*/`
3. `$HARNESS_HOME/drivers/*/`
4. the roots listed one per file in `$HARNESS_HOME/drivers.d/*.path` (a missing root is a stale entry: reported and skipped)

`harness-doctor` scans these locations, runs `detect` on each driver and records `name`, `usable`, `reason`, `platforms` and `version` in the capability file. An unusable driver is data, not an error. The scan reads only `driver.json` and `detect`; the pool core never branches on a driver name.

## Conformance

`harness-driver-check <driver_dir> [--stubs DIR] [--skip-optional] [--expect-usable]` ships with this plugin and works from any project. It checks, without hardware (fake tools from `--stubs` replace `adb`, `xcrun`, `node`):

- C1 `driver.json` fields valid, `ops` a subset of the known ops and containing all required ops
- C2 `driver` is executable
- C3 `detect` answers within 15 s with one JSON line, exit 0; with `--expect-usable`, `usable:false` fails
- C4 each declared op exits 2 on a bad invocation (an unknown flag for ops without arguments, no arguments for the others), each undeclared op exits 3, an unknown op exits 2
- C5 when `usable:false`, every declared op other than `detect` exits 12 with empty stdout
- C6 when usable: `list` format, `capacity` integer, `attach` of a listed id exits 0 and of an unknown id exits 10, `release` twice exits 0, declared `shot` writes a non-empty file, `ui` prints text, `logs` exits 0, `serve` prints a URL

`boot`, `install` and `launch` change a device, so the suite only checks their bad-invocation exit codes. The `loopback` driver (`drivers/loopback`) implements every op on directories in the state dir and is the reference for CI.
