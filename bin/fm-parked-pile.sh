#!/usr/bin/env bash
# fm-parked-pile.sh - the captain's parked pile, and the one owner of a parked
# hold.
#
# To park is to set an item aside with no date: it stays in this pile, is never
# started, never dated, and never brought up until the captain raises it or asks
# for the pile. A date he names is a schedule, not a park: a call is put off with
# bin/fm-captain-hold.sh hold --until, work with a future hold. Archiving is
# unchanged: bin/fm-captain-hold.sh answer closes a parked item with his words
# as it does any held one. docs/configuration.md "Parked" describes the pile.
#
# Usage:
#   fm-parked-pile.sh park <id> --words "<his words>"
#   fm-parked-pile.sh unpark <id> [--as call|work]
#   fm-parked-pile.sh list
#
# THE RECORD. The row's backlog hold is the only place a park lives: hold kind
# `parked`, never with a date, and one record line
#   Parked: <UTC YYYY-MM-DDTHH:MM:SSZ>: <his words>
# that this script writes and removes. Where the line sits says what was parked:
#   - a call, a row held for the captain: the line ends its body, and its hold
#     reason - the question and its options - stays byte for byte, with its
#     hold-set stamp, origin and key lines, title, kind and section;
#   - work, a row with no hold: the line is its hold reason, since it has no
#     question to keep, and lifting the hold clears it.
# (tasks-axi cannot empty a body, so a line in the body of work that had none
# could never be removed; a line inside a call's reason would change the
# question and, when the call comes back, read to bin/fm-captain-hold.sh hold
# as a new call that drops its key.) Every other reader classifies a row by its
# hold kind alone (bin/fm-hold-count-lib.sh, bin/fm-bearings-snapshot.sh,
# bin/fm-captain-hold.sh); the line is restore and display data. Cleanup
# (bin/fm-teardown.sh) alone also reads where it sits: it closes finished parked
# work, whose reason is the record, and keeps a parked call
# (bin/fm-backlog-transition-lib.sh's FM_BACKLOG_ROW_PARKED_WORK).
# bin/fm-tasks-axi.sh refuses every other way to write, lift, or start a parked
# row.
#
# park writes the call's body line first and its hold second, so a parked call
# always carries its record; work is one write. It drops any date the hold had.
# It refuses a closed row, an idea, and a row held for anything other than the
# captain (outside, load, firstmate's own later), so that unpark always gives
# back exactly what was parked: lift that hold first if he means to set the item
# aside. His words must be one line of printable text, so the record reads the
# same to every reader. A row already parked with its record is left as it is.
# A row parked without one, by a bare tasks-axi outside this script, is refused:
# what it was can no longer be read from the row, so it is never guessed at, and
# the refusal names unpark --as as the way back.
#
# unpark gives back what was parked. A call is held for the captain again
# through bin/fm-captain-hold.sh hold with its own reason, which keeps its origin
# and, while it is still open, its key, and starts a new hold-set stamp because
# he raised it today (an old stamp would bring an old park back as aged, outside
# Captain's Call); only then is its body line removed, so the body is never left
# empty. Work is unheld and may start. An unpark interrupted after the call came
# back leaves a line on a row that is no longer parked, which means nothing, and
# a second unpark removes it. A parked row with no record is refused unless
# --as says what it was: `--as call` holds it for the captain again with its
# hold reason as the question, as a call comes back; `--as work` unholds it.
# --as is refused on a park with its record, which already says what it was.
#
# list prints the pile oldest first, one line per item:
#   <id>  parked <YYYY-MM-DD>, <n> d ago  <call|work>  <title>: <his words>
# read from bin/fm-fleet-snapshot.sh, the projection Bearings and the waiting
# list read. It is this home's recorded pile only, so it can be smaller than
# Bearings' parked total, which also counts a park with no record and the parked
# rows each secondmate home reports. A parked row with no record is not in the
# pile: a warning line after the pile names it and its hold reason, so a park
# made around this script is never silently missed.
#
# Writes go to this home's backlog through bin/fm-backlog-transition-lib.sh,
# under the per-task control lock bin/fm-captain-hold.sh also takes. After a park
# or unpark a live T3 worker's card follows (bin/fm-t3-crew-status.sh sync).
# FM_PARKED_PILE_NOW (UTC YYYY-MM-DDTHH:MM:SSZ) replaces the clock for park and
# list.
#
# Exit: 0 on success, an already-parked row included; 1 on a refusal or a
# failed read or write; 2 on a usage error. Bash 3.2 compatible.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"

