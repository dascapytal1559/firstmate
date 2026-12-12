#!/usr/bin/env bash
# fm-hold-count.sh - print what counts for each task of this home when deciding
# whose move it is, by bin/fm-hold-count-lib.sh's one rule.
#
# bin/fm-wake-drain.sh runs it once per presentation, under a time bound, for
# its WAITING FOR CAPTAIN section and the parked and put-off marks on OPEN
# DECISIONS. bin/fm-watch.sh's opt-in open-decision reminder runs it with
# --holds, under a time bound, to tell which open decisions wait on the
# captain now (fm_hold_reminder_quiet). It is a script of its own so neither
# loads the libraries the landing check needs. bin/fm-t3-crew-status.sh calls the same library functions in its own
# pass, where it has already read every worker's state.
#
# Usage:
#   fm-hold-count.sh [--holds]
#
# --holds prints only the backlog's holds and reads no worker's state.
#
# Output, one TSV line per fact and task it counts for, no column ever empty:
#   <kind> <task> <row-id> <hold-origin> <hold-until> <blockers> <title> <key> <came>
#     the backlog's holds, exactly as fm_hold_counts prints them (kinds
#     captain, behind, put-off, parked, future, bedtime, t3-restart).
#   board <task> <source-id> - - - - - -
#     a review board the task holds open that is the captain's move
#     (fm_board_counts).
#   landing <task> <task> - - - <PR URL or -> - -
#     a finished ship whose landing needs the captain's word.
#   Every task holding an open board and every recorded ship whose yolo is not
#   on is read with bin/fm-crew-state.sh, each read bounded by
#   FM_HOLD_COUNT_STATE_TIMEOUT seconds (default 10); a task whose state cannot
#   be read in time is not listed, since nothing proves the captain owes it a
#   word.
#
# Read-only. Exit 0, or 1 when the backlog could not be read (nothing is
# printed then); usage errors exit 2. Bash 3.2 compatible.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

holds_only=false
case "$#:${1:-}" in
  0:) ;;
  1:--holds) holds_only=true ;;
  *) sed -n '/^# Usage:/,/^# --holds /p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
command -v jq >/dev/null 2>&1 || { echo "fm-hold-count: jq is required" >&2; exit 1; }

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-procevent-lib.sh
. "$SCRIPT_DIR/fm-procevent-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-hold-count-lib.sh
. "$SCRIPT_DIR/fm-hold-count-lib.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-hold-count.XXXXXX") || { echo "fm-hold-count: no temporary directory" >&2; exit 1; }
trap 'rm -rf -- "$WORK"' EXIT

# The backlog's holds. Printed only once the whole read succeeded, so a reader
# never takes half a list for the whole one.
if ! { env FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-fleet-snapshot.sh" --contribution-input > "$WORK/snapshot.json" 2>/dev/null \
  && fm_hold_counts < "$WORK/snapshot.json" > "$WORK/holds"; }; then
  echo "fm-hold-count: the backlog could not be read" >&2
  exit 1
fi
cat "$WORK/holds"
[ "$holds_only" = false ] || exit 0

# The tasks holding open boards, and the ships whose landing may need the
# captain's word: each is read once, in parallel, under the bound.
fm_open_board_tasks "$STATE" > "$WORK/boards"
bound=${FM_HOLD_COUNT_STATE_TIMEOUT:-10}
case "$bound" in ''|*[!0-9]*|0) bound=10 ;; esac
: > "$WORK/workers"
while IFS=$'\t' read -r task _; do
  [ -n "$task" ] || continue
  printf '%s\n' "$task" >> "$WORK/workers"
done < "$WORK/boards"
for meta in "$STATE"/*.meta; do
  [ -f "$meta" ] && [ ! -L "$meta" ] || continue
  worker=${meta##*/}
  worker=${worker%.meta}
  kind=$(fm_meta_get "$meta" kind)
  [ "${kind:-ship}" = ship ] || continue
  [ "$(fm_meta_get "$meta" yolo)" != on ] || continue
  printf '%s\n' "$worker" >> "$WORK/workers"
done
sort -u "$WORK/workers" > "$WORK/read"
n=0
pids=''
while IFS= read -r worker; do
  fm_run_timed "$bound" env FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-crew-state.sh" "$worker" > "$WORK/$n.state" 2>/dev/null </dev/null &
  pids="$pids $!"
  n=$((n + 1))
done < "$WORK/read"
# shellcheck disable=SC2086  # one pid per word
[ -z "$pids" ] || wait $pids
state_line() {  # <worker>: crew-state's first line for it, empty when unread
  local i
  i=$(grep -Fnx -- "$1" "$WORK/read" | head -n 1 | cut -d: -f1)
  [ -n "$i" ] || return 0
  head -n 1 "$WORK/$((i - 1)).state" 2>/dev/null
}

# Review boards that are the captain's move.
while IFS=$'\t' read -r task source; do
  [ -n "$task" ] || continue
  fm_board_counts "$task" "$(state_line "$task")" < "$WORK/holds" || continue
  printf 'board\t%s\t%s\t-\t-\t-\t-\t-\t-\n' "$task" "$source"
done < "$WORK/boards"

# Finished ships whose landing needs the captain's word.
for meta in "$STATE"/*.meta; do
  [ -f "$meta" ] && [ ! -L "$meta" ] || continue
  worker=${meta##*/}
  worker=${worker%.meta}
  kind=$(fm_meta_get "$meta" kind)
  [ "${kind:-ship}" = ship ] || continue
  [ "$(fm_meta_get "$meta" yolo)" != on ] || continue
  fm_ship_awaits_word "$STATE" "$worker" "$(state_line "$worker")" || continue
  pr=$(fm_meta_get "$STATE/$worker.meta" pr)
  printf 'landing\t%s\t%s\t-\t-\t-\t%s\t-\t-\n' "$worker" "$worker" "${pr:--}"
done
exit 0
