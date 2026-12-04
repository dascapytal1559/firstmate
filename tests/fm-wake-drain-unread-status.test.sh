#!/usr/bin/env bash
# tests/fm-wake-drain-unread-status.test.sh - drain must surface every still-
# unread informational status line since the last presentation, not only the
# newest line. This is a portable tests/ regression: the drain decides WHICH
# status lines to surface, so the real drain/classify functions over crafted
# status logs are sufficient (no harness). The incident this pins: a `note:`
# answer immediately followed by a routine `note:` was buried because the
# annotation kept only the newest line and `note:` never folds into OPEN
# DECISIONS.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

DRAIN="$ROOT/bin/fm-wake-drain.sh"

TMP_ROOT=$(fm_test_tmproot fm-wake-drain-unread-status-tests)

# These regressions exercise status presentation on a home that does not run
# the supervision host, so its BRANCH OUTCOMES section stays out of the drain;
# the explicit off file pins that posture on every primary instead of reading
# the code root's config (bin/fm-supervision-engine-lib.sh owns the gate).
mkdir -p "$TMP_ROOT/config"
: > "$TMP_ROOT/config/supervision-host-off"
export FM_CONFIG_OVERRIDE="$TMP_ROOT/config"

# Establish the durable last-presentation cursor by draining once over a
# bootstrap line so later appends are "new since last drain".
prime_cursor() {  # <state> <status-file>
  local state=$1 status=$2
  printf 'note: bootstrap cursor line\n' > "$status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>/dev/null \
    || fail "bootstrap drain failed while priming the unread cursor"
}

test_incident_note_answer_buried_under_routine_note_surfaces_both() {
  local dir state out status
  dir=$(make_case incident-buried-note)
  state="$dir/state"
  out="$dir/drain.out"
  status="$state/task1.status"
  prime_cursor "$state" "$status"

  printf 'note: captain said use REST not RPC\n' >> "$status"
  printf 'note: re-read acknowledgement\n' >> "$status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on the incident shape"

  grep -F 'UNREAD STATUS' "$out" >/dev/null \
    || fail "the incident shape produced no UNREAD STATUS section: $(cat "$out")"
  grep -F 'task1 note: captain said use REST not RPC' "$out" >/dev/null \
    || fail "the buried answer note was not surfaced: $(cat "$out")"
  grep -F 'task1 note: re-read acknowledgement' "$out" >/dev/null \
    || fail "the newest routine note was dropped while surfacing the answer: $(cat "$out")"
  pass "a note: answer buried under a later routine note: is surfaced with both lines"
}

test_already_presented_notes_are_not_replayed() {
  local dir state out status
  dir=$(make_case no-replay)
  state="$dir/state"
  out="$dir/drain.out"
  status="$state/task2.status"
  prime_cursor "$state" "$status"

  printf 'note: captain said use REST not RPC\n' >> "$status"
  printf 'note: re-read acknowledgement\n' >> "$status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "first drain of unread notes failed"
  grep -F 'captain said use REST not RPC' "$out" >/dev/null \
    || fail "setup error: first drain did not surface the answer note"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "second drain after presentation failed"
  if grep -F 'captain said use REST not RPC' "$out" >/dev/null; then
    fail "an already-presented answer note was replayed as new: $(cat "$out")"
  fi
  if grep -F 're-read acknowledgement' "$out" >/dev/null; then
    fail "an already-presented routine note was replayed as new: $(cat "$out")"
  fi
  if grep -F 'UNREAD STATUS' "$out" >/dev/null; then
    fail "the second drain reprinted an UNREAD STATUS section with no new lines: $(cat "$out")"
  fi
  pass "already-presented note: lines are not re-surfaced on the next drain"
}

test_brand_new_note_after_presentation_is_surfaced() {
  local dir state out status
  dir=$(make_case brand-new-note)
  state="$dir/state"
  out="$dir/drain.out"
  status="$state/task3.status"
  prime_cursor "$state" "$status"

  printf 'note: first answer\n' >> "$status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain of the first note failed"
  grep -F 'task3 note: first answer' "$out" >/dev/null \
    || fail "setup error: first note was not presented"

  printf 'note: follow-up after ack\n' >> "$status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain of the brand-new note failed"
  grep -F 'task3 note: follow-up after ack' "$out" >/dev/null \
    || fail "a brand-new note after presentation was not surfaced: $(cat "$out")"
  if grep -F 'task3 note: first answer' "$out" >/dev/null; then
    fail "the already-presented first note was replayed next to the new one: $(cat "$out")"
  fi
  pass "a brand-new note: after presentation is surfaced without replaying handled lines"
}

