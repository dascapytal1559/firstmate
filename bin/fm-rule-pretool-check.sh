#!/usr/bin/env bash
# fm-rule-pretool-check.sh - PreToolUse check for rules a session must not
# skip: the skill gate, the rule-file gate and three command habits.
#
# Skill gate (main session). Rules that apply only at one step live in a skill,
# and AGENTS.md keeps the line saying when to load it. A session that forgets
# that line would run the step without the rules, so a command that runs one of
# these steps is refused once per session until its skill has been loaded:
#   fm-brief.sh, fm-spawn.sh, fm-promote.sh, fm-scout.sh   task-dispatch
#   fm-spawn.sh --secondmate                               secondmate-provisioning
#   fm-merge-local.sh, fm-pr-merge.sh, fm-teardown.sh,
#   fm-pr-check.sh, fm-review-check.sh                     ship-landing
# The refusal itself is recorded too, so a deliberate retry passes: the gate is
# a reminder, never a deadlock. A -h or --help run is never gated.
#
# Rule-file gate (main session and task workers). A change to a rule file goes
# through the home's rules runbook, the captain-rules skill, so an Edit, Write,
# MultiEdit or NotebookEdit of a rule file, or a shell command that writes one
# (see the writes fact in bin/fm-rule-command-policy.mjs; a glob there counts
# when it matches an existing rule file), is refused every time until that
# skill has been loaded in the session. A command that both
# loads the skill and writes a rule file is refused: the skill was not read when
# the write was composed. The gate acts only when the home (FM_HOME) has
# .agents/skills/captain-rules/SKILL.md, so a copy without the runbook is never
# stuck. The rule files are one list, printed by --rule-files: this script's
# tracked default (preferences/*.md, FirstMate's tracked rule files, resolved
# against both the code root and the home) plus the home's private
# config/rule-files, one path or glob per line, relative to the home unless it
# starts with / or ~/, with # comments; a line starting with ! removes the files
# it matches (as in .gitignore: an upstream skill that shares the captain-
# prefix of the home's own skills). Paths are compared physically, so a
# .claude/skills symlink to .agents/skills is the same file. The home's
# post-change check reads the same list.
#
# A skill counts as loaded when the Skill tool loads it, when the Read tool
# opens its SKILL.md, or when a shell file reader prints that SKILL.md (how a
# harness without a skill tool loads one); an in-place edit of a SKILL.md is a
# write, never a load. Marks are kept per session id under <state>/.skill-gate/
# and cleared by --reset, which session start runs on every start and compact
# re-emit, because a compacted session no longer holds the skill text it loaded
# before. Nothing resets a worker's marks on compaction (Claude keeps the
# session id), so the rule-file gate's pass also expires: a captain-rules mark
# older than RULE_MARK_TTL_MINUTES (60) counts as not loaded, in every session,
# and loading the skill again renews it.
#
# After the command (main session and task workers, wherever the rule-file
# gate acts). The shell parser cannot see every write (xargs, find -exec, git
# checkout, rsync and the like), so --post, registered as a PostToolUse hook
# on shell commands, catches what it missed: before a shell command runs while
# captain-rules is not loaded (or its load has expired), the check records each
# rule file's inode, size and modification time under the session's marks,
# keyed by the tool call id; after the command, whether it succeeded or failed
# (PostToolUse and Claude's PostToolUseFailure), it compares them again, and a
# rule file created, removed or changed in between is reported to the session
# naming the files, so it runs the intake or undoes the change; a change made
# by a command that is a landing and nothing else (bin/fm-reviewed-line.sh
# land or land-run, or bin/fm-merge-local.sh) is reviewed work, so the report
# asks for the intake only and never an undo. A record
# left by a command that never reached its after-command check (a later hook
# refused it) is removed once it is RULE_MARK_TTL_MINUTES old. A task worker
# watches only its own checkout's rule files. With
# captain-rules loaded nothing is recorded, because the gate let the change
# through and the home's turn-end intake check judges it. Cost per shell
# command while the runbook is not loaded: two rule-file listings and two stat
# runs, measured at about 0.05 s before and 0.1 s after the command (8 Dec
# 2026, an Apple Silicon Mac, a home list of about 30 files).
#
# Habits (main session), refused every time:
#   - bin/fm-wake-drain.sh piped into grep, head, tail, cut, sed and the like:
#     the drain shows each unread status line once, so a filter can hide one.
#   - fm-merge-local.sh, fm-teardown.sh or fm-pr-merge.sh piped onward and then
#     chained with && or ||, without set -o pipefail: the chain would take the
#     last pipe stage's status and run on after a refusal.
#   - The page reader (the WebFetch tool, or the web-fetch helper) given an
#     x.com or twitter.com address, which refuses it: the reason names the
#     fxtwitter command that reads the post instead.
#
# Scope. In a genuine primary home (bin/fm-primary-scope-lib.sh) every check
# acts, with marks under that home's state/. Anywhere else this script runs (a
# task worker, FM_TASK_ID set, or a linked worktree of the repository) only the
# rule-file gate acts, with marks under that checkout's own git-ignored state/,
# so a worker never writes into the home and session start's reset never clears
# a worker's marks. That is why the Claude registration does not stop at
# FM_TASK_ID for this script, unlike every other primary hook. Codex workers
# run with hooks disabled (bin/fm-spawn.sh), so the Codex registration stops at
# FM_TASK_ID like the others and covers the Codex primary's Bash commands only:
# a Codex file edit is apply_patch, which this check does not read.
#
# What a command runs and writes is decided by bin/fm-rule-command-policy.mjs
# (which uses firstmate's shell tokenizer), so a script merely named in an echo
# or a grep pattern is never gated. This hook never executes, sources, or
# expands the command it checks.
#
# Usage:
#   <PreToolUse JSON on stdin> | bin/fm-rule-pretool-check.sh [--claude] [--state-dir <dir>]
#   <PostToolUse JSON on stdin> | bin/fm-rule-pretool-check.sh --post [--claude] [--state-dir <dir>]
#   bin/fm-rule-pretool-check.sh --reset [--state-dir <dir>]
#   bin/fm-rule-pretool-check.sh --rule-files
#   bin/fm-rule-pretool-check.sh --self-test
# Payload: Claude and Codex shape (tool_name, tool_input, session_id, cwd).
# A shell command's relative paths resolve against the payload's cwd.
# --state-dir names the state directory explicitly and skips the primary-scope
# check (the main-session checks act unless FM_TASK_ID is set); the self-test
# and tests use it.
# --rule-files prints every existing rule file, one physical path per line.
# --self-test runs one gated command, one skill load, the same command again,
# one habit sample and one rule-file edit before and after loading
# captain-rules through this script against a temporary state directory.
# It prints nothing and exits 0 when all of them behave, and otherwise prints
# one RULE_CHECK: line naming the failure and exits 1.
#
# Exit/output contract (the shape of bin/fm-cd-pretool-check.sh):
#   ALLOW or INERT - exit 0 and no output.
#   DENY - exit 2, a Claude-shaped deny object on stderr, and a Grok-shaped
#          deny object on stdout unless --claude was supplied.
#   FAIL OPEN - empty or malformed stdin, missing jq or Node, or a policy error;
#               the session-start self-test is what reports that state.
#   --post - exit 0; a rule file changed during the command prints one
#            {"decision":"block","reason":...} object on stdout, the
#            PostToolUse shape Claude and Codex both read, or, for Claude's
#            PostToolUseFailure, a hookSpecificOutput object carrying the
#            same text as additionalContext, and nothing otherwise.
# Registered for Claude (.claude/settings.json, before a shell command and
# after it succeeds or fails) and for the Codex primary's Bash tool
# (.codex/hooks.json, before and after; Codex's PostToolUse follows a failed
# command too).
set -u

