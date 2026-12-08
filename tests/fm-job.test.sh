#!/usr/bin/env bash
# tests/fm-job.test.sh - bin/fm-job.sh, the detached-job launcher.
#
# Drives the real executable against hermetic homes and pins:
#   1. A started job runs detached: its runner is reparented to init in a
#      session of its own, the command runs in the requested directory, its
#      output lands in the log, and the record ends with the exit code and a
#      passed or failed outcome.
#   2. A job past its timeout is stopped and reads timed-out; a stopped job
#      reads stopped; a process the command left in its group is stopped when
#      the command ends.
#   3. `live` lists exactly the running jobs whose runner is still the process
#      that recorded itself.
#   4. `deliver` sends each ended job's result once, through the task's
#      durable steering inbox (the real bin/fm-send.sh over a stub tmux),
#      records a job whose runner vanished as lost, and leaves running jobs
#      and jobs of tasks no longer recorded alone.
#   5. `reap` stops a task's running jobs and removes their records.
#   6. `follow` streams a job's log until it ends, exits with its code, leaves
#      the job running when cut, and re-attaches to a running or ended job;
#      `follow --from-end` re-attaches at the log's last FM_JOB_TAIL_LINES
#      lines instead of repeating it from the start.
#      A follow of a job still running after FM_JOB_FOLLOW_MAX seconds ends by
#      itself, says the job is still running and the worker should declare the
#      wait, exits 75, and leaves the result undelivered for `deliver`.
#   7. A start for a task this home does not record is refused.
#   8. `deliver` holds a just-ended result for FM_JOB_DELIVER_GRACE seconds, so
#      a follower that saw the end marks it first and no second copy is sent,
#      while a result no follower took is still sent on a later cycle.
#   9. firstmate's own job (`--firstmate`) runs detached with no task record,
#      appends to a named --log file without touching its earlier lines, and
#      start prints its record (runner pid, start time); `follow` and the
#      result read only this job's own output.
#  10. `detached` passes only inside a running job, so a build script that
#      calls it refuses to run from firstmate's own shell.
#  11. firstmate's own job's end - passed, failed, or lost because its runner
#      is gone - is queued as a check wake at once (no deadline to wait for),
#      printed for the watcher, which wakes with it, and sent only once.
#  12. A delivered job of firstmate's is forgotten after FM_JOB_KEEP seconds
#      (its --log file stays), job numbers still count up, and firstmate's
#      jobs are never reaped.
#  13. `now` names a waiting job's lock, its holder, and how long it waited;
#      `locks` lists the holder and waiters of every lock a job of this home
#      touches; `contention`, through the watcher's job tick, raises a queue
#      past FM_JOB_LOCK_WAIT_ALERT and an idle placeholder holder as one check
#      wake each, once per episode, and ignores locks outside this home's jobs.
#  14. A job started with T3 Code's Claude CLI marker (T3CODE_CLAUDE_CLI) set
#      runs without it, so T3's kill of that CLI's marked processes on exit
#      cannot reach the job, and keeps the rest of the caller's environment.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

JOB="$ROOT/bin/fm-job.sh"
TMP_ROOT=$(fm_test_tmproot fm-job)

# Stub tmux: the doorbell fm-send rings is logged and every other call passes.
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/tmux" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  send-keys) exit 0 ;;
  display-message)
    for a in "$@"; do case "$a" in *cursor_y*) printf '1\n'; exit 0 ;; esac; done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane) printf '╭────╮\n│    │\n╰────╯\n'; exit 0 ;;
  list-windows) printf 'fm-t1\n'; exit 0 ;;
esac
exit 0
SH
chmod +x "$FAKEBIN/tmux"

STARTED_PIDS=()
cleanup_jobs() {
  local p
  for p in ${STARTED_PIDS[@]+"${STARTED_PIDS[@]}"}; do
    kill -KILL -- "-$p" 2>/dev/null || true
    kill -KILL "$p" 2>/dev/null || true
  done
}

new_home() {  # <name> -> home with task t1 recorded
  local h="$TMP_ROOT/$1"
  mkdir -p "$h/state" "$h/wt"
  fm_write_meta "$h/state/t1.meta" "window=sess:fm-t1" "kind=ship" "harness=claude" "worktree=$h/wt"
  printf '%s\n' "$h"
}

job() {  # <home> <args...>: deliver's grace is 0 unless DELIVER_GRACE is set
  local h=$1
  shift
  env PATH="$FAKEBIN:$PATH" FM_HOME="$h" FM_SEND_SETTLE=0 FM_JOB_KILL_GRACE=1 \
    FM_JOB_DELIVER_GRACE="${DELIVER_GRACE:-0}" "$JOB" "$@"
}

rec() { printf '%s\n' "$1/state/t1.jobs/$2/record"; }  # <home> <job>

field() {  # <record> <key>: last value
  awk -v k="$2=" 'index($0, k) == 1 { v = substr($0, length(k) + 1) } END { print v }' "$1"
}

wait_outcome() {  # <record> [seconds]
  local i
  for ((i = 0; i < ${2:-20} * 10; i++)); do
    [ -n "$(field "$1" outcome)" ] && return 0
    sleep 0.1
  done
  return 1
}

remember_runner() {  # <record>
  local pid
  pid=$(field "$1" runner_pid)
  [ -z "$pid" ] || STARTED_PIDS+=("$pid")
  pid=$(field "$1" command_pgid)
  [ -z "$pid" ] || STARTED_PIDS+=("$pid")
}

