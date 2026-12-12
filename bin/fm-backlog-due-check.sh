#!/usr/bin/env bash
# fm-backlog-due-check.sh - wake firstmate when a queued backlog item's date has
# passed and nobody has started it.
#
# Usage:
#   fm-backlog-due-check.sh [check] [--today YYYY-MM-DD]
#   fm-backlog-due-check.sh list [--today YYYY-MM-DD]
#   fm-backlog-due-check.sh arm
#   fm-backlog-due-check.sh disarm
#   fm-backlog-due-check.sh --help
#
# An item's date is its structured `hold-until` field, read through
# bin/fm-tasks-axi.sh and never from title or note text. The date arrives at
# local midnight, when tasks-axi itself ends the hold. An item is overdue when
# it is still queued (not in flight, not done), its date has arrived, nothing it
# is blocked by is unfinished, and it is not one of the captain's own:
#   - a captain call (row kind `captain` or hold kind `captain`) is left out,
#     because the captain's waiting list already shows a call whose put-off
#     date has come (bin/fm-hold-count-lib.sh "put-off");
#   - a parked row (hold kind `parked`) is the captain's parked pile;
#   - an idea (row kind `idea`) is never dispatched.
# Every other dated row counts: a time gate (hold kind `future`), an external
# wait with a recheck date, and a dated row with no hold kind. A blocked row
# falls due once its blocker finishes, so its wake comes when it can start.
#
# check  The watcher's standing check once armed (and runnable by hand). Prints
#        one line naming each item that became overdue since the last check,
#        with its date, and nothing when there is none. Each (item, date)
#        pair is reported once: state/.backlog-due keeps the pairs still
#        overdue, so a row that is started, done or re-dated drops out and a
#        new date reports again. When an item named in config/backlog-due-start
#        becomes overdue, its command is started as firstmate's own detached
#        job (bin/fm-job.sh start --firstmate), whose end arrives as its own
#        wake, and the line names the job or says why it could not start. A
#        backlog that cannot be read is reported once per distinct error
#        (state/.backlog-due-error) and changes nothing else.
# list   Read-only: print every overdue item, one per line, tab-separated:
#        id, date, kind, repo, title.
# arm    Write state/backlog-due.check.sh and bind its bytes with
#        bin/fm-check-register.sh, so the watcher runs `check` on its normal
#        cadence. Refuses a malformed config/backlog-due-start.
# disarm Retire the check with bin/fm-check-unregister.sh and remove its
#        records.
#
# --today pins the local date (for replaying a past backlog; with
# FM_DATA_OVERRIDE naming a folder that holds that backlog.md and
# FM_STATE_OVERRIDE naming a scratch state folder).
#
# config/backlog-due-start (optional, local, gitignored): one item per line,
# `<item-id> <command>`; blank lines and `#` comments are ignored. The command
# runs under `bash -c` in FM_HOME with the item id as $1 and its date as $2.
# It is started only when its item becomes overdue, once per date.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
START_CONFIG="$CONFIG/backlog-due-start"
CHECK_ID=backlog-due
CHECK_SHIM="$STATE/$CHECK_ID.check.sh"
LEDGER="$STATE/.backlog-due"
ERROR_RECORD="$STATE/.backlog-due-error"
READ_TIMEOUT_SECS=${FM_BACKLOG_DUE_READ_TIMEOUT_SECS:-20}
JOB_TIMEOUT_SECS=${FM_BACKLOG_DUE_JOB_TIMEOUT_SECS:-10800}
FIELDS='id,state,kind,repo,title,hold_kind,hold_until,blocked'

# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
}

die_usage() {
  printf 'fm-backlog-due-check: %s\n' "$1" >&2
  usage >&2
  exit 2
}

valid_date() {
  [[ $1 =~ ^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$ ]]
}

