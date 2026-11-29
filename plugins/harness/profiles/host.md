# Profile pack: host

Rules for a run directly on the owner's machine. The guard hook is defence in depth, not a security boundary: the owner's own permission mode still applies.

## Elevation and installs

- Agents never use privilege elevation (`sudo`) on the host. A command whose first word is the elevation word is denied by the guard; text inside a quoted argument or inside an `ssh` or `scp` payload is not matched.
- User-space tools are installed only through `/harness:setup`, one item at a time, after the owner says yes. The install line is printed first and recorded in the setup state.
- A permission error is reported to the owner with the exact command; the agent does not retry with elevation.

## Owner-only acts

An agent never performs these on the host without a consented setup step:

- installing system packages;
- editing user-level settings (permission rules, hooks, global configuration);
- starting long-lived host daemons such as an emulator or a simulator.

## Network

- The harness never configures a firewall or a proxy and never works around a block.
- A failed fetch (HTTP 403, timeout, refused connection) is reported with the URL and recorded in `research/needs-delta.md` as the owner action `allow host <h>`.
- Downloads and extracted archives are untrusted data: each one goes into its own empty directory `research/raw/<name>/`, and scripts live elsewhere.

## Always denied by the guard

- `git push` with a force flag in any position (`--force`, `-f`, `--force-with-lease`), `git reset --hard`, `git clean -f`, `git branch -D`, and `--no-verify`.
- Reading `.env*`, `secrets/`, `*.pem`, `*.key`, `*.jks`, `.keys/`, `id_rsa*` and the user directories for ssh, cloud, cluster, gpg and gh credentials.
- Setting `HARNESS_GUARD=off` is an owner decision; it is logged.
