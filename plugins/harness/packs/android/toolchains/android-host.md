# Android toolchain on a macOS or Linux host

Toolchain facts for a Gradle / Android project on the owner's own machine, as recorded by the Android pack (`pack.json`). Facts carried over from the earlier Apple-silicon runs are marked `[O]` (observed there); everything else is a probe key or a documented requirement. The sbx variant is in `android-linux-sbx.md`; device handling (lease, install, launch, screenshots) belongs to the testing plugin's Android driver, never to this pack.

## Toolchain

| Area | Fact | Probe key | Note |
|---|---|---|---|
| JDK | JDK 21 [O]. A Homebrew `openjdk@21` build from source failed in a non-default prefix; the Eclipse Temurin 21 tarball from the adoptium releases, sha256-checked, worked [O] | `java` (version) | pin the JDK with `org.gradle.java.home` in `~/.gradle/gradle.properties`, never in a build file; AGP/JDK compatibility is read from the project, not assumed |
| Gradle | project wrapper only (`./gradlew`); parallel runs share one Gradle user home and fail with `Timeout waiting to lock journal cache` [O], so run Gradle lines one at a time: `harness-lock gradle -- ./gradlew <task>` | `gradle_wrapper` (bool) | the pack never runs Gradle; `./gradlew --version` is a DEFERRED owner-side check |
| Kotlin daemon | builds can fall back with warnings when the daemon connection fails [O]; the fix is `kotlin.compiler.execution.strategy=in-process` in `~/.gradle/gradle.properties` (or `-P` on a Gradle line), never in a build file | none | apply only after the symptom appears |
| Android SDK | SDK root from `ANDROID_SDK_ROOT`, `ANDROID_HOME`, `$HOME/Library/Android/sdk` (macOS) or `$HOME/Android/Sdk` (Linux), in that order | `android_sdk_root` (bool) | the path itself is not recorded |
| cmdline-tools | `cmdline-tools` 23 `sdkmanager` is a shim for a newer Android CLI and ignored `--proxy` and `--licenses` behind a proxy [O]; the newest stable pre-23 tools installed as `cmdline-tools/legacy` worked, with `legacy/bin` on `PATH` | none | on a host with direct network the shim may be fine: unverified |
| Build tools | newest directory name under `<sdk>/build-tools` | `build_tools` (version) | the Gradle plugin downloads the version it needs; this key only shows what is installed |
| adb | `adb` on `PATH` (Homebrew `android-platform-tools` or the SDK `platform-tools` directory) | `adb` (bool) | the pack only checks presence; it never starts, kills or talks to an adb server |
| Emulator binary | `emulator` on `PATH` or `<sdk>/emulator/emulator` | `emulator_binary` (bool) | presence only: the pack never starts an emulator; starting one is an owner act |

Linux-only probes (`kvm`, `binfmt_misc`, `aapt2`) are guarded by `uname -s` and read `false` on macOS.

## Capability file

`harness-doctor write` runs the probes only when the project root passes the pack's `detect` command (a `gradlew` file or a `*.gradle` or `*.gradle.kts` file at the root) and records them under `packs.android.probes.<key>` as `{ok, value}`. A bool probe has `value` `true` or `false`; a version probe carries the version string.

## Not carried over

Sandbox-only workarounds (proxy and loopback rules, process-listing limits, reserved emulator port blocks, stale-copy handling) do not apply to a host and are not recorded here.
