#!/usr/bin/env bash
# Tests for tools/check-portability.sh. Seeded violations live only in tools/tests/fixtures/portability;
# this file checks the lint output by file, line number and label and never spells a banned construct.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
# shellcheck source=tools/tests/lib.sh
. "$here/lib.sh"

lint="$root/tools/check-portability.sh"
fx=tools/tests/fixtures/portability
cd "$root"

# ---- seeded GNU-only fixture: line number and label per finding
out=0
res="$(bash "$lint" "$fx/bad-gnu.sh" 2>&1)" || out=$?
t_assert_eq 1 "$out" "bad-gnu exit code"
t_assert_contains "$res" "bad-gnu.sh:3: [date-d]"
t_assert_contains "$res" "bad-gnu.sh:4: [stat-c]"
t_assert_contains "$res" "bad-gnu.sh:5: [sed-i]"
t_assert_contains "$res" "bad-gnu.sh:6: [readlink-f]"
t_assert_contains "$res" "bad-gnu.sh:7: [grep-P]"
t_assert_contains "$res" "bad-gnu.sh:8: [xargs-r]"
t_assert_contains "$res" "bad-gnu.sh:9: [base64-w]"
t_assert_contains "$res" "bad-gnu.sh:10: [flock]"
t_assert_contains "$res" "bad-gnu.sh:11: [gsed]"
t_assert_contains "$res" "bad-gnu.sh:12: [bare-timeout]"
t_assert_contains "$res" "bad-gnu.sh:13: [bare-timeout]"
t_assert_contains "$res" "11 finding(s)"

# ---- seeded bash 4 fixture
out=0
res="$(bash "$lint" "$fx/bad-bash4.sh" 2>&1)" || out=$?
t_assert_eq 1 "$out" "bad-bash4 exit code"
t_assert_contains "$res" "bad-bash4.sh:3: [declare-A]"
t_assert_contains "$res" "bad-bash4.sh:4: [mapfile]"
t_assert_contains "$res" "bad-bash4.sh:5: [readarray]"
t_assert_contains "$res" "bad-bash4.sh:6: [case-expansion]"
t_assert_contains "$res" "bad-bash4.sh:7: [case-expansion]"

# ---- clean fixture and usage errors
t_assert_exit 0 bash "$lint" "$fx/good.sh"
t_assert_exit 2 bash "$lint" "$fx/no-such-file.sh"

# ---- scratch tree: header rule, fixtures exclusion, and the portable-ok exemption
scratch="$(t_tmpdir)"
mkdir -p "$scratch/plugins/x/bin" "$scratch/plugins/x/lib" "$scratch/tools/tests/fixtures"
cp "$fx/good.sh" "$scratch/tools/ok.sh"
cp "$fx/bad-gnu.sh" "$scratch/tools/tests/fixtures/seeded.sh"
printf 'echo no shebang\n' >"$scratch/plugins/x/bin/no-shebang"
printf '#!/usr/bin/env bash\necho no strict mode\n' >"$scratch/plugins/x/bin/no-strict"
printf '#!/usr/bin/env bash\nset -euo pipefail\necho fine\n' >"$scratch/plugins/x/bin/fine"
printf '{"a":1}\n' >"$scratch/plugins/x/bin/data.json"
printf 'FROM scratch\n' >"$scratch/tools/Dockerfile"
out=0
res="$(cd "$scratch" && bash "$lint" 2>&1)" || out=$?
t_assert_eq 1 "$out" "scratch default scan exit code"
t_assert_contains "$res" "plugins/x/bin/no-shebang:1: [shebang]"
t_assert_contains "$res" "plugins/x/bin/no-shebang:1: [strict-mode]"
t_assert_contains "$res" "plugins/x/bin/no-strict:1: [strict-mode]"
t_assert_not_contains "$res" "plugins/x/bin/no-strict:1: [shebang]"
t_assert_not_contains "$res" "plugins/x/bin/fine"
t_assert_not_contains "$res" "data.json"
t_assert_not_contains "$res" "Dockerfile"
t_assert_not_contains "$res" "seeded.sh"
t_assert_not_contains "$res" "ok.sh"

# marker is honoured only in the portable layer, and only with a reason
sed 's/$/ # portable-ok: seeded for the test/' "$fx/bad-gnu.sh" >"$scratch/plugins/x/lib/portable.sh"
t_assert_exit 0 bash -c "cd '$scratch' && bash '$lint' plugins/x/lib/portable.sh"
sed 's/$/ # portable-ok:/' "$fx/bad-gnu.sh" >"$scratch/plugins/x/lib/portable.sh"
t_assert_exit 1 bash -c "cd '$scratch' && bash '$lint' plugins/x/lib/portable.sh"
cp "$fx/bad-gnu.sh" "$scratch/plugins/x/lib/portable.sh"
t_assert_exit 1 bash -c "cd '$scratch' && bash '$lint' plugins/x/lib/portable.sh"
sed 's/$/ # portable-ok: seeded for the test/' "$fx/bad-gnu.sh" >"$scratch/plugins/x/lib/other.sh"
t_assert_exit 1 bash -c "cd '$scratch' && bash '$lint' plugins/x/lib/other.sh"
sed 's/$/ # portable-ok: seeded for the test/' "$fx/bad-gnu.sh" >"$scratch/plugins/x/bin/helper.sh"
t_assert_exit 1 bash -c "cd '$scratch' && bash '$lint' plugins/x/bin/helper.sh"

# ---- real tree, limited to files this part owns (valid until part 05)
own="plugins/harness/lib/portable.sh tools/tests/run.sh tools/tests/lib.sh tools/docker-leg.sh tools/sync-shared.sh"
own="$own tools/tests/test-portable.sh tools/tests/test-lint.sh tools/tests/test-shared-lib.sh tools/tests/test-docker-leg.sh"
t_assert_exit 0 bash "$lint" $own

t_summary
