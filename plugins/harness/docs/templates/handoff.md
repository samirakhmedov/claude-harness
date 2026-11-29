# Handoff: <stage>

Written at the end of a flow stage to `$TASK_DIR/handoff/<stage>.md` (conventions section 14). The next stage starts from this file and the artefacts it names, nothing else.

Rule: restate facts; never refer back to the conversation. Every decision, path, command and value the next stage needs is written here in full.

## Stage

<research | spec | build | release>

## Task

- Task id: <TASK_ID>
- Task directory: `.tasks/<TASK_ID>/` (relative to the project root)
- Brief summary: <one or two sentences restating the brief>

## Environment

- `profile`: <host | sbx>
- `measured_utc`: <timestamp from the capability file>
- `plugin_version`: <version>
- `session_model`: <model, or `unknown`>
- `host_id`: <host id from the capability file>

## Decisions (with reasons)

- <decision>: <reason>

## Artefacts (paths relative to the task dir)

- `<path>`: <what it contains and why the next stage reads it>

## Commands to re-run gates

```bash
<exact command, one per line, as it runs from the project root>
```

## Open questions and assumptions

- Open: <question> (blocking: yes | no)
- Assumption: <assumption> (recorded because the user did not answer)

## Next stage and exact command

- Next stage: <stage name>
- Start it in a fresh session with: <exact command or instruction>
