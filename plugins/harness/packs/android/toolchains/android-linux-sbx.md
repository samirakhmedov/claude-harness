# Android on Linux inside the sbx VM

What an Android / Gradle task needs when it builds in the sbx microVM (aarch64 Ubuntu) and runs on the emulator that the owner starts on the macOS host. The host-side toolchain facts are in `android-host.md`. Every row is either measured in the VM (`[M]`, value recorded), documented (`[D]`) or unverified (`[U]`, marked DEFERRED with its exact command).

Helpers, relative to the plugin root: `packs/android/sbx/adb-connect.sh` (option B connect and `get-state` check), `bin/harness-doctor` (records the Android pack probes in the capability file) and `bin/harness-lock` (shared-cache lock for Gradle, emulator and adb).

## Host emulator (owner side, on the macOS host)

The emulator never runs in the VM: no `/dev/kvm` [M] and an arm64 Linux emulator is not supported. The owner starts it on the host; an agent never starts host processes.

| Item | Value | Note |
|---|---|---|
| Emulator package | `emulator-darwin_aarch64` (Android SDK, host) | host-native, Hypervisor.framework |
| System image | `system-images;android-36;google_apis;arm64-v8a` | arm64 image, matches the VM architecture |
| Start command | `emulator -avd <avd> -port 5554 -no-window -no-audio -no-snapshot-save -no-boot-anim -gpu swiftshader_indirect` | port 5554 makes adb listen on 5555 |
| Before start | `adb kill-server` on the host | a host adb server must not hold the emulator ports |
| Owner policy | `sbx policy allow network localhost:5555` | add `localhost:5554` only for emulator console commands |

## Connecting the VM to the emulator

| Option | How | Policy rules | Status |
|---|---|---|---|
| **B (default)** | VM-local adb server: `bash packs/android/sbx/adb-connect.sh --host host.docker.internal --port 5555` from the plugin root (runs `adb connect host.docker.internal:5555` and `adb -s host.docker.internal:5555 get-state`, each bounded to 20 seconds; success only when `get-state` prints `device`) | `localhost:5555` | DEFERRED (D3, D6) |
| A (fallback) | host adb server: `adb -H host.docker.internal -P 5037 devices` | `localhost:5037`, plus `localhost:<port>` for every `adb forward` made on the host | DEFERRED (version skew [U]) |
| C (physical phone) | `adb connect <device-ip>:<port>` | `<ip>:<port>` | only if the owner supplies a device |

Decision: B first. Fall back to A when the B check fails (for example the IPv6 link-local name `fe80::1` [M] that `host.docker.internal` resolves to). `adb connect` exit codes are not trusted: the helper decides by `get-state`. A denied port makes `adb connect` take about 10 seconds and can leave an offline device.

## Toolchain

| Area | Value | Source / status |
|---|---|---|
| JDK | apt `openjdk-21-jdk-headless` (candidate `21.0.12.1+1-1~26.04.4` [M]); point Gradle at it with `org.gradle.java.home` in `~/.gradle/gradle.properties` | VM default is OpenJDK 25 [M], so pin 21; AGP/JDK compatibility DEFERRED (D9) |
| cmdline-tools | the pre-23 `legacy` tools from Google's repository index; Linux zip arch is not documented | DEFERRED: `file "$ANDROID_HOME/cmdline-tools/legacy/bin/sdkmanager"` (D7) |
| aapt2 | `android.aapt2FromMavenOverride=/usr/lib/android-sdk/build-tools/debian/aapt2` in `~/.gradle/gradle.properties` (or `-P` on every Gradle line); package `android-sdk-build-tools` (candidate `29.0.3+12`, arm64 [M]) | the path is unverified [U]; the pack probe `aapt2` runs `dpkg -L aapt android-sdk-build-tools` and greps for aapt2 (D7); Debian aapt2 is older than the AGP bundle and AGP 9.x pulls an x86_64-only aapt2 [T] |
| aidl, zipalign | apt arm64 packages (`aidl`, `zipalign 1:10.0.0+r36-1.1build1` [M]), only if the project uses them | [U] |
| adb | apt `adb` `1:34.0.5-12build1` arm64 [M]; symlink it into `$ANDROID_HOME/platform-tools` for AGP `installDebug` | [U] symlink behaviour (DEFERRED with D3) |
| NDK | **not installed**: the NDK download offers Windows, macOS and Linux x86_64 only [D] and no task need is recorded | if native code appears, see decision tree level 4 and 6 |
| Gradle | project wrapper only, always through the lock: `bash bin/harness-lock gradle -- ./gradlew <task>` from the plugin root | the shared Gradle user home rejects parallel runs (`Timeout waiting to lock journal cache`) |
| JVM proxy and loopback | not assumed: measure in the VM when a Gradle run fails to reach a repository or a daemon | [U] until a Gradle run |
| Kotlin daemon | if its port range is blocked use `kotlin.compiler.execution.strategy=in-process` in `~/.gradle/gradle.properties` (never in a build file) | [U] until a Gradle run |

## Resource sizing

