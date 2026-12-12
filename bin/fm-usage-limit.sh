#!/usr/bin/env bash
# fm-usage-limit.sh - act on a T3 worker stopped by a provider usage limit.
# Usage:
#   fm-usage-limit.sh move <task-id> [--instance <instance-id>]
#   fm-usage-limit.sh resume <instance-id>
#
# move: move a stopped worker to another account, at once. With no
#   --instance the account comes from the captain's account order, never from
#   the caller: when the worker is still on the account its usage-limit record
#   says it stopped on (no move since) and that account has a reset carve-out
#   that allows a reset now (bin/fm-reset-carve-out.sh allows, with worker
#   sizing's t3_home), nothing moves and it exits 5, as that reset is applied
#   instead and the worker resumed on its own account (resume below). A task
#   whose record names a purpose (fm-spawn.sh --for, purpose= in its meta)
#   runs only on that purpose's fixed account, so otherwise it exits 6 naming
#   the purpose, its account and the soonest reset known for it. Any other
#   task: bin/fm-size.sh pick --moving-from sizes the move off the account it
#   is on (the one it last moved to, else the one it stopped on) as a start of
#   the task's kind, model and effort on every other account, reset
#   carve-outs first, and names the account, or exits 6 when none has room,
#   with the soonest reset that would let it fit, for firstmate to escalate.
#   Only a Claude worker's account is picked; --instance <instance-id> is
#   firstmate's explicit choice, such as Codex where the work suits it, and
#   skips both. The move rebinds the task's T3 thread to the instance with the
#   same model and options, effort included, checked against T3's catalog and
#   proven by reading the binding back (bin/fm-t3-mcp.mjs move owns the checks
#   and refusals; a running, archived, or missing thread is refused), records
#   the move in the task's usage-limit record (bin/fm-usage-limit-lib.sh),
#   then sends the continuation through the ordinary steer (bin/fm-send.sh),
#   which rings a failed thread. This command never waits. A moved worker
#   stays on its new account.
# resume: for word that the account <instance-id> was reset (the captain's,
#   or firstmate's own applied carve-out reset), ring every worker whose
#   record says it is stopped on that account (not moved since) and whose
#   thread still reads failed, through the ordinary steer, and note
#   resumed_at. Nothing detects a reset on its own.
#
# Needs an explicit FM_HOME, as bin/fm-send.sh does. Exit 0 when everything
# asked was done; 1 when a move, record, or steer failed, or no account could
# be picked (each says which); 2 invalid use; a move refusal exits with
# bin/fm-t3-mcp.mjs's own status (3 T3 refused the change, 4 a check refused
# it); 5 the stopped account's reset is to be applied instead; 6 no other
# account has room, or the task's purpose fixes its account. Nothing was moved
# on any refusal.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

[ "$#" -ge 1 ] || usage
case "$1" in -h|--help) sed -n '2,44p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
if [ -z "${FM_HOME:-}" ]; then
  echo "error: FM_HOME is not set; fm-usage-limit refuses to act without an explicit firstmate home" >&2
  exit 2
fi
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-usage-limit-lib.sh
. "$SCRIPT_DIR/fm-usage-limit-lib.sh"

MOVE_TEXT="Your last run stopped on a provider usage limit, so firstmate moved this thread to another account. Continue the task from where you left off; your brief, status file and work on disk are unchanged."
RESUME_TEXT="The account your last run stopped on has been reset. Continue the task from where you left off."

# t3_thread_of <task>: the task's T3 thread, refusing a task this home does not
# record on the t3code backend.
t3_thread_of() {
  local meta="$STATE/$1.meta" backend thread
  [ -f "$meta" ] || { echo "error: no task $1 recorded in $STATE" >&2; return 1; }
  backend=$(fm_backend_of_meta "$meta")
  [ "$backend" = t3code ] || { echo "error: $1 runs on backend=$backend; only a T3 Code worker can be moved between accounts" >&2; return 1; }
  thread=$(fm_backend_target_of_meta "$meta")
  [ -n "$thread" ] || { echo "error: $1 records no T3 thread" >&2; return 1; }
  printf '%s' "$thread"
}

steer() {  # <task> <text>
  "$SCRIPT_DIR/fm-send.sh" "$1" "$2"
}

