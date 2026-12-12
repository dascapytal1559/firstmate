#!/usr/bin/env bash
# PreToolUse credential seatbelt for a Firstmate main in a home signed in to
# T3 Code (docs/t3code-backend.md "Sign-in"), inert outside such a home.
#
# config/t3code-token is a full-access T3 credential that a T3 thread's
# transcript would keep. A Read or Grep naming that file, a Grep over this
# home's config directory, and a Bash command that names the file (except a lone ls,
# stat, test, chmod, rm, or file), or that hands a glob over config/ to a
# command that prints file contents (cat, head, tail, grep, and the like), is
# denied with the reason, unless it is one search that lists file names or
# counts matches, at most piped to `wc -l` or `head -<n>`
# (bin/fm-t3-token-command-policy.mjs). A
# glob character counts only inside the config/ path word itself. This is a
# guard against an agent's mistake, not a security boundary: anything the
# main can run can still read the file.
#
# Usage:
#   <PreToolUse JSON on stdin> | bin/fm-t3-main-pretool-check.sh [--claude]
#
# Scope: the real primary checkout (git-dir equals git-common-dir, as for
# bin/fm-cd-pretool-check.sh) of a home whose config holds t3code-token.
# Exit/output contract (the shape of bin/fm-cd-pretool-check.sh):
#   ALLOW or INERT - exit 0 and no output.
#   DENY - exit 2, a Claude-shaped deny object on stderr, and a Grok-shaped
#          deny object on stdout unless --claude was supplied.
#   FAIL OPEN - malformed or empty stdin, or missing jq.
# Only Claude registers this hook (.claude/settings.json).
set -u

CLAUDE_MODE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --claude) CLAUDE_MODE=1; shift ;;
    -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P) || exit 0
FM_ROOT=${FM_ROOT_OVERRIDE:-$(CDPATH='' cd -- "$SCRIPT_DIR/.." 2>/dev/null && pwd -P)} || exit 0
FM_HOME=${FM_HOME:-$FM_ROOT}
CONFIG=${FM_CONFIG_OVERRIDE:-$FM_HOME/config}
TOKEN="$CONFIG/t3code-token"

