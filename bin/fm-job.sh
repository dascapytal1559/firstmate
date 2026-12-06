#!/usr/bin/env bash
# fm-job.sh - run a worker's long command as a detached job, outside the
# process tree of the agent and the app that hosts it, and hand its result back
# through the task's durable steering inbox.
#
# Usage:
#   fm-job.sh start <task-id> [--timeout <secs>] [--cwd <dir>] -- <command> [args...]
#   fm-job.sh status <task-id> [<job>]
#   fm-job.sh stop <task-id> <job>
#   fm-job.sh follow <task-id> <job> [--from-end]
#   fm-job.sh deliver
#   fm-job.sh live
#   fm-job.sh now <task-id>
#   fm-job.sh reap <task-id>
#
# start    Run <command> (an argv, executed directly with no shell; pass
#          `bash -c '...'` for shell syntax) in <dir> (default: the current
#          directory) as job <n> of <task-id>, a task recorded in this home.
#          The command keeps the caller's environment, reads /dev/null, and
#          writes stdout and stderr to the job's log. It is started through a
#          double fork and setsid, so its runner is reparented to init in its
#          own session: restarting the app that hosts the worker (T3 Code
#          stops every process it started) or closing the worker's pane does
#          not stop it. The job is stopped after --timeout seconds (default
#          FM_JOB_TIMEOUT, 7200). Prints the job number and log path; the
#          worker then runs `follow`, which watches it for a bounded time.
#          The timeout timer checks every FM_JOB_TIMER_POLL seconds (default
#          5) that its runner still exists and exits when it does not.
# status   Print one line per job of <task-id> (or just <job>): its number,
#          outcome (running until it ends), exit code, start time, log path,
#          and command.
# stop     Stop a running job: TERM to its process group, then KILL after
#          FM_JOB_KILL_GRACE seconds (default 10). Its outcome reads stopped,
#          and its result is still delivered.
# follow   Print job <n>'s log from its start, then each new line (checked
#          every FM_JOB_FOLLOW_POLL seconds, default 1) until the job ends;
#          then print its outcome, exit code, run time, and log path, mark its
#          result delivered, and exit with the job's exit code (1 when it has
#          none). It only reads: killing it leaves the job running, and it can
#          be started again on the same job at any time, including after the
#          job ended (it prints the whole log and the result at once).
#          A follow never outlives FM_JOB_FOLLOW_MAX seconds (default 540,
#          under the ten-minute limit of a worker's command tool): if the job
#          is still running by then it prints that the job is still running and
#          that the worker should declare the wait and end its turn, and exits
#          75 (EX_TEMPFAIL; a job may exit 75 too, but then the output reads
#          "ended" instead of "still running"). It does not mark the result
#          delivered, so `deliver` sends the result when the job ends. The bound sits in the follow, not only in
#          the worker's instructions, so a watching worker's turn, which T3
#          counts as running, never holds a restart or install longer than
#          that. A job whose follower was cut keeps its result for `deliver`. A
#          re-attach passes --from-end, which starts at the log's last
#          FM_JOB_TAIL_LINES lines (default 20) instead of its start, so
#          following the same job again does not repeat the output already
#          shown.
# deliver  Firstmate's watcher runs this on every cycle while any job record
#          exists. Each ended job whose result has not been delivered is sent
#          to its task with bin/fm-send.sh (a durable steering-inbox record
#          that survives an app restart, plus a doorbell that starts the
#          worker's next turn): its outcome, exit code, run time, log path, and
#          the log's last lines. A job whose runner is gone without recording
#          an outcome (the machine restarted, or it was killed) is recorded as
#          lost and delivered the same way, after stopping any command it left
#          running, so the lost result never leaves a second copy running. A
#          result is sent only once its job has been ended for
#          FM_JOB_DELIVER_GRACE seconds (default 5, a few follow polls), so a
#          follower watching the job marks it delivered first and the worker is
#          not also sent a result it already saw. A failed send is retried on
#          the next cycle. Silent; exits 0 unless the state directory is
#          unusable.
# live     Print "<task-id><TAB><runner-pid>" for every job still running whose
#          runner is the process that recorded itself (pid plus start
#          identity). bin/fm-fleet-idle.sh reads it to leave a running job out
#          of its "is this worker mid-turn" verdict, and bin/fm-teardown.sh to
#          defer a plain cleanup while a job of the task runs.
# now      Print one line per running job of <task-id>: "job <n> running", or
#          "job <n> waiting for its lock" while a lock wrapper in its
#          command's process group (lockf or flock) has not started the
#          command it guards yet, which shows as the wrapper having no child.
#          bin/fm-crew-state.sh prints it beside a worker's paused line, whose
#          words ("queued on the lock") go stale once the job gets the lock.
#          Read-only; prints nothing when no job of the task runs.
# reap     Teardown's step (bin/fm-teardown.sh owns when it runs): stop every
#          running job of <task-id>, then remove its job records. Exits 1,
#          keeping the records, when a job's process group survives KILL.
#
# Records live in this home's state/<task-id>.jobs/<n>/: `record` holds
# key=value lines read last-value-wins (task, job, command, cwd, log,
# timeout, started, runner_pid, runner_identity, command_start, command_pgid,
# exit, finished, outcome, notified), `argv` holds the NUL-separated command,
# and `log` its output. Lines are only ever appended. `outcome=` (passed,
# failed, timed-out, stopped, or lost) is written last and is what marks a job
# ended; `notified=` marks its result delivered. The runner, a start that gives
# up on it, stop, and deliver each claim an unstarted job by creating its
# `claimed` directory, so a runner that starts late never runs a job already
# given up.
#
# Process shape: the runner (`fm-job.sh _run <dir>`, never called directly)
# leads its own session, and starts the command in a process group of its own
# so a timeout or stop can signal the whole command tree without touching the
# runner, which then records the outcome. When the command's leader exits, any
# process it left behind in its group is stopped the same way, so an ended job
# leaves nothing running. Before signalling, stop and reap check that the
# recorded runner is still the same process; a runner that is gone is never
# signalled on its recorded pid. A command whose runner is gone is stopped by
# stop, reap, and deliver only while its leader still has the start time
# recorded as command_start.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
SELF="$SCRIPT_DIR/fm-job.sh"

