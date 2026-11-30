# Lessons

Capped at 60 lines. One entry per line: `L-<n> <fact> (evidence: <artefact kind>)`. Generic facts only, no task ids; the retro merges or drops older entries.

L-1 A session started outside the project root loaded no project agents, so every sub-agent ran as an inlined general-purpose agent on the orchestrator model. Start from the project root and assert the plugin load. (evidence: first-flight review, init event of a headless run)
L-2 Capabilities measured on one host were applied to another, so tools were marked unavailable that the build host had. One capability file per host, re-measured at every stage start. (evidence: handoff note and capability file header)
L-3 A gate that printed DEFERRED and exited 0 behind an opt-in variable let dozens of parts pass unchecked. An absent tool is DEFERRED; a present tool runs. (evidence: retro of the release stage, gate-lint fixtures)
L-4 Vacuous gates (a negated command that can never fail, a grep that matched a comment, an assertion that could not fail) looked green. Replay every gate against a mutated tree before trusting it. (evidence: first-flight review, retro decisions)
L-5 The orchestrator edited application files itself and skipped an owner-decided review under an automatic mode. The orchestrator delegates edits and records owner checks in a file that a script verifies. (evidence: first-flight review, owner-checks ledger)
L-6 A word-matching guard blocked remote commands that merely contained the elevation word inside a quoted payload. Match the first word of a local command, not text. (evidence: guard unit tests)
L-7 Final state drifted: execution done while the top level stayed executing, two divergent state files for one task. One writer and a transition table fix it. (evidence: state files of earlier tasks, state check output)
L-8 Task directories grew to gigabytes because copies and build output lived in scratch. Keep scratch small and report its size in the handoff. (evidence: disk usage of old task directories)
L-9 The cleanup period of the session store removes transcripts after a day, so any fact that is not written to a task artifact is lost. Durable state lives in files, not in the chat. (evidence: settings key and missing transcripts)
L-10 Plan numbers and gate lines went stale between planning and the final verification and turned red. Mark lines that a later part changes with a validity note and replay gates after each wave. (evidence: verification headers)
L-11 Automated levels were all green while the owner still found user-path defects. Test the paths a user takes and record coverage as met, partial, deferred or missing. (evidence: release retro, verifier vocabulary check)
L-12 An unattended run that hits a usage limit or an exited process must resume from saved state, not restart. Write a resume note per stage. (evidence: handoff of an interrupted build)
