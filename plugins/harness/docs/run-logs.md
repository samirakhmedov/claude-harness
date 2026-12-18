# Stream logs

Each stage launch and each card launch keeps its own stdout stream file, so a resume or a retry never overwrites an earlier file. This page states the contract of those files once: names, sealing, readers, location, retention and the doctor size row. It describes the shipped behaviour of the launch helpers in `plugins/harness/lib/run-common.sh`.

## File names

- `rc_launch_next BASE` creates the empty file `<base>.<NNN>.stdout.jsonl`, where NNN is three digits: the highest existing number (plain or sealed) plus one, or `001` when none exists. It creates no directory.
- Creation uses noclobber, so an existing file is never overwritten. A lost race moves on to the next number, with at most three attempts in total.
- Beyond 999, `rc_launch_next` prints `no free launch number under <base>` on stderr and returns 1. It also returns 1 when the file cannot be created. The stage launch then stops with `cannot create a launch stream file` (`launch_stage` in `harness-run`).
- Stage base: `<task dir>/execution/unattended/<stage>`. The first start, a retry, a relaunch after a usage-limit wait and a resume each get their own file, logged as `stream file of <stage>: <path>`.
- Card base: `.night/<date>/card-<id>` under the project root (`run-cards.sh`).
- A legacy `<base>.stdout.jsonl` is listed first by `rc_launch_files`.
- The probe file `probe.stdout.jsonl` sits outside the numbered scheme and is never sealed.

## Sealing

`rc_seal FILE` accepts only a file named `<base>.<NNN>.stdout.jsonl`. It:

1. compresses the file once with `zstd -q -o <FILE>.zst <FILE>` into `<base>.<NNN>.stdout.jsonl.zst`;
2. checks the sealed copy with `zstd -tq`;
3. removes the plain file only after the check passes, then prints `SEALED <FILE>.zst`.

Exit codes:

- 0: sealed.
- 1: refused name, an existing sealed copy, or a failed compress or verify. A sealed copy made by this call is removed; the plain file is kept.
- 3: `zstd` is absent. `rc_seal` prints `DEFERRED (tool-absent:zstd): zstd -q -o <FILE>.zst <FILE>` on stdout and keeps the plain file.

The `zstd` CLI is the only writer of `.zst` files.

## When sealing runs

- Stage launches: `seal_launch` in `harness-run` runs after the launch is read and classified, and also on init failure. A seal problem logs `WARNING launch stream not sealed (exit N), plain file kept`. Exits 0 and 3 log their output line, so the DEFERRED line reaches `driver.log`. A seal never aborts the run.
- Card launches: `seal_card_stream` in `run-cards.sh` runs after the card is processed. A failed or deferred seal writes `NOTE <id>: the stream was not sealed, the plain file was kept: <output>` to `report.md`. It never changes the card outcome.

## Readers

- `rc_launch_files BASE` lists the launches of a stage in order. It returns the plain file when both copies of one NNN exist (with a warning on stderr), otherwise the sealed one.
- `rc_stream_cat FILE` writes the plain bytes, or the output of `zstd -dc -- <FILE>` for a sealed file. It returns 1 when the file is unreadable, and returns 3 with `DEFERRED (tool-absent:zstd): zstd -dc -- <FILE>` on stderr when `zstd` is absent.
- The stage readers `rc_stage_collect`, `rc_signal_text_stage`, `rc_classify_stage` and `rc_stage_cost` read every launch of a stage.
- `harness-verify research-lint --web-log` accepts a plain or a `.zst` stream log (see `research-lint.md` in the same directory).
- The retro collectors (`plugins/harness/lib/retro-*.sh`, named generically because the set grows) decode `.zst` files through `zstd -dc` where they read stream content.

## Location

Streams sit under the task directory (`.tasks/<id>/execution/unattended/`) and under `.night/<date>/` in the project root. They are never under `~/.claude/projects`, so deleting session transcripts does not remove them.

## Retention

The rule is: no automatic deletion in v0.3.x. No code prunes stream files by age, by size or at launcher start. The owner removes files by hand. The only removals the harness makes are the plain copy after a verified seal and the partial sealed copy after a failed seal.

## Doctor size row

`harness-doctor check` prints `stream-logs` rows. Candidates are every entry of `<root>/.night` and every `<root>/.tasks/<name>/execution/unattended`. Size is the allocated size (`st_blocks * 512`), measured with lstat only: no file is opened, and symlinks inside a directory are not followed.

Row shapes:

- `OK stream-logs: <rel>: <bytes> bytes allocated (<n> files)` for each measured directory.
- `OK stream-logs: total <bytes> bytes allocated in <n> directories`.
- `OK stream-logs: none found under <root>`.

The WARN rows (a directory resolving outside the project root, an unreadable directory, an unresolvable root, a size that cannot be measured) skip the directory and do not count its size. Without `python3` the row is `DEFERRED (tool-absent:python3): harness-doctor check  # stream-logs`. The row removes nothing and never changes the exit code. It reports exactly the measured set above.