JOB_TIMEOUT=${FM_JOB_TIMEOUT:-7200}
KILL_GRACE=${FM_JOB_KILL_GRACE:-10}
TIMER_POLL=${FM_JOB_TIMER_POLL:-5}
TAIL_LINES=${FM_JOB_TAIL_LINES:-20}
FOLLOW_POLL=${FM_JOB_FOLLOW_POLL:-1}
FOLLOW_MAX=${FM_JOB_FOLLOW_MAX:-540}
FOLLOW_BOUND_EXIT=75
DELIVER_GRACE=${FM_JOB_DELIVER_GRACE:-5}

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"

die() { printf 'fm-job: %s\n' "$1" >&2; exit "${2:-1}"; }
usage() { sed -n '2,/^[^#]/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; }

positive_int() { case "${1-}" in ''|*[!0-9]*|0) return 1 ;; esac; }

job_get() {  # <record> <key>: the last value of key=, or empty
  local line value=''
  [ -f "$1" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "$2="*) value=${line#*=} ;; esac
  done < "$1"
  printf '%s' "$value"
}

job_put() { printf '%s=%s\n' "$2" "$3" >> "$1"; }  # <record> <key> <value>

now() { local t; fm_epoch_seconds_to t; printf '%s' "$t"; }

valid_task() {  # <task-id>: a path-safe id with a task record in this home
  fm_task_id_path_safe "${1-}" || die "invalid task id: ${1-}" 2
  [ -f "$STATE/$1.meta" ] || die "no task $1 is recorded in this home ($STATE)" 2
}

job_dir() {  # <task-id> <job>
  case "${2-}" in ''|*[!0-9]*) die "invalid job number: ${2-}" 2 ;; esac
  [ -f "$STATE/$1.jobs/$2/record" ] || die "task $1 has no job $2" 2
  printf '%s' "$STATE/$1.jobs/$2"
}

