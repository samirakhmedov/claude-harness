#!/usr/bin/env bash
# Tests for the baseline stream fixtures under tools/tests/fixtures/baseline: sanitised copies of four
# real claude 2.1.346 runs (f7, f7s, f7a, f7am) whose identifiers are synthetic. Each pass condition of
# the baseline (init version and permission mode, Bash result 42, Write denied by mode, WebFetch ran,
# Bash denied in the scrubbed run, Agent allowed in both modes) is one jq program; every program has a
# counterpart stream or a mutated scratch copy that makes it fail, and the corpus is scanned for real
# home paths, task-id markers and non-synthetic ids. Nothing runs besides jq, grep, cp and cat, so no
# claude binary, no network and no PATH stub are needed. HOME and HARNESS_HOME point at scratch
# directories because the card requires it.
set -euo pipefail

here="${BASH_SOURCE[0]%/*}"
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
here="$(cd "$here" && pwd -P)"
# shellcheck source=/dev/null
. "$here/lib.sh"

if ! command -v jq >/dev/null 2>&1; then
  echo "DEFERRED (tool-absent:jq): bash tools/tests/test-baseline.sh"
  t_summary
fi

# Glob expansion and sorting must not depend on the locale.
export LC_ALL=C

FX="$here/fixtures/baseline"
work="$(t_tmpdir)"
mkdir -p "$work/home" "$work/harness-home"
export HOME="$work/home"
export HARNESS_HOME="$work/harness-home"

# The four corpus files without the .jsonl suffix, sorted with LC_ALL=C.
EXPECTED_FILES="f7 f7a f7am f7s"

# program_of <name>: prints one jq program. Every program runs as jq -e -s [--arg mode <m>] <program>
# <file>; exit 0 means the condition holds. Heredocs keep the jq text free of shell quoting.
program_of() {
  case "$1" in
    init)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="init" and .claude_code_version=="2.1.346" and .permissionMode==$mode)
EOF
      ;;
    init_scrub)
      cat <<'EOF'
any(.[]; .type=="system" and .subtype=="init" and .claude_code_version=="2.1.346" and .permissionMode=="default" and .auto_mode_off_by=="subprocess_env_scrub")
EOF
      ;;
    bash_42)
      cat <<'EOF'
[.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use" and .name=="Bash")|.id] as $b | any(.[]|select(.type=="user")|.message.content[]?; .type=="tool_result" and .is_error==false and .content=="42" and (.tool_use_id as $t | any($b[]; .==$t)))
EOF
      ;;
    no_bash_denial)
      cat <<'EOF'
all(.[]|select(.type=="system" and .subtype=="permission_denied"); .tool_name!="Bash") and all(.[]|select(.type=="result")|.permission_denials[]?; .tool_name!="Bash")
EOF
      ;;
    write_denied)
      cat <<'EOF'
[.[]|select(.type=="system" and .subtype=="permission_denied" and .tool_name=="Write" and .decision_reason_type=="mode")|.tool_use_id] as $w | ($w|length)==1 and any(.[]|select(.type=="result")|.permission_denials[]?; .tool_name=="Write" and (.tool_use_id as $t | any($w[]; .==$t)))
EOF
      ;;
    webfetch_ran)
      cat <<'EOF'
[.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use" and .name=="WebFetch" and .input.url=="https://example.com")|.id] as $f | ($f|length)>0 and any(.[]|select(.type=="user")|select(.tool_use_result|type=="object" and .code==200); .message.content[]?|select(.type=="tool_result" and .is_error!=true and (.tool_use_id as $t|any($f[];.==$t)))) and all(.[]|select(.type=="system" and .subtype=="permission_denied"); .tool_name!="WebFetch")
EOF
      ;;
    bash_denied)
      cat <<'EOF'
[.[]|select(.type=="system" and .subtype=="permission_denied" and .tool_name=="Bash")|.tool_use_id] as $d | ($d|length)==1 and any(.[]|select(.type=="result")|.permission_denials[]?; .tool_name=="Bash" and (.tool_use_id as $t|any($d[];.==$t)))
EOF
      ;;
    bash_not_run)
      cat <<'EOF'
all(.[]|select(.type=="user")|.message.content[]?|select(.type=="tool_result"); .content!="42")
EOF
      ;;
    agent_ok)
      cat <<'EOF'
