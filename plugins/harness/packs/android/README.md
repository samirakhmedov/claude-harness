# Android pack

Optional toolchain pack read by `harness-doctor` from the plugin's own `packs/` directory. It runs only when the project root passes `detect` (a `gradlew` file, or a `*.gradle` or `*.gradle.kts` file). The results land under `packs.android` in the capability file.

## What it records

All probes are read-only and bounded by the doctor.

| Key | Kind | Meaning |
|---|---|---|
| `java` | version | `java -version` output version |
| `gradle_wrapper` | bool | `gradlew` exists in the project root |
| `android_sdk_root` | bool | a directory from `ANDROID_SDK_ROOT`, `ANDROID_HOME`, `$HOME/Library/Android/sdk` or `$HOME/Android/Sdk` exists |
| `build_tools` | version | newest installed `build-tools` version |
| `adb` | bool | `adb` is on `PATH` |
| `emulator_binary` | bool | an `emulator` binary exists (presence only) |
| `kvm` | bool | Linux only: `/dev/kvm` is usable; `false` elsewhere |
| `binfmt_misc` | bool | Linux only: binfmt_misc is mounted; `false` elsewhere |
| `aapt2` | bool | Linux only: the apt `aapt2` is installed; `false` elsewhere |

## What it never does

The pack never starts, boots, kills or installs into an emulator or device, never starts an adb server and never runs Gradle. Device handling is the job of the testing plugin's Android driver. Absent tools show up as `false` (DEFERRED in gates), never as an error.

## Contents

- `pack.json`: the pack definition read by the doctor.
- `toolchains/android-host.md`: toolchain facts for a macOS or Linux host.
- `toolchains/android-linux-sbx.md`: the sbx VM variant (host emulator, connection options, DEFERRED checks).
- `sbx/adb-connect.sh`: connects the VM-local adb server to the host emulator; success is decided only by `get-state`.
- `sbx/net-preflight.sh`: measures which hosts answer over HTTPS so the owner can open the rest with the sbx policy; hosts come only from arguments or a hosts file.
- `unattended-settings.json`: the settings fragment for unattended runs (`sandbox.excludedCommands` and the matching allow rules for `./gradlew` and `adb`).
- `network-hosts.json`: the owner-approved network host list for this pack (D-32); it holds the four owner-approved hosts `repo.maven.apache.org`, `repo1.maven.org`, `dl.google.com` and `services.gradle.org`.
- `aspects.json`: the direction aspects and decision points the pack adds.

## Aspect data

`aspects.json` is read by `harness-direction aspects` for a project whose root passes `detect`. It adds the aspects `devices` and `store-rules`, one check to `architecture-and-stack`, the decision point `permissions` to `security-and-privacy` and the decision point `app-signing` to `build-release-and-operations`. The JSON names topics and the layer tool only and states no dated or versioned value; the facts behind them are recorded here. The layer check names ArchUnit: a project test is a `.java` or `.kt` file under `src/test` that holds `@AnalyzeClasses`, or a test annotation and `ClassFileImporter`, its recorded results decide Java and Kotlin, and without one the native scan decides.

F-1 From 2026-08-31 new apps and app updates must target Android 16 (API level 36) or higher to be submitted to Google Play, except Wear OS and Android Automotive OS apps (API level 35 or higher) and Android TV and Android XR apps (API level 34 or higher); existing apps must target API level 35 or higher to remain available to new users on devices running an Android version higher than the app's target API level, and apps that target API level 34 or lower, including API level 33 or lower for Wear OS, Android TV and Android XR apps and API level 31 or lower for Android Automotive OS apps, will only be available on devices running an Android version the same as or lower than the app's target API level; permanently private apps that are restricted to users in a specific organization and intended for internal distribution only are excepted. URL https://developer.android.com/google/play/requirements/target-sdk; retrieved 2026-12-23; version n/a; release date n/a.

F-2 From August 2021 new apps are required to publish with the Android App Bundle on Google Play, and an app bundle defers APK generation and signing to Google Play; new apps larger than 200 MB are supported by either Play Feature Delivery or Play Asset Delivery. URL https://developer.android.com/guide/app-bundle; retrieved 2026-12-23; version n/a; release date n/a.

F-3 Personal Play developer accounts created after 2023-11-13 must run a closed test with at least 12 testers opted in continuously for at least 14 days before production access. URL https://support.google.com/googleplay/android-developer/answer/14151465?hl=en; retrieved 2026-12-22; version n/a; release date n/a.