# runner_live <record>: 0 when the recorded runner is alive and is still the
# process that recorded itself, 1 when it is gone, 2 when its pid is alive but
# its identity cannot be read now.
runner_live() {
  local pid identity current
  pid=$(job_get "$1" runner_pid)
  identity=$(job_get "$1" runner_identity)
  [ -n "$pid" ] && [ -n "$identity" ] && fm_pid_alive "$pid" || return 1
  current=$(fm_pid_identity "$pid" 2>/dev/null) || return 2
  [ "$current" = "$identity" ]
}

# command_live <record>: the command's group leader is alive and is still the
# process the runner started.
command_live() {
  local pgid start
  pgid=$(job_get "$1" command_pgid)
  start=$(job_get "$1" command_start)
  [ -n "$pgid" ] && [ -n "$start" ] && fm_pid_alive "$pgid" || return 1
  [ "$(fm_pid_start_time "$pgid" 2>/dev/null)" = "$start" ]
}

group_alive() { [ -n "${1-}" ] && kill -0 -- "-$1" 2>/dev/null; }

# stop_group <pgid> <grace>: TERM the group, KILL whatever is left after the
# grace. Returns 1 when the group still exists afterwards.
stop_group() {
  local pgid=$1 grace=$2 i
  group_alive "$pgid" || return 0
  kill -TERM -- "-$pgid" 2>/dev/null || true
  for ((i = 0; i < grace * 10; i++)); do
    group_alive "$pgid" || return 0
    sleep 0.1
  done
  kill -KILL -- "-$pgid" 2>/dev/null || true
  for ((i = 0; i < 50; i++)); do
    group_alive "$pgid" || return 0
    sleep 0.1
  done
  return 1
}

