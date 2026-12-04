#!/usr/bin/env bash
# fm-rule-pretool-check.sh - PreToolUse check for rules a firstmate primary
# session must not skip: the skill gate and three command habits.
#
# Skill gate. Rules that apply only at one step live in a skill, and AGENTS.md
# keeps the line saying when to load it. A session that forgets that line would
# run the step without the rules, so a command that runs one of these steps is
# refused once per session until its skill has been loaded:
#   fm-brief.sh, fm-spawn.sh, fm-promote.sh, fm-scout.sh   task-dispatch
#   fm-spawn.sh --secondmate                               secondmate-provisioning
#   fm-merge-local.sh, fm-pr-merge.sh, fm-teardown.sh,
#   fm-pr-check.sh, fm-review-check.sh                     ship-landing
# A skill counts as loaded when the Skill tool loads it, when the Read tool
# opens its SKILL.md, or when a shell file reader prints that SKILL.md (how a
# harness without a skill tool loads one). The refusal itself is recorded too,
# so a deliberate retry passes: the gate is a reminder, never a deadlock. A -h
# or --help run is never gated. Marks are kept per session id under
# <state>/.skill-gate/ and cleared by --reset, which session start runs on every
# start and compact re-emit, because a compacted session no longer holds the
# skill text it loaded before.
#
# Habits, refused every time:
#   - bin/fm-wake-drain.sh piped into grep, head, tail, cut, sed and the like:
#     the drain shows each unread status line once, so a filter can hide one.
#   - fm-merge-local.sh, fm-teardown.sh or fm-pr-merge.sh piped onward and then
#     chained with && or ||, without set -o pipefail: the chain would take the
#     last pipe stage's status and run on after a refusal.
#   - The page reader (the WebFetch tool, or the web-fetch helper) given an
#     x.com or twitter.com address, which refuses it: the reason names the
#     fxtwitter command that reads the post instead.
#
# What a command runs is decided by bin/fm-rule-command-policy.mjs (which uses
# firstmate's shell tokenizer), so a script merely named in an echo or a grep
# pattern is never gated. This hook never executes, sources, or expands the
# command it checks.
#
# Usage:
#   <PreToolUse JSON on stdin> | bin/fm-rule-pretool-check.sh [--claude] [--state-dir <dir>]
#   bin/fm-rule-pretool-check.sh --reset [--state-dir <dir>]
#   bin/fm-rule-pretool-check.sh --self-test
# Payload: Claude and Codex shape (tool_name, tool_input, session_id).
# --state-dir names the state directory explicitly and skips the primary-scope
# check; the self-test and tests use it. Without it the check acts only in a
# genuine primary home (bin/fm-primary-scope-lib.sh) and is inert in a task
# worktree.
# --self-test runs one gated command, one skill load, the same command again and
# one habit sample through this script against a temporary state directory.
# It prints nothing and exits 0 when all four behave, and otherwise prints one
# RULE_CHECK: line naming the failure and exits 1.
#
# Exit/output contract (the shape of bin/fm-cd-pretool-check.sh):
#   ALLOW or INERT - exit 0 and no output.
#   DENY - exit 2, a Claude-shaped deny object on stderr, and a Grok-shaped
#          deny object on stdout unless --claude was supplied.
#   FAIL OPEN - empty or malformed stdin, missing jq or Node, or a policy error;
#               the session-start self-test is what reports that state.
# Registered for Claude (.claude/settings.json) and Codex (.codex/hooks.json).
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
    --self-test) MODE=self-test; shift ;;
    -h|--help) sed -n '2,57p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P) || exit 0
FM_ROOT=${FM_ROOT_OVERRIDE:-$(CDPATH='' cd -- "$SCRIPT_DIR/.." 2>/dev/null && pwd -P)} || exit 0
FM_HOME=${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}
STATE=${STATE_ARG:-${FM_STATE_OVERRIDE:-$FM_HOME/state}}
POLICY="$SCRIPT_DIR/fm-rule-command-policy.mjs"

self_test() {
  local tmp rc out step
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/fm-rule-check.XXXXXX") || {
    echo "RULE_CHECK: self-test could not create a temporary directory; the skill gate and command habits are unchecked this session"
    return 1
  }
  run_sample() {  # <payload>
    rc=0
    out=$(printf '%s' "$1" | "$SCRIPT_DIR/fm-rule-pretool-check.sh" --claude --state-dir "$tmp" 2>&1 >/dev/null) || rc=$?
  }
  step=""
  run_sample '{"session_id":"self-test","tool_name":"Bash","tool_input":{"command":"bin/fm-spawn.sh self-test"}}'
  if [ "$rc" -ne 2 ] || [[ "$out" != *task-dispatch* ]]; then
    step="a spawn with task-dispatch unloaded was not refused (exit $rc)"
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
  rm -rf "${tmp:?}"
  if [ -n "$step" ]; then
    printf 'RULE_CHECK: self-test failed: %s. The skill gate and command habits are not enforced this session: load task-dispatch before a brief, spawn or promotion, ship-landing before a landing, merge, PR registration or cleanup, and secondmate-provisioning before a second-mate launch.\n' "$step"
    return 1
  fi
  return 0
}

