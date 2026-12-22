#!/usr/bin/env bash
# Runs every tools/tests/test-*.sh with the bash that runs this script, one PASS or FAIL line per file.
# A file that exits 0 and printed lines starting with "DEFERRED (" is shown as PASS-WITH-DEFERRED with those lines
# under it, and a line before the last one gives the number of such files. A non-zero exit is always FAIL.
# HARNESS_TEST_ONLY=<prefix> keeps only test files whose name starts with the prefix.
# A tools/tests/quarantine-<name>.sh is outside the gate: a run with an empty prefix lists it and never runs it.
# Its header holds these four lines, before or after the set line:
#   # quarantine-question: <id>
#   # quarantine-first-day: YYYY-MM-DD
#   # quarantine-milestone: <name>
#   # quarantine-last-day: YYYY-MM-DD
# HARNESS_TEST_ONLY=quarantine-<name> runs one such file by hand, without a header check.
# Exit status is non-zero when a test failed, when no test matched, or when a listed header is bad or expired. Days are
# UTC dates, and on the last day itself the file is still accepted.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
prefix="${HARNESS_TEST_ONLY:-}"
kind='test'
case "$prefix" in quarantine-*) kind='quarantine' ;; esac

# check_quarantine <file>: prints one QUARANTINED or FAIL line and returns 0 or 1. It only reads the file. The caller
# uses ||, which turns set -e off in here, so every failed check returns explicitly.
check_quarantine() {
  local name="${1##*/}" line key value day seen=' ' question='' first='' milestone='' last='' today
  local day_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in
      '#'* | '' | 'set '*) ;;
      *) break ;;
    esac
    case "$line" in
      '# quarantine-'*:*) ;;
      *) continue ;;
    esac
    key="${line#'# quarantine-'}"
    key="${key%%:*}"
    case "$seen" in *" $key "*) continue ;; esac
    seen="$seen$key "
    value="${line#*:}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    case "$key" in
      question) question="$value" ;;
      first-day) first="$value" ;;
      milestone) milestone="$value" ;;
      last-day) last="$value" ;;
    esac
  done <"$1"

  # presence comes first: h_epoch_from_iso aborts the shell on an empty argument
  key=''
  if [ -z "$question" ]; then
    key='question'
  elif [ -z "$first" ]; then
    key='first-day'
  elif [ -z "$milestone" ]; then
    key='milestone'
  elif [ -z "$last" ]; then
    key='last-day'
  fi
  if [ -n "$key" ]; then
    echo "FAIL $name (missing quarantine-$key)"
    return 1
  fi
  for key in first-day last-day; do
    day="$first"
    [ "$key" = first-day ] || day="$last"
    if [[ ! "$day" =~ $day_re ]] || ! h_epoch_from_iso "$day" >/dev/null 2>&1; then
      echo "FAIL $name (quarantine-$key is no date: $day)"
      return 1
    fi
  done
  if [ "${last//-/}" -lt "${first//-/}" ]; then
    echo "FAIL $name (last day $last is before first day $first)"
    return 1
  fi
  today="$(date -u +%Y-%m-%d)" || today=''
  if [[ ! "$today" =~ $day_re ]]; then
    echo "FAIL $name (today is unreadable: $today)"
    return 1
  fi
  if [ "${today//-/}" -gt "${last//-/}" ]; then
    echo "FAIL $name (question $question: last day $last has passed)"
    return 1
  fi
  echo "QUARANTINED $name (question $question, last day $last)"
}

ran=0
failed=0
deferred=0
for f in "$here/$kind"-*.sh; do
  [ -f "$f" ] || continue
  name="${f##*/}"
  case "$name" in
    "$prefix"*) ;;
    *) continue ;;
  esac
  ran=$((ran + 1))
  rc=0
  out="$("${BASH:-bash}" "$f" 2>&1)" || rc=$?
  last="$(printf '%s\n' "$out" | tail -n 1)"
  if [ "$rc" -eq 0 ]; then
    lines="$(printf '%s\n' "$out" | LC_ALL=C sed -n '/^DEFERRED (/p')"
    if [ -n "$lines" ]; then
      deferred=$((deferred + 1))
      echo "PASS-WITH-DEFERRED $name ($last)"
      printf '%s\n' "$lines" | sed 's/^/    /'
    else
      echo "PASS $name ($last)"
    fi
  else
    failed=$((failed + 1))
    echo "FAIL $name (exit $rc)"
    printf '%s\n' "$out" | sed 's/^/    /'
  fi
done

if [ "$ran" -eq 0 ]; then
  echo "FAIL no test matched prefix [$prefix]"
  exit 1
fi
bad=0
if [ -z "$prefix" ]; then
  sourced=''
  for f in "$here"/quarantine-*.sh; do
    [ -f "$f" ] || continue
    if [ -z "$sourced" ]; then
      # shellcheck source=plugins/harness/lib/portable.sh
      . "$here/../../plugins/harness/lib/portable.sh" || exit 1
      sourced=1
    fi
    check_quarantine "$f" || bad=$((bad + 1))
  done
fi
if [ "$deferred" -gt 0 ]; then echo "$deferred file(s) with deferred assertions"; fi
echo "ran $ran file(s), $failed failed"
[ "$failed" -eq 0 ] && [ "$bad" -eq 0 ]
