#!/usr/bin/env bash
# Tests for the shared synthetic stream-json corpus under tools/tests/fixtures/streams: every shape of
# the card goal is present (one jq -e select per shape), the computed owner files of each shape equal the
# declared ones, each shape disappears when its owner files are removed from a scratch copy, and the
# corpus rejects real home paths, task-id markers, non-synthetic ids and malformed lines. Nothing runs
# besides jq, grep, cp and wc, so no PATH stub is needed. HOME and HARNESS_HOME point at scratch
# directories because the card requires it.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"

# Glob expansion and sorting must not depend on the locale.
export LC_ALL=C

FX="$here/fixtures/streams"
work="$(t_tmpdir)"
mkdir -p "$work/home" "$work/harness-home"
export HOME="$work/home"
export HARNESS_HOME="$work/harness-home"

# The eight corpus files without the .jsonl suffix, sorted with LC_ALL=C.
EXPECTED_FILES="denied-classifier-unchecked denied-rule-and-hook-path parallel-tools-repeated-id resume-launch-1 resume-launch-2 subagent-web web-fetch web-search"

# Structure names (must pass for every file) and shape names (catalog order).
STRUCTURES="first_record_is_init one_result_record parent_key_present synthetic_ids unique_uuid assistant_message_shape tool_results_have_earlier_tool_use"
SHAPES="init_fields init_mode_default init_mode_dont_ask init_mode_auto assistant_usage repeated_message_id result_cost cost_matches_model_usage cost_binary_noise single_launch_result_keys permission_denied_rule permission_denied_classifier hook_path_denial_result_only denial_in_both_places denial_entry_keys auto_mode_unchecked_no_verdict auto_mode_unchecked_no_check_in_session permission_denied_with_agent_id web_search_tool_use tool_search_precedes_web_search web_search_structured_urls web_search_links_text web_fetch_success web_fetch_error web_fetch_error_status_code agent_tool_use_and_children subagent_links_only_url subagent_result_forwarded subagent_result_not_forwarded result_model_usage_with_subagent_model resume_first_launch resumed_launch_includes_earlier_spend"

# program_of <name>: prints the jq program of one structure or shape. Every program runs as
# jq -e -s <program> <file>; exit 0 means present. Heredocs keep the jq text free of shell quoting.
program_of() {
  case "$1" in
    first_record_is_init)
      cat <<'EOF'
.[0].type=="system" and .[0].subtype=="init"
EOF
      ;;
    one_result_record)
      cat <<'EOF'
([.[]|select(.type=="result")]|length)==1
EOF
      ;;
    parent_key_present)
      cat <<'EOF'
all(.[]|select(.type=="assistant" or .type=="user"); has("parent_tool_use_id"))
EOF
      ;;
    synthetic_ids)
      cat <<'EOF'
all(.[]; (.session_id|type)=="string" and (.session_id|test("^00000000-0000-4000-8000-[0-9a-f]{12}$")) and (.uuid|type)=="string" and (.uuid|test("^00000000-0000-4000-9000-[0-9a-f]{12}$")))
EOF
      ;;
    unique_uuid)
      cat <<'EOF'
([.[].uuid]|length)==([.[].uuid]|unique|length)
EOF
      ;;
    assistant_message_shape)
      cat <<'EOF'
all(.[]|select(.type=="assistant"); .message.type=="message" and .message.role=="assistant" and (.message.content|type)=="array")
EOF
      ;;
    tool_results_have_earlier_tool_use)
      cat <<'EOF'
. as $r | all(range(0; length); . as $i | $r[$i] | if .type=="user" then all(.message.content[]? | select(.type=="tool_result") | .tool_use_id; . as $t | any($r[0:$i][]; .type=="assistant" and any(.message.content[]?; .type=="tool_use" and .id==$t))) else true end)
EOF
      ;;
    init_fields)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="init" and .claude_code_version=="2.1.337" and (.permissionMode|type)=="string")
EOF
      ;;
    init_mode_default)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="init" and .permissionMode=="default")
EOF
      ;;
    init_mode_dont_ask)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="init" and .permissionMode=="dontAsk")
EOF
      ;;
    init_mode_auto)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="init" and .permissionMode=="auto")
