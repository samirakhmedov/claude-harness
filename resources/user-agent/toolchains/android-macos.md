# Android on macOS inside the agent sandbox

What a Gradle / Android task needs on the owner's Apple-silicon Mac when it runs as an `agent-sandbox.sh` user. Every row was observed on the first real run (task PERS-004, October 2026) and is applied by `resources/user-agent/bootstrap/android-macos.sh` or must be applied by the task's build configuration. The research-harness topic of a new Android task starts from this file instead of rediscovering it.

Sources: owner answers 90-93 in `.tasks/PERS-004-mobile-client-clone/research/answers.md`, and the decisions D-x recorded during that build in `.tasks/PERS-004-mobile-client-clone/from-sandbox/execution/orchestrator-env.md`.

## Use

```bash
sudo bash resources/user-agent/bootstrap/android-macos.sh --name NAME --task-id TASK_ID --app-dir DIR \
  [--gradle VER --gradle-sha256 SHA --wrapper-jar-sha256 SHA] [--fetch URL DEST]... [--audit]
sudo bash resources/user-agent/bootstrap/android-macos.sh ... --probes-only   # re-measure capabilities
```

The kit is idempotent; re-run it after any failure. A task keeps only its own values in a thin wrapper (example: `.tasks/PERS-004-mobile-client-clone/harness/bootstrap-macos.sh`).

## Toolchain

