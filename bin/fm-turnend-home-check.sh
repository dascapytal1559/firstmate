#!/usr/bin/env bash
# fm-turnend-home-check.sh - Claude Stop hook (fork) that lets a home refuse a
# primary session's turn end for a reason only that home can judge.
#
# Opt in by installing an executable config/turnend-check in the home. Absent
# means off. docs/configuration.md "Turn-end home check" owns that gate; this
# header owns the check's contract, the budget, the state file, and the
# block message.
#
# The check runs with no arguments and no stdin, FM_HOME, FM_STATE_OVERRIDE and
# FM_CONFIG_OVERRIDE set to this home, bounded by FM_TURNEND_HOME_CHECK_TIMEOUT
# seconds (default 10):
#   exit 0                 the turn may end;
#   exit 3, stdout reason  the turn must not end yet: the hook prints one Claude
#                          block decision whose reason is that text, prefixed
#                          "fm-turnend-home-check:";
#   anything else          (a crash, the bound, an exit 3 with no text) lets the
#                          turn end, so a broken check never holds a session.
# At most FM_TURNEND_HOME_CHECK_BUDGET (default 3) blocks in a row per session,
# kept in state/.turnend-home-check.json and cleared by any stop the check
# allows; past it the stop is allowed, well below Claude Code's own
# 8-consecutive-block override, so the session can always end its turn.
#
# Silent (exit 0, no output) for a Cursor payload, for Grok, for the
# supervision branch (FM_SUPERVISION_ACTOR=branch), in a marked secondmate
# home, outside a plain primary checkout, and on any unreadable payload,
# missing jq, or state-write failure. FM_TURNEND_HOME_CHECK_CMD overrides the
# check's path for tests.
set -u
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# shellcheck source=bin/fm-primary-scope-lib.sh
. "$SCRIPT_DIR/fm-primary-scope-lib.sh" || exit 0
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh" || exit 0

usage() {
  cat <<'EOF'
usage: fm-turnend-home-check.sh

Claude Stop hook. Reads the hook payload on stdin.
Install an executable config/turnend-check to enable it. See the script header.
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") ;;
  *) usage >&2; exit 2 ;;
esac

[ -z "${GROK_AGENT:-}${GROK_HOOK_EVENT:-}" ] || exit 0
[ "${FM_SUPERVISION_ACTOR:-}" != branch ] || exit 0
if [ -t 0 ]; then
  usage
  exit 0
fi

payload=$(cat || true)
[ -n "$payload" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
jq -e . >/dev/null 2>&1 <<<"$payload" || exit 0
cursor=$(jq -r '.cursor_version // .cursorVersion // empty' <<<"$payload" 2>/dev/null || true)
[ -z "$cursor" ] || exit 0
sid=$(jq -r '.session_id // .sessionId // empty' <<<"$payload" 2>/dev/null || true)
[ -n "$sid" ] || sid=session

fm_primary_scope_matches "$FM_ROOT" "$STATE" || exit 0
fm_root_is_secondmate_home "$FM_ROOT" && exit 0
check=${FM_TURNEND_HOME_CHECK_CMD:-$CONFIG/turnend-check}
[ -f "$check" ] && [ -x "$check" ] || exit 0

timeout=${FM_TURNEND_HOME_CHECK_TIMEOUT:-10}
case "$timeout" in ''|*[!0-9]*|0) timeout=10 ;; esac
budget=${FM_TURNEND_HOME_CHECK_BUDGET:-3}
case "$budget" in ''|*[!0-9]*|0) budget=3 ;; esac
[ "$budget" -le 7 ] || budget=7

export FM_HOME FM_STATE_OVERRIDE="$STATE" FM_CONFIG_OVERRIDE="$CONFIG"
rc=0
reason=$(fm_run_timed "$timeout" "$check" </dev/null 2>/dev/null) || rc=$?
reason=$(printf '%s' "$reason" | tr '\n' ' ' | sed 's/[[:space:]]*$//')

state_path="$STATE/.turnend-home-check.json"
blocks='{}'
if [ -f "$state_path" ]; then
  blocks=$(jq -c 'if type == "object" then . else {} end' "$state_path" 2>/dev/null || echo '{}')
fi
count=$(jq -r --arg sid "$sid" '.[$sid] // 0 | if type == "number" then . else 0 end' <<<"$blocks" 2>/dev/null || echo 0)
case "$count" in ''|*[!0-9]*) count=0 ;; esac

block=0
if [ "$rc" -eq 3 ] && [ -n "$reason" ] && [ "$count" -lt "$budget" ]; then
  block=1
  blocks=$(jq -c --arg sid "$sid" --argjson n "$((count + 1))" '.[$sid] = $n' <<<"$blocks") || exit 0
elif [ "$rc" -ne 3 ] || [ -z "$reason" ]; then
  blocks=$(jq -c --arg sid "$sid" 'del(.[$sid])' <<<"$blocks") || exit 0
fi
# An exhausted budget keeps its count, so the stop it allows does not restart
# the run of blocks; the next stop the check itself allows clears it.

tmp=$(mktemp "$STATE/.turnend-home-check.json.XXXXXX") || exit 0
if ! { printf '%s\n' "$blocks" > "$tmp" && mv -f "$tmp" "$state_path"; }; then
  rm -f "$tmp"
  exit 0
fi

if [ "$block" -eq 1 ]; then
  jq -nc --arg reason "fm-turnend-home-check: $reason" '{decision:"block", reason:$reason}'
fi
exit 0
