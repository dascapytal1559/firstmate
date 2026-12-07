#!/usr/bin/env bash
# tests/fm-wake-drain-open-decisions.test.sh - behavior tests for the OPEN
# DECISIONS section bin/fm-wake-drain.sh prints on every drain (including the
# empty-queue fast path). The section is pure wiring around
# fm-classify-lib.sh's status_open_decisions fold (the ONE authoritative
# open/resolved statement); these tests exercise the real drain script over
# crafted status logs and assert on its printed output, not on the fold's own
# source text.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

DRAIN="$ROOT/bin/fm-wake-drain.sh"

TMP_ROOT=$(fm_test_tmproot fm-wake-drain-open-decisions-tests)

test_buried_decision_still_surfaces() {
  local dir state out
  dir=$(make_case buried)
  state="$dir/state"
  out="$dir/drain.out"
  # The needs-decision line sits under later routine and unrelated-key lines,
  # exactly the burial scenario the fix targets: last-line-only reads would
  # show "resolved [key=other]" and hide the still-open api-shape decision.
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task1.status"
  printf 'working: continuing other work\n' >> "$state/task1.status"
  printf 'resolved [key=other]: unrelated decision closed\n' >> "$state/task1.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a buried decision"

  grep -F 'OPEN DECISIONS' "$out" >/dev/null || fail "buried decision produced no OPEN DECISIONS section"
  grep -F 'task1' "$out" | grep -F '[key=api-shape]' | grep -F 'pick REST or RPC' >/dev/null \
    || fail "buried needs-decision was not surfaced with its task, key, and note"
  grep -F "close one by answering it: bin/fm-send.sh <task> --resolve-key <key>" "$out" >/dev/null \
    || fail "open section is missing the answerer-closes hint"
  pass "a needs-decision buried under later routine/other-key lines still reports as open"
}

test_explicit_resolution_closes_it() {
  local dir state out
  dir=$(make_case resolved)
  state="$dir/state"
  out="$dir/drain.out"
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task2.status"
  printf 'resolved [key=api-shape]: went with REST\n' >> "$state/task2.status"
  printf 'done: shipped\n' >> "$state/task2.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed after an explicit resolution"

  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "an explicitly resolved decision still printed as open: $(cat "$out")"
  fi
  pass "an explicit resolved [key=X] closes the keyed decision"
}

test_reserved_key_namespace_is_owned_by_its_library() {
  local dir state out
  dir=$(make_case reserved-key)
  state="$dir/state"
  out="$dir/drain.out"
  # `pending-reply-<id>` names a decision bin/fm-pending-reply-lib.sh raises and
  # is the only writer that closes it. Every writer reaches this same stream - a
  # local mate appends into it directly, and a remote mate's lines are mirrored
  # into it verbatim - so another writer must not be able to take that key over
  # or clear it just by naming it.
  printf 'blocked [key=pending-reply-abcdef0123456789]: pending-reply-missed: task=ios pending-reply-id=abcdef0123456789 request=ship it\n' > "$state/task9.status"
  printf 'blocked [key=pending-reply-abcdef0123456789]: shipping is blocked on infra\n' >> "$state/task9.status"
  printf 'resolved [key=pending-reply-abcdef0123456789]: all good now\n' >> "$state/task9.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on reserved-key lines"

  grep -F 'pending-reply-id=abcdef0123456789' "$out" >/dev/null \
    || fail "a foreign resolution cleared a reserved decision it does not own: $(cat "$out")"
  if grep -F 'shipping is blocked on infra' "$out" >/dev/null; then
    fail "a foreign line took over a reserved decision key: $(cat "$out")"
  fi

  # The owner's own resolution, which speaks that namespace's vocabulary, closes it.
  printf 'resolved [key=pending-reply-abcdef0123456789]: pending-reply-resolved: task=ios pending-reply-id=abcdef0123456789 via=status\n' >> "$state/task9.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed after the owner closed its decision"
  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "the owner's own resolution did not close its reserved decision: $(cat "$out")"
  fi
  pass "a reserved decision key can only be opened or closed by its owning library"
}

test_later_unrelated_terminal_line_does_not_close_it() {
  local dir state out
  dir=$(make_case unrelated-terminal)
  state="$dir/state"
  out="$dir/drain.out"
  # A later done: with no matching [key=...] token opens/closes only the
  # "default" key; it must never clear the still-open api-shape decision.
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task3.status"
  printf 'done: unrelated later milestone\n' >> "$state/task3.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed after an unrelated terminal line"

  grep -F 'task3' "$out" | grep -F '[key=api-shape]' | grep -F 'pick REST or RPC' >/dev/null \
    || fail "a later unrelated terminal line incorrectly cleared the open decision"
  pass "a later unrelated terminal line never clears an open decision"
}