# shellcheck source=bin/fm-tasks-axi-lib.sh disable=SC1091
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh disable=SC1091
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-hold-reason-lib.sh disable=SC1091
. "$SCRIPT_DIR/fm-hold-reason-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh disable=SC1091
. "$SCRIPT_DIR/fm-wake-lib.sh"

LINE_RE=$FM_PARKED_RECORD_RE

usage() {
  sed -n '/^# Usage:/,/^#   fm-parked-pile.sh list$/p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

fail() {
  printf 'fm-parked-pile: %s\n' "$*" >&2
  exit 1
}

CONTROL_LOCK=
CONTROL_LOCK_HELD=0
CARD_SYNC=0
cleanup() {
  if [ "$CONTROL_LOCK_HELD" = 1 ]; then
    fm_lock_release "$CONTROL_LOCK" || true
    CONTROL_LOCK_HELD=0
  fi
  [ "$CARD_SYNC" = 0 ] || "$SCRIPT_DIR/fm-t3-crew-status.sh" sync >&2 || true
}
trap cleanup EXIT

lock_task() {  # <id>
  CONTROL_LOCK="$STATE/.control-$1.lock"
  fm_lock_acquire_wait "$CONTROL_LOCK" || fail "could not take the control lock for $1"
  CONTROL_LOCK_HELD=1
}

unlock_task() {
  [ "$CONTROL_LOCK_HELD" = 1 ] || return 0
  fm_lock_release "$CONTROL_LOCK" || true
  CONTROL_LOCK_HELD=0
}

validate_id() {  # <id>
  case "$1" in
    ''|*[!A-Za-z0-9._-]*) printf 'fm-parked-pile: the item id must be a non-empty slug: %s\n' "$1" >&2; exit 2 ;;
  esac
}

now_utc() {
  local now=${FM_PARKED_PILE_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  case "$now" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) printf '%s' "$now" ;;
    *) fail "FM_PARKED_PILE_NOW must be a UTC YYYY-MM-DDTHH:MM:SSZ time" ;;
  esac
}

# A shown scalar: a JSON string when quoted, "-" (quoted or not) for none.
shown_value() {  # <show-output> <field>
  local value
  value=$(printf '%s\n' "$1" | sed -n "s/^  $2: //p" | head -n 1)
  case "$value" in
    -|'"-"') ;;
    \"*\")
      printf '%s' "$value" | perl -MJSON::PP -e '
        local $/;
        my $value = JSON::PP->new->utf8->allow_nonref->decode(<STDIN>);
        binmode STDOUT, ":raw";
        utf8::encode($value) if utf8::is_utf8($value);
        print $value;'
      ;;
    *) printf '%s' "$value" ;;
  esac
}

# Read one row. Sets ROW_STATE, ROW_KIND, ROW_HOLD_KIND, ROW_UNTIL,
# ROW_REASON (decoded), ROW_REASON_STORED (as tasks-axi stores it) and
# ROW_BODY. Fails when the row is absent or cannot be read.
read_row() {  # <id>
  local data out status decoded
  data=$(fm_backlog_data_absolute "$DATA") || fail "the data directory cannot be resolved: $DATA"
  out=$(fm_backlog_row_show "$data" "$1" --full)
  status=$?
  if [ "$status" -ne 0 ]; then
    if printf '%s\n' "$out" | grep -q '^code: NOT_FOUND$'; then
      fail "$1 is not in this home's backlog"
    fi
    fail "$1 could not be read: $(printf '%s\n' "$out" | sed -n 1p)"
  fi
  decoded=$(printf '%s\n' "$out" | fm_hold_reason_decode_stream) || fail "the hold reason of $1 could not be decoded"
  ROW_STATE=$(shown_value "$out" state)
  ROW_KIND=$(shown_value "$out" kind)
  ROW_HOLD_KIND=$(shown_value "$out" hold_kind)
  ROW_UNTIL=$(shown_value "$out" hold_until)
  ROW_REASON=$(shown_value "$decoded" hold_reason)
  ROW_REASON_STORED=$(shown_value "$out" hold_reason)
  ROW_BODY=$(shown_value "$out" body)
  [ -n "$ROW_STATE" ] || fail "$1 could not be read: no state"
}

