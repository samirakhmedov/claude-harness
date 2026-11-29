# Owner runbook: unattended flow in a Docker sbx sandbox

This runbook lists everything only the owner can do on the macOS host. Nothing here is run by the pipeline. Placeholders: `<name>` (sandbox name), `<project dir>` (the project directory on the host), `<task dir>` (`.tasks/<TASK_ID>` inside the project), `<TASK_ID>`, `<avd>` (emulator AVD name), `<pid>`.

Paths such as `bin/...`, `hooks/...`, `docs/...`, `profiles/sbx/...` and `packs/android/...` are relative to the directory of the installed harness plugin; prefix them with that directory when you run a command.

Assumptions: a macOS Apple silicon host, subscription login (no API key), a host emulator for Android checks, at most 2 parallel executors in the default lean mode. Facts that were not measured are marked DEFERRED and collected in section 8 with their exact commands.

## 0. Read before running

The sandbox mounts the project directory directly, so the agent can edit any file in it, including the files you are about to run on the host. Before running anything on the host, read:

- `profiles/sbx/host/preflight.sh`, `profiles/sbx/host/android-emulator-host.sh`, `profiles/sbx/host/watch-status.sh`
- `bin/harness-guard` and `hooks/hooks.json` of the harness plugin
- the project `.claude/settings.json`

Re-read them after any run in which the agent could have changed them. `sbx` cannot be run from inside the VM: every `sbx ...` command below is typed by you in a host terminal.

## 1. Create the sandbox

1. `sbx version` (D1). Detached start (`-d`) needs sbx 0.48.0 or newer; the optional kit needs 0.45.0 or newer.
2. `export DOCKER_SANDBOXES_ROOT_SIZE=40g` in the same shell that creates the sandbox. The root disk size cannot be resized later; the 20 GB default is too small for the SDK plus Gradle caches. `DOCKER_SANDBOXES_DOCKER_SIZE` exists for the inner Docker storage.
3. Optional: `export SBX_NO_TELEMETRY=1` to stop command-usage telemetry to Docker (your decision).
4. Create the sandbox for the project directory with the `claude` agent, for example `sbx create --name <name> claude <project dir>`, or start it detached with `sbx run -d --name <name> claude <project dir>`. Check the argument order against `sbx create --help` and `sbx run --help`; the CLI reference could not be read when this was written.
5. Optional kit variant: pass `./profiles/sbx/kit` as the kit source. A kit cannot be added to an existing sandbox; decide at creation. The kit only delegates to `profiles/sbx/provision/provision.sh`. An environment-file example is in `profiles/sbx/sbxenv.yaml.example`.
6. `sbx ls` and confirm `<name>` is listed.

## 2. Policy

1. Print the policy lines for the task: `bash profiles/sbx/host/preflight.sh --task-dir <task dir>`. It prints, never runs, the `sbx policy allow network ...` lines, taken from validated host names in `research/needs-delta.md`. Review each line, then run the ones you accept.
2. Always needed for the host emulator: `sbx policy allow network localhost:5555` (the VM reaches it as `host.docker.internal:5555`; D3).
3. `sbx policy ls` and `sbx policy log` show active rules and recent blocks (D2).
4. Allow an explicit list of hosts only. Do not allow everything (no `"**"`). A 403 with `Approval required for <host>` means a pending approval: `sbx policy approval ls`, then `sbx policy approval respond <approval-id> --option <option-id>`.
5. Inside the VM, `bash packs/android/sbx/net-preflight.sh --hosts-file <task dir>/research/needs-delta.md` measures which hosts actually answer (`--list-only` only lists them). A blocked host stays blocked: ask for it in policy, never work around it.

## 3. Emulator

1. On the host, run `adb kill-server` first so no stale host adb server holds the port.
2. `bash profiles/sbx/host/android-emulator-host.sh <avd> --print-only` prints the emulator command and the matching policy line. Without `--print-only` it starts the headless emulator (default console port 5554, adb port 5555; `--port` takes an even port from 1024 to 65534 and the adb port is port+1).
3. Run the printed `sbx policy allow network localhost:<adb port>` line if it differs from section 2.
4. In the VM, probe the connection: `bash packs/android/sbx/adb-connect.sh` (options `--host`, `--port`; defaults `host.docker.internal` and `5555`). Exit 0 prints the serial of an online device; 1 means no device; 3 means adb is not installed (run section 6 provisioning first).
5. Expectations: D3 (the connect works after the policy line) and D6 (`host.docker.internal` resolves and a TCP connect works; an IPv6 link-local answer would break it). If either fails, use fallback A from `packs/android/toolchains/android-linux-sbx.md`; emulator checks then stay DEFERRED and the gates stay fail-closed.

## 4. Login

