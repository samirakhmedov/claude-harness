# Access

| need | kind | what | check | status | owner command | cards |
|---|---|---|---|---|---|---|
| cli:bash | cli | Bash shell | capability file tools.bash.present | OK | - | test-harness |
| cli:fixture-cli | cli | Fixture command line tool | capability file tools.fixture-cli.present | MISSING | echo install the fixture cli | ci |
| cli:git | cli | Git client | capability file tools.git.present | OK | - | scaffold |
| cli:node@20 | cli | Node.js 20 runtime | capability file tools.node.present | OK | - | scaffold, test-harness |
| env:HARNESS_FIXTURE_TOKEN | env | Fixture token for the CI workflow | env presence | OK | - | - |