CLAUDE_MODE=0
STATE_ARG=""
MODE=check

while [ "$#" -gt 0 ]; do
  case "$1" in
    --claude) CLAUDE_MODE=1; shift ;;
    --state-dir)
      [ "$#" -gt 1 ] || { echo "error: --state-dir requires a directory" >&2; exit 2; }
      STATE_ARG=$2
      shift 2
      ;;
    --reset) MODE=reset; shift ;;
    --rule-files) MODE=rule-files; shift ;;
    --self-test) MODE=self-test; shift ;;
    --post) MODE=post; shift ;;
    -h|--help) sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P) || exit 0
FM_ROOT=${FM_ROOT_OVERRIDE:-$(CDPATH='' cd -- "$SCRIPT_DIR/.." 2>/dev/null && pwd -P)} || exit 0
FM_HOME=${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}
STATE=${STATE_ARG:-${FM_STATE_OVERRIDE:-$FM_HOME/state}}
CONFIG=${FM_CONFIG_OVERRIDE:-$FM_HOME/config}
POLICY="$SCRIPT_DIR/fm-rule-command-policy.mjs"
RULES_SKILL=captain-rules
# Minutes a captain-rules load lets rule-file writes through (header).
RULE_MARK_TTL_MINUTES=60
# FirstMate's tracked rule files; the home's config/rule-files adds its own.
DEFAULT_RULE_FILES='preferences/*.md'