test_no_open_decisions_prints_nothing() {
  local dir state out
  dir=$(make_case none-open)
  state="$dir/state"
  out="$dir/drain.out"
  printf 'working: on it\n' > "$state/task4.status"
  printf 'resolved: shipped clean\n' > "$state/task5.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed with no open decisions"

  if grep -F 'OPEN DECISIONS' "$out" >/dev/null; then
    fail "the empty case printed an OPEN DECISIONS section: $(cat "$out")"
  fi
  [ ! -s "$out" ] || fail "the empty case with no queued wakes was not silent: $(cat "$out")"
  pass "no open decisions across the fleet prints nothing"
}

test_open_decision_surfaces_even_with_an_unrelated_queued_wake() {
  local dir state out
  dir=$(make_case fleet-wide)
  state="$dir/state"
  out="$dir/drain.out"
  # task6 has a buried, still-open decision but generates NO new queue record
  # this turn; task7 is what actually wakes the drain. The fleet-wide scan
  # must still catch task6's decision alongside task7's own raw row.
  printf 'needs-decision [key=migration]: pick the rollout plan\n' > "$state/task6.status"
  printf 'working: continuing\n' >> "$state/task6.status"
  printf 'blocked: waiting on credentials\n' > "$state/task7.status"
  append_wake "$state" signal task7.status "blocked: waiting on credentials" \
    || fail "queueing the unrelated wake failed"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed with a mixed fleet"

  grep "$(printf '\tsignal\ttask7.status\t')" "$out" >/dev/null || fail "task7's own raw row is missing"
  grep -F 'task6' "$out" | grep -F '[key=migration]' >/dev/null \
    || fail "task6's buried decision was not surfaced even though only task7 queued a wake"
  pass "the open-decision section is fleet-wide, not scoped to this drain's own queued records"
}

test_buried_decision_surfaces_on_the_empty_queue_fast_path() {
  local dir state out
  dir=$(make_case empty-queue-fast-path)
  state="$dir/state"
  out="$dir/drain.out"
  # No wake is queued at all (the empty-queue exit), but the decision is still
  # open on disk - session-start relies on exactly this path.
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/task8.status"
  printf 'working: continuing\n' >> "$state/task8.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "empty-queue drain failed"

  grep -F 'task8' "$out" | grep -F '[key=api-shape]' >/dev/null \
    || fail "the empty-queue fast path did not surface a still-open decision"
  pass "a buried open decision surfaces even when the wake queue itself is empty"
}

test_status_symlink_is_not_followed() {
  local dir state out
  dir=$(make_case status-symlink)
  state="$dir/state"
  out="$dir/drain.out"
  mkdir -p "$dir/outside"
  printf 'needs-decision [key=local]: keep this visible\n' > "$state/local.status"
  printf 'needs-decision [key=foreign]: do not expose this\n' > "$dir/outside/foreign.status"
  ln -s ../outside/foreign.status "$state/linked.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed with a symlinked status file"

  grep -F 'local [key=local] needs-decision: keep this visible' "$out" >/dev/null \
    || fail "the valid local decision did not surface alongside a rejected status symlink"
  if grep -F 'do not expose this' "$out" >/dev/null; then
    fail "the fleet scan followed a status symlink outside the state directory"
  fi
  pass "the fleet-wide decision scan does not follow status symlinks"
}

# The per-item cut now comes from bin/fm-line-cap-lib.sh, shared with the
# session-start digest's status tails so one truncation marker means the same
# thing wherever an agent meets it. This pins the drain's own end of that
# contract: the lede survives, the marker appears, and the item still fits the
# section's per-item budget including the newline it is charged for. A note
# that offers a choice may run longer (test_long_decision_keeps_its_options).
test_over_long_decision_note_is_capped_with_a_marker() {
  local dir state out line longest
  dir=$(make_case long-note)
  state="$dir/state"
  out="$dir/drain.out"
  {
    printf 'needs-decision [key=api-shape]: the API shape is open'
    awk 'BEGIN { while (i++ < 200) printf " and-then-some" }'
    printf '\n'
  } > "$state/task-long.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on an over-long decision note"

  line=$(grep -F 'task-long' "$out")
  case "$line" in
    'task-long [key=api-shape] needs-decision: the API shape is open'*' [truncated]') : ;;
    *) fail "an over-long decision note was not capped with its lede intact: $line" ;;
  esac
  longest=${#line}
  [ "$longest" -le 219 ] || fail "a capped decision item ran $longest characters past its per-item budget"

  printf 'needs-decision [key=short]: brief enough to keep whole\n' > "$state/task-short.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a short decision note"
  grep -F 'task-short [key=short] needs-decision: brief enough to keep whole' "$out" >/dev/null \
    || fail "a decision note already under the cap was altered"
  if grep -F 'brief enough to keep whole [truncated]' "$out" >/dev/null; then
    fail "a decision note already under the cap was marked truncated"
  fi

  pass "an over-long open decision is cut to its per-item budget with the shared truncation marker"
}