test_start_runs_detached_and_records_the_result() {
  local h out r runner ppid sess own_sess
  h=$(new_home start)
  mkdir -p "$h/wt/sub"
  out=$(job "$h" start t1 --cwd "$h/wt/sub" -- bash -c 'pwd; echo to-stderr >&2; sleep 1; exit 3') \
    || fail "start failed: $out"
  assert_contains "$out" "job: 1" "start names the job number"
  assert_contains "$out" "log: $h/state/t1.jobs/1/log" "start names the log"
  r=$(rec "$h" 1)
  remember_runner "$r"
  runner=$(field "$r" runner_pid)
  ppid=$(ps -o ppid= -p "$runner" | tr -d ' ')
  # A Linux user session's systemd is a subreaper and adopts orphans in init's
  # place, which bin/fm-fleet-idle.sh accepts as detached too.
  if [ "$ppid" != 1 ]; then
    case "$(ps -o comm= -p "$ppid" 2>/dev/null)" in
      systemd|*/systemd) ;;
      *) fail "the runner should be reparented to init, parent is $ppid" ;;
    esac
  fi
  sess=$(ps -o sess= -p "$runner" | tr -d ' ')
  own_sess=$(ps -o sess= -p "$$" | tr -d ' ')
  if [ -n "$sess" ] && [ "$sess" != 0 ]; then
    [ "$sess" != "$own_sess" ] || fail "the runner should not share the caller's session"
  fi
  [ "$(ps -o pgid= -p "$runner" | tr -d ' ')" != "$(ps -o pgid= -p "$$" | tr -d ' ')" ] \
    || fail "the runner should not share the caller's process group"
  wait_outcome "$r" || fail "the job never recorded an outcome"
  [ "$(field "$r" outcome)" = failed ] || fail "a nonzero exit should read failed: $(cat "$r")"
  [ "$(field "$r" exit)" = 3 ] || fail "the exit code should be recorded: $(cat "$r")"
  [ "$(head -n 1 "$h/state/t1.jobs/1/log")" = "$h/wt/sub" ] || fail "the command should run in the requested directory" "the command should run in the requested directory"
  assert_grep "to-stderr" "$h/state/t1.jobs/1/log" "stderr should land in the log"
  out=$(job "$h" start t1 --cwd "$h/wt" -- true) || fail "second start failed: $out"
  assert_contains "$out" "job: 2" "a second job takes the next number"
  r=$(rec "$h" 2)
  wait_outcome "$r" || fail "the second job never ended"
  [ "$(field "$r" outcome)" = passed ] || fail "exit 0 should read passed: $(cat "$r")"
  out=$(job "$h" status t1)
  assert_contains "$out" $'1\tfailed\texit=3' "status lists the failed job"
  assert_contains "$out" $'2\tpassed\texit=0' "status lists the passed job"
  pass "a job runs detached in its own session, logs its output, and records its outcome"
}

test_timeout_stop_and_leftovers() {
  local h r out left i
  h=$(new_home stop)
  job "$h" start t1 --timeout 1 -- sleep 30 >/dev/null || fail "timeout job did not start"
  r=$(rec "$h" 1)
  remember_runner "$r"
  wait_outcome "$r" 15 || fail "a job past its timeout was not stopped"
  [ "$(field "$r" outcome)" = timed-out ] || fail "a job past its timeout should read timed-out: $(cat "$r")"

  job "$h" start t1 -- sleep 30 >/dev/null || fail "stop job did not start"
  r=$(rec "$h" 2)
  remember_runner "$r"
  out=$(job "$h" stop t1 2) || fail "stop failed: $out"
  [ "$(field "$r" outcome)" = stopped ] || fail "a stopped job should read stopped: $(cat "$r")"

  job "$h" start t1 -- bash -c "sleep 300 & echo \$! > '$h/left.pid'; exit 0" >/dev/null || fail "leftover job did not start"
  r=$(rec "$h" 3)
  remember_runner "$r"
  wait_outcome "$r" 15 || fail "the leftover job never ended"
  left=$(cat "$h/left.pid")
  STARTED_PIDS+=("$left")
  for ((i = 0; i < 50; i++)); do kill -0 "$left" 2>/dev/null || break; sleep 0.1; done
  ! kill -0 "$left" 2>/dev/null || fail "a process the command left in its group should be stopped with the job"
  [ "$(field "$r" outcome)" = passed ] || fail "the command itself passed: $(cat "$r")"
  pass "a job is stopped at its timeout or on request, and leaves nothing running when it ends"
}

test_timer_ends_with_its_runner() {
  local h r runner cpgid p kids timer i
  h=$(new_home timer)
  FM_JOB_TIMER_POLL=1 job "$h" start t1 --timeout 600 -- sleep 300 >/dev/null || fail "timer job did not start"
  r=$(rec "$h" 1)
  remember_runner "$r"
  runner=$(field "$r" runner_pid)
  cpgid=$(field "$r" command_pgid)
  for ((i = 0; i < 50; i++)); do
    kids=$(ps -axo pid=,ppid= | awk -v r="$runner" -v c="$cpgid" '$2 == r && $1 != c {print $1}')
    [ -n "$kids" ] && break
    sleep 0.1
  done
  [ -n "$kids" ] || fail "the runner has no timer process to check"
  timer=$(printf '%s\n' "$kids" | head -n 1)
  STARTED_PIDS+=("$timer")
  kill -KILL "$runner" || fail "could not kill the runner"
  for ((i = 0; i < 100; i++)); do kill -0 "$timer" 2>/dev/null || break; sleep 0.1; done
  ! kill -0 "$timer" 2>/dev/null || fail "a timer must exit once its runner is gone, not wait out the timeout and signal a stale process group"
  [ ! -e "$(dirname "$r")/timed-out" ] || fail "an orphaned timer must not mark the job timed out"
  pass "a job's timeout timer exits when its runner is killed"
}

# A runner killed outright leaves its command running in its own group; deliver
# stops that command before reporting the job lost, so the worker's rerun is
# never a second copy, and a group whose leader is no longer the recorded
# process is never signalled.
test_deliver_stops_a_command_its_runner_left() {
  local h r runner cpgid i
  h=$(new_home orphan)
  job "$h" start t1 -- sleep 300 >/dev/null || fail "orphan job did not start"
  r=$(rec "$h" 1)
  remember_runner "$r"
  runner=$(field "$r" runner_pid)
  for ((i = 0; i < 50; i++)); do
    [ -n "$(field "$r" command_pgid)" ] && break
    sleep 0.1
  done
  cpgid=$(field "$r" command_pgid)
  [ -n "$cpgid" ] || fail "the runner never recorded its command"
  kill -KILL "$runner" || fail "could not kill the runner"
  for ((i = 0; i < 50; i++)); do kill -0 "$runner" 2>/dev/null || break; sleep 0.1; done
  kill -0 -- "-$cpgid" 2>/dev/null || fail "the command should outlive a killed runner until something stops it"
  job "$h" deliver || fail "deliver failed"
  ! kill -0 -- "-$cpgid" 2>/dev/null || fail "deliver must stop the command a dead runner left running before reporting it lost"
  [ "$(field "$r" outcome)" = lost ] || fail "the job should read lost: $(cat "$r")"
  [ -n "$(field "$r" notified)" ] || fail "the lost result should be delivered"

  # A record whose command group leader is not the process it started (pid
  # reuse) is reported lost without signalling that group.
  set -m
  sleep 300 &
  cpgid=$!
  set +m
  STARTED_PIDS+=("$cpgid")
  kill -0 -- "-$cpgid" 2>/dev/null || fail "the stand-in process should lead its own group"
  mkdir -p "$h/state/t1.jobs/2"
  : > "$h/state/t1.jobs/2/log"
  printf 'task=t1\njob=2\ncommand=sleep 300\ncwd=%s\nlog=%s\ntimeout=60\nstarted=100\nrunner_identity=gone\nrunner_pid=999999\ncommand_start=Thu Jan  1 00:00:00 1970\ncommand_pgid=%s\n' \
    "$h/wt" "$h/state/t1.jobs/2/log" "$cpgid" > "$h/state/t1.jobs/2/record"
  job "$h" deliver || fail "deliver with a reused command pid failed"
  [ "$(field "$(rec "$h" 2)" outcome)" = lost ] || fail "the job with a reused command pid should read lost"
  kill -0 -- "-$cpgid" 2>/dev/null || fail "a process that only reuses the recorded pid must never be signalled"
  kill -KILL "$cpgid" 2>/dev/null || true
  pass "deliver stops a command its killed runner left running, and never signals a reused pid"
}