EOF
      ;;
    assistant_usage)
      cat <<'EOF'
[.[]|select(.type=="assistant")] as $a | ($a|length) > 0 and all($a[]; (.message.id|type)=="string" and (.message.usage|has("input_tokens") and has("cache_creation_input_tokens") and has("cache_read_input_tokens") and has("output_tokens")))
EOF
      ;;
    repeated_message_id)
      cat <<'EOF'
[.[]|select(.type=="assistant")] | group_by(.message.id) | any(.[]; length >= 2 and ([.[].message.usage]|unique|length) == 1 and ([.[].message.content[0].id]|unique|length) == length)
EOF
      ;;
    result_cost)
      cat <<'EOF'
any(.[]; .type=="result" and (.total_cost_usd|type)=="number" and (.modelUsage|type)=="object" and (.modelUsage|length) > 0 and all(.modelUsage[]; has("inputTokens") and has("outputTokens") and has("cacheReadInputTokens") and has("cacheCreationInputTokens") and has("webSearchRequests") and has("costUSD")) and (.permission_denials|type)=="array")
EOF
      ;;
    cost_matches_model_usage)
      cat <<'EOF'
def abs: if . < 0 then -. else . end; any(.[]; .type=="result") and all(.[]|select(.type=="result"); ((([.modelUsage[].costUSD]|add) - .total_cost_usd)|abs) < 1e-9)
EOF
      ;;
    cost_binary_noise)
      cat <<'EOF'
any(.[]; .type=="result" and (.total_cost_usd|tostring|test("^0\\.[0-9]{12,}$")))
EOF
      ;;
    single_launch_result_keys)
      cat <<'EOF'
any(.[]; .type=="result" and has("result_index") and has("model_usage_since_last_result") and .model_usage_since_last_result == .modelUsage)
EOF
      ;;
    permission_denied_rule)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="permission_denied" and .decision_reason_type=="rule")
EOF
      ;;
    permission_denied_classifier)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="permission_denied" and .decision_reason_type=="classifier" and .decision_reason=="Classifier unavailable")
EOF
      ;;
    hook_path_denial_result_only)
      cat <<'EOF'
[.[]|select(.type=="system" and .subtype=="permission_denied")|.tool_use_id] as $seen | any(.[]|select(.type=="result")|.permission_denials[]?; .tool_use_id as $i | all($seen[]; . != $i))
EOF
      ;;
    denial_in_both_places)
      cat <<'EOF'
[.[]|select(.type=="system" and .subtype=="permission_denied")|.tool_use_id] as $seen | any(.[]|select(.type=="result")|.permission_denials[]?; .tool_use_id as $i | any($seen[]; . == $i))
EOF
      ;;
    denial_entry_keys)
      cat <<'EOF'
any(.[]|select(.type=="result")|.permission_denials[]?; has("tool_name") and has("tool_use_id") and has("tool_input"))
EOF
      ;;
    auto_mode_unchecked_no_verdict)
      cat <<'EOF'
any(.[]; .type=="result" and .is_error==true and (.errors|type)=="array" and any(.permission_denials[]?; .auto_mode_unchecked=="no_verdict"))
EOF
      ;;
    auto_mode_unchecked_no_check_in_session)
      cat <<'EOF'
any(.[]; .type=="result" and any(.permission_denials[]?; .auto_mode_unchecked=="no_check_in_session"))
EOF
      ;;
    permission_denied_with_agent_id)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="permission_denied" and (.agent_id|type)=="string")
EOF
      ;;
    web_search_tool_use)
      cat <<'EOF'
any(.[]; .type=="assistant" and .parent_tool_use_id==null and any(.message.content[]?; .type=="tool_use" and .name=="WebSearch" and (.input.query|type)=="string"))
EOF
      ;;
    tool_search_precedes_web_search)
      cat <<'EOF'
[.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use")|.name] as $n | ($n|index("ToolSearch")) as $a | ($n|index("WebSearch")) as $b | $a != null and $b != null and $a < $b
EOF
      ;;
    web_search_structured_urls)
      cat <<'EOF'
any(.[]; .type=="user" and .parent_tool_use_id==null and (.tool_use_result|type)=="object" and (.tool_use_result|has("query") and has("durationSeconds")) and any(.tool_use_result.results[]?.content[]?; (.url|type)=="string" and (.title|type)=="string"))
EOF
      ;;
    web_search_links_text)
      cat <<'EOF'