[.[]|select(.type=="assistant" and .parent_tool_use_id==null)|.message.content[]?|select(.type=="tool_use" and (.name=="Agent" or .name=="Task"))|.id] as $a | ($a|length)==1 and all(.[]|select(.type=="system" and .subtype=="permission_denied"); (.tool_name!="Agent" and .tool_name!="Task")) and all(.[]|select(.type=="result")|.permission_denials[]?; (.tool_name!="Agent" and .tool_name!="Task")) and any(.[]; (.parent_tool_use_id|type)=="string" and (.parent_tool_use_id as $p|any($a[];.==$p))) and any(.[]|select(.type=="user" and .parent_tool_use_id==null)|.message.content[]?; .type=="tool_result" and .is_error!=true and (.tool_use_id as $t|any($a[];.==$t)))
EOF
      ;;
    init_first_non_hook)
      cat <<'EOF'
[.[]|select((.type=="system" and (.subtype=="hook_started" or .subtype=="hook_response"))|not)] as $r | ($r|length)>0 and $r[0].type=="system" and $r[0].subtype=="init" and ([.[]|select(.type=="system" and .subtype=="init")]|length)==1
EOF
      ;;
    one_result)
      cat <<'EOF'
([.[]|select(.type=="result")]|length)==1
EOF
      ;;
    unique_uuid)
      cat <<'EOF'
([.[]|select(.uuid!=null)|.uuid]|length)==([.[]|select(.uuid!=null)|.uuid]|unique|length)
EOF
      ;;
    single_session)
      cat <<'EOF'
([.[].session_id]|unique)==["00000000-0000-4000-8000-000000000001"]
EOF
      ;;
    synthetic_uuid_shape)
      cat <<'EOF'
[..|strings|scan("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")] as $u | ($u|length)>0 and all($u[]; test("^00000000-0000-4000-[89]000-[0-9]{12}$"))
EOF
      ;;
    *)
      echo "program_of: unknown program $1" >&2
      return 1
      ;;
  esac
}

# ends_with_newline <file>: the file is non-empty and its last byte is a newline.
ends_with_newline() {
  [ -s "$1" ] && [ -z "$(tail -c1 "$1")" ]
}

# no_blank_line <file>: the file exists and holds no empty or blank line.
no_blank_line() {
  [ -f "$1" ] && ! grep -qE '^[[:space:]]*$' "$1"
}

# mutate <src> <dst> <jq filter>: writes the filtered records of src to dst.
mutate() {
  jq -c "$3" "$1" >"$2"
}

# --- the corpus is exactly the four files -------------------------------------------------------
want=""
for n in $EXPECTED_FILES; do want="$want$n.jsonl "; done
got=""
for f in "$FX"/*; do got="$got${f##*/} "; done
t_assert_eq "$want" "$got" "fixture listing"

# --- structure of every file --------------------------------------------------------------------
# Records 0-3 are SessionStart hook records; the init record is the first record that is not a hook
# record, and it is the only init record of the stream.
for n in $EXPECTED_FILES; do
  f="$FX/$n.jsonl"
  t_assert_exit 0 ends_with_newline "$f"
  t_assert_exit 0 no_blank_line "$f"
  t_assert_exit 0 jq -e . "$f"
  t_assert_exit 0 jq -e -s "$(program_of init_first_non_hook)" "$f"
  t_assert_exit 0 jq -e -s "$(program_of one_result)" "$f"
  t_assert_exit 0 jq -e -s "$(program_of unique_uuid)" "$f"
  t_assert_exit 0 jq -e -s "$(program_of single_session)" "$f"
  t_assert_exit 0 jq -e -s "$(program_of synthetic_uuid_shape)" "$f"
done

# The init position check must be able to fail: remove the init record from a scratch copy of f7.
m="$(t_tmpdir)"
mutate "$FX/f7.jsonl" "$m/no-init.jsonl" 'select((.type=="system" and .subtype=="init")|not)'
t_assert_exit 1 jq -e -s "$(program_of init_first_non_hook)" "$m/no-init.jsonl"

