#!/usr/bin/env bash
# fm-t3-crew-status.sh - keep each live T3 worker's crew card status in line
# with whose move it is (docs/t3code-backend.md "Crew card status").
#
# The label is a projection and this script keeps no record of its own: every
# pass computes it afresh for every recorded T3 ship and scout from the
# authoritative reads, and compares it with the live card. Those reads are the
# backlog's holds, the review boards open to the captain, and the landings that
# need the captain's word, all by bin/fm-hold-count-lib.sh's one rule, which
# bin/fm-wake-drain.sh presents to firstmate too; the worker's current state,
# as bin/fm-crew-state.sh reads it; its running detached jobs, as
# bin/fm-job.sh lists them; its steering inbox; and its thread in T3.
#
# A card between turns says who moves next. Labels, first match wins:
#   Waiting for captain  the captain: a captain call that is due counts for
#                        the worker; or, with nothing the captain parked or
#                        put off counting, the worker
#                        holds an open board and no future hold counts and
#                        crew-state reads it done, parked, paused, or working,
#                        or it is a finished ship whose landing needs the
#                        captain's word.
#   Testing              the worker: a ship's no-mistakes run is active
#                        (crew-state reads working or parked from the run
#                        step). It shows while the worker works too.
#   Failed               firstmate: crew-state reads the worker failed,
#                        whatever park or schedule counts, so a broken worker
#                        never looks calm.
#   Waiting,             the worker, on a wait that ends by itself: it is not
#   Waiting · 2 Dec      blocked and holds no open needs-decision, and T3
#                        reads its thread waiting (its turn ended while a
#                        background job it started still runs, and T3 wakes
#                        it when that job ends), a detached job of its own is
#                        running, it is parked on review, or its current
#                        status line is a `[wait=job]` pause or a pause whose
#                        `until` time is still ahead. The date is the local
#                        day that time falls on, shown when it is a later day
#                        than today.
#   Parked               nobody: the captain set it aside in the parked pile
#                        (a park counts) and the worker is not blocked. A park
#                        has no date.
#   ☾︎ Scheduled,         nobody until then: a future hold counts, or else the
#   Scheduled · 2 Dec,   captain put a call off to a date, and the worker is
#   Scheduled            not blocked. The moon is a future hold whose reason
#                        starts "At bedtime"; otherwise the earliest date a
#                        future hold carries that is not yet past, or no date;
#                        a put-off shows the date it runs to. The glyph is U+263E plus
#                        U+FE0E (text presentation), so T3 draws it in the
#                        label's own colour, not an emoji.
#   Queued               firstmate: any other state crew-state can read,
#                        blocked included, and a worker whose last word was
#                        working while its thread sits idle. A pause with no
#                        running job and no `until` time ahead is not a wait,
#                        so it reads here.
#   none                 while the worker works, so T3 shows its own Working,
#                        and when crew-state reads the worker unknown with no
#                        park or schedule counting.
# The worker works while T3 reads its thread preparing, queued, starting, or
# running, or while its steering inbox holds an unhandled message, as when the
# captain's reply has just landed; a thread T3 reads waiting is between turns. A
# run crew-state cannot read, a status log that cannot be read, or a turn T3
# cannot report where the label depends on it, leaves the card as it is. A
# date reads as the day and month, with the year when it is not this year.
#
# Usage:
#   fm-t3-crew-status.sh sync
#     One pass over every card. bin/fm-captain-hold.sh runs it after every
#     hold, answer, and reconcile close; bin/fm-watch.sh about once a minute
#     as the backstop, and at once when a T3 run ends; and a doorbell
#     delivered to a T3 worker starts one (fm_task_inbox_ring). One pass runs
#     at a time; a pass that finds another running asks it to go again and
#     leaves, so the last pass to write a card always read it after the
#     newest event.
#   fm-t3-crew-status.sh clear <worker-id>
#     bin/fm-teardown.sh runs this before it archives the thread: the label
#     comes off whatever the records say, since the card is about to go.
#
# <state>/.t3-crew-status.lock, a symlink naming the running pass's pid, is the
# one publisher lock, and <state>/.t3-crew-status.again asks its holder for
# another pass. A lock whose pid is gone is a killed pass and is taken over.
#
# A label that failed or a T3 that was down converges on a later pass, and a
# label T3 lost, as a restart could, is set again by the next pass. A T3 with
# no status label shows nothing and changes nothing; its cards catch up on the
# first pass after T3 is updated. The label is display only: no selector,
# recovery, or T3 lineage reads it, and crew membership stays T3's crewOf.
#
# Exit: 0, or 1 when the records could not be read or a card could not be
# brought in line (a line on stdout says which; the next pass retries); usage
# errors exit 2. A home with no config/t3code-token exits 0 at once. Bash 3.2
# compatible.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

