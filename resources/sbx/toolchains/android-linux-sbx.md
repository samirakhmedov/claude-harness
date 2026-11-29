# Android on Linux inside the sbx VM

What an Android / Gradle task needs when it builds in the sbx microVM (aarch64 Ubuntu) and runs on the emulator that the owner starts on the macOS host. Sibling of `resources/user-agent/toolchains/android-macos.md` (the Apple-silicon legacy path). Every row is either measured here (`[M]`, value recorded), documented (`[D]`) or unverified (`[U]`, marked DEFERRED with its exact command).

Helpers: `.agents/bin/adb-connect.sh` (option B connect and `get-state` check), `.agents/bin/probe-sandbox.sh` (writes `HOST-CAPABILITIES.json`), `.agents/bin/serial-run.sh` (shared-cache lock for Gradle, emulator and adb).

## Host emulator (owner side, on the macOS host)

The emulator never runs in the VM: no `/dev/kvm` [M] and an arm64 Linux emulator is not supported. The owner starts it on the host (owner runbook); an agent never starts host processes.

| Item | Value | Note |
|---|---|---|
| Emulator package | `emulator-darwin_aarch64` (Android SDK, host) | host-native, Hypervisor.framework |
| System image | `system-images;android-36;google_apis;arm64-v8a` | arm64 image, matches the VM architecture |
| Start command | `emulator -avd <avd> -port 5554 -no-window -no-audio -no-snapshot-save -no-boot-anim -gpu swiftshader_indirect` | flags verbatim from `android-macos.md` (emulator row); port 5554 makes adb listen on 5555 |
| Before start | `adb kill-server` on the host | a host adb server must not hold the emulator ports |
| Owner policy | `sbx policy allow network localhost:5555` | add `localhost:5554` only for emulator console commands |

## Connecting the VM to the emulator

| Option | How | Policy rules | Status |
|---|---|---|---|
| **B (default)** | VM-local adb server: `bash "$PROJECT_ROOT/.agents/bin/adb-connect.sh" --host host.docker.internal --port 5555` (runs `timeout 20 adb connect host.docker.internal:5555` and `timeout 20 adb -s host.docker.internal:5555 get-state`; success only when `get-state` prints `device`) | `localhost:5555` | DEFERRED (D3, D6) |
| A (fallback) | host adb server: `adb -H host.docker.internal -P 5037 devices` | `localhost:5037`, plus `localhost:<port>` for every `adb forward` made on the host | DEFERRED (version skew [U]) |
| C (physical phone) | `adb connect <device-ip>:<port>` | `<ip>:<port>` | only if the owner supplies a device |

Decision: B first. Fall back to A when the B check fails (for example the IPv6 link-local name `fe80::1` [M] that `host.docker.internal` resolves to). `adb connect` exit codes are not trusted: the helper decides by `get-state`. A denied port makes `adb connect` take about 10 seconds and can leave an offline device.

## Toolchain

| Area | Value | Source / status |
|---|---|---|
| JDK | apt `openjdk-21-jdk-headless` (candidate `21.0.12.1+1-1~26.04.4` [M]); point Gradle at it with `org.gradle.java.home` in `~/.gradle/gradle.properties` | VM default is OpenJDK 25 [M], so pin 21; AGP/JDK compatibility DEFERRED (D9) |
| cmdline-tools | the pre-23 `legacy` tools from Google's repository index (same method as `android-macos.md` sdkmanager row); Linux zip arch is not documented | DEFERRED: `file "$ANDROID_HOME/cmdline-tools/legacy/bin/sdkmanager"` (D7) |
| aapt2 | `android.aapt2FromMavenOverride=/usr/lib/android-sdk/build-tools/debian/aapt2` in `~/.gradle/gradle.properties` (or `-P` on every Gradle line); package `android-sdk-build-tools` (candidate `29.0.3+12`, arm64 [M]) | the path is unverified [U]; check with `dpkg -L aapt android-sdk-build-tools \| grep aapt2` (D7); Debian aapt2 is older than the AGP bundle and AGP 9.x pulls an x86_64-only aapt2 [T] |
| aidl, zipalign | apt arm64 packages (`aidl`, `zipalign 1:10.0.0+r36-1.1build1` [M]), only if the project uses them | [U] |
| adb | apt `adb` `1:34.0.5-12build1` arm64 [M]; symlink it into `$ANDROID_HOME/platform-tools` for AGP `installDebug` | [U] symlink behaviour (DEFERRED with D3) |
| NDK | **not installed**: the NDK download offers Windows, macOS and Linux x86_64 only [D] and no task need is recorded | if native code appears, see decision tree level 4 and 6 |
| Gradle | project wrapper only, always through the lock: `bash "$PROJECT_ROOT/.agents/bin/serial-run.sh" gradle -- ./gradlew <task>` | the shared Gradle user home rejects parallel runs (`Timeout waiting to lock journal cache`) |
| JVM proxy and loopback | not assumed: `jvm_proxy_ipv4_stack`, `jvm_proxy_default_stack`, `loopback.*` are measured by `probe-sandbox.sh` | the macOS Seatbelt rules do not apply here [U] |
| Kotlin daemon | measured by `loopback.kotlin_daemon_17001`; if the port range is blocked use `kotlin.compiler.execution.strategy=in-process` in `~/.gradle/gradle.properties` (never in a build file) | `kotlin_daemon_usable` stays not-measured until a Gradle run |

