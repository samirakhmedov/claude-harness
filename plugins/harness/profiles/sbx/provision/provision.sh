#!/usr/bin/env bash
# Idempotent replay of the recorded in-VM tool manifest (apt-packages.txt, tools.lock).
#
#   provision.sh --check [--manifest-dir DIR]   no root needed; prints MISSING: <item> per gap
#   provision.sh --apply [--manifest-dir DIR]   needs root inside the sbx VM
#
# Applies only to the sbx profile: it refuses with exit 3 and "not applicable on <os>" unless the
# host is Linux and `bin/harness-doctor --profile` of this plugin reports sbx.
# Exit codes (--check): 0 nothing missing, 1 something missing, 3 not applicable here or dpkg unavailable.
# Note: the optional kit cannot be added to an existing v3 sandbox and needs sbx >= 0.45.0.
set -euo pipefail

PERSIST_FILE="/etc/sandbox-persistent.sh"
MARKER="# provision.sh: android environment (managed block)"

usage() {
  echo "usage: provision.sh (--check|--apply) [--manifest-dir DIR]" >&2
}

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
plugin_root="$(cd "$script_dir/../../.." && pwd)"

mode=""
manifest_dir="$script_dir"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --check) mode="check" ;;
    --apply) mode="apply" ;;
    --manifest-dir)
      [ "$#" -ge 2 ] || { usage; exit 2; }
      manifest_dir="$2"
      shift
      ;;
    *) usage; exit 2 ;;
  esac
  shift
done
[ -n "$mode" ] || { usage; exit 2; }

# The sbx marker is computed only by the doctor; this script never reads the marker variables itself.
host_os="$(uname -s)"
profile="host"
if [ -x "$plugin_root/bin/harness-doctor" ]; then
  profile="$("$plugin_root/bin/harness-doctor" --profile 2>/dev/null | tail -n 1 || true)"
fi
if [ "$host_os" != "Linux" ] || [ "$profile" != "sbx" ]; then
  if [ "$host_os" = "Linux" ]; then
    echo "ERROR: not applicable on Linux outside the sbx profile (harness-doctor --profile: ${profile:-unknown})" >&2
  else
    echo "ERROR: not applicable on $host_os (the sbx profile needs Linux inside the sandbox)" >&2
  fi
  exit 3
fi

apt_file="$manifest_dir/apt-packages.txt"
lock_file="$manifest_dir/tools.lock"

# Print the sha256 of a file (GNU sha256sum, or shasum on hosts without it).
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

# Print manifest entries without comments and blank lines.
entries() {
  [ -f "$1" ] || return 0
  grep -vE '^[[:space:]]*(#|$)' "$1" || true
}

check() {
  command -v dpkg >/dev/null 2>&1 || { echo "ERROR: dpkg unavailable" >&2; return 3; }
  local missing=0 entry pkg name url sha dest actual
  while IFS= read -r entry; do
    pkg="${entry%%=*}"
    pkg="${pkg//[[:space:]]/}"
    if ! dpkg -s "$pkg" >/dev/null 2>&1; then
      echo "MISSING: $pkg"
      missing=1
    fi
  done < <(entries "$apt_file")
  while read -r name url sha dest; do
    [ -n "$name" ] || continue
    if [ ! -f "$dest" ]; then
      echo "MISSING: $name"
      missing=1
      continue
    fi
    actual="$(sha256_of "$dest")"
    if [ "$actual" != "$sha" ]; then
      echo "MISSING: $name (sha256 mismatch)"
      missing=1
    fi
  done < <(entries "$lock_file")
  return "$missing"
}

apply() {
  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "ERROR: --apply needs root. Run: sudo -n --preserve-env=http_proxy,https_proxy,no_proxy bash ${BASH_SOURCE[0]} --apply" >&2
    return 4
  fi

  local pkgs=() entry
  while IFS= read -r entry; do
    entry="${entry//[[:space:]]/}"
    pkgs+=("$entry")
  done < <(entries "$apt_file")
  if [ "${#pkgs[@]}" -gt 0 ]; then
    DEBIAN_FRONTEND=noninteractive apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}"
  fi

  local name url sha dest tmp actual
  while read -r name url sha dest; do
    [ -n "$name" ] || continue
    mkdir -p "$(dirname "$dest")"
    tmp="$(mktemp)"
    curl -fsSL -o "$tmp" "$url"
    actual="$(sha256_of "$tmp")"
    if [ "$actual" != "$sha" ]; then
      rm -f "$tmp"
      echo "ERROR: sha256 mismatch for $name, refusing to install" >&2
      return 5
    fi
    install -m 0755 "$tmp" "$dest"
    rm -f "$tmp"
  done < <(entries "$lock_file")

  # Core environment lines only, written once, no completion scripts.
  if ! grep -qxF "$MARKER" "$PERSIST_FILE" 2>/dev/null; then
    {
      echo "$MARKER"
      echo 'export ANDROID_HOME="${ANDROID_HOME:-/usr/lib/android-sdk}"'
      echo 'export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21-openjdk-$(dpkg --print-architecture)}"'
      echo 'export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"'
    } >> "$PERSIST_FILE"
  fi
}

case "$mode" in
  check) check ;;
  apply) apply ;;
esac
