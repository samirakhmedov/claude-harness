# Retro replay fixtures

Static inputs for the offline test of the retro replay runner. Nothing here is generated at runtime; the test copies what it needs.

Layout:

- `set/replay-task-a.md` to `set/replay-task-f.md`: brief files; the runner takes five of them by id.
- `settings/old.json`, `settings/new.json`: one-line settings files, one per arm, carrying `REPLAY_VARIANT`.
- `tasks/<case>/`: task directories with `research/answers.md` and `execution/live-budget.json` variants.
- `stub/claude`: fake `claude` that replays a stream file and contacts nothing.
- `stub/streams*/`: stream directories read by the stub.

What each task directory proves:

- `ok`: rehearsal and cost cases; hosts exactly 10, the requests of one proposal.
- `host-short`: refusal on the fifth take, because the host counter (4) and the remaining attempts (12 - 8) coincide.
- `attempts-exhausted`: refusal on the first take.
- `no-budget`: no budget file, so the run stops before any request.
- `no-answers`: no answers file, so the run stops before any request.
- `no-cap`: the answers file names a p40 key, not p46, so the run stops.

Stream directories:

- `streams`: normal results, cost 0.3 (old) and 0.2 (new) per request.
- `streams-heavy`: cost 9 per request in both arms.
- `streams-error`: one failing request for arm new, task e.
- `streams-noresult`: no result event.

Stub contract: the stub reads `-p <prompt>`, runs from a `proj-old` or `proj-new` directory, appends one request line to `STUB_LOG`, prints the matching stream file and exits 0. Anything unexpected (no `-p`, `--bare`, an unknown arm, a missing stream file) exits 99.

Validation: every `.json` file passes `jq empty` and every `.jsonl` line is valid JSON.