F-4 The Android developer verification page schedules protections to begin on 2026-09-30 for users who install apps from participating stores in Brazil, Indonesia, Singapore and Thailand on certified devices running Android 8 (API level 26) or higher, with global expansion to all apps on certified Android devices in 2027; developers who distribute apps exclusively outside Google Play use the Android Developer Console, and developers who distribute on and outside Google Play use the Play Console. URL https://developer.android.com/developer-verification; retrieved 2026-12-23; version n/a; release date n/a.

F-5 For apps that target Android 17 (API level 37) or higher, orientation, resizability and aspect ratio restrictions do not apply on displays with a smallest width above 600 dp, and the developer opt-out of Android 16 is removed; games, a user setting and screens under sw600dp are the exceptions. URL https://developer.android.com/about/versions/17/changes/ff-restrictions-ignored; retrieved 2026-12-22; version n/a; release date n/a.

F-6 Every developer with an app published on Google Play must complete the Data safety form and give a privacy policy link, also when no user data is collected; apps only on internal testing tracks are exempt; non-compliance can lead to blocked updates or removal. URL https://support.google.com/googleplay/android-developer/answer/10787469?hl=en; retrieved 2026-12-22; version n/a; release date n/a.

F-7 Android 17 (API level 37) was released on 2026-06-16, and it removes the developer opt-out from orientation and resizability restrictions on large screens (smallest width above 600 dp) for apps that target API level 37, games excepted. URL https://developer.android.com/blog/posts/android-17-is-here?hl=en; retrieved 2026-12-22; version 17; release date 2026-06-16.

F-8 The latest release of `com.tngtech.archunit:archunit` in Maven Central is 1.5.1. URL https://repo1.maven.org/maven2/com/tngtech/archunit/archunit/maven-metadata.xml; retrieved 2026-12-30; version 1.5.1; release date 2026-09-25.

F-9 The ArchUnit user guide names the test-scope artifacts `archunit`, `archunit-junit4`, `archunit-junit5` and `archunit-junit6` under the group `com.tngtech.archunit`; ArchUnit analyses Java bytecode, and `@AnalyzeClasses` or `ClassFileImporter` import the classes that a rule checks. URL https://www.archunit.org/userguide/html/000_Index.html; retrieved 2026-12-30; version 1.5.1; release date 2026-09-25.

F-10 The Gradle `test` task runs the local unit tests of each module of an Android project, `testVariantNameUnitTest` runs one variant, and the XML results are in `module_name/build/test-results/`. URL https://developer.android.com/studio/test/command-line; retrieved 2026-12-30; version n/a; release date n/a.

F-11 Gradle writes the JUnit XML of a test task to `test-results/$testTaskName` below the build directory, one file per test class. URL https://docs.gradle.org/current/userguide/java_testing.html; retrieved 2026-12-30; version 9.9.4; release date 2026-12-10.

F-12 The option `--rerun-tasks` executes the requested task and all its dependencies even when they are up to date, and `--continue` runs every task whose dependencies succeeded after another task has failed. URL https://docs.gradle.org/current/userguide/command_line_interface.html; retrieved 2026-12-30; version 9.9.4; release date 2026-12-10.

| pack entry | facts |
|---|---|
| `devices#form-factors` | F-1 |
| `devices#screens-and-orientation` | F-5, F-7 |
| `store-rules#distribution-channels` | F-4 |
| `store-rules#release-format` | F-2 |
| `store-rules#target-api-level` | F-1 |
| `store-rules#account-and-testing` | F-3 |
| `store-rules#developer-verification` | F-4 |
| `store-rules#store-declarations` | F-6 |
| `build-release-and-operations#app-signing` | F-2 |
| `architecture-and-stack`, the layer check | F-8, F-9, F-10, F-11, F-12 |

The points `hardware-features` and `test-devices` of `devices` and the point `permissions` state no external fact.

## Unattended settings and host list

- The fragment `unattended-settings.json` lists `./gradlew *` and `adb *` in `sandbox.excludedCommands`, so the Gradle wrapper and `adb` run outside the sandbox but still pass the permission flow.
- `permissions.allow` carries only `Bash(./gradlew:*)` and `Bash(adb:*)`, the two rules these commands need under `dontAsk`, and no shell or interpreter prefix (`bash`, `env`, `sh`, `python3`) is ever allowed here.
- A chained form such as `a && ./gradlew x` can stay sandboxed (documented Claude Code behaviour).
- The launch check merges both files into the `--settings` value only for a project whose root passes `detect` in `pack.json`.
- `network-hosts.json` has the form `{"schema": 1, "hosts": [...]}`, where each entry is a lowercase exact host name or a `*.domain` pattern with no scheme, port or path. An empty list means no host is approved.
- Hosts enter the list only from the owner-approved list (D-32), never by guess.
- The pack itself still never runs Gradle: both files are data.