# A decision is never cut before its options: a long note that offers a choice
# keeps every option and the recommendation, its context shortened instead, in
# the full drain, in session start's compact list, and when a newer event of
# the task follows the opening note. A long line offering no choice is still
# cut at the per-item cap.
test_long_decision_keeps_its_options() {
  local dir state out line context
  dir=$(make_case options)
  state="$dir/state"
  out="$dir/drain.out"
  context=$(awk 'BEGIN { while (i++ < 30) printf "context%02d ", i }')
  printf 'needs-decision [key=stacking]: built as specced; %spictures in the report. Options: (1, recommended) one line up to 8 dots; (2) keep it as built; (3) one line while 12 or fewer. Screen check passes.\n' \
    "$context" > "$state/dots.status"
  printf 'blocked [key=route]: need a route; %s\n' "$context$context" > "$state/route.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a long decision with options"
  line=$(grep -F 'dots [key=stacking]' "$out")
  case "$line" in
    'dots [key=stacking] needs-decision: built as specced; context01'*' [...] Options: (1, recommended) one line up to 8 dots; (2) keep it as built; (3) one line while 12 or fewer. Screen check passes.') : ;;
    *) fail "a long decision lost its options in the drain: $line" ;;
  esac
  [ "${#line}" -le 438 ] || fail "a decision with options ran ${#line} characters, past twice the per-item cap"
  line=$(grep -F 'route [key=route]' "$out")
  case "$line" in *' [truncated]') : ;; *) fail "a long blocker offering no choice was not cut: $line" ;; esac
  [ "${#line}" -le 219 ] || fail "a blocker with no options ran past the per-item cap: ${#line}"

  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed on a long decision with options"
  line=$(grep -F '  dots [stacking]' "$out")
  case "$line" in
    *'(1, recommended) one line up to 8 dots; (2) keep it as built; (3) one line while 12 or fewer.'*) : ;;
    *) fail "the compact list lost a decision's options: $line" ;;
  esac

  printf 'note: pictures refreshed\n' >> "$state/dots.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed on a decision with a newer event"
  line=$(grep -F '  dots [stacking]' "$out")
  case "$line" in
    '  dots [stacking]: note: pictures refreshed - asked: Options: (1, recommended)'*'(3) one line while 12 or fewer. Screen check passes.') : ;;
    *) fail "a newer event hid the decision's options in the compact list: $line" ;;
  esac
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a decision with a newer event"
  line=$(grep -F 'dots [key=stacking]' "$out")
  case "$line" in
    *'(3) one line while 12 or fewer. Screen check passes. - newest: note: pictures refreshed') : ;;
    *) fail "a newer event hid the decision's options in the drain: $line" ;;
  esac

  # A newer event whose own words read like a choice is not the call's
  # options: those still end the compact line whole.
  printf 'note: pick up the %s\n' "$context$context" >> "$state/dots.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed on a newer event that reads like a choice"
  line=$(grep -F '  dots [stacking]' "$out")
  case "$line" in
    '  dots [stacking]: note: pick up the context01'*' [...] asked: Options: (1, recommended) one line up to 8 dots; (2) keep it as built; (3) one line while 12 or fewer. Screen check passes.') : ;;
    *) fail "a newer event that reads like a choice cut the decision's options in the compact list: $line" ;;
  esac

  # A call whose only sign of a choice is its recommendation keeps it whole
  # in the drain, though the newer event after it reads like a choice.
  printf 'needs-decision [key=layout]: built as specced; %swe built it. Recommend the grid, since it reads at a glance; the list is the fallback.\n' \
    "$context" > "$state/grid.status"
  printf 'note: pick up the %s\n' "$context$context" >> "$state/grid.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed on a recommendation with a newer event"
  line=$(grep -F 'grid [key=layout]' "$out")
  case "$line" in
    *'Recommend the grid, since it reads at a glance; the list is the fallback. - newest: note: pick up the'*) : ;;
    *) fail "a newer event that reads like a choice cut the call's recommendation in the drain: $line" ;;
  esac
  pass "a long decision keeps its options and recommendation, its context cut instead"
}