test_signal_annotation_surfaces_every_unread_note_not_only_the_newest() {
  local dir state out err status
  dir=$(make_case signal-annotation)
  state="$dir/state"
  out="$dir/drain.out"
  err="$dir/drain.err"
  status="$state/task4.status"
  prime_cursor "$state" "$status"

  printf 'note: captain said use REST not RPC\n' >> "$status"
  printf 'note: re-read acknowledgement\n' >> "$status"
  append_wake "$state" signal task4.status "signal: task4.status" \
    || fail "queueing the incident-shape status signal failed"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" 2> "$err" \
    || fail "signal drain failed on the incident shape"

  grep -F 'unread wake-EVENT since last drain, not current state: task4.status: note: captain said use REST not RPC' "$out" >/dev/null \
    || fail "the signal annotation dropped the buried answer note: $(cat "$out")"
  grep -F 'latest wake-EVENT observed at drain, not current state: task4.status: note: re-read acknowledgement' "$out" >/dev/null \
    || fail "the signal annotation dropped the newest routine note: $(cat "$out")"
  grep "$(printf '\tsignal\ttask4.status\t')" "$out" >/dev/null \
    || fail "surfacing unread notes hid the authoritative raw wake row"
  pass "a queued status signal annotates every unread note, not only the newest"
}

test_pending_reply_resolution_surfaces_once() {
  local dir state out status
  dir=$(make_case pending-reply-resolution)
  state="$dir/state"
  out="$dir/drain.out"
  status="$state/task5.status"
  prime_cursor "$state" "$status"

  printf 'blocked [key=pending-reply-abcdef0123456789]: pending-reply-missed: task=task5 pending-reply-id=abcdef0123456789 request=ship it\n' >> "$status"
  append_wake "$state" signal task5.status "signal: task5.status" \
    || fail "queueing the pending-reply request signal failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null \
    || fail "drain failed while acknowledging the pending-reply request"
  {
    printf 'resolved [key=pending-reply-abcdef0123456789]: pending-reply-resolved: task=task5 pending-reply-id=abcdef0123456789 via=status\n'
    printf 'note: re-read acknowledgement\n'
  } >> "$status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a pending-reply resolution"

  grep -F 'pending-reply-resolved: task=task5 pending-reply-id=abcdef0123456789 via=status' "$out" >/dev/null \
    || fail "the pending-reply resolution was buried under the later note: $(cat "$out")"
  grep -F 'task5 note: re-read acknowledgement' "$out" >/dev/null \
    || fail "the trailing note was not surfaced with the pending-reply resolution: $(cat "$out")"
  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "the pending-reply resolution did not close its open decision: $(cat "$out")"
  fi

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "second drain after pending-reply presentation failed"
  if grep -F 'pending-reply-resolved:' "$out" >/dev/null; then
    fail "an already-presented pending-reply resolution was replayed: $(cat "$out")"
  fi
  pass "a pending-reply resolution buried under a later note surfaces once and closes OPEN DECISIONS"
}