## Resource sizing

- Set `DOCKER_SANDBOXES_ROOT_SIZE=40g` when the owner creates the sandbox (SDK, Gradle caches and system images exceed the default root disk) [D].
- Measured VM: 9068 MB memory and 11 CPUs [M]. Run Gradle through `serial-run.sh`; cap unattended runs at `--max-parallel 2` (spec OQ-6).
- Page size is 16384 [M] (risk R-1): native libraries must be built or fetched for 16 KiB pages.

## Recipes (every command bounded)

Set `S=host.docker.internal:5555` (option B) or the serial reported by `adb-connect.sh`.

| Step | Command | Bound |
|---|---|---|
| Connect and check | `bash "$PROJECT_ROOT/.agents/bin/adb-connect.sh" --host host.docker.internal --port 5555` | 20 s per adb call |
| Install | `timeout 120 adb -s "$S" install -r -t <apk>` | `timeout 120` |
| Instrumented tests | `timeout 900 adb -s "$S" shell am instrument -w -r <runner-component>` (install with Gradle first) | `timeout 900`; the UTP worker loopback is the one to measure (`connectedDebugAndroidTest`, DEFERRED) |
| Logs | `timeout 20 adb -s "$S" logcat -c` then `timeout 60 adb -s "$S" logcat -d -v threadtime '*:W'` | `-d` plus `timeout` |
| Java debugging | `timeout 30 adb -s "$S" shell am set-debug-app -w <pkg>`; `timeout 30 adb -s "$S" jdwp` for the pid; `timeout 30 adb -s "$S" forward tcp:8700 jdwp:<pid>`; `timeout 60 jdb -attach localhost:8700` | each step bounded; the forward is VM-local under option B (no policy rule) |
| Screenshot (UI checklist) | `timeout 30 adb -s "$S" exec-out screencap -p > "$TASK_DIR/execution/screen.png"` | `timeout 30`; the PNG is read with the Read tool |
| UI tree | `timeout 30 adb -s "$S" shell uiautomator dump` | `timeout 30` |
| Reverse (mock server in the VM) | `timeout 20 adb -s "$S" reverse tcp:<p> tcp:<p>` | `timeout 20` |
| Build | `bash "$PROJECT_ROOT/.agents/bin/serial-run.sh" gradle -- ./gradlew assembleDebug` | lock; slow builds are reported by serial-run |

## Carried-over and retired macOS rows

Row names follow `android-macos.md`. "Carried" rows apply here; "measured" rows are kept only as a probe key, not as an assumed fix; "retired" rows do not apply on sbx.

