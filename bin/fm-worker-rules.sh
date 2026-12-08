#!/usr/bin/env bash
# fm-worker-rules.sh - send every live worker the worker-facing rules that
# changed after its instructions were written.
#
# Usage:
#   fm-worker-rules.sh stale
#   fm-worker-rules.sh diff <task-id>
#   fm-worker-rules.sh sync
#
# A worker reads its rules once, from its launch instructions
# (data/<id>/launch-brief.md, which bin/fm-spawn.sh writes at every launch and
# relaunch: the role contract from bin/fm-dod-lib.sh's fm_brief_worker_role,
# then data/<id>/brief.md, which ends with the standing sections
# bin/fm-brief-standing-lib.sh renders from the code root's preferences/ files
# and the home's config/brief-include.md). Those are the worker-facing texts
# that change under running workers: the standing sections whenever a
# preference file or the home's include is edited, and the role contract
# whenever firstmate's code is updated. The rest of a brief is the task's own:
# its rules, delivery contract, and task text are scaffolded once from that
# task's arguments and may be adjusted by hand, so they are never compared.
#
# A live worker is a ship or scout task recorded in this home; a secondmate
# charter carries neither text. Its carried text is data/<id>/worker-rules.md
# while that record's first line binds it to the task's current launch
# instructions, by their inode and content (launch_id), and otherwise the
# launch instructions themselves (data/<id>/brief.md for a task launched
# before launch-brief.md existed). The worker is stale when its carried text
# does not hold, verbatim, the role contract and the standing sections
# rendered now. Comparing renderings, rather than watching for edits, is what
# makes a change impossible to miss: it does not matter how the text changed
# (an edit tool, a shell, a merge, a self-update) or whether that was before or
# after the worker launched. A relaunch rewrites the launch instructions from
# the same brief, which unbinds the record, so the new agent is sent the change
# again.
#
# stale  Print "<task-id><TAB><changed sections>" for each stale live worker.
#        Read-only.
# diff   Print the message sync sends <task-id>: the role contract in full when
#        it changed, and a unified diff of the standing sections from the
#        worker's copy to the current one (the current sections in full when a
#        diff of the sections cannot show the change). Read-only; exits 1 when
#        the task is not stale.
# sync   Firstmate's watcher runs this on every cycle. It returns at once when
#        the content of every input (the live task ids, each one's launch
#        instructions and record, the standing files, and the code that renders
#        the role and the sections) is what it was at the last run;
#        state/.worker-rules-seen holds that digest. Otherwise it sends each
#        stale worker its message through bin/fm-send.sh (a durable
#        steering-inbox record, local or remote alike), queues one `check`
#        wake naming the changed sections, the workers sent them, and any
#        send that failed, printed on stdout for the watcher to wake with, and
#        only then records what each worker sent the change now carries in
#        data/<id>/worker-rules.md. A wake that cannot be queued records
#        nothing, so the next cycle sends and reports it all again.
#        A failed send is reported once per worker and change
#        (state/.worker-rules-unsent) rather than retried every cycle, and the
#        wake says how to send it by hand. Prints nothing when no worker was
#        stale. When the standing sections cannot be rendered (a refused
#        preference file or include), it queues one `check` wake per refusal
#        naming it, records the refusal in state/.worker-rules-seen in place
#        of the digest, and exits 1 every cycle until the refusal is fixed.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
SEEN="$STATE/.worker-rules-seen"
UNSENT="$STATE/.worker-rules-unsent"
STANDING_HEADINGS=('# Shared preferences' '# Home brief additions')

# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-brief-standing-lib.sh
. "$SCRIPT_DIR/fm-brief-standing-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"

