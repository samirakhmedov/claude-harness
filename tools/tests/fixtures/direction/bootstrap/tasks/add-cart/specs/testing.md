# Testing: add-cart

## Discovered gates

| check | command | source file:line | available |
|---|---|---|---|
| unit tests | `python3 -m unittest` | pyproject.toml:1 | yes |
| seed data | `cat secrets/seed.sql` | Makefile:3 | yes |

## Test levels

| level | scope | requirement ids | command |
|---|---|---|---|
| unit | cart functions | R-1 | `python3 -m unittest` |