# The watcher's pending-reply close goes through the self-announced append, so
# it records its bytes as this home's own and never wakes. The drain must still
# present that reserved-key resolution in UNREAD STATUS, its only guaranteed
# presentation.
test_self_announced_pending_reply_close_still_surfaces() {
  local dir state out status corr
  dir=$(make_case self-announced-pending-reply)
  state="$dir/state"
  out="$dir/drain.out"
  status="$state/task6.status"

  run_pending_reply() {
    FM_STATE_OVERRIDE="$state" FM_PENDING_REPLY_NOW=5000 bash -c '
      . "$1"; . "$2"; shift 2; "$@"
    ' _ "$ROOT/bin/fm-pending-reply-lib.sh" "$ROOT/bin/fm-wake-lib.sh" "$@"
  }

  corr=$(run_pending_reply fm_pending_reply_create "$dir" "$state" task6 "ship it") \
    || fail "could not create the pending-reply record"
  run_pending_reply fm_pending_reply_mark_delivered "$state" "$corr" \
    || fail "could not mark the pending-reply request delivered"
  FM_STATE_OVERRIDE="$state" FM_PENDING_REPLY_NOW=5000 bash -c '
    . "$1"; rec=$(fm_pending_reply_path "$2" "$3")
    fm_pending_reply_set "$rec" phase escalated && fm_pending_reply_set "$rec" escalated_epoch 4950
  ' _ "$ROOT/bin/fm-pending-reply-lib.sh" "$state" "$corr" \
    || fail "could not mark the pending-reply request escalated"

  printf 'blocked [key=pending-reply-%s]: pending-reply-missed: task=task6 pending-reply-id=%s request=ship it\n' \
    "$corr" "$corr" > "$status"
  prime_status_seen "$state" "$status" || fail "could not mark the status file surfaced"
  append_wake "$state" signal task6.status "signal: task6.status" \
    || fail "queueing the pending-reply escalation signal failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null || fail "drain of the escalation failed"
  printf 'done [corr=%s]: shipped after all\n' "$corr" >> "$status"
  prime_status_seen "$state" "$status" || fail "could not mark the status file surfaced"
  append_wake "$state" signal task6.status "signal: task6.status" \
    || fail "queueing the delayed reply signal failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null || fail "drain of the delayed reply failed"

  run_pending_reply fm_pending_reply_try_resolve "$state" "$corr" \
    || fail "the delayed reply did not resolve the pending-reply record"
  sed -E 's/ \[at=[0-9]+\]//' "$status" \
    | grep -F "resolved [key=pending-reply-$corr]: pending-reply-resolved:" >/dev/null \
    || fail "the resolve did not append the escalation close: $(cat "$status")"
  [ -s "$state/.task6.home-appends" ] \
    || fail "the escalation close did not go through the self-announced append"
  run_pending_reply fm_wake_signal_seen_current "$state" "$status" \
    || fail "the self-announced escalation close was left to re-wake this home"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain after the escalation close failed"
  sed -E 's/ \[at=[0-9]+\]//' "$out" \
    | grep -F "task6 resolved [key=pending-reply-$corr]: pending-reply-resolved: task=task6 pending-reply-id=$corr" >/dev/null \
    || fail "the self-announced pending-reply resolution was hidden from UNREAD STATUS: $(cat "$out")"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "second drain after the escalation close failed"
  if grep -F 'pending-reply-resolved:' "$out" >/dev/null; then
    fail "an already-presented self-announced resolution was replayed: $(cat "$out")"
  fi
  pass "a self-announced pending-reply close does not wake yet still surfaces once in UNREAD STATUS"
}

test_unread_output_over_cap_remains_recoverable() {
  local dir state out status i payload
  dir=$(make_case unread-over-cap)
  state="$dir/state"
  out="$dir/drain.out"
  status="$state/task-cap.status"
  prime_cursor "$state" "$status"
  payload=$(printf '%0180d' 0)
  i=1
  while [ "$i" -le 30 ]; do
    printf 'note: overflow-%02d %s\n' "$i" "$payload" >> "$status"
    i=$((i + 1))
  done

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed for unread output over the former cap"
  grep -F 'task-cap note: overflow-01' "$out" >/dev/null \
    || fail "the first over-cap note was not surfaced"
  grep -F 'task-cap note: overflow-30' "$out" >/dev/null \
    || fail "a later note vanished behind the unread byte cap: $(cat "$out")"
  if grep -F 'more omitted' "$out" >/dev/null; then
    fail "the unread section still omitted complete lines: $(cat "$out")"
  fi
  pass "unread status over the former byte cap preserves every line"
}