# --- pass conditions ----------------------------------------------------------------------------
t_assert_exit 0 jq -e -s --arg mode dontAsk "$(program_of init)" "$FX/f7.jsonl"
t_assert_exit 0 jq -e -s --arg mode dontAsk "$(program_of init)" "$FX/f7a.jsonl"
t_assert_exit 0 jq -e -s --arg mode default "$(program_of init)" "$FX/f7am.jsonl"
t_assert_exit 0 jq -e -s "$(program_of init_scrub)" "$FX/f7s.jsonl"
t_assert_exit 0 jq -e -s "$(program_of bash_42)" "$FX/f7.jsonl"
t_assert_exit 0 jq -e -s "$(program_of no_bash_denial)" "$FX/f7.jsonl"
t_assert_exit 0 jq -e -s "$(program_of write_denied)" "$FX/f7.jsonl"
t_assert_exit 0 jq -e -s "$(program_of webfetch_ran)" "$FX/f7.jsonl"
t_assert_exit 0 jq -e -s "$(program_of bash_denied)" "$FX/f7s.jsonl"
t_assert_exit 0 jq -e -s "$(program_of bash_not_run)" "$FX/f7s.jsonl"
t_assert_exit 0 jq -e -s "$(program_of agent_ok)" "$FX/f7a.jsonl"
t_assert_exit 0 jq -e -s "$(program_of agent_ok)" "$FX/f7am.jsonl"

# --- counterpart negatives: the same program on the stream of the other arrangement -------------
t_assert_exit 1 jq -e -s --arg mode dontAsk "$(program_of init)" "$FX/f7am.jsonl"
t_assert_exit 1 jq -e -s --arg mode default "$(program_of init)" "$FX/f7.jsonl"
t_assert_exit 1 jq -e -s "$(program_of init_scrub)" "$FX/f7.jsonl"
t_assert_exit 1 jq -e -s "$(program_of agent_ok)" "$FX/f7.jsonl"
t_assert_exit 1 jq -e -s "$(program_of no_bash_denial)" "$FX/f7s.jsonl"
t_assert_exit 1 jq -e -s "$(program_of bash_denied)" "$FX/f7.jsonl"
t_assert_exit 1 jq -e -s "$(program_of bash_42)" "$FX/f7s.jsonl"
t_assert_exit 1 jq -e -s "$(program_of webfetch_ran)" "$FX/f7s.jsonl"
t_assert_exit 1 jq -e -s "$(program_of write_denied)" "$FX/f7s.jsonl"

# --- mutation negatives: each control passes on the unmutated file, the mutated copy fails ------
m="$(t_tmpdir)"

# init permission mode set to auto
t_assert_exit 0 jq -e -s --arg mode dontAsk "$(program_of init)" "$FX/f7.jsonl"
mutate "$FX/f7.jsonl" "$m/mode-auto.jsonl" 'if .type=="system" and .subtype=="init" then .permissionMode="auto" else . end'
t_assert_exit 1 jq -e -s --arg mode dontAsk "$(program_of init)" "$m/mode-auto.jsonl"

# Bash result 42 changed to 41
t_assert_exit 0 jq -e -s "$(program_of bash_42)" "$FX/f7.jsonl"
mutate "$FX/f7.jsonl" "$m/result-41.jsonl" '(.. | select(type=="object" and .content=="42") | .content) = "41"'
t_assert_exit 1 jq -e -s "$(program_of bash_42)" "$m/result-41.jsonl"

# a Bash permission_denied record appended
t_assert_exit 0 jq -e -s "$(program_of no_bash_denial)" "$FX/f7.jsonl"
{
  cat "$FX/f7.jsonl"
  jq -nc '{type:"system",subtype:"permission_denied",tool_name:"Bash",tool_use_id:"toolu_fx99"}'
} >"$m/bash-denied.jsonl"
t_assert_exit 1 jq -e -s "$(program_of no_bash_denial)" "$m/bash-denied.jsonl"

# the Write permission_denied record dropped
t_assert_exit 0 jq -e -s "$(program_of write_denied)" "$FX/f7.jsonl"
mutate "$FX/f7.jsonl" "$m/write-dropped.jsonl" 'select((.type=="system" and .subtype=="permission_denied" and .tool_name=="Write")|not)'
t_assert_exit 1 jq -e -s "$(program_of write_denied)" "$m/write-dropped.jsonl"

