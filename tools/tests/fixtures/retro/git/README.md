# Retro git collector fixtures

Static inputs for `tools/tests/test-retro-git.sh`. Nothing here is a repository.

- `shop/`: base file contents (`app.txt`, `other.txt`) that the test commits into a scratch repository.
- `clock/`: base file contents for the time-anchor scratch repository.
- `state/`: `state.json` templates. `MERGE_FROM_SHA` and `MERGE_TO_SHA` are placeholders, replaced at runtime by `sed` into a new file.
- `state/shop-job-bad.txt`: malformed JSON on purpose (a `.txt` name keeps `jq empty` loops away from it).
- `messages/`: hostile commit subject text, used as data only.

`tools/tests/test-retro-git.sh` creates, at runtime, every repository, `.tasks` directory and FIFO. None of them is stored here.
