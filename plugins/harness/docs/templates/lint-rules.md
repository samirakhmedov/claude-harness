# Lint rules

Written to `$TASK_DIR/specs/lint-rules.md` (conventions section 14). The `fl-linter` agent (model haiku) reads this file and checks only the changed files that match each rule's scope glob.

Every linter finding quotes the `rule_id` from this table and a real line from the file (`file` and `new_line`). A finding without a real quoted line is not a finding.

## Rules

| rule_id | scope glob | rule | good example | bad example | severity |
|---|---|---|---|---|---|
| `<rule-id>` | `<glob, for example src/**/*.py>` | <one sentence stating what must hold> | <short code or text that satisfies the rule> | <short code or text that breaks the rule> | critical, major, minor or nit |

Rules for writing a rule:

- One behaviour per rule. The rule must be checkable by reading the changed file.
- `rule_id` is lower-case kebab-case and unique within the table.
- Each rule has a good and a bad example so that the linter can judge a case without guessing.
