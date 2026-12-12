#!/usr/bin/env bash
# fm-hold-count-lib.sh - the one rule for what counts for a task when deciding
# whose move it is: a call that waits on the captain now, a park, a put-off, a
# schedule, a review board open to the captain, and finished work whose
# landing needs the captain's word.
#
# Readers: bin/fm-t3-crew-status.sh labels each live T3 worker's card from
# these functions, and bin/fm-hold-count.sh prints the same facts for
# bin/fm-wake-drain.sh's WAITING FOR CAPTAIN section and the parked and put-off
# marks on OPEN DECISIONS, so firstmate reads out what waits on the captain by
# the rule the cards show it by. bin/fm-watch.sh's opt-in open-decision
# reminder reads the same holds (fm_hold_reminder_quiet), so it never reminds
# about a call the captain set aside.
#
# Backlog holds. The input of fm_hold_counts is bin/fm-fleet-snapshot.sh's JSON
# (its --contribution-input form is enough), whose hold_bucket is the
# backlog's one date rule for a captain hold. A hold counts while its
# structured row is open (not Done), for the row's own task and for the task
# it was raised for (its hold_origin). The counted kinds are:
#   captain  a captain hold that is due: hold_bucket live or aged, so a call
#            that has waited a long time still counts. The captain moves next.
#   behind   a captain hold with an unresolved blocker (hold_bucket blocked):
#            not the captain's move until that work lands.
#   put-off  the captain put it off to a date: a captain hold whose hold_until
#            date has not yet arrived (hold_bucket dated). On that date it is
#            a captain line again.
#   parked   the captain set it aside in the parked pile (a parked hold,
#            bin/fm-parked-pile.sh). A park has no date and never comes back
#            by itself, so a date written around that script is ignored.
#   future   a future hold: firstmate planned the work for later, to its
#            hold-until date when it has one. Also counted
#            as bedtime when its reason starts "At bedtime", and as t3-restart
#            when its reason starts "After the T3 restart": a step only a newly
#            installed T3 build can take, which bin/fm-t3-restart.sh recover
#            names to the session that starts after the next T3 restart.
# Whether a captain hold's date has arrived is the snapshot's hold_bucket: from
# the local midnight that starts it.
#
# Review boards. A task holds an open board while a task-owned process-event
# registration names it as owner and no captured round of that source is
# unacknowledged (bin/fm-procevent.sh records both). The listening board is
# the captain's move (fm_board_counts) while its worker is between turns and
# done, parked, paused, or working - not failed, blocked, or unread, which are
# the worker's own trouble - and no future hold counts for the task, since work
# planned for later is not waiting on the captain. A round the captain sent or
# a session the captain ended is the worker's to handle, and a concluded or
# retired board has no registration, so neither counts. A registry that cannot
# be read counts no board.
#
# Landings. A finished ship whose recorded yolo is not on and whose work has
# not landed needs the captain's word to land.
#
# Source this file; it defines functions only. fm_open_board_tasks needs
# bin/fm-procevent-lib.sh sourced first, and fm_ship_awaits_word needs
# bin/fm-backend.sh, bin/fm-pr-lib.sh, and bin/fm-dod-lib.sh. Bash 3.2
# compatible.

