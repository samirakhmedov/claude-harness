# resolve-diff-target

Fragment included by `/harness:review-diff`. Not a standalone command. Converts review source flags into the variables used by the review pipeline: `DIFF_PATH`, `CHANGED_FILES`, `REPO_PATH`, `BASE_REF`, `HEAD_REF`, `SLUG`. Contract: `${CLAUDE_PLUGIN_ROOT}/docs/conventions.md` section 10.

Never call any network or hosting service. Local git only.

## 1. Inputs

Source flags (at most one; if more than one is given, print usage and stop):

- no flag: default source = staged plus unstaged changes versus `HEAD`.
- `--staged`: staged changes only.
- `--base <ref>`: branch versus its merge-base with `HEAD`.
- `--range A..B`: commits between `A` and `B`.
- `--commit <sha>`: a single commit.
- `--files <paths>` (also accepted as positional paths): whole-file review, no git needed.

Variables:

- `PROJECT_ROOT`: project root directory, the path printed by `"${CLAUDE_PLUGIN_ROOT}/bin/harness-root"` (conventions section 2).

## 2. Mode detection

```bash
if [ -n "$FILES_GIVEN" ] || ! git -C "$PROJECT_ROOT" rev-parse --verify -q HEAD >/dev/null 2>&1; then
  MODE=files    # section 5
else
  MODE=git      # section 3
fi
```

`FILES_GIVEN` is set when `--files` or positional paths were passed. A repository without any commit is treated as no git.

## 3. Git mode: source commands

Set `SLUG` first (section 3.1), then run exactly one command per source. Each writes `DIFF_PATH` and a name list for `CHANGED_FILES`. Pass every user-supplied ref, sha or path as a separate quoted argument, never spliced into a command string.

| Source | Diff command | Name-list command | `BASE_REF` | `HEAD_REF` |
|---|---|---|---|---|
| default | `git -C "$PROJECT_ROOT" diff HEAD` | `git -C "$PROJECT_ROOT" diff HEAD --name-only` | `HEAD` | `HEAD` resolved to sha |
| `--staged` | `git -C "$PROJECT_ROOT" diff --cached` | `git -C "$PROJECT_ROOT" diff --cached --name-only` | `HEAD` | `HEAD` resolved to sha |
| `--base <ref>` | `git -C "$PROJECT_ROOT" diff "$MB"...HEAD` | `git -C "$PROJECT_ROOT" diff "$MB"...HEAD --name-only` | `$MB` | `HEAD` resolved to sha |
| `--range A..B` | `git -C "$PROJECT_ROOT" diff A..B` | `git -C "$PROJECT_ROOT" diff A..B --name-only` | `A` | `B` |
| `--commit <sha>` | `git -C "$PROJECT_ROOT" show --format= <sha>` | `git -C "$PROJECT_ROOT" show --format= --name-only <sha>` | `<sha>^` | `<sha>` |

For `--base <ref>`, first compute the merge-base: `MB=$(git -C "$PROJECT_ROOT" merge-base <ref> HEAD)`. If that fails, print `unknown base ref: <ref>` and stop.

The default source does not include untracked files. This is stated in the final report.

Write the diff and the name list:

```bash
git -C "$PROJECT_ROOT" <diff-command> > "$DIFF_PATH"
git -C "$PROJECT_ROOT" <name-list-command> > "$OUT_DIR/changed-files.txt"
CHANGED_FILES="$OUT_DIR/changed-files.txt"
```

### 3.1 SLUG and output directory

```bash
DATE=$(date +%Y%m%d)
SRC=<short-source>     # worktree | staged | base-<ref> | range-<A>-<B> | commit-<sha7> | files
SLUG="$DATE-$(printf '%s' "$SRC" | tr -c 'A-Za-z0-9._-' '-')"
OUT_DIR="$PROJECT_ROOT/.tasks/_reviews/$SLUG"
DIFF_PATH="$OUT_DIR/review.diff"
mkdir -p "$OUT_DIR"
```

For the default source, `<short-source>` is `worktree`.

### 3.2 Empty diff

```bash
if [ ! -s "$DIFF_PATH" ]; then
  echo "nothing to review"
  exit 0
fi
```

Stop after printing `nothing to review`. Do not create a worktree.

### 3.3 HEAD_REF and BASE_REF values

Resolve shas with `git -C "$PROJECT_ROOT" rev-parse --short HEAD` (or the explicit ref for `--range` and `--commit`). Store the resolved sha in `HEAD_REF`. `BASE_REF` follows the table; for `--base` it is the merge-base sha, not the ref name.

## 4. REPO_PATH (git mode)

- Default and `--staged`: `REPO_PATH=$PROJECT_ROOT`. The reviewed tree is the working tree.
- `--base <ref>`: `REPO_PATH=$PROJECT_ROOT`. The reviewed head is `HEAD`.
- `--range A..B` and `--commit <sha>`: compare the resolved `HEAD_REF` sha with `git -C "$PROJECT_ROOT" rev-parse HEAD`.
  - Equal: `REPO_PATH=$PROJECT_ROOT`.
  - Not equal: call the `worktree` fragment (`${CLAUDE_PLUGIN_ROOT}/commands/_fragments/worktree.md`) with `NAME=review-$SLUG`, `BASE=<HEAD_REF sha>`, `MODE=detached`. Set `REPO_PATH` to the `WORKTREE` output of that fragment. Do not change the checkout of `$PROJECT_ROOT`.

## 5. Files mode (no git, or `--files`)

No git commands run in this mode.

1. If no paths were given, print this and stop, asking the user for paths. Never invent a file set:

   ```
   usage: review-diff --files <path> [<path> ...]
   no git repository or no commit here: pass the files to review
   ```

2. For each path, check that it is a regular file. If not, print `not a file: <path>` and stop.
3. Build the synthetic diff of whole files against `/dev/null`:

   ```bash
   OUT_DIR="$PROJECT_ROOT/.tasks/_reviews/$SLUG"
   DIFF_PATH="$OUT_DIR/review.diff"
   mkdir -p "$OUT_DIR"
   : > "$DIFF_PATH"
   for f in "${PATHS[@]}"; do
     diff -u /dev/null "$f" >> "$DIFF_PATH" || [ $? -eq 1 ]
   done
   ```

   `diff` exits 1 when it produces output, which is success here. Exit 2 is a real error and stops the run.
4. `CHANGED_FILES` = the given paths, one per line, written to `$OUT_DIR/changed-files.txt`.
5. `BASE_REF=none`, `HEAD_REF=none`, `REPO_PATH=$PROJECT_ROOT`.
6. Print `whole-file review: no git diff, each listed file is reviewed in full`.
7. Apply the empty check from section 3.2.

## 6. Outputs

The fragment leaves these variables set for the caller:

- `DIFF_PATH`: `$PROJECT_ROOT/.tasks/_reviews/<SLUG>/review.diff`
- `CHANGED_FILES`: path to a file with one changed file per line
- `REPO_PATH`: `$PROJECT_ROOT` or a detached worktree from the `worktree` fragment
- `BASE_REF`: base ref, merge-base sha, or `none`
- `HEAD_REF`: head ref or sha, or `none`
- `SLUG`: `<YYYYMMDD>-<short-source>`

## 7. Safety

- No write outside `$PROJECT_ROOT/.tasks/_reviews/<SLUG>/`, except the detached worktree in section 4.
- No `--force`, no `reset`, no `checkout` of `$PROJECT_ROOT`.
- No commit, no push.
