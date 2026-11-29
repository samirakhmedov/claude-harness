# agent-sandbox review

Scope: `agent-sandbox.sh` and `ESCALATION-PLAN.md` as attached. Nothing here has been run on a Mac.
What *was* run (Linux): `bash -n`, shellcheck 0.10 (clean at warning level), a scan for bash-4-only
syntax (none), a harness that generates every helper file (guard, pf rules, Seatbelt profile,
viewer command) and syntax-checks them, and an integration test of the proxy (allowlist, denials,
SNI check against real Python-generated ClientHellos). Every macOS behaviour below is marked
**verified** (with the source) or **unverified** (with a command to check it on a Mac).

Severity = impact x likelihood for this use case (a mostly-trusted agent that may be
prompt-injected or run hostile repo code). Confidence = how sure I am the problem is real.

## Summary

| # | Sev | Finding | Conf. |
|---|---|---|---|
| C1 | Critical | `watch`/`attach`/`shell` hand agent-controlled code an unsandboxed process on **your** terminal | High |
| C2 | Critical | Agent processes run in **your** GUI bootstrap namespace (pasteboard, LaunchServices, Apple Events) | Medium |
| C3 | Critical | Loopback allowlist (5037, 5554-5585, 8081) reaches **your** adb, emulators and Metro (RCE CVE) | High |
| H1 | High | Seatbelt is cheap to escape, so Unix permissions are the real file boundary - and they are not checked | High |
| H2 | High | pf lifecycle: copied pf.conf clobbers other anchors, goes stale, and fails open when pf is disabled | High |
| H3 | High | `unlock`/`update`/`create` flush the agent's pf rules: unrestricted egress for any leftover agent process | High |
| H4 | High | Proxy checks only the CONNECT host, not the TLS SNI: domain fronting through shared CDNs | Medium |
| H5 | High | Login: the profile blocks `/usr/bin/security`, which Claude Code uses for its macOS Keychain credentials; allowlist outdated | Medium |
| H6 | High | Signing the agent into your own claude.ai account gives it your claude.ai connectors | Medium |
| H7 | High | DNS, ICMP and daemon-mediated egress are open by default | High |
| H8 | High | `export` keeps `.git/config`, editor tasks and agent configs that execute when you open/use the tree | High |
| M1 | Medium | pf "pass established" rule silently gets `flags S/SA keep state`: replies (OAuth callback) are dropped | High |
| M2 | Medium | Password on command lines (`sysadminctl -password`, `dscl -passwd pw`); SecureToken unmanaged | High |
| M3 | Medium | `cron.deny` path: man page says `/usr/lib/cron/`; `/var/at` works only via a symlink | Medium |
| M4 | Medium | Proxy lifecycle (nohup + pid file): stale PID can kill your process; no restart; `nc -z` trusts squatters | High |
| M5 | Medium | Read/write leaks under `(allow default)`: `/tmp`, Homebrew `var/`, logs, all of `/dev`, any unix socket | High |
| M6 | Medium | Port squatting: the agent can listen where your tools expect a trusted local service | Medium |
| M7 | Medium | Bash pitfalls: word-split `$(agent_env)`, relock trap misses EXIT, `&&` as last statement, `usage` after `cd /` | High |
| M8 | Medium | After `setpw`, Remote Login/Screen Sharing may admit the agent if not restricted to admins | Medium |
| M9 | Medium | Viewer tmux: tmux < 3.3 always forwards passthrough; your tmux config may enable OSC 52 | High |
| L1 | Low | `allow` accepts `.com`, `..`, duplicates | High |
| L2 | Low | Proxy robustness: unbounded headers, no idle timeout, truncates half-closed streams, unbounded log | High |
| L3 | Low | `destroy` leaves `/tmp` files, crontab tabs, the launchd user domain | High |
| L4 | Low | Homebrew in `~/homebrew` builds most formulae from source (non-default prefix) | High |

---

## Critical