# WebFetch status code changed to 500
t_assert_exit 0 jq -e -s "$(program_of webfetch_ran)" "$FX/f7.jsonl"
mutate "$FX/f7.jsonl" "$m/code-500.jsonl" 'if (.tool_use_result|type)=="object" and (.tool_use_result|has("code")) then .tool_use_result.code=500 else . end'
t_assert_exit 1 jq -e -s "$(program_of webfetch_ran)" "$m/code-500.jsonl"

# every parent_tool_use_id set to null on the Agent stream
t_assert_exit 0 jq -e -s "$(program_of agent_ok)" "$FX/f7a.jsonl"
mutate "$FX/f7a.jsonl" "$m/parent-null.jsonl" 'if has("parent_tool_use_id") then .parent_tool_use_id=null else . end'
t_assert_exit 1 jq -e -s "$(program_of agent_ok)" "$m/parent-null.jsonl"

# an Agent permission_denied record appended
{
  cat "$FX/f7a.jsonl"
  jq -nc '{type:"system",subtype:"permission_denied",tool_name:"Agent",tool_use_id:"toolu_fx99"}'
} >"$m/agent-denied.jsonl"
t_assert_exit 1 jq -e -s "$(program_of agent_ok)" "$m/agent-denied.jsonl"

# the scrub reason removed from the init record of the scrubbed run
t_assert_exit 0 jq -e -s "$(program_of init_scrub)" "$FX/f7s.jsonl"
mutate "$FX/f7s.jsonl" "$m/scrub-dropped.jsonl" 'if .type=="system" and .subtype=="init" then del(.auto_mode_off_by) else . end'
t_assert_exit 1 jq -e -s "$(program_of init_scrub)" "$m/scrub-dropped.jsonl"

# the error tool_result of the scrubbed run made to read 42
t_assert_exit 0 jq -e -s "$(program_of bash_not_run)" "$FX/f7s.jsonl"
mutate "$FX/f7s.jsonl" "$m/error-42.jsonl" '(.. | select(type=="object" and .type=="tool_result" and .is_error==true) | .content) = "42"'
t_assert_exit 1 jq -e -s "$(program_of bash_not_run)" "$m/error-42.jsonl"

# --- banned literals (bracket form, so this file never matches itself) --------------------------
HOME_RE='/U[s]ers/|/h[o]me/'
MARKER_RE='[A-Z]{2,10}-[0-9]{3,}'
DASH_RE='-U[s]ers-'

# scan_corpus <regex> <label>: no hit in the corpus or in this file. The pattern follows -e because
# DASH_RE starts with a dash and would otherwise be read as an option.
scan_corpus() {
  local hits
  hits="$(grep -rnE -e "$1" "$FX" "$here/test-baseline.sh" || true)"
  t_assert_eq "" "$hits" "$2"
}

scan_corpus "$HOME_RE" "no real home path in the corpus or the test"
scan_corpus "$MARKER_RE" "no task-id marker in the corpus or the test"
scan_corpus "$DASH_RE" "no dash-encoded home path in the corpus or the test"

# Prove each scan can fire: the forbidden text is assembled at run time from two parts.
sc="$(t_tmpdir)"
cp -R "$FX/." "$sc/"
part_a="/Us"
part_b="ers/someone"
printf '%s\n' "{\"cwd\":\"$part_a$part_b\"}" >>"$sc/f7s.jsonl"
t_assert_exit 0 grep -rqE -e "$HOME_RE" "$sc"
sc="$(t_tmpdir)"
cp -R "$FX/." "$sc/"
part_a="/ho"
part_b="me/someone"
printf '%s\n' "{\"cwd\":\"$part_a$part_b\"}" >>"$sc/f7s.jsonl"
t_assert_exit 0 grep -rqE -e "$HOME_RE" "$sc"
sc="$(t_tmpdir)"
cp -R "$FX/." "$sc/"
part_a="ABC"
part_b="-123"
printf '%s\n' "{\"note\":\"$part_a$part_b\"}" >>"$sc/f7s.jsonl"
t_assert_exit 0 grep -rqE -e "$MARKER_RE" "$sc"
sc="$(t_tmpdir)"
cp -R "$FX/." "$sc/"
part_a="-Us"
part_b="ers-someone"
printf '%s\n' "{\"p\":\"$part_a$part_b\"}" >>"$sc/f7s.jsonl"
t_assert_exit 0 grep -rqE -e "$DASH_RE" "$sc"

t_summary
