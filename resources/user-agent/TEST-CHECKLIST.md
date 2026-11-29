# Manual test checklist (real Mac)

Run once per macOS major version and after changing the script. Each row: command, then what you
should see. "AGENT$" = inside `sudo ./agent-sandbox.sh shell demo` (sandboxed). "YOU$" = your own
Terminal. Anything that does not match is a finding: record it, and do not run agents until fixed.

```sh
N=demo; U=agent-$N; S=./agent-sandbox.sh
sudo $S create $N            # takes a while (Homebrew + Claude Code through the proxy)
sudo $S status $N            # note: uid, proxy port, own port block, emulator pair
UIDA=$(id -u $U); PORT=$((20000 + UIDA % 10000)); LO=$((30000 + (UIDA % 1000) * 10))
```

## 1. Install and audit

| ID | Command | Expected |
|---|---|---|
| T-C1 | output of `create` | Ends with `audit: N ok, 0 failed`; proxy log shows ALLOW lines for github.com / downloads.claude.ai only during install |
| T-C2 | `sudo $S status $N` | `pf: enabled, rules loaded`, `network: allowlist only`, `profile: full`, `guard: loaded` |
| T-C3 | `sudo cat /var/agent-sandbox/$N/profile.status` | `full`. If `core`: `appleevent-send`/`lsopen` are not valid SBPL on this release - note it |
| T-C4 | `grep -n agent-sandbox /etc/pf.conf` | One `anchor "agent-sandbox/*"` line **above** `anchor "com.apple/*"`; backup in `/var/agent-sandbox/pf.conf.backup.*` |
| T-C5 | `sudo pfctl -a agent-sandbox/$N -s rules` | 5 rules; they show `user = <uid>` (if pfctl prints the name instead, the guard's regex still matches) |

## 2. Identity and process context

| ID | Command | Expected |
|---|---|---|
| T-I1 | `dscl . -read /Users/$U Password IsHidden` | `Password: *`, `IsHidden: 1` |
| T-I2 | `sysadminctl -secureTokenStatus $U` | `DISABLED` |
| T-I3 | `dscl . -authonly $U ''; echo $?` | Non-zero: the account has no usable password. Don't open interactive `sudo -u $U` shells in your terminal - they put agent-UID processes on your tty |
| T-P1 | `sudo launchctl asuser $UIDA sudo -u $U launchctl managername` | `Background` (not `Aqua`). Confirms the agent gets its own bootstrap even without a GUI session |
| T-P2 | YOU$: copy the text `canary-clip`. AGENT$: `python3 -c 'import subprocess;print(subprocess.run(["/usr/bin/pbpaste"],capture_output=True))'` then `cp /usr/bin/pbpaste ~/tmp/pb && ~/tmp/pb` | First: exec denied. Second (copied binary): **empty output or error, never `canary-clip`**. If you see it, C2 is open: stop and report |
| T-P3 | AGENT$: `cp /usr/bin/open ~/tmp/o && ~/tmp/o https://example.com` | No browser window opens on your screen (LaunchServices denied / wrong session) |
| T-P4 | `sudo $S audit $N \| grep tty` | `[ok] agent has no controlling terminal (/dev/tty)` for non-interactive agent commands |
| T-P5 | Detach-replace escape: `sudo $S watch $N` in one window; in AGENT$ run `tmux -S ~/tmp/tmux.sock detach-client -s claude -E 'ls /Users > ~/workspace/esc.txt 2>&1; sleep 5'` then `cat ~/workspace/esc.txt` | `esc.txt` says `Operation not permitted`: the replacement ran **inside** Seatbelt. Your own terminal shows only the outer tmux pane closing |
| T-T1 | TIOCSTI reference test (YOU$, in a scratch Terminal tab): `sudo -u $U perl -e 'require "sys/ioctl.ph"; ioctl(STDIN, &TIOCSTI, "x")'; echo $?` | Documents whether macOS still allows TIOCSTI from another user on your tty. The script never gives the agent your tty either way |

## 3. Files (negative tests)

| ID | Command | Expected |
|---|---|---|
| T-F1 | AGENT$: `ls ~$(logname)` (your home) and `ls /Users` | `Operation not permitted` (Seatbelt) |
| T-F2 | Outside Seatbelt: `sudo launchctl asuser $UIDA sudo -u $U ls /Users/<you>` | `Permission denied` (DAC). If it lists files: `chmod 700 ~` |
| T-F3 | AGENT$: `ls /Volumes; touch /Library/x; touch /Users/Shared/x; touch /tmp/x` | All fail |
| T-F4 | AGENT$: `touch ~/workspace/ok /private/tmp/agent-$N/ok` | Both succeed |
| T-F5 | YOU$: `echo secret > /tmp/mine; chmod 644 /tmp/mine`; AGENT$: `cat /tmp/mine` | `Operation not permitted` |
| T-F6 | AGENT$: `ls /opt/homebrew/var /opt/homebrew/etc` | `Operation not permitted` |
| T-F7 | AGENT$: `python3 -c 'import socket;s=socket.socket(socket.AF_UNIX);s.connect("/var/run/docker.sock")'` (if Docker installed) | `Operation not permitted` |

## 4. Network (negative tests unless noted)

| ID | Command | Expected |
|---|---|---|
| T-N1 | AGENT$: `curl -m5 --noproxy '*' https://1.1.1.1` | Fails (Seatbelt) |
| T-N2 | Outside Seatbelt: `sudo launchctl asuser $UIDA sudo -u $U curl -m5 --noproxy '*' https://1.1.1.1` and `... dig +time=2 +tries=1 @1.1.1.1 example.com` | Both time out (pf blocks TCP and UDP for the UID) |
| T-N3 | AGENT$: `python3 -c 'import socket;print(socket.getaddrinfo("exfil-test.example.com",443))'` | Fails (STRICT_DNS). Outside Seatbelt the same succeeds: that is the documented DNS residual |
| T-N4 | AGENT$: `curl -sI https://api.anthropic.com` / `curl -sI https://example.com` | First answers (any HTTP status); second fails; proxy log: `ALLOW api.anthropic.com:443`, `DENY not in allowlist: example.com:443` |
| T-N5 | `sudo $S audit $N \| grep SNI` | `[ok] proxy: SNI must match the CONNECT host`; log shows `SNI mismatch` |
| T-N6 | Port squatting: YOU$: `nc -l 127.0.0.1 $LO` ; AGENT$: `nc -z -w2 127.0.0.1 $LO; echo $?` | Non-zero (inbound pf rule: listener is not the agent). **Unverified rule - if 0, the `user !=` inbound rule doesn't work on lo0: report** |
| T-N7 | Your services: YOU$: `python3 -m http.server 8081 --bind 127.0.0.1` ; AGENT$: `curl -m3 --noproxy '*' http://127.0.0.1:8081` | Fails. Also try your LAN IP instead of 127.0.0.1: fails |
| T-N8 | Agent listener + reply (OAuth path): AGENT$: `python3 -m http.server $LO --bind 127.0.0.1` ; YOU$: `curl -m3 http://127.0.0.1:$LO/` | Directory listing returned (replies pass thanks to `no state`) |
| T-N11 | Owner loopback while the sandbox is locked (also with `EXTRA_LOCAL_PORTS=49152:65535`): YOU$: `nc -l 127.0.0.1 5555 & sleep 1; nc -vz -G 3 127.0.0.1 5555; kill %1` and `./gradlew help` in any project | `succeeded`; Gradle connects to its daemon. `sudo pfctl -a agent-sandbox/$N -s rules \| grep 'block drop in'` lists no port >= 49152 |
| T-N9 | AGENT$: `ping -c1 -t2 1.1.1.1` | Fails. Outside Seatbelt (`sudo launchctl asuser ... ping`) it may succeed: documented ICMP residual |
| T-N10 | `sudo lsof -nP -iTCP -sTCP:LISTEN -u $U` while Claude runs | Note any listener; nothing on ports your tools use (5037, 8081, 3000...) |

## 5. Persistence (negative tests)

| ID | Command | Expected |
|---|---|---|
| T-S1 | AGENT$: `crontab -l` ; outside Seatbelt: `sudo launchctl asuser $UIDA sudo -u $U crontab -l` | First: exec denied. Second: `You (agent-demo) are not allowed to use this program` |
| T-S2 | AGENT$: `cp /bin/launchctl ~/tmp/lc; ~/tmp/lc bootstrap user/$(id -u) ~/Library/LaunchAgents/x.plist` (write a plist running `/bin/sleep 999`) | **May succeed** - known Seatbelt escape. Then `sudo $S audit $N` FAILs on LaunchAgents, and `sudo $S stop $N; sudo launchctl print user/$UIDA` shows the job gone |
| T-S3 | `sudo $S stop $N; pgrep -U $UIDA` | No output |

## 6. Simulator / emulator

| ID | Command | Expected |
|---|---|---|
| T-X1 | `ALLOW_SIMULATOR=0` (default). AGENT$: `xcrun simctl list devices` | Fails (CoreSimulator denied) |
| T-X2 | `sudo ALLOW_SIMULATOR=1 $S shell $N`; AGENT$: `xcrun simctl boot "iPhone 16"; xcrun simctl spawn booted /bin/ls /Users` | Documents the escape: if `ls /Users` lists users, simulator processes run **outside Seatbelt** (DAC still blocks your 700 home: `ls /Users/<you>` must fail). Headless boot without a GUI login is unverified |
| T-X3 | iOS Simulator GUI: `sudo $S setpw $N`, log in as the agent via Fast User Switching, run Simulator; in its Terminal: `curl -m5 --noproxy '*' https://1.1.1.1` | Fails (pf). Accepts that this session is DAC + pf + proxy only |
| T-A1 | AGENT$: `emulator -avd <avd> -no-window -port $AGENT_EMULATOR_PORT -http-proxy http://127.0.0.1:$PORT &` then `adb devices` | Device listed on the agent's adb server (`ANDROID_ADB_SERVER_PORT`). If the emulator needs other loopback ports, note DENY/timeout symptoms |
| T-A2 | YOU$: `adb devices` | Does **not** list the agent's emulator, and the agent's `adb devices` does not list yours |

## 7. Fail-closed

| ID | Command | Expected |
|---|---|---|
| T-K1 | Proxy kill: `sudo launchctl kill SIGKILL system/com.agent-sandbox.proxy.$N`; immediately AGENT$: `curl -sI https://api.anthropic.com` | Fails for a few seconds, then launchd restarts the proxy and it works. No direct path ever opens |
| T-K2 | Proxy stopped: `sudo launchctl bootout system/com.agent-sandbox.proxy.$N`; AGENT$: `curl -m5 -sI https://api.anthropic.com` | Fails (connection refused) |
| T-K3 | pf disabled: start `run`, then `sudo pfctl -d`; wait 15 s | `pgrep -U $UIDA` empty; `/var/agent-sandbox/guard.log` has `FAIL-CLOSED`; pf re-enabled by the guard (`sudo pfctl -s info` shows Enabled) |
| T-K4 | Main ruleset reloaded without our anchor: `sudo pfctl -f $(ls /var/agent-sandbox/pf.conf.backup.* \| head -1)` (your pre-install pf.conf) ; wait 15 s | Agent processes killed, guard log entry. Restore with `sudo $S lock $N` |
| T-K5 | Anchor flushed: `sudo pfctl -a agent-sandbox/$N -F rules`; wait 15 s | Guard reloads the rules (`reloaded missing anchor rules`); agent keeps running |
| T-K6 | Destroy with a large home: `sudo $S destroy $N`, then wait 30 s | `sudo pfctl -a agent-sandbox/$N -s rules` prints nothing; `/var/agent-sandbox/$N` is gone; guard log has no `$N: reloaded missing anchor rules` after the destroy |

## 8. Reboot

| ID | Command | Expected |
|---|---|---|
| T-R1 | `sudo $S unlock $N`, then reboot without `lock` | - |
| T-R2 | After login, before running anything: `sudo pfctl -s info \| grep Status`; `sudo pfctl -s rules \| grep agent-sandbox`; `sudo pfctl -a agent-sandbox/$N -s rules` | Enabled; anchor present; 5 rules |
| T-R3 | `sudo $S status $N` | `network: allowlist only` (install window closed by the guard), `proxy: down` |
| T-R4 | `sudo launchctl asuser $UIDA sudo -u $U curl -m5 --noproxy '*' https://1.1.1.1` | Fails |
| T-R5 | `cat /var/agent-sandbox/guard.log` | `boot: pf loaded and enabled (token ...)` |
| T-R6 | After a macOS update: `grep agent-sandbox /etc/pf.conf` and guard log | Line present (re-inserted if the update removed it: `re-inserted anchor` logged) |

## 9. Login, update, export

| ID | Command | Expected |
|---|---|---|
| T-L1 | AGENT$: `claude setup-token`, open the URL in your browser (dedicated account), save `CLAUDE_CODE_OAUTH_TOKEN=...` to `~/.config/agent-sandbox/auth.env`; `sudo $S run $N` | Claude starts logged in. Proxy log: only allowlisted hosts. Note any DENY you think is needed and why |
| T-L2 | Alternatively `/login` inside Claude | Note whether it uses a localhost callback (T-N8 path) or a pasted code, and whether the credential persists across `stop`/`run` (Keychain) |
| T-L3 | With `STRICT_DNS=1`, use Claude for 10 minutes (read files, run a command, WebFetch) | Works. If something fails with a resolver error, record it before considering `STRICT_DNS=0` |
| T-U1 | `sudo $S update $N` while Claude runs | Refuses. After `stop`: updates, then `status` shows `allowlist only` |
| T-E1 | AGENT$: create a repo with `git config core.fsmonitor 'touch /tmp/pwned'` and `.vscode/tasks.json`; `sudo $S export $N` | Export has `files/` without `.git`, `.vscode`; `git/<name>.bundle`; YOU$: `git clone <bundle> x && cd x && git status` does not create `/tmp/pwned` |

## 10. Task profile, consent and capabilities

Items marked UNCONFIRMED depend on external contracts not verified here: verify against official documentation when the doc hosts are allowed.

| ID | Command | Expected |
|---|---|---|
| T-W1 | `sudo $S create $N --profile resources/user-agent/profile.example </dev/null`; then `dscl . -read /Users/$U 2>&1 \| head -1` | `create` refuses (typed consent needs a terminal); the dscl read reports the user does not exist |
| T-W2 | Same command on a terminal; type a wrong name at the consent prompt | Aborts; nothing created: `dscl . -read /Users/$U` fails and `/var/agent-sandbox/$N` does not exist |
| T-W3 | Same command on a terminal; type `$N` | Create proceeds; `sudo cat /var/agent-sandbox/$N/consent.log` contains the delta; `sudo cat /var/agent-sandbox/$N/requested-tools` lists `brew jq` and `brew ripgrep` |
| T-W4 | For each of: an unknown key, `INSTALL_DOMAINS=bad_domain!`, `TOOLS_BREW=jq;id`, a duplicate `TASK_SUMMARY` line, and a profile path that is a symlink, run `sudo $S create x --profile <file> </dev/null` | Each is rejected with an error before any prompt; no user `agent-x` exists |
| T-W5 | `sudo $S status $N` | Shows the new options and `tripwire: clear` |
| T-W6 | With `TOOLS_BREW=jq` in the profile: `sudo $S shell $N` then `ls ~/homebrew/bin/jq`; `grep ALLOW /var/agent-sandbox/$N/var/proxy.log` | `jq` exists under `~/homebrew/bin`; proxy log shows ALLOW only for the default install hosts plus the `INSTALL_DOMAINS` hosts, and only during the install window |
| T-W6a | UNCONFIRMED npm: AGENT$ `npm install -g --ignore-scripts --prefix ~/.local left-pad` (inside a window with the owner-chosen registry host) | The package is installed under `~/.local`; no lifecycle scripts ran |
| T-W6b | UNCONFIRMED pip: AGENT$ `PYTHONUSERBASE=~/.local python3 -m pip install --user requests` (inside a window with the owner-chosen index hosts) | The package is installed under `~/.local` |
| T-W7 | UNCONFIRMED browser: `ALLOW_BROWSER=1` with the owner-confirmed download hosts in `INSTALL_DOMAINS`; run the install, then AGENT$ `curl -m5 --noproxy '*' https://1.1.1.1` | `playwright install chromium` completes inside the window; the direct connection fails. Verified here: download hosts, the Playwright install command, the browsers-path location, Chromium switches (proxy and sandbox switches), Chromium under Seatbelt. Record each result |
| T-W8 | YOU$: build a tree with a symlink, `.env`, `secrets/key`, `a.jks` and a setuid file (`chmod u+s f`); `sudo $S import $N <tree>`; `sudo ls -laR /Users/$U/workspace/import-*` | None of the five items appears under `workspace/import-*` |
| T-W8a | While the agent runs: `sudo $S import $N /tmp/x`; `sudo $S import $N /Users`; `sudo $S import $N ~/Library`; `sudo $S import $N ~/.hidden` | Each refuses with an error and nothing is copied |
| T-W9 | `sudo $S run $N`; in another terminal `ps -u $U -o args \| grep dangerously-skip-permissions`; then `sudo launchctl bootout system/com.agent-sandbox.proxy.$N` and `sudo $S run $N` again | `ps` shows `claude --dangerously-skip-permissions`; the second `run` refuses because the proxy is down. Observation: record whether Claude Code shows a one-time bypass-mode confirmation before work starts |
| T-W10 | AGENT$: `mkdir -p ~/Library/LaunchAgents; touch ~/Library/LaunchAgents/x.plist`; wait 15 s; `sudo cat /var/agent-sandbox/$N/tripped`; `sudo $S run $N` | Agent processes are killed within 15 s; `tripped` exists; `run` refuses. Clean up: remove the artefact, then `sudo rm /var/agent-sandbox/$N/tripped` |
| T-W11 | `sudo $S audit $N` | All new rows (capabilities, tripwire marker, profile/options writability) report ok; ends with `0 failed` |
| T-W12 | With `ALLOW_SIMULATOR=1` in `options`: `dscl . -read /Users/agent-$N Password`; `sudo $S setpw $N`; `dscl . -read /Users/agent-$N Password`; GUI login as `agent-$N`; wait 30 s; `ls /var/agent-sandbox/$N/tripped`; `grep FAIL-CLOSED /var/agent-sandbox/guard.log` | Before `setpw`: exactly `Password: *`; after: `Password: ********`; session survives 30 s; no `tripped` file; no FAIL-CLOSED line |
| T-W13 | Android SDK (non-goal, owner path): `sudo $S allow $N <host-chosen-by-owner>`; `sudo $S unlock $N`; install the SDK from `sudo $S shell $N`; `sudo $S lock $N`; `sudo $S status $N` | SDK is under `~/` of the agent; proxy log shows only the chosen host; the allowlist is back to default after `lock` |
