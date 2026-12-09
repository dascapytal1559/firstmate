#!/usr/bin/env bash
# Behavior tests for a start the away worker limit deferred: bin/fm-spawn.sh
# recording it and exiting 75, and bin/fm-deferred-start.sh's room check,
# start-by expiry, and run.
#
# FM_DEFERRED_START_NOW pins the clock. A stand-in fm-spawn.sh in a symlinked
# bin records the arguments it was run with; the real one proves the spawn
# side and the supervision branch's path through it.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-deferred-start)
TOOL="$ROOT/bin/fm-deferred-start.sh"
CONTRACT="$ROOT/bin/fm-afk-contract.sh"
# Just ahead of the real clock, so an away window entered now contains it.
NOW=$(( $(date +%s) + 60 ))

make_home() {  # <name>: sets HOME_DIR and a git root for fm-spawn's own lookups
  HOME_DIR="$TMP_ROOT/$1/home"
  SPAWN_ROOT="$TMP_ROOT/$1/root"
  mkdir -p "$HOME_DIR/state" "$HOME_DIR/data" "$HOME_DIR/config" "$SPAWN_ROOT"
  # Pin this home's own backlog so nothing falls through to an ambient one.
  fm_test_tasks_toml "$HOME_DIR/.tasks.toml"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$HOME_DIR/data/backlog.md"
  git init -q -b main "$SPAWN_ROOT"
  git -C "$SPAWN_ROOT" commit -q --allow-empty -m init
}

away() {  # <spend>
  FM_HOME="$HOME_DIR" "$CONTRACT" enter --words 'Okay, I am going to bed.' --spend "$1" >/dev/null 2>&1 \
    || fail "away entry failed"
}

ds() {  # <args...>: the tool against this home at the pinned clock
  FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DEFERRED_START_NOW="${CLOCK:-$NOW}" "${DS_TOOL:-$TOOL}" "$@"
}

spawn() {  # <args...>: the real fm-spawn against this home
  FM_HOME="$HOME_DIR" FM_ROOT_OVERRIDE="$SPAWN_ROOT" "$ROOT/bin/fm-spawn.sh" "$@"
}

working() {  # <id>
  fm_write_meta "$HOME_DIR/state/$1.meta" "window=fm-$1" "kind=ship"
  printf 'working [at=1]: on it\n' > "$HOME_DIR/state/$1.status"
}

finish() {  # <id>
  printf 'done [at=2]: ready in branch fm/%s at %040d\n' "$1" 7 >> "$HOME_DIR/state/$1.status"
}

entry() { printf '%s' "$HOME_DIR/state/deferred-starts/queue/$1"; }

# A bin whose fm-spawn.sh only records its arguments and directory, then exits
# with STANDIN_RC (forgetting the entry on 0, as the real spawn does). With
# STANDIN_GATE naming a folder holding the FIFOs "started" and "release", it
# opens "started" once it is running, then waits on "release" before exiting.
standin_bin() {
  local bin="$TMP_ROOT/$1/bin" f
  mkdir -p "$bin"
  for f in "$ROOT/bin"/*; do ln -s "$f" "$bin/${f##*/}"; done
  rm -f "$bin/fm-spawn.sh"
  cat > "$bin/fm-spawn.sh" <<SH
#!/usr/bin/env bash
{ pwd; printf '%s\n' "\$@"; } > '$TMP_ROOT/$1/spawn-args'
printf 'spawn\n' >> '$TMP_ROOT/$1/spawn-calls'
if [ -n "\${STANDIN_GATE:-}" ]; then
  printf 'started\n' > "\$STANDIN_GATE/started"
  read -r _ < "\$STANDIN_GATE/release"
fi
rc=\${STANDIN_RC:-0}
[ "\$rc" -ne 0 ] || "\$(dirname "\$0")/fm-deferred-start.sh" forget "\$1"
exit "\$rc"
SH
  chmod +x "$bin/fm-spawn.sh"
  printf '%s' "$bin"
}

# The 1 Dec stall, at the spawn: nine records, six of them finished, and two
# asking the captain. Only the paused one is working, so a limit of 4 admits
# the start instead of holding it all night.
test_finished_workers_do_not_hold_the_limit() {
  local out i
  make_home finished
  for i in 1 2 3 4 5 6; do working "done-$i"; finish "done-$i"; done
  fm_write_meta "$HOME_DIR/state/paused.meta" "window=fm-paused" "kind=ship"
  printf 'paused [at=1]: waiting until 2 Dec\n' > "$HOME_DIR/state/paused.status"
  for i in 1 2; do
    fm_write_meta "$HOME_DIR/state/ask-$i.meta" "window=fm-ask-$i" "kind=ship"
    printf 'needs-decision [key=review] [at=1]: open on the board\n' > "$HOME_DIR/state/ask-$i.status"
  done
  away 4
  out=$(spawn task-new --mode no-mistakes --yolo off 2>&1)
  assert_not_contains "$out" "caps working workers" "nine records with one working held the limit of 4"
  assert_absent "$(entry task-new)" "an admitted start was recorded as deferred"
  pass "nine records with six finished and two waiting on the captain count one working worker, so the start is admitted"
}