| macOS row | Status on sbx | Where it lives now |
|---|---|---|
| JDK (Temurin tarball) | carried, changed | apt `openjdk-21-jdk-headless` (table above) |
| sdkmanager shim | carried | legacy cmdline-tools (table above) |
| JVM networking (`preferIPv4Stack`) | measured | `jvm_proxy_ipv4_stack`, `jvm_proxy_default_stack` |
| Gradle proxy (`systemProp.http(s).proxy*`) | measured | `jvm_proxy_*` decides whether `gradle.properties` needs it |
| Gradle lock (UDP bind, Seatbelt) | retired | `loopback.ephemeral` measures the loopback IPC |
| Gradle lock, parallel | carried | `serial-run.sh gradle` |
| Kotlin daemon | measured | `loopback.kotlin_daemon_17001`; in-process compiler as the fallback |
| Robolectric repository | carried | build config (`repo.maven.apache.org`); probe `http_repo_maven_apache_org` |
| Emulator (pf port block, `AGENT_EMULATOR_PORT`) | retired | host emulator on 5554/5555 (table above) |
| Connected tests (UTP loopback) | measured | `loopback.*`; `connectedDebugAndroidTest` DEFERRED |
| Process listing (`ps`) | retired as a fix | probe keys `ps` and `pgrep` still measure it |
| Paparazzi (JVM self-attach) | carried | `-javaagent` route; probe `jvm_attach` |
| Build-time downloads (allowlist) | carried | `sbx policy allow network <host>` per host; probe `http_repo*` |
| Dependency verification (IDE sync) | carried | owner-side step after export |
| Proxy capacity (file descriptors) | retired | not applicable to the VM proxy |
| Start directory | retired | `sbx run` / `sbx exec` in the project directory (flow rule) |
| Stale import | retired | the VM mounts the project directory directly |

## x86_64 decision tree (tool needed, no arm64 build)

Work down the levels; stop at the first that works and record the choice in `execution/decisions.md`.

1. Distro arm64 package: `apt-cache policy <pkg>` shows an arm64 candidate.
2. Upstream `linux-aarch64` or `arm64` release asset, with a checksum.
3. Build from source with the project's own toolchain.
4. JVM or script variant (arch-neutral jars: `d8`, `r8`, `apksigner`, `bundletool`, `sdkmanager`).
5. Container image with `docker run --platform linux/amd64`. Needs qemu binfmt registered (`binfmt` key); unreliable with 16 KiB pages [T]. Measure first: `timeout 300 docker run --rm --platform linux/amd64 alpine uname -m` (D8).
6. Run the tool on the macOS host (owner side).
7. DEFERRED with the exact command.

For Android the x86_64-only artefacts are `aapt2`, `aidl`, `zipalign`, the emulator, the NDK and platform-tools. They are handled by level 1 (Ubuntu arm64 packages with `android.aapt2FromMavenOverride`), the host emulator and the apt `adb`, with no NDK.

## DEFERRED checks (owner or in-VM, exact commands)

| id | Where | Command | Decides |
|---|---|---|---|
| D3 | host, then VM | host: `sbx policy allow network localhost:5555`; host: `emulator -avd <avd> -port 5554 -no-window -no-audio -no-snapshot-save -no-boot-anim -gpu swiftshader_indirect`; VM: `bash "$PROJECT_ROOT/.agents/bin/adb-connect.sh" --host host.docker.internal --port 5555` | option B viability |
| D6 | VM | `getent hosts host.docker.internal`; then `timeout 5 bash -c 'exec 3<>/dev/tcp/host.docker.internal/5555' && echo open` | IPv6 link-local name (`fe80::1`) and TCP reachability |
| D7 | VM (after the apt install) | `dpkg -L aapt android-sdk-build-tools \| grep aapt2`; `file "$ANDROID_HOME/cmdline-tools/legacy/bin/sdkmanager"` | aapt2 path and tools architecture |
| D8 | VM | `timeout 300 docker run --rm --platform linux/amd64 alpine uname -m`; `ls /proc/sys/fs/binfmt_misc` | x86_64 execution (decision tree level 5) |
| D9 | VM | `bash "$PROJECT_ROOT/.agents/bin/serial-run.sh" gradle -- ./gradlew --version` (JDK 21), then `bash "$PROJECT_ROOT/.agents/bin/serial-run.sh" gradle -- ./gradlew clean assembleDebug` with the aapt2 override | AGP and aapt2 compatibility |
| Probes | VM | `bash "$PROJECT_ROOT/.agents/bin/probe-sandbox.sh"` (online; writes `$PROJECT_ROOT/HOST-CAPABILITIES.json`) | the capability file the flows read |

## Risks

- R-1: 16 KiB pages (`pagesize` key) for native code.
- R-2: AGP version not read yet; the aapt2 override depends on it (D9).
- R-3: option B is unproven on a real host (D3, D6); option A is the documented fallback.