cmd_start() {
  local id=${1-} timeout=$JOB_TIMEOUT cwd jobs n dir display i launched=1
  [ "$#" -gt 0 ] && shift
  valid_task "$id"
  cwd=$(pwd -P)
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --timeout) [ "$#" -ge 2 ] || die "--timeout needs seconds" 2; timeout=$2; shift 2 ;;
      --cwd) [ "$#" -ge 2 ] || die "--cwd needs a directory" 2; cwd=$2; shift 2 ;;
      --) shift; break ;;
      *) die "unknown option before --: $1" 2 ;;
    esac
  done
  [ "$#" -gt 0 ] || die "no command given after --" 2
  positive_int "$timeout" || die "--timeout must be a positive number of seconds: $timeout" 2
  cwd=$(cd "$cwd" 2>/dev/null && pwd -P) || die "working directory is unavailable: $cwd" 2
  jobs="$STATE/$id.jobs"
  mkdir -p "$jobs" || die "cannot create $jobs"
  n=1
  until mkdir "$jobs/$n" 2>/dev/null; do
    n=$((n + 1))
    [ "$n" -le 100000 ] || die "cannot claim a job number under $jobs"
  done
  dir="$jobs/$n"
  printf '%s\0' "$@" > "$dir/argv" || die "cannot write $dir/argv"
  display=$(printf '%q ' "$@")
  display=${display% }
  : > "$dir/log" || die "cannot create $dir/log"
  {
    printf 'task=%s\njob=%s\ncommand=%s\ncwd=%s\nlog=%s\ntimeout=%s\nstarted=%s\n' \
      "$id" "$n" "$display" "$cwd" "$dir/log" "$timeout" "$(now)"
  } > "$dir/record" || die "cannot write $dir/record"
  # Double fork with setsid: the middle child leads a new session and exits,
  # so the runner is reparented to init with no controlling terminal and no
  # tie to the caller's process tree, process group, or session. Every
  # descriptor above stderr is closed so the caller's pipes see EOF at once.
  # shellcheck disable=SC2016 # Perl code, not shell.
  perl -MPOSIX -e '
    defined(my $p = fork) or die "fork: $!\n";
    if ($p) { waitpid($p, 0); exit($? >> 8); }
    POSIX::setsid() or POSIX::_exit(1);
    defined(my $q = fork) or POSIX::_exit(1);
    POSIX::_exit(0) if $q;
    open(STDIN, "<", "/dev/null"); open(STDOUT, ">", "/dev/null"); open(STDERR, ">&", \*STDOUT);
    POSIX::close($_) for 3 .. 255;
    exec { $ARGV[0] } @ARGV or POSIX::_exit(127);
  ' "$BASH" "$SELF" _run "$dir" || launched=0
  for ((i = 0; ; i++)); do
    [ -z "$(job_get "$dir/record" runner_pid)" ] || break
    if [ "$launched" = 0 ] || [ "$i" -ge 100 ]; then
      if mkdir "$dir/claimed" 2>/dev/null; then
        job_put "$dir/record" outcome lost
        job_put "$dir/record" notified "$(now)"
        [ "$launched" = 1 ] || die "could not start the detached runner for job $n; nothing is running"
        die "job $n's runner did not start within 10 seconds; nothing is running"
      fi
      [ "$i" -lt 300 ] || die "job $n's runner claimed it but has not recorded itself; check fm-job.sh status $id $n"
    fi
    sleep 0.1
  done
  printf 'job: %s\nlog: %s\nruns: %s\nin: %s\ntimeout: %ss\n' "$n" "$dir/log" "$display" "$cwd" "$timeout"
}

cmd_run() {
  local dir=${1-} rec cwd log timeout cpid tpid rc outcome a
  local -a argv=()
  rec="$dir/record"
  [ -f "$rec" ] || exit 2
  mkdir "$dir/claimed" 2>/dev/null || exit 0
  job_put "$rec" runner_identity "$(fm_pid_identity "$$" 2>/dev/null)"
  job_put "$rec" runner_pid "$$"
  cwd=$(job_get "$rec" cwd)
  log=$(job_get "$rec" log)
  timeout=$(job_get "$rec" timeout)
  while IFS= read -r -d '' a; do argv+=("$a"); done < "$dir/argv"
  if [ "${#argv[@]}" -eq 0 ] || ! cd "$cwd" 2>/dev/null; then
    printf 'fm-job: cannot start: missing command or working directory %s\n' "$cwd" >> "$log"
    job_put "$rec" exit 126
    job_put "$rec" finished "$(now)"
    job_put "$rec" outcome failed
    exit 0
  fi
  # Job control gives the command and the timer each a process group of their
  # own, so either can be signalled as a whole without signalling this runner.
  set -m
  "${argv[@]}" < /dev/null >> "$log" 2>&1 &
  cpid=$!
  job_put "$rec" command_start "$(fm_pid_start_time "$cpid" 2>/dev/null)"
  job_put "$rec" command_pgid "$cpid"
  # The timer wakes every few seconds to confirm its runner still exists: a
  # runner killed outright must not leave a timer that later signals a process
  # group number the system may have given to an unrelated process.
  (
    deadline=$(($(now) + timeout))
    while :; do
      left=$((deadline - $(now)))
      [ "$left" -gt 0 ] || break
      sleep "$((left < TIMER_POLL ? left : TIMER_POLL))"
      runner_live "$rec" || [ "$?" = 2 ] || exit 0
    done
    : > "$dir/timed-out"
    kill -TERM -- "-$cpid" 2>/dev/null
    sleep "$KILL_GRACE"
    kill -KILL -- "-$cpid" 2>/dev/null
  ) < /dev/null > /dev/null 2>&1 &
  tpid=$!
  wait "$cpid"
  rc=$?
  kill -TERM -- "-$tpid" 2>/dev/null
  # The leader is reaped; whatever it left in its group still holds the pgid,
  # which the system never reuses while the group exists.
  stop_group "$cpid" "$KILL_GRACE" || true
  if [ -e "$dir/timed-out" ]; then
    outcome='timed-out'
  elif [ -e "$dir/stopped" ]; then
    outcome=stopped
  elif [ "$rc" -eq 0 ]; then
    outcome=passed
  else
    outcome=failed
  fi
  job_put "$rec" exit "$rc"
  job_put "$rec" finished "$(now)"
  job_put "$rec" outcome "$outcome"
}