reason_is_record() {
  printf '%s' "$ROW_REASON" | grep -Eq "${LINE_RE}[^[:cntrl:]]*\$" \
    && [ "$(printf '%s\n' "$ROW_REASON" | wc -l | tr -d ' ')" = 1 ]
}

body_has_record() {
  printf '%s\n' "$ROW_BODY" | grep -Eq "$LINE_RE"
}

# The body without any record line, and without the blank lines that only
# separated it from the rest.
body_without_record() {
  printf '%s\n' "$ROW_BODY" | grep -Ev "$LINE_RE" \
    | awk 'NF { for (; blank > 0; blank--) print ""; print; started = 1; next } started { blank++ }'
}

write_body() {  # <id> <body>
  local tmp
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-parked-pile-body.XXXXXX") || fail "cannot stage the body of $1"
  if ! printf '%s\n' "$2" > "$tmp" || ! fm_backlog_mutate "$DATA" update "$1" --body-file "$tmp"; then
    rm -f -- "$tmp"
    fail "could not write the body of $1: ${FM_BACKLOG_TRANSITION_ERROR:-write failed}"
  fi
  rm -f -- "$tmp"
}

hold_parked() {  # <id> <stored-reason>
  fm_backlog_mutate "$DATA" hold "$1" --reason "$2" --kind parked \
    || fail "could not park $1: ${FM_BACKLOG_TRANSITION_ERROR:-hold failed}"
}

# The way back for a park made with no record, which may hold a call or work.
stray_way_back() {  # <id>
  printf "bring it back with bin/fm-parked-pile.sh unpark %s --as call if it is his call (held for him again, its hold reason as the question) or --as work if it is work (free to start), then park it here again if he still means it set aside" "$1"
}

command_park() {
  local id=${1:-} his_words='' was line rest
  [ "$#" -ge 1 ] || usage
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --words) [ "$#" -ge 2 ] || usage; his_words=$2; shift ;;
      *) usage ;;
    esac
    shift
  done
  validate_id "$id"
  [ -n "$(printf '%s' "$his_words" | tr -d '[:space:]')" ] || fail "--words must carry the captain's words"
  case "$his_words" in *[[:cntrl:]]*) fail "--words must be one line of printable text" ;; esac
  line="Parked: $(now_utc): $his_words"
  lock_task "$id"
  read_row "$id"
  [ "$ROW_STATE" != "done" ] || fail "$id is closed; only an open item can be parked"
  [ "$ROW_KIND" != idea ] || fail "$id is an idea, which already never starts and never waits on the captain"
  if [ "$ROW_HOLD_KIND" = parked ]; then
    if reason_is_record || body_has_record; then
      printf 'already parked: %s\n' "$id"
      return 0
    fi
    fail "$id is parked with no record of what it was (a bare tasks-axi park, outside this script), so it cannot be given back exactly; $(stray_way_back "$id")"
  else
    case "$ROW_HOLD_KIND" in
      captain) was=call ;;
      '') was=work ;;
      *) fail "$id is held $ROW_HOLD_KIND (${ROW_REASON:-no reason}); a park sets aside only a captain call or unheld work, so unpark can give back exactly that - lift that hold first (bin/fm-tasks-axi.sh unhold $id) if he means to set it aside" ;;
    esac
  fi
  if [ "$was" = call ]; then
    rest=$(body_without_record)
    if [ -n "$rest" ]; then write_body "$id" "$(printf '%s\n\n%s' "$rest" "$line")"; else write_body "$id" "$line"; fi
    hold_parked "$id" "$ROW_REASON_STORED"
  else
    hold_parked "$id" "$(fm_hold_reason_encode "$line")"
  fi
  read_row "$id"
  [ "$ROW_HOLD_KIND" = parked ] && [ -z "$ROW_UNTIL" ] || fail "$id did not keep its park"
  CARD_SYNC=1
  printf 'parked: %s (%s)\n' "$id" "$was"
}