| Area | Symptom | Cause | Fix | Applied by | Source |
|---|---|---|---|---|---|
| JDK | `brew install openjdk@21` builds about 8 dependencies from source, then fails (blocked source hosts, then `msgfmt: ... Operation not permitted`) | The agent's Homebrew lives in a non-default prefix; bottles need `/opt/homebrew` | Eclipse Temurin 21 tarball from `github.com/adoptium` releases, sha256-checked, at `~/jdk-21`. Never put `TOOLS_BREW=openjdk*` in a profile | kit step 5 (`temurin`); kit refuses such a profile at create | answers 90, 91 |
| sdkmanager | cmdline-tools 23 `sdkmanager` ignores `--proxy` and `--licenses` ("Failed to connect to remote repository") | It is a shim for the new Android CLI, which bypasses the sandbox proxy | Install the newest stable pre-23 cmdline-tools from Google's index `repository2-3.xml` (sha1 from the index) as `cmdline-tools/legacy`; use its `sdkmanager`/`avdmanager` and put `legacy/bin` on PATH | kit step 5 (`legacy-tools`, `shell-env`) | answer 92 |
| JVM networking | Every JVM fails with `SocketException: Operation not permitted` in `Net.connect0`, nothing in `proxy.log` | The JVM's dual-stack socket reaches `127.0.0.1` as `::ffff:127.0.0.1`, which the sandbox refuses | `-Djava.net.preferIPv4Stack=true` in `JAVA_TOOL_OPTIONS` (agent `~/.zshenv`) and `systemProp.java.net.preferIPv4Stack=true` in `~/.gradle/gradle.properties` | kit step 5 (`gradle-props`, `shell-env`); probe `jvm_proxy_*` | answer 93 |
| Gradle proxy | JVM tools ignore `HTTPS_PROXY` | JVM networking reads system properties only | `systemProp.http(s).proxyHost/Port` in `~/.gradle/gradle.properties` (never in the repository) | kit step 5 (`gradle-props`) | research 04-harness |
| Gradle lock | `Operation not permitted` from `FileLockCommunicator` | Gradle binds a UDP socket on the wildcard address | Owner-reviewed `profile.extra.sb` rule `(allow network-bind (local udp "*:*"))`; pf still drops the UDP, so lock-release pings time out | kit step 3 | answer 32 |
| Gradle lock, parallel | `Timeout waiting to lock journal cache` | Parallel executors share one Gradle user home | Run Gradle lines of one wave one at a time (`bash "$PROJECT_ROOT/.agents/bin/serial-run.sh" gradle -- ./gradlew ...`) | `execute-task.md` Step 1 | D-E |
| Kotlin daemon | Builds take about 30 min with "fallback" warnings | The Kotlin daemon connection fails in the sandbox (probe `kotlin_daemon_17001` shows whether its port range is reachable) | `kotlin.compiler.execution.strategy=in-process` in `~/.gradle/gradle.properties` (or `-P` on every Gradle line); never in a build file | kit step 5 (`gradle-props`); probe | D-AK |
| Robolectric | Runtime jars fail to download | Default repository `repo1.maven.org` is not allowlisted | Build config sets `robolectric.dependency.repo.url=https://repo.maven.apache.org/maven2` and `--add-opens=java.base/jdk.internal.access=ALL-UNNAMED` for test JVMs; pin `@Config(sdk = [35])` where SDK 36/37 break Espresso | task build files; probe `http_repo*` | D-K |
| Emulator | Default ports 5554/5555 unreachable | pf allows the agent only its own port block | `emulator -avd <avd> -port "$AGENT_EMULATOR_PORT" -no-window -no-audio -no-snapshot-save -no-boot-anim -gpu swiftshader_indirect`; serial `emulator-$AGENT_EMULATOR_PORT` | task gates; probe `emulator_*` | D-T |
| Connected tests | UTP worker: `SocketException: Operation not permitted` to the Gradle server | Loopback IPC of the UTP worker is refused in the sandbox | Install APKs with Gradle, run `adb -s $S shell am instrument -w -r ...` through a gate script; keep `./gradlew :app:connectedDebugAndroidTest` as DEFERRED for a host outside the sandbox | task gate script | D-U |
| Process listing | `ps: operation not permitted` | Sandbox restriction | Use `pgrep -fl` | task scripts; probe `ps`, `pgrep` | D-X |
| Paparazzi | `Could not self-attach to current VM`; layoutlib and Robolectric natives clash in one JVM | JVM self-attach is blocked; native libraries collide | Test tasks get `-javaagent:<byte-buddy-agent jar>`; `forkEvery = 1` for Compose test tasks | task convention plugin; probe `jvm_attach` | D-AN |
| Downloads at build time | Assets from `raw.githubusercontent.com` / `codeload.github.com` 403 | Not in `ALLOW_DOMAINS` | List every build-time download host in the profile or needs delta; one-off assets go through `--fetch` (install window) | profile; kit step 6 | D-G, D-H |
| Dependency verification outside the sandbox | Android Studio / IntelliJ sync on the owner's side fails: "Checksums are missing from verification metadata" for a few `.pom`/`.module` files | `gradle/verification-metadata.xml` was written from the sandbox's command-line resolution; IDE sync resolves a few extra metadata files (other variants, Gradle `.module` files) | Add only the missing entries after checking each cached file's SHA-1 against Maven Central's `.sha1` (`.tasks/PERS-004-mobile-client-clone/harness/add-missing-checksums.py METADATA --from-report <report.html>`, which takes the missing rows straight from Gradle's report); a checksum *mismatch* is never added. IDE source/javadoc downloads (`*-sources.jar`, `*-javadoc.jar`, `gradle-*-src.zip`) are trusted by name in `<trusted-artifacts>` instead, since they never reach a build classpath | owner, after export | first IDE sync of the PERS-004 export |
| Proxy capacity | `ERR_PROXY_TUNNEL`, "not in allowlist: api.anthropic.com" under parallel builds | The proxy ran out of file descriptors (launchd default 256, up to 256 tunnels x 2 sockets) | `agent-sandbox.sh` raises the limit to 4096 and answers 503 on exhaustion; the kit checks the logged limit is at least 576 | `agent-sandbox.sh`; kit step 7 | first-flight review D5 |
| Start directory | Flow commands and agents not loaded; all agents ran as `general-purpose` | Claude started in `~/workspace`, one level above the import | `agent-sandbox.sh run`/`shell` start in the import holding `.claude/agents` (`--dir` to choose) | `agent-sandbox.sh` | first-flight review D1 |
| Stale import | Owner-side edits never reach the sandbox | `import` is one-shot | `sudo agent-sandbox.sh refresh NAME SRC_DIR PATH...` (keeps agent-changed files, writes `<file>.owner`) | `agent-sandbox.sh` | first-flight review D3 |

## Capabilities file

Step 7 writes `<import>/HOST-CAPABILITIES.json`:

| Key | Meaning | Required |
|---|---|---|
| `jvm_proxy_ipv4_stack` | A JVM with the IPv4 stack fetches through the proxy | yes |
| `jvm_proxy_default_stack` | The same without the IPv4 flag (expected `false` in the sandbox) | no |
| `loopback.ephemeral` | Listen and connect on an ephemeral loopback port (Gradle client-daemon and worker IPC) | yes |
| `loopback.kotlin_daemon_17001`, `kotlin_daemon_usable` | The Kotlin daemon's port range is reachable | no (in-process compiler otherwise) |
| `loopback.emulator_console`, `loopback.emulator_adb` | The reserved emulator pair is reachable | no (emulator checks DEFERRED otherwise) |
| `ps`, `pgrep` | Process listing tools work | no |
| `jvm_attach` | `jcmd` can attach to another JVM | no (Paparazzi needs the `-javaagent` route otherwise) |
| `http_repo_maven_apache_org`, `http_repo1_maven_org` | HTTP status through the proxy (`000`/`403` = blocked) | no |
| `required_ok` | Both required keys hold | the kit stops when false |

Flows read this file at Step 0 (`workflow-conventions.md` section 7): a gate may report DEFERRED only for a capability recorded as absent here or for a tool that `command -v` does not find.
