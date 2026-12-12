#!/usr/bin/env bash
# fm-xpost-pagereader-guard.sh - PreToolUse guard that keeps X post links away from
# page readers.
#
# X post pages refuse automated readers with HTTP 402, so a page reader given
# one wastes the call and the session then guesses at the post. This guard
# refuses, in every Claude session that registers it (the main session, task
# workers and their sub-agents alike):
#   - a WebFetch call whose URL is an X post link, and
#   - an Agent (or older Task) call of subagent_type exactly web-fetch whose
#     prompt contains an X post link.
# An X post link is a URL whose host is exactly one of x.com, www.x.com,
# mobile.x.com, twitter.com, www.twitter.com or mobile.twitter.com (any letter
# case, an optional port or trailing dot ignored; no other subdomain) and whose
# path contains /status/. A link in a prompt may omit its http:// or https://.
# Every other call passes untouched; a payload that names neither x.com nor
# twitter.com passes before any parsing, so ordinary calls pay one shell start.
#
# The refusal tells the session to read the post with
# curl -s https://api.fxtwitter.com/status/<id>, with the post's id filled in.
#
# Log. Each refusal appends one tab-separated line - UTC time, tool name, the
# refused link, the session's cwd - to data/xpost-pagereader-guard.log under the
# firstmate home: FM_HOME when set, else the folder above this script's bin/.
# Each field has every control byte (tab, line break, escape and the rest)
# turned into a space and is cut to its first 512 characters.
# A line in that log means a session still reached for a page reader on an X
# post; the weekly review reads it as the alarm. A log that cannot be written
# never stops the refusal.
#
# Registration. Claude Code's user settings (~/.claude/settings.json), so it
# covers every project and every account that links that file:
#   "PreToolUse": [{"matcher": "WebFetch|Agent|Task", "hooks": [{"type":
#   "command", "command": "<home>/bin/fm-xpost-pagereader-guard.sh", "timeout": 10}]}]
# Payloads from other harnesses that read Claude settings (Grok, Cursor) carry
# other tool names or shapes and pass untouched.
#
# Usage:
#   <Claude PreToolUse JSON on stdin> | bin/fm-xpost-pagereader-guard.sh
#   bin/fm-xpost-pagereader-guard.sh --help
#
# Exit/output contract:
#   ALLOW - exit 0 and no output.
#   DENY - exit 0 and one Claude PreToolUse decision object on stdout:
#          {"hookSpecificOutput":{"hookEventName":"PreToolUse",
#           "permissionDecision":"deny","permissionDecisionReason":"..."}}
#   FAIL OPEN - empty or malformed stdin, or jq missing: exit 0, no output.
set -u

case "${1:-}" in
  -h|--help) sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
  '') ;;
  *) echo "error: unknown argument: $1 (see --help)" >&2; exit 2 ;;
esac

PAYLOAD=$(cat 2>/dev/null) || exit 0
shopt -s nocasematch
case "$PAYLOAD" in
  *x.com*|*twitter.com*) ;;
  *) exit 0 ;;
esac
command -v jq >/dev/null 2>&1 || exit 0

# Prints the post id of an X post link (empty when the path has no numeric
# id) and succeeds; fails for anything else.
x_post_id() {  # <link, with or without http(s)://>
  local link=$1 host path tail
  if [[ $link == *://* ]]; then
    case "${link%%://*}" in http|https) ;; *) return 1 ;; esac
    link=${link#*://}
  fi
  host=${link%%[/?#]*}
  path=${link:${#host}}
  path=${path%%[?#]*}
  host=${host##*@}
  host=${host%%:*}
  host=${host%.}
  case "$host" in
    x.com|www.x.com|mobile.x.com|twitter.com|www.twitter.com|mobile.twitter.com) ;;
    *) return 1 ;;
  esac
  [[ $path == */status/* ]] || return 1
  tail=${path#*/[sS][tT][aA][tT][uU][sS]/}
  printf '%s' "${tail%%[!0-9]*}"
}

# One log field: control bytes become spaces, cut to 512 characters.
field() {  # <text>
  local v
  v=$(printf '%s' "$1" | LC_ALL=C tr '\001-\037\177' ' ')
  printf '%s' "${v:0:512}"
}

refuse() {  # <tool> <link> <id>
  local home log cwd id=${3:-<id>}
  home=${FM_HOME:-}
  if [ -z "$home" ]; then
    home=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd -P) || home=
  fi
  if [ -n "$home" ]; then
    log="$home/data/xpost-pagereader-guard.log"
    cwd=$(printf '%s' "$PAYLOAD" | jq -r '.cwd // empty' 2>/dev/null) || cwd=
    { mkdir -p "$home/data" && printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        "$(field "$1")" "$(field "$2")" "$(field "$cwd")" >> "$log"; } 2>/dev/null
  fi
  jq -cn --arg r "X post pages refuse automated readers (HTTP 402). Read it with: curl -s https://api.fxtwitter.com/status/$id" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}

TOOL=$(printf '%s' "$PAYLOAD" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0
case "$TOOL" in
  WebFetch)
    URL=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.url // empty' 2>/dev/null) || exit 0
    if id=$(x_post_id "$URL"); then refuse "$TOOL" "$URL" "$id"; fi
    ;;
  Agent|Task)
    INPUT=$(printf '%s' "$PAYLOAD" | jq -r 'if .tool_input.subagent_type == "web-fetch" then .tool_input.prompt // empty else empty end' 2>/dev/null) || exit 0
    [ -n "$INPUT" ] || exit 0
    while IFS= read -r link; do
      if id=$(x_post_id "$link"); then refuse "$TOOL" "$link" "$id"; fi
    done < <(printf '%s\n' "$INPUT" | grep -oiE "(https?://)?[a-z0-9.-]+(:[0-9]+)?/[^[:space:]<>\"'\`()]*")
    ;;
esac
exit 0
