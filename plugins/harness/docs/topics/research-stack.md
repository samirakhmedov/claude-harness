# Topic: stack

## Purpose

Establish the technology, security posture, candidate approaches and tools for the task. CLI tools come first: prefer a documented command line way to do each job so that an agent can run it headless.

## Required questions

- Which languages, frameworks and runtimes does the project use or need (discover before asking)?
- Which CLI tools cover build, test, lint, format and run, and how are they installed (list only; nothing is installed)?
- What are the security considerations (secrets handling, network exposure, dependency trust)?
- Which approaches exist for the core problem, with neutral pros, cons and facts for each?

## Output template

Write `research/NN-stack.md` with: discovered stack (paths); CLI tools table (tool, purpose, install source, link); security notes; approaches table (approach, pros, cons, facts, links); the question JSON array.

## Depth knobs (light/standard/deep)

| tier | scope |
|---|---|
| light | Discovered stack and the CLI tools already in use. |
| standard | Standard scope: CLI tools, security notes and two or more approaches per open decision. |
| deep | Standard plus dependency audit notes, supply chain considerations and a comparison matrix of approaches. |

## Sources to cite

Project manifests and configs (cite path), official tool documentation, security advisories of the chosen components.