def links: [.message.content[0].content | split("\n")[] | select(startswith("Links: ")) | ltrimstr("Links: ") | fromjson | .[].url] | sort;
def structured: [.tool_use_result.results[].content[].url] | sort;
any(.[]; .type=="user" and .parent_tool_use_id==null and (.tool_use_result|type)=="object" and (.message.content[0].content|type)=="string" and (.message.content[0].content|startswith("Web search results for query:")) and (links|length) > 0 and links == structured)
EOF
      ;;
    web_fetch_success)
      cat <<'EOF'
[.[]|select(.type=="assistant" and .parent_tool_use_id==null)|.message.content[]?|select(.type=="tool_use" and .name=="WebFetch" and (.input.url|type)=="string" and (.input.prompt|type)=="string")|.id] as $f
| any(.[]; .type=="user" and .parent_tool_use_id==null and (.tool_use_result|type)=="object" and (.tool_use_result|has("url") and has("code") and has("bytes") and has("codeText") and has("result") and has("durationMs")) and .tool_use_result.code==200 and any(.message.content[]?; .type=="tool_result" and (.tool_use_id as $t | any($f[]; . == $t))))
EOF
      ;;
    web_fetch_error)
      cat <<'EOF'
[.[]|select(.type=="assistant" and .parent_tool_use_id==null)|.message.content[]?|select(.type=="tool_use" and .name=="WebFetch")|.id] as $f
| any(.[]; .type=="user" and .parent_tool_use_id==null and (.tool_use_result|type)=="string" and (.tool_use_result|startswith("Error:")) and any(.message.content[]?; .type=="tool_result" and .is_error==true and (.tool_use_id as $t | any($f[]; . == $t))))
EOF
      ;;
    web_fetch_error_status_code)
      cat <<'EOF'
[.[]|select(.type=="assistant" and .parent_tool_use_id==null)|.message.content[]?|select(.type=="tool_use" and .name=="WebFetch")|.id] as $f
| any(.[]; .type=="user" and .parent_tool_use_id==null and (.tool_use_result|type)=="string" and (.tool_use_result|startswith("Error:")) and (.tool_use_result|test("status code [0-9]{3}")) and any(.message.content[]?; .type=="tool_result" and .is_error==true and (.tool_use_id as $t | any($f[]; . == $t))))
EOF
      ;;
    agent_tool_use_and_children)
      cat <<'EOF'
[.[]|select(.type=="assistant" and .parent_tool_use_id==null)|.message.content[]?|select(.type=="tool_use" and .name=="Agent")|.id] as $ids
| ($ids|length) > 0
and any(.[]; .type=="assistant" and (.parent_tool_use_id as $p | any($ids[]; . == $p)))
and any(.[]; .type=="user" and (.parent_tool_use_id as $p | any($ids[]; . == $p)))
EOF
      ;;
    subagent_links_only_url)
      cat <<'EOF'
def linkurls: [.message.content[]? | select(.type=="tool_result") | .content | select(type=="string") | split("\n")[] | select(startswith("Links: ")) | ltrimstr("Links: ") | fromjson | .[].url];
([.[]|select(.type=="user" and .parent_tool_use_id!=null)|linkurls[]]) as $L
| ([.[]|select(.type=="user")|.tool_use_result|select(type=="object")|.results[]?.content[]?.url]) as $S
| ([.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use" and .name=="WebFetch")|.input.url]) as $F
| any($L[]; . as $u | all(($S + $F)[]; . != $u))
EOF
      ;;
    subagent_result_forwarded)
      cat <<'EOF'
any(.[]; .type=="user" and .parent_tool_use_id!=null and (.tool_use_result|type)=="object")
EOF
      ;;
    subagent_result_not_forwarded)
      cat <<'EOF'
any(.[]; .type=="user" and .parent_tool_use_id!=null and (has("tool_use_result")|not))
EOF
      ;;
    result_model_usage_with_subagent_model)
      cat <<'EOF'