# A start the limit refuses exits 75, leaves nothing launched, and records its
# exact arguments, directory, and start-by time; recording it again keeps the
# first times and makes it due again.
test_a_capped_spawn_records_its_start_and_exits_75() {
  local out rc=0 f first_by
  make_home capped
  working busy
  away 1
  out=$(cd "$SPAWN_ROOT" && FM_HOME="$HOME_DIR" FM_ROOT_OVERRIDE="$SPAWN_ROOT" FM_DEFERRED_START_NOW=$NOW \
    "$ROOT/bin/fm-spawn.sh" task-new --mode no-mistakes --yolo off --upkeep --start-by 07:00 2>&1) || rc=$?
  [ "$rc" -eq 75 ] || fail "a capped spawn exited $rc, not 75: $out"
  assert_contains "$out" "deferred: the away-posture record caps working workers at 1 and 1 are working" "the deferral line"
  assert_contains "$out" "or to be dropped at its start-by time" "the deferral names the start-by time"
  f=$(entry task-new)
  assert_present "$f" "the capped start was not recorded"
  assert_absent "$HOME_DIR/state/task-new.meta" "a capped spawn wrote a task record"
  [ "$(sed -n 's/^arg=//p' "$f" | tr '\n' ' ')" = "task-new --mode no-mistakes --yolo off --upkeep --start-by 07:00 " ] \
    || fail "the recorded arguments are not the spawn's own: $(cat "$f")"
  [ "$(sed -n 's/^cwd=//p' "$f")" = "$SPAWN_ROOT" ] || fail "the recorded directory is not the spawn's: $(cat "$f")"
  [ "$(sed -n 's/^start_by=//p' "$f")" = "$(FM_DEFERRED_START_NOW=$NOW "$TOOL" start-by 07:00)" ] \
    || fail "the start-by time was not recorded: $(cat "$f")"
  assert_present "$HOME_DIR/state/deferred-start.check.sh" "the retry check was not written"
  [ -f "$HOME_DIR/state/deferred-start.check-trust" ] || fail "the retry check was not registered"

  # Recorded again (a retry the limit refused): the first times stand.
  first_by=$(sed -n 's/^start_by=//p' "$f")
  printf 'fired=%s\n' "$NOW" >> "$f"
  CLOCK=$((NOW + 600)) ds record task-new --cwd "$SPAWN_ROOT" --start-by $((NOW + 99999)) -- task-new --mode no-mistakes --yolo off \
    || fail "recording again failed"
  [ "$(sed -n 's/^queued=//p' "$f")" = "$NOW" ] || fail "recording again moved the queued time"
  [ "$(sed -n 's/^start_by=//p' "$f")" = "$first_by" ] || fail "recording again changed the start-by time: $(cat "$f")"
  [ -z "$(sed -n 's/^fired=//p' "$f")" ] || fail "recording again did not make the start due again"
  pass "a capped spawn exits 75 with nothing launched and records its exact arguments, directory, and start-by time"
}