command_unpark() {
  local id=${1:-} as='' reason
  [ "$#" -ge 1 ] || usage
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --as) [ "$#" -ge 2 ] || usage; as=$2; shift ;;
      *) usage ;;
    esac
    shift
  done
  case "$as" in ''|call|work) ;; *) usage ;; esac
  validate_id "$id"
  lock_task "$id"
  read_row "$id"
  if [ "$ROW_HOLD_KIND" != parked ] || [ "$ROW_STATE" = "done" ]; then
    if [ "$ROW_STATE" != "done" ] && body_has_record; then
      write_body "$id" "$(body_without_record)"
      printf 'not parked: %s (removed a record line left by an interrupted unpark)\n' "$id"
      return 0
    fi
    fail "$id is not parked"
  fi
  if [ -n "$as" ] && { reason_is_record || body_has_record; }; then
    fail "$id is parked with its record, which already says what it was; unpark it without --as"
  fi
  if reason_is_record || [ "$as" = work ]; then
    fm_backlog_mutate "$DATA" unhold "$id" || fail "could not unpark $id: ${FM_BACKLOG_TRANSITION_ERROR:-unhold failed}"
    CARD_SYNC=1
    printf 'unparked: %s (work, free to start)\n' "$id"
    return 0
  fi
  body_has_record || [ "$as" = call ] \
    || fail "$id is parked with no record of what it was (a bare tasks-axi park, outside this script), so it cannot be given back exactly; $(stray_way_back "$id")"
  reason=$ROW_REASON
  # bin/fm-captain-hold.sh takes this same control lock.
  unlock_task
  "$SCRIPT_DIR/fm-captain-hold.sh" hold "$id" --reason "$reason" >/dev/null \
    || fail "could not hold $id for the captain again; it stays parked"
  lock_task "$id"
  read_row "$id"
  [ "$ROW_HOLD_KIND" = captain ] || fail "$id did not come back as a captain call"
  ! body_has_record || write_body "$id" "$(body_without_record)"
  printf 'unparked: %s (call, waiting on the captain)\n' "$id"
}

command_list() {
  local snapshot now
  [ "$#" -eq 0 ] || usage
  command -v jq >/dev/null 2>&1 || fail "jq is required"
  snapshot=$(env FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" FM_DATA_OVERRIDE="$DATA" \
    "$SCRIPT_DIR/fm-fleet-snapshot.sh" --contribution-input 2>/dev/null) \
    || fail "the backlog could not be read"
  now=$(now_utc)
  printf '%s\n' "$snapshot" | jq -r --arg now "$now" --arg re "$LINE_RE" '
    def record: capture("^Parked: (?<at>[0-9TZ:-]+): (?<words>.*)$");
    [ .backlog.records[]
      | select(.structured and .state != "done" and .hold_kind == "parked")
      | (.hold_reason // "") as $reason
      | (if ($reason | test($re)) and ($reason | test("[[:cntrl:]]") | not) then ($reason | record) + {what: "work"}
         else ([.body_lines[]? | select(test($re)) | record] | last) as $line
         | if $line != null then $line + {what: "call"} else null end
         end) as $park
      | {id, title: (.title // ""), reason: $reason, park: $park} ] as $rows
    | [ $rows[] | select(.park != null)
        | {id, title, what: .park.what, at: .park.at, words: (.park.words | gsub("\\s+"; " "))} ] as $pile
    | [ $rows[] | select(.park == null) ] as $strays
    | ($pile | sort_by(.at)) as $sorted
    | "Parked: \($sorted | length)" + (if ($sorted | length) > 0 then " (oldest first; bin/fm-parked-pile.sh unpark <id> brings one back)" else "" end),
      ($sorted[] | "\(.id)  parked \(.at[0:10]), \((($now | fromdateiso8601) - (.at | fromdateiso8601)) / 86400 | floor) d ago  \(.what)  \(.title): \(.words)"),
      ($strays[] | "warning: \(.id) is parked with no record of what it was, so it is not in the pile above: \(.title): \(.reason | gsub("\\s+"; " "))")'
}

case "${1:-}" in
  park) shift; command_park "$@" ;;
  unpark) shift; command_unpark "$@" ;;
  list) shift; command_list "$@" ;;
  -h|--help) sed -n '2,/^set -u$/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) usage ;;
esac
