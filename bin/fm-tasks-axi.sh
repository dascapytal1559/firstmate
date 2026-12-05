#!/usr/bin/env bash
# fm-tasks-axi.sh - run tasks-axi against THIS home's backlog from any working directory.
#
# Usage: fm-tasks-axi.sh [<tasks-axi command> [args...]]
#        fm-tasks-axi.sh --help
#
# Every routine firstmate backlog read or mutation goes through this command
# rather than a bare `tasks-axi`; `fm-tasks-axi.sh <command> --help` prints
# tasks-axi's own help. Arguments reach tasks-axi as given, apart from one
# rewrite that keeps file arguments meaning what the caller meant: a relative
# value of `--to` or any `--*-file` flag (`--body-file`, `--relation-file`, ...)
# is made absolute against the caller's working directory, because tasks-axi
# starts from the backlog root instead. `--report` stays as given: tasks-axi
# stores it verbatim as a link, which lifecycle transitions record relative to
# that same root.
#
# `ready` leaves out ideas, which are never dispatchable, and `start <id>` refuses
# one (docs/configuration.md "Ideas"). It leaves out parked rows too, which a
# date written around the pile would otherwise bring back.
#
# The captain's parked pile has one owner, bin/fm-parked-pile.sh
# (docs/configuration.md "Parked"), so this command refuses `hold` with
# `--kind parked`, and `hold`, `unhold` or `start` of a parked row, each naming
# the pile's command instead. tasks-axi itself would start a held row, would
# replace a park's question with another hold, and would date a park, which
# then comes back as ready work by itself.
#
# `add` (or `create`) run inside a T3 turn also records where the item comes
# from, that turn's thread and time, as state/<id>.queued-origin
# (bin/fm-t3-origin-lib.sh's fm_t3_origin_queue_record), so a launch from a
# later turn, such as a recovery wake, still counts with the request the work
# serves; `rm` and `done` drop that record. Recording is best effort and never
# changes the exit status.
#
# `show` (including `view`) and `list` decode stored captain-hold reasons
# through bin/fm-hold-reason-lib.sh, which owns the field-only decoding contract.
# Decoded reasons use quoted strings so embedded line breaks remain intact.
#
# Why it exists: a bare `tasks-axi` resolves the tracked `.tasks.toml` paths
# against its working directory, so from the code root it forks the queue
# whenever the home lives elsewhere; docs/configuration.md ("Backlog backend")
# owns that rationale.
#
# Addressing is bin/fm-backlog-transition-lib.sh's fm_backlog_tasks_axi_addressing,
# the same resolution the lifecycle transitions use: tasks-axi runs from the
# configured data directory's parent, so that home's own `.tasks.toml` (or
# tasks-axi's built-in defaults, which keep the archive beside the backlog)
# supplies the adapter, done_keep, and the archive path; a markdown backlog is
# additionally pinned to `<data>/backlog.md` through TASKS_AXI_FILE. The
# environment carries the pin rather than a trailing --file so the no-command
# dashboard works too. A configured non-markdown adapter is addressed by that
# root alone, so an inherited TASKS_AXI_FILE is cleared for it.
#
# The data directory is FM_DATA_OVERRIDE, else $FM_HOME/data, else the code
# root's data/ (FM_HOME unset keeps the single-home layout unchanged).
#
# Refusals (exit 2, nothing run):
#   - tasks-axi missing from PATH;
#   - a caller-supplied --file, because this command owns the addressing and
#     tasks-axi would silently let the last --file win;
#   - `hold --kind parked`, and `hold`, `unhold` or `start` of a parked row
#     (above);
#   - `add` (or its `create` alias) with --start, so neither spelling places a
#     row In flight without the dispatch artifacts bin/fm-spawn.sh creates -
#     the task record, status file, and inbox that go with the row - which such
#     a row would lack, counting as live work nobody is doing that nothing
#     later would notice (`start <id>` stays a documented direct transition);
#   - a data directory that cannot be resolved, or whose backend configuration
#     cannot be read (bin/fm-tasks-axi-lib.sh owns that diagnostic);
#   - a markdown `<data>/backlog.md` that is itself a symlink, because the
#     first write would replace the link with a private copy, exactly the fork
#     this command exists to prevent. Lifecycle transitions refuse the same file.
# Otherwise the exit status is tasks-axi's own, unless decoding a read fails;
# in that case the decoder's nonzero status is returned.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
# shellcheck source=bin/fm-t3-origin-lib.sh disable=SC1091
. "$SCRIPT_DIR/fm-t3-origin-lib.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh disable=SC1091
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh disable=SC1091
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-hold-reason-lib.sh disable=SC1091
. "$SCRIPT_DIR/fm-hold-reason-lib.sh"

usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "$0"
}

fail() {
  printf 'fm-tasks-axi: %s\n' "$*" >&2
  exit 2
}

case "${1:-}" in
  -h|--help)
    usage
    exit 0
    ;;
esac

CALLER_DIR=$(pwd)

