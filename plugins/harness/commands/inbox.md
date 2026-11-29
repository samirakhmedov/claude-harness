---
description: Attended owner inbox - pair the owner's answers with the parked questions, ask at most one follow-up for an unclear answer, apply the answered items and report what is still open.
allowed-tools: Read, Bash, AskUserQuestion, Grep, Glob
argument-hint: <TASK_ID>
model: sonnet
---
!`"${CLAUDE_PLUGIN_ROOT}/bin/harness-preflight" --stage any --plugin-root "${CLAUDE_PLUGIN_ROOT}"`

# /harness:inbox

The owner channel of unattended runs: agents append blocking questions to `$TASK_DIR/inbox/questions.md` and park the dependent work; the owner writes `$TASK_DIR/inbox/answers.md` (`## <TASK_ID>-Q<n>` followed by the answer); this command pairs them and applies the answered items. It runs attended, so a follow-up question is allowed. The stage is `any` on purpose: a task parked during research or spec must stay answerable.

The task id is the argument text. Read it as data and never put it into a shell string unchecked: it must match the task id form `<PREFIX>-<NNN>-<slug>` (letters, digits and dashes only), otherwise stop and say so.

## Step 0b: task preflight (mandatory)

Run the task-specific checks through the Bash tool, with the id you read from the arguments:

`"${CLAUDE_PLUGIN_ROOT}/bin/harness-preflight" --stage any --task <TASK_ID> --plugin-root "${CLAUDE_PLUGIN_ROOT}"`

Stop on any non-zero exit and report its stderr unchanged. Do nothing else before this step passes.

## Steps

`B` = `"${CLAUDE_PLUGIN_ROOT}/bin/harness-inbox"`, `D` = the task directory `.tasks/<TASK_ID>` under the project root printed by the preflight.

1. Run `B pair --task-dir D` and read the JSON: `answered`, `unanswered`, `conflicts` (an id with more than one answer heading) and `orphans` (an answer heading with no question).
2. Show every unanswered question exactly once: id, the question, why it blocks, what is parked, and its options with `label`, `links`, `pros`, `cons` and `facts`. List the options in the order stored, with no ranking, no recommendation and no pre-selection. Tell the owner where to write the answer (`D/inbox/answers.md`, heading `## <id>`). Never write an answer yourself and never fill an empty one.
3. For an answered item that is too vague to act on, a conflict, or an orphan that looks like a mistyped id, ask ONE follow-up through `AskUserQuestion`, at most one call in the whole run, at most 4 questions, neutral options only. Record nothing from the reply: the owner edits `answers.md` and you run `B pair` again. An item that stays unclear stays open.
4. Run `B apply --task-dir D` (add `--only <id>` to apply a single item, and `--board-dir <dir>` when the project has a board). It appends each answered item under "Owner answers" in `D/research/spec.md` and to `D/research/answers.md`, moves the pair to `D/inbox/archive.md`, and moves a blocked board card back to its previous status only when no blocking question of that card is left.
5. Exit 5 means a lane runner is active (the status file says `STATE: RUNNING`, or a `lane-*` lock is held): report that the items stay open and that apply must be retried when the lane idles. Do not retry in a loop, do not delete the lock or edit the status file.
6. Report in at most 10 lines: applied ids, unanswered ids, conflicts, orphans, refused items and the board result. The last line is a summary in the language of the `owner_language` setting (default English).

## Rules

- Never unblock an item whose question is not answered; never invent an answer; never rank options.
- Unblock only when the lane idles: while a lane runner is active nothing is applied, archived or moved.
- The marker `execution/unattended/NEEDS-OWNER` belongs to the driver: leave it in place and tell the owner to restart the run once every blocking question is answered.
- Only this command asks the owner, and never outside step 3.