# stop_job <dir>: stop a running job and wait for its runner to record the
# outcome; a job whose runner is gone is stopped and recorded here. Returns 1
# when its command group survives.
stop_job() {
  local dir=$1 rec pgid i rl=0
  rec="$dir/record"
  [ -z "$(job_get "$rec" outcome)" ] || return 0
  runner_live "$rec" || rl=$?
  if [ "$rl" = 1 ]; then
    if command_live "$rec"; then
      stop_group "$(job_get "$rec" command_pgid)" "$KILL_GRACE" || return 1
    elif [ -n "$(job_get "$rec" runner_pid)" ] || ! mkdir "$dir/claimed" 2>/dev/null; then
      return 0
    fi
    job_put "$rec" finished "$(now)"
    job_put "$rec" outcome stopped
    return 0
  fi
  for ((i = 0; i < 50; i++)); do
    pgid=$(job_get "$rec" command_pgid)
    [ -z "$pgid" ] || break
    sleep 0.1
  done
  : > "$dir/stopped"
  stop_group "$pgid" "$KILL_GRACE" || return 1
  for ((i = 0; i < 100; i++)); do
    [ -z "$(job_get "$rec" outcome)" ] || return 0
    sleep 0.1
  done
  return 0
}

status_line() {  # <dir>
  local rec="$1/record" outcome
  outcome=$(job_get "$rec" outcome)
  [ -n "$outcome" ] || outcome=running
  printf '%s\t%s\texit=%s\tstarted=%s\tlog=%s\t%s\n' "$(job_get "$rec" job)" "$outcome" \
    "$(job_get "$rec" exit)" "$(job_get "$rec" started)" "$(job_get "$rec" log)" "$(job_get "$rec" command)"
}

