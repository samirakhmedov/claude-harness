#!/usr/bin/env bash
# Linux leg of the test suite: runs tools/tests/run.sh inside a locally built GNU-userland image.
# Usage: tools/docker-leg.sh [<test-prefix>]   (empty prefix = the whole suite)
# Image: ${HARNESS_DOCKER_IMAGE:-harness-test-linux:local}, built by the owner (needs network):
#   docker build -t harness-test-linux:local -f tools/docker/linux-test.Dockerfile tools/docker
# This script never pulls and never builds. When docker, its daemon or the image is missing it prints
# one DEFERRED line and exits 0; otherwise its exit code is the test run's.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
cd "$here/.."
# shellcheck source=plugins/harness/lib/portable.sh
. plugins/harness/lib/portable.sh

prefix="${1:-}"
case "$prefix" in
  *[!A-Za-z0-9._-]*) echo "docker-leg: bad test prefix: $prefix" >&2; exit 2 ;;
esac
[ $# -le 1 ] || { echo "usage: tools/docker-leg.sh [<test-prefix>]" >&2; exit 2; }

image="${HARNESS_DOCKER_IMAGE:-harness-test-linux:local}"
again="bash tools/docker-leg.sh"
if [ -n "$prefix" ]; then again="$again $prefix"; fi

if ! h_have docker; then
  echo "DEFERRED (tool-absent:docker): $again"
  exit 0
fi
if ! h_timeout 30 docker info >/dev/null 2>&1; then
  echo "DEFERRED (daemon-down:docker): $again"
  exit 0
fi
if ! docker image inspect "$image" >/dev/null 2>&1; then
  echo "DEFERRED (owner-install): docker build -t $image -f tools/docker/linux-test.Dockerfile tools/docker"
  exit 0
fi

rc=0
docker run --rm --pull=never -v "$PWD":/w -w /w "$image" bash -c "HARNESS_TEST_ONLY=$prefix bash tools/tests/run.sh" || rc=$?
exit "$rc"
