# Writing a device driver

Adding a new kind of device needs a new driver directory and a passing conformance run. Nothing in the pool, the lease commands or the device-test agent changes. The contract is in `driver-interface.md`; this page is the recipe.

## Steps

1. Create a directory, for example `<project>/.harness/drivers/mydevice/`. Any discovery location works (see "Where drivers live").
2. Write `driver.json`:

   ```json
   {
     "name": "mydevice",
     "interface": 1,
     "description": "what this driver reaches",
     "platforms": ["darwin", "linux"],
     "ops": ["detect", "list", "attach", "release", "capacity", "ui", "logs"],
     "needs": ["mytool"]
   }
   ```

   List only the ops you implement. `detect`, `list`, `attach`, `release` and `capacity` are required.
3. Write the executable `driver` (any language; `#!/usr/bin/env bash` with `set -euo pipefail` is typical) and `chmod +x` it. Called as `driver <op> [args]`.
4. Order the checks at the top: unknown op exits 2, op missing from `driver.json` exits 3, then, for every op except `detect`, run your own `detect` logic and exit 12 with empty stdout when the host cannot work, then validate arguments (exit 2).
5. Implement `detect` first. Rules: read-only, finishes within 15 s, prints exactly ONE JSON line `{"usable":true,"reason":"...","version":"..."?,"platforms":[...]?}`, exits 0 even when unusable. Check that every tool in `needs` exists and answers; put the reason a human needs in `reason` (for example `adb not found on PATH`).
6. Implement the other required ops. `list` prints `id<TAB>state<TAB>label`; `attach <id>` prints the id and exits 10 when the device is unreachable; `release <id>` is idempotent and stops only what this driver started; `capacity` prints how many more instances the host can take.
7. Add optional ops only when you can do them. If an op exists but cannot work for one particular target, exit 3 for that target. `ui` should be a compact text dump, because callers prefer it over screenshots.
8. Keep all files under `HARNESS_DRIVER_STATE_DIR` (pid files, served directories). Send human text to stderr; stdout is machine output only.
9. Run the suite (see below) until it passes, then commit the driver with the project that owns it.

## Testing without hardware

The suite runs your driver with a private state dir and, with `--stubs DIR`, a PATH whose first entry is `DIR`. Put small fake executables there named like the tools your driver calls (`adb`, `xcrun`, `node`, `mytool`): each prints canned output chosen by its arguments. The driver then runs its real code against fakes, so no device, emulator or network is touched.

Use `HARNESS_FAKE_NOW` if your driver prints or compares times, and read any tuning variable of your own (such as `MYDEVICE_BOOT_TIMEOUT`) only inside the driver; it must not widen the caller's `HARNESS_DRIVER_TIMEOUT` or `HARNESS_BOOT_TIMEOUT`.

## Running the conformance suite

From any project (the plugin's `bin/` is on the Bash tool PATH after install):

```bash
harness-driver-check .harness/drivers/mydevice --stubs tests/stubs --expect-usable
```

Use `--expect-usable` whenever your stubs make the driver usable, so a stub mistake cannot degrade into the "unusable" branch and pass vacuously. Run without the flag to check how the driver behaves on a host that lacks the tool (every op must then exit 12 with empty stdout). `--skip-optional` skips the checks that exercise optional ops. Output is TAP-like (`ok N - C4 ...` or `not ok N - C4 ...`); the exit status is non-zero when any check fails, and 2 when the directory has no `driver.json`. In this repository the same run is available as `tools/tests/driver-conformance.sh <driver_dir>`.

The reference implementation is `drivers/loopback`: it needs no tools and is what CI uses.

## Where drivers live

The first match by name wins:

1. `$HARNESS_DRIVER_DIRS` (colon-separated roots)
2. `<project>/.harness/drivers/`
3. `$HARNESS_HOME/drivers/`
4. roots listed one per file in `$HARNESS_HOME/drivers.d/*.path`

`harness-doctor` runs `detect` on every driver it finds and records the answer in the capability file.

## Unusable drivers are DEFERRED, not failures

When `detect` answers `usable:false`, callers treat device work for that driver as DEFERRED, quote the `reason`, and continue with the checks that need no device. A driver is never "fixed" by pretending to be usable. Authors should keep `reason` actionable and short.

## Example sketches (not shipped)

These are sketches of drivers a project might write. They are examples, not part of the plugin.

### Real phone over a cable

- `driver.json`: `ops` = `detect list attach release capacity install launch ui logs`; `needs` = `["mytool"]` (the vendor's command line tool).
- `detect`: usable when `mytool --version` works; reason names the missing tool otherwise.
- `list`: one line per attached phone (`serial<TAB>online<TAB>model`), `offline` when the cable is present but the phone is locked or untrusted.
- `attach <id>`: exit 10 unless the phone answers a trivial command.
- `capacity`: 0 (a phone cannot be created); `boot` is not declared, so it exits 3.
- `release`: nothing to stop, so exit 0 every time; remove any port forwards recorded in the state dir.
- `shot` may be declared and exit 3 for phones whose tool cannot capture; callers then use `ui`.

### Manual, owner-operated device

For a device only the owner can touch (a kiosk, a TV box):

- `ops` = `detect list attach release capacity ui`.
- `detect`: usable when the inbox command is available; reason says the device needs the owner.
- `list`: one line, `kiosk-1<TAB>online<TAB>Owner operated`.
- `attach`: appends a question to the owner inbox ("Is kiosk-1 powered and on the test page?") and waits up to `HARNESS_DRIVER_TIMEOUT` for the answer; exit 11 on timeout, exit 10 when the owner answers no.
- `ui`: asks the owner to read the screen and returns the answer as one line of text.
- `boot` is not declared (exit 3): there is nothing to start.
- `capacity`: 0. `release`: clears the pending inbox question recorded in the state dir.