# A decision reads at its newest state: a board decision opened at round 0
# whose worker has since reported round 3 shows round 3, in the full drain and
# in session start's compact preview.
test_open_decision_reads_at_its_newest_state() {
  local dir state out line
  dir=$(make_case newest-state)
  state="$dir/state"
  out="$dir/drain.out"
  printf 'needs-decision [key=board-review]: round 0 board live for the summary page\n' > "$state/board-task.status"
  printf 'note: round 3 boards live\n' >> "$state/board-task.status"
  printf 'resolved [key=other]: an unrelated answer\n' >> "$state/board-task.status"
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/plain-task.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed over a decision with a newer state"
  line=$(grep -F 'board-task [key=board-review]' "$out")
  [ "$line" = 'board-task [key=board-review] needs-decision: round 0 board live for the summary page - newest: note: round 3 boards live' ] \
    || fail "the decision did not read at its newest state: $line"
  grep -Fx 'plain-task [key=api-shape] needs-decision: pick REST or RPC' "$out" >/dev/null \
    || fail "a decision with nothing newer gained a newest clause: $(cat "$out")"

  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed"
  grep -F "OPEN DECISIONS: 2 (each at its newest state; answer one with bin/fm-send.sh <task> --resolve-key <key> '<answer>')" "$out" >/dev/null \
    || fail "the compact preview did not count the open decisions: $(cat "$out")"
  grep -Fx '  board-task [board-review]: note: round 3 boards live' "$out" >/dev/null \
    || fail "the compact preview did not show the decision at its newest state: $(cat "$out")"
  grep -Fx '  plain-task [api-shape]: pick REST or RPC' "$out" >/dev/null \
    || fail "the compact preview did not show the opening note when nothing is newer: $(cat "$out")"
  grep -F 'unrelated answer' "$out" >/dev/null && fail "the compact preview printed status lines the drain owns: $(cat "$out")"
  grep -q '^rows=' "$dir/preview.summary" || fail "the compact preview wrote no summary file"
  pass "an open decision reads at its newest state in the drain and in the compact preview"
}

# backlog_home <case> -> echoes a case directory that is also a firstmate home
# with an empty tasks-axi markdown backlog, so the drain reads its holds.
backlog_home() {
  local dir
  dir=$(make_case "$1")
  mkdir -p "$dir/data"
  fm_test_tasks_toml "$dir/.tasks.toml"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$dir/data/backlog.md"
  printf '%s\n' "$dir"
}

in_home() {  # <dir> <command...>
  local dir=$1
  shift
  (cd "$dir" && FM_HOME="$dir" "$@")
}

# The captain set aside two tasks that each have an open review-board decision:
# one parked (never dated), one as a captain call put off to a date he named.
# Neither may read as waiting on the captain, but both stay listed, marked,
# after the decision that is still waiting.
test_set_aside_task_decision_is_not_shown_as_waiting() {
  local dir out later
  command -v tasks-axi >/dev/null 2>&1 || { pass "skip: tasks-axi not found"; return; }
  dir=$(backlog_home set-aside-decisions)
  out="$dir/drain.out"
  later=$(date -v+14d +%Y-%m-%d 2>/dev/null || date -d '+14 days' +%Y-%m-%d)
  in_home "$dir" tasks-axi add board-w "Summary board" --repo s >/dev/null || fail "seeding board-w failed"
  in_home "$dir" tasks-axi add groove-w "Chords groove" --repo s >/dev/null || fail "seeding groove-w failed"
  in_home "$dir" tasks-axi add plain-w "Plain worker" --repo s >/dev/null || fail "seeding plain-w failed"
  in_home "$dir" "$ROOT/bin/fm-parked-pile.sh" park board-w --words "Parked in T3" >/dev/null || fail "parking board-w failed"
  in_home "$dir" "$ROOT/bin/fm-captain-hold.sh" hold groove-w --reason "pick a groove" --until "$later" >/dev/null \
    || fail "putting groove-w off failed"
  printf 'needs-decision [key=board-review]: review the summary board\n' > "$dir/state/board-w.status"
  printf 'needs-decision [key=board-review]: review the groove board\n' > "$dir/state/groove-w.status"
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$dir/state/plain-w.status"

  FM_HOME="$dir" "$DRAIN" > "$out" || fail "drain failed over set-aside decisions"

  grep -Fx 'board-w [key=board-review] needs-decision (parked, not waiting on the captain): review the summary board' "$out" >/dev/null \
    || fail "a parked task's decision was not marked parked: $(cat "$out")"
  grep -Fx "groove-w [key=board-review] needs-decision (put off until $later, not waiting on the captain): review the groove board" "$out" >/dev/null \
    || fail "a put-off call's decision was not marked with its date: $(cat "$out")"
  grep -Fx 'plain-w [key=api-shape] needs-decision: pick REST or RPC' "$out" >/dev/null \
    || fail "a decision on a task nobody set aside gained a mark: $(cat "$out")"
  [ "$(grep -n 'plain-w \[key=' "$out" | cut -d: -f1)" -lt "$(grep -n 'board-w \[key=' "$out" | cut -d: -f1)" ] \
    || fail "a set-aside decision was listed ahead of one still waiting: $(cat "$out")"
  grep -F "close one by answering it: bin/fm-send.sh <task> --resolve-key <key>" "$out" >/dev/null \
    || fail "the answerer-closes hint went missing: $(cat "$out")"
  if sed -n '/^WAITING FOR CAPTAIN (/,/^OPEN DECISIONS (/p' "$out" | grep -E '^(board-w|groove-w)( |:)' >/dev/null; then
    fail "a set-aside task was listed as waiting for the captain: $(cat "$out")"
  fi
  grep -Fx "WAITING FOR CAPTAIN: put off by the captain, not waiting: groove-w until $later" "$out" >/dev/null \
    || fail "the call put off to a date was not named with its date: $(cat "$out")"

  # Session start's compact list is what a new session reads as waiting, so a
  # set-aside decision is left out of it and only counted.
  FM_HOME="$dir" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed over set-aside decisions"
  grep -Fx "OPEN DECISIONS: 1 (each at its newest state; answer one with bin/fm-send.sh <task> --resolve-key <key> '<answer>')" "$out" >/dev/null \
    || fail "the compact preview counted set-aside decisions as open: $(cat "$out")"
  grep -Fx '  plain-w [api-shape]: pick REST or RPC' "$out" >/dev/null \
    || fail "the compact preview lost the decision still waiting: $(cat "$out")"
  grep -Fx '  and 2 the captain parked or put off, not listed and not waiting on the captain' "$out" >/dev/null \
    || fail "the compact preview did not count the set-aside decisions it left out: $(cat "$out")"
  if grep -E '^  (board-w|groove-w) ' "$out" >/dev/null; then
    fail "the compact preview listed a set-aside decision: $(cat "$out")"
  fi
  pass "a parked or put-off task's decision is marked, never shown as waiting on the captain, and left out of the compact list"
}