- Set `DOCKER_SANDBOXES_ROOT_SIZE=40g` when the owner creates the sandbox (SDK, Gradle caches and system images exceed the default root disk) [D].
- Measured VM: 9068 MB memory and 11 CPUs [M]. Run Gradle through `harness-lock`; cap unattended runs at `--max-parallel 2`.
- Page size is 16384 [M] (risk R-1): native libraries must be built or fetched for 16 KiB pages.

## Recipes (every command bounded)

Set `S=host.docker.internal:5555` (option B) or the serial reported by `adb-connect.sh`.

| Step | Command | Bound |
|---|---|---|
| Connect and check | `bash packs/android/sbx/adb-connect.sh --host host.docker.internal --port 5555` | 20 s per adb call |
| Install | `timeout 120 adb -s "$S" install -r -t <apk>` | `timeout 120` |
| Instrumented tests | `timeout 900 adb -s "$S" shell am instrument -w -r <runner-component>` (install with Gradle first) | `timeout 900`; the UTP worker loopback is the one to measure (`connectedDebugAndroidTest`, DEFERRED) |
| Logs | `timeout 20 adb -s "$S" logcat -c` then `timeout 60 adb -s "$S" logcat -d -v threadtime '*:W'` | `-d` plus `timeout` |
| Java debugging | `timeout 30 adb -s "$S" shell am set-debug-app -w <pkg>`; `timeout 30 adb -s "$S" jdwp` for the pid; `timeout 30 adb -s "$S" forward tcp:8700 jdwp:<pid>`; `timeout 60 jdb -attach localhost:8700` | each step bounded; the forward is VM-local under option B (no policy rule) |
| Screenshot (UI checklist) | `timeout 30 adb -s "$S" exec-out screencap -p > "$TASK_DIR/execution/screen.png"` | `timeout 30`; the PNG is read with the Read tool |
| UI tree | `timeout 30 adb -s "$S" shell uiautomator dump` | `timeout 30` |
| Reverse (mock server in the VM) | `timeout 20 adb -s "$S" reverse tcp:<p> tcp:<p>` | `timeout 20` |
| Build | `bash bin/harness-lock gradle -- ./gradlew assembleDebug` from the plugin root | lock; slow builds are reported by the lock |

Device handling beyond these recipes (lease, install, launch, shot) belongs to the testing plugin's Android driver.

## x86_64 decision tree (tool needed, no arm64 build)

Work down the levels; stop at the first that works and record the choice in `execution/decisions.md`.

1. Distro arm64 package: `apt-cache policy <pkg>` shows an arm64 candidate.
2. Upstream `linux-aarch64` or `arm64` release asset, with a checksum.
3. Build from source with the project's own toolchain.
4. JVM or script variant (arch-neutral jars: `d8`, `r8`, `apksigner`, `bundletool`, `sdkmanager`).
5. Container image with `docker run --platform linux/amd64`. Needs qemu binfmt registered (pack probe `binfmt_misc`); unreliable with 16 KiB pages [T]. Measure first: `timeout 300 docker run --rm --platform linux/amd64 alpine uname -m` (D8).
6. Run the tool on the macOS host (owner side).
7. DEFERRED with the exact command.

For Android the x86_64-only artefacts are `aapt2`, `aidl`, `zipalign`, the emulator, the NDK and platform-tools. They are handled by level 1 (Ubuntu arm64 packages with `android.aapt2FromMavenOverride`), the host emulator and the apt `adb`, with no NDK.

## DEFERRED checks (owner or in-VM, exact commands)

| id | Where | Command | Decides |
|---|---|---|---|
| D3 | host, then VM | host: `sbx policy allow network localhost:5555`; host: `emulator -avd <avd> -port 5554 -no-window -no-audio -no-snapshot-save -no-boot-anim -gpu swiftshader_indirect`; VM: `bash packs/android/sbx/adb-connect.sh --host host.docker.internal --port 5555` | option B viability |
| D6 | VM | `getent hosts host.docker.internal`; then `timeout 5 bash -c 'exec 3<>/dev/tcp/host.docker.internal/5555' && echo open` | IPv6 link-local name (`fe80::1`) and TCP reachability |
| D7 | VM (after the apt install) | `dpkg -L aapt android-sdk-build-tools \| grep aapt2`; `file "$ANDROID_HOME/cmdline-tools/legacy/bin/sdkmanager"` | aapt2 path and tools architecture |
| D8 | VM | `timeout 300 docker run --rm --platform linux/amd64 alpine uname -m`; `ls /proc/sys/fs/binfmt_misc` | x86_64 execution (decision tree level 5) |
| D9 | VM | `bash bin/harness-lock gradle -- ./gradlew --version` (JDK 21), then `bash bin/harness-lock gradle -- ./gradlew clean assembleDebug` with the aapt2 override | AGP and aapt2 compatibility |
| Probes | VM | `bash bin/harness-doctor write --project-root <android-project> --plugin-root .` (records `packs.android` in the capability file) | the capability file the flows read |

## Risks

- R-1: 16 KiB pages for native code.
- R-2: AGP version not read yet; the aapt2 override depends on it (D9).
- R-3: option B is unproven on a real host (D3, D6); option A is the documented fallback.
