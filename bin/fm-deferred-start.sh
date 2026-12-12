#!/usr/bin/env bash
# fm-deferred-start.sh - a start the away worker limit refused, recorded so it
# runs by itself once a worker stops, or is dropped at its start-by time.
#
# Usage:
#   fm-deferred-start.sh record <task> --cwd <dir> [--start-by <epoch>] [--reason <text>] -- <fm-spawn args...>
#   fm-deferred-start.sh run <task>
#   fm-deferred-start.sh due
#   fm-deferred-start.sh list
#   fm-deferred-start.sh expired [--since <epoch>]
#   fm-deferred-start.sh requeue <task>
#   fm-deferred-start.sh forget <task>
#   fm-deferred-start.sh start-by <HH:MM | YYYY-MM-DDTHH:MMZ>
#
# bin/fm-spawn.sh refuses a fresh ordinary start while an away record stands
# and the home already has its limit of workers working (bin/fm-afk-contract.sh
# SPEND CAP owns the limit and the count). It then runs `record` with its own
# arguments, prints one `deferred:` line, and exits 75 with nothing leased or
# launched, so the backlog item stays queued and this entry is the one copy of
# the start main decided on.
#
# record writes state/deferred-starts/queue/<task>: queued=, start_by=, cwd=,
#   reason=, fired=, and one arg= line per fm-spawn argument (an argument
#   holding a newline is refused). Recording a start that is already recorded
#   keeps its first queued and start_by times and clears fired and warned, so a
#   deadline never moves later and a refused retry is due again. It writes
#   state/deferred-start.check.sh and registers it with the watcher while any
#   entry exists, exactly as bin/fm-size.sh's queue does.
# due (the check, every watcher check sweep): drops each entry whose start-by
#   time has passed, or whose backlog item is done, into
#   state/deferred-starts/expired/<task> (with expired= and why=, the reason it
#   never started, ending "its backlog item stays queued" only when the backlog
#   reads the item as queued), printing one line for it in every
#   posture, so a dropped start is never silent: away, the supervisor reports
#   it, and the return brief (bin/fm-afk-return.sh) leads with it. An entry
#   still not started FM_DEFERRED_START_WARN_SECONDS (default 1800) before its
#   start-by time gets one warning line naming why (the unfinished item its
#   backlog item is blocked by, a hold, fm-spawn deferring it again, an
#   announcement nothing acted on, or no free slot), stamped warned= so it is
#   said once. It then
#   prints one `deferred start <task>: ...` line, oldest entry first, for each
#   entry there is room for: with an away record, the limit minus the workers
#   working minus the entries already fired within the last
#   FM_DEFERRED_START_REFIRE_SECONDS (default 1800); without one, every entry.
#   An entry stamped redeferred= (fm-spawn deferred it again with nothing
#   launched) takes no room and is announced only after every entry not so
#   stamped, so a start that can launch is never held back by one that cannot.
#   Announcing an entry clears its redeferred= stamp, so the announcement holds
#   room in its window like any other.
#   An entry whose backlog item the backlog reads as not dispatchable yet (not
#   queued, held, or blocked by an item it depends on) waits without taking
#   room, so main may also record a start it has decided but that must follow
#   other work, such as a nightly review behind its upstream merge, and it runs
#   once that work is done; a home without the backlog gate leaves that to
#   fm-spawn.
#   A printed entry is stamped fired= so it is not printed again until that
#   window passes. It retires the check once no entry is left and prunes
#   expired records older than 14 days.
# run executes the recorded fm-spawn arguments exactly, from the recorded
#   directory, after stamping fired=. Only one run of a task proceeds at a
#   time (state/deferred-starts/run-<task>.lock, held until fm-spawn returns);
#   a second run meanwhile exits 1 without touching the entry. A start that launched leaves no entry
#   (fm-spawn forgets it). A start fm-spawn defers again with nothing launched
#   (exit 75: the away limit, which records it anew, project or lane capacity,
#   or another operation holding the task set; exit 76: no account has room)
#   keeps its entry and exits 75; an entry still stamped fired= (any reason but
#   the away limit) is also stamped redeferred= and is announced again after
#   the refire window. The stamp goes when the start launches, is announced
#   again, or is recorded anew. Any other refusal moves the entry to the
#   expired records with why, as in due, and exits with fm-spawn's status, so
#   a broken start is reported once rather than retried all night. Exit 75
#   always means the entry is still recorded. An entry past its start-by time
#   is dropped as in due and exits 1.
# list prints each entry on one line; expired prints `<task>\t<expired>\t
#   <start_by>\t<queued>\t<why>` rows, with --since only those that expired
#   then or later; forget removes an entry (fm-spawn runs it after every fresh
#   launch).
# requeue puts a dropped start back as it was recorded, its start-by time
#   included, so `run` can try it again (bin/fm-night.sh retries a bedtime item
#   this way). A start still recorded is left as it is; exit 1 when the task
#   has no dropped start either.
# start-by prints the epoch of a start-by time: HH:MM is its next local
#   occurrence after now, and a UTC ISO time must be in the future; anything
#   else exits 2.
#
# Every entry write holds state/deferred-starts/lock. Output on stdout; errors
# on stderr. Exit 0 on success, 2 on a usage error.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DIR="$STATE/deferred-starts"
QUEUE_DIR="$DIR/queue"
EXPIRED_DIR="$DIR/expired"
LOCK="$DIR/lock"
CHECK_ID=deferred-start
CHECK_SCRIPT="$STATE/$CHECK_ID.check.sh"
DEFER_EXIT=75
SIZING_EXIT=76
REFIRE=${FM_DEFERRED_START_REFIRE_SECONDS:-1800}
WARN=${FM_DEFERRED_START_WARN_SECONDS:-1800}
EXPIRED_KEEP=$((14 * 86400))

# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"

die() { printf 'error: %s\n' "$1" >&2; exit 2; }
usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}
now() { printf '%s' "${FM_DEFERRED_START_NOW:-$(date +%s)}"; }
entry_get() {  # <file> <key>: the last <key>= value
  [ -f "$1" ] || return 0
  awk -v k="$2=" 'index($0, k) == 1 { v = substr($0, length(k) + 1) } END { printf "%s", v }' "$1"
}
local_time() {  # <epoch>
  date -r "$1" '+%Y-%m-%d %H:%M' 2>/dev/null || date -d "@$1" '+%Y-%m-%d %H:%M' 2>/dev/null || printf '%s' "$1"
}
valid_task() {
  case "$1" in ''|.*|*/*|*[!A-Za-z0-9._-]*) return 1 ;; esac
}

lock_take() {
  mkdir -p "$DIR" || return 1
  fm_lock_acquire_wait_max "$LOCK" 20
}
lock_drop() { fm_lock_release "$LOCK" || true; }

# Write <file> from stdin by rename, so a reader never sees half an entry.
write_file() {  # <file>
  local tmp
  mkdir -p "$(dirname "$1")" || return 1
  tmp=$(mktemp "$(dirname "$1")/.entry.XXXXXX") || return 1
  if ! cat > "$tmp" || ! mv -f "$tmp" "$1"; then
    rm -f "$tmp"
    return 1
  fi
}

set_key() {  # <entry> <key> <value>
  { grep -v "^$2=" "$1"; printf '%s=%s\n' "$2" "$3"; } | write_file "$1"
}
set_fired() { set_key "$1" fired "$2"; }  # <entry> <epoch|empty>

ensure_check_script() {
  local tmp
  tmp=$(umask 077; mktemp "$STATE/.fm-deferred-start-check.XXXXXX") || return 1
  if ! {
    printf '#!/usr/bin/env bash\n'
    printf '# Written by bin/fm-deferred-start.sh: wakes the supervisor when a recorded start has room.\n'
    printf 'FM_HOME=%q FM_STATE_OVERRIDE=%q exec %q due\n' "$FM_HOME" "$STATE" "$SCRIPT_DIR/fm-deferred-start.sh"
  } > "$tmp" || ! chmod 0700 "$tmp" || ! mv -f -- "$tmp" "$CHECK_SCRIPT"; then
    rm -f -- "$tmp"
    return 1
  fi
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-register.sh" "$CHECK_ID" >/dev/null
}

retire_check_if_idle() {  # caller holds the lock
  [ -e "$CHECK_SCRIPT" ] || return 0
  [ -z "$(ls -A "$QUEUE_DIR" 2>/dev/null)" ] || return 0
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-unregister.sh" "$CHECK_ID" >/dev/null \
    || echo "warning: could not retire $CHECK_SCRIPT" >&2
}

# Move <task>'s entry to the expired records with why it never started, and
# print its one line; caller holds the lock. <when> is when it was dropped,
# and defaults to its start-by time.
expire_entry() {  # <task> <now> <why> [<when>]
  local f="$QUEUE_DIR/$1" when=${4:-} why
  [ -n "$when" ] || when="at its start-by time $(local_time "$(entry_get "$f" start_by)")"
  why="$3$(item_queued_note "$1")"
  printf 'deferred start %s: dropped %s, because %s\n' "$1" "$when" "$why"
  { cat "$f"; printf 'expired=%s\nwhy=%s\n' "$2" "$why"; } | write_file "$EXPIRED_DIR/$1" || {
    echo "warning: could not drop the start of $1" >&2
    return 1
  }
  rm -f "$f"
}

# Set ITEM_STATE to <task>'s backlog item as "<state> <held> <blocked>", or
# to nothing when the backlog cannot say.
entry_item_probe() {  # <task>
  local applies=0
  ITEM_STATE=
  if ! command -v fm_backlog_row_probe >/dev/null 2>&1; then
    # shellcheck source=bin/fm-tasks-axi-lib.sh
    . "$SCRIPT_DIR/fm-tasks-axi-lib.sh" || return 0
    # shellcheck source=bin/fm-backlog-transition-lib.sh
    . "$SCRIPT_DIR/fm-backlog-transition-lib.sh" || return 0
  fi
  fm_backlog_transition_applies "$CONFIG" "$DATA" ship || applies=$?
  [ "$applies" -eq 0 ] || return 0
  fm_backlog_row_probe "$DATA" "$1" || return 0
  ITEM_STATE=$FM_BACKLOG_ROW_STATE
}

# 0 unless the backlog reads <task>'s item as not dispatchable yet; any
# reading it cannot make is left to fm-spawn's own gate.
entry_dispatchable() {  # <task>
  entry_item_probe "$1"
  [ -z "$ITEM_STATE" ] || [ "$ITEM_STATE" = "queued no no" ]
}

# "; its backlog item stays queued" when the backlog reads <task>'s item as
# queued, else nothing.
item_queued_note() {  # <task>
  entry_item_probe "$1"
  case "$ITEM_STATE" in queued\ *) printf '; its backlog item stays queued' ;; esac
}

# Why <task>'s recorded start has not run, as one phrase: what its backlog item
# still waits on, else fm-spawn deferring it again, else an announcement
# nothing acted on, else a full away limit.
wait_reason() {  # <task> <entry-file> <away-limit-full 0|1>
  local state held blocked fired redeferred
  FM_BACKLOG_ROW_RESULT=
  if ! entry_dispatchable "$1"; then
    read -r state held blocked <<EOF
$ITEM_STATE
EOF
    if [ "$blocked" = yes ]; then
      printf 'its backlog item is still blocked by %s' "${FM_BACKLOG_ROW_BLOCKED_BY:-unfinished work}"
    elif [ "$held" = yes ]; then
      printf 'its backlog item is held'
    elif [ "$state" = 'done' ]; then
      printf 'its backlog item is done'
    else
      printf 'its backlog item is %s, not queued' "$state"
    fi
    return 0
  fi
  redeferred=$(entry_get "$2" redeferred)
  fired=$(entry_get "$2" fired)
  if [ -n "$redeferred" ]; then
    printf 'fm-spawn deferred it again at %s with nothing launched (its project or lane was full, another operation held the task set, or no account had room)' "$(local_time "$redeferred")"
  elif [ -n "$fired" ]; then
    printf 'it was announced at %s but nothing started it' "$(local_time "$fired")"
  elif [ "$3" -eq 1 ]; then
    printf 'no worker slot opened under the away limit'
  else
    printf 'nothing started it'
  fi
}

# 1 when an away limit applies and has no free slot, else 0.
slots_full() {  # <limited 0|1> <room>
  if [ "$1" -eq 1 ] && [ "$2" -le 0 ]; then echo 1; else echo 0; fi
}
away_room_full() {
  local info
  info=$(away_room)
  if [ -n "$info" ]; then slots_full 1 $(( ${info% *} - ${info#* } )); else echo 0; fi
}

# The away limit and the workers working, as "<cap> <live>", or nothing when
# no away record stands (no limit applies).
away_room() {
  local contract="$SCRIPT_DIR/fm-afk-contract.sh" cap live
  [ -f "$STATE/.afk-contract" ] || return 0
  FM_STATE_OVERRIDE="$STATE" "$contract" validate >/dev/null 2>&1 || return 0
  [ "$(FM_STATE_OVERRIDE="$STATE" "$contract" mode 2>/dev/null)" = away ] || return 0
  cap=$(FM_STATE_OVERRIDE="$STATE" "$contract" field spend_max_concurrent_workers 2>/dev/null)
  live=$(FM_STATE_OVERRIDE="$STATE" "$contract" live-workers 2>/dev/null)
  case "$cap:$live" in *[!0-9:]*|:*|*:) return 0 ;; esac
  printf '%s %s' "$cap" "$live"
}

# --- subcommands -----------------------------------------------------------------

cmd_start_by() {
  local value=${1:-} t day epoch
  [ "$#" -eq 1 ] || die "start-by takes one time"
  t=$(now)
  case "$value" in
    [0-2][0-9]:[0-5][0-9])
      [ "${value%%:*}" -le 23 ] || die "--start-by $value is not a time of day"
      day=$(date -r "$t" +%Y-%m-%d 2>/dev/null || date -d "@$t" +%Y-%m-%d)
      epoch=$(date -j -f '%Y-%m-%d %H:%M:%S' "$day $value:00" +%s 2>/dev/null || date -d "$day $value:00" +%s 2>/dev/null) \
        || die "cannot read --start-by $value"
      if [ "$epoch" -le "$t" ]; then
        day=$(date -r "$((t + 86400))" +%Y-%m-%d 2>/dev/null || date -d "@$((t + 86400))" +%Y-%m-%d)
        epoch=$(date -j -f '%Y-%m-%d %H:%M:%S' "$day $value:00" +%s 2>/dev/null || date -d "$day $value:00" +%s 2>/dev/null) \
          || die "cannot read --start-by $value"
      fi ;;
    *)
      epoch=$(fm_utc_iso_to_epoch "$value") || die "--start-by takes HH:MM (local) or YYYY-MM-DDTHH:MMZ (UTC), got '$value'"
      [ "$epoch" -gt "$t" ] || die "--start-by $value has already passed" ;;
  esac
  printf '%s\n' "$epoch"
}

cmd_record() {
  local task=${1:-} cwd='' start_by='' reason='' f queued arg
  valid_task "$task" || die "record needs a task id"
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --cwd) [ "$#" -ge 2 ] || die "--cwd needs a directory"; cwd=$2; shift 2 ;;
      --start-by) [ "$#" -ge 2 ] || die "--start-by needs an epoch"; start_by=$2; shift 2 ;;
      --reason) [ "$#" -ge 2 ] || die "--reason needs text"; reason=$2; shift 2 ;;
      --) shift; break ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  [ -d "$cwd" ] || die "record needs --cwd naming a directory"
  case "$start_by" in ''|[0-9]*) ;; *) die "--start-by must be an epoch" ;; esac
  case "$start_by" in *[!0-9]*) die "--start-by must be an epoch" ;; esac
  [ "$#" -gt 0 ] || die "record needs the fm-spawn arguments after --"
  for arg in "$@" "$cwd" "$reason"; do
    case "$arg" in *$'\n'*) die "a recorded start cannot hold a newline" ;; esac
  done
  lock_take || { echo "error: could not take $LOCK" >&2; return 1; }
  f="$QUEUE_DIR/$task"
  queued=$(entry_get "$f" queued)
  [ -n "$queued" ] || queued=$(now)
  if [ -f "$f" ] && [ -n "$(entry_get "$f" start_by)" ]; then
    start_by=$(entry_get "$f" start_by)
  fi
  {
    printf 'queued=%s\nstart_by=%s\ncwd=%s\nreason=%s\nfired=\n' "$queued" "$start_by" "$cwd" "$reason"
    for arg in "$@"; do printf 'arg=%s\n' "$arg"; done
  } | write_file "$f" || { lock_drop; echo "error: could not write $f" >&2; return 1; }
  ensure_check_script || echo "warning: could not write or register $CHECK_SCRIPT; run bin/fm-deferred-start.sh run $task by hand once a worker stops" >&2
  lock_drop
}

cmd_due() {
  local t room_info cap='' live='' limited=0 room=0 f task start_by fired redeferred out='' candidates='' later='' warn='' announced=''
  t=$(now)
  [ -d "$QUEUE_DIR" ] || [ -e "$CHECK_SCRIPT" ] || return 0
  lock_take || return 0
  room_info=$(away_room)
  if [ -n "$room_info" ]; then
    limited=1
    cap=${room_info% *}
    live=${room_info#* }
    room=$((cap - live))
  fi
  # Oldest first: queued time, then task id.
  while IFS=' ' read -r _ task; do
    [ -n "$task" ] || continue
    f="$QUEUE_DIR/$task"
    [ -f "$f" ] || continue
    start_by=$(entry_get "$f" start_by)
    if [ -n "$start_by" ] && [ "$t" -ge "$start_by" ]; then
      out="$out$(expire_entry "$task" "$t" "$(wait_reason "$task" "$f" "$(slots_full "$limited" "$room")")")"$'\n'
      continue
    fi
    entry_item_probe "$task"
    case "$ITEM_STATE" in
      done\ *)
        out="$out$(expire_entry "$task" "$t" "its backlog item is done" "once its backlog item was done")"$'\n'
        continue ;;
    esac
    if [ -n "$start_by" ] && [ "$t" -ge $((start_by - WARN)) ] && [ -z "$(entry_get "$f" warned)" ]; then
      warn="$warn $task"
    fi
    fired=$(entry_get "$f" fired)
    redeferred=$(entry_get "$f" redeferred)
    if [ -n "$fired" ] && [ $((t - fired)) -lt "$REFIRE" ]; then
      [ -n "$redeferred" ] || room=$((room - 1))
      continue
    fi
    if [ -n "$redeferred" ]; then
      later="$later $task"
    else
      candidates="$candidates $task"
    fi
  done <<EOF
$(for f in "$QUEUE_DIR"/*; do [ -f "$f" ] && printf '%s %s\n' "$(entry_get "$f" queued)" "${f##*/}"; done | sort -n -k1,1 -k2,2)
EOF
  # shellcheck disable=SC2086  # task ids carry no blanks (valid_task)
  for task in $candidates $later; do
    [ "$limited" -eq 0 ] || [ "$room" -gt 0 ] || break
    entry_dispatchable "$task" || continue
    if [ "$limited" -eq 1 ]; then
      room=$((room - 1))
      out="${out}deferred start $task: $live of $cap workers are working while away, so there is room to start it now; run bin/fm-deferred-start.sh run $task"$'\n'
    else
      out="${out}deferred start $task: no away worker limit applies now; run bin/fm-deferred-start.sh run $task"$'\n'
    fi
    { grep -v -e '^fired=' -e '^redeferred=' "$QUEUE_DIR/$task"; printf 'fired=%s\n' "$t"; } | write_file "$QUEUE_DIR/$task" \
      || echo "warning: could not stamp the start of $task as announced" >&2
    announced="$announced $task "
  done
  # shellcheck disable=SC2086  # task ids carry no blanks (valid_task)
  for task in $warn; do
    case "$announced" in *" $task "*) continue ;; esac
    f="$QUEUE_DIR/$task"
    start_by=$(entry_get "$f" start_by)
    out="${out}deferred start $task: still not started $(( (start_by - t + 59) / 60 )) min before its start-by time $(local_time "$start_by"), because $(wait_reason "$task" "$f" "$(slots_full "$limited" "$room")"); it is dropped then unless it starts first"$'\n'
    set_key "$f" warned "$t" || echo "warning: could not stamp the warning for $task" >&2
  done
  for f in "$EXPIRED_DIR"/*; do
    [ -f "$f" ] || continue
    fired=$(entry_get "$f" expired)
    case "$fired" in ''|*[!0-9]*) continue ;; esac
    [ $((t - fired)) -lt "$EXPIRED_KEEP" ] || rm -f "$f"
  done
  retire_check_if_idle
  lock_drop
  printf '%s' "$out"
}

cmd_run() {
  local task=${1:-} f cwd args=() rc=0 running
  valid_task "$task" || die "run needs a task id"
  f="$QUEUE_DIR/$task"
  # One run of a task at a time: held until fm-spawn returns, so a second run
  # cannot launch the same start while the first is still launching it.
  running="$DIR/run-$task.lock"
  mkdir -p "$DIR" || { echo "error: could not create $DIR" >&2; return 1; }
  if ! fm_lock_try_acquire "$running"; then
    echo "error: a run of the recorded start of $task is already under way" >&2
    return 1
  fi
  cmd_run_claimed "$task" "$f"
  rc=$?
  fm_lock_release "$running" || true
  return "$rc"
}

cmd_run_claimed() {  # <task> <entry>; caller holds the task's run lock
  local task=$1 f=$2 cwd args=() rc=0
  lock_take || { echo "error: could not take $LOCK" >&2; return 1; }
  if [ ! -f "$f" ]; then
    lock_drop
    echo "error: no recorded start for $task (it launched, was dropped, or was never recorded); see bin/fm-deferred-start.sh list" >&2
    return 1
  fi
  if [ -n "$(entry_get "$f" start_by)" ] && [ "$(now)" -ge "$(entry_get "$f" start_by)" ]; then
    expire_entry "$task" "$(now)" "$(wait_reason "$task" "$f" "$(away_room_full)")"
    retire_check_if_idle
    lock_drop
    return 1
  fi
  cwd=$(entry_get "$f" cwd)
  while IFS= read -r line; do args+=("$line"); done <<EOF
$(sed -n 's/^arg=//p' "$f")
EOF
  set_fired "$f" "$(now)" || { lock_drop; echo "error: could not stamp $f" >&2; return 1; }
  lock_drop
  ( cd "$cwd" && "$SCRIPT_DIR/fm-spawn.sh" "${args[@]}" ) || rc=$?
  [ "$rc" -ne 0 ] || return 0
  lock_take || { echo "error: could not take $LOCK; the recorded start of $task did not launch (exit $rc) and its entry is left as it was" >&2; return 1; }
  if [ ! -f "$f" ]; then
    retire_check_if_idle
    lock_drop
    echo "deferred start $task: the recorded start did not launch (exit $rc), and its entry is already gone$(item_queued_note "$task")" >&2
    return 1
  fi
  case "$rc" in
    "$DEFER_EXIT"|"$SIZING_EXIT")
      if [ -n "$(entry_get "$f" fired)" ]; then
        set_key "$f" redeferred "$(now)" || echo "warning: could not mark the start of $task as deferred again" >&2
      fi
      lock_drop
      echo "deferred start $task: fm-spawn deferred it again (exit $rc) with nothing launched; it stays recorded and is announced again when there is room"
      return "$DEFER_EXIT" ;;
  esac
  expire_entry "$task" "$(now)" "fm-spawn refused it (exit $rc)" "when it was run"
  retire_check_if_idle
  lock_drop
  return "$rc"
}

cmd_list() {
  local f fired redeferred start_by state
  for f in "$QUEUE_DIR"/*; do
    [ -f "$f" ] || continue
    start_by=$(entry_get "$f" start_by)
    fired=$(entry_get "$f" fired)
    redeferred=$(entry_get "$f" redeferred)
    if [ -n "$redeferred" ]; then
      state="deferred again $(local_time "$redeferred")"
    elif [ -n "$fired" ]; then
      state="announced $(local_time "$fired")"
    else
      state='waiting for room'
    fi
    printf '%s: recorded %s, start by %s, %s: fm-spawn.sh' "${f##*/}" \
      "$(local_time "$(entry_get "$f" queued)")" \
      "$( [ -n "$start_by" ] && local_time "$start_by" || printf 'any time')" \
      "$state"
    sed -n 's/^arg=//p' "$f" | while IFS= read -r line; do printf ' %q' "$line"; done
    printf '\n'
  done
}