usage() {
  sed -n '/^# Usage:/,/^#     comes off/p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

case "${1:-}:$#" in
  sync:1|clear:2) ;;
  *) usage ;;
esac
VERB=$1

[ -e "$CONFIG/t3code-token" ] || [ -L "$CONFIG/t3code-token" ] || exit 0
command -v jq >/dev/null 2>&1 || { echo "t3-crew-status: jq is required"; exit 1; }

# shellcheck source=bin/fm-task-inbox-lib.sh
. "$SCRIPT_DIR/fm-task-inbox-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-procevent-lib.sh
. "$SCRIPT_DIR/fm-procevent-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-hold-count-lib.sh
. "$SCRIPT_DIR/fm-hold-count-lib.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-t3-crew-status.XXXXXX") || { echo "t3-crew-status: no temporary directory"; exit 1; }
trap 'rm -rf -- "$WORK"' EXIT

# The thread of a recorded T3 ship or scout, or nothing. A secondmate's thread
# is its home's, not one task's card.
worker_thread() {  # <task-id>
  local meta="$STATE/$1.meta" kind
  [ -f "$meta" ] && [ ! -L "$meta" ] || return 1
  [ "$(fm_backend_of_meta "$meta")" = t3code ] || return 1
  kind=$(sed -n 's/^kind=//p' "$meta" | head -n 1)
  case "${kind:-ship}" in ship|scout) ;; *) return 1 ;; esac
  fm_backend_target_of_meta "$meta"
}

# Whether a line of <kind> counts for <worker> (bin/fm-hold-count-lib.sh).
counts() {  # <kind> <worker>
  fm_hold_counted "$1" "$2" < "$WORK/holds"
}

# Whether the worker's own wait is still open: it is not blocked and holds no
# open needs-decision, and T3 reads its thread waiting (<thread-waiting> 1), a
# detached job of its own is running, it is parked on review, or its current
# status line is a pause whose `until` time is still ahead. Sets WAIT_DAY to
# the local date that time falls on when it is a later day than today, else to
# nothing.
own_wait_open() {  # <worker> <state> <kind> <crew-state-line> <thread-waiting>
  local current until day
  WAIT_DAY=
  [ "$2" != blocked ] || return 1
  current=$(status_current_line "$STATE/$1.status" "$3")
  [ "$(status_line_verb "$current")" != needs-decision ] || return 1
  ! grep -Fqx -- "$1" "$WORK/jobs" || return 0
  if [ "$2" = paused ]; then
    case "$4" in 'state: paused · source: review-park'*) return 0 ;; esac
    ! status_is_job_wait "$current" || return 0
    if until=$(status_paused_until "$current") && [ "$NOW" -lt "$until" ]; then
      day=$(perl -e 'my @t = localtime($ARGV[0]); printf("%04d-%02d-%02d", $t[5] + 1900, $t[4] + 1, $t[3])' "$until" 2>/dev/null) || day=
      case "$day" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) [[ ! "$day" > "$TODAY" ]] || WAIT_DAY=$day ;;
      esac
      return 0
    fi
  fi
  [ "$5" = 1 ]
}

# A label and the date it runs to, as the card shows it.
dated_label() {  # <label> <YYYY-MM-DD or empty>
  local words=''
  [ -z "$2" ] || words=$(fm_hold_date_words "$2" "$TODAY")
  if [ -n "$words" ]; then printf '%s · %s' "$1" "$words"; else printf '%s' "$1"; fi
}

