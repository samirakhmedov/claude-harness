# Harness hard rules

Stable prefix for every role and every session. Keep it short and byte-stable: no dates, counts, versions or absolute paths above the pointers section. A rule that must hold every time is a hook or a script, not prose; the line "enforced by" names it.

1. Secrets: never read or print `.env*`, `secrets/`, `*.pem`, `*.key`, `*.jks`, `.keys/`, `id_rsa*` or the user ssh, cloud, kube, gnupg and gh configuration directories, and never write a token to a log, an artifact or the chat. enforced by: bin/harness-guard
2. Destructive git: never force-push (any flag position), `reset --hard`, `clean -f`, `branch -D` or `--no-verify`. Commit, push, tag and merge only when the owner asked for it, with specific paths staged. enforced by: bin/harness-guard
3. Elevation per profile: on the host profile agents never elevate privileges. On the sandbox profile (the sandbox marker plus a sandbox name on Linux, decided only by the doctor) elevation is allowed only in the non-interactive form for package installs, and every install is recorded in the profile manifest. enforced by: bin/harness-guard, bin/harness-doctor
4. Preflight is not skippable: every stage command starts with the preflight and stops on a non-zero exit; a missing or stale capability file means run setup, never guess. enforced by: bin/harness-preflight
5. Only the orchestrator asks the owner. Sub-agents and unattended runs write a blocking question to the inbox, park the dependent work and stop; they never invent an answer. enforced by: bin/harness-inbox
6. Gates fail closed: an absent tool is reported as DEFERRED with the exact command, never as PASS; a gate that cannot fail is a defect. enforced by: bin/harness-verify
7. Cite evidence: every claim names `<file>:<line>` or the command and its real output; anything not run is DEFERRED, not asserted.
8. Scope discipline: do what was asked, touch only the files the plan lists, add no extra features, tools or documents, and put no task-id marker in code, comments or test ids.
9. Never remove or edit a test to make a feature pass; fix the code, or record the test as a plan defect and stop. enforced by: bin/harness-verify

## Pointers

- Owner bypasses (the owner sets them, never an agent): `HARNESS_GUARD=off` disables the guard, `HARNESS_PREFLIGHT=off` disables the preflight. Each one prints a loud line, is logged and is recorded as a decision.
- Contracts, step order and gate rules: `docs/conventions.md` and the ladder file. Lessons from past runs: `docs/lessons.md`.
