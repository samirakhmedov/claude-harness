#!/usr/bin/env bash
# Tests for tools/docker-leg.sh with a fake docker on PATH that records its arguments.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

leg="$root/tools/docker-leg.sh"
scratch="$(t_tmpdir)"
mkdir -p "$scratch/fakebin" "$scratch/empty"
cat >"$scratch/fakebin/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_DOCKER_LOG"
case "$1" in
  info) exit "${FAKE_DOCKER_INFO_RC:-0}" ;;
  image) exit "${FAKE_DOCKER_IMAGE_RC:-0}" ;;
  run) exit "${FAKE_DOCKER_RUN_RC:-0}" ;;
esac
exit 99
FAKE
chmod +x "$scratch/fakebin/docker"
export FAKE_DOCKER_LOG="$scratch/log"

run_leg() { # args...; env comes from the caller
  PATH="$scratch/fakebin:$PATH" bash "$leg" "$@" 2>&1
}

# docker absent: a scratch PATH that holds nothing
rc=0
res="$(PATH="$scratch/empty" /bin/bash "$leg" test-portable 2>&1)" || rc=$?
t_assert_eq 0 "$rc" "absent docker exit"
t_assert_eq "DEFERRED (tool-absent:docker): bash tools/docker-leg.sh test-portable" "$res" "absent docker line"

# daemon down
: >"$FAKE_DOCKER_LOG"
rc=0
res="$(FAKE_DOCKER_INFO_RC=1 run_leg test-portable)" || rc=$?
t_assert_eq 0 "$rc" "daemon down exit"
t_assert_eq "DEFERRED (daemon-down:docker): bash tools/docker-leg.sh test-portable" "$res" "daemon down line"
t_assert_not_contains "$(cat "$FAKE_DOCKER_LOG")" "run " "no run when the daemon is down"

# image missing
: >"$FAKE_DOCKER_LOG"
rc=0
res="$(FAKE_DOCKER_IMAGE_RC=1 run_leg)" || rc=$?
t_assert_eq 0 "$rc" "image missing exit"
t_assert_eq "DEFERRED (owner-install): docker build -t harness-test-linux:local -f tools/docker/linux-test.Dockerfile tools/docker" "$res" "image missing line"
t_assert_not_contains "$(cat "$FAKE_DOCKER_LOG")" "pull" "never pulls"
t_assert_not_contains "$(cat "$FAKE_DOCKER_LOG")" "build" "never builds"
res="$(HARNESS_DOCKER_IMAGE=other:tag FAKE_DOCKER_IMAGE_RC=1 run_leg)"
t_assert_contains "$res" "docker build -t other:tag " "image name override"

# happy path and exit code propagation
: >"$FAKE_DOCKER_LOG"
rc=0
res="$(run_leg test-portable)" || rc=$?
t_assert_eq 0 "$rc" "happy exit"
log="$(cat "$FAKE_DOCKER_LOG")"
t_assert_contains "$log" "run --rm --pull=never -v $root:/w -w /w harness-test-linux:local bash -c HARNESS_TEST_ONLY=test-portable bash tools/tests/run.sh" "docker run arguments"
: >"$FAKE_DOCKER_LOG"
rc=0
res="$(FAKE_DOCKER_RUN_RC=7 run_leg)" || rc=$?
t_assert_eq 7 "$rc" "run exit code propagates"
t_assert_contains "$(cat "$FAKE_DOCKER_LOG")" "HARNESS_TEST_ONLY= bash tools/tests/run.sh" "empty prefix runs the whole suite"

# bad prefix is refused before docker is touched
t_assert_exit 2 bash "$leg" 'x;y'

t_summary