die() { printf 'fm-worker-rules: %s\n' "$1" >&2; exit "${2:-1}"; }
usage() { sed -n '2,/^[^#]/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-worker-rules.XXXXXX") || die "cannot make a scratch directory"
trap 'rm -rf -- "$WORK"' EXIT

digest() { cksum < "$1" | awk '{ print $1 "-" $2 }'; }  # <file>

# launch_id <file>: the launch instructions' identity, its inode and content.
# bin/fm-spawn.sh publishes them by rename at every launch and relaunch, so a
# relaunch that writes the same text still reads as new launch instructions.
# shellcheck disable=SC2012 # One known path; ls -i is the portable inode read.
launch_id() { printf '%s-%s' "$(ls -di -- "$1" | awk '{ print $1 }')" "$(digest "$1")"; }

# live_tasks: the ship and scout task ids recorded in this home, one per line.
live_tasks() {
  local id
  compgen -G "$STATE/*.meta" >/dev/null || return 0
  # One read of every record: sync runs on every watcher cycle.
  awk '
    index($0, "kind=") == 1 { kind[FILENAME] = substr($0, 6) }
    END { for (f in kind) if (kind[f] == "ship" || kind[f] == "scout") print f }
  ' "$STATE"/*.meta 2>/dev/null | while IFS= read -r id; do
    id=${id##*/}
    id=${id%.meta}
    ! fm_task_id_path_safe "$id" || printf '%s\n' "$id"
  done | sort
}

# launch_file <id>: the task's launch instructions.
launch_file() {
  if [ -f "$DATA/$1/launch-brief.md" ]; then
    printf '%s' "$DATA/$1/launch-brief.md"
  elif [ -f "$DATA/$1/brief.md" ]; then
    printf '%s' "$DATA/$1/brief.md"
  else
    return 1
  fi
}

# carried_file <id> <launch-file>: the text the worker carries now.
carried_file() {
  local rec="$DATA/$1/worker-rules.md"
  if [ -f "$rec" ] && [ "$(head -n 1 "$rec")" = "launch=$(launch_id "$2")" ]; then
    printf '%s' "$rec"
  else
    printf '%s' "$2"
  fi
}

# holds <file> <needle-file>: the file contains the needle's text verbatim. An
# empty needle is held by any file.
holds() {
  [ -s "$2" ] || return 0
  awk 'FNR == NR { n = n $0 "\n"; next } { h = h $0 "\n" } END { exit !(index(h, n) > 0) }' "$2" "$1"
}

# standing_of <file>: the standing sections a file carries, each heading
# followed by its body without trailing blank lines, read by the brief's own
# heading reader.
standing_of() {
  local heading
  for heading in "${STANDING_HEADINGS[@]}"; do
    fm_brief_heading_present "$1" "$heading" || continue
    printf '%s\n%s\n' "$heading" "$(fm_brief_heading_body "$1" "$heading")"
  done
}

# render_now: write the standing sections rendered now to $WORK/standing.
render_now() {
  local text
  text=$(fm_brief_standing_render "$FM_ROOT" "$CONFIG" 2>"$WORK/render-err") || {
    cat "$WORK/render-err" >&2
    return 1
  }
  if [ -n "$text" ]; then printf '%s\n' "$text" > "$WORK/standing"; else : > "$WORK/standing"; fi
}

# check_task <id>: set CHANGED to the task's stale sections (empty when it
# carries the current text), LAUNCH and CARRIED to its files, and write its
# current role contract to $WORK/role. Returns 1 when the task has no launch
# instructions to compare.
check_task() {
  local id=$1 heading old_has new_has
  CHANGED=
  LAUNCH=$(launch_file "$id") || return 1
  CARRIED=$(carried_file "$id" "$LAUNCH")
  fm_brief_worker_role "$STATE" "$id" "$FM_ROOT" > "$WORK/role"
  holds "$CARRIED" "$WORK/role" || CHANGED="worker role contract"
  if [ -s "$WORK/standing" ]; then
    holds "$CARRIED" "$WORK/standing" && return 0
  else
    standing_of "$CARRIED" > "$WORK/standing-old"
    [ -s "$WORK/standing-old" ] || return 0
  fi
  for heading in "${STANDING_HEADINGS[@]}"; do
    old_has=0 new_has=0
    fm_brief_heading_present "$CARRIED" "$heading" && old_has=1
    fm_brief_heading_present "$WORK/standing" "$heading" && new_has=1
    if [ "$old_has" != "$new_has" ] \
      || [ "$(fm_brief_heading_body "$CARRIED" "$heading")" != "$(fm_brief_heading_body "$WORK/standing" "$heading")" ]; then
      CHANGED="$CHANGED${CHANGED:+, }${heading#\# }"
    fi
  done
  # The text differs where no single section shows it (an include with a
  # top-level heading of its own): name both sections.
  case "$CHANGED" in
    *Shared*|*Home*) ;;
    *) CHANGED="$CHANGED${CHANGED:+, }Shared preferences and Home brief additions" ;;
  esac
}