# A park follows the call, not the whole worker: when the captain parks the
# call one decision of a worker raised, that worker's other open decision is
# still waiting and is listed as such, in the drain and in the compact list.
test_parked_call_marks_only_its_own_decision() {
  local dir out
  command -v tasks-axi >/dev/null 2>&1 || { pass "skip: tasks-axi not found"; return; }
  dir=$(backlog_home parked-call-key)
  out="$dir/drain.out"
  printf 'needs-decision [key=pen]: pick a pen
needs-decision [key=ink]: pick an ink
' > "$dir/state/multi-w.status"
  in_home "$dir" "$ROOT/bin/fm-captain-hold.sh" hold pen-call --title "Pen design" --reason "pick a pen"     --origin multi-w --key pen --repo s >/dev/null || fail "holding the pen call failed"
  in_home "$dir" "$ROOT/bin/fm-parked-pile.sh" park pen-call --words "not now" >/dev/null || fail "parking the pen call failed"

  FM_HOME="$dir" "$DRAIN" > "$out" || fail "drain failed over a parked keyed call"
  grep -Fx 'multi-w [key=pen] needs-decision (parked, not waiting on the captain): pick a pen' "$out" >/dev/null \
    || fail "the parked call's own decision was not marked parked: $(cat "$out")"
  grep -Fx 'multi-w [key=ink] needs-decision: pick an ink' "$out" >/dev/null \
    || fail "a decision the captain did not park was marked by its sibling's park: $(cat "$out")"

  FM_HOME="$dir" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed over a parked keyed call"
  grep -Fx '  multi-w [ink]: pick an ink' "$out" >/dev/null \
    || fail "the compact preview hid a decision the captain did not park: $(cat "$out")"
  grep -E '^  multi-w \[pen\]' "$out" >/dev/null && fail "the compact preview listed the parked call's decision: $(cat "$out")"
  pass "a parked call marks only the decision it follows, not its worker's other decisions"
}