# --- rule files -------------------------------------------------------------

# The physical form of an absolute path whose tail may not exist yet.
canonical_path() {  # <absolute path>
  local dir=$1 rest=""
  case "$dir" in /*) ;; *) return 1 ;; esac
  while [ ! -d "$dir" ]; do
    rest="/${dir##*/}$rest"
    dir=${dir%/*}
    [ -n "$dir" ] || dir=/
  done
  dir=$(CDPATH='' cd -- "$dir" 2>/dev/null && pwd -P) || return 1
  printf '%s%s' "${dir%/}" "$rest"
}

# The physical form of an absolute glob: its leading part without glob
# characters is resolved, the rest is kept as written.
canonical_pattern() {  # <absolute pattern>
  local head=$1 tail=""
  while :; do
    case "$head" in
      *[\*\?\[]*) tail="/${head##*/}$tail"; head=${head%/*} ;;
      *) break ;;
    esac
  done
  head=$(canonical_path "${head:-/}") || return 1
  printf '%s%s' "$head" "$tail"
}

# An entry as an absolute path: ~/ is the user's home, a relative entry is
# relative to <base>.
entry_path() {  # <entry> <base>
  # shellcheck disable=SC2088 # a literal ~/ prefix in the entry, not a path to expand
  local home_prefix='~/'
  case "$1" in
    /*) printf '%s' "$1" ;;
    "$home_prefix"*) printf '%s/%s' "$HOME" "${1#"$home_prefix"}" ;;
    *) printf '%s/%s' "$2" "$1" ;;
  esac
}

# The entries as written: the tracked default, then the home's list.
rule_entries() {
  local line
  printf '%s\n' "$DEFAULT_RULE_FILES"
  [ -f "$CONFIG/rule-files" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%%#*}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    [ -n "$line" ] && printf '%s\n' "$line"
  done < "$CONFIG/rule-files"
}

RULE_PATTERNS_DONE=0
RULE_PATTERNS=""
RULE_EXCLUDES=""
# Every entry as a physical absolute pattern, one per line, computed once into
# RULE_PATTERNS, and every ! entry likewise into RULE_EXCLUDES (so never call
# this from a command substitution).
load_rule_patterns() {
  local entry pattern base candidates list="" excludes="" exclude
  [ "$RULE_PATTERNS_DONE" -eq 0 ] || return 0
  RULE_PATTERNS_DONE=1
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    exclude=0
    case "$entry" in '!'*) exclude=1; entry=${entry#!} ;; esac
    candidates=$FM_HOME
    [ "$entry" != "$DEFAULT_RULE_FILES" ] || candidates="$FM_ROOT
$FM_HOME"
    while IFS= read -r base; do
      pattern=$(canonical_pattern "$(entry_path "$entry" "$base")") || continue
      if [ "$exclude" -eq 1 ]; then
        excludes="$excludes${excludes:+
}$pattern"
        continue
      fi
      case "
$list
" in *"
$pattern
"*) ;; *) list="$list${list:+
}$pattern" ;; esac
    done <<EOF
$candidates
EOF
  done <<EOF
$(rule_entries)
EOF
  RULE_PATTERNS=$list
  RULE_EXCLUDES=$excludes
}

# Whether a physical path matches a pattern as pathname expansion would: one
# component at a time, so * never crosses a /, and a leading dot only where the
# pattern's component starts with one.
matches_pattern() {  # <physical path> <pattern>
  local -a parts globs
  local index
  IFS=/ read -r -a parts <<<"$1"
  IFS=/ read -r -a globs <<<"$2"
  [ "${#parts[@]}" -eq "${#globs[@]}" ] || return 1
  for index in "${!parts[@]}"; do
    case "${parts[$index]}" in
      .*) case "${globs[$index]}" in .*) ;; *) return 1 ;; esac ;;
    esac
    # shellcheck disable=SC2053 # the right side is a glob on purpose
    [[ ${parts[$index]} == ${globs[$index]} ]] || return 1
  done
}

# Whether a physical path matches one of the patterns on the lines of <list>.
matches_any() {  # <physical path> <list>
  local pattern
  while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    matches_pattern "$1" "$pattern" && return 0
  done <<EOF
$2
EOF
  return 1
}

# Whether a physical path is a rule file.
is_rule_file() {  # <physical path>
  load_rule_patterns
  matches_any "$1" "$RULE_PATTERNS" && ! matches_any "$1" "$RULE_EXCLUDES"
}

# Every existing rule file, deduplicated, in list order.
print_rule_files() {
  local pattern file seen="" IFS
  load_rule_patterns
  IFS='
'
  while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    for file in $pattern; do
      [ -f "$file" ] || continue
      ! matches_any "$file" "$RULE_EXCLUDES" || continue
      case "
$seen
" in *"
$file
"*) continue ;; esac
      seen="$seen
$file"
      printf '%s\n' "$file"
    done
  done <<EOF
$RULE_PATTERNS
EOF
}

# Whether this home has the rules runbook the rule-file gate sends a session to.
rule_gate_active() {
  [ -f "$FM_HOME/.agents/skills/$RULES_SKILL/SKILL.md" ]
}

# One line per existing rule file: inode, size, modification time and path. A
# task worker watches only the rule files in its own checkout, so a change the
# main session or the captain makes to the home's files meanwhile is never
# reported to the worker as its own.
rule_files_fingerprint() {
  local -a files=()
  local file
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    [ "${WORKER:-0}" -eq 0 ] || case "$file" in "$FM_ROOT"/*) ;; *) continue ;; esac
    files+=("$file")
  done <<EOF
$(print_rule_files)
EOF
  [ "${#files[@]}" -gt 0 ] || return 0
  if stat -c '%i' / >/dev/null 2>&1; then
    stat -c '%i %s %.9Y %n' "${files[@]}" 2>/dev/null
  else
    stat -f '%i %z %Fm %N' "${files[@]}" 2>/dev/null
  fi
  return 0
}

# Whether a command's text names a rule file, so its writes are worth parsing:
# an entry's last component, or the folder above a globbed last component.
command_names_rule_file() {  # <command>
  local entry name
  while IFS= read -r entry; do
    case "$entry" in ''|'!'*) continue ;; esac
    name=${entry##*/}
    case "$name" in
      *[\*\?\[]*) name=${entry%/*}; name=${name##*/} ;;
    esac
    case "$name" in ''|*[\*\?\[]*) continue ;; esac
    case "$1" in *"$name"*) return 0 ;; esac
  done <<EOF
