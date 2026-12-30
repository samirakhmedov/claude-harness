#!/usr/bin/env bash
# shellcheck disable=SC2034 # the globals set here are read by the sourcing test
# One fixture night of the card loop for the night report tests. Source it after tools/tests/lib.sh and
# fixtures/direction/kit/kit.sh; never execute it.
# Sourcing sets NIGHT_FX, NIGHT_CARDS, NIGHT_CARD, NIGHT_ASK, NIGHT_DAY and NIGHT_EPOCH and installs no trap.
#   night_build <pages source dir>  builds a scratch project with the given direction pages, one board card, the
#                                   inbox questions and the diffs file; sets NIGHT_STATE. Call it directly,
#                                   never in $(...), because it changes the environment of the caller.
#   night_run [loop args...]        runs the card loop with the stub claude of fixtures/cards; sets NIGHT_RC
#                                   and NIGHT_OUT. Returns 1 when the stub would not be the claude on PATH.
#   night_report                    prints report.md with the scratch path and host-dependent lines normalised.

NIGHT_FX="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
NIGHT_CARDS="$KIT_ROOT/tools/tests/fixtures/cards"
NIGHT_CARD=ABC-001-first
NIGHT_ASK=ABC-005-waiting
NIGHT_DAY=2026-01-01
NIGHT_EPOCH=1767225600

night_build() {
  local pages="$1" ask text
  # fixed commit dates keep the commit ids of the report the same in every run
  export GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z
  export HARNESS_LOCK_WARN=0 HARNESS_LOCK_POLL=0.1
  unset HARNESS_SMOKE_CMD HARNESS_PUSH HARNESS_PRE_VERIFY_CMD HARNESS_MAIN_BRANCH HARNESS_RUN_PERMISSION_MODE \
    HARNESS_RUN_RESUME_MAX HARNESS_FAKE_NOW HARNESS_CARD_GIT CLAUDE_CODE_SUBPROCESS_ENV_SCRUB STUB_VERSION

  kit_repo || return 1
  mkdir -p "$KIT_REPO/docs/direction" || return 1
  cp -R "$pages/." "$KIT_REPO/docs/direction/" || return 1
  git -C "$KIT_REPO" add docs || return 1
  git -C "$KIT_REPO" commit -q -m "direction pages" || return 1

  NIGHT_STATE="${KIT_REPO%/*}/night"
  mkdir -p "$NIGHT_STATE/scen" "$NIGHT_STATE/pf" || return 1
  printf '%s\n' "$NIGHT_EPOCH" >"$NIGHT_STATE/clock" || return 1
  "$KIT_ROOT/plugins/harness/bin/harness-board" --board-dir "$HARNESS_BOARD_DIR" add shell "$NIGHT_CARD" "Card $NIGHT_CARD" >/dev/null || return 1

  # two questions stay waiting (one with a point, one without), the third is answered and applied
  ask="$KIT_REPO/.tasks/$NIGHT_ASK"
  mkdir -p "$ask" || return 1
  for text in 'data#store: Which store holds the data?' 'Is the release date fixed?' 'data#cache: Is a cache allowed?'; do
    "$KIT_ROOT/plugins/harness/bin/harness-inbox" ask --task-dir "$ask" --id-prefix "$NIGHT_ASK" --text "$text" >/dev/null || return 1
  done
  printf '## %s-Q3\nyes\n' "$NIGHT_ASK" >"$ask/inbox/answers.md" || return 1
  "$KIT_ROOT/plugins/harness/bin/harness-inbox" apply --task-dir "$ask" >/dev/null || return 1

  mkdir -p "$KIT_REPO/.night/$NIGHT_DAY" || return 1
  cp "$NIGHT_FX/diffs.diff" "$KIT_REPO/.night/$NIGHT_DAY/direction-diffs.diff" || return 1
}

night_run() {
  # fail closed: the loop never starts with any claude but the stub
  [ "$(PATH="$NIGHT_CARDS/bin:$PATH" command -v claude || true)" = "$NIGHT_CARDS/bin/claude" ] || return 1
  NIGHT_RC=0
  NIGHT_OUT="$(cd "$KIT_REPO" && env PATH="$NIGHT_CARDS/bin:$PATH" STUB_ROOT="$KIT_REPO" \
    STUB_LOG="$NIGHT_STATE/stub.log" STUB_SCEN="$NIGHT_STATE/scen" STUB_PBIN="$KIT_ROOT/plugins/harness/bin" \
    STUB_PF_LOG="$NIGHT_STATE/pf.log" STUB_PF_DIR="$NIGHT_STATE/pf" STUB_NOTIFY_LOG="$NIGHT_STATE/notify.log" \
    TZ=UTC HARNESS_RUN_CLOCK_FILE="$NIGHT_STATE/clock" HARNESS_RUN_POLL_S=1 HARNESS_RUN_KILL_GRACE_S=2 \
    HARNESS_RUN_RESULT_GRACE_S=1 bash "$KIT_ROOT/plugins/harness/lib/run-cards.sh" --cards \
    --plugin-root "$NIGHT_CARDS/plugin" --max-usd 5 "$@" 2>&1)" || NIGHT_RC=$?
}

night_report() {
  # a host without zstd adds a NOTE about the unsealed stream
  sed -e "s|${KIT_REPO%/*}|<scratch>|g" -e '/^NOTE [^ ]*: the stream was not sealed, /d' "$KIT_REPO/.night/$NIGHT_DAY/report.md"
}
