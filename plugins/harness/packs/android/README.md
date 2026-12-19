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

## Unattended settings and host list

- The fragment `unattended-settings.json` lists `./gradlew *` and `adb *` in `sandbox.excludedCommands`, so the Gradle wrapper and `adb` run outside the sandbox but still pass the permission flow.
- `permissions.allow` carries only `Bash(./gradlew:*)` and `Bash(adb:*)`, the two rules these commands need under `dontAsk`, and no shell or interpreter prefix (`bash`, `env`, `sh`, `python3`) is ever allowed here.
- A chained form such as `a && ./gradlew x` can stay sandboxed (documented Claude Code behaviour).
- The launch check merges both files into the `--settings` value only for a project whose root passes `detect` in `pack.json`.
- `network-hosts.json` has the form `{"schema": 1, "hosts": [...]}`, where each entry is a lowercase exact host name or a `*.domain` pattern with no scheme, port or path. An empty list means no host is approved.
- Hosts enter the list only from the owner-approved list (D-32), never by guess.
- The pack itself still never runs Gradle: both files are data.
