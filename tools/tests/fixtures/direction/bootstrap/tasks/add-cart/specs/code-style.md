# Code style: add-cart

Cart code uses plain functions (`.tasks/add-cart/research/answers.md:7`). The lines inbox/answers.md:13 and answers.md:13 are not citations.

```
| rule_id | scope glob | rule |
|---|---|---|
| fenced-rule | x | MARKER-FENCED |
```

## Rules

### Python

| rule_id | scope glob | rule | good example | bad example | severity | source path:line |
|---|---|---|---|---|---|---|
| `one-function-per-step` | `src/**` | One function per cart step | `add()` | `do_all()` | major | src/app.py:1 |
| `no-silent-except` | `src/**` | An except block names its error \| logs it | `raise` | `pass` | major | src/app.py:1 |