test_snapshot_does_not_ack_a_later_append() {
  local dir state status first second
  dir=$(make_case snapshot-append)
  state="$dir/state"
  status="$state/task-race.status"
  prime_cursor "$state" "$status"
  printf 'note: included in presentation snapshot\n' >> "$status"

  FM_STATE_OVERRIDE="$state" bash -c '
    set -u
    . "$1/bin/fm-wake-lib.sh"
    . "$1/bin/fm-classify-lib.sh"
    snapshot=$(status_presentation_snapshot "$STATE")
    scan_unread_surface_snapshot "$STATE" "$snapshot" > "$2"
    printf "note: appended after presentation snapshot\n" >> "$STATE/task-race.status"
    scan_open_decisions_snapshot "$STATE" "$snapshot" >/dev/null
    status_commit_presentation_snapshot "$STATE" "$snapshot"
    scan_unread_surface_lines "$STATE" > "$3"
  ' _ "$ROOT" "$dir/first" "$dir/second" || fail "snapshot race exercise failed"
  first=$(cat "$dir/first")
  second=$(cat "$dir/second")
  case "$first" in *'included in presentation snapshot'*) ;; *) fail "snapshot omitted the line it captured: $first" ;; esac
  case "$first" in *'appended after presentation snapshot'*) fail "snapshot read beyond its endpoint: $first" ;; esac
  case "$second" in *'appended after presentation snapshot'*) ;; *) fail "fold advancement swallowed a post-snapshot append: $second" ;; esac
  case "$second" in *'included in presentation snapshot'*) fail "the next scan replayed a presented line: $second" ;; esac
  pass "presentation cursor advances only through its captured endpoint"
}