cmd_status() {
  local id=${1-} dir
  valid_task "$id"
  if [ -n "${2-}" ]; then
    status_line "$(job_dir "$id" "$2")"
    return 0
  fi
  for dir in "$STATE/$id.jobs"/*/; do
    [ -f "$dir/record" ] || continue
    status_line "${dir%/}"
  done
}

cmd_stop() {
  local id=${1-} dir
  valid_task "$id"
  dir=$(job_dir "$id" "${2-}")
  stop_job "$dir" || die "job $2's process group survived KILL"
  status_line "$dir"
}

cmd_follow() {
  local id=${1-} dir rec log off=0 size code outcome started finished secs began
  valid_task "$id"
  dir=$(job_dir "$id" "${2-}")
  case "$#:${3-}" in 2:|3:--from-end) ;; *) usage >&2; exit 2 ;; esac
  positive_int "$FOLLOW_MAX" || die "FM_JOB_FOLLOW_MAX must be a positive number of seconds, got: $FOLLOW_MAX" 2
  began=$(now)
  rec="$dir/record"
  log=$(job_get "$rec" log)
  if [ "$#" = 3 ]; then
    size=$(wc -c < "$log" 2>/dev/null | tr -d ' ')
    off=$(( ${size:-0} - $(head -c "${size:-0}" "$log" 2>/dev/null | tail -n "$TAIL_LINES" | wc -c) ))
    [ "$off" -eq 0 ] || printf 'fm-job: from the last %s lines of the log; earlier output is in %s\n' "$TAIL_LINES" "$log"
  fi
  while :; do
    # Read the outcome before the log, so the last pass prints every line the
    # command wrote before it ended.
    outcome=$(job_get "$rec" outcome)
    size=$(wc -c < "$log" 2>/dev/null | tr -d ' ')
    if [ "${size:-0}" -gt "$off" ]; then
      tail -c "+$((off + 1))" "$log" 2>/dev/null | head -c "$((size - off))"
      off=$size
    fi
    [ -z "$outcome" ] || break
    if [ "$(($(now) - began))" -ge "$FOLLOW_MAX" ]; then
      printf '\nfm-job: job %s is still running after %ss of following; this follow ends here and the job keeps running.\n' "$(job_get "$rec" job)" "$FOLLOW_MAX"
      printf 'Declare the wait and end your turn: its result arrives as an instruction when it ends. log: %s\n' "$log"
      return "$FOLLOW_BOUND_EXIT"
    fi
    sleep "$FOLLOW_POLL"
  done
  code=$(job_get "$rec" exit)
  started=$(job_get "$rec" started)
  finished=$(job_get "$rec" finished)
  secs=''
  case "$started$finished" in ''|*[!0-9]*) ;; *) secs=$((finished - started)) ;; esac
  printf '\nfm-job: job %s ended: %s' "$(job_get "$rec" job)" "$outcome"
  [ -z "$code" ] || printf ' (exit %s)' "$code"
  [ -z "$secs" ] || printf ' after %sm%02ds' "$((secs / 60))" "$((secs % 60))"
  printf '\nlog: %s\n' "$log"
  # The follower has shown the result, so an inbox message would only repeat it.
  [ -n "$(job_get "$rec" notified)" ] || job_put "$rec" notified "$(now)"
  case "$code" in ''|*[!0-9]*) return 1 ;; esac
  return "$code"
}

cmd_live() {
  local rec id
  for rec in "$STATE"/*.jobs/*/record; do
    [ -f "$rec" ] || continue
    [ -z "$(job_get "$rec" outcome)" ] || continue
    runner_live "$rec" || [ "$?" = 2 ] || continue
    id=${rec%/*/record}
    id=${id##*/}
    printf '%s\t%s\n' "${id%.jobs}" "$(job_get "$rec" runner_pid)"
  done
}

# lock_waiting <pgid>: a lockf or flock in the process group that has not
# started the command it guards (it forks that command once it holds the lock).
lock_waiting() {
  local pid name
  for pid in $(pgrep -g "$1" 2>/dev/null); do
    name=$(ps -o comm= -p "$pid" 2>/dev/null) || continue
    case "${name##*/}" in
      lockf|flock) pgrep -P "$pid" >/dev/null 2>&1 || return 0 ;;
    esac
  done
  return 1
}