1. `sbx exec -it <name> claude`, then type `/login` and complete the subscription login. There is no API key and no `sbx secret set anthropic` step; the driver unsets API-key variables so the subscription login is used.
2. The credentials live in the VM user's home. Expect the warning "Your login expires in 3 days"; renew with `/login` in an interactive session.
3. Optional, your decision as a secret-handling choice: `claude setup-token` gives a one-year token for `CLAUDE_CODE_OAUTH_TOKEN` and avoids mid-run expiry. It does not save the token anywhere. Never write it to any repository file, to a log or to chat. Check first whether sbx can inject it as a secret (D18: `sbx secret --help`, `sbx secret set --help`); if not, do not use this option. This runbook does not set it up for you.

## 5. Safety belt

1. On the host, add `"Bash(sudo:*)"` to the `permissions.deny` list of the HOST user-level `~/.claude/settings.json`. The VM has its own home, so this does not affect the VM. The project no longer carries a static deny for it; the `harness-guard` hook does the scoping, and whether that hook fires under `bypassPermissions` is unverified (D14).
2. Evidence so far: during the build of this setup the PreToolUse guard did block a Bash command that contained the elevation word, so the hook fires in an ordinary session. The unattended `bypassPermissions` case is still DEFERRED (D14).
3. Before any unattended run, in the VM, run the offline payload test of the guard (it executes no elevation):
   `printf '%s' '{"tool_name":"Bash","tool_input":{"command":"sudo -n apt-get -s install adb"}}' | bash bin/harness-guard; echo $?`
   Run it with and without `IS_SANDBOX=1 SANDBOX_NAME=x` in the environment and also feed a few deny cases (for example a command piping to a shell). Exit 0 means allowed through, exit 2 means blocked; outside the marker every elevation payload must give 2.
4. Before any unattended run, in the VM: `sudo -n true; echo $?` (D13). 0 means passwordless elevation works inside the VM, as designed.
5. Until D14 passes, treat the elevation command as forbidden everywhere, including the VM.

## 6. Launch and keep awake

1. Host: keep the Mac awake for the whole run. Start `caffeinate -dimsu -w <pid>` against a long-lived process (verify the flags with `man caffeinate`, D4). Host sleep may suspend the VM (R-5).
2. In the VM, check the tool manifest: `bash profiles/sbx/provision/provision.sh --check`. It prints `MISSING: <item>` per gap (exit 1 if something is missing). Repair with `bash profiles/sbx/provision/provision.sh --apply` (needs root inside the VM; the driver also tries this during its preflight).
3. In the VM, write the capability file: `bin/harness-doctor write` (or run `/harness:setup`), with the path of the harness plugin directory in front of `bin/`. It writes `host-capabilities.json` into the harness data directory; every stage command reads that file at preflight. Option: `--net` (also probe network capabilities).
4. Create `<task dir>/flow-config.json` from `docs/templates/flow-config.json` of the harness plugin (keys `mode`, `skip`, `unattended`, `critic_cap`, `max_parallel`, `allow_high_risk`, `uat`, `usage_limit_max_wait_hours`). Optionally pre-answer questions in `<task dir>/research/answers.md`.
5. Dry check first: `bin/harness-run --dry-run --task <TASK_ID>`. Options: `--stages a,b`, `--max-usd N`, `--allow-unbudgeted`, `--resume`, `--dry-run`, `--simulate auth-expired|usage-limit|parked|failed`.
6. Detached launch (D5, DEFERRED; `sbx exec` has no detached mode, so the driver is detached inside the VM):
   `sbx exec -it <name> bash -lc 'setsid nohup bin/harness-run --task <TASK_ID> --max-usd <N> >/dev/null 2>&1 &'`
   Then confirm it survived the exec exit: `sbx ls` and `sbx exec <name> -- pgrep -fl harness-run`. If the process is gone, the run did not start (R-4); run the driver inside an interactive `sbx exec -it` session instead and keep it open.

## 7. Monitor and recover

Files live under `<task dir>/execution/unattended/`.

- `STATUS.md`: the first line is `STATE: RUNNING|WAITING-USAGE-LIMIT|AUTH-EXPIRED|PARKED|DONE|FAILED`. Its heartbeat is touched at least every 5 minutes; a stale file means the driver is not alive.
- `NEEDS-OWNER`: marker file created when the driver stops for you.
- Host watcher: `bash profiles/sbx/host/watch-status.sh <task dir>` (add `--once` for a single read). It prints the state and shows a notification with fixed text only.
- Stop: create an empty `STOP` file in that directory. The driver interrupts the current stage and ends parked; while `STOP` exists a new start is refused. Delete `STOP` before the next run.

| State | Exit | `NEEDS-OWNER` | What you do |
|---|---|---|---|
| `DONE` | 0 | no | Review the results. |
| `PARKED` | 20 | yes | Read `PARKED.md`, answer in `<task dir>/research/answers.md`, remove `NEEDS-OWNER`, re-run the launch command. Also the state after `STOP`. |
| `AUTH-EXPIRED` | 21 | yes | Re-login (section 4), remove `NEEDS-OWNER`, re-run. |
| `FAILED` | 1 | no | Read `driver.log` and the stage output, fix the cause, re-run. |
| `WAITING-USAGE-LIMIT` | none | no | Nothing; the driver waits for the reset and retries. |