# message <id>: the change message for a task check_task found stale.
message() {
  local changes
  printf '%s\n' "Firstmate: worker-facing rules in your instructions changed after they were written. What follows replaces the matching parts of your instructions from now on; where a rule was removed, stop following it, and let go of anything you hold only because of it (a lock, a placeholder job, a wait)."
  if ! holds "$CARRIED" "$WORK/role"; then
    printf '\n%s\n\n' "Your current worker role contract, in full:"
    cat "$WORK/role"
  fi
  case "$CHANGED" in
    *Shared*|*Home*)
      standing_of "$CARRIED" > "$WORK/standing-old"
      standing_of "$WORK/standing" > "$WORK/standing-new"
      changes=$(diff -u --label 'your instructions' --label 'current' "$WORK/standing-old" "$WORK/standing-new")
      if [ -n "$changes" ]; then
        # shellcheck disable=SC2016 # Literal Markdown fence, not an expansion.
        printf '\n%s\n\n```diff\n%s\n```\n' "Changes to your standing sections (Shared preferences and Home brief additions), from your copy to the current text:" "$changes"
      else
        printf '\n%s\n' "Your standing sections now read, in full:"
        cat "$WORK/standing"
      fi
      ;;
  esac
  printf '\n%s\n' "Carry on with your task under these rules; do not append a status line only for this message."
}

cmd_stale() {
  local id
  render_now || exit 1
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    check_task "$id" || continue
    [ -z "$CHANGED" ] || printf '%s\t%s\n' "$id" "$CHANGED"
  done <<EOF
$(live_tasks)
EOF
}

cmd_diff() {
  local id=${1-}
  fm_task_id_path_safe "$id" || die "invalid task id: $id" 2
  [ -f "$STATE/$id.meta" ] || die "no task $id is recorded in this home ($STATE)" 2
  render_now || exit 1
  check_task "$id" || die "task $id has no launch instructions under $DATA/$id" 2
  [ -n "$CHANGED" ] || return 1
  message "$id"
}

# inputs_digest <ids>: one digest of every input sync compares.
inputs_digest() {
  local id f launch
  local -a files=()
  while IFS= read -r f; do files+=("$f"); done <<EOF
$(fm_brief_preference_files "$FM_ROOT")
$(fm_brief_include_file "$CONFIG")
$SCRIPT_DIR/fm-dod-lib.sh
$SCRIPT_DIR/fm-brief-standing-lib.sh
EOF
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    launch=$(launch_file "$id") && files+=("$launch")
    files+=("$DATA/$id/worker-rules.md")
  done <<EOF
$1
EOF
  local -a present=()
  for f in "${files[@]}"; do [ -f "$f" ] && present+=("$f"); done
  {
    printf '%s\n%s\n%s\n' "$FM_ROOT" "$STATE" "$1"
    [ "${#present[@]}" -eq 0 ] || { ls -di -- "${present[@]}"; wc -c -- "${present[@]}"; cat -- "${present[@]}"; }
  } 2>/dev/null | cksum | awk '{ print $1 "-" $2 }'
}