# picked_instance <task>: the account the captain's account order
# moves the stopped task to, on stdout; exits 5 or 6 (header) or 1 with why.
# Only a worker still on the account it stopped on can have that account's
# reset applied; a moved one is sized off the account it moved to. Carve-outs
# read the T3 home worker sizing reads.
picked_instance() {
  local id=$1 rec stopped moved current meta harness model allows rc=0 target t3_home='' purpose fixed reset
  rec=$(fm_usage_limit_path "$STATE" "$id")
  stopped=$(fm_usage_limit_get "$rec" instance)
  moved=$(fm_usage_limit_get "$rec" moved_to)
  current=${moved:-$stopped}
  [ -n "$current" ] || { echo "error: $id has no usage-limit record naming the account it stopped on; pass --instance" >&2; return 1; }
  meta="$STATE/$id.meta"
  harness=$(fm_meta_get "$meta" harness)
  [ "$harness" = claude ] || { echo "error: $id runs harness ${harness:-unknown}; only a Claude worker's account is picked, so pass --instance" >&2; return 1; }
  [ ! -f "$CONFIG/worker-sizing.json" ] || t3_home=$(jq -r '.t3_home // empty' "$CONFIG/worker-sizing.json" 2>/dev/null) || t3_home=
  if [ -z "$moved" ] && allows=$(FM_HOME=$FM_HOME "$SCRIPT_DIR/fm-reset-carve-out.sh" allows "$stopped" ${t3_home:+--t3-home "$t3_home"} 2>/dev/null); then
    printf 'not moved: %s can apply a banked reset now (%s)\napply that banked reset, then run bin/fm-usage-limit.sh resume %s; --instance moves it anyway\n' \
      "$stopped" "$allows" "$stopped"
    return 5
  fi
  purpose=$(fm_meta_get "$meta" purpose)
  if [ -n "$purpose" ]; then
    fixed=$(jq -r --arg p "$purpose" '.purposes[$p].account // empty' "$CONFIG/worker-sizing.json" 2>/dev/null) || fixed=
    reset=unknown
    [ -n "$moved" ] || [ -z "$fixed" ] || [ "$fixed" != "$stopped" ] || reset=$(fm_usage_limit_reset_text "$(fm_usage_limit_get "$rec" reset)")
    printf 'not moved: %s is a %s job, which runs only on its fixed account %s (soonest reset: %s); escalate to the captain with the account and reset time, or --instance moves it anyway\n' \
      "$id" "$purpose" "${fixed:-unknown (config/worker-sizing.json names no such purpose)}" "$reset"
    return 6
  fi
  model=$(fm_usage_limit_get "$rec" model)
  case "$model" in ''|-) model=$(fm_meta_get "$meta" model) ;; esac
  target=$(FM_HOME=$FM_HOME FM_STATE_OVERRIDE=$STATE "$SCRIPT_DIR/fm-size.sh" pick --task "$id" --kind "$(fm_meta_get "$meta" kind)" \
    --model "${model:-default}" --effort "$(fm_meta_get "$meta" effort)" --backend t3code --moving-from "$current" </dev/null) || rc=$?
  case "$rc" in
    0) ;;
    76) echo "not moved: no account but $current has room for $id (the sizing lines above name the soonest reset); escalate to the captain with the account and reset time"; return 6 ;;
    *) echo "error: sizing the move of $id failed (exit $rc); pass --instance" >&2; return 1 ;;
  esac
  [ -n "$target" ] || { echo "error: worker sizing picked no account for $id (is config/worker-sizing.json present?); pass --instance" >&2; return 1; }
  printf '%s\n' "$target"
}

cmd_move() {
  local id thread target='' out rc=0 rec from
  case "$#" in
    1) ;;
    3) [ "$2" = --instance ] && [ -n "$3" ] || usage; target=$3 ;;
    *) usage ;;
  esac
  id=$1
  case "$id" in ''|*[!A-Za-z0-9._-]*) echo "error: '$id' is not a task id" >&2; exit 2 ;; esac
  thread=$(t3_thread_of "$id") || exit 1
  if [ -z "$target" ]; then
    target=$(picked_instance "$id") || rc=$?
    if [ "$rc" -ne 0 ]; then
      [ -z "$target" ] || printf '%s\n' "$target"
      exit "$rc"
    fi
  fi
  fm_backend_source t3code || exit 1
  out=$(fm_backend_t3code_move "$thread" "$target") || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '%s\n' "$out"
    echo "error: $id was not moved to $target" >&2
    exit "$rc"
  fi
  from=$(printf '%s' "$out" | fm_backend_t3code_json_get from) || from=
  rec=$(fm_usage_limit_path "$STATE" "$id")
  if [ ! -f "$rec" ]; then
    printf 'thread=%s\ninstance=%s\nat=%s\n' "$thread" "$from" "$(date +%s)" > "$rec" || {
      echo "error: $id moved from ${from:-its account} to $target, but the move could not be recorded at $rec; the continuation was not sent" >&2
      exit 1
    }
  fi
  if ! { fm_usage_limit_note "$rec" moved_to "$target" && fm_usage_limit_note "$rec" moved_at "$(date +%s)"; }; then
    echo "error: $id moved from ${from:-its account} to $target, but the move could not be recorded at $rec; the continuation was not sent" >&2
    exit 1
  fi
  if ! steer "$id" "$MOVE_TEXT"; then
    echo "error: $id moved from ${from:-its account} to $target, but the continuation steer failed; resend it with bin/fm-send.sh" >&2
    exit 1
  fi
  echo "moved $id from ${from:-its account} to $target and sent the continuation"
}

cmd_resume() {
  local account rec id thread meta n=0 failed=0
  [ "$#" -eq 1 ] && [ -n "$1" ] || usage
  account=$1
  fm_backend_source t3code || exit 1
  for rec in "$STATE"/*.usage-limit; do
    [ -f "$rec" ] || continue
    id=$(basename "$rec" .usage-limit)
    [ "$(fm_usage_limit_get "$rec" instance)" = "$account" ] || continue
    [ -z "$(fm_usage_limit_get "$rec" moved_to)" ] || continue
    meta="$STATE/$id.meta"
    [ -f "$meta" ] || continue
    [ "$(fm_backend_of_meta "$meta")" = t3code ] || continue
    thread=$(fm_backend_target_of_meta "$meta")
    [ -n "$thread" ] && [ "$thread" = "$(fm_usage_limit_get "$rec" thread)" ] || continue
    if [ "$(fm_backend_t3code_probe "$thread")" != error ]; then
      echo "skipped $id: its thread no longer reads stopped"
      continue
    fi
    n=$((n + 1))
    if steer "$id" "$RESUME_TEXT"; then
      fm_usage_limit_note "$rec" resumed_at "$(date +%s)" || echo "error: $id was rung but resumed_at could not be recorded in $rec" >&2
      echo "resumed $id"
    else
      echo "error: the resume steer to $id failed; resend it with bin/fm-send.sh" >&2
      failed=1
    fi
  done
  [ "$n" -gt 0 ] || echo "no worker is recorded as stopped on account $account"
  return "$failed"
}

sub=$1
shift
case "$sub" in
  move) cmd_move "$@" ;;
  resume) cmd_resume "$@" ;;
  *) usage ;;
esac