case "$MODE" in
  reset)
    rm -rf "${STATE:?}/.skill-gate"
    exit 0
    ;;
  self-test)
    self_test
    exit $?
    ;;
esac

PAYLOAD=$(cat 2>/dev/null || true)
[ -n "$PAYLOAD" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

if [ -z "$STATE_ARG" ]; then
  # shellcheck source=bin/fm-hook-host-lib.sh
  . "$SCRIPT_DIR/fm-hook-host-lib.sh"
  # Cursor also loads .claude/settings.json; its payloads are not this hook's.
  fm_hook_payload_is_foreign_host "$PAYLOAD" && exit 0
  # shellcheck source=bin/fm-primary-scope-lib.sh
  . "$SCRIPT_DIR/fm-primary-scope-lib.sh"
  fm_primary_scope_matches "$FM_ROOT" "$STATE" || exit 0
fi

TOOL=$(printf '%s' "$PAYLOAD" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0
SESSION=$(printf '%s' "$PAYLOAD" | jq -r '.session_id // empty' 2>/dev/null) || SESSION=
SESSION=${SESSION//[!A-Za-z0-9._-]/}
SESSION=${SESSION:-session}
MARKS="$STATE/.skill-gate/$SESSION"

deny() {  # <code> <reason>
  local detail escaped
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

x_reason() {  # <text holding the address>
  local id
  id=$(printf '%s' "$1" | sed -nE 's#.*(x|twitter)\.com/[^ ]*/(status|article)/([0-9]+).*#\3#p' | head -n 1)
  id=${id:-<id>}
  printf 'x.com and twitter.com pages refuse the page reader (HTTP 402). Run curl -s https://api.fxtwitter.com/status/%s instead: it returns the full text, expanded links, media addresses and the quoted post, and 404 means the post is gone (the id is the number after /status/ or /article/; curl -sI a t.co link first). For threads, search or media see preferences/workers-howto.md "Reading X posts".' "$id"
}

is_x_address() {  # <text>
  printf '%s' "$1" | grep -Eqi '(^|[^A-Za-z0-9.-])((www|mobile)\.)?(x|twitter)\.com(/|$|[^A-Za-z0-9.-])'
}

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
  WebFetch)
    URL=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.url // empty' 2>/dev/null) || exit 0
    is_x_address "$URL" && deny x-page-reader "$(x_reason "$URL")"
    exit 0
    ;;
  Agent|Task)
    KIND=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.subagent_type // empty' 2>/dev/null) || exit 0
    [ "$KIND" = "web-fetch" ] || exit 0
    PROMPT=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.prompt // empty' 2>/dev/null) || exit 0
    is_x_address "$PROMPT" && deny x-page-reader "$(x_reason "$PROMPT")"
    exit 0
    ;;
  Bash) ;;
  *) exit 0 ;;
esac

CMD=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$CMD" ] || exit 0
# Transport prefilter: every fact the policy reports needs one of these bytes.
case "$CMD" in
  *fm-*|*SKILL.md*) ;;
  *) exit 0 ;;
esac
command -v node >/dev/null 2>&1 || exit 0
[ -f "$POLICY" ] || exit 0
FACTS=$(node "$POLICY" --command "$CMD" 2>/dev/null) || exit 0
[ -n "$FACTS" ] || exit 0

TAB=$(printf '\t')
NEED=""
while IFS="$TAB" read -r kind first second; do
  case "$kind" in
    skill-read) mark "$first" ;;
    drain-filtered)
      deny drain-filter "Read bin/fm-wake-drain.sh output whole, never through $first or another filter: the drain shows each unread status line once and never again, so a filter can hide one for good. Run it on its own."
      ;;
    guarded-pipe)
      deny guarded-pipe "$first is piped onward and then chained with && or ||, so the chain would take the last pipe stage's exit status and run on after a refusal. Run $first on its own, or put set -o pipefail first."
      ;;
    invoked)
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

for skill in $NEED; do
  [ -e "$MARKS/$skill" ] && continue
  [ -e "$MARKS/$skill.refused" ] && continue
  mkdir -p "$MARKS" 2>/dev/null && : > "$MARKS/$skill.refused" 2>/dev/null
  deny skill-gate "Load the $skill skill first: the rules for this step live there and are not in this session's context yet. Then run the command again (this check refuses once per skill per session)."
done
exit 0