any(.[]; .type=="result" and (.modelUsage|keys|length) >= 2 and .usage.output_tokens < ([.modelUsage[].outputTokens]|add))
EOF
      ;;
    resume_first_launch)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="init" and .session_id=="00000000-0000-4000-8000-000000000007") and any(.[]; .type=="result" and .total_cost_usd==0.0125)
EOF
      ;;
    resumed_launch_includes_earlier_spend)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="init" and .session_id=="00000000-0000-4000-8000-000000000007") and any(.[]; .type=="result" and .total_cost_usd==0.02 and (has("model_usage_since_last_result")|not))
EOF
      ;;
    *) return 1 ;;
  esac
}

# declared_owners <name>: the declared owner files of a shape (ALL stands for every expected file).
declared_owners() {
  case "$1" in
    first_record_is_init) printf '%s\n' "ALL" ;;
    one_result_record) printf '%s\n' "ALL" ;;
    parent_key_present) printf '%s\n' "ALL" ;;
    synthetic_ids) printf '%s\n' "ALL" ;;
    unique_uuid) printf '%s\n' "ALL" ;;
    assistant_message_shape) printf '%s\n' "ALL" ;;
    tool_results_have_earlier_tool_use) printf '%s\n' "ALL" ;;
    init_fields) printf '%s\n' "ALL" ;;
    init_mode_default) printf '%s\n' "parallel-tools-repeated-id" ;;
    init_mode_dont_ask) printf '%s\n' "denied-rule-and-hook-path resume-launch-1 resume-launch-2 subagent-web web-fetch web-search" ;;
    init_mode_auto) printf '%s\n' "denied-classifier-unchecked" ;;
    assistant_usage) printf '%s\n' "ALL" ;;
    repeated_message_id) printf '%s\n' "parallel-tools-repeated-id" ;;
    result_cost) printf '%s\n' "ALL" ;;
    cost_matches_model_usage) printf '%s\n' "ALL" ;;
    cost_binary_noise) printf '%s\n' "parallel-tools-repeated-id" ;;
    single_launch_result_keys) printf '%s\n' "denied-classifier-unchecked denied-rule-and-hook-path parallel-tools-repeated-id resume-launch-1 subagent-web web-fetch web-search" ;;
    permission_denied_rule) printf '%s\n' "denied-rule-and-hook-path" ;;
    permission_denied_classifier) printf '%s\n' "denied-classifier-unchecked" ;;
    hook_path_denial_result_only) printf '%s\n' "denied-rule-and-hook-path" ;;
    denial_in_both_places) printf '%s\n' "denied-classifier-unchecked denied-rule-and-hook-path subagent-web" ;;
    denial_entry_keys) printf '%s\n' "denied-classifier-unchecked denied-rule-and-hook-path subagent-web" ;;
    auto_mode_unchecked_no_verdict) printf '%s\n' "denied-classifier-unchecked" ;;
    auto_mode_unchecked_no_check_in_session) printf '%s\n' "denied-classifier-unchecked" ;;
    permission_denied_with_agent_id) printf '%s\n' "subagent-web" ;;
    web_search_tool_use) printf '%s\n' "web-search" ;;
    tool_search_precedes_web_search) printf '%s\n' "web-search" ;;
    web_search_structured_urls) printf '%s\n' "web-search" ;;
    web_search_links_text) printf '%s\n' "web-search" ;;
    web_fetch_success) printf '%s\n' "resume-launch-1 web-fetch" ;;
    web_fetch_error) printf '%s\n' "web-fetch" ;;
    web_fetch_error_status_code) printf '%s\n' "web-fetch" ;;
    agent_tool_use_and_children) printf '%s\n' "subagent-web" ;;
    subagent_links_only_url) printf '%s\n' "subagent-web" ;;
    subagent_result_forwarded) printf '%s\n' "subagent-web" ;;
    subagent_result_not_forwarded) printf '%s\n' "subagent-web" ;;
    result_model_usage_with_subagent_model) printf '%s\n' "subagent-web" ;;
    resume_first_launch) printf '%s\n' "resume-launch-1" ;;
    resumed_launch_includes_earlier_spend) printf '%s\n' "resume-launch-2" ;;
    *) return 1 ;;
  esac
}