$(rule_entries)
EOF
  return 1
}

# Whether <cwd> is a rule file's folder or below it, where a relative path
# reaches a rule file without naming that folder.
cwd_in_rule_folder() {  # <cwd>
  local physical pattern dir prefix
  local -a parts globs
  [ -n "$1" ] || return 1
  physical=$(canonical_path "$1") || return 1
  load_rule_patterns
  IFS=/ read -r -a parts <<<"$physical"
  while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    dir=${pattern%/*}
    IFS=/ read -r -a globs <<<"$dir"
    [ "${#parts[@]}" -ge "${#globs[@]}" ] || continue
    prefix=$(IFS=/; printf '%s' "${parts[*]:0:${#globs[@]}}")
    matches_pattern "$prefix" "$dir" && return 0
  done <<EOF
$RULE_PATTERNS
EOF
  return 1
}

# A path as the session wrote it, made absolute and physical, or nothing when it
# holds an expansion this check cannot resolve.
resolve_target() {  # <path> <cwd>
  # shellcheck disable=SC2088,SC2016 # literal ~ and $HOME prefixes as written in the command
  local path=$1 tilde='~' home_var='$HOME' home_brace='${HOME}' fm_home_var='$FM_HOME' fm_home_brace='${FM_HOME}'
  case "$path" in
    "$tilde") path=$HOME ;;
    "$tilde"/*) path="$HOME/${path#"$tilde"/}" ;;
    "$home_var"|"$home_brace") path=$HOME ;;
    "$home_var"/*) path="$HOME/${path#"$home_var"/}" ;;
    "$home_brace"/*) path="$HOME/${path#"$home_brace"/}" ;;
    "$fm_home_var"|"$fm_home_brace") path=$FM_HOME ;;
    "$fm_home_var"/*) path="$FM_HOME/${path#"$fm_home_var"/}" ;;
    "$fm_home_brace"/*) path="$FM_HOME/${path#"$fm_home_brace"/}" ;;
  esac
  case "$path" in
    ''|*'$'*|*'`'*) return 1 ;;
    /*) ;;
    *) path="$2/$path" ;;
  esac
  canonical_path "$path"
}

# --- self-test --------------------------------------------------------------

self_test() {
  local tmp rc out step home
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/fm-rule-check.XXXXXX") || {
    echo "RULE_CHECK: self-test could not create a temporary directory; the skill gate, the rule-file gate and the command habits are unchecked this session"
    return 1
  }
  home="$tmp/home"
  run_sample() {  # <payload>
    rc=0
    out=$(printf '%s' "$1" | env -u FM_TASK_ID FM_HOME="$home" FM_CONFIG_OVERRIDE="$home/config" \
      "$SCRIPT_DIR/fm-rule-pretool-check.sh" --claude --state-dir "$tmp" 2>&1 >/dev/null) || rc=$?
  }
  step=""
  mkdir -p "$home/config" "$home/data" "$home/.agents/skills/$RULES_SKILL" || step="the sample home could not be made"
  if [ -z "$step" ]; then
    printf 'self-test\n' > "$home/.agents/skills/$RULES_SKILL/SKILL.md"
    printf 'data/rules.md\n' > "$home/config/rule-files"
    run_sample '{"session_id":"self-test","tool_name":"Bash","tool_input":{"command":"bin/fm-spawn.sh self-test"}}'
    if [ "$rc" -ne 2 ] || [[ "$out" != *task-dispatch* ]]; then
      step="a spawn with task-dispatch unloaded was not refused (exit $rc)"
    fi
  fi
  if [ -z "$step" ]; then
    rm -rf "${tmp:?}/.skill-gate"
    run_sample '{"session_id":"self-test","tool_name":"Skill","tool_input":{"skill":"task-dispatch"}}'
    [ "$rc" -eq 0 ] || step="loading the task-dispatch skill was refused (exit $rc)"
  fi
  if [ -z "$step" ]; then
    run_sample '{"session_id":"self-test","tool_name":"Bash","tool_input":{"command":"bin/fm-spawn.sh self-test"}}'
    [ "$rc" -eq 0 ] || step="a spawn after loading task-dispatch was refused (exit $rc)"
  fi
  if [ -z "$step" ]; then
    run_sample '{"session_id":"self-test","tool_name":"Bash","tool_input":{"command":"bin/fm-wake-drain.sh | grep x"}}'
    [ "$rc" -eq 2 ] || step="a filtered drain was not refused (exit $rc)"
  fi
  if [ -z "$step" ]; then
    run_sample "{\"session_id\":\"self-test\",\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$home/data/rules.md\"}}"
    if [ "$rc" -ne 2 ] || [[ "$out" != *"$RULES_SKILL"* ]]; then
      step="an edit of a rule file with $RULES_SKILL unloaded was not refused (exit $rc)"
    fi
  fi
  if [ -z "$step" ]; then
    run_sample "{\"session_id\":\"self-test\",\"tool_name\":\"Skill\",\"tool_input\":{\"skill\":\"$RULES_SKILL\"}}"
    run_sample "{\"session_id\":\"self-test\",\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$home/data/rules.md\"}}"
    [ "$rc" -eq 0 ] || step="an edit of a rule file after loading $RULES_SKILL was refused (exit $rc)"
  fi
  rm -rf "${tmp:?}"
  if [ -n "$step" ]; then
    printf 'RULE_CHECK: self-test failed: %s. The skill gate, the rule-file gate and the command habits are not enforced this session: load task-dispatch before a brief, spawn or promotion, ship-landing before a landing, merge, PR registration or cleanup, secondmate-provisioning before a second-mate launch, and %s before changing a rule file.\n' "$step" "$RULES_SKILL"
    return 1
  fi
  return 0
}

case "$MODE" in
  reset)
    rm -rf "${STATE:?}/.skill-gate"
    exit 0
    ;;
  rule-files)
    print_rule_files
    exit 0
    ;;
  self-test)
    self_test
    exit $?
    ;;
esac

# --- the check --------------------------------------------------------------

PAYLOAD=$(cat 2>/dev/null || true)
[ -n "$PAYLOAD" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

WORKER=0
MARKS_ROOT=$STATE
[ -z "${FM_TASK_ID:-}" ] || WORKER=1
if [ -z "$STATE_ARG" ]; then
  # shellcheck source=bin/fm-hook-host-lib.sh
  . "$SCRIPT_DIR/fm-hook-host-lib.sh"
  # Cursor also loads .claude/settings.json; its payloads are not this hook's.
  fm_hook_payload_is_foreign_host "$PAYLOAD" && exit 0
  # shellcheck source=bin/fm-primary-scope-lib.sh
  . "$SCRIPT_DIR/fm-primary-scope-lib.sh"
  if [ "$WORKER" -eq 1 ] || ! fm_primary_scope_matches "$FM_ROOT" "$STATE"; then
    WORKER=1
    MARKS_ROOT="$FM_ROOT/state"
  fi
fi
# Outside the main session only the rule-file gate acts.
[ "$WORKER" -eq 0 ] || rule_gate_active || exit 0

TOOL=$(printf '%s' "$PAYLOAD" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0
SESSION=$(printf '%s' "$PAYLOAD" | jq -r '.session_id // empty' 2>/dev/null) || SESSION=
SESSION=${SESSION//[!A-Za-z0-9._-]/}
SESSION=${SESSION:-session}
MARKS="$MARKS_ROOT/.skill-gate/$SESSION"
CALL=$(printf '%s' "$PAYLOAD" | jq -r '.tool_use_id // empty' 2>/dev/null) || CALL=
CALL=${CALL//[!A-Za-z0-9._-]/}
BEFORE="$MARKS/.before-${CALL:-command}"
CWD=$(printf '%s' "$PAYLOAD" | jq -r '.cwd // empty' 2>/dev/null) || CWD=
case "$CWD" in /*) ;; *) CWD=$PWD ;; esac

deny() {  # <code> <reason>
  local detail escaped
  rm -f "$BEFORE" 2>/dev/null
  detail="[$1] $2"
  escaped=$(printf '%s' "$detail" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' ')
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"},"systemMessage":"%s"}\n' "$escaped" >&2
  [ "$CLAUDE_MODE" -eq 1 ] || printf '{"decision":"deny","reason":"%s"}\n' "$escaped"
  exit 2
}

mark() {  # <skill>
  local skill=${1##*:}
  skill=${skill//[!A-Za-z0-9._-]/}
  [ -n "$skill" ] || return 0
  mkdir -p "$MARKS" 2>/dev/null && : > "$MARKS/$skill" 2>/dev/null
  return 0
}

# The first rule file a glob target expands to. Only pathname expansion runs
# (compgen -G), on a path resolve_target already cleared of $ and `.
glob_rule_file() {  # <physical glob>
  local file
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    file=$(canonical_path "$file") || continue
    is_rule_file "$file" && { printf '%s' "$file"; return 0; }
  done <<EOF
$(compgen -G "$1" 2>/dev/null)
EOF
  return 1
}

# Whether captain-rules was loaded in this session within the last
# RULE_MARK_TTL_MINUTES.
rules_loaded() {
  [ -e "$MARKS/$RULES_SKILL" ] \
    && [ -n "$(find "$MARKS/$RULES_SKILL" -prune -mmin -"$RULE_MARK_TTL_MINUTES" 2>/dev/null)" ]
}

# Refuse a write to a rule file while the runbook is not loaded.
rule_gate() {  # <path as written> <cwd>
  local target shown
  rule_gate_active || return 0
  target=$(resolve_target "$1" "$2") || return 0
  if ! is_rule_file "$target"; then
    case "$target" in *[\*\?\[]*) ;; *) return 0 ;; esac
    target=$(glob_rule_file "$target") || return 0
  fi
  local again=""
  rules_loaded && return 0
  if [ -e "$MARKS/$RULES_SKILL" ]; then
    again=" again: it was loaded over $RULE_MARK_TTL_MINUTES minutes ago, and a long session may have been compacted since, dropping its text"
  fi
  shown=$target
  case "$shown" in "$FM_HOME"/*) shown=${shown#"$FM_HOME"/} ;; esac
  deny rule-file "$shown is a rule file. Load the $RULES_SKILL skill$again first (or read $FM_HOME/.agents/skills/$RULES_SKILL/SKILL.md): every change to a rule file, a fact included, runs its intake - placement by reader, a duplicate and conflict search across every rule file, size against the ceilings, the registry row and the log entry - and its check. This refuses every change to a rule file until that skill is loaded in this session, and again $RULE_MARK_TTL_MINUTES minutes after each load."
}

x_reason() {  # <text holding the address>
  local id
  id=$(printf '%s' "$1" | sed -nE 's#.*(x|twitter)\.com/[^ ]*/(status|article)/([0-9]+).*#\3#p' | head -n 1)
  id=${id:-<id>}
  printf 'x.com and twitter.com pages refuse the page reader (HTTP 402). Run curl -s https://api.fxtwitter.com/status/%s instead: it returns the full text, expanded links, media addresses and the quoted post, and 404 means the post is gone (the id is the number after /status/ or /article/; curl -sI a t.co link first). For threads, search or media see preferences/workers-howto.md "Reading X posts".' "$id"
}

is_x_address() {  # <text>
  printf '%s' "$1" | grep -Eqi '(^|[^A-Za-z0-9.-])((www|mobile)\.)?(x|twitter)\.com(/|$|[^A-Za-z0-9.-])'
}

# After a shell command: report a rule file it changed out of the gate's sight.
if [ "$MODE" = post ]; then
  [ -f "$BEFORE" ] || exit 0
  before=$(cat "$BEFORE" 2>/dev/null) || before=
  rm -f "$BEFORE"
  now=$(rule_files_fingerprint)
  [ "$now" = "$before" ] && exit 0
  changed=$(comm -3 <(printf '%s\n' "$before" | sort) <(printf '%s\n' "$now" | sort) \
    | sed -e 's/^[[:space:]]*//' -e 's/^[^ ]* [^ ]* [^ ]* //' | grep -v '^$' | sort -u \
    | sed "s#^$FM_HOME/##" | paste -s -d ',' - | sed 's/,/, /g')
  [ -n "$changed" ] || exit 0
  reason="[rule-file-after] $changed changed while this command ran, a write the rule-file gate could not see, and the $RULES_SKILL skill was not loaded (or was loaded over $RULE_MARK_TTL_MINUTES minutes ago). If this command made the change, load $RULES_SKILL ($FM_HOME/.agents/skills/$RULES_SKILL/SKILL.md) and run its intake on it now, or undo it; a change someone else made meanwhile is theirs to keep."
  CMD=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.command // empty' 2>/dev/null) || CMD=
  if [ -n "$CMD" ] && [ -f "$POLICY" ] && command -v node >/dev/null 2>&1 \
    && node "$POLICY" --command "$CMD" 2>/dev/null | grep -Eq '^invoked'$'\t''[^'$'\t'']*'$'\t''([^,]*,)*land(,|$)'; then
    reason="[rule-file-after] $changed changed while this command ran, which landed reviewed work, and the $RULES_SKILL skill was not loaded (or was loaded over $RULE_MARK_TTL_MINUTES minutes ago). Keep the landed change: load $RULES_SKILL ($FM_HOME/.agents/skills/$RULES_SKILL/SKILL.md) and run its intake on it now."
  fi
  EVENT=$(printf '%s' "$PAYLOAD" | jq -r '.hook_event_name // empty' 2>/dev/null) || EVENT=
  if [ "$EVENT" = PostToolUseFailure ]; then
    jq -cn --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PostToolUseFailure", additionalContext:$r}}'
  else
    jq -cn --arg r "$reason" '{decision:"block", reason:$r}'
  fi
  exit 0
fi

case "$TOOL" in
  Skill)
    mark "$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.skill // empty' 2>/dev/null)"
    exit 0
    ;;
  Read)
    TARGET=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.file_path // empty' 2>/dev/null) || exit 0
    case "$TARGET" in
      */.agents/skills/*/SKILL.md|*/.claude/skills/*/SKILL.md|*/.codex/skills/*/SKILL.md|.agents/skills/*/SKILL.md|.claude/skills/*/SKILL.md)
        TARGET=${TARGET%/SKILL.md}
        mark "${TARGET##*/}"
        ;;
    esac
    exit 0
    ;;
  Edit|Write|MultiEdit|NotebookEdit)
    TARGET=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null) || exit 0
    [ -n "$TARGET" ] && rule_gate "$TARGET" "$CWD"
    exit 0
    ;;
  WebFetch)
    [ "$WORKER" -eq 0 ] || exit 0
    URL=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.url // empty' 2>/dev/null) || exit 0
    is_x_address "$URL" && deny x-page-reader "$(x_reason "$URL")"
    exit 0
    ;;
  Agent|Task)
    [ "$WORKER" -eq 0 ] || exit 0
    KIND=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.subagent_type // empty' 2>/dev/null) || exit 0
    [ "$KIND" = "web-fetch" ] || exit 0
    PROMPT=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.prompt // empty' 2>/dev/null) || exit 0
    is_x_address "$PROMPT" && deny x-page-reader "$(x_reason "$PROMPT")"
    exit 0
    ;;
  Bash) ;;
  *) exit 0 ;;
