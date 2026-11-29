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