# owners_expected <name>: prints the expected files that belong to the declared owner list, in sorted
# order, as one string with single spaces and no trailing separator.
owners_expected() {
  local d f out=""
  d="$(declared_owners "$1")" || return 1
  for f in $EXPECTED_FILES; do
    if [ "$d" = "ALL" ]; then
      out="$out $f"
    else
      case " $d " in
        *" $f "*) out="$out $f" ;;
      esac
    fi
  done
  printf '%s\n' "${out# }"
  return 0
}

# corpus_names <dir>: prints the sorted basenames (without .jsonl) of <dir>/*.jsonl in the same format.
corpus_names() {
  local f b out=""
  for f in "$1"/*.jsonl; do
    [ -f "$f" ] || continue
    b="${f##*/}"
    out="$out ${b%.jsonl}"
  done
  printf '%s\n' "${out# }"
  return 0
}

# has_shape <dir> <name>: 0 when the program passes for some file of <dir>, 1 when it passes for none,
# 2 when a jq run failed with an error (exit above 1) and no file passed, so an error never looks like
# an absent shape.
has_shape() {
  local dir="$1" prog n rc err=0
  prog="$(program_of "$2")" || return 2
  for n in $(corpus_names "$dir"); do
    rc=0
    jq -e -s "$prog" "$dir/$n.jsonl" >/dev/null 2>&1 || rc=$?
    if [ "$rc" = 0 ]; then return 0; fi
    if [ "$rc" -gt 1 ]; then err=1; fi
  done
  if [ "$err" = 1 ]; then return 2; fi
  return 1
}

# owners_of <dir> <name>: prints the sorted files of <dir> where the program passes, one string.
owners_of() {
  local dir="$1" prog n rc out=""
  prog="$(program_of "$2")" || return 1
  for n in $(corpus_names "$dir"); do
    rc=0
    jq -e -s "$prog" "$dir/$n.jsonl" >/dev/null 2>&1 || rc=$?
    if [ "$rc" = 0 ]; then out="$out $n"; fi
  done
  printf '%s\n' "${out# }"
  return 0
}