# The label for <worker> between turns, or - to leave its card. <run> is the
# run's label: Testing, - when the run cannot be read, or empty. <line> is
# crew-state's reading; for the label the card takes while T3 reads the thread
# waiting (<thread-waiting> 1, else 0) it is the reading without the live busy
# read, since crew-state counts T3's waiting as busy.
between_label() {  # <worker> <run> <line> <thread-waiting>
  local worker=$1 run=$2 line=$3 waiting=$4 log="$STATE/$1.status" meta="$STATE/$1.meta"
  local state kind set_aside=0 until='' listening=0 when
  state=${line#state: }
  state=${state%% *}
  if counts captain "$worker"; then
    printf 'Waiting for captain'
    return
  fi
  if [ -e "$log" ] || [ -L "$log" ]; then
    if [ -L "$log" ] || [ ! -f "$log" ] || [ ! -r "$log" ]; then
      printf -- -
      return
    fi
  fi
  kind=$(fm_meta_get "$meta" kind)
  kind=${kind:-ship}
  # A busy thread means the worker works, and the pass that follows its turn's
  # end reads what it then declares.
  case "$line" in
    'state: working · source: pane'*) return ;;
  esac
  ! fm_hold_set_aside "$worker" < "$WORK/holds" || set_aside=1
  if grep -Fqx -- "$worker" "$WORK/boards" && fm_board_counts "$worker" "$line" < "$WORK/holds"; then
    listening=1
  fi
  if [ "$set_aside" = 0 ] && { [ "$listening" = 1 ] || fm_ship_awaits_word "$STATE" "$worker" "$line"; }; then
    printf 'Waiting for captain'
  elif [ -n "$run" ]; then
    printf '%s' "$run"
  elif [ "$state" = failed ]; then
    printf 'Failed'
  elif own_wait_open "$worker" "$state" "$kind" "$line" "$waiting"; then
    dated_label Waiting "$WAIT_DAY"
  elif [ "$state" != blocked ] && counts parked "$worker"; then
    printf 'Parked'
  elif [ "$state" != blocked ] && when=$(fm_hold_scheduled "$worker" "$TODAY" < "$WORK/holds"); then
    if [ "$when" = bedtime ]; then printf '☾︎ Scheduled'; else dated_label Scheduled "$when"; fi
  elif [ "$state" != blocked ] && until=$(fm_hold_put_off "$worker" < "$WORK/holds"); then
    dated_label Scheduled "$until"
  elif [ "$state" != unknown ]; then
    printf 'Queued'
  fi
}

# The run's label for crew-state's <line>: Testing while a no-mistakes run is
# active, - when the run cannot be read, else empty.
run_label() {  # <line>
  case "$1" in
    'state: working · source: run-step'*|'state: parked · source: run-step'*) printf Testing ;;
    'state: unknown · source: run-step'*|'') printf -- - ;;
  esac
}

# One JSON label: the text, "" for none, null to leave the card.
json_label() {  # <label|-> where - leaves the card
  if [ "$1" = - ]; then printf 'null'; else printf '"%s"' "$1"; fi
}

