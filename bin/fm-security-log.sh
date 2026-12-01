#!/usr/bin/env bash
# fm-security-log.sh - append one row to this home's security log.
#
# Usage:
#   fm-security-log.sh [--date YYYY-MM-DD] <kind> <what and where> <caught by> <done>
#   fm-security-log.sh --help
#
# For workers and firstmate: a worker that stops on outside text trying to
# steer it writes an "injection" row; firstmate writes "review" rows for a
# skill, MCP server, hook or prompt it reviewed, "tripwire" rows for a decoy
# alert, and so on. --date records an event found after the day it happened.
# The log's place, columns and kinds are owned by bin/fm-security-log-lib.sh;
# scripts that write rows source that library directly.
#
# Exit status: 0 when the row was written, 1 when the log cannot be written,
# 2 on a usage error (an unknown kind, an empty cell, a malformed date).
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export FM_HOME
# shellcheck source=bin/fm-security-log-lib.sh
. "$SCRIPT_DIR/fm-security-log-lib.sh"

day=''
case "${1:-}" in
  -h|--help) sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
  --date) [ $# -ge 2 ] || { echo "fm-security-log: --date needs a value" >&2; exit 2; }; day=$2; shift 2 ;;
esac
[ $# -eq 4 ] || { echo "usage: fm-security-log.sh [--date YYYY-MM-DD] <kind> <what and where> <caught by> <done>" >&2; exit 2; }
fm_security_log_append "$1" "$2" "$3" "$4" "$day"
status=$?
[ "$status" -ne 1 ] || echo "fm-security-log: could not write $(fm_security_log_path)" >&2
exit "$status"