# lines_valid <dir>: 1 when no *.jsonl exists or when any line is not valid JSON (the card loop).
lines_valid() {
  local f l found=0
  for f in "$1"/*.jsonl; do
    [ -f "$f" ] || continue
    found=1
    while IFS= read -r l; do
      printf '%s\n' "$l" | jq -e . >/dev/null 2>&1 || return 1
    done <"$f"
  done
  if [ "$found" = 0 ]; then return 1; fi
  return 0
}

# file_needed <name>: 0 when removing that one file makes some shape absent (has_shape exits exactly 1),
# 1 when every shape still passes. A jq error (exit 2) never counts as a missing shape.
file_needed() {
  local d s rc
  d="$(t_tmpdir)"
  cp -R "$FX/." "$d/" || return 1
  rm -f "$d/$1.jsonl"
  for s in $SHAPES; do
    rc=0
    has_shape "$d" "$s" || rc=$?
    if [ "$rc" = 1 ]; then return 0; fi
  done
  return 1
}

# cost_delta_program: prints the jq program comparing the two resume results (needs --slurpfile a and b).
cost_delta_program() {
  cat <<'EOF'
([$a[]|select(.type=="result")|.total_cost_usd][0]) as $x | ([$b[]|select(.type=="result")|.total_cost_usd][0]) as $y | ((($y - $x) - 0.0075) | if . < 0 then -. else . end) < 1e-9
EOF
}

# --- corpus-wide checks -------------------------------------------------------------------------
t_assert_eq "$EXPECTED_FILES" "$(corpus_names "$FX")" "corpus holds exactly the expected files"

for n in $EXPECTED_FILES; do
  f="$FX/$n.jsonl"
  lc=$(($(wc -l <"$f")))
  gc=$(($(grep -c '' "$f" || true)))
  blank=$(($(grep -c '^[[:space:]]*$' "$f" || true)))
  t_assert_exit 0 test "$lc" -le 40
  t_assert_eq "$gc" "$lc" "$n ends with a newline"
  t_assert_eq "0" "$blank" "$n has no blank line"
done

# --- line validity ------------------------------------------------------------------------------
t_assert_exit 0 lines_valid "$FX"
sc="$(t_tmpdir)"
cp -R "$FX/." "$sc/"
printf '%s\n' '{"broken":' >>"$sc/web-search.jsonl"
t_assert_exit 1 lines_valid "$sc"
empty="$(t_tmpdir)"
t_assert_exit 1 lines_valid "$empty"

# --- structure checks ---------------------------------------------------------------------------
for n in $EXPECTED_FILES; do
  for s in $STRUCTURES; do
    prog="$(program_of "$s")"
    t_assert_exit 0 jq -e -s "$prog" "$FX/$n.jsonl"
  done
done

# A scratch file that breaks every structure: two identical user records with an unresolved
# tool_result, a non-synthetic session id, a duplicate uuid, no parent key, and a malformed assistant.
bad="$(t_tmpdir)/bad.jsonl"
dup='{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_missing","content":"x"}]},"session_id":"real","uuid":"dup"}'
printf '%s\n' "$dup" "$dup" '{"type":"assistant","message":{"type":"x"}}' >"$bad"
for s in $STRUCTURES; do
  prog="$(program_of "$s")"
  t_assert_exit 1 jq -e -s "$prog" "$bad"
done

# --- shape checks -------------------------------------------------------------------------------
for s in $SHAPES; do
  t_assert_exit 0 has_shape "$FX" "$s"
  t_assert_eq "$(owners_expected "$s")" "$(owners_of "$FX" "$s")" "owner files of $s"
  sc="$(t_tmpdir)"
  cp -R "$FX/." "$sc/"
  for o in $(owners_expected "$s"); do
    rm -f "$sc/$o.jsonl"
  done
  t_assert_exit 1 has_shape "$sc" "$s"
  t_assert_exit 1 has_shape "$empty" "$s"
done

# --- no file is decorative ----------------------------------------------------------------------
for n in $EXPECTED_FILES; do
  t_assert_exit 0 file_needed "$n"
done

# --- cross-file facts ---------------------------------------------------------------------------
init_sid='select(.type=="system" and .subtype=="init")|.session_id'
sid1="$(jq -r "$init_sid" "$FX/resume-launch-1.jsonl")"
sid2="$(jq -r "$init_sid" "$FX/resume-launch-2.jsonl")"
t_assert_eq "$sid1" "$sid2" "both resume launches carry the same session id"
# Decimal money is compared as floats here; exact decimal sums belong to a later cost card.
cost_delta="$(cost_delta_program)"
t_assert_exit 0 jq -e -n --slurpfile a "$FX/resume-launch-1.jsonl" --slurpfile b "$FX/resume-launch-2.jsonl" "$cost_delta"

# --- banned literals (bracket form, so this file never matches itself) --------------------------
HOME_RE='/U[s]ers/|/h[o]me/'
MARKER_RE='[A-Z]{2,10}-[0-9]{3,}'
hits="$(grep -rnE "$HOME_RE" "$FX" "$here/test-stream-fixtures.sh" || true)"
t_assert_eq "" "$hits" "no real home path in the corpus or the test"
hits="$(grep -rnE "$MARKER_RE" "$FX" "$here/test-stream-fixtures.sh" || true)"
t_assert_eq "" "$hits" "no task-id marker in the corpus or the test"

# Prove each scan can fire: the forbidden text is assembled at run time from two parts.
sc="$(t_tmpdir)"
cp -R "$FX/." "$sc/"
part_a="/Us"
part_b="ers/someone"
printf '%s\n' "{\"cwd\":\"$part_a$part_b\"}" >>"$sc/web-search.jsonl"
t_assert_exit 0 grep -rqE "$HOME_RE" "$sc"
sc="$(t_tmpdir)"
cp -R "$FX/." "$sc/"
part_a="/ho"
part_b="me/someone"
printf '%s\n' "{\"cwd\":\"$part_a$part_b\"}" >>"$sc/web-search.jsonl"
t_assert_exit 0 grep -rqE "$HOME_RE" "$sc"
sc="$(t_tmpdir)"
cp -R "$FX/." "$sc/"
part_a="ABC"
part_b="-123"
printf '%s\n' "{\"note\":\"$part_a$part_b\"}" >>"$sc/web-search.jsonl"
t_assert_exit 0 grep -rqE "$MARKER_RE" "$sc"

t_summary