esac

# Before a shell command the gate may not see into: record the rule files, so
# --post can tell what the command changed.
if rule_gate_active && ! rules_loaded && mkdir -p "$MARKS" 2>/dev/null; then
  find "$MARKS_ROOT/.skill-gate" -mindepth 2 -maxdepth 2 -name '.before-*' -mmin +"$RULE_MARK_TTL_MINUTES" -exec rm -f {} + 2>/dev/null
  rule_files_fingerprint > "$BEFORE" 2>/dev/null || rm -f "$BEFORE"
fi

CMD=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$CMD" ] || exit 0
# Transport prefilter: every fact the policy reports needs one of these bytes.
WANT=0
case "$CMD" in
  *SKILL.md*) WANT=1 ;;
  *fm-*) [ "$WORKER" -eq 1 ] || WANT=1 ;;
esac
# A glob or brace form can reach a rule file without naming it, and so can a
# relative path from inside a rule file's folder.
if [ "$WANT" -eq 0 ] && rule_gate_active; then
  case "$CMD" in
    *[\*\?\[\{]*) WANT=1 ;;
    *) ! { command_names_rule_file "$CMD" || cwd_in_rule_folder "$CWD"; } || WANT=1 ;;
  esac
fi
[ "$WANT" -eq 1 ] || exit 0
command -v node >/dev/null 2>&1 || exit 0
[ -f "$POLICY" ] || exit 0
FACTS=$(node "$POLICY" --command "$CMD" 2>/dev/null) || exit 0
[ -n "$FACTS" ] || exit 0

