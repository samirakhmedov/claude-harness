# Profile pack: sbx

Rules for a run inside the sbx virtual machine (marker: `IS_SANDBOX=1`, a non-empty `SANDBOX_NAME`, Linux). The VM is the security boundary; the guard allowlist is hygiene.

## Elevation and installs

- Elevation (`sudo`) is allowed only inside this VM, only in the non-interactive form, and only for package installs: `sudo -n apt-get install ...`, `sudo -n apt-get update`, or a script from `profiles/sbx/provision/`.
- Every installed tool is recorded in the manifest directory `profiles/sbx/provision/` right after the install succeeds (`apt-packages.txt`, or `tools.lock`).
- The guard hook enforces this. A missing or broken guard means: do not use elevation.
- Elevation is never combined with a secret path or a sudoers file.

## Network

- The firewall answers a blocked HTTP or HTTPS request with 403. Read the response body and act on it; never work around a block (no other host, proxy or tunnel).
- `Approval required for <host>`: ask the owner to review it on the host with `sbx policy approval ls`, `sbx policy approval inspect <id>` and `sbx policy approval respond <id> --option <option-id>`.
- `Blocked by local rule` or `Blocked by org policy`: report it to the owner; a deny rule wins over allow rules.
- A host the run needs is recorded in `research/needs-delta.md` as the exact line `sbx policy allow network <host>` for the owner.
- The host machine is reached at `host.docker.internal:<port>`, never `localhost`; the port must be allowed by policy. Services started in the VM bind `0.0.0.0`.

## Owner-only acts

An agent never performs these: create the sandbox, change network policy, start the emulator on the host, `sbx login`, and `caffeinate`. The owner steps are in the owner runbook under `profiles/sbx/`.

## Always denied by the guard

Destructive git (force push in any flag position, `reset --hard`, `clean -f`, `branch -D`), `--no-verify`, and reads of secret files and credential directories, exactly as on the host.
