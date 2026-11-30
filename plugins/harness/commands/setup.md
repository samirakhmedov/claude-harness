---
description: Prepare this host for the harness - measure capabilities, write the capability file the preflight reads, propose installs and settings changes, and apply only what the owner approves.
allowed-tools: Read, Bash, AskUserQuestion
model: sonnet
---

# /harness:setup

Owner-facing preparation. This command carries no preflight on purpose: it creates the capability file that the preflight of every stage command needs. Everything is implemented by two scripts, so the same steps work without Claude: `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup"` and `"${CLAUDE_PLUGIN_ROOT}/bin/harness-doctor"`. Reply in the owner's configured language (default English).

Rules for the whole run:

- Nothing is installed, written or changed without an explicit answer from the owner for that single item. A decline or no answer means "do nothing" and the run continues.
- Never use privilege elevation. An install line that needs elevation is shown to the owner and never run by you; the script refuses such lines.
- Items that are not flagged `safe=yes` are never run by you. Print their exact line and tell the owner to run `harness-setup install --item <ID>` in their own terminal, where the script asks for confirmation itself.
- Every `harness-setup` and `harness-doctor` call below passes `--plugin-root "${CLAUDE_PLUGIN_ROOT}"` and, when a project root is known, `--project-root "<project root>"` explicitly.

## Step 1: project root

Run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-root"` through the Bash tool and keep the printed path as the project root. If it exits non-zero (for example the session started in the home directory), say so, skip every project-level step below (bootstrap, project settings, project pointer block) and continue with the user-level steps.

## Step 2: measure and show the table

1. Run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup" check --plugin-root "${CLAUDE_PLUGIN_ROOT}" --project-root "<project root>"` and show the rows as a table (status, name, detail).
2. Run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-doctor" write --net --plugin-root "${CLAUDE_PLUGIN_ROOT}" --project-root "<project root>"`. It prints the path of the capability file it wrote; report that path. A non-zero exit is reported with its stderr and stops the run.
3. Show the `drivers` rows from step 1 with this note: "Unusable drivers are DEFERRED, not failures; install the testing plugin and run its setup command to register drivers."
4. A `WARN claude-version` row means Claude Code is below the minimum; tell the owner to update it.

## Step 3: bootstrap

Run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup" bootstrap --plugin-root "${CLAUDE_PLUGIN_ROOT}" --project-root "<project root>"`. It creates the data directory and `.tasks/_harness` idempotently and records what it created, so that `teardown` can remove exactly that.

## Step 4: plan and consent per item

1. Run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup" plan --plugin-root "${CLAUDE_PLUGIN_ROOT}" --project-root "<project root>"` and show the output: proposed installs (printed only) and the settings diffs.
2. For each missing install item, ask with `AskUserQuestion`, one question per item, with neutral options "Run this line" and "Do not run". Show the exact line in the question. For an item flagged `safe=yes` and answered "Run this line", run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup" install --item <ID> --yes --plugin-root "${CLAUDE_PLUGIN_ROOT}"` and report the result. For any other item print the line and the terminal instruction from the rules above.
3. For the user-level settings, run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup" settings-diff --target user --plugin-root "${CLAUDE_PLUGIN_ROOT}"`, show the diff and ask with `AskUserQuestion` with neutral options "Apply this diff" and "Do not apply". On "Apply this diff" run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup" settings-apply --target user --yes --plugin-root "${CLAUDE_PLUGIN_ROOT}"`; the script writes a timestamped backup next to the file first. Report the backup path.
4. Do the same for `--target project` (the project `.claude/settings.json`, which enables the plugin), when a project root is known.
5. Optional: offer the pointer block for the project `CLAUDE.md` with the same neutral two-option question. On approval run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup" project-claude --yes --plugin-root "${CLAUDE_PLUGIN_ROOT}" --project-root "<project root>"`.

## Step 5: verify and report

Run `"${CLAUDE_PLUGIN_ROOT}/bin/harness-setup" verify --net --plugin-root "${CLAUDE_PLUGIN_ROOT}" --project-root "<project root>"`. Show what changed since the capability file was written, the git access result, the installed plugin version and the owner commands `gh auth login` and `gh auth setup-git` for a failed access check.

Finish with a short list: what was installed, which settings files were changed (with backup paths), what the owner declined, and which rows remain DEFERRED.