TAB=$(printf '\t')
NEED=""
READS=""
WRITES=""
while IFS="$TAB" read -r kind first second; do
  case "$kind" in
    skill-read) READS="$READS $first" ;;
    writes) WRITES="$WRITES$first
" ;;
    drain-filtered)
      [ "$WORKER" -eq 0 ] || continue
      deny drain-filter "Read bin/fm-wake-drain.sh output whole, never through $first or another filter: the drain shows each unread status line once and never again, so a filter can hide one for good. Run it on its own."
      ;;
    guarded-pipe)
      [ "$WORKER" -eq 0 ] || continue
      deny guarded-pipe "$first is piped onward and then chained with && or ||, so the chain would take the last pipe stage's exit status and run on after a refusal. Run $first on its own, or put set -o pipefail first."
      ;;
    invoked)
      [ "$WORKER" -eq 0 ] || continue
      case ",$second," in *,help,*) continue ;; esac
      case "$first" in
        fm-spawn.sh)
          case ",$second," in
            *,secondmate,*) NEED="$NEED secondmate-provisioning" ;;
            *) NEED="$NEED task-dispatch" ;;
          esac
          ;;
        fm-brief.sh|fm-promote.sh|fm-scout.sh) NEED="$NEED task-dispatch" ;;
        fm-merge-local.sh|fm-pr-merge.sh|fm-teardown.sh|fm-pr-check.sh|fm-review-check.sh) NEED="$NEED ship-landing" ;;
      esac
      ;;
  esac
done <<EOF
$FACTS
EOF

# Writes are judged against the marks as they stood before this command.
while IFS= read -r target; do
  [ -n "$target" ] && rule_gate "$target" "$CWD"
done <<EOF
$WRITES
EOF

for skill in $READS; do
  mark "$skill"
done

for skill in $NEED; do
  [ -e "$MARKS/$skill" ] && continue
  [ -e "$MARKS/$skill.refused" ] && continue
  mkdir -p "$MARKS" 2>/dev/null && : > "$MARKS/$skill.refused" 2>/dev/null
  deny skill-gate "Load the $skill skill first: the rules for this step live there and are not in this session's context yet. Then run the command again (this check refuses once per skill per session)."
done
exit 0