PAYLOAD=$(cat 2>/dev/null || true)
[ -e "$TOKEN" ] || [ -L "$TOKEN" ] || exit 0
[ -n "$PAYLOAD" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
[ -f "$FM_ROOT/AGENTS.md" ] && [ -d "$FM_ROOT/bin" ] || exit 0
GIT_DIR=$(git -C "$FM_ROOT" rev-parse --git-dir 2>/dev/null) || exit 0
GIT_COMMON_DIR=$(git -C "$FM_ROOT" rev-parse --git-common-dir 2>/dev/null) || exit 0
[ "$GIT_DIR" = "$GIT_COMMON_DIR" ] || exit 0

TOOL=$(printf '%s' "$PAYLOAD" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0
CMD=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.command // empty' 2>/dev/null) || CMD=
TARGET=$(printf '%s' "$PAYLOAD" | jq -r '(.tool_input.file_path // .tool_input.path // .tool_input.notebook_path // empty)' 2>/dev/null) || TARGET=
GLOB=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.glob // empty' 2>/dev/null) || GLOB=

deny() {  # <code> <reason>
  local detail escaped
  detail="[$1] $2"
  escaped=$(printf '%s' "$detail" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' ')
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"},"systemMessage":"%s"}\n' "$escaped" >&2
  [ "$CLAUDE_MODE" -eq 1 ] || printf '{"decision":"deny","reason":"%s"}\n' "$escaped"
  exit 2
}

TOKEN_REASON="config/t3code-token is the T3 credential; printing it would keep a full-access credential in this thread's transcript. Read the config files you need by their own names, and check the credential with bin/fm-t3-mcp.mjs status, which never prints it."
CONFIG_P=$(CDPATH='' cd -P -- "$CONFIG" 2>/dev/null && pwd -P) || CONFIG_P=
is_config_dir() {  # <path>: this home's config folder, an absolute path compared physically
  case "${1%/}" in
    config|./config|"$CONFIG"|"$FM_HOME/config") return 0 ;;
    /*/config) [ -n "$CONFIG_P" ] && [ "$(CDPATH='' cd -P -- "$1" 2>/dev/null && pwd -P)" = "$CONFIG_P" ] && return 0 ;;
  esac
  return 1
}

case "$TOOL" in
  Bash) ;;
  Grep)
    case "$TARGET$GLOB" in *t3code-token*) deny t3-token "$TOKEN_REASON" ;; esac
    if [ -n "$TARGET" ] && is_config_dir "$TARGET"; then
      deny t3-token "$TOKEN_REASON"
    fi
    exit 0
    ;;
  *)
    case "$TARGET" in *t3code-token) deny t3-token "$TOKEN_REASON" ;; esac
    exit 0
    ;;
esac

[ -n "$CMD" ] || exit 0
# A command the checks below would refuse still passes when it is one search
# that lists file names or counts matches, at most piped to `wc -l` or
# `head -<n>` (bin/fm-t3-token-command-policy.mjs owns that decision); without
# node or the policy, the refusal stands.
POLICY="$SCRIPT_DIR/fm-t3-token-command-policy.mjs"
deny_command() {
  if [ -f "$POLICY" ] && command -v node >/dev/null 2>&1 &&
    [ "$(node "$POLICY" --command "$CMD" 2>/dev/null)" = list-only ]; then
    exit 0
  fi
  deny t3-token "$TOKEN_REASON"
}
# Quote and escape bytes removed so a quoted path still reads as one word.
PLAIN=$CMD
PLAIN=${PLAIN//\\/}
PLAIN=${PLAIN//\"/}
PLAIN=${PLAIN//\'/}
case "$PLAIN" in
  *t3code-token*)
    case "$PLAIN" in
      *[\;\|\&\`\<\>]*|*\$\(*) deny_command ;;
    esac
    case "$PLAIN" in
      ls\ *|stat\ *|test\ *|'[ '*|chmod\ *|rm\ *|file\ *) exit 0 ;;
    esac
    deny_command
    ;;
esac
READER_RE='(^|[[:space:];|&(`])(cat|head|tail|less|more|bat|tac|nl|strings|xxd|od|hexdump|base64|grep|egrep|fgrep|rg|ag|sed|awk|gawk|jq|cut|paste|column|diff|cmp|python3?|node|perl|ruby|tee)([[:space:]]|$)'
if printf '%s' "$PLAIN" | grep -Eq "$READER_RE"; then
  # A glob character counts only inside the config/ path word itself, so a
  # bracket after it, such as a Python subscript on a named file, is not one;
  # the word may open an argument list, as in glob.glob('config/*').
  if printf '%s' "$PLAIN" | grep -Eq '(^|[[:space:]=(,])([^[:space:]]*/)?config/[]_$[:alnum:].~@%+:/{},*?[-]*[]*?[]'; then
    deny_command
  fi
  if printf '%s' "$PLAIN" | grep -Eq '(^|[[:space:];|&(`])((grep|egrep|fgrep)([[:space:]][^;|&]*)?[[:space:]](-[[:alnum:]]*[rR][[:alnum:]]*|--recursive|--dereference-recursive|--directories=recurse|-d[[:space:]]*recurse)|rg|ag)([[:space:]]|$)'; then
    # A recursive grep, or rg or ag (which search a folder by default), is
    # denied only over this home's own config folder, named
    # by a spelling of the home or of the working directory (the home is
    # derived here, never hard-coded), or through a parent step this guard
    # cannot resolve; git's own "config" subcommand and other folders named
    # config pass.
    NO_GIT_CONFIG=$(printf '%s' "$PLAIN" | sed -E 's/(^|[^[:alnum:]_.-])git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+config([[:space:]]|$)/\1 /g')
    PREFIX_RE="\\./|([^[:space:]]*/)?\\.\\./|\\\$\\{?(FM_HOME|PWD)\\}?/|\\\$\\(pwd\\)/"
    case "$FM_HOME" in "${HOME:-/nonexistent}"/*) PREFIX_RE="$PREFIX_RE|(~|\\\$\\{?HOME\\}?)/$(printf '%s' "${FM_HOME#"$HOME"/}" | sed -e 's/[][\.*^$+?(){}|]/\\&/g')/" ;; esac
    if printf '%s' "$NO_GIT_CONFIG" | grep -Eq "(^|[[:space:]])($PREFIX_RE)?config/?([[:space:];|&)]|\$)"; then
      deny_command
    fi
    # An absolute path is resolved, so any spelling of the home (a symlinked
    # parent, the logical or the physical path) is recognised.
    while IFS= read -r WORD; do
      case "$WORD" in /*) is_config_dir "$WORD" && deny_command ;; esac
    done <<EOF_WORDS
$(printf '%s' "$NO_GIT_CONFIG" | tr -s ' \t;|&)' '\n')
EOF_WORDS
  fi
fi
exit 0
