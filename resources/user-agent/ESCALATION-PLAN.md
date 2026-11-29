# Privilege-escalation plan for agent-sandbox

Goal: whatever the agent does, the worst case stays inside `/Users/agent-NAME`, its own temp dir
`/private/tmp/agent-NAME`, and the hosts on its allowlist.
Run `sudo ./agent-sandbox.sh audit NAME` after `create`, after every macOS update, and before sensitive
tasks. Run the manual checklist (TEST-CHECKLIST.md) once per macOS major version: most macOS behaviour
this plan relies on is **unverified** until that checklist passes on your machine.

## What actually holds (read this first)

| Layer | Boundary for | Survives a Seatbelt escape? | Main residual |
|---|---|---|---|
| Separate standard user (no password, no sudo, no SecureToken, home 700) | **Files** (Unix permissions) | yes | Anything group-`staff`- or world-readable: homes not 700, `/Users/Shared`, `/tmp`, drives that ignore ownership |
| Own launchd bootstrap (`launchctl asuser`) + no controlling terminal | **Your GUI session and terminal** | yes | Viewer must stay on the outer-tmux path; never `sudo -u agent-x` in your own terminal |
| pf anchor keyed on the UID + guard daemon | **Network** (TCP/UDP) | yes | ICMP, DNS via mDNSResponder, daemons fetching on the agent's behalf; up to 10 s if pf is disabled by other software |
| Allowlist proxy (runs as you, launchd-managed) | **Which hosts** | yes | Allowed hosts are channels (any API key works at `api.anthropic.com`); Host-header fronting inside TLS |
| Seatbelt profile | Raises cost: reads of other users' data, `/tmp`, your service data; helpers; Mach services; DNS | n/a | Escapable: launchd user domain, `simctl`, GUI login, copied binaries. **Not a boundary.** |

## Escalation vectors and responses