test_live_deliver_and_lost() {
  local h r out msg body
  h=$(new_home deliver)
  job "$h" start t1 -- bash -c 'echo all 12 tests passed' >/dev/null || fail "quick job did not start"
  wait_outcome "$(rec "$h" 1)" || fail "quick job never ended"
  job "$h" start t1 -- sleep 30 >/dev/null || fail "running job did not start"
  r=$(rec "$h" 2)
  remember_runner "$r"
  out=$(job "$h" live)
  [ "$out" = "t1"$'\t'"$(field "$r" runner_pid)" ] || fail "live should list exactly the running job: $out"

  # A third job whose runner vanished without an outcome, as after a reboot.
  mkdir -p "$h/state/t1.jobs/3"
  : > "$h/state/t1.jobs/3/log"
  printf 'task=t1\njob=3\ncommand=make test\ncwd=%s\nlog=%s\ntimeout=60\nstarted=100\nrunner_identity=gone\nrunner_pid=999999\n' \
    "$h/wt" "$h/state/t1.jobs/3/log" > "$h/state/t1.jobs/3/record"

  job "$h" deliver || fail "deliver failed"
  [ -n "$(field "$(rec "$h" 1)" notified)" ] || fail "the ended job should be marked delivered"
  [ -z "$(field "$r" notified)" ] || fail "a running job must not be delivered"
  [ "$(field "$(rec "$h" 3)" outcome)" = lost ] || fail "a vanished runner should read lost"
  msg=$(find "$h/state/t1.inbox" -maxdepth 1 -name '*.msg' | sort -V)
  [ "$(printf '%s\n' "$msg" | wc -l | tr -d ' ')" = 2 ] || fail "two results should be in the inbox: $msg"
  body=$(bash -c '. "$1"; fm_task_inbox_body "$2"' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$(printf '%s\n' "$msg" | head -1)")
  assert_contains "$body" "Your detached job 1 ended: passed (exit 0)" "the result names the job and outcome"
  assert_contains "$body" "Log: $h/state/t1.jobs/1/log" "the result names the log"
  assert_contains "$body" "all 12 tests passed" "the result carries the log's last lines"
  body=$(bash -c '. "$1"; fm_task_inbox_body "$2"' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$(printf '%s\n' "$msg" | tail -1)")
  assert_contains "$body" "Your detached job 3 ended: lost" "a lost job is reported as lost"

  job "$h" deliver || fail "second deliver failed"
  [ "$(find "$h/state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')" = 2 ] \
    || fail "a delivered result must not be sent twice"

  # A job of a task no longer recorded is left alone.
  mkdir -p "$h/state/t9.jobs/1"
  printf 'task=t9\njob=1\noutcome=passed\nexit=0\n' > "$h/state/t9.jobs/1/record"
  job "$h" deliver || fail "deliver with an unrecorded task failed"
  [ -z "$(field "$h/state/t9.jobs/1/record" notified)" ] || fail "an unrecorded task's job must not be delivered"
  [ ! -e "$h/state/t9.inbox" ] || fail "no inbox should be created for an unrecorded task"
  pass "deliver sends each ended or lost job's result once through the steering inbox"
}

test_watcher_tick_delivers() {
  local h
  h=$(new_home watcher)
  mkdir -p "$h/state/t1.jobs/1"
  printf 'done\n' > "$h/state/t1.jobs/1/log"
  printf 'task=t1\njob=1\ncommand=make test\ncwd=%s\nlog=%s\nstarted=100\nexit=0\nfinished=160\noutcome=passed\n' \
    "$h/wt" "$h/state/t1.jobs/1/log" > "$h/state/t1.jobs/1/record"
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  env PATH="$FAKEBIN:$PATH" FM_HOME="$h" FM_STATE_OVERRIDE="$h/state" FM_SEND_SETTLE=0 bash -eu -c '
    . "$1/bin/fm-watch.sh"
    detached_job_tick
  ' _ "$ROOT" || fail "the watcher's detached-job tick failed"
  [ -f "$h/state/t1.inbox/001.msg" ] || fail "the watcher tick should deliver an ended job's result"
  [ -n "$(field "$h/state/t1.jobs/1/record" notified)" ] || fail "the watcher tick should mark the result delivered"
  pass "the watcher's cycle delivers ended jobs' results"
}

test_reap_stops_and_removes() {
  local h r runner pgid
  h=$(new_home reap)
  job "$h" start t1 -- sleep 30 >/dev/null || fail "reap job did not start"
  r=$(rec "$h" 1)
  remember_runner "$r"
  runner=$(field "$r" runner_pid)
  pgid=$(field "$r" command_pgid)
  job "$h" reap t1 || fail "reap failed"
  [ ! -e "$h/state/t1.jobs" ] || fail "reap should remove the task's job records"
  ! kill -0 -- "-$pgid" 2>/dev/null || fail "reap should stop the job's command"
  sleep 0.5
  ! kill -0 "$runner" 2>/dev/null || fail "the runner should exit once its command is stopped"
  job "$h" reap t1 || fail "reap with nothing to reap should succeed"
  pass "reap stops a task's running jobs and removes their records"
}

test_follow_streams_survives_a_cut_and_reattaches() {
  local h r out rc fpid
  h=$(new_home follow)
  job "$h" start t1 -- bash -c 'echo first; sleep 2; echo second; exit 4' >/dev/null || fail "start failed"
  r=$(rec "$h" 1)
  remember_runner "$r"
  # A follow cut mid-job leaves the job running.
  job "$h" follow t1 1 > "$h/cut.out" 2>&1 &
  fpid=$!
  sleep 0.5
  kill -KILL "$fpid" 2>/dev/null
  wait "$fpid" 2>/dev/null
  [ -z "$(field "$r" outcome)" ] || fail "the job should still run after its follow was cut"
  # A new follow re-attaches, streams the whole log, and ends with the job.
  rc=0
  out=$(env FM_JOB_FOLLOW_POLL=0.2 PATH="$FAKEBIN:$PATH" FM_HOME="$h" "$JOB" follow t1 1) || rc=$?
  expect_code 4 "$rc" "follow exits with the job's exit code"
  assert_contains "$out" "first" "follow prints the log from its start"
  assert_contains "$out" "second" "follow prints lines written while it waits"
  assert_contains "$out" "job 1 ended: failed (exit 4)" "follow prints the result"
  assert_contains "$out" "log: $h/state/t1.jobs/1/log" "follow names the log"
  [ -n "$(field "$r" notified)" ] || fail "a follow that saw the end marks the result delivered"
  # Following an ended job prints the result at once.
  rc=0
  out=$(job "$h" follow t1 1) || rc=$?
  expect_code 4 "$rc" "a follow of an ended job still exits with its code"
  assert_contains "$out" "job 1 ended: failed (exit 4)" "a follow of an ended job prints its result"
  pass "follow streams a job, survives being cut, re-attaches, and returns the job's exit code"
}

test_follow_from_end_reattaches_at_the_last_lines() {
  local h r out rc i
  h=$(new_home from-end)
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  job "$h" start t1 -- bash -c 'for i in 01 02 03 04 05 06 07 08 09 10; do echo "row-$i"; done; sleep 2; echo after; exit 0' >/dev/null \
    || fail "start failed"
  r=$(rec "$h" 1)
  remember_runner "$r"
  for ((i = 0; i < 50; i++)); do
    grep -q row-10 "$h/state/t1.jobs/1/log" 2>/dev/null && break
    sleep 0.1
  done
  rc=0
  out=$(env FM_JOB_TAIL_LINES=3 FM_JOB_FOLLOW_POLL=0.2 PATH="$FAKEBIN:$PATH" FM_HOME="$h" "$JOB" follow t1 1 --from-end) || rc=$?
  expect_code 0 "$rc" "a re-attach exits with the job's exit code"
  assert_not_contains "$out" "row-01" "a re-attach does not repeat the log from its start"
  assert_not_contains "$out" "row-07" "a re-attach starts at the last FM_JOB_TAIL_LINES lines"
  assert_contains "$out" "row-08"$'\n'"row-09"$'\n'"row-10" "a re-attach shows the last FM_JOB_TAIL_LINES lines"
  assert_contains "$out" "earlier output is in $h/state/t1.jobs/1/log" "a re-attach names where the earlier output is"
  assert_contains "$out" "after" "a re-attach streams lines written while it waits"
  assert_contains "$out" "job 1 ended: passed (exit 0)" "a re-attach prints the result"
  rc=0
  job "$h" follow t1 1 --tail >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "an unknown follow option is refused"
  pass "follow --from-end re-attaches at the log's last lines"
}

test_deliver_waits_for_a_follower_to_take_the_result() {
  local h out rc j
  h=$(new_home grace)
  # Job 1 has just ended and a follower is watching it; job 2 just ended with
  # nobody watching.
  for j in 1 2; do
    mkdir -p "$h/state/t1.jobs/$j"
    printf 'done %s\n' "$j" > "$h/state/t1.jobs/$j/log"
    printf 'task=t1\njob=%s\ncommand=make test\ncwd=%s\nlog=%s\nstarted=%s\nexit=0\nfinished=%s\noutcome=passed\n' \
      "$j" "$h/wt" "$h/state/t1.jobs/$j/log" "$(($(date +%s) - 60))" "$(date +%s)" > "$h/state/t1.jobs/$j/record"
  done
  DELIVER_GRACE=2 job "$h" deliver || fail "deliver failed"
  [ ! -e "$h/state/t1.inbox" ] || fail "a result that ended moments ago must wait for a follower: $(ls "$h/state/t1.inbox")"
  rc=0
  out=$(job "$h" follow t1 1) || rc=$?
  expect_code 0 "$rc" "the follower exits with the job's code"
  assert_contains "$out" "job 1 ended: passed (exit 0)" "the follower shows the result"
  sleep 3
  DELIVER_GRACE=2 job "$h" deliver || fail "deliver after the grace failed"
  [ "$(find "$h/state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')" = 1 ] \
    || fail "exactly the result no follower took should be sent"
  out=$(bash -c '. "$1"; fm_task_inbox_body "$2"' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$(find "$h/state/t1.inbox" -maxdepth 1 -name '*.msg')")
  assert_contains "$out" "Your detached job 2 ended: passed" "the unwatched job's result is delivered after the grace"
  [ -n "$(field "$(rec "$h" 2)" notified)" ] || fail "the unwatched job should be marked delivered"
  pass "deliver leaves a just-ended result to its follower and sends one nobody took"
}

test_follow_ends_at_its_bound_and_leaves_the_result_for_deliver() {
  local h r out rc
  h=$(new_home bound)
  job "$h" start t1 -- bash -c 'echo working; sleep 5; echo finished; exit 3' >/dev/null || fail "start failed"
  r=$(rec "$h" 1)
  remember_runner "$r"
  rc=0
  out=$(FM_JOB_FOLLOW_MAX=2 FM_JOB_FOLLOW_POLL=0.2 job "$h" follow t1 1) || rc=$?
  expect_code 75 "$rc" "a follow that reaches its bound exits 75"
  assert_contains "$out" "working" "a bounded follow still streams the log"
  assert_contains "$out" "job 1 is still running after 2s of following" "a bounded follow says the job is still running"
  assert_contains "$out" "Declare the wait and end your turn" "a bounded follow tells the worker to declare the wait"
  assert_contains "$out" "log: $h/state/t1.jobs/1/log" "a bounded follow names the log"
  assert_not_contains "$out" "ended:" "a bounded follow does not report an outcome"
  [ -z "$(field "$r" outcome)" ] || fail "the job should keep running after its follow reached the bound"
  [ -z "$(field "$r" notified)" ] || fail "a follow that reached its bound must not mark the result delivered"
  wait_outcome "$r" 20 || fail "the job should end on its own"
  job "$h" deliver || fail "deliver failed"
  [ "$(find "$h/state/t1.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')" = 1 ] \
    || fail "deliver should send the result of a job whose follow reached its bound"
  out=$(bash -c '. "$1"; fm_task_inbox_body "$2"' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$(find "$h/state/t1.inbox" -maxdepth 1 -name '*.msg')")
  assert_contains "$out" "Your detached job 1 ended: failed (exit 3)" "the result arrives as an instruction"
  # A job that ends inside the bound is reported as before, with its own code.
  job "$h" start t1 -- bash -c 'echo quick; exit 4' >/dev/null || fail "second start failed"
  r=$(rec "$h" 2)
  remember_runner "$r"
  rc=0
  out=$(FM_JOB_FOLLOW_MAX=30 FM_JOB_FOLLOW_POLL=0.2 job "$h" follow t1 2) || rc=$?
  expect_code 4 "$rc" "a job that ends inside the bound keeps its own exit code"
  assert_contains "$out" "job 2 ended: failed (exit 4)" "a job that ends inside the bound prints its result"
  [ -n "$(field "$r" notified)" ] || fail "a follow that saw the end marks the result delivered"
  rc=0
  FM_JOB_FOLLOW_MAX=soon job "$h" follow t1 2 >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "an unusable FM_JOB_FOLLOW_MAX is refused"
  pass "follow ends by itself at its bound, exits 75, and leaves the result for deliver"
}

# `now` tells a job waiting on a lock wrapper from one running: a lockf or
# flock that has not started its command has no child. A worker's paused line
# written while its job queued goes stale once the job takes the lock.
test_now_tells_a_job_waiting_for_its_lock_from_a_running_one() {
  local h r lock holder i out wrap
  if command -v lockf >/dev/null 2>&1; then wrap="lockf -k"
  elif command -v flock >/dev/null 2>&1; then wrap="flock"
  else
    pass "now: no lockf or flock on this host; the lock-wait reading is not exercised"
    return 0
  fi
  h=$(new_home now)
  lock="$h/heavy.lock"
  assert_equals "" "$(job "$h" now t1)" "a task with no job must print nothing"
  # shellcheck disable=SC2086 # $wrap is the wrapper and its flag
  $wrap "$lock" sleep 30 &
  holder=$!
  STARTED_PIDS+=("$holder")
  for ((i = 0; i < 50; i++)); do
    [ -n "$(pgrep -P "$holder" 2>/dev/null)" ] && break
    sleep 0.1
  done
  # shellcheck disable=SC2086
  job "$h" start t1 -- $wrap "$lock" sleep 30 >/dev/null || fail "lock job did not start"
  r=$(rec "$h" 1)
  for ((i = 0; i < 50; i++)); do
    [ -n "$(field "$r" command_pgid)" ] && break
    sleep 0.1
  done
  remember_runner "$r"
  sleep 0.5
  out=$(job "$h" now t1)
  assert_contains "$out" "job 1 waiting " "a job whose lock wrapper has not started its command must read as waiting"
  assert_contains "$out" " for its lock $lock, held by pid $holder for " "a waiting job names its lock and a holder outside every job by its pid"
  pkill -P "$holder" 2>/dev/null || true
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  out=
  for ((i = 0; i < 50; i++)); do
    out=$(job "$h" now t1)
    [ "$out" = "job 1 running" ] && break
    sleep 0.1
  done
  assert_equals "job 1 running" "$out" "a job whose lock wrapper took the lock and started its command must read as running"
  job "$h" stop t1 1 >/dev/null || fail "lock job did not stop"
  assert_equals "" "$(job "$h" now t1)" "an ended job must not be listed"
  pass "now: a job waiting for its lock reads as waiting, and as running once it takes the lock"
}

lock_wrapper() {  # -> the lock wrapper command words on this host, or nothing
  if command -v lockf >/dev/null 2>&1; then printf 'lockf -k'
  elif command -v flock >/dev/null 2>&1; then printf 'flock'
  fi
}

wait_lock_child() {  # <record>: wait until the job's lock wrapper started its command
  local i pgid
  for ((i = 0; i < 50; i++)); do
    pgid=$(field "$1" command_pgid)
    [ -n "$pgid" ] && [ -n "$(pgrep -P "$pgid" 2>/dev/null)" ] && return 0
    sleep 0.1
  done
  return 1
}

# A job queued behind another job's lock past FM_JOB_LOCK_WAIT_ALERT, and a
# lock held by an idle placeholder (a job whose guarded command only sleeps),
# reach firstmate as check wakes through the watcher's job tick, naming the
# holder, the waiters, and how long each has waited; each is raised once while
# it lasts, and forgotten once it clears.
test_contention_wakes_firstmate_once_per_queue_and_idle_holder() {
  local h wrap lock r1 r2 out queue i
  wrap=$(lock_wrapper)
  if [ -z "$wrap" ]; then
    pass "contention: no lockf or flock on this host; lock contention is not exercised"
    return 0
  fi
  h=$(new_home contention)
  fm_write_meta "$h/state/t2.meta" "window=sess:fm-t2" "kind=ship" "harness=claude" "worktree=$h/wt"
  lock="$h/heavy.lock"
  # shellcheck disable=SC2086 # $wrap is the wrapper and its flag
  job "$h" start t1 -- $wrap "$lock" sleep 30 >/dev/null || fail "holder job did not start"
  r1=$(rec "$h" 1)
  wait_lock_child "$r1" || fail "the holder job never took the lock"
  remember_runner "$r1"
  # shellcheck disable=SC2086
  job "$h" start t2 -- $wrap "$lock" sleep 30 >/dev/null || fail "waiter job did not start"
  r2="$h/state/t2.jobs/1/record"
  for ((i = 0; i < 50; i++)); do
    [ -n "$(field "$r2" command_pgid)" ] && break
    sleep 0.1
  done
  remember_runner "$r2"
  sleep 1.5
  out=$(job "$h" now t2)
  assert_contains "$out" "job 1 waiting " "the queued job reads as waiting"
  assert_contains "$out" "for its lock $lock, held by task t1 job 1 for " "the queued job names the job that holds its lock"
  out=$(job "$h" locks)
  assert_contains "$out" "$lock" "locks names the lock"
  assert_contains "$out" "held by task t1 job 1 for " "locks names the holder"
  assert_contains "$out" ": task t2 job 1: sleep 30" "locks names each waiter and what it will run"
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  out=$(env PATH="$FAKEBIN:$PATH" FM_HOME="$h" FM_STATE_OVERRIDE="$h/state" FM_JOB_LOCK_WAIT_ALERT=1 FM_JOB_LOCK_IDLE_ALERT=1 bash -eu -c '
    . "$1/bin/fm-watch.sh"
    wake() { printf "WOKE %s\n" "$1"; exit 0; }
    detached_job_tick
    echo NO-WAKE
  ' _ "$ROOT") || fail "the watcher's job tick failed: $out"
  assert_contains "$out" "WOKE check: workers are queued behind a shared lock: $lock is held by task t1 job 1 for " "the watcher wakes firstmate with the queue"
  assert_contains "$out" "; waiting: task t2 job 1 " "the queue wake names each waiter with its wait"
  queue="$h/state/.wake-queue"
  assert_grep "an idle placeholder holds a shared lock: $lock is held by task t1 job 1 for " "$queue" "the idle holder is queued as its own wake"
  # shellcheck disable=SC2016 # Literal backticks the wake reason carries.
  assert_grep 'only running `sleep 30`' "$queue" "the idle wake names the placeholder command"
  assert_grep "bin/fm-job.sh stop t1 1" "$queue" "the idle wake says how to stop the placeholder"
  [ "$(awk -F '\t' '$3 == "check"' "$queue" | wc -l | tr -d ' ')" = 2 ] || fail "the queue and the idle holder are one check row each: $(cat "$queue")"
  out=$(FM_JOB_LOCK_WAIT_ALERT=1 FM_JOB_LOCK_IDLE_ALERT=1 job "$h" contention) || fail "a second contention check failed"
  assert_equals "" "$out" "a raised queue is not raised again while it lasts"
  [ "$(wc -l < "$queue" | tr -d ' ')" = 2 ] || fail "a raised queue must not be queued twice"
  out=$(job "$h" contention) || fail "a contention check under the default thresholds failed"
  assert_equals "" "$out" "a wait under the threshold raises nothing"
  [ ! -e "$h/state/.job-lock-alerts" ] || fail "an episode that cleared should be forgotten"
  job "$h" stop t1 1 >/dev/null || fail "holder job did not stop"
  job "$h" stop t2 1 >/dev/null || fail "waiter job did not stop"
  pass "a queue behind a job's lock and an idle placeholder holding it wake firstmate once each, naming holder and waiters"
}

# A queue that outlasts its holder is a new episode: once the lock passes to a
# job that was waiting, the job still queued behind the new holder is raised
# again, naming that holder, though the queue never cleared (6 December: a
# second holder can keep the rest waiting until their lock gives up).
test_contention_raises_a_queue_again_when_its_holder_changes() {
  local h wrap lock r1 r2 r3 out i holder next
  wrap=$(lock_wrapper)
  if [ -z "$wrap" ]; then
    pass "contention: no lockf or flock on this host; a change of holder is not exercised"
    return 0
  fi
  h=$(new_home contention-handover)
  fm_write_meta "$h/state/t2.meta" "window=sess:fm-t2" "kind=ship" "harness=claude" "worktree=$h/wt"
  fm_write_meta "$h/state/t3.meta" "window=sess:fm-t3" "kind=ship" "harness=claude" "worktree=$h/wt"
  lock="$h/heavy.lock"
  # shellcheck disable=SC2086 # $wrap is the wrapper and its flag
  job "$h" start t1 -- $wrap "$lock" sleep 30 >/dev/null || fail "first holder job did not start"
  r1=$(rec "$h" 1)
  wait_lock_child "$r1" || fail "the first holder never took the lock"
  remember_runner "$r1"
  for i in 2 3; do
    # shellcheck disable=SC2086
    job "$h" start "t$i" -- $wrap "$lock" sleep 30 >/dev/null || fail "waiter job t$i did not start"
  done
  r2="$h/state/t2.jobs/1/record"
  r3="$h/state/t3.jobs/1/record"
  for ((i = 0; i < 50; i++)); do
    [ -n "$(field "$r2" command_pgid)" ] && [ -n "$(field "$r3" command_pgid)" ] && break
    sleep 0.1
  done
  remember_runner "$r2"
  remember_runner "$r3"
  sleep 1.5
  out=$(FM_JOB_LOCK_WAIT_ALERT=1 job "$h" contention) || fail "the first contention check failed"
  assert_contains "$out" "$lock is held by task t1 job 1 for " "the queue is raised naming its first holder"
  job "$h" stop t1 1 >/dev/null || fail "first holder job did not stop"
  holder=
  for ((i = 0; i < 50; i++)); do
    if [ -n "$(pgrep -P "$(field "$r2" command_pgid)" 2>/dev/null)" ]; then holder=t2 next=t3; break; fi
    if [ -n "$(pgrep -P "$(field "$r3" command_pgid)" 2>/dev/null)" ]; then holder=t3 next=t2; break; fi
    sleep 0.1
  done
  [ -n "$holder" ] || fail "neither waiter took the lock once its holder stopped"
  sleep 1.5
  out=$(FM_JOB_LOCK_WAIT_ALERT=1 job "$h" contention) || fail "the contention check after the handover failed"
  assert_contains "$out" "workers are queued behind a shared lock: $lock is held by task $holder job 1 for " "the queue is raised again naming the new holder"
  assert_contains "$out" "; waiting: task $next job 1 " "the raised queue names the job still waiting"
  out=$(FM_JOB_LOCK_WAIT_ALERT=1 job "$h" contention) || fail "a repeat contention check failed"
  assert_equals "" "$out" "the new holder's queue is raised once while it lasts"
  job "$h" stop t2 1 >/dev/null || fail "t2 job did not stop"
  job "$h" stop t3 1 >/dev/null || fail "t3 job did not stop"
  pass "a queue that passes to a new holder is raised again, naming that holder"
}

# A lock held and waited on only outside this home's jobs is not this home's to
# coordinate: nothing is listed or raised for it.
test_contention_ignores_locks_outside_this_homes_jobs() {
  local h wrap lock holder waiter out i
  wrap=$(lock_wrapper)
  if [ -z "$wrap" ]; then
    pass "contention: no lockf or flock on this host; foreign locks are not exercised"
    return 0
  fi
  h=$(new_home contention-foreign)
  lock="$h/other.lock"
  job "$h" start t1 -- sleep 30 >/dev/null || fail "unrelated job did not start"
  remember_runner "$(rec "$h" 1)"
  # shellcheck disable=SC2086
  $wrap "$lock" sleep 30 &
  holder=$!
  STARTED_PIDS+=("$holder")
  for ((i = 0; i < 50; i++)); do
    [ -n "$(pgrep -P "$holder" 2>/dev/null)" ] && break
    sleep 0.1
  done
  # shellcheck disable=SC2086
  $wrap "$lock" sleep 30 &
  waiter=$!
  STARTED_PIDS+=("$waiter")
  sleep 1.5
  assert_equals "" "$(job "$h" locks)" "a lock no job of this home touches is not listed"
  out=$(FM_JOB_LOCK_WAIT_ALERT=1 FM_JOB_LOCK_IDLE_ALERT=1 job "$h" contention) || fail "contention failed"
  assert_equals "" "$out" "a lock no job of this home touches raises nothing"
  assert_equals "job 1 running" "$(job "$h" now t1)" "a job that waits on no lock reads as running"
  pkill -P "$holder" 2>/dev/null || true
  pkill -P "$waiter" 2>/dev/null || true
  kill "$holder" "$waiter" 2>/dev/null || true
  wait "$holder" "$waiter" 2>/dev/null || true
  job "$h" stop t1 1 >/dev/null || fail "unrelated job did not stop"
  pass "contention ignores a lock held and waited on only outside this home's jobs"
}

test_unknown_task_refused() {
  local h rc
  h=$(new_home refuse)
  rc=0
  job "$h" start nope -- true >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "a start for an unrecorded task should be refused"
  [ ! -e "$h/state/nope.jobs" ] || fail "a refused start must not create records"
  rc=0
  job "$h" start t1 >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "a start with no command should be refused"
  pass "a start for an unrecorded task or with no command is refused"
}

own_rec() { printf '%s\n' "$1/state/firstmate-jobs/$2/record"; }  # <home> <job>

test_firstmate_job_runs_detached_with_a_named_log() {
  local h out r runner ppid start rc
  h=$(new_home own-start)
  mkdir -p "$h/logs"
  printf 'earlier run\nRELEASE-EXIT: 0\n' > "$h/logs/build.log"
  start=$(wc -c < "$h/logs/build.log" | tr -d ' ')
  out=$(job "$h" start --firstmate --log "$h/logs/build.log" --cwd "$h/wt" -- bash -c 'echo this run; sleep 1; exit 5') \
    || fail "a firstmate start failed: $out"
  r=$(own_rec "$h" 1)
  [ -f "$r" ] || fail "firstmate's job should be recorded under state/firstmate-jobs: $out"
  [ ! -e "$h/state/--firstmate.jobs" ] || fail "firstmate's job must not be recorded as a task's"
  remember_runner "$r"
  runner=$(field "$r" runner_pid)
  assert_contains "$out" "job: 1" "start names the job number"
  assert_contains "$out" "log: $h/logs/build.log" "start names the named log"
  assert_contains "$out" "record: $r" "start names the record a watch can read"
  assert_contains "$out" "runner: $runner" "start prints the runner's pid"
  assert_contains "$out" "started: $(field "$r" started)" "start prints the start time"
  [ -n "$runner" ] || fail "the record should hold the runner's pid"
  ppid=$(ps -o ppid= -p "$runner" | tr -d ' ')
  if [ "$ppid" != 1 ]; then
    case "$(ps -o comm= -p "$ppid" 2>/dev/null)" in
      systemd|*/systemd) ;;
      *) fail "firstmate's job runner should be reparented to init, parent is $ppid" ;;
    esac
  fi
  [ "$(field "$r" owner)" = firstmate ] || fail "the record should name firstmate as its owner: $(cat "$r")"
  [ "$(field "$r" log_start)" = "$start" ] || fail "the record should keep where this job's output starts: $(cat "$r")"
  wait_outcome "$r" || fail "firstmate's job never ended"
  [ "$(field "$r" outcome)" = failed ] && [ "$(field "$r" exit)" = 5 ] || fail "the outcome should be recorded: $(cat "$r")"
  assert_equals $'earlier run\nRELEASE-EXIT: 0\nthis run' "$(cat "$h/logs/build.log")" "the named log is appended to, never truncated"
  out=$(job "$h" status --firstmate)
  assert_contains "$out" $'1\tfailed\texit=5' "status --firstmate lists the job"

  job "$h" start --firstmate --log "$h/logs/build.log" -- bash -c 'echo second run' >/dev/null || fail "second firstmate start failed"
  remember_runner "$(own_rec "$h" 2)"
  rc=0
  out=$(env FM_JOB_FOLLOW_POLL=0.2 PATH="$FAKEBIN:$PATH" FM_HOME="$h" "$JOB" follow --firstmate 2) || rc=$?
  expect_code 0 "$rc" "a follow of firstmate's job exits with its code"
  assert_contains "$out" "second run" "a follow prints this job's output"
  assert_not_contains "$out" "earlier run" "a follow of a named log starts where this job's output starts"
  assert_not_contains "$out" "this run" "a follow does not repeat an earlier job's output"

  rc=0
  job "$h" start --firstmate --log "$h/missing/build.log" -- true >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "a --log in a directory that does not exist is refused"
  pass "firstmate's own job runs detached, appends to its named log, and prints its record"
}

test_detached_guard_tells_a_job_from_a_session_shell() {
  local h r out rc
  h=$(new_home own-guard)
  rc=0
  out=$(env -u FM_JOB_RECORD FM_HOME="$h" "$JOB" detached 2>&1) || rc=$?
  expect_code 1 "$rc" "detached fails outside a job"
  assert_contains "$out" "start --firstmate" "the refusal names how to start the job"
  # shellcheck disable=SC2016 # Expanded by the job's shell.
  job "$h" start --firstmate -- bash -c '"$0" detached && echo guard-passed' "$JOB" >/dev/null || fail "guard job did not start"
  r=$(own_rec "$h" 1)
  remember_runner "$r"
  wait_outcome "$r" || fail "the guard job never ended"
  [ "$(field "$r" outcome)" = passed ] || fail "detached should pass inside a running job: $(cat "$(field "$r" log)")"
  assert_grep "guard-passed" "$(field "$r" log)" "a script inside the job runs past the guard"
  rc=0
  env FM_JOB_RECORD="$r" FM_HOME="$h" "$JOB" detached >/dev/null 2>&1 || rc=$?
  expect_code 1 "$rc" "detached fails for a job that has ended"
  pass "detached passes only inside a running job"
}

test_firstmate_job_end_and_loss_wake_firstmate() {
  local h r out queue
  h=$(new_home own-wake)
  mkdir -p "$h/logs"
  printf 'earlier\nRELEASE-EXIT: 0\n' > "$h/logs/build.log"
  job "$h" start --firstmate --log "$h/logs/build.log" -- bash -c 'echo DESKTOP: staged; echo; exit 0' >/dev/null || fail "start failed"
  r=$(own_rec "$h" 1)
  remember_runner "$r"
  wait_outcome "$r" || fail "the job never ended"
  # A second job whose runner vanished without an outcome: killed with the
  # session that started it, or the machine restarted.
  mkdir -p "$h/state/firstmate-jobs/2"
  : > "$h/state/firstmate-jobs/2/log"
  printf 'owner=firstmate\njob=2\ncommand=bash build.sh\ncwd=%s\nlog=%s\nlog_start=0\ntimeout=14400\nstarted=%s\nrunner_identity=gone\nrunner_pid=999999\n' \
    "$h/wt" "$h/state/firstmate-jobs/2/log" "$(date +%s)" > "$h/state/firstmate-jobs/2/record"
  out=$(job "$h" deliver) || fail "deliver failed"
  assert_contains "$out" "check: firstmate job 1 ended: passed (exit 0)" "deliver prints the ended job's wake reason"
  assert_contains "$out" "log: $h/logs/build.log" "the reason names the log"
  assert_contains "$out" "last output: DESKTOP: staged" "the reason carries this job's last output line"
  assert_not_contains "$out" "RELEASE-EXIT" "the reason never shows an earlier job's line"
  assert_contains "$out" "check: firstmate job 2 ended: lost" "a job whose runner is gone is reported at once"
  assert_contains "$out" "runner is gone without recording a result" "the lost reason says why"
  [ "$(field "$(own_rec "$h" 2)" outcome)" = lost ] || fail "the vanished job should read lost"
  queue="$h/state/.wake-queue"
  assert_grep "firstmate job 1 ended: passed" "$queue" "the ended job is queued as a wake"
  assert_grep "firstmate job 2 ended: lost" "$queue" "the lost job is queued as a wake"
  [ "$(awk -F '\t' '$3 == "check"' "$queue" | wc -l | tr -d ' ')" = 2 ] || fail "each result is one check row: $(cat "$queue")"
  [ -n "$(field "$r" notified)" ] && [ -n "$(field "$(own_rec "$h" 2)" notified)" ] || fail "both results should be marked delivered"
  [ ! -e "$h/state/firstmate.inbox" ] && [ ! -e "$h/state/--firstmate.inbox" ] || fail "firstmate's result must not go to a steering inbox"
  out=$(job "$h" deliver) || fail "second deliver failed"
  assert_equals "" "$out" "a delivered result is not woken again"
  [ "$(wc -l < "$queue" | tr -d ' ')" = 2 ] || fail "a delivered result must not be queued twice"
  pass "firstmate's own job's end, a lost one included, is queued and printed as a wake once"
}

test_watcher_tick_wakes_firstmate_for_its_own_job() {
  local h out
  h=$(new_home own-watcher)
  mkdir -p "$h/state/firstmate-jobs/1"
  printf 'RELEASE-EXIT: 1\n' > "$h/state/firstmate-jobs/1/log"
  printf 'owner=firstmate\njob=1\ncommand=bash build.sh\ncwd=%s\nlog=%s\nstarted=100\nexit=1\nfinished=160\noutcome=failed\n' \
    "$h/wt" "$h/state/firstmate-jobs/1/log" > "$h/state/firstmate-jobs/1/record"
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  out=$(env PATH="$FAKEBIN:$PATH" FM_HOME="$h" FM_STATE_OVERRIDE="$h/state" bash -eu -c '
    . "$1/bin/fm-watch.sh"
    wake() { printf "WOKE %s\n" "$1"; exit 0; }
    detached_job_tick
    echo NO-WAKE
  ' _ "$ROOT") || fail "the watcher's detached-job tick failed: $out"
  assert_contains "$out" "WOKE check: firstmate job 1 ended: failed (exit 1) after 1m00s" "the watcher wakes firstmate with its job's result"
  assert_contains "$out" "last output: RELEASE-EXIT: 1" "the wake carries the last output line"
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  out=$(env PATH="$FAKEBIN:$PATH" FM_HOME="$h" FM_STATE_OVERRIDE="$h/state" bash -eu -c '
    . "$1/bin/fm-watch.sh"
    wake() { printf "WOKE %s\n" "$1"; exit 0; }
    detached_job_tick
    echo NO-WAKE
  ' _ "$ROOT") || fail "the second detached-job tick failed: $out"
  assert_equals "NO-WAKE" "$out" "a delivered result does not wake again"
  pass "the watcher's cycle wakes firstmate when its own job ends"
}

test_firstmate_jobs_are_forgotten_after_keep_and_never_reaped() {
  local h out rc j
  h=$(new_home own-keep)
  mkdir -p "$h/logs"
  for j in 1 2; do
    mkdir -p "$h/state/firstmate-jobs/$j"
    printf 'owner=firstmate\njob=%s\ncommand=true\ncwd=%s\nlog=%s\nstarted=100\nexit=0\nfinished=160\noutcome=passed\n' \
      "$j" "$h/wt" "$h/logs/build.log" > "$h/state/firstmate-jobs/$j/record"
  done
  : > "$h/logs/build.log"
  printf 'notified=%s\n' "$(($(date +%s) - 120))" >> "$(own_rec "$h" 1)"
  printf 'notified=%s\n' "$(date +%s)" >> "$(own_rec "$h" 2)"
  out=$(FM_JOB_KEEP=60 job "$h" deliver) || fail "deliver failed"
  assert_equals "" "$out" "forgetting a job wakes nobody"
  [ ! -e "$h/state/firstmate-jobs/1" ] || fail "a job delivered past FM_JOB_KEEP should be forgotten"
  [ -e "$h/state/firstmate-jobs/2" ] || fail "a job delivered within FM_JOB_KEEP should be kept"
  [ -e "$h/logs/build.log" ] || fail "a named --log file is never removed"
  out=$(job "$h" start --firstmate -- true) || fail "start after forgetting failed"
  remember_runner "$(own_rec "$h" 3)"
  assert_contains "$out" "job: 3" "job numbers count up from the highest recorded job"
  rc=0
  job "$h" reap --firstmate >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "firstmate's jobs are never reaped"
  [ -e "$h/state/firstmate-jobs/2" ] || fail "a refused reap must leave firstmate's jobs alone"
  pass "a delivered job of firstmate's is forgotten after FM_JOB_KEEP, and firstmate's jobs are never reaped"
}

test_job_runs_without_the_t3_claude_cli_marker() {
  local h out r
  h=$(new_home marker)
  # shellcheck disable=SC2016 # The job's own shell expands these.
  out=$(T3CODE_CLAUDE_CLI=cli-uuid FM_JOB_TEST_KEPT=kept job "$h" start t1 --cwd "$h/wt" -- \
    bash -c 'printf "marker=%s\nkept=%s\n" "${T3CODE_CLAUDE_CLI-unset}" "${FM_JOB_TEST_KEPT-unset}"') \
    || fail "start failed: $out"
  r=$(rec "$h" 1)
  remember_runner "$r"
  wait_outcome "$r" || fail "the job never recorded an outcome"
  [ "$(field "$r" outcome)" = passed ] || fail "the job should pass: $(cat "$r")"
  assert_equals $'marker=unset\nkept=kept' "$(cat "$h/state/t1.jobs/1/log")" \
    "the job runs without T3's Claude CLI marker and keeps the rest of the caller's environment"
  pass "a job started with T3's Claude CLI marker set runs without it and keeps the rest of its environment"
}

trap 'cleanup_jobs; fm_test_cleanup' EXIT
test_start_runs_detached_and_records_the_result
test_timeout_stop_and_leftovers
test_timer_ends_with_its_runner
test_deliver_stops_a_command_its_runner_left
test_live_deliver_and_lost
test_watcher_tick_delivers
test_reap_stops_and_removes
test_follow_streams_survives_a_cut_and_reattaches
test_follow_from_end_reattaches_at_the_last_lines
test_deliver_waits_for_a_follower_to_take_the_result
test_follow_ends_at_its_bound_and_leaves_the_result_for_deliver
test_now_tells_a_job_waiting_for_its_lock_from_a_running_one
test_contention_wakes_firstmate_once_per_queue_and_idle_holder
test_contention_raises_a_queue_again_when_its_holder_changes
test_contention_ignores_locks_outside_this_homes_jobs
test_unknown_task_refused
test_firstmate_job_runs_detached_with_a_named_log
test_detached_guard_tells_a_job_from_a_session_shell
test_firstmate_job_end_and_loss_wake_firstmate
test_watcher_tick_wakes_firstmate_for_its_own_job
test_firstmate_jobs_are_forgotten_after_keep_and_never_reaped
test_job_runs_without_the_t3_claude_cli_marker