# fm_hold_counts: read the snapshot JSON on stdin and print one TSV line per
# counted hold and task it counts for:
#   <kind> <task> <row-id> <hold-origin> <hold-until> <unresolved blockers, comma-joined> <title> <key> <came>
# in backlog order, the row's own line first. <key> is the status-log decision
# key the call follows (its `Captain hold key:` body line, written by
# bin/fm-captain-hold.sh hold --key). <came> is when the call came to the
# captain, sortable as text: the later of its hold-set stamp (else the row's
# since date) and its hold-until date, so a call put off to a date that has
# come sorts by that date, as the newest. A captain line whose <hold-until> is
# not "-" is such a call: the captain put it off to a date, and that date has
# come. An absent origin, date, blocker, key, or time is "-", so no column is
# ever empty and a tab-splitting read keeps every column in place. Exit
# nonzero when the JSON cannot be read.
fm_hold_counts() {
  jq -r '
    .backlog.records[]
    | select(.structured and .state != "done")
    | (if .hold_kind == "captain" then
         (if .hold_bucket == "live" or .hold_bucket == "aged" then "captain"
          elif .hold_bucket == "blocked" then "behind"
          elif .hold_bucket == "dated" then "put-off"
          else empty end)
       elif .hold_kind == "parked" then "parked"
       elif .hold_kind == "future" then "future"
       else empty end) as $kind
    | . as $row
    | ($kind,
       (if $kind == "future" and (($row.hold_reason // "") | startswith("At bedtime")) then "bedtime" else empty end),
       (if $kind == "future" and (($row.hold_reason // "") | startswith("After the T3 restart")) then "t3-restart" else empty end)) as $counted
    | ($row.id, ($row.hold_origin // empty)) as $task
    | [$counted, $task, $row.id, ($row.hold_origin // "-"), ($row.hold_until // "-"),
        (($row.unresolved_blocker_ids // []) | if length == 0 then "-" else join(",") end),
        (($row.title // "") | gsub("[[:cntrl:]]+"; " ")),
        ([($row.body_lines // [])[] | capture("^Captain hold key: (?<k>[A-Za-z0-9._-]+) on [A-Za-z0-9._-]+$")? | .k] | first // "-"),
        ([($row.hold_set // $row.since), $row.hold_until] | map(select(type == "string" and . != "")) | max // "-")]
    | @tsv'
}

# fm_hold_counted <kind> <task> [<key>]: read fm_hold_counts lines on stdin;
# exit 0 when a line of <kind> counts for the task. With <key>, a call raised
# for the task counts only when it follows that decision key or follows none:
# the task's own row counts whatever its key.
fm_hold_counted() {  # <kind> <task> [<key>]
  awk -F '\t' -v kind="$1" -v task="$2" -v key="${3:-}" '
    $1 == kind && $2 == task && (key == "" || $3 == task || $8 == "-" || $8 == key) { found = 1; exit }
    END { exit !found }'
}

# fm_hold_put_off <task> [<key>]: read fm_hold_counts lines on stdin; exit 0
# when the captain put the task off to a date and print the latest such date.
# <key> narrows the calls raised for the task as fm_hold_counted does. Exit 1
# when no put-off counts for the task. A park is not a put-off: ask
# fm_hold_counted parked <task>.
fm_hold_put_off() {  # <task> [<key>]
  awk -F '\t' -v task="$1" -v key="${2:-}" '
    $2 == task && $1 == "put-off" && (key == "" || $3 == task || $8 == "-" || $8 == key) {
      found = 1
      if ($5 > latest) latest = $5
    }
    END {
      if (!found) exit 1
      print latest
    }'
}

# fm_hold_set_aside <task>: read fm_hold_counts lines on stdin; exit 0 when the
# captain parked the task's own row or put it off, so nothing about it waits on
# him now. A call raised for the task that he parked or put off sets aside that
# call only, not the task's other business.
fm_hold_set_aside() {  # <task>
  awk -F '\t' -v task="$1" '$2 == task && $3 == task && ($1 == "parked" || $1 == "put-off") { found = 1; exit } END { exit !found }'
}

# fm_hold_reminder_quiet <task> <key> [<today>]: read fm_hold_counts lines on
# stdin; exit 0 when the open decision <key> of <task> is not one to remind about, because
# the captain set it aside or already holds it: a call that follows it (by
# fm_hold_counted's key rule) is parked, put off to a date that has not come,
# planned for later (a future hold with no date, with one after <today>, or
# bound to bedtime or the next T3 restart, whatever its date), waiting behind
# unfinished work, or a due captain call with no date, which is in his hands.
# Exit 1 when no such call counts, including when the only one is a call he put
# off, or firstmate planned, to a date that has come: that call is due now, so
# it is reminded about again. <today> is the local date as YYYY-MM-DD, by
# default the clock's. bin/fm-watch.sh's open-decision reminder asks this.
fm_hold_reminder_quiet() {  # <task> <key> [<today>]
  local today=${3:-}
  [ -n "$today" ] || today=$(date +%Y-%m-%d)
  awk -F '\t' -v task="$1" -v key="$2" -v today="$today" '
    $2 == task && ($3 == task || $8 == "-" || $8 == key) {
      if ($1 == "parked" || $1 == "put-off" || $1 == "behind" || $1 == "bedtime" || $1 == "t3-restart") { found = 1; exit }
      if ($1 == "future" && ($5 == "-" || $5 > today)) { found = 1; exit }
      if ($1 == "captain" && $5 == "-") { found = 1; exit }
    }
    END { exit !found }'
}

# fm_hold_scheduled <task> [<today>]: read fm_hold_counts lines on stdin; exit 0
# when firstmate planned the task for later and print "bedtime" when a bedtime
# hold counts, else the earliest date a future hold carries that is not before
# <today>, or nothing when none has such a date, so a printed date never names a
# day already gone. <today> is the local date as YYYY-MM-DD, by default the
# clock's. Exit 1 when no future hold counts for the task.
fm_hold_scheduled() {  # <task> [<today>]
  local today=${2:-}
  [ -n "$today" ] || today=$(date +%Y-%m-%d)
  awk -F '\t' -v task="$1" -v today="$today" '
    $2 == task && $1 == "bedtime" { bedtime = 1 }
    $2 == task && $1 == "future" {
      found = 1
      if ($5 != "-" && $5 >= today && (earliest == "" || $5 < earliest)) earliest = $5
    }
    END {
      if (!found) exit 1
      if (bedtime) print "bedtime"
      else if (earliest != "") print earliest
    }'
}

# fm_hold_date_words <YYYY-MM-DD> [<today>]: the date as a card shows it, "2
# Dec", with its year when that is not today's year. Prints nothing for any
# other shape.
fm_hold_date_words() {  # <date> [<today>]
  local date=$1 today=${2:-} year month day name
  case "$date" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
    *) return 0 ;;
  esac
  [ -n "$today" ] || today=$(date +%Y-%m-%d)
  year=${date%%-*}
  month=${date#*-}
  month=${month%-*}
  day=${date##*-}
  case "$month" in
    01) name=Jan ;; 02) name=Feb ;; 03) name=Mar ;; 04) name=Apr ;;
    05) name=May ;; 06) name=Jun ;; 07) name=Jul ;; 08) name=Aug ;;
    09) name=Sep ;; 10) name=Oct ;; 11) name=Nov ;; 12) name=Dec ;;
    *) return 0 ;;
  esac
  day=${day#0}
  if [ "$year" = "${today%%-*}" ]; then
    printf '%s %s' "$day" "$name"
  else
    printf '%s %s %s' "$day" "$name" "$year"
  fi
}

# fm_open_board_tasks <state>: print "<task><TAB><source-id>" for each task
# that holds an open board, in registry order. One read of the registry; the
# round inbox is read only when a task-owned board exists.
fm_open_board_tasks() {  # <state>
  local state=$1 reg inbox rec id line kind owner complete owners='' rounds='' result
  reg=$(fm_procevent_registry_dir "$state")
  inbox=$(fm_procevent_inbox_dir "$state")
  [ -d "$reg" ] && [ ! -L "$reg" ] && [ -r "$reg" ] && [ -x "$reg" ] || return 0
  for rec in "$reg"/*.source; do
    [ -f "$rec" ] && [ ! -L "$rec" ] && [ -r "$rec" ] || continue
    id=${rec##*/}
    id=${id%.source}
    kind='' owner='' complete=0
    while IFS= read -r line; do
      case "$line" in
        kind=*) kind=${line#kind=} ;;
        owner_task=*) owner=${line#owner_task=} ;;
        argv:) complete=1; break ;;
      esac
    done 2>/dev/null < "$rec"
    [ "$complete" = 1 ] && [ "$kind" = task-owned ] && [ -n "$owner" ] || continue
    owners="$owners$owner"$'\t'"$id"$'\n'
  done
  [ -n "$owners" ] || return 0
  if [ -e "$inbox" ] || [ -L "$inbox" ]; then
    [ -d "$inbox" ] && [ ! -L "$inbox" ] && [ -r "$inbox" ] && [ -x "$inbox" ] || return 0
  fi
  while IFS= read -r result; do
    [ -n "$result" ] || continue
    rounds="$rounds$(fm_procevent_result_source_id "$result")"$'\n'
  done <<EOF
$(fm_procevent_pending "$state")
EOF
  while IFS=$'\t' read -r owner id; do
    [ -n "$owner" ] || continue
    case $'\n'"$rounds" in
      *$'\n'"$id"$'\n'*) ;;
      *) printf '%s\t%s\n' "$owner" "$id" ;;
    esac
  done <<EOF
$owners
EOF
}

# fm_board_counts <task> <crew-state-line>: read fm_hold_counts lines on
# stdin; exit 0 when the task's open board is the captain's move (the header's
# Review boards): its worker, read by bin/fm-crew-state.sh, is not mid-turn and
# is done, parked, paused, or working, and no future hold counts for it.
fm_board_counts() {  # <task> <crew-state-line>
  local state=${2#state: }
  case "$2" in 'state: working · source: pane'*) return 1 ;; esac
  state=${state%% *}
  case "$state" in "done"|parked|paused|working) ;; *) return 1 ;; esac
  ! fm_hold_counted future "$1"
}

# True when a finished ship's work is already in: bin/fm-crew-state.sh read its
# PR merged, the merge poll recorded its recorded PR merged, or the commit its
# newest ready report names is landed (bin/fm-dod-lib.sh's
# fm_dod_local_ready_landed).
# Unreadable evidence is not landed.
_fm_hold_ship_landed() {  # <state> <worker> <crew-state-line>
  local state=$1 worker=$2 meta="$1/$2.meta"
  case "$3" in
    'state: done · source: run-step · run passed: PR merged'*|'state: done · source: run-step · checks green: PR merged'*)
      return 0
      ;;
  esac
  if fm_pr_url_parse "$(fm_meta_get "$meta" pr)" \
    && fm_pr_poll_merge_already_notified "$state" "$worker" \
      "$FM_PR_PROVIDER" "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER"; then
    return 0
  fi
  fm_dod_local_ready_landed "$state" "$worker"
}

# fm_ship_awaits_word <state> <worker> <crew-state-line>: exit 0 when the
# worker is a ship that bin/fm-crew-state.sh reads done, its recorded yolo is
# not on, and its work has not landed, so landing it needs the captain's word.
fm_ship_awaits_word() {  # <state> <worker> <crew-state-line>
  local meta="$1/$2.meta" kind
  case "$3" in 'state: done '*) ;; *) return 1 ;; esac
  kind=$(fm_meta_get "$meta" kind)
  [ "${kind:-ship}" = ship ] || return 1
  [ "$(fm_meta_get "$meta" yolo)" != on ] || return 1
  ! _fm_hold_ship_landed "$1" "$2" "$3"
}
