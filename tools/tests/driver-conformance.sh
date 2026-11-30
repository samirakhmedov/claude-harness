#!/usr/bin/env bash
# Thin repo wrapper: runs the driver conformance suite shipped in the testing plugin.
# Usage: tools/tests/driver-conformance.sh <driver_dir> [--stubs DIR] [--skip-optional] [--expect-usable]
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
exec "$here/../../plugins/harness-testing/bin/harness-driver-check" "$@"