cmd_expired() {
  local since=0 f at
  if [ "${1:-}" = --since ]; then
    [ "$#" -eq 2 ] || die "--since needs an epoch"
    since=$2
    case "$since" in ''|*[!0-9]*) die "--since needs an epoch" ;; esac
  elif [ "$#" -gt 0 ]; then
    die "unexpected argument: $1"
  fi
  for f in "$EXPIRED_DIR"/*; do
    [ -f "$f" ] || continue
    at=$(entry_get "$f" expired)
    case "$at" in ''|*[!0-9]*) continue ;; esac
    [ "$at" -ge "$since" ] || continue
    printf '%s\t%s\t%s\t%s\t%s\n' "${f##*/}" "$at" "$(entry_get "$f" start_by)" "$(entry_get "$f" queued)" "$(entry_get "$f" why)"
  done
}

cmd_requeue() {
  local task=${1:-}
  valid_task "$task" || die "requeue needs a task id"
  lock_take || { echo "error: could not take $LOCK" >&2; return 1; }
  if [ ! -f "$QUEUE_DIR/$task" ]; then
    if [ ! -f "$EXPIRED_DIR/$task" ]; then
      lock_drop
      echo "error: no recorded or dropped start for $task" >&2
      return 1
    fi
    if ! grep -v -e '^fired=' -e '^redeferred=' -e '^warned=' -e '^expired=' -e '^why=' "$EXPIRED_DIR/$task" \
      | write_file "$QUEUE_DIR/$task"; then
      lock_drop
      echo "error: could not write $QUEUE_DIR/$task" >&2
      return 1
    fi
    rm -f "$EXPIRED_DIR/$task"
    ensure_check_script || echo "warning: could not write or register $CHECK_SCRIPT; run bin/fm-deferred-start.sh run $task by hand" >&2
  fi
  lock_drop
}

cmd_forget() {
  local task=${1:-}
  valid_task "$task" || die "forget needs a task id"
  [ -f "$QUEUE_DIR/$task" ] || return 0
  lock_take || { echo "error: could not take $LOCK" >&2; return 1; }
  rm -f "$QUEUE_DIR/$task"
  retire_check_if_idle
  lock_drop
}

case "${1-}" in
  record) shift; cmd_record "$@" ;;
  run) shift; cmd_run "$@" ;;
  due) shift; cmd_due ;;
  list) shift; cmd_list ;;
  expired) shift; cmd_expired "$@" ;;
  requeue) shift; cmd_requeue "$@" ;;
  forget) shift; cmd_forget "$@" ;;
  start-by) shift; cmd_start_by "$@" ;;
  -h|--help|help) usage ;;
  *) die "usage: fm-deferred-start.sh record|run|due|list|expired|requeue|forget|start-by (see --help)" ;;
esac