absolute_from_caller() {  # <path-value>
  case "$1" in
    ''|-|/*) printf '%s' "$1" ;;
    *) printf '%s/%s' "$CALLER_DIR" "$1" ;;
  esac
}

ARGS=()
path_value_next=0
for arg in "$@"; do
  if [ "$path_value_next" = 1 ]; then
    ARGS+=("$(absolute_from_caller "$arg")")
    path_value_next=0
    continue
  fi
  case "$arg" in
    --file|--file=*)
      fail "this command always addresses this home's backlog at $DATA; drop --file, or run tasks-axi directly for another backlog"
      ;;
    --start)
      case "${1:-}" in
        add|create)
          fail "add --start would place a row In flight with no dispatch record; add it Queued and let bin/fm-spawn.sh start it"
          ;;
      esac
      ARGS+=("$arg")
      ;;
    --to|--*-file)
      ARGS+=("$arg")
      path_value_next=1
      ;;
    --to=*|--*-file=*)
      ARGS+=("${arg%%=*}=$(absolute_from_caller "${arg#*=}")")
      ;;
    *)
      ARGS+=("$arg")
      ;;
  esac
done

command -v tasks-axi >/dev/null 2>&1 || fail "tasks-axi is not on PATH; run bin/fm-bootstrap.sh for the install command"

FM_BACKLOG_TRANSITION_ERROR=
if ! fm_backlog_tasks_axi_addressing "$DATA"; then
  fail "${FM_BACKLOG_TRANSITION_ERROR:-data directory cannot be resolved: $DATA}"
fi

if [ -n "$FM_BACKLOG_AXI_FILE" ]; then
  if [ -L "$FM_BACKLOG_AXI_FILE" ]; then
    fail "$FM_BACKLOG_AXI_FILE is a symlink; a tasks-axi write would replace it with a regular file and fork the backlog - make it this home's real file"
  fi
  export TASKS_AXI_FILE="$FM_BACKLOG_AXI_FILE"
else
  unset TASKS_AXI_FILE
fi

if [ "${1:-}" = hold ]; then
  prev=
  for arg in "$@"; do
    case "$prev:$arg" in
      --kind:parked|*:--kind=parked)
        fail "a park is written only by bin/fm-parked-pile.sh park <id> --words '<his words>', which keeps the item's question and never dates it; for a date he names, hold a call with bin/fm-captain-hold.sh hold <id> --until <date>, or work with --kind future --until <date>"
        ;;
    esac
    prev=$arg
  done
fi
case "${1:-}" in
  hold|start|unhold)
    if fm_backlog_row_probe "$DATA" "${2:-}"; then
      if [ "$1" = start ] && [ "${FM_BACKLOG_ROW_STATE%% *}" = idea ]; then
        fail "$2 is an idea, which is never dispatched; to start it, change its kind first (update $2 --kind ship)"
      fi
      if [ "${FM_BACKLOG_ROW_STATE%% *}" != "done" ] && [ "$FM_BACKLOG_ROW_HOLD_KIND" = parked ]; then
        fail "$2 is in the captain's parked pile, which is never started, never held another way, and leaves it only on his word; bring it back with bin/fm-parked-pile.sh unpark $2, which names the way back for a park made with no record"
      fi
    fi
    ;;
esac

cd "$FM_BACKLOG_AXI_ROOT" || fail "cannot enter the backlog root $FM_BACKLOG_AXI_ROOT"
case "${1:-}" in
  show|view|list)
    set -o pipefail
    tasks-axi ${ARGS[@]+"${ARGS[@]}"} | fm_hold_reason_decode_stream
    exit $?
    ;;
  ready)
    parked=$(set -o pipefail; tasks-axi list --state queued --fields hold_kind | fm_tasks_axi_list_without_parked ids) \
      || fail "the parked rows could not be listed, so ready cannot leave them out"
    set -o pipefail
    tasks-axi ${ARGS[@]+"${ARGS[@]}"} | fm_tasks_axi_ready_without_ideas "$parked"
    exit $?
    ;;
  add|create)
    # The queued item keeps where the turn that queued it comes from (header).
    out=$(tasks-axi ${ARGS[@]+"${ARGS[@]}"})
    rc=$?
    [ -z "$out" ] || printf '%s\n' "$out"
    [ "$rc" -eq 0 ] || exit "$rc"
    id=$(printf '%s\n' "$out" | sed -n 's/^ok: added \([^ ]*\) ->.*/\1/p;s/^    "id": "\([^"]*\)",*$/\1/p' | head -n 1)
    [ -z "$id" ] || fm_t3_origin_queue_record "$STATE" "$id"
    exit 0
    ;;
  rm|done)
    tasks-axi ${ARGS[@]+"${ARGS[@]}"}
    rc=$?
    [ "$rc" -ne 0 ] || fm_t3_origin_queue_forget "$STATE" "${2:-}"
    exit "$rc"
    ;;
esac
exec tasks-axi ${ARGS[@]+"${ARGS[@]}"}