# The overdue rows of the queued backlog as of <today>, one per line:
# id TAB date TAB kind TAB repo TAB title, sorted by date then id. Returns 1
# with the reason on stdout when the backlog cannot be read or its shape is not
# the one this parser knows, so a changed tasks-axi is reported, not silent.
overdue_rows() {  # <today>
  local today=$1 out rows errfile why rc=0
  errfile=$(mktemp "${TMPDIR:-/tmp}/fm-backlog-due.XXXXXX") || { printf 'backlog read failed: no scratch file\n'; return 1; }
  out=$(fm_run_timed "$READ_TIMEOUT_SECS" env FM_HOME="$FM_HOME" \
    "$SCRIPT_DIR/fm-tasks-axi.sh" list --state queued --fields hold_kind,hold_until,blocked 2>"$errfile") || rc=$?
  if [ "$rc" -ne 0 ]; then
    why=$(head -n 1 "$errfile")
    rm -f "$errfile"
    printf 'backlog read failed (exit %s): %s\n' "$rc" "${why:-$(printf '%s' "$out" | head -n 1)}"
    return 1
  fi
  rows=$(printf '%s\n' "$out" | awk -F, -v today="$today" -v fields="$FIELDS" '
    function unq(s) { sub(/^ +/, "", s); if (s ~ /^".*"$/) s = substr(s, 2, length(s) - 2); return s }
    /^count: 0$/ { empty = 1 }
    /^tasks\[[0-9]+\]\{/ {
      header = $0
      want = $0; sub(/^tasks\[/, "", want); sub(/\].*/, "", want)
      got = $0; sub(/^[^{]*\{/, "", got); sub(/\}:$/, "", got)
      if (got != fields) { print "backlog list has unknown columns: " got > "/dev/stderr"; bad = 1; exit }
      table = 1
      next
    }
    table && !/^  [^ ]/ { table = 0 }
    table {
      rows++
      id = unq($1); state = unq($2); kind = unq($3); repo = unq($4)
      blocked = unq($NF); until = unq($(NF - 1)); hkind = unq($(NF - 2))
      title = $5; for (i = 6; i <= NF - 3; i++) title = title "," $i
      title = unq(title); sub(/\\n.*/, "", title)
      if (state != "queued" || kind == "captain" || kind == "idea") next
      if (hkind == "captain" || hkind == "parked" || blocked != "no") next
      if (until !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ || until > today) next
      printf "%s\t%s\t%s\t%s\t%s\n", id, until, kind, repo, title
    }
    END {
      if (bad) exit 1
      if (header == "" && !empty) { print "backlog list printed no task table" > "/dev/stderr"; exit 1 }
      if (rows != want + 0) { print "backlog list showed " rows " of " want " rows" > "/dev/stderr"; exit 1 }
    }
  ' 2>"$errfile") || rc=$?
  why=$(head -n 1 "$errfile")
  rm -f "$errfile"
  if [ "$rc" -ne 0 ]; then
    printf '%s\n' "${why:-backlog list could not be parsed (awk exit $rc)}"
    return 1
  fi
  [ -z "$rows" ] || printf '%s\n' "$rows" | sort -t "$(printf '\t')" -k2,2 -k1,1
}

local_today() {
  date +%Y-%m-%d
}

# The command config/backlog-due-start names for <id>, or nothing. Returns 1
# when the item's line has no command.
start_command() {  # <id>
  local id=$1 line key rest
  [ -f "$START_CONFIG" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line#"${line%%[![:space:]]*}"}"
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%%[[:space:]]*}
    [ "$key" = "$id" ] || continue
    rest=${line#"$key"}
    rest="${rest#"${rest%%[![:space:]]*}"}"
    [ -n "$rest" ] || return 1
    printf '%s\n' "$rest"
    return 0
  done < "$START_CONFIG"
}

# A config/backlog-due-start that `arm` accepts: every line a comment, blank, or
# a valid item id followed by a command. Prints the first bad line's number.
start_config_valid() {
  local line n=0 key rest
  [ -f "$START_CONFIG" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="${line#"${line%%[![:space:]]*}"}"
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%%[[:space:]]*}
    rest=${line#"$key"}
    rest="${rest#"${rest%%[![:space:]]*}"}"
    if ! fm_pr_task_id_valid "$key" || [ -z "$rest" ]; then
      printf '%s\n' "$n"
      return 1
    fi
  done < "$START_CONFIG"
}

write_atomic() {  # <file> <content>
  local tmp
  tmp=$(mktemp "$STATE/.backlog-due.XXXXXX") || return 1
  if ! printf '%s' "$2" > "$tmp" || ! mv -f -- "$tmp" "$1"; then
    rm -f -- "$tmp"
    return 1
  fi
}

# Start <id>'s configured command as firstmate's own job; prints the clause the
# wake line carries.
start_job() {  # <id> <date> <command>
  local id=$1 due=$2 cmd=$3 out job
  if out=$(env FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-job.sh" start --firstmate \
      --timeout "$JOB_TIMEOUT_SECS" --cwd "$FM_HOME" -- \
      bash -c "$cmd" "fm-backlog-due:$id" "$id" "$due" 2>&1 </dev/null); then
    job=$(printf '%s\n' "$out" | sed -n 's/^job: //p' | head -n 1)
    printf "started %s's job %s (bin/fm-job.sh status --firstmate %s)" "$id" "$job" "$job"
  else
    printf "could not start %s's job: %s" "$id" "$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
  fi
}

action_check() {
  local today=$1 rows rc=0 old='' kept='' fresh='' id due cmd msg='' starts='' err
  mkdir -p "$STATE" || return 1
  rows=$(overdue_rows "$today") || rc=$?
  if [ "$rc" -ne 0 ]; then
    err=$rows
    if [ "$(cat "$ERROR_RECORD" 2>/dev/null || true)" != "$err" ]; then
      write_atomic "$ERROR_RECORD" "$err" || return 1
      printf 'overdue check could not read the backlog: %s\n' "$err"
    fi
    return 0
  fi
  rm -f -- "$ERROR_RECORD"
  [ ! -f "$LEDGER" ] || old=$(cat "$LEDGER") || return 1
  while IFS=$'\t' read -r id due _; do
    [ -n "$id" ] || continue
    kept="$kept$id"$'\t'"$due"$'\n'
    case $'\n'"$old"$'\n' in *$'\n'"$id"$'\t'"$due"$'\n'*) continue ;; esac
    fresh="$fresh$id"$'\t'"$due"$'\n'
  done <<EOF
$rows
EOF
  # The ledger is written before any job starts, so a failed write can never
  # start the same job twice; a failed start is named in the line instead.
  write_atomic "$LEDGER" "$kept" || return 1
  [ -n "$fresh" ] || return 0
  while IFS=$'\t' read -r id due; do
    [ -n "$id" ] || continue
    msg="${msg:+$msg, }$id (due $due)"
    if cmd=$(start_command "$id"); then
      [ -z "$cmd" ] || starts="${starts:+$starts; }$(start_job "$id" "$due" "$cmd")"
    else
      starts="${starts:+$starts; }could not start $id's job: its config/backlog-due-start line has no command"
    fi
  done <<EOF
$fresh
EOF
  printf 'overdue, date passed and not started: %s%s; bin/fm-backlog-due-check.sh list shows each\n' \
    "$msg" "${starts:+; $starts}"
}

action_list() {
  local rows
  rows=$(overdue_rows "$1") || { printf 'fm-backlog-due-check: %s\n' "$rows" >&2; return 1; }
  [ -z "$rows" ] || printf '%s\n' "$rows"
}

action_arm() {
  local home bad tmp
  if ! bad=$(start_config_valid); then
    printf 'fm-backlog-due-check: %s line %s is not "<item-id> <command>"\n' "$START_CONFIG" "$bad" >&2
    return 1
  fi
  home=$(cd "$FM_HOME" 2>/dev/null && pwd -P) || {
    printf 'fm-backlog-due-check: cannot resolve FM_HOME %s\n' "$FM_HOME" >&2
    return 1
  }
  mkdir -p "$STATE" || return 1
  [ ! -L "$CHECK_SHIM" ] || { printf 'fm-backlog-due-check: %s is a symlink\n' "$CHECK_SHIM" >&2; return 1; }
  tmp=$(umask 077; mktemp "$STATE/.backlog-due-check.XXXXXX") || return 1
  if ! printf '%s\n' \
      '#!/usr/bin/env bash' \
      '# Written by bin/fm-backlog-due-check.sh arm: overdue backlog items wake firstmate.' \
      "export FM_HOME=$(printf '%q' "$home")" \
      "exec $(printf '%q' "$SCRIPT_DIR/fm-backlog-due-check.sh") check" > "$tmp" \
    || ! chmod 0700 "$tmp" || ! mv -f -- "$tmp" "$CHECK_SHIM"; then
    rm -f -- "$tmp"
    printf 'fm-backlog-due-check: could not write %s\n' "$CHECK_SHIM" >&2
    return 1
  fi
  if ! FM_HOME="$home" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-register.sh" "$CHECK_ID" >/dev/null; then
    rm -f -- "$CHECK_SHIM"
    printf 'fm-backlog-due-check: could not register %s\n' "$CHECK_SHIM" >&2
    return 1
  fi
  printf 'armed: state/%s.check.sh\n' "$CHECK_ID"
}

action_disarm() {
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-unregister.sh" "$CHECK_ID" >/dev/null || return 1
  rm -f -- "$LEDGER" "$ERROR_RECORD"
  printf 'disarmed: state/%s.check.sh\n' "$CHECK_ID"
}

ACTION=check
case "${1:-}" in
  check|list|arm|disarm) ACTION=$1; shift ;;
  -h|--help) usage; exit 0 ;;
  '') ;;
  --today) ;;
  *) die_usage "unknown action: $1" ;;
esac
TODAY=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --today)
      [ "$#" -ge 2 ] || die_usage "--today needs a date"
      TODAY=$2
      shift 2
      ;;
    *) die_usage "unknown argument: $1" ;;
  esac
done
if [ -n "$TODAY" ]; then
  valid_date "$TODAY" || die_usage "--today is not a YYYY-MM-DD date: $TODAY"
  case "$ACTION" in check|list) ;; *) die_usage "--today applies to check and list only" ;; esac
else
  TODAY=$(local_today)
fi

case "$ACTION" in
  check) action_check "$TODAY" ;;
  list) action_list "$TODAY" ;;
  arm) action_arm ;;
  disarm) action_disarm ;;
esac