test_retired_task_id_starts_new_status_unread() {
  local dir state out offset event old_ident
  dir=$(make_case retired-task-reuse)
  state="$dir/state"
  out="$dir/drain.out"
  printf 'note: old reused-task history\n' > "$state/reused.status"
  printf 'note: stable neighboring history\n' > "$state/neighbor.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null \
    || fail "drain failed while acknowledging pre-retirement histories"

  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1/bin/fm-wake-lib.sh"
    . "$1/bin/fm-classify-lib.sh"
    _fm_open_decisions_file_ident "$STATE/reused.status" > "$2"
    printf "40@$(cat "$2")" > "$(status_signal_seen_marker_path "$STATE" reused)"
    printf "40@$(cat "$2")" > "$(status_heartbeat_seen_marker_path "$STATE" reused)"
    printf "40@$(cat "$2")" > "$(status_daemon_seen_marker_path "$STATE" reused)"
    ledger=$(status_home_appends_path "$STATE/reused.status")
    status_home_appends_record "$STATE/reused.status" 0 12 || exit 1
    [ -f "$ledger" ] || exit 1
    mkdir -p "$ledger.lock" || exit 1
    printf "%s\n" 2147483646 > "$ledger.lock/pid" || exit 1
    status_retire_presentation_task "$STATE" reused || exit 1
    for marker in \
      "$(status_signal_seen_marker_path "$STATE" reused)" \
      "$(status_heartbeat_seen_marker_path "$STATE" reused)" \
      "$(status_daemon_seen_marker_path "$STATE" reused)" \
      "$ledger" "$ledger.lock"; do
      [ ! -e "$marker" ] && [ ! -L "$marker" ] || exit 1
    done
  ' _ "$ROOT" "$dir/old-ident" || fail "retiring the reused task presentation state failed"
  printf 'blocked: release host unavailable\nworking: routine padding after the reused task started again\nnote: first event from reused task id\n' \
    > "$state/reused.status"
  old_ident=$(cat "$dir/old-ident")
  printf '40@%s' "$old_ident" > "$state/.seen-reused_status"
  offset=$(bash -c '
    . "$1/bin/fm-wake-lib.sh"
    . "$1/bin/fm-classify-lib.sh"
    fm_wake_signal_seen_size "$2" "$2/reused.status"
  ' _ "$ROOT" "$state")
  [ "$offset" = 0 ] || fail "a retired file identity restored a stale offset after task reuse"
  event=$(bash -c '
    . "$1/bin/fm-classify-lib.sh"
    status_span_first_actionable "$2/reused.status" "$3"
  ' _ "$ROOT" "$state" "$offset")
  [ "$event" = 'blocked: release host unavailable' ] \
    || fail "retired supervision offsets hid the replacement task blocker: $event"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" \
    || fail "drain failed after reusing a retired task id"
  grep -F 'reused note: first event from reused task id' "$out" >/dev/null \
    || fail "the retired manifest row skipped the new task prefix: $(cat "$out")"
  if grep -F 'stable neighboring history' "$out" >/dev/null; then
    fail "retiring one task replayed a neighboring task's handled history: $(cat "$out")"
  fi
  pass "a reused task id starts its replacement status log unread at byte zero"
}

test_weak_identity_still_presents_and_advances() {
  local dir state out second reader
  dir=$(make_case weak-identity); state="$dir/state"
  out="$dir/first.out"; second="$dir/second.out"; reader="$dir/identity-reader"
  printf '#!/usr/bin/env bash\nprintf "weak:7:8"\n' > "$reader"; chmod +x "$reader"
  printf 'needs-decision [key=release]: choose target\nnote: release context attached\n' > "$state/weak.status"
  FM_STATUS_IDENTITY_READER="$reader" FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" \
    || fail "drain failed with the platform-strength fallback identity"
  grep -F 'weak [key=release] needs-decision: choose target' "$out" >/dev/null \
    || fail "weak identity omitted OPEN DECISIONS: $(cat "$out")"
  grep -F 'weak note: release context attached' "$out" >/dev/null \
    || fail "weak identity omitted unread status: $(cat "$out")"
  FM_STATUS_IDENTITY_READER="$reader" FM_STATE_OVERRIDE="$state" "$DRAIN" > "$second" \
    || fail "second drain failed with the platform-strength fallback identity"
  # OPEN DECISIONS still carries the note as the decision's newest state; only
  # the UNREAD STATUS line must not come back.
  grep -F 'weak note: release context attached' "$second" >/dev/null \
    && fail "weak identity did not advance the presented-status cursor"
  grep -F 'weak [key=release] needs-decision: choose target - newest: note: release context attached' "$second" >/dev/null \
    || fail "the still-open decision lost its newest state: $(cat "$second")"
  pass "fallback identity still presents and advances status state"
}

test_snapshot_failure_is_visible() {
  local dir state out reader
  dir=$(make_case snapshot-failure); state="$dir/state"; out="$dir/drain.out"; reader="$dir/identity-reader"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$reader"; chmod +x "$reader"
  printf 'needs-decision: choose target\n' > "$state/fail.status"
  FM_STATUS_IDENTITY_READER="$reader" FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" \
    || fail "drain aborted instead of reporting its incomplete status surface"
  grep -F 'STATUS PRESENTATION INCOMPLETE:' "$out" >/dev/null \
    || fail "snapshot failure produced a silently incomplete drain: $(cat "$out")"
  pass "snapshot failures are reported visibly"
}

test_open_decisions_fold_is_unchanged() {
  local dir state out
  dir=$(make_case open-decisions-regression)
  state="$dir/state"
  out="$dir/drain.out"
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task6.status"
  printf 'working: continuing other work\n' >> "$state/task6.status"
  printf 'note: re-read acknowledgement\n' >> "$state/task6.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a buried needs-decision plus a note"

  grep -F 'task6 [key=api-shape] needs-decision: pick REST or RPC' "$out" >/dev/null \
    || fail "OPEN DECISIONS no longer surfaces a buried needs-decision: $(cat "$out")"
  grep -F 'task6 note: re-read acknowledgement' "$out" >/dev/null \
    || fail "the unread note was not surfaced alongside the still-open decision: $(cat "$out")"
  grep -F "close one by answering it: bin/fm-send.sh <task> --resolve-key <key>" "$out" >/dev/null \
    || fail "OPEN DECISIONS lost its answerer-closes hint"

  printf 'resolved [key=api-shape]: went with REST\n' >> "$state/task6.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed after resolving the keyed decision"
  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "an explicitly resolved decision still printed as open: $(cat "$out")"
  fi
  if grep -F 'pick REST or RPC' "$out" >/dev/null; then
    fail "a resolved decision leaked back through the unread surface: $(cat "$out")"
  fi
  pass "OPEN DECISIONS still folds needs-decision/blocked independently of unread notes"
}

test_empty_queue_does_not_swallow_later_signal_annotation() {
  local dir state out status
  dir=$(make_case delayed-signal-annotation)
  state="$dir/state"
  out="$dir/drain.out"
  status="$state/task-delayed.status"
  printf 'done: shipped before watcher published signal\n' > "$status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" \
    || fail "empty-queue drain failed before delayed signal publication"
  grep -F 'task-delayed done: shipped before watcher published signal' "$out" >/dev/null \
    || fail "the main-drain loss backstop did not surface the terminal event before its delayed signal: $(cat "$out")"

  append_wake "$state" signal task-delayed.status "signal: task-delayed.status" \
    || fail "publishing the delayed status signal failed"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" \
    || fail "drain failed after delayed signal publication"
  grep -F 'latest wake-EVENT observed at drain, not current state: task-delayed.status: done: shipped before watcher published signal' "$out" >/dev/null \
    || fail "the empty-queue drain acknowledged an event before its signal annotation: $(cat "$out")"
  pass "an empty-queue backstop presentation still preserves the status for its later signal annotation"
}

test_routine_working_and_covered_done_stay_silent_on_the_empty_queue() {
  local dir state out old
  dir=$(make_case silent-working)
  state="$dir/state"
  out="$dir/drain.out"
  printf 'working: on it\n' > "$state/task7.status"
  printf 'done: shipped clean\n' > "$state/task8.status"
  old=$(( $(date +%s) - 20 ))
  perl -e 'utime($ARGV[0], $ARGV[0], $ARGV[1]) or exit 1' "$old" "$state/task8.status" \
    || fail "could not age the covered done fixture"
  FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-branch-outcome.sh" append \
    --task task8 --verdict captain --summary 'shipped clean was handled' >/dev/null \
    || fail "could not record the newer branch outcome fixture"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed with routine working and covered done lines"

  if grep -F 'UNREAD STATUS' "$out" >/dev/null; then
    fail "routine working/covered done lines printed an UNREAD STATUS section: $(cat "$out")"
  fi
  if grep -F 'STATUS OUTCOME BACKSTOP' "$out" >/dev/null; then
    fail "a covered done line printed the outcome backstop: $(cat "$out")"
  fi
  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "routine working/covered done lines printed OPEN DECISIONS: $(cat "$out")"
  fi
  [ ! -s "$out" ] || fail "the empty-queue covered routine case was not silent: $(cat "$out")"
  pass "routine working and branch-covered done lines print nothing on an empty-queue drain"
}

# Session start's read is a preview (bin/fm-wake-drain.sh --preview): a harness
# may deliver its output only in part, so it must present an unread note and
# leave it unread for the drain firstmate runs in a turn.
test_preview_presents_an_unread_note_and_leaves_it_for_the_drain() {
  local dir state status summary
  dir=$(make_case preview-keeps-note)
  state="$dir/state"
  status="$state/task1.status"
  summary="$dir/summary"
  prime_cursor "$state" "$status"
  printf 'note: the answer nobody has read yet\n' >> "$status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$summary" > "$dir/preview.out" 2>&1 \
    || fail "the preview failed: $(cat "$dir/preview.out")"
  grep -F 'task1 note: the answer nobody has read yet' "$dir/preview.out" >/dev/null \
    || fail "the preview did not present the unread note: $(cat "$dir/preview.out")"
  grep -qx 'unread=1' "$summary" || fail "the preview summary did not count the unread note: $(cat "$summary")"
  grep -qx 'complete=1' "$summary" || fail "the preview summary did not report a complete read: $(cat "$summary")"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/drain.out" 2>/dev/null || fail "the drain after the preview failed"
  grep -F 'task1 note: the answer nobody has read yet' "$dir/drain.out" >/dev/null \
    || fail "the preview consumed the unread note before any drain presented it: $(cat "$dir/drain.out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/later.out" 2>/dev/null || fail "the later drain failed"
  ! grep -F 'the answer nobody has read yet' "$dir/later.out" >/dev/null \
    || fail "the drain did not take its own receipt after the preview: $(cat "$dir/later.out")"
  pass "a preview presents an unread note and leaves it unread for the next drain"
}

# write_note <state> <id> <epoch> <body>: an inbox note as bin/fm-inbox.sh
# writes one, received at <epoch>.
write_note() {
  mkdir -p "$1/inbox"
  printf 'id=%s\nat=%s\nsource=text\nannounce_marker=1\n--\n%s\n' \
    "$2" "$(date -u -r "$3" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$3" +%Y-%m-%dT%H:%M:%SZ)" "$4" > "$1/inbox/$2.note"
}

# A note's own wake is presented once, and an actor that could not act on it
# may acknowledge that wake: on 2 Dec the away session held a voice-journal
# note that was main's work, and main's restart then read "Nothing is
# waiting". So every drain, and session start's preview, lists each note not
# yet acknowledged with how long it has waited, oldest first, until it is.
test_unacknowledged_inbox_notes_stay_listed_with_their_age() {
  local dir state summary now older newer
  if ! command -v jq >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
    pass "unacknowledged inbox notes stay listed with their age (skipped: jq or python3 missing)"
    return 0
  fi
  dir=$(make_case inbox-waiting)
  state="$dir/state"
  summary="$dir/summary"
  now=$(date +%s)
  older="$((now - 3 * 3600 - 60))-Older1"
  newer="$((now - 600))-Newer2"
  write_note "$state" "$older" "$((now - 3 * 3600 - 60))" '[life-archive voice-journal, automated] a new voice journal is ready'
  write_note "$state" "$newer" "$((now - 600))" 'Discord: the export round
failed'

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/drain.out" 2>/dev/null || fail "the drain failed: $(cat "$dir/drain.out")"
  grep -F 'INBOX WAITING (' "$dir/drain.out" >/dev/null || fail "the drain listed no waiting note: $(cat "$dir/drain.out")"
  grep -Fx "$older waiting 3 h: [life-archive voice-journal, automated] a new voice journal is ready" "$dir/drain.out" >/dev/null \
    || fail "the older note was not listed with its age: $(cat "$dir/drain.out")"
  grep -Fx "$newer waiting 10 min: Discord: the export round failed" "$dir/drain.out" >/dev/null \
    || fail "the newer note was not listed on one line with its age: $(cat "$dir/drain.out")"
  [ "$(grep -n "$older waiting" "$dir/drain.out" | cut -d: -f1)" -lt "$(grep -n "$newer waiting" "$dir/drain.out" | cut -d: -f1)" ] \
    || fail "the notes were not listed oldest first: $(cat "$dir/drain.out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/again.out" 2>/dev/null || fail "the second drain failed"
  grep -F "$older waiting" "$dir/again.out" >/dev/null || fail "a presented but unacknowledged note dropped off the list"

  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$summary" > "$dir/preview.out" 2>&1 || fail "the preview failed: $(cat "$dir/preview.out")"
  grep -F "$older waiting 3 h" "$dir/preview.out" >/dev/null || fail "session start's preview did not list the waiting note"
  grep -qx 'inbox=2' "$summary" || fail "the preview summary did not count the waiting notes: $(cat "$summary")"

  FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-inbox.sh" drain --ack "$older" >/dev/null || fail "could not acknowledge the older note"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/acked.out" 2>/dev/null || fail "the drain after one acknowledgement failed"
  ! grep -F "$older" "$dir/acked.out" >/dev/null || fail "an acknowledged note was still listed: $(cat "$dir/acked.out")"
  grep -F "$newer waiting" "$dir/acked.out" >/dev/null || fail "the note still waiting was dropped"
  FM_STATE_OVERRIDE="$state" "$ROOT/bin/fm-inbox.sh" drain --ack "$newer" >/dev/null || fail "could not acknowledge the newer note"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$summary" > "$dir/empty.out" 2>&1 || fail "the preview of an empty inbox failed"
  ! grep -F 'INBOX WAITING' "$dir/empty.out" >/dev/null || fail "an empty inbox printed a section: $(cat "$dir/empty.out")"
  grep -qx 'inbox=0' "$summary" || fail "an empty inbox was counted: $(cat "$summary")"
  pass "every drain and session start's preview list each unacknowledged inbox note with its age, oldest first, until it is acknowledged"
}

# The away branch may not act on main's notes, so its drain never lists them
# or tells it to acknowledge one: on 2 Dec an actor that could not act on a note
# acknowledged it, and main's restart read "Nothing is waiting".
test_branch_drain_leaves_main_inbox_notes_to_main() {
  local dir state
  if ! command -v jq >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
    pass "the branch's drain leaves main's inbox notes to main (skipped: jq or python3 missing)"
    return 0
  fi
  dir=$(make_case inbox-branch)
  state="$dir/state"
  write_note "$state" "$(date +%s)-Main1" "$(date +%s)" 'a note that is main'"'"'s work'
  printf '1\n' > "$state/.branch-eligible-rows"
  FM_SUPERVISION_ACTOR=branch FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/branch.out" 2>&1 \
    || fail "the branch's drain failed: $(cat "$dir/branch.out")"
  ! grep -F 'INBOX WAITING' "$dir/branch.out" >/dev/null \
    || fail "the branch's drain listed main's inbox note: $(cat "$dir/branch.out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/main.out" 2>&1 || fail "main's drain failed: $(cat "$dir/main.out")"
  grep -F "a note that is main's work" "$dir/main.out" >/dev/null \
    || fail "main's drain did not list its own waiting note: $(cat "$dir/main.out")"
  pass "the away branch's drain leaves main's unacknowledged inbox notes to main"
}

# An inbox that cannot be read is not an empty inbox: session start's preview
# must not count it as nothing waiting.
test_unreadable_inbox_marks_the_preview_incomplete() {
  local dir state summary
  if ! command -v jq >/dev/null 2>&1; then
    pass "an unreadable inbox marks the preview incomplete (skipped: jq missing)"
    return 0
  fi
  dir=$(make_case inbox-unreadable)
  state="$dir/state"
  summary="$dir/summary"
  write_note "$state" "$(date +%s)-Lost1" "$(date +%s)" 'a note the preview cannot read'
  printf '#!/bin/sh\nexit 1\n' > "$dir/fakebin/python3"
  chmod +x "$dir/fakebin/python3"
  HOME="$dir" PATH="$dir/fakebin:$PATH" FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$summary" > "$dir/preview.out" 2>&1 \
    || fail "the preview failed: $(cat "$dir/preview.out")"
  grep -Fx 'INBOX WAITING: the inbox could not be read; read it with bin/fm-inbox.sh list.' "$dir/preview.out" >/dev/null \
    || fail "the preview did not say the inbox could not be read: $(cat "$dir/preview.out")"
  grep -qx 'complete=0' "$summary" || fail "an unreadable inbox left the preview complete: $(cat "$summary")"
  HOME="$dir" PATH="$dir/fakebin:$PATH" FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/drain.out" 2>&1 \
    || fail "an unreadable inbox changed the drain's exit status: $(cat "$dir/drain.out")"
  grep -F 'INBOX WAITING: the inbox could not be read' "$dir/drain.out" >/dev/null \
    || fail "the drain did not say the inbox could not be read: $(cat "$dir/drain.out")"
  pass "an inbox that cannot be read is named and marks session start's preview incomplete, never empty"
}

# A home with no cursor manifest reads each offset from the legacy per-task
# cursor the OPEN DECISIONS fold advances. The preview runs that fold, so it
# must pin the offsets first or the next drain would read the note as shown.
test_preview_keeps_a_note_unread_on_a_home_with_only_legacy_cursors() {
  local dir state status
  dir=$(make_case preview-legacy-cursor)
  state="$dir/state"
  status="$state/task1.status"
  prime_cursor "$state" "$status"
  rm -f "$state/.status-presentation-cursor"
  printf 'note: written before the manifest existed\n' >> "$status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$dir/summary" > "$dir/preview.out" 2>&1 \
    || fail "the preview failed on a legacy-cursor home: $(cat "$dir/preview.out")"
  grep -F 'task1 note: written before the manifest existed' "$dir/preview.out" >/dev/null \
    || fail "the preview did not present the note on a legacy-cursor home: $(cat "$dir/preview.out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$dir/drain.out" 2>/dev/null || fail "the drain after the preview failed"
  grep -F 'task1 note: written before the manifest existed' "$dir/drain.out" >/dev/null \
    || fail "the preview's fold moved the legacy cursor past a note no drain had presented: $(cat "$dir/drain.out")"
  pass "a preview keeps a note unread on a home that has only legacy per-task cursors"
}

test_incident_note_answer_buried_under_routine_note_surfaces_both
test_already_presented_notes_are_not_replayed
test_brand_new_note_after_presentation_is_surfaced
test_signal_annotation_surfaces_every_unread_note_not_only_the_newest
test_pending_reply_resolution_surfaces_once
test_self_announced_pending_reply_close_still_surfaces
test_unread_output_over_cap_remains_recoverable
test_snapshot_does_not_ack_a_later_append
test_retired_task_id_starts_new_status_unread
test_weak_identity_still_presents_and_advances
test_snapshot_failure_is_visible
test_open_decisions_fold_is_unchanged
test_empty_queue_does_not_swallow_later_signal_annotation
test_routine_working_and_covered_done_stay_silent_on_the_empty_queue
test_preview_presents_an_unread_note_and_leaves_it_for_the_drain
test_preview_keeps_a_note_unread_on_a_home_with_only_legacy_cursors
test_unacknowledged_inbox_notes_stay_listed_with_their_age
test_branch_drain_leaves_main_inbox_notes_to_main
test_unreadable_inbox_marks_the_preview_incomplete