### C1. The viewer gives agent code your terminal
**Evidence.** `attach` runs `sudo -u agent tmux attach` directly on your tty, *without* `sandbox-exec`;
`watch` does the same inside a pane. The tmux *server* is the agent's (sandboxed) process, and a tmux
server can tell an attached client to replace itself with a shell command: `detach-client -E` exists
since tmux 2.4 ([tmux_interface docs](https://docs.rs/tmux_interface/latest/tmux_interface/commands/clients_and_sessions/detach_client/struct.DetachClient.html), verified).
So `tmux -S ~/.tmux.sock detach-client -E 'cmd'` from inside the sandbox runs `cmd` as the agent
**outside Seatbelt**, in your bootstrap namespace (C2), with **your terminal** as stdin/stdout and
controlling tty. From there `TIOCSTI` can push keystrokes into your shell's input queue, which run
as you after the client exits (unverified on current macOS: check with
`perl -e 'require "sys/ioctl.ph"; ioctl(STDIN, &TIOCSTI, "x")'` as another user in your terminal).
`shell` has the same problem without tmux: it `exec`s the agent's zsh on your tty. `create`/`update`
run downloaded install scripts as the agent on your tty.
**Fix (implemented).** Your terminal is only ever held by a root tmux client of a hardened *outer*
server (`-f /var/agent-sandbox/outer-tmux.conf`: clipboard off, passthrough off, titles off). The
agent's client runs inside an outer pane, as the agent, **under sandbox-exec**, via `launchctl asuser`.
`detach -E` then runs sandboxed on a pty that is not yours. `shell` is now a sandboxed tmux session
viewed the same way. Every non-interactive agent command runs with stdin `/dev/null`, output piped
through a control-character filter, and in a **new session** (a small `setsid` wrapper), so it has no
controlling terminal and cannot open `/dev/tty`. `audit` tests that.
**Confidence.** High that the path exists; medium on TIOCSTI specifics.

### C2. Agent processes sit in your GUI session's Mach namespace
**Evidence.** `sudo -u` does not switch the bootstrap namespace; Mac admins use `launchctl asuser UID sudo -u USER`
precisely because `sudo -u` alone stays in the caller's ([Fleet PR comment](https://github.com/fleetdm/fleet/pull/44466),
[Scripting OS X](https://scriptingosx.com/2020/08/running-a-command-as-another-user/), verified). The
original only used `asuser` when the agent had its own GUI login. With `(allow default)`, Mach lookups
then reach services of *your* session: the pasteboard (your copied passwords), LaunchServices (open a URL
in **your** browser, i.e. egress as you, bypassing pf and the proxy), Apple Events. Which of these
services reject a foreign UID is **unverified**; Anthropic's sandbox-runtime denies Apple Events and
Launch Services opens by default because a launched app runs outside the sandbox
([sandbox-runtime README](https://github.com/anthropics/sandbox-runtime), verified).
Denying `/usr/bin/open` and `osascript` by path does not help: any program can call the same APIs.
**Fix (implemented).** Every agent process starts via `launchctl asuser $UID` (its own bootstrap);
Seatbelt also denies `com.apple.pasteboard.1`, `com.apple.coreservices.appleevents`,
`com.apple.windowserver.active` (unless `ALLOW_GUI=1`), `appleevent-send` and `lsopen` (the last two
compile-tested at create; dropped with a warning if the macOS release rejects them). `audit` flags
agent processes whose `launchctl managername` is `Aqua` while the agent has no GUI session.
**Check on a Mac:** `sudo launchctl asuser $(id -u agent-x) sudo -u agent-x launchctl managername`
should print `Background`, and `sudo -u agent-x launchctl managername` from your Terminal likely prints `Aqua`.

### C3. "Allowed" loopback ports are your services
**Evidence.** pf allowed the agent to *initiate* to 5037 (the adb server: whoever started it first,
typically your Android Studio, with your phones attached), 5554-5585 (your emulators' consoles and adbd),
and 8081 (Metro). The Metro dev server's `/open-url` endpoint had an unauthenticated OS-command
injection, CVE-2025-11953, CVSS 9.8, in CISA's KEV list ([NVD](https://nvd.nist.gov/vuln/detail/CVE-2025-11953), verified):
the agent could run code **as you** through it. Traffic to your own LAN IP also goes over lo0, so
services bound to 0.0.0.0 count too.
**Fix (implemented).** Per-sandbox ports derived from the UID: proxy `20000+uid%10000`, a private block
`30000+(uid%1000)*10 .. +9` (adb server = first, Metro = second), and one emulator pair at the top of the
emulator range (`5680-2*(uid%60)`). The environment sets `ANDROID_ADB_SERVER_PORT`, `RCT_METRO_PORT`,
`AGENT_EMULATOR_PORT` (start the emulator with `-port $AGENT_EMULATOR_PORT`). An inbound pf rule drops
connections to those ports unless the *listener* is the agent (pf documents `user` on inbound as the
listening socket's owner, [pf.conf](https://forums.freebsd.org/threads/pf-nat-rule-for-a-specific-user.84640/post-562114), verified for pf;
**unverified on macOS lo0** - test T-N6). `audit` lists anyone else listening on the agent's ports.
Residual: emulator console ports must be even and within 5554-5682 (emulator restriction, from memory -
unverified), so two agents whose UIDs differ by a multiple of 60 collide.

---

## High

### H1. Seatbelt is a speed bump; Unix permissions are the file boundary
**Evidence.** Cheap ways out of Seatbelt that keep the agent UID: copy `/bin/launchctl` (or call
launchd over XPC from Python) and bootstrap a job into the agent's own `user/UID` domain - it runs
outside the sandbox; `xcrun simctl spawn` (CoreSimulator launches it); any LaunchServices open; a GUI
login (`setpw`). Path-based `process-exec` denies are bypassed by copying the binary. After that, only
DAC protects your data - and macOS user homes are commonly `750` with group `staff`, which every local
account is in (unverified on your Mac: `stat -f %Lp ~; id -Gn agent-x`). External drives mounted with
"ignore ownership" are readable and writable by everyone; `/Users/Shared` and world-readable files in
`/tmp` are readable.
**Fix (implemented).** `audit` hard-FAILs on any other human home that is not `700` and on mounted
volumes with `noowners`, lists world-readable `/Users/Shared` files, and plants a canary in `/tmp` to
show DAC-only exposure. `stop` and every widened window tear down `user/UID` (`launchctl bootout`) and
kill all agent processes. `ALLOW_SIMULATOR` defaults off (CoreSimulator denied). The plan states plainly
which layer stops what after a Seatbelt escape.

### H2. pf lifecycle
**Evidence.** Apple's default `/etc/pf.conf` warns that the main ruleset must not be flushed because
system services insert anchors into it at runtime, and that components should enable pf with `-E`/`-X`
reference counting ([default pf.conf text](https://gist.github.com/allenfantasy/502f2d33ee191e7d994f550fa8c49db1),
[pfctl(8)](https://leancrew.com/all-this/man/man8/pfctl.html), verified). The original loaded a
*copy* of `/etc/pf.conf` at every boot and create (flushing other software's dynamic anchors; ignoring
later OS edits), enabled with `-e`, appended the anchor after `com.apple/*`, and never noticed pf being
disabled by anyone else (`pfctl -d` from a VPN app) - at which point the agent UID is unfiltered.
Little Snitch is not affected (it uses a Network Extension, not pf - from memory, unverified).
**Fix (implemented).** Edit `/etc/pf.conf` in place (backup in `/var/agent-sandbox`), insert the anchor
*before* `anchor "com.apple/*"`, syntax-check with `pfctl -nf` first. Enable with `-E` (token kept). A
guard LaunchDaemon runs at boot and every 10 s: at boot it re-inserts the anchor if an update removed it
and loads everything; afterwards it never reloads the main ruleset. If pf is disabled or our anchor
reference vanished it kills every agent process (fail-closed); if one sandbox's rules vanished it reloads
that anchor and kills that agent if it can't. The main ruleset is reloaded only at boot, at `create`,
or on an explicit `lock` when the anchor is missing (with a warning). Window of exposure: up to 10 s.

### H3. "Unlock" flushed the firewall
**Evidence.** `unlock_net` ran `pfctl -a agent-sandbox/NAME -F rules`: the agent UID had the whole
internet, for every agent process, not just the installer - including anything double-forked out of
tmux or registered with launchd. `has_session` only checked the tmux session.
**Fix (implemented).** pf is never relaxed. An "install window" adds a root-owned second allowlist
(GitHub, Homebrew's ghcr.io/bottles/API, `downloads.claude.ai`, `storage.googleapis.com`) that the proxy
reads; everything still goes through the proxy and is logged. Before opening it, all agent processes
are killed and the launchd user domain torn down; it refuses while Claude runs or a GUI session exists;
an EXIT/INT/TERM trap closes it; the guard closes all windows at boot. Installs run sandboxed.

### H4. No SNI check in the proxy
**Evidence.** Only the CONNECT host was checked. Inside the tunnel the agent can send a ClientHello for
a different name; a shared CDN edge routes by SNI, so "allowed host's IP + other tenant's SNI" reaches
an arbitrary site. Exploitability depends on the CDN in front of each allowed host (unverified).
**Fix (implemented, tested).** The proxy reads the full ClientHello (multi-record capable), requires
SNI == CONNECT host, forwards the bytes it read, and logs `SNI mismatch` otherwise; IP-literal CONNECTs
are refused; plaintext in the tunnel is dropped. Residual: an HTTP `Host` header that differs from SNI
inside TLS cannot be seen without TLS interception (sandbox-runtime offers interception for this).

### H5. Claude Code login and the allowlist
**Evidence.** Claude Code on macOS stores OAuth credentials in the login Keychain under
`Claude Code-credentials`, created through `/usr/bin/security` ([Silverfort research](https://www.silverfort.com/?p=20709), verified).
The profile denied exec of `/usr/bin/security`, so a `/login` cannot persist. A user that never logged
in graphically may also have no unlocked login keychain (unverified). The allowlist had
`console.anthropic.com` (not in the docs) and lacked `claude.com` (sign-in redirect); current required
hosts are `api.anthropic.com`, `claude.ai`, `claude.com`, `platform.claude.com`
([network-config docs](https://code.claude.com/docs/en/network-config), verified).
`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` and `DISABLE_AUTOUPDATER` are current, and the former
implies the latter ([env-vars docs](https://code.claude.com/docs/en/env-vars), verified). Claude
Code honours `https_proxy`/`HTTPS_PROXY`, does not support SOCKS, and never proxies its localhost
WebSockets (verified, same network-config page).
**Fix (implemented).** `security` no longer denied (it can only reach the agent's own keychain). The
recommended login is `claude setup-token` run in the agent's sandboxed shell, saved as
`CLAUDE_CODE_OAUTH_TOKEN` (or a spend-capped `ANTHROPIC_API_KEY`) in `~/.config/agent-sandbox/auth.env`,
which `run` sources. `~/.claude/settings.json` gets the proxy and privacy variables too (background
sessions read settings, not the shell). `CLAUDE_CODE_CERT_STORE=bundled` avoids the OS trust store.
OAuth callback with a browser running as you: pf now passes the agent listener's replies (M1); whether
`setup-token`/`/login` uses a localhost callback or a pasted code in this setup is **unverified** (T-L2).

### H6. Your claude.ai connectors
**Evidence.** claude.ai connectors are enabled by default for claude.ai-authenticated users and route
through `mcp-proxy.anthropic.com` (verified, network-config docs). Logged in as *you*, the agent would
inherit Gmail/Drive/Slack-style connectors you set up on claude.ai.
**Fix (implemented).** `mcp-proxy.anthropic.com` is not allowlisted, `ENABLE_CLAUDEAI_MCP_SERVERS=false`
is set, and the docs insist on a dedicated account.

### H7. Egress that pf and the proxy don't see
**Evidence.** pf's `user` keyword matches only TCP and UDP sockets ([pf.conf(5)](https://forums.freebsd.org/threads/pf-nat-rule-for-a-specific-user.84640/post-562114), verified).
DNS is sent by `mDNSResponder`, not the agent UID. ICMP sockets (`ping`) are not UID-matched. Daemons
that fetch on a caller's behalf, e.g. `trustd` (certificate URLs), are another path; sandbox-runtime
documents trustd access as a potential exfiltration vector (verified, README). setuid-root network
helpers (`traceroute`) create root-owned sockets that `user` rules don't match (unverified:
`ls -l /usr/sbin/traceroute`).
**Fix (implemented).** `STRICT_DNS=1` is now the **default** (resolver socket and `dnssd` Mach service
denied in Seatbelt; the proxy resolves allowed names). Seatbelt's `(deny network*)` covers ICMP for
sandboxed processes; `audit` notes ICMP outside Seatbelt. `STRICT_TRUSTD=1` is offered (breaks
`/usr/bin/curl` and Apple `git`, so off by default). Residual documented: after a Seatbelt escape, DNS
and ICMP are covert channels; use a VM for hostile code.

### H8. Exported trees still execute things
**Evidence.** The export kept `.git/` except `hooks/`: `.git/config` can set `core.fsmonitor`,
`core.hooksPath`, `core.sshCommand`, clean/smudge filters - commands that run when *you* run `git status`.
Also kept: `.vscode/tasks.json` (run-on-folder-open), `.claude/settings.json` hooks, `.mcp.json`,
`.mise.toml`, `.devcontainer`.
**Fix (implemented).** `.git` is excluded; history is exported as `git bundle` files created by the
agent (sandboxed) - cloning from a bundle runs none of the agent's config. Editor, agent, devcontainer,
direnv/mise configs are excluded; symlinks removed; modes reset to 644/755. Makefiles, `package.json`
scripts and build phases remain - review before running.

---

## Medium

**M1. pf rule 3 needs `no state`.** pf.conf: `flags S/SA` is applied by default unless `no state` is given
(verified, pf.conf man page via [Oracle's pf.conf(7)](https://docs.oracle.com/cd/F16636_01/html/E73434/pf.conf-7.html)).
So "pass established" only matched SYNs, which rule 2 had already blocked; the agent's SYN-ACK to your
browser fell through to the final block. Fixed: `pass out quick on lo0 proto tcp ... user UID no state`.
Whether `user` matches on lo0 at all is unverified (T-N1 to T-N3 test it).

**M2. User creation.** `-password "$pw"` and `dscl . -passwd user pw` put the password in argv (visible
to `ps` for its lifetime; whether macOS shows other users' arguments is unverified:
`sudo -u agent-x ps -axww -o user,args | grep -v agent-`). Fixed: account created with `dscl` and
`Password "*"` (cannot log in at all), `IsHidden 1`, UID 601+. Accounts created this way get no
SecureToken, so they cannot unlock FileVault at boot (expected; `audit` FAILs if one appears).
`setpw` uses `sysadminctl -resetPasswordFor U -newPassword -`, where `-` makes it prompt
([usage text](https://gist.github.com/rtrouton/98081860705ec8391bed01a80d14c720), verified), falling back to
`dscl . -passwd` (prompts when the password is omitted - unverified). `createhomedir` is optional:
the script creates the home itself if it's absent.

**M3. cron/at deny files.** crontab(1) on macOS 15.2 documents `/usr/lib/cron/cron.allow` and
`cron.deny` ([man page](https://leancrew.com/all-this/man/man1/crontab.html), verified). `/var/at`
works only if `/usr/lib/cron` is a symlink to it (unverified: `ls -l /usr/lib/cron`). The script now
writes via `/usr/lib/cron/`, warns if `cron.allow` lists the agent, and `audit` checks that `crontab -l`
is *refused* outside Seatbelt. `at` is disabled by default on macOS (atrun not loaded; unverified:
`launchctl print system/com.apple.atrun`).

**M4. Proxy lifecycle.** A stale `proxy.pid` can name a recycled PID (yours) that `stop` then kills; a
dead proxy is never restarted; `nc -z` succeeds if anyone, including the agent, listens on the port.
Fixed: the proxy is a launchd job (`UserName` = you, `KeepAlive`, `-I -S` Python) bootstrapped from a
root-owned plist in the state dir (not loaded at boot: after reboot there is no network until `run`);
`start_proxy`/`status` check the listener's owner with `lsof`.

**M5. Leaks under `(allow default)`.** Reads now denied: `/private/tmp`, `/private/var/tmp` (agent gets
`/private/tmp/agent-NAME` instead), `/opt/homebrew/{var,etc}`, `/usr/local/{var,etc}` (your databases,
service configs and logs), `/Library/Logs`, `/private/var/log`. Writes to `/dev` narrowed to null, zero,
tty, ptmx, ttys*, fd, dtracehelper. Unix-socket *connects* restricted to the agent's own dirs and syslog
(docker/podman sockets, your IDE sockets in `/tmp`). `/private/var/folders` stays (per-user, DAC-protected).
Deny-default would be stronger but needs a per-tool Mach allowlist that I can't test; the current profile
is allow-default + targeted denies, with the boundary carried by DAC/pf (H1).

**M6. Port squatting.** The agent can still `bind` any loopback port, e.g. 5037 when your adb isn't
running, so your Android Studio would talk to the agent's adb server. `audit` lists agent listeners on
foreign ports only indirectly (inspect `lsof -nP -iTCP -sTCP:LISTEN -u agent-x`, checklist T-N7).
Not fixed in code: restricting bind breaks OAuth callbacks on random ports.

**M7. Bash.** `$(agent_env)` was word-split and glob-expanded (and imported your `TERM`); now an array.
`with_network`'s trap missed EXIT, so a `die` inside left the network open; now EXIT/INT/TERM.
`[ -f x ] && cmd` as a function's last statement returns 1 under `set -e`; all such spots rewritten
as `if`. `usage` read `"$0"` after `cd /`, so `sudo ./agent-sandbox.sh help` failed (found by the
smoke test; fixed with an absolute `SELF`). Functions run inside `cmd || rc=$?` have `set -e`
disabled; the install step therefore checks pipeline status explicitly. No bash-4 syntax.

**M8. Remote access after `setpw`.** If Remote Login is on and the `com.apple.access_ssh` group doesn't
exist, every account with a password can SSH in (unverified). `audit` FAILs on that combination.

**M9. Viewer escapes.** tmux before 3.3 forwards DCS passthrough to the outer terminal unconditionally;
`set-clipboard` lets panes set your clipboard (OSC 52) depending on config. The script now requires
tmux >= 3.3 and uses its own outer config instead of root's/yours.

**Spotlight / Quick Look (not fixed, documented).** Your `mds` indexes the agent's files and
importers parse them (Apple-sandboxed). Quick Look generators run when you preview them in Finder.
Add `/Users/agent-NAME` to Spotlight Privacy; don't browse the agent tree in Finder.

## Low
- **L1** `allow` now lower-cases, requires a real name (`.com`, `a..b`, `x;rm` rejected), dedupes.
  Public suffixes like `.co.uk` are still accepted: don't wildcard them.
- **L2** Proxy: header count/line limits, 256 concurrent tunnels, 15-minute whole-tunnel idle timeout,
  half-close instead of cancelling on the first EOF (long streaming responses no longer truncated),
  log rotation at 50 MB, tries up to three public addresses, IPv4-mapped addresses normalised.
- **L3** `destroy` also removes `/tmp` leftovers, crontab tabs, the launchd user domain, the GUI session.
- **L4** Homebrew outside `/opt/homebrew` mostly builds from source; slow but functional.

## Things that were right
Separate non-admin user; pf keyed on UID; proxy running as you with root-owned code and allowlist;
public-IP-only dialling; sanitized log streams; the instinct to treat `sandbox-exec` as one layer.
Seatbelt sandboxes are inherited by the whole process tree, so tmux panes are covered (verified for
sandbox-exec via sandbox-runtime's README). `(local ip "localhost:*")`/`(remote ip "localhost:*")` is the
form sandbox-runtime uses for its port restriction (README describes it; exact syntax unverified - the
script compile-tests the profile at every `run`). SBPL "later rule wins" ordering and firmlink matching
are unverified; the profile lists both `/Users/...` and `/System/Volumes/Data/Users/...`, and `audit`
tests reads and writes empirically.

---

## Architecture opinion

**The design is sound for its threat model; keep it.** One user per task + UID-keyed pf + a logging
allowlist proxy is a reasonable boundary for a cooperative agent that might be prompt-injected. The
problems were in the plumbing (C1-C3, H2-H3), not the idea. Two honest corrections to the model:
the file boundary is **DAC**, and the network boundary is **pf + proxy**; Seatbelt only raises the cost.

| Option | Prefer it when | Trade-offs |
|---|---|---|
| **This design** (user + pf + Seatbelt + proxy) | You need native macOS tooling: Xcode, iOS Simulator, Android emulator with Hypervisor.framework, Keychain, per-task accounts on one Mac | Shared kernel; Seatbelt deprecated and escapable; Simulator runs outside Seatbelt; DNS/ICMP residuals |
| **Tart (macOS VM)** | Hostile code, untrusted repos, or iOS work you want contained: a macOS guest runs Xcode and Simulator inside the VM | Large images, Apple's two-VM licence limit, slower; nested virtualisation for the Android emulator inside a macOS guest is likely unavailable (unverified) |
| **Lima / Apple `container`** | Linux-only stacks (Node, Python, Go backends) | No Xcode/Simulator. `container` runs one lightweight VM per container but needs Apple silicon and macOS 26 ([apple/container](https://github.com/apple/container), verified); you still need an egress proxy for domain filtering |
| **sandbox-runtime (srt)** | Inside the agent account, to sandbox Claude's Bash tool and MCP servers per command; its proxy adds features (resolved-address checks incl. host interfaces, optional TLS termination) | Same Seatbelt mechanism, same user: not a replacement for the separate account. Nested `sandbox-exec` inside this profile probably fails (unverified), so use srt *instead of* this script's Seatbelt for a given process, or inside a VM |

Recommended split: this script for day-to-day native work; a Tart VM for anything you would not run
on your Mac yourself; srt as the inner layer once you move a workload into a VM or drop this Seatbelt layer.