# Send <cards-file> to T3 and report each card it could not bring in line.
publish() {  # <cards-file>
  local rc=0 worker thread message failed=0
  fm_backend_source t3code >/dev/null 2>&1 || { echo "t3-crew-status: the T3 adapter could not load"; return 1; }
  fm_backend_t3code_mcp crew-status --file "$1" > "$WORK/out.json" 2>"$WORK/out.err" || rc=$?
  if [ "$rc" != 0 ]; then
    echo "t3-crew-status: T3 could not take the crew cards: $(head -n 1 "$WORK/out.err" | grep . || echo "exit $rc"); the next pass retries"
    return 1
  fi
  while IFS=$'\t' read -r worker thread message; do
    [ -n "$worker" ] || continue
    echo "t3-crew-status: could not set the status of $worker's card, thread $thread: $message; the next pass retries"
    failed=1
  done <<< "$(jq -r --slurpfile in "$1" '
    .cards as $out | $in[0].cards | to_entries[]
    | select($out[.key].outcome == "failed")
    | [.value.worker, .value.thread, ($out[.key].error.message // "?")] | @tsv' "$WORK/out.json")"
  return "$failed"
}

# One pass: every live T3 ship and scout's wanted labels, sent in one session.
sync_pass() {
  local meta worker thread line declared working between waiting pids='' n=0
  rm -f -- "$WORK"/*.declared
  : > "$WORK/workers.tsv"
  for meta in "$STATE"/*.meta; do
    [ -e "$meta" ] || continue
    worker=${meta##*/}
    worker=${worker%.meta}
    thread=$(worker_thread "$worker") || continue
    [ -n "$thread" ] || continue
    printf '%s\t%s\n' "$worker" "$thread" >> "$WORK/workers.tsv"
    FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-crew-state.sh" "$worker" > "$WORK/$n.state" 2>/dev/null </dev/null &
    pids="$pids $!"
    n=$((n + 1))
  done
  if [ "$n" = 0 ]; then
    # shellcheck disable=SC2086  # one pid per word
    [ -z "$pids" ] || wait $pids
    return 0
  fi
  TODAY=$(date +%Y-%m-%d)
  if ! { "$SCRIPT_DIR/fm-fleet-snapshot.sh" --contribution-input > "$WORK/snapshot.json" 2>"$WORK/snapshot.err" \
    && fm_hold_counts < "$WORK/snapshot.json" > "$WORK/holds"; }; then
    # shellcheck disable=SC2086  # one pid per word
    wait $pids
    echo "t3-crew-status: the backlog could not be read: $(head -n 1 "$WORK/snapshot.err" | grep . || echo unreadable); the next pass retries"
    return 1
  fi
  # shellcheck disable=SC2086  # one pid per word
  wait $pids
  fm_open_board_tasks "$STATE" | cut -f 1 > "$WORK/boards"
  FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-job.sh" live 2>/dev/null | cut -f 1 > "$WORK/jobs"
  pids='' n=0
  while IFS=$'\t' read -r worker thread; do
    case "$(head -n 1 "$WORK/$n.state")" in
      'state: '*' · source: pane'*)
        FM_HOME="$FM_HOME" FM_CREW_STATE_NO_BUSY=1 "$SCRIPT_DIR/fm-crew-state.sh" "$worker" > "$WORK/$n.declared" 2>/dev/null </dev/null &
        pids="$pids $!"
        ;;
    esac
    n=$((n + 1))
  done < "$WORK/workers.tsv"
  # shellcheck disable=SC2086  # one pid per word
  [ -z "$pids" ] || wait $pids
  NOW=$(date +%s)
  n=0
  while IFS=$'\t' read -r worker thread; do
    line=$(head -n 1 "$WORK/$n.state")
    declared=$line
    [ ! -e "$WORK/$n.declared" ] || declared=$(head -n 1 "$WORK/$n.declared")
    n=$((n + 1))
    working=$(run_label "$line")
    between=$(between_label "$worker" "$working" "$line" 0)
    waiting=$(between_label "$worker" "$(run_label "$declared")" "$declared" 1)
    if fm_task_inbox_has_unhandled "$STATE" "$worker"; then
      between=$working
      waiting=$working
    fi
    jq -cn --arg worker "$worker" --arg thread "$thread" \
      --argjson between "$(json_label "$between")" --argjson waiting "$(json_label "$waiting")" \
      --argjson working "$(json_label "$working")" \
      '{worker: $worker, thread: $thread, between: $between, waiting: $waiting, working: $working}'
  done < "$WORK/workers.tsv" | jq -s '{cards: .}' > "$WORK/cards.json" \
    || { echo "t3-crew-status: the crew cards could not be staged"; return 1; }
  publish "$WORK/cards.json"
}

# Run the pass above once at a time. A pass that finds another holding the
# lock asks it for one more pass and leaves; the holder repeats while asked,
# and looks again after letting go, so no request is lost between its last
# pass and its release.
sync_serialized() {
  local lock="$STATE/.t3-crew-status.lock" again="$STATE/.t3-crew-status.again" holder rc=0
  : > "$again" || return 1
  while [ -e "$again" ]; do
    if ! ln -s "$$" "$lock" 2>/dev/null; then
      if ! holder=$(readlink "$lock" 2>/dev/null); then
        [ -e "$lock" ] || continue
        echo "t3-crew-status: $lock is not a pass lock; leaving the cards as they are"
        return 1
      fi
      if kill -0 "$holder" 2>/dev/null; then
        return "$rc"
      fi
      rm -f -- "$lock"
      continue
    fi
    while [ -e "$again" ]; do
      rm -f -- "$again"
      sync_pass || rc=1
    done
    rm -f -- "$lock"
  done
  return "$rc"
}

case "$VERB" in
  sync)
    sync_serialized
    exit
    ;;
  clear)
    thread=$(worker_thread "$2") || exit 0
    [ -n "$thread" ] || exit 0
    jq -n --arg worker "$2" --arg thread "$thread" '{cards: [{worker: $worker, thread: $thread, between: "", waiting: "", working: ""}]}' \
      > "$WORK/cards.json" || exit 1
    publish "$WORK/cards.json" || {
      echo "t3-crew-status: could not clear the status of $2's card before cleanup"
      exit 1
    }
    ;;
esac
exit 0