cmd_now() {
  local id=${1-} rec state
  valid_task "$id"
  for rec in "$STATE/$id.jobs"/*/record; do
    [ -f "$rec" ] || continue
    [ -z "$(job_get "$rec" outcome)" ] || continue
    runner_live "$rec" || [ "$?" = 2 ] || continue
    state=running
    if command_live "$rec" && lock_waiting "$(job_get "$rec" command_pgid)"; then
      state='waiting for its lock'
    fi
    printf 'job %s %s\n' "$(job_get "$rec" job)" "$state"
  done
}

result_message() {  # <record>
  local rec=$1 outcome code started finished secs log tail_text
  outcome=$(job_get "$rec" outcome)
  code=$(job_get "$rec" exit)
  started=$(job_get "$rec" started)
  finished=$(job_get "$rec" finished)
  log=$(job_get "$rec" log)
  secs=''
  case "$started$finished" in ''|*[!0-9]*) ;; *) secs=$((finished - started)) ;; esac
  printf 'Your detached job %s ended: %s' "$(job_get "$rec" job)" "$outcome"
  [ -z "$code" ] || printf ' (exit %s)' "$code"
  [ -z "$secs" ] || printf ' after %sm%02ds' "$((secs / 60))" "$((secs % 60))"
  printf '.\nCommand: %s\nLog: %s\n' "$(job_get "$rec" command)" "$log"
  [ "$outcome" != lost ] || printf 'Its runner is gone without recording a result (the machine restarted or it was killed); rerun it if you still need it.\n'
  tail_text=$(tail -n "$TAIL_LINES" "$log" 2>/dev/null | sed $'s/\x1b\\[[0-9;?]*[A-Za-z]//g' | LC_ALL=C tr -d '\000-\010\013-\037\177' | cut -c1-300)
  [ -z "$tail_text" ] || printf 'Last lines of the log:\n%s\n' "$tail_text"
  printf 'No follow of this job saw it end, so this is its result: carry on with your task (resolve any paused wait you declared for it).'
}

cmd_deliver() {
  local rec dir id started rl finished
  [ -d "$STATE" ] || return 2
  for rec in "$STATE"/*.jobs/*/record; do
    [ -f "$rec" ] || continue
    [ -z "$(job_get "$rec" notified)" ] || continue
    dir=${rec%/record}
    id=${dir%/*}
    id=${id##*/}
    id=${id%.jobs}
    [ -f "$STATE/$id.meta" ] || continue
    if [ -z "$(job_get "$rec" outcome)" ]; then
      rl=0
      runner_live "$rec" || rl=$?
      [ "$rl" = 1 ] || continue
      if [ -z "$(job_get "$rec" runner_pid)" ]; then
        # A runner that has not recorded itself yet may still be starting.
        started=$(job_get "$rec" started)
        [ -z "$started" ] || [ "$(($(now) - started))" -ge 30 ] || continue
        mkdir "$dir/claimed" 2>/dev/null || true
      fi
      if command_live "$rec"; then
        stop_group "$(job_get "$rec" command_pgid)" "$KILL_GRACE" || continue
      fi
      # Re-read: the runner may have recorded its outcome and exited since.
      if [ -z "$(job_get "$rec" outcome)" ]; then
        job_put "$rec" finished "$(now)"
        job_put "$rec" outcome lost
      fi
    fi
    finished=$(job_get "$rec" finished)
    case "$finished" in
      ''|*[!0-9]*) ;;
      *) [ "$(($(now) - finished))" -ge "$DELIVER_GRACE" ] || continue ;;
    esac
    if FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-send.sh" "$id" "$(result_message "$rec")" >/dev/null 2>&1; then
      job_put "$rec" notified "$(now)"
    fi
  done
  return 0
}

cmd_reap() {
  local id=${1-} dir failed=''
  fm_task_id_path_safe "$id" || die "invalid task id: $id" 2
  [ -d "$STATE/$id.jobs" ] || return 0
  for dir in "$STATE/$id.jobs"/*/; do
    [ -f "$dir/record" ] || continue
    dir=${dir%/}
    if ! stop_job "$dir"; then
      failed="$failed ${dir##*/}"
      continue
    fi
  done
  [ -z "$failed" ] || die "task $id's job(s)$failed kept running after KILL; job records kept in $STATE/$id.jobs"
  rm -rf -- "$STATE/$id.jobs"
}

case "${1-}" in
  start) shift; cmd_start "$@" ;;
  status) shift; cmd_status "$@" ;;
  stop) shift; cmd_stop "$@" ;;
  follow) shift; cmd_follow "$@" ;;
  deliver) shift; cmd_deliver ;;
  live) shift; cmd_live ;;
  now) shift; cmd_now "$@" ;;
  reap) shift; cmd_reap "$@" ;;
  _run) shift; cmd_run "$@" ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 2 ;;
esac