| # | Vector | Mitigation in the script | Residual / what you do |
|---|---|---|---|
| 1 | Becoming admin / sudo | Standard user, no password (`Password *`), `create` aborts if it lands in `admin`; `audit` checks `sudo -l -U`, admin group, SecureToken | Never add it to `admin`/sudoers. `setpw` gives it a password: only for a GUI login |
| 2 | **You executing agent output** (git config/hooks, editor tasks, `.claude` hooks, `.envrc`, Makefile, npm scripts, Xcode build phases) | `export` drops `.git` (history as bundles), editor/agent/devcontainer/direnv/mise configs, symlinks, exec bits | **Biggest practical risk.** Never run git, an editor, Claude Code or a build inside `/Users/agent-*`; clone from the bundle; review scripts before running |
| 3 | Agent controls your terminal through the viewer (`tmux detach-client -E`, TIOCSTI, OSC 52, passthrough) | Your tty is held only by a root client of a hardened outer tmux (tmux >= 3.3, clipboard/passthrough/titles off); agent's tmux client runs sandboxed in an outer pane; non-interactive agent commands run in a new session with stdin `/dev/null` and filtered output; `audit` checks `/dev/tty` is unopenable | Use only `watch`/`attach`/`shell`. Never `sudo -u agent-x ...` interactively; never `cat` agent files raw |
| 4 | Agent reaches **your** GUI session (pasteboard, open URL in your browser = egress as you, Apple Events) | Every agent process starts in its own bootstrap (`launchctl asuser`); Seatbelt denies pasteboard, Apple Events service, WindowServer, `appleevent-send`, `lsopen`; `audit` checks `managername` | Unverified which services reject a foreign UID by themselves; T-P1/T-P2 test it |
| 5 | Persistence: LaunchAgents/`launchctl` in `user/UID`, cron/at, login items | `/usr/lib/cron/cron.deny` + `at.deny`; helpers denied in Seatbelt; `stop`, `unlock`, `update`, a fresh `run` and the guard tear down `user/UID` and kill all agent processes; `audit` checks LaunchAgents, crontab, user-domain services | **Correction to the old plan:** a LaunchAgent does *not* need a GUI login - the agent can bootstrap jobs into its background `user/UID` domain. They run outside Seatbelt (pf/DAC still apply). Login items via BTM: check `sudo sfltool dumpbtm` after GUI logins |
| 6 | Reading your files | DAC (agent can't traverse a 700 home); Seatbelt denies `/Users`, `/Volumes`, `/tmp`, Homebrew `var`/`etc`, logs; `audit` FAILs on homes not 700 and on volumes ignoring ownership | `chmod 700` every human home; keep secrets out of `/Users/Shared`, world-readable `/tmp` files, `/opt`; uncheck "Ignore ownership" on external drives or eject them |
| 7 | Your services on loopback (adb, emulators, Metro, databases, Docker, dev servers) | Agent may initiate only to its proxy and its own port block; inbound pf rule drops connections to those ports unless the listener is the agent; `audit` lists squatters; Docker/Podman socket write test | The agent can still *listen* on other loopback ports (port squatting): don't let your tools auto-connect to well-known local ports while an agent runs; inbound-rule behaviour on lo0 unverified (T-N6) |
| 8 | Network exfiltration | pf (TCP/UDP from UID) + Seatbelt + proxy (443, names only, public IPs only, SNI must equal the CONNECT host, every decision logged) | Allowed hosts are channels. Use a **dedicated, spend-capped account/key per task**; keep the allowlist minimal; read the log |
| 9 | DNS / ICMP / daemon-mediated egress | `STRICT_DNS=1` by default; ICMP denied in Seatbelt; `STRICT_TRUSTD=1` available | After a Seatbelt escape DNS and ICMP are covert channels (pf `user` matches TCP/UDP only). Hostile code → VM |
| 10 | Firewall disabled or flushed by other software / OS update | Anchor in `/etc/pf.conf` (re-inserted at boot if removed); enabled with `-E`; guard every 10 s kills agent processes if pf is off or rules are gone | ≤ 10 s exposure; a VPN that reloads `/etc/pf.conf` keeps our anchor, one that loads its own main ruleset removes it (agents get killed) |
| 11 | Install/update windows | No pf relaxation ever; window = extra proxy allowlist (GitHub, Homebrew, Claude downloads), only after killing all agent processes; closed by trap, `lock`, `run`, reboot | Installers you run in `shell` during a window can fetch from those hosts: close it with `lock` when done |
| 12 | iOS Simulator | CoreSimulator denied unless `ALLOW_SIMULATOR=1`; GUI needs `setpw` + login | **Cannot be sandboxed by Seatbelt**: simulator processes and `simctl spawn` run as the agent outside the profile. With it on, protection = DAC + pf + proxy only. Prefer a Tart macOS VM for untrusted iOS work |
| 13 | Android emulator / Hypervisor.framework | Runs inside the sandbox when started from `shell`/Claude; own ports via `-port $AGENT_EMULATOR_PORT` and `ANDROID_ADB_SERVER_PORT`; window denied unless `ALLOW_GUI=1` (use `-no-window`) | Hypervisor escape = kernel-level risk (rare, patch macOS). Guest traffic leaves as the agent UID, so pf/proxy apply; start with `-http-proxy http://127.0.0.1:$PORT` |
| 14 | Credentials the agent holds | Token/API key in `~/.config/agent-sandbox/auth.env` or its own Keychain; `destroy` deletes the account | Never sign it into **your** claude.ai account (connectors via `mcp-proxy.anthropic.com` would follow); revoke the token after the task |
| 15 | Proxy as attack surface | Runs as you, `python3 -I -S`, root-owned code and allowlists, CONNECT-only, bounded headers/connections, sanitized log | A Python/asyncio parser bug would run as you. Keep CLT updated |
| 16 | Remote access after `setpw` | `audit` FAILs if Remote Login is open to all users; agent not in access groups | Restrict Remote Login and Screen Sharing to admins |
| 17 | Spotlight / Quick Look parsing agent files | none in script | Add the agent home to Spotlight Privacy; don't preview agent files in Finder |
| 18 | Kernel / OS local privilege escalation | none possible in a script | Keep macOS patched; SIP, Gatekeeper, FileVault on (`audit`). Hostile code → VM |
| 19 | Agent-authored task profile as root-parsed input | `--profile` file is read once by root: strict key whitelist (`TASK_SUMMARY TOOLS_BREW TOOLS_NPM TOOLS_PIP ALLOW_DOMAINS INSTALL_DOMAINS ALLOW_BROWSER` and the option keys), per-key regex, length and count caps, duplicate keys rejected, symlink and size checks, never `eval`/`source` | Allowed hosts are channels: the owner reads the profile and the consent delta before typing the name |
| 20 | Package-manager supply chain (brew/npm/pip) | Installs run only inside the install window, with packages as positional arguments (no shell expansion); npm `--ignore-scripts` is UNCONFIRMED; registry hosts come only from the owner-approved `INSTALL_DOMAINS`, none ship in the script | A malicious package runs later inside the sandbox (DAC + pf + proxy still apply). Pin and review what is in `requested-tools` |
| 21 | Browser (Playwright Chromium) | Installed only in the install window, from hosts the owner listed in `INSTALL_DOMAINS`; no built-in host, no launcher, no Chromium switches, `ALLOW_GUI=0`; direct egress is blocked by pf | The install command, Chromium switches and Chromium under Seatbelt are unverified (T-W7); a browser is a large parser attack surface running as the agent |
| 22 | Bypass-permissions mode | Only `run` starts Claude with `--dangerously-skip-permissions`, and `run` refuses unless pf, the anchor and the proxy are active | Seatbelt is escapable, so DAC, pf and the proxy carry the load; Claude's own prompts no longer protect anything |
| 23 | Workspace `import` | Agent stopped and its processes killed first; copy staged in a root-owned directory then moved to `workspace/import-*`; no symlinks; secrets excluded per `CLAUDE.md` (`.env*`, `secrets/`, `*.pem`, `*.key`, `*.jks`, `.keys/`, `id_rsa*`, ...); setuid/setgid stripped; size capped by `IMPORT_MAX_KB`; SRC must be inside the owner's home, not `Library` or a hidden directory, resolved with `pwd -P`; paths inside the agent's own home/state refused. A positive rule, not a denylist | Only import trees you would hand to a stranger; the excludes are a safety net, not a review |
| 24 | Persistence and Aqua tripwires | Guard kills the agent's processes and writes `/var/agent-sandbox/NAME/tripped` on persistence artefacts (e.g. LaunchAgents) or an Aqua/GUI bootstrap; `run` refuses while the marker exists; the Aqua tripwire is exempt when `ALLOW_GUI=1`, `ALLOW_SIMULATOR=1` or the account has a password | Up to 10 s between check cycles; macOS behaviour unverified until T-W10/T-W12 pass |

## Consent model

- Anything beyond the baseline needs the owner typing the sandbox name in a terminal at `create`
  (non-TTY input refuses). The consent delta is recorded in `/var/agent-sandbox/NAME/consent.log`.
- Baseline (no consent needed): default allowlist, no browser, no simulator, no GUI, `STRICT_DNS=1`,
  `STRICT_TRUSTD=0`, no extra local ports, no extra packages or install domains.
- Runtime changes are only the owner-run `allow`, `unlock`, `lock` and option edits.
- There is deliberately no agent-callable approval path.

## Incident response

1. `sudo ./agent-sandbox.sh stop NAME` - kills every agent process, logs out its GUI session, tears
   down its launchd domain, stops the proxy. Firewall rules stay loaded.
2. `sudo ./agent-sandbox.sh audit NAME`; read `/var/agent-sandbox/NAME/var/proxy.log` and
   `/var/agent-sandbox/guard.log`.
3. Revoke the token/API key the agent used.
4. `sudo ./agent-sandbox.sh destroy NAME`; recreate if needed.
5. After a tripwire (`status` shows `tripwire: TRIPPED`): read `/var/agent-sandbox/guard.log`, inspect
   the artefact, remove the artefact, then remove `/var/agent-sandbox/NAME/tripped` before `run`.
6. If you ran anything from its tree, attached to it outside this script, or suspect a kernel-level
   escape: treat your account as compromised, rotate your credentials, move the workload to a VM.

## Honest limits

- `sandbox-exec` is deprecated but enforced, and Anthropic's sandbox-runtime uses it too. Here it is a
  cost-raiser; DAC and pf are the boundaries.
- A separate user is not a VM: shared kernel, shared hardware, and anything **you** run from its output
  can cross it.
- Several mechanisms are unverified until TEST-CHECKLIST.md passes: pf `user` matching on lo0 (both
  directions), SBPL rule ordering and the `lsopen`/`appleevent-send` operations, `launchctl asuser` for
  an account with no GUI session, `TIOCSTI` behaviour, and whether Claude Code runs with `STRICT_DNS=1`.
- The default allowlist follows Anthropic's network-configuration docs as of October 2026. Watch the
  log for DENY lines after Claude Code updates and add only what is genuinely required.
- Browser install and sandboxing, npm/pip flags, tripwire C (Aqua) and bypass mode are unverified until
  the new `T-W` rows pass.
- Unconfirmed external contracts: npm, PyPI and Playwright download hosts, the Playwright browsers-path
  variable, Chromium switches, and package-manager flags (`npm install -g --ignore-scripts --prefix`,
  `pip install --user`). The owner must confirm them against official documentation once the
  documentation hosts are allowed.
