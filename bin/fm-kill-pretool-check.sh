#!/usr/bin/env bash
# fm-kill-pretool-check.sh - refuse, before it runs, a worker's command that
# stops processes chosen by name, pattern or broadcast rather than by an exact
# process number.
#
# docs/kill-guard.md owns the contract: what is refused and why, the two
# layers (this check on the command text, and the pkill and killall stand-ins
# in bin/fm-kill-guard/ placed first on every worker's PATH), and which worker
# runtimes carry which layer. bin/fm-kill-command-policy.mjs is the single
# owner of the refuse/allow decision; this script carries the harness payload
# to it and owns the refusal message, which the stand-ins print too. It never
# executes, sources, evaluates, or expands the command it checks.
#
# Usage:
#   <PreToolUse JSON on stdin> | bin/fm-kill-pretool-check.sh
#   bin/fm-kill-pretool-check.sh --command '<cmd>'
#   bin/fm-kill-pretool-check.sh --standin <pkill|killall> [args...]
#
# Stdin mode reads .tool_input.command (Claude and Codex shape). bin/fm-spawn.sh
# registers it as a PreToolUse hook for every Claude ship and scout, in every
# project, through the firstmate-written .claude/settings.local.json of the
# task's worktree. --command checks one command string the same way, for tests
# and by hand. --standin is how the stand-in programs refuse: it ignores its
# arguments and never runs the real program.
#
# Exit/output contract:
#   ALLOW  - exit 0, no output.
#   REFUSE - exit 2 and the refusal message on stderr, which Claude and Codex
#            both show the agent as the reason the command did not run.
#            --standin always refuses this way.
# A command that does not mention kill (after quotes and backslashes are
# removed) is allowed without starting Node; a payload is decoded with jq before
# that test, and one jq cannot decode is tested as raw JSON, where an escaped
# line break is removed first and any \u escape counts as a mention. One that
# does mention kill is refused, with a message saying the check could not read
# it, when the payload cannot be read, Node or the policy is missing, the
# policy fails, or the policy reports it unreadable (the shell tokenizer cannot
# read it and kill, pkill or killall appears in it as a whole word): this guard
# stands between an agent mistake and every process on a shared Mac, so a kill
# it cannot read does not run.
set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P) || SCRIPT_DIR=
DOC=${SCRIPT_DIR:+$(dirname -- "$SCRIPT_DIR")/docs/kill-guard.md}

refuse() {  # <what was refused>
  {
    printf 'Refused before it ran: %s.\n' "$1"
    printf '%s\n' 'Workers never stop processes chosen by name, pattern or broadcast (pkill, killall, kill of a process group, or of pids found by a search): one such command once told nearly every app on this shared Mac to quit.'
    # shellcheck disable=SC2016 # The $! and "$pid" are text for the agent to read.
    printf '%s\n' 'Stop only processes you started, by the exact pid you recorded when you started them: start it with `<command> & pid=$!` (or `echo $! > "$DIR/name.pid"`), then `kill "$pid"`, `kill "$(cat "$DIR/name.pid")"` or `kill <number>`; `kill -0 "$pid"` tells you whether it is still running.'
    [ -z "$DOC" ] || printf 'Contract: %s\n' "$DOC"
  } >&2
  exit 2
}

usage() {
  sed -n '2,/^set -u$/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
}

CMD=
CMD_SET=0
case "${1:-}" in
  --standin)
    [ "$#" -ge 2 ] || { echo "error: --standin requires the program name" >&2; exit 2; }
    refuse "$2 picks processes by name or pattern"
    ;;
  --command)
    [ "$#" -eq 2 ] || { echo "error: --command requires exactly one value" >&2; exit 2; }
    CMD=$2
    CMD_SET=1
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  '') ;;
  *)
    echo "error: unknown argument: $1" >&2
    exit 2
    ;;
esac

# mentions_kill <text>: the text, with the quoting and escaping a shell joins
# within a word removed, contains "kill", or holds an ANSI-C or locale quote
# the tokenizer decodes (which can spell kill from bytes this test cannot see).
mentions_kill() {
  local text=$1
  case "$text" in
    *"\$'"*|*'$"'*) return 0 ;;
  esac
  text=${text//\\/}
  text=${text//\"/}
  text=${text//\'/}
  text=${text//$'\n'/}
  case "$text" in
    *kill*) return 0 ;;
  esac
  return 1
}

# payload_mentions_kill <json>: mentions_kill for JSON text jq could not
# decode.
payload_mentions_kill() {
  local text=$1
  case "$text" in
    *'\u'*) return 0 ;;
  esac
  text=${text//\\n/}
  text=${text//\\r/}
  text=${text//\\t/}
  mentions_kill "$text"
}

if [ "$CMD_SET" -eq 0 ]; then
  PAYLOAD=$(cat 2>/dev/null || true)
  [ -n "$PAYLOAD" ] || exit 0
  if ! command -v jq >/dev/null 2>&1; then
    payload_mentions_kill "$PAYLOAD" || exit 0
    refuse "this check could not read the command (jq is missing), and it mentions kill"
  fi
  if ! CMD=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.command // empty' 2>/dev/null); then
    payload_mentions_kill "$PAYLOAD" || exit 0
    refuse "this check could not read the command, and it mentions kill"
  fi
fi

[ -n "$CMD" ] || exit 0
mentions_kill "$CMD" || exit 0

POLICY=${SCRIPT_DIR:+$SCRIPT_DIR/fm-kill-command-policy.mjs}
{ [ -n "$POLICY" ] && [ -f "$POLICY" ] && command -v node >/dev/null 2>&1; } ||
  refuse "this check could not run (Node or its policy is missing), and the command mentions kill"
VERDICT=$(node "$POLICY" --command "$CMD" 2>/dev/null) ||
  refuse "this check could not read the command, and it mentions kill"

TAB=$(printf '\t')
case "$VERDICT" in
  allow) exit 0 ;;
  "deny$TAB"*)
    WHAT=${VERDICT#deny"$TAB"}
    WHAT=${WHAT#*"$TAB"}
    refuse "$WHAT"
    ;;
  *) refuse "this check could not read the command, and it mentions kill" ;;
esac
