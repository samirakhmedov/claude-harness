# Behavioural evals of roles

Live evals run a role with `claude plugin eval` and grade what it did. They are the proof for changed role text. They call models, so only the owner starts them. They are not part of `tools/tests/run.sh` or of the acceptance tests, which stay offline.

## Layout

One directory per case: `plugins/harness/evals/<milestone>/<role>-<case>/`.

```
<role>-<case>/
  prompt.md                        frontmatter and the task given to the role
  case.yaml                        optional, for context.add_dirs fixtures; it holds no graders key
  graders/<name>.md                one grader per file; the file name is the grader name
  recorded/pass/last_message.md    a recorded output that must pass
  recorded/pass/trace.jsonl        stream-json lines, needed by transcript graders
  recorded/pass/files/<path>       files the run created
  recorded/fail/...                the same shape, holding the planted bad output
```

Milestone and case names are lower-case kebab case, and a case name has at least one hyphen. `results` is a reserved name: a manual `claude plugin eval` run writes there, and git does not ignore it. A later card adds only case directories and its own test.

A case normally sets `max_turns` and `allowed_tools` in the `prompt.md` frontmatter. The keys accepted there are `schema_version`, `name`, `description`, `tags`, `plugins`, `runs`, `expected_outcome`, `model`, `max_turns`, `timeout_seconds`, `allowed_tools`, `disallowed_tools`, `append_system_prompt` and `env`.

## Graders

There are six grader types and no custom-code grader. "Code grader" means one of the four computed types.

| type | kind | keys besides `type`, `weight`, `arm` |
|---|---|---|
| `regex` | code | `pattern` or the file body (exactly one; a body pattern is trimmed of surrounding whitespace), `flags`, `match` (`contains`, `not_contains`, `count:N`), `target` |
| `tool_used` | code | `tool`, `input_match`, `min` (default 1), `max` |
| `tool_order` | code | `before`, `after` |
| `file_exists` | code | `path`, `exists` |
| `llm` | judge | `criteria`, `focus` |
| `baseline` | judge | `baseline_file`, `criteria` |

A code grader is preferred. A judge grader names why no code grader can decide. The reason is a comment line in its frontmatter, which a YAML loader ignores:

```markdown
---
type: llm
# why-no-code: whether the advice fits the reader is a judgement that no pattern decides
---

The advice fits a reader who has not seen the repository.
```

Every case has at least one code grader. Every code grader must accept `recorded/pass` and refuse `recorded/fail`, so plant one bad output that breaks all of them at once. A judge grader is not evaluated offline.

## Offline check

```
bash tools/e2e/role-evals.sh --milestone <name> --check
```

It needs `bash` and `python3` only: no consent, no `claude`, and it works in a worktree. Exit 0 means every case of the milestone passed, 1 means a case failed, 2 means a usage error or no case to check. It reimplements the grader semantics and refuses what it cannot mirror.

Supported subset:

- Frontmatter: one `key: value` per line; plain, single-quoted or double-quoted values; a one-line `{ k: v }` map for `target`, `focus`, `before` and `after`; comment lines. No block map or block scalar.
- Regex: flags `i`, `m`, `s`; groups `(?:`, `(?=`, `(?!`, `(?<=`, `(?<!`; letter escapes `\b \B \d \D \w \W \s \S \n \r \t \f \v \x`. No possessive quantifier, `[]`, `[^]` or `{,n}`. Matching is ASCII for `\d`, `\w`, `\s` and case folding, so `\s` is narrower than in a live run.
- Glob (`file_exists`): `**`, `*` (not across `/`), `?` and literal text. No braces, classes or negation.
- One final newline of `last_message.md` is ignored, because a live last message has none.
- `count:N`: the good output must hold exactly N matches and the bad output fewer than N.
- `mock_calls` targets are not supported.

Prefer grading the last message or a produced file over transcript graders (`tool_used`, `tool_order`, `target: trace`): it is not yet shown whether a live run counts the tool calls of subagents.

## Live run (owner only)

1. Add a line to `research/answers.md` of the project task directory, at the start of a line: `LIVE-ROLE-EVALS: usd=<amount>`.
2. Rehearse offline, from the main working tree:

```
bash tools/e2e/role-evals.sh --milestone <name> --task-dir <project task dir> --rehearse
```

3. Run the same command without `--rehearse`.

`--plugin-root <abs dir>` selects another plugin build; a path under `.worktrees` is refused. Without the line the script prints `DEFERRED (owner-consent): <command>` and calls nothing.

The script runs `claude plugin eval` with `--no-publish` (the report stays local), `--max-cost-usd` set to what is left of the budget, `--ablation none` and `--allow-tools Write Edit`. There is no `Bash` grant and no scaffold script, so fixtures come from the prompt or `context.add_dirs`.

The budget is cumulative over all milestones and runs of one project task directory. The ledger is `execution/role-evals/budget.tsv`; a run that left no result file counts as the whole amount it was given, and the owner raises `usd=` to continue. Runs already in flight can exceed the ceiling. Results go to `execution/role-evals/<milestone>/run-<n>/`.

## Data

Fixtures and recorded outputs carry no secret and no private data. Every `*.json` file under `plugins/` must parse (`tools/check-plugins.sh`), so a planted broken JSON output uses another suffix.