# The check stays quiet while the limit is full, announces the oldest start
# once a worker stops, does not announce it again inside the refire window,
# and with no away record announces every start.
test_the_check_fires_when_room_opens_and_stays_quiet_otherwise() {
  local out
  make_home room
  working busy
  away 1
  CLOCK=$NOW ds record first --cwd "$SPAWN_ROOT" -- first --mode no-mistakes --yolo off || fail "record first"
  CLOCK=$((NOW + 1)) ds record second --cwd "$SPAWN_ROOT" -- second --mode no-mistakes --yolo off || fail "record second"
  out=$(CLOCK=$((NOW + 60)) ds due) || fail "due failed"
  [ -z "$out" ] || fail "the check fired while the limit was full: $out"

  finish busy
  out=$(CLOCK=$((NOW + 120)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start first: 0 of 1 workers are working while away, so there is room to start it now; run bin/fm-deferred-start.sh run first" "the oldest start was not announced"
  assert_not_contains "$out" "deferred start second" "two starts were announced for one free slot"
  out=$(CLOCK=$((NOW + 180)) ds due) || fail "due failed"
  [ -z "$out" ] || fail "the check announced again inside the refire window: $out"

  FM_HOME="$HOME_DIR" "$CONTRACT" archive >/dev/null || fail "archive failed"
  out=$(CLOCK=$((NOW + 240)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start second: no away worker limit applies now" "an attended home did not announce the waiting start"
  out=$(CLOCK=$((NOW + 2000)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start first:" "a start announced and never run was not announced again after the refire window"
  pass "the check is quiet while the limit is full, announces the oldest start once a worker stops, and repeats only after the refire window"
}

# A start whose backlog item cannot be dispatched yet (it follows other work)
# waits without taking room.
test_a_start_behind_other_work_waits_for_its_item() {
  local out
  make_home behind
  command -v tasks-axi >/dev/null 2>&1 || { pass "a start behind other work waits for its item (skipped: tasks-axi not installed)"; return 0; }
  tasks-axi add merge-1 'upstream merge' --kind ship --file "$HOME_DIR/data/backlog.md" >/dev/null || fail "could not add the merge item"
  tasks-axi add review-1 'nightly review' --kind ship --blocked-by merge-1 --file "$HOME_DIR/data/backlog.md" >/dev/null \
    || fail "could not add the review item behind the merge"
  CLOCK=$NOW ds record review-1 --cwd "$SPAWN_ROOT" -- review-1 --mode local-only --yolo off || fail "record failed"
  out=$(CLOCK=$((NOW + 60)) ds due) || fail "due failed"
  [ -z "$out" ] || fail "a start whose item follows unfinished work was announced: $out"
  tasks-axi 'done' merge-1 --file "$HOME_DIR/data/backlog.md" >/dev/null || fail "could not finish the merge item"
  out=$(CLOCK=$((NOW + 120)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start review-1:" "the start was not announced once the work it follows was done"
  pass "a start behind other work waits for its backlog item and is announced once that work is done"
}

# The 2 Dec stall: a nightly review recorded behind its upstream merge, with a
# 07:00 start-by, while the merge ran past it. Away, the check warns once half
# an hour before the start-by naming the merge it waits on, then names the drop.
test_a_blocked_start_is_warned_then_dropped_out_loud() {
  local out since
  make_home blocked-drop
  command -v tasks-axi >/dev/null 2>&1 || { pass "a blocked start is warned, then dropped out loud (skipped: tasks-axi not installed)"; return 0; }
  tasks-axi add merge-2 'upstream merge' --kind ship --file "$HOME_DIR/data/backlog.md" >/dev/null || fail "could not add the merge item"
  tasks-axi add review-2 'nightly review' --kind ship --blocked-by merge-2 --file "$HOME_DIR/data/backlog.md" >/dev/null \
    || fail "could not add the review item behind the merge"
  away 18
  since=$(FM_HOME="$HOME_DIR" "$CONTRACT" field entered_epoch)
  CLOCK=$NOW ds record review-2 --cwd "$SPAWN_ROOT" --start-by $((NOW + 7200)) -- review-2 --mode local-only --yolo off || fail "record failed"
  out=$(CLOCK=$((NOW + 5000)) ds due) || fail "due failed"
  [ -z "$out" ] || fail "a start more than half an hour from its start-by was warned about: $out"
  out=$(CLOCK=$((NOW + 5500)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start review-2: still not started 29 min before its start-by time" "the start was not warned about half an hour before its start-by"
  assert_contains "$out" "because its backlog item is still blocked by merge-2; it is dropped then unless it starts first" "the warning did not name what the start waits on"
  out=$(CLOCK=$((NOW + 6000)) ds due) || fail "due failed"
  [ -z "$out" ] || fail "the warning was repeated: $out"
  out=$(CLOCK=$((NOW + 7200)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start review-2: dropped at its start-by time" "a drop while away was silent"
  assert_contains "$out" "because its backlog item is still blocked by merge-2; its backlog item stays queued" "the drop did not name what the start waited on"
  out=$(ds expired --since "$since")
  assert_contains "$out" $'\t'"its backlog item is still blocked by merge-2" "the expired record did not keep why the start never ran"
  pass "a start blocked past its start-by is warned once half an hour before, then dropped with what it waited on named, while away"
}

# A start whose backlog item is done is dropped at the next sweep, saying so,
# and never claims an item that stays queued.
test_a_start_whose_item_is_done_is_dropped() {
  local out
  make_home item-done
  command -v tasks-axi >/dev/null 2>&1 || { pass "a start whose item is done is dropped (skipped: tasks-axi not installed)"; return 0; }
  tasks-axi add review-3 'nightly review' --kind ship --file "$HOME_DIR/data/backlog.md" >/dev/null || fail "could not add the review item"
  CLOCK=$NOW ds record review-3 --cwd "$SPAWN_ROOT" -- review-3 --mode local-only --yolo off || fail "record failed"
  tasks-axi 'done' review-3 --file "$HOME_DIR/data/backlog.md" >/dev/null || fail "could not finish the review item"
  out=$(CLOCK=$((NOW + 60)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start review-3: dropped once its backlog item was done, because its backlog item is done" "a start whose item is done was not dropped"
  assert_not_contains "$out" "stays queued" "a done item was said to stay queued"
  assert_absent "$(entry review-3)" "a start whose item is done kept its entry"
  assert_contains "$(ds expired)" "review-3"$'\t'"$((NOW + 60))" "the dropped start was not kept with the expired starts"
  pass "a start whose backlog item is done is dropped at the next sweep and says why"
}

# Past its start-by time an entry is dropped with one line naming why, away
# (the return brief leads with it too: tests/fm-afk-return.test.sh) and
# attended alike, and run refuses it.
test_an_expired_start_is_dropped_and_reported() {
  local out rc=0 since
  make_home expired
  working busy
  away 1
  since=$(FM_HOME="$HOME_DIR" "$CONTRACT" field entered_epoch)
  CLOCK=$NOW ds record review --cwd "$SPAWN_ROOT" --start-by $((NOW + 3600)) -- review --mode no-mistakes --yolo off || fail "record failed"
  out=$(CLOCK=$((NOW + 3600)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start review: dropped at its start-by time" "an expiry while away was silent"
  assert_contains "$out" "because no worker slot opened under the away limit" "the expiry did not say why the start never ran"
  assert_absent "$(entry review)" "the expired start was not dropped"
  out=$(ds expired --since "$since")
  assert_contains "$out" "review"$'\t'"$((NOW + 3600))"$'\t'"$((NOW + 3600))"$'\t'"$NOW"$'\t'"no worker slot opened under the away limit" "the expired start was not listed with why"
  assert_absent "$HOME_DIR/state/deferred-start.check.sh" "the check outlived its last entry"

  # Attended, an expiry says so; run refuses an expired entry.
  FM_HOME="$HOME_DIR" "$CONTRACT" archive >/dev/null || fail "archive failed"
  CLOCK=$NOW ds record late --cwd "$SPAWN_ROOT" --start-by $((NOW + 60)) -- late --mode no-mistakes --yolo off || fail "record failed"
  CLOCK=$NOW ds record later --cwd "$SPAWN_ROOT" --start-by $((NOW + 60)) -- later --mode no-mistakes --yolo off || fail "record failed"
  out=$(CLOCK=$((NOW + 61)) ds run later 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "run of an expired start exited $rc, not 1: $out"
  assert_contains "$out" "deferred start later: dropped at its start-by time" "run did not say the start expired"
  out=$(CLOCK=$((NOW + 61)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start late: dropped at its start-by time" "an attended expiry was not announced"
  pass "a start past its start-by time is dropped with why, away and attended alike, listed, and refused by run"
}

# run executes exactly the recorded start: a launch leaves no entry, a start the
# limit refuses again stays recorded with 75, and any other refusal drops it
# into the expired records with why.
test_run_executes_the_recorded_start() {
  local bin out rc
  make_home run
  bin=$(standin_bin run)
  DS_TOOL="$bin/fm-deferred-start.sh"
  CLOCK=$NOW ds record task-new --cwd "$SPAWN_ROOT" -- task-new "$SPAWN_ROOT" --mode local-only --yolo off --model 'a b' \
    || fail "record failed"
  out=$(ds run task-new 2>&1) || fail "run failed: $out"
  [ "$(cat "$TMP_ROOT/run/spawn-args")" = "$(printf '%s\n' "$SPAWN_ROOT" task-new "$SPAWN_ROOT" --mode local-only --yolo off --model 'a b')" ] \
    || fail "run did not pass the recorded arguments exactly: $(cat "$TMP_ROOT/run/spawn-args")"
  assert_absent "$(entry task-new)" "a launched start kept its entry"

  CLOCK=$NOW ds record broken --cwd "$SPAWN_ROOT" -- broken --mode local-only --yolo off || fail "record failed"
  rc=0
  out=$(STANDIN_RC=1 ds run broken 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a failed start exited $rc, not fm-spawn's 1: $out"
  assert_contains "$out" "deferred start broken: dropped when it was run, because fm-spawn refused it (exit 1)" "the failed start was not named"
  assert_not_contains "$out" "stays queued" "a start with no backlog item was said to stay queued"
  assert_absent "$(entry broken)" "a failed start kept its entry"
  assert_contains "$(ds expired)" "broken"$'\t'"$NOW" "a failed start was not kept with the expired starts the return brief reads"
  DS_TOOL=

  # The real spawn refusing on the limit again keeps the entry.
  working busy
  away 1
  CLOCK=$NOW ds record capped --cwd "$SPAWN_ROOT" -- capped --mode no-mistakes --yolo off || fail "record failed"
  rc=0
  out=$(FM_ROOT_OVERRIDE="$SPAWN_ROOT" ds run capped 2>&1) || rc=$?
  [ "$rc" -eq 75 ] || fail "a start the limit refused again exited $rc, not 75: $out"
  assert_contains "$out" "deferred it again (exit 75) with nothing launched; it stays recorded" "the re-deferral was not named"
  assert_present "$(entry capped)" "a re-deferred start lost its entry"
  pass "run executes exactly the recorded start, keeps one the limit refuses again, and drops one that fails otherwise"
}

# A start fm-spawn defers for a reason other than the away limit (project or
# lane capacity, the task set held, no account with room) records nothing
# itself; run keeps the entry, exits 75, and the check announces it again
# after the refire window rather than dropping it.
test_a_start_deferred_otherwise_stays_recorded() {
  local bin out rc code
  make_home deferred-otherwise
  bin=$(standin_bin deferred-otherwise)
  DS_TOOL="$bin/fm-deferred-start.sh"
  for code in 75 76; do
    CLOCK=$NOW ds record "held-$code" --cwd "$SPAWN_ROOT" -- "held-$code" --mode local-only --yolo off || fail "record failed"
    rc=0
    out=$(STANDIN_RC=$code CLOCK=$NOW ds run "held-$code" 2>&1) || rc=$?
    [ "$rc" -eq 75 ] || fail "a start fm-spawn deferred with exit $code exited $rc, not 75: $out"
    assert_contains "$out" "deferred it again (exit $code) with nothing launched; it stays recorded" "the exit $code deferral was not named"
    assert_present "$(entry "held-$code")" "a start fm-spawn deferred with exit $code lost its entry"
    [ -z "$(ds expired)" ] || fail "a start fm-spawn deferred with exit $code was dropped: $(ds expired)"
  done
  out=$(CLOCK=$((NOW + 60)) ds due) || fail "due failed"
  [ -z "$out" ] || fail "a start just run was announced again inside the refire window: $out"
  out=$(CLOCK=$((NOW + 2000)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start held-75: no away worker limit applies now" "a start deferred with exit 75 was not announced again"
  assert_contains "$out" "deferred start held-76: no away worker limit applies now" "a start deferred with exit 76 was not announced again"
  DS_TOOL=
  pass "a start fm-spawn defers for another reason stays recorded, exits 75, and is announced again after the refire window"
}

# A start fm-spawn defers again for its own project's capacity does not hold
# back a younger start that can launch: with a limit of 2 and one worker
# working, B (older, its project full) is run and deferred again, and C, for
# another project, is announced at the next sweep and launches.
test_a_redeferred_start_does_not_starve_one_that_can_launch() {
  local bin out rc
  make_home starve
  bin=$(standin_bin starve)
  DS_TOOL="$bin/fm-deferred-start.sh"
  working task-a
  away 2
  CLOCK=$NOW ds record task-b --cwd "$SPAWN_ROOT" -- task-b --mode local-only --yolo off || fail "record failed"
  CLOCK=$((NOW + 1)) ds record task-c --cwd "$SPAWN_ROOT" -- task-c --mode local-only --yolo off || fail "record failed"
  out=$(CLOCK=$((NOW + 2)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start task-b: 1 of 2 workers are working" "the older start was not announced first"
  assert_not_contains "$out" "deferred start task-c:" "two starts were announced for one free slot"
  rc=0
  out=$(STANDIN_RC=75 CLOCK=$((NOW + 3)) ds run task-b 2>&1) || rc=$?
  [ "$rc" -eq 75 ] || fail "a start its project's capacity deferred exited $rc, not 75: $out"
  out=$(CLOCK=$((NOW + 60)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start task-c: 1 of 2 workers are working" "a start that can launch waited behind one deferred again"
  assert_not_contains "$out" "deferred start task-b:" "the start deferred again was announced inside its refire window"
  out=$(CLOCK=$((NOW + 61)) ds run task-c 2>&1) || fail "the younger start did not launch: $out"
  assert_absent "$(entry task-c)" "the launched start kept its entry"
  working task-c
  out=$(CLOCK=$((NOW + 2000)) ds due) || fail "due failed"
  assert_not_contains "$out" "deferred start task-b:" "the start deferred again was announced with no free slot"
  rm -f "$HOME_DIR/state/task-c.meta" "$HOME_DIR/state/task-c.status"
  out=$(CLOCK=$((NOW + 2001)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start task-b: 1 of 2 workers are working" "the start deferred again was not announced once a slot freed"
  out=$(CLOCK=$((NOW + 2002)) ds run task-b 2>&1) || fail "the start deferred again did not launch: $out"
  assert_absent "$(entry task-b)" "the launched start kept its entry"
  DS_TOOL=
  pass "a start deferred again for its own project's capacity takes no slot and goes after a start that can launch"
}

# Announcing a start fm-spawn deferred again is a fresh claim on the free slot:
# with one slot, a re-deferred start announced at one sweep holds that slot
# through its refire window, so a start recorded after it is not announced
# into the same slot at the next sweep.
test_an_announced_redeferred_start_holds_its_slot() {
  local bin out rc
  make_home reannounce
  bin=$(standin_bin reannounce)
  DS_TOOL="$bin/fm-deferred-start.sh"
  working task-a
  away 2
  CLOCK=$NOW ds record task-b --cwd "$SPAWN_ROOT" -- task-b --mode local-only --yolo off || fail "record failed"
  out=$(CLOCK=$((NOW + 1)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start task-b:" "the start was not announced"
  rc=0
  out=$(STANDIN_RC=75 CLOCK=$((NOW + 2)) ds run task-b 2>&1) || rc=$?
  [ "$rc" -eq 75 ] || fail "a start its project's capacity deferred exited $rc, not 75: $out"
  out=$(CLOCK=$((NOW + 2000)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start task-b: 1 of 2 workers are working" "the start deferred again was not announced into the free slot"
  CLOCK=$((NOW + 2001)) ds record task-d --cwd "$SPAWN_ROOT" -- task-d --mode local-only --yolo off || fail "record failed"
  out=$(CLOCK=$((NOW + 2060)) ds due) || fail "due failed"
  [ -z "$out" ] || fail "a second start was announced into the one slot an announced start holds: $out"
  DS_TOOL=
  pass "a start deferred again and then announced holds its slot through the refire window"
}

# A start fm-spawn deferred again says so: list names it as deferred again,
# and when its start-by time passes the dropped record says fm-spawn deferred
# it, not that an announcement went unanswered.
test_a_redeferred_start_says_fm_spawn_deferred_it() {
  local bin out rc
  make_home redeferred-why
  bin=$(standin_bin redeferred-why)
  DS_TOOL="$bin/fm-deferred-start.sh"
  CLOCK=$NOW ds record task-r --cwd "$SPAWN_ROOT" --start-by $((NOW + 3000)) -- task-r --mode local-only --yolo off \
    || fail "record failed"
  rc=0
  out=$(STANDIN_RC=76 CLOCK=$((NOW + 5)) ds run task-r 2>&1) || rc=$?
  [ "$rc" -eq 75 ] || fail "a start with no account room exited $rc, not 75: $out"
  out=$(CLOCK=$((NOW + 6)) ds list) || fail "list failed"
  assert_contains "$out" "task-r: recorded" "the start was not listed"
  assert_contains "$out" ", deferred again " "list did not say fm-spawn deferred the start again"
  assert_not_contains "$out" "announced" "list called a start fm-spawn deferred again merely announced"
  out=$(CLOCK=$((NOW + 3000)) ds due) || fail "due failed"
  assert_contains "$out" "deferred start task-r: dropped at its start-by time" "the expiry was not announced"
  out=$(ds expired) || fail "expired failed"
  assert_contains "$out" "fm-spawn deferred it again at " "the dropped record did not say fm-spawn deferred the start again"
  assert_contains "$out" "with nothing launched" "the dropped record did not say nothing launched"
  assert_not_contains "$out" "nothing started it" "the dropped record blamed an unanswered announcement"
  DS_TOOL=
  pass "a start fm-spawn deferred again is listed and dropped with fm-spawn's deferral as the reason"
}

# Two runs of one recorded start that overlap launch it once: the second
# refuses while the first is still inside fm-spawn, and leaves the entry alone.
test_overlapping_runs_launch_once() {
  local bin gate out rc first
  make_home overlap
  bin=$(standin_bin overlap)
  DS_TOOL="$bin/fm-deferred-start.sh"
  gate="$TMP_ROOT/overlap/gate"
  mkdir -p "$gate" || fail "could not make the gate folder"
  mkfifo "$gate/started" "$gate/release" || fail "could not make the gate FIFOs"
  CLOCK=$NOW ds record task-once --cwd "$SPAWN_ROOT" -- task-once "$SPAWN_ROOT" --mode local-only --yolo off \
    || fail "record failed"
  STANDIN_GATE=$gate ds run task-once >/dev/null 2>&1 &
  first=$!
  read -r _ < "$gate/started"
  rc=0
  out=$(ds run task-once 2>&1) || rc=$?
  printf 'go\n' > "$gate/release"
  wait "$first" || fail "the first run failed"
  DS_TOOL=
  [ "$rc" -eq 1 ] || fail "an overlapping run exited $rc, not 1: $out"
  assert_contains "$out" "already under way" "the overlapping run did not say a run is under way"
  [ "$(wc -l < "$TMP_ROOT/overlap/spawn-calls" | tr -d ' ')" = 1 ] \
    || fail "the recorded start launched $(wc -l < "$TMP_ROOT/overlap/spawn-calls" | tr -d ' ') times"
  assert_absent "$(entry task-once)" "the launched start kept its entry"
  rc=0
  out=$(ds run task-once 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a run after the launch exited $rc, not 1: $out"
  assert_contains "$out" "no recorded start for task-once" "a run after the launch did not say the start is gone"
  pass "overlapping runs of one recorded start launch it once"
}

# The overnight supervisor may run a recorded start: under the away record the
# branch passes the spawn's role partition and meets its ordinary gates.
test_the_supervisor_runs_a_recorded_start() {
  local out rc=0
  make_home branch
  away 2
  CLOCK=$NOW ds record task-new --cwd "$SPAWN_ROOT" -- task-new --mode no-mistakes --yolo off || fail "record failed"
  out=$(FM_SUPERVISION_ACTOR=branch FM_ROOT_OVERRIDE="$SPAWN_ROOT" ds run task-new 2>&1) || rc=$?
  assert_contains "$out" "main is parked" "the branch's recorded start did not pass the role partition"
  assert_not_contains "$out" "the supervision branch never performs this action" "the branch was refused the recorded start"
  # This fixture has no backlog item, so fm-spawn's queued-work gate refuses
  # it and the entry is dropped, named once.
  assert_contains "$out" "queued unblocked work" "the recorded start did not reach fm-spawn's own gate"
  [ "$rc" -ne 0 ] || fail "a start with no backlog item launched"
  assert_absent "$(entry task-new)" "a refused start kept its entry"
  pass "the supervision branch runs a recorded start under the away record, through fm-spawn's own gates"
}

test_start_by_and_spawn_flags_are_validated() {
  local out rc later iso other
  make_home flags
  later=$((NOW + 86400))
  iso=$(date -u -r "$later" +%Y-%m-%dT%H:%MZ 2>/dev/null || date -u -d "@$later" +%Y-%m-%dT%H:%MZ)
  [ "$(FM_DEFERRED_START_NOW=$NOW "$TOOL" start-by "$iso")" = "$((later / 60 * 60))" ] \
    || fail "the UTC start-by time $iso was misread"
  out=$(FM_DEFERRED_START_NOW=$NOW "$TOOL" start-by 07:00) || fail "HH:MM was refused"
  [ "$out" -gt "$NOW" ] && [ "$out" -le $((NOW + 86400)) ] || fail "07:00 is not the next local occurrence: $out"
  for bad in 7am 25:00 2020-01-01T00:00Z; do
    rc=0
    FM_DEFERRED_START_NOW=$NOW "$TOOL" start-by "$bad" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 2 ] || fail "start-by '$bad' was not refused with 2 (rc=$rc)"
  done
  out=$(spawn task-x --mode local-only --yolo off --upstream-sync 2>&1) && fail "--upstream-sync without --upkeep was accepted"
  assert_contains "$out" "--upstream-sync marks a fresh local-only ship" "--upstream-sync without --upkeep"
  out=$(spawn task-x --mode no-mistakes --yolo off --upkeep --upstream-sync 2>&1) && fail "--upstream-sync on a no-mistakes ship was accepted"
  assert_contains "$out" "needs --mode local-only and --upkeep" "--upstream-sync on another mode"
  # --upstream-sync belongs to FirstMate's and the T3 Code fork's own merges.
  # An unreadable capacity declaration stops every admitted start at the very
  # next gate, so no case here can launch a worker.
  printf 'broken\n' > "$HOME_DIR/config/project-capacity"
  for other in other-project t3code-fork; do
    git init -q -b main "$TMP_ROOT/flags/$other"
    git -C "$TMP_ROOT/flags/$other" commit -q --allow-empty -m "$other"
  done
  rc=0
  out=$(FM_SPAWN_NO_GUARD=1 spawn task-x "$TMP_ROOT/flags/other-project" claude --mode local-only --yolo off --upkeep --upstream-sync 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "--upstream-sync on a project that is neither FirstMate nor t3code-fork exited $rc, not 1: $out"
  assert_contains "$out" "is neither this FirstMate repository nor t3code-fork" "--upstream-sync on another project"
  assert_absent "$HOME_DIR/state/task-x.meta" "a refused --upstream-sync start wrote a task record"
  for other in "$TMP_ROOT/flags/t3code-fork" "$SPAWN_ROOT"; do
    out=$(FM_SPAWN_NO_GUARD=1 spawn task-x "$other" claude --mode local-only --yolo off --upkeep --upstream-sync 2>&1) \
      && fail "the fixture's unreadable capacity declaration did not stop the start on $other"
    assert_not_contains "$out" "is neither this FirstMate repository" "--upstream-sync refused on $other"
    assert_contains "$out" "project capacity declaration is unreadable" "the start on $other did not reach the next gate"
  done
  # --nightly-review needs --upkeep and a project whose reviewed line is configured.
  out=$(spawn task-x --mode no-mistakes --yolo on --nightly-review 2>&1) && fail "--nightly-review without --upkeep was accepted"
  assert_contains "$out" "--nightly-review marks a fresh ship started by the nightly routine" "--nightly-review without --upkeep"
  rc=0
  out=$(FM_SPAWN_NO_GUARD=1 spawn task-x "$TMP_ROOT/flags/other-project" claude --mode no-mistakes --yolo on --upkeep --nightly-review 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "--nightly-review on an unconfigured project exited $rc, not 1: $out"
  assert_contains "$out" "--nightly-review needs a project whose reviewed line is configured" "--nightly-review on an unconfigured project"
  assert_absent "$HOME_DIR/state/task-x.meta" "a refused --nightly-review start wrote a task record"
  printf 'other landing=%s copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' \
    "$TMP_ROOT/flags/other-project" "$TMP_ROOT/flags/other-project" > "$HOME_DIR/config/reviewed-line"
  out=$(FM_SPAWN_NO_GUARD=1 spawn task-x "$TMP_ROOT/flags/other-project" claude --mode no-mistakes --yolo on --upkeep --nightly-review 2>&1) \
    && fail "the fixture's unreadable capacity declaration did not stop the nightly review start"
  assert_not_contains "$out" "--nightly-review needs" "--nightly-review refused on a configured project"
  assert_contains "$out" "project capacity declaration is unreadable" "the nightly review start did not reach the next gate"
  rm -f "$HOME_DIR/config/reviewed-line"
  # At the away limit the refusal still comes first: nothing is recorded to
  # run later, while an allowed project is deferred as usual.
  working busy
  away 1
  rc=0
  out=$(FM_SPAWN_NO_GUARD=1 spawn task-y "$TMP_ROOT/flags/other-project" claude --mode local-only --yolo off --upkeep --upstream-sync 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "--upstream-sync on another project at the away limit exited $rc, not 1: $out"
  assert_contains "$out" "is neither this FirstMate repository nor t3code-fork" "--upstream-sync on another project at the away limit"
  assert_absent "$(entry task-y)" "a refused --upstream-sync start was recorded to run later"
  rc=0
  out=$(FM_SPAWN_NO_GUARD=1 spawn task-z "$TMP_ROOT/flags/t3code-fork" claude --mode local-only --yolo off --upkeep --upstream-sync 2>&1) || rc=$?
  [ "$rc" -eq 75 ] || fail "--upstream-sync on t3code-fork at the away limit exited $rc, not 75: $out"
  assert_present "$(entry task-z)" "an allowed --upstream-sync start at the away limit was not recorded"
  out=$(spawn task-x --secondmate --start-by 07:00 2>&1) && fail "--start-by on a secondmate was accepted"
  assert_contains "$out" "--start-by applies to a fresh ship or scout start" "--start-by on a secondmate"
  pass "start-by times are read as the next local HH:MM or a future UTC time, and the new spawn flags are refused outside their use"
}

. "$ROOT/bin/fm-classify-lib.sh"
fm_test_run \
  test_finished_workers_do_not_hold_the_limit \
  test_a_capped_spawn_records_its_start_and_exits_75 \
  test_the_check_fires_when_room_opens_and_stays_quiet_otherwise \
  test_a_start_behind_other_work_waits_for_its_item \
  test_a_blocked_start_is_warned_then_dropped_out_loud \
  test_an_expired_start_is_dropped_and_reported \
  test_run_executes_the_recorded_start \
  test_a_start_deferred_otherwise_stays_recorded \
  test_a_redeferred_start_does_not_starve_one_that_can_launch \
  test_a_start_whose_item_is_done_is_dropped \
  test_an_announced_redeferred_start_holds_its_slot \
  test_a_redeferred_start_says_fm_spawn_deferred_it \
  test_overlapping_runs_launch_once \
  test_the_supervisor_runs_a_recorded_start \
  test_start_by_and_spawn_flags_are_validated