cmd_sync() {
  local ids id seen_now want key sent='' failed='' sections='' unsent_keep='' err reason='' tmp refusal
  local -a staged=()
  [ -d "$STATE" ] || return 2
  ids=$(live_tasks)
  seen_now=$(inputs_digest "$ids")
  [ "$(cat "$SEEN" 2>/dev/null)" != "$seen_now" ] || return 0
  if ! render_now 2>/dev/null; then
    refusal="refused: $(awk 'NF { print; exit }' "$WORK/render-err" | cut -c1-300)"
    [ "$(cat "$SEEN" 2>/dev/null)" != "$refusal" ] || return 1
    reason="check: worker rules could not be rendered, so no live worker is sent a rule change until this is fixed: ${refusal#refused: }"
    fm_wake_append check "worker-rules-refused:$seen_now" "$reason" || return 1
    printf '%s\n' "$refusal" > "$SEEN"
    printf '%s\n' "$reason"
    return 1
  fi
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    check_task "$id" || continue
    [ -n "$CHANGED" ] || continue
    want=$(cat "$WORK/role" "$WORK/standing" | cksum | awk '{ print $1 "-" $2 }')
    key="$id"$'\t'"$(launch_id "$LAUNCH")"$'\t'"$want"
    if [ -f "$UNSENT" ] && grep -qxF -- "$key" "$UNSENT"; then
      unsent_keep="$unsent_keep$key"$'\n'
      continue
    fi
    message "$id" > "$WORK/message"
    if err=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-send.sh" "$id" "$(cat "$WORK/message")" 2>&1 >/dev/null); then
      if { printf 'launch=%s\n' "$(launch_id "$LAUNCH")"; cat "$WORK/role" "$WORK/standing"; } > "$DATA/$id/.worker-rules.md.$$"; then
        staged+=("$id")
      else
        rm -f -- "$DATA/$id/.worker-rules.md.$$"
      fi
      sent="$sent${sent:+, }$id"
    else
      err=$(printf '%s' "$err" | awk 'NF { print; exit }' | cut -c1-200)
      failed="$failed${failed:+; }$id (${err:-the send failed})"
      unsent_keep="$unsent_keep$key"$'\n'
    fi
    case ", $sections, " in *", $CHANGED, "*) ;; *) sections="$sections${sections:+, }$CHANGED" ;; esac
  done <<EOF
$ids
EOF
  if [ -n "$sent$failed" ]; then
    reason="check: worker rules changed ($sections) after some live workers' instructions were written"
    [ -z "$sent" ] || reason="$reason; sent each the change through its steering inbox: $sent"
    [ -z "$failed" ] || reason="$reason; could not send it to $failed - send it by hand with bin/fm-send.sh <task> \"\$(bin/fm-worker-rules.sh diff <task>)\""
    reason="$reason. Nothing more is needed unless the change ends something a worker is doing now (for example a lock or placeholder it holds under a retired rule): then steer that worker"
    if ! fm_wake_append check "worker-rules:$seen_now" "$reason"; then
      for id in ${staged[@]+"${staged[@]}"}; do rm -f -- "$DATA/$id/.worker-rules.md.$$"; done
      return 1
    fi
  fi
  for id in ${staged[@]+"${staged[@]}"}; do
    mv -f -- "$DATA/$id/.worker-rules.md.$$" "$DATA/$id/worker-rules.md"
  done
  if [ -n "$unsent_keep" ]; then
    tmp="$UNSENT.$$"
    printf '%s' "$unsent_keep" | awk '!seen[$0]++' > "$tmp" && mv -f -- "$tmp" "$UNSENT"
  else
    rm -f -- "$UNSENT"
  fi
  [ -z "$reason" ] || printf '%s\n' "$reason"
  # Recorded last: the records this run wrote change the digest, so take it now.
  inputs_digest "$ids" > "$SEEN"
}

case "${1-}" in
  stale) shift; cmd_stale ;;
  diff) shift; cmd_diff "$@" ;;
  sync) shift; cmd_sync ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 2 ;;
esac