Usage limits: the driver waits for the reset time and retries. By default it waits without limit until `STOP`. To cap it, set `usage_limit_max_wait_hours` in `<task dir>/flow-config.json`; when the wait would exceed it, the run parks.

Recreate path: if the sandbox is lost, create it again (section 1), log in again (section 4), then replay the manifest with `bash profiles/sbx/provision/provision.sh --apply` and re-run the probe and the launch. Work is resumed from the handoff files and `RESUME.md`, not from transcripts. `sbx stop <name>` and `sbx rm <name>` stop and delete a sandbox; `sbx diagnose` helps when the daemon misbehaves.

Disk full: "no space left" means the root size chosen at creation was too small. It cannot be resized; recreate with a larger `DOCKER_SANDBOXES_ROOT_SIZE`.

## 8. DEFERRED probes

| id | where | command | decides |
|---|---|---|---|
| D1 | host | `sbx version` | feature floor (0.48.0 for `-d`, 0.45.0 for kits v3) |
| D2 | host | `sbx policy ls`; `sbx policy log` | which hosts the balanced preset already allows |
| D3 | host, then VM | `sbx policy allow network localhost:5555`, then in the VM `timeout 20 adb connect host.docker.internal:5555` | adb over the host port is viable |
| D4 | host | `man caffeinate` | the host stays awake |
| D5 | VM | `sbx exec` launch with `setsid nohup ...`, then `sbx ls` and `sbx exec <name> -- pgrep -fl harness-run` | the driver survives the exec exit |
| D6 | VM | `getent hosts host.docker.internal` and a TCP connect test | IPv6 link-local issue |
| D7 | VM, after provisioning | `dpkg -L aapt android-sdk-build-tools \| grep aapt2`; `file "$ANDROID_HOME/cmdline-tools/legacy/bin/sdkmanager"` | aapt2 path and tool architecture |
| D8 | VM | `docker run --rm --platform linux/amd64 alpine uname -m`; `ls /proc/sys/fs/binfmt_misc` | x86_64 execution |
| D9 | VM | `./gradlew --version` with JDK 21, then `clean assembleDebug` with the aapt2 override | AGP and aapt2 compatibility |
| D10 | VM | `claude -p "/harness:task <TASK_ID> --unattended" --permission-mode bypassPermissions --permission-prompts none` on a throwaway task | slash command under `-p`, question parking |
| D11 | VM | `docker buildx build --check -f profiles/sbx/kit/<stem>.dockerfile profiles/sbx/kit` | Dockerfile lint |
| D12 | host | `shellcheck -S warning bin/* profiles/sbx/host/*.sh` | shell lint (absent in the VM) |
| D13 | VM | `sudo -n true; echo "exit=$?"` (only after the guard is installed, inside the sbx VM) | elevation works without a password |
| D14 | VM | the guard payload test of section 5 with and without `IS_SANDBOX=1 SANDBOX_NAME=x`; then one live `claude -p "run: sudo -n true" --permission-mode bypassPermissions --permission-prompts none` in a setting where the marker is unset | the hook blocks under `bypassPermissions` |
| D15 | VM | `sudo -n apt-get -s install adb` (simulation) and `sudo -n env \| grep -ci proxy` | whether apt reaches the mirror through the proxy under `env_reset` |
| D16 | VM | after a limit hit: `claude -p "Reply with OK" --output-format stream-json --verbose > out.jsonl 2> err.txt; echo $?`, then inspect the last line and `err.txt` | exit code, stream and `result` fields for the usage-limit case |
| D17 | VM | with the login removed in a throwaway `CLAUDE_CONFIG_DIR=$(mktemp -d)`: `claude -p "Reply with OK" --output-format stream-json --verbose; echo $?` | exact output and exit code for "Not logged in"; never touch the real credentials file |
| D18 | host | `sbx secret --help` and `sbx secret set --help` | whether `CLAUDE_CODE_OAUTH_TOKEN` can be injected as a secret (only for the optional long-lived token) |

## 9. Known risks

- R-4: a background process started through `sbx exec` may die at exec exit, or the VM may stop when sessions end. The run then silently ends. Watch the `STATUS.md` heartbeat age from the host (D5).
- R-5: host sleep may suspend the VM. Use `caffeinate` (D4).
- R-12: login expiry or revocation during a multi-day run is only documented as a 3-day warning; refresh may not work unattended, and the exit codes and streams of auth and usage-limit failures in `claude -p` are not documented (D16, D17). Mitigation: `AUTH-EXPIRED` plus `NEEDS-OWNER`, `watch-status.sh`, optionally the long-lived token.
- R-13: elevation inside the VM gives root over the mounted project tree and the VM. The VM is the boundary; the guard allowlist is hygiene, not security. Secret-read denies and the network policy still apply. Installs are recorded in the manifest, so they are reviewable in the diff.
- Isolation caveat (direct mount): the agent can write host-visible scripts, hooks and settings that you might later run. Hence section 0: read the host scripts, the guard and the settings before use, and again after runs.
- R-14: until D14 passes, an elevation command is protected only by the host user-level deny of section 5; treat it as forbidden everywhere.