# A new session must not read a days-old decision as fresh news: every entry
# carries when its task last reported, from that status line's own [at=]
# stamp, in local time and as an age. A line with no stamp gains no time.
test_open_decision_carries_its_time() {
  local dir state out now at when line
  dir=$(make_case decision-time)
  state="$dir/state"
  out="$dir/drain.out"
  now=$(date +%s)
  at=$((now - 14 * 3600 - 120))
  when=$(date -r "$at" '+%e %b %H:%M' 2>/dev/null || date -d "@$at" '+%e %b %H:%M')
  when=${when# }
  printf 'needs-decision [key=board-review] [at=%s]: round 0 board live\n' "$((at - 600))" > "$state/old-board.status"
  printf 'note [at=%s]: round 3 boards live\n' "$at" >> "$state/old-board.status"
  printf 'needs-decision [key=pick] [at=%s]: choose the layout\n' "$((now - 13 * 86400))" > "$state/ancient.status"
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$state/unstamped.status"

  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed over stamped decisions"
  line=$(grep -F 'old-board [key=board-review]' "$out")
  [ "$line" = "old-board [key=board-review] needs-decision, last update $when, 14 h ago: round 0 board live - newest: note: round 3 boards live" ] \
    || fail "a decision did not carry the time of its newest state: $line"
  grep -F 'ancient [key=pick] needs-decision, last update ' "$out" | grep -F ', 13 d ago: choose the layout' >/dev/null \
    || fail "a decision 13 days old did not say so: $(cat "$out")"
  grep -Fx 'unstamped [key=api-shape] needs-decision: pick REST or RPC' "$out" >/dev/null \
    || fail "a decision with no stamp gained a time: $(cat "$out")"

  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed over stamped decisions"
  grep -Fx "  old-board [board-review] last update $when, 14 h ago: note: round 3 boards live" "$out" >/dev/null \
    || fail "the compact preview did not carry the decision's time: $(cat "$out")"
  grep -Fx '  unstamped [api-shape]: pick REST or RPC' "$out" >/dev/null \
    || fail "the compact preview gave an unstamped decision a time: $(cat "$out")"

  # Two open decisions with no later event: each shows its own opening note,
  # so the newer one's time must not dress the 13-day-old one as fresh.
  printf 'needs-decision [key=old-pick] [at=%s]: choose the old layout\n' "$((now - 13 * 86400))" > "$state/two.status"
  printf 'needs-decision [key=new-pick] [at=%s]: choose the new layout\n' "$at" >> "$state/two.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" || fail "drain failed over two open decisions"
  grep -Fx "two [key=new-pick] needs-decision, last update $when, 14 h ago: choose the new layout" "$out" >/dev/null \
    || fail "the newest decision lost its own time: $(cat "$out")"
  grep -Fx 'two [key=old-pick] needs-decision: choose the old layout' "$out" >/dev/null \
    || fail "an older decision took a newer decision's time: $(cat "$out")"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed over two open decisions"
  grep -Fx '  two [old-pick]: choose the old layout' "$out" >/dev/null \
    || fail "the compact preview gave an older decision a newer decision's time: $(cat "$out")"
  pass "each open decision says when its task last reported, in the drain and in the compact preview"
}

# A worker's call moved to a captain-held backlog row closes its status key, so
# OPEN DECISIONS no longer lists it; the call is still waiting on the captain
# and must be presented, with the worker it was raised for. A captain call whose
# date has arrived is due again with no other action.
test_captain_held_call_with_an_open_hold_appears() {
  local dir out
  command -v tasks-axi >/dev/null 2>&1 || { pass "skip: tasks-axi not found"; return; }
  dir=$(backlog_home captain-held-calls)
  out="$dir/drain.out"
  in_home "$dir" tasks-axi add numbers-w "UI numbers" --repo s >/dev/null || fail "seeding numbers-w failed"
  in_home "$dir" "$ROOT/bin/fm-captain-hold.sh" hold chart-call --title "Which aspects become charts?" \
    --reason "which charts" --origin numbers-w >/dev/null || fail "holding chart-call failed"
  in_home "$dir" tasks-axi add due-call "Due again today" --repo s >/dev/null || fail "seeding due-call failed"
  # A date that has come is refused when written, so the call is put off from
  # a clock set back to before it.
  in_home "$dir" env FM_CAPTAIN_HOLD_NOW=2000-01-01T00:00:00Z "$ROOT/bin/fm-captain-hold.sh" hold due-call \
    --reason "revisit" --until "$(date +%Y-%m-%d)" >/dev/null \
    || fail "holding due-call to today failed"
  printf 'needs-decision [key=chart-call]: which aspects become charts\n' > "$dir/state/numbers-w.status"
  printf 'captain-held [key=chart-call]: held for the captain as chart-call\n' >> "$dir/state/numbers-w.status"

  FM_HOME="$dir" "$DRAIN" > "$out" || fail "drain failed over a captain-held call"

  grep -F 'WAITING FOR CAPTAIN (' "$out" >/dev/null || fail "no WAITING FOR CAPTAIN section printed: $(cat "$out")"
  grep -Fx 'chart-call (for numbers-w): Which aspects become charts?' "$out" >/dev/null \
    || fail "the captain-held call was not presented with its worker: $(cat "$out")"
  grep -Fx "due-call [put off by the captain to $(date +%Y-%m-%d), now due]: Due again today" "$out" >/dev/null \
    || fail "a captain call whose date has arrived was not presented as due with its date: $(cat "$out")"
  if grep -F 'OPEN DECISIONS (' "$out" >/dev/null; then
    fail "a key closed by its captain-held transfer still read as an open status decision: $(cat "$out")"
  fi
  pass "a captain-held call with an open hold is presented as waiting on the captain"
}

# A call the captain put off to a date that has come is set for now, so it
# leads the waiting calls, marked with that date, in the drain and in session
# start's compact list; the other calls follow newest first, so when the list
# runs past its byte budget the oldest lose their titles, never the newest.
test_due_again_calls_lead_and_the_newest_keep_their_titles() {
  local dir out today n first
  command -v tasks-axi >/dev/null 2>&1 || { pass "skip: tasks-axi not found"; return; }
  dir=$(backlog_home due-again-order)
  out="$dir/drain.out"
  today=$(date +%Y-%m-%d)
  in_home "$dir" "$ROOT/bin/fm-captain-hold.sh" hold oldest-call --title "The oldest call" --reason "pick" \
    --repo s >/dev/null || fail "holding oldest-call failed"
  in_home "$dir" env FM_CAPTAIN_HOLD_NOW=2000-01-01T00:00:00Z "$ROOT/bin/fm-captain-hold.sh" hold morning-call \
    --title "Put off to this morning" --reason "pick" \
    --until "$today" --repo s >/dev/null || fail "holding morning-call failed"
  for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do
    in_home "$dir" "$ROOT/bin/fm-captain-hold.sh" hold "mid-call-$n" --title "A call of the middle, number $n, $(printf '%0150d' 0)" \
      --reason "pick" --repo s >/dev/null || fail "holding mid-call-$n failed"
  done
  in_home "$dir" "$ROOT/bin/fm-captain-hold.sh" hold newest-call --title "The newest call" --reason "pick" \
    --repo s >/dev/null || fail "holding newest-call failed"
  # The hold-set stamps are whole seconds; spread them so newest-first has an
  # order to keep.
  awk -v d="$today" '
    /^  Captain hold set: / { n++; printf "  Captain hold set: 2000-01-01T00:00:%02dZ\n", n; next }
    { print }' "$dir/data/backlog.md" > "$dir/data/backlog.md.new" && mv "$dir/data/backlog.md.new" "$dir/data/backlog.md"
  printf 'working: on it\n' > "$dir/state/some-w.status"

  FM_HOME="$dir" "$DRAIN" > "$out" || fail "drain failed over a long list of calls"
  grep -F 'WAITING FOR CAPTAIN: 17 calls (1 put off by the captain to a date that has come), 0 boards, 0 landings' "$out" >/dev/null \
    || fail "the totals did not count the call whose put-off date has come: $(cat "$out")"
  first=$(sed -n '/^WAITING FOR CAPTAIN: 17 calls/{n;p;}' "$out")
  [ "$first" = "morning-call [put off by the captain to $today, now due]: Put off to this morning" ] \
    || fail "the call whose put-off date has come did not lead the calls: $first"
  [ "$(sed -n '/^WAITING FOR CAPTAIN: 17 calls/{n;n;p;}' "$out")" = 'newest-call: The newest call' ] \
    || fail "the newest call did not follow it: $(cat "$out")"
  grep -E '^WAITING FOR CAPTAIN: [0-9]+ calls? more, named without titles .*oldest-call' "$out" >/dev/null \
    || fail "the oldest call was not the one to lose its title past the budget: $(cat "$out")"

  FM_HOME="$dir" "$DRAIN" --preview "$dir/preview.summary" --compact > "$out" \
    || fail "the compact preview failed over a long list of calls"
  grep -Fx "  put off by the captain to a date that has come, so due now: morning-call (put off to $today)" "$out" >/dev/null \
    || fail "the compact list did not set apart the call whose put-off date has come: $(cat "$out")"
  grep -E '^  other calls, newest first: newest-call, mid-call-14, .*, mid-call-1, oldest-call$' "$out" >/dev/null \
    || fail "the compact list did not give the other calls newest first: $(cat "$out")"
  pass "calls put off to a date that has come lead, marked, and the rest run newest first in the drain and the compact list"
}

# A park never comes back by itself: one written around the pile with a date
# that has arrived is still parked and never listed. A captain call put off to
# a date he named is named with it, and a call that waits behind unfinished
# work is named apart from the calls that are due.
test_put_off_park_and_blocked_call_are_told_apart() {
  local dir out later today
  command -v tasks-axi >/dev/null 2>&1 || { pass "skip: tasks-axi not found"; return; }
  dir=$(backlog_home parks-and-blockers)
  out="$dir/drain.out"
  today=$(date +%Y-%m-%d)
  later=$(date -v+14d +%Y-%m-%d 2>/dev/null || date -d '+14 days' +%Y-%m-%d)
  in_home "$dir" tasks-axi add back-w "Usage tab board" --repo s >/dev/null || fail "seeding back-w failed"
  in_home "$dir" tasks-axi add shelved-w "Key request" --repo s >/dev/null || fail "seeding shelved-w failed"
  in_home "$dir" tasks-axi add fix-w "The fix" --repo s >/dev/null || fail "seeding fix-w failed"
  in_home "$dir" tasks-axi hold back-w --kind parked --reason "parked by the captain" --until "$today" >/dev/null \
    || fail "parking back-w around the pile failed"
  in_home "$dir" "$ROOT/bin/fm-parked-pile.sh" park shelved-w --words "park it" >/dev/null \
    || fail "parking shelved-w failed"
  in_home "$dir" "$ROOT/bin/fm-captain-hold.sh" hold later-w --title "Reply finder" --reason "build it now?" \
    --until "$later" --repo s >/dev/null || fail "putting later-w off failed"
  in_home "$dir" "$ROOT/bin/fm-captain-hold.sh" hold publish-call --title "Publish it?" --reason "after the fix" \
    --repo s >/dev/null || fail "holding publish-call failed"
  in_home "$dir" tasks-axi block publish-call --by fix-w >/dev/null || fail "blocking publish-call failed"
  # The status sections print only in a home that has a status log.
  printf 'working: on the fix\n' > "$dir/state/fix-w.status"

  FM_HOME="$dir" "$DRAIN" > "$out" || fail "drain failed over parks and a blocked call"

  grep -Fx "WAITING FOR CAPTAIN: put off by the captain, not waiting: later-w until $later" "$out" >/dev/null \
    || fail "a call put off to a date was not named with its date: $(cat "$out")"
  if grep -E '(back-w|shelved-w)' "$out" >/dev/null; then
    fail "a parked item was brought up, by its date or otherwise: $(cat "$out")"
  fi
  grep -Fx 'WAITING FOR CAPTAIN: behind unfinished work, not waiting: publish-call behind fix-w' "$out" >/dev/null \
    || fail "a call behind unfinished work was not named with that work: $(cat "$out")"
  if grep -E '^(later-w|publish-call)( |:)' "$out" >/dev/null; then
    fail "something not due was listed as waiting on the captain: $(cat "$out")"
  fi

  in_home "$dir" tasks-axi "done" fix-w >/dev/null || fail "finishing fix-w failed"
  FM_HOME="$dir" "$DRAIN" > "$out" || fail "drain failed once the blocker was done"
  grep -Fx 'publish-call: Publish it?' "$out" >/dev/null \
    || fail "the call was not due once the work it waited behind was done: $(cat "$out")"
  pass "a park never returns by date, a put-off call is named with its date, and a call behind unfinished work is named apart until that work is done"
}

# A drain whose backlog cannot be read says so rather than presenting no
# captain calls, and still prints OPEN DECISIONS.
test_unreadable_backlog_is_disclosed() {
  local dir out
  command -v tasks-axi >/dev/null 2>&1 || { pass "skip: tasks-axi not found"; return; }
  dir=$(backlog_home unreadable-backlog)
  out="$dir/drain.out"
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$dir/state/plain-w.status"
  chmod 000 "$dir/data/backlog.md"
  if [ -r "$dir/data/backlog.md" ]; then
    chmod 644 "$dir/data/backlog.md"
    pass "skip: this user can read a mode-000 file"
    return
  fi

  FM_HOME="$dir" "$DRAIN" > "$out" || fail "drain failed when the backlog could not be read"
  chmod 644 "$dir/data/backlog.md"

  grep -F 'WAITING FOR CAPTAIN: what waits on the captain could not be read in time (the backlog' "$out" >/dev/null \
    || fail "an unreadable backlog was not disclosed: $(cat "$out")"
  grep -Fx 'plain-w [key=api-shape] needs-decision: pick REST or RPC' "$out" >/dev/null \
    || fail "OPEN DECISIONS did not still print when the backlog could not be read: $(cat "$out")"
  pass "a backlog that cannot be read is disclosed and OPEN DECISIONS still prints"
}

test_set_aside_task_decision_is_not_shown_as_waiting
test_parked_call_marks_only_its_own_decision
test_captain_held_call_with_an_open_hold_appears
test_due_again_calls_lead_and_the_newest_keep_their_titles
test_put_off_park_and_blocked_call_are_told_apart
test_unreadable_backlog_is_disclosed
test_buried_decision_still_surfaces
test_open_decision_reads_at_its_newest_state
test_open_decision_carries_its_time
test_over_long_decision_note_is_capped_with_a_marker
test_long_decision_keeps_its_options
test_explicit_resolution_closes_it
test_later_unrelated_terminal_line_does_not_close_it
test_reserved_key_namespace_is_owned_by_its_library
test_no_open_decisions_prints_nothing
test_open_decision_surfaces_even_with_an_unrelated_queued_wake
test_buried_decision_surfaces_on_the_empty_queue_fast_path
test_status_symlink_is_not_followed
