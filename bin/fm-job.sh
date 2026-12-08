#!/usr/bin/env bash
# fm-job.sh - run a long command as a detached job, outside the process tree of
# the agent and the app that hosts it, and hand its result back: a worker's job
# through the task's durable steering inbox, firstmate's own job as a wake.
#
# Usage:
#   fm-job.sh start <owner> [--timeout <secs>] [--cwd <dir>] [--log <file>] -- <command> [args...]
#   fm-job.sh status <owner> [<job>]
#   fm-job.sh stop <owner> <job>
#   fm-job.sh follow <owner> <job> [--from-end]
#   fm-job.sh now <owner>
#   fm-job.sh locks
#   fm-job.sh contention
#   fm-job.sh detached
#   fm-job.sh deliver
#   fm-job.sh live
#   fm-job.sh reap <task-id>
#
# <owner> is a task id recorded in this home (a worker's job), or --firstmate
# for a job firstmate itself starts: a build, a release, an install, or any
# command that must outlive firstmate's own session. That is the one way
# firstmate starts such a command; a job started from firstmate's own shell
# dies with its session (a new T3 session or a T3 restart stops every process
# the session started), and a log line nobody is left to write never arrives.
# Firstmate's jobs live in state/firstmate-jobs/, outside every task's
# namespace, so no task's teardown reaps them.
#
# start    Run <command> (an argv, executed directly with no shell; pass
#          `bash -c '...'` for shell syntax) in <dir> (default: the current
#          directory) as job <n> of <owner>. Job numbers count up from the
#          owner's highest recorded job.
#          The command keeps the caller's environment, except T3 Code's
#          T3CODE_CLAUDE_CLI: T3 kills every process carrying the marker of a
#          Claude CLI when that CLI exits, which would stop a job a Claude
#          worker started when its session ends. It reads /dev/null and
#          writes stdout and stderr to the job's log: its own log file, or the
#          named <file> given by --log, which is appended to (created if
#          missing, in a directory that must exist). It is started through a
#          double fork and setsid, so its runner is reparented to init in its
#          own session: restarting the app that hosts the caller (T3 Code
#          stops every process it started), starting a new session, or closing
#          the caller's pane does not stop it. The job is stopped after
#          --timeout seconds (default FM_JOB_TIMEOUT, 7200). Prints the job's
#          record: its number, log, record file, runner pid, start time,
#          command, directory, and timeout. A worker then runs `follow`, which
#          watches it for a bounded time; firstmate does not follow its own
#          job, whose end arrives as a wake (deliver below).
#          The timeout timer checks every FM_JOB_TIMER_POLL seconds (default
#          5) that its runner still exists and exits when it does not.
# status   Print one line per job of <owner> (or just <job>): its number,
#          outcome (running until it ends), exit code, start time, log path,
#          and command.
# stop     Stop a running job: TERM to its process group, then KILL after
#          FM_JOB_KILL_GRACE seconds (default 10). Its outcome reads stopped,
#          and its result is still delivered.
# follow   Print job <n>'s output from its start, then each new line (checked
#          every FM_JOB_FOLLOW_POLL seconds, default 1) until the job ends;
#          then print its outcome, exit code, run time, and log path, mark its
#          result delivered, and exit with the job's exit code (1 when it has
#          none). It only reads: killing it leaves the job running, and it can
#          be started again on the same job at any time, including after the
#          job ended (it prints the whole output and the result at once).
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
#          re-attach passes --from-end, which starts at the output's last
#          FM_JOB_TAIL_LINES lines (default 20) instead of its start, so
#          following the same job again does not repeat the output already
#          shown.
# now      Print one line per running job of <owner>: "job <n> running", or,
#          while a lock wrapper (lockf or flock) under its command has not
#          started the command it guards yet, "job <n> waiting <time> for its
#          lock <file>, held by <holder>" naming who holds that lock and for
#          how long (see locks). bin/fm-crew-state.sh prints it beside a
#          worker's paused line, whose words ("queued on the lock") go stale
#          once the job gets the lock. Read-only; prints nothing when no job of
#          the owner runs.
# locks    Print every lock a running job of this home (a worker's or
#          firstmate's) waits on or holds: who holds it and for how long, and
#          each waiter with how long it has waited, whether or not the waiter
#          is a job. A holder whose guarded command runs only sleeps or cats
#          (under at most shells), the youngest started FM_JOB_LOCK_IDLE_ALERT
#          seconds ago or more (default 300), is marked an idle placeholder. A
#          process-table read cannot see what a shell ran between its sleeps,
#          so a loop of short sleeps reads as busy rather than risk marking a
#          test script that pauses between steps; a queue behind it is still
#          raised. One process-table read serves now, locks, and contention,
#          so the three never disagree on who waits; lock_scan below owns how
#          a wrapper, its lock file, and its owner are read. Read-only.
# contention
#          Firstmate's watcher runs this on every cycle while any job record
#          exists. It raises a lock that blocks this home's work as a durable
#          `check` wake, printed on stdout for the watcher to wake with: a job
#          of this home that has waited FM_JOB_LOCK_WAIT_ALERT seconds (default
#          900) for a lock, naming the holder, every waiter, and how long each
#          has waited; and an idle placeholder (see locks) holding a lock, when
#          the holder is a job of this home or a job of this home waits behind
#          it. Each reason says what firstmate can do. Each is raised once
#          while it lasts (remembered in state/.job-lock-alerts) and again only
#          after it clears and recurs; a queue counts as a new one whenever its
#          lock passes to another holder, so a queue that outlasts one holder
#          is raised again for the next. A lock held or waited on only outside
#          this home's jobs is never raised.
# detached Exit 0 when the calling process runs inside a job this script
#          started and is still running: the runner gives its command
#          FM_JOB_RECORD, the absolute path of the job's record. Otherwise
#          print why and how to start it, and exit 1. A build, release, or
#          install script firstmate starts for itself calls it first
#          (`"<home>/bin/fm-job.sh" detached || exit 2`), so the script refuses
#          to run from firstmate's own shell, where it would die with the
#          session.
# deliver  Firstmate's watcher runs this on every cycle while any job record
#          exists. Each ended job whose result has not been delivered is
#          delivered once: a worker's job to its task with bin/fm-send.sh (a
#          durable steering-inbox record that survives an app restart, plus a
#          doorbell that starts the worker's next turn) carrying its outcome,
#          exit code, run time, log path, and the last lines of its output;
#          firstmate's own job as a durable `check` wake row whose reason names
#          the job, its outcome, its command, its log, and its last output
#          line, printed on stdout so the watcher wakes firstmate with it. A
#          job whose runner is gone without recording an outcome (the machine
#          restarted, or it was killed) is recorded as lost and delivered the
#          same way, after stopping any command it left running, so the lost
#          result never leaves a second copy running and is reported on the
#          watcher's next cycle rather than at some later deadline. A result
#          is sent only once its job has been ended for FM_JOB_DELIVER_GRACE
#          seconds (default 5, a few follow polls), so a follower watching the
#          job marks it delivered first and is not also sent a result it
#          already saw. A failed send is retried on the next cycle. Jobs of a
#          task no longer recorded are left alone. A delivered job of
#          firstmate's is forgotten (its job directory removed; a --log file
#          stays) FM_JOB_KEEP seconds after delivery (default 604800, a week).
#          Prints nothing else; exits 0 unless the state directory is
#          unusable.
# live     Print "<task-id><TAB><runner-pid>" for every worker job still
#          running whose runner is the process that recorded itself (pid plus
#          start identity). bin/fm-fleet-idle.sh reads it to leave a running
#          job out of its "is this worker mid-turn" verdict, and
#          bin/fm-teardown.sh to defer a plain cleanup while a job of the task
#          runs. Firstmate's own jobs belong to no task and are not listed.
# reap     Teardown's step (bin/fm-teardown.sh owns when it runs): stop every
#          running job of <task-id>, then remove its job records. Exits 1,
#          keeping the records, when a job's process group survives KILL.
#          Firstmate's own jobs are never reaped.
#
# Records live in this home's state/<task-id>.jobs/<n>/ or
# state/firstmate-jobs/<n>/: `record` holds key=value lines read
# last-value-wins (task or owner, job, command, cwd, log, log_start, timeout,
# started, runner_pid, runner_identity, command_start, command_pgid, exit,
# finished, outcome, notified), `argv` holds the NUL-separated command, and
# `log` its output unless --log named another file; log_start is the log's
# size in bytes when the job started, where its own output begins. Lines are
# only ever appended. `outcome=` (passed, failed, timed-out, stopped, or lost)
# is written last and is what marks a job ended; `notified=` marks its result
# delivered. The runner, a start that gives up on it, stop, and deliver each
# claim an unstarted job by creating its `claimed` directory, so a runner that
# starts late never runs a job already given up.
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
KEEP=${FM_JOB_KEEP:-604800}
LOCK_WAIT_ALERT=${FM_JOB_LOCK_WAIT_ALERT:-900}
LOCK_IDLE_ALERT=${FM_JOB_LOCK_IDLE_ALERT:-300}
FIRSTMATE_JOBS="$STATE/firstmate-jobs"
LOCK_ALERTS="$STATE/.job-lock-alerts"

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

# resolve_owner <owner>: set OWNER (a task id, or firstmate) and JOBS (its job
# directory) for a task recorded in this home or --firstmate.
resolve_owner() {
  case "${1-}" in
    --firstmate) OWNER=firstmate; JOBS=$FIRSTMATE_JOBS ;;
    *) valid_task "${1-}"; OWNER=$1; JOBS="$STATE/$1.jobs" ;;
  esac
}

owner_text() { [ "$OWNER" = firstmate ] && printf 'firstmate' || printf 'task %s' "$OWNER"; }

job_dir() {  # <job>, after resolve_owner
  case "${1-}" in ''|*[!0-9]*) die "invalid job number: ${1-}" 2 ;; esac
  [ -f "$JOBS/$1/record" ] || die "$(owner_text) has no job $1" 2
  printf '%s' "$JOBS/$1"
}

# log_start <record>: the byte offset in the job's log where its own output
# begins (a --log file may hold earlier output).
log_start() {
  local start
  start=$(job_get "$1" log_start)
  case "$start" in ''|*[!0-9]*) start=0 ;; esac
  printf '%s' "$start"
}

# log_tail <record> <lines>: the last lines of the job's own output.
log_tail() {
  tail -c "+$(($(log_start "$1") + 1))" "$(job_get "$1" log)" 2>/dev/null | tail -n "$2"
}

# ran_for <record>: " after <m>m<ss>s" when the job's start and finish are known.
ran_for() {
  local started finished secs
  started=$(job_get "$1" started)
  finished=$(job_get "$1" finished)
  case "$started$finished" in ''|*[!0-9]*) return 0 ;; esac
  secs=$((finished - started))
  printf ' after %sm%02ds' "$((secs / 60))" "$((secs % 60))"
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
  local id=${1-} timeout=$JOB_TIMEOUT cwd caller log='' log_dir start=0 n top dir display i launched=1 owner_line
  [ "$#" -gt 0 ] && shift
  resolve_owner "$id"
  caller=$(pwd -P)
  cwd=$caller
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --timeout) [ "$#" -ge 2 ] || die "--timeout needs seconds" 2; timeout=$2; shift 2 ;;
      --cwd) [ "$#" -ge 2 ] || die "--cwd needs a directory" 2; cwd=$2; shift 2 ;;
      --log) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--log needs a file" 2; log=$2; shift 2 ;;
      --) shift; break ;;
      *) die "unknown option before --: $1" 2 ;;
    esac
  done
  [ "$#" -gt 0 ] || die "no command given after --" 2
  positive_int "$timeout" || die "--timeout must be a positive number of seconds: $timeout" 2
  cwd=$(cd "$cwd" 2>/dev/null && pwd -P) || die "working directory is unavailable: $cwd" 2
  if [ -n "$log" ]; then
    case "$log" in /*) ;; *) log="$caller/$log" ;; esac
    case "$log" in */) die "--log names a directory, not a file: $log" 2 ;; esac
    log_dir=$(cd "${log%/*}/" 2>/dev/null && pwd -P) || die "the --log file's directory does not exist: ${log%/*}" 2
    log="$log_dir/${log##*/}"
    [ ! -d "$log" ] || die "--log names a directory, not a file: $log" 2
    : >> "$log" || die "cannot append to $log" 2
    start=$(wc -c < "$log" | tr -d ' ')
  fi
  mkdir -p "$JOBS" || die "cannot create $JOBS"
  # Count up from the highest recorded job, so a number firstmate forgot
  # (FM_JOB_KEEP) is not handed out again while later jobs are recorded.
  top=0
  for dir in "$JOBS"/*/; do
    n=${dir%/}
    n=${n##*/}
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ "$n" -le "$top" ] || top=$n
  done
  n=$((top + 1))
  until mkdir "$JOBS/$n" 2>/dev/null; do
    n=$((n + 1))
    [ "$n" -le $((top + 100000)) ] || die "cannot claim a job number under $JOBS"
  done
  dir="$JOBS/$n"
  printf '%s\0' "$@" > "$dir/argv" || die "cannot write $dir/argv"
  display=$(printf '%q ' "$@")
  display=${display% }
  if [ -z "$log" ]; then
    log="$dir/log"
    : > "$log" || die "cannot create $log"
  fi
  if [ "$OWNER" = firstmate ]; then owner_line='owner=firstmate'; else owner_line="task=$OWNER"; fi
  {
    printf '%s\njob=%s\ncommand=%s\ncwd=%s\nlog=%s\nlog_start=%s\ntimeout=%s\nstarted=%s\n' \
      "$owner_line" "$n" "$display" "$cwd" "$log" "$start" "$timeout" "$(now)"
  } > "$dir/record" || die "cannot write $dir/record"
  # Double fork with setsid: the middle child leads a new session and exits,
  # so the runner is reparented to init with no controlling terminal and no
  # tie to the caller's process tree, process group, or session. Every
  # descriptor above stderr is closed so the caller's pipes see EOF at once.
  # T3 Code's Claude CLI marker is dropped (see start above).
  # shellcheck disable=SC2016 # Perl code, not shell.
  perl -MPOSIX -e '
    defined(my $p = fork) or die "fork: $!\n";
    if ($p) { waitpid($p, 0); exit($? >> 8); }
    POSIX::setsid() or POSIX::_exit(1);
    defined(my $q = fork) or POSIX::_exit(1);
    POSIX::_exit(0) if $q;
    open(STDIN, "<", "/dev/null"); open(STDOUT, ">", "/dev/null"); open(STDERR, ">&", \*STDOUT);
    POSIX::close($_) for 3 .. 255;
    delete $ENV{T3CODE_CLAUDE_CLI};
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
  printf 'job: %s\nlog: %s\nrecord: %s\nrunner: %s\nstarted: %s\nruns: %s\nin: %s\ntimeout: %ss\n' \
    "$n" "$log" "$dir/record" "$(job_get "$dir/record" runner_pid)" "$(job_get "$dir/record" started)" \
    "$display" "$cwd" "$timeout"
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
  FM_JOB_RECORD=$rec "${argv[@]}" < /dev/null >> "$log" 2>&1 &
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
  local dir
  resolve_owner "${1-}"
  if [ -n "${2-}" ]; then
    status_line "$(job_dir "$2")"
    return 0
  fi
  for dir in "$JOBS"/*/; do
    [ -f "$dir/record" ] || continue
    status_line "${dir%/}"
  done
}

cmd_stop() {
  local dir
  resolve_owner "${1-}"
  dir=$(job_dir "${2-}")
  stop_job "$dir" || die "job $2's process group survived KILL"
  status_line "$dir"
}

cmd_follow() {
  local dir rec log off start size code outcome began
  resolve_owner "${1-}"
  dir=$(job_dir "${2-}")
  case "$#:${3-}" in 2:|3:--from-end) ;; *) usage >&2; exit 2 ;; esac
  positive_int "$FOLLOW_MAX" || die "FM_JOB_FOLLOW_MAX must be a positive number of seconds, got: $FOLLOW_MAX" 2
  began=$(now)
  rec="$dir/record"
  log=$(job_get "$rec" log)
  start=$(log_start "$rec")
  off=$start
  if [ "$#" = 3 ]; then
    size=$(wc -c < "$log" 2>/dev/null | tr -d ' ')
    off=$(( ${size:-0} - $(head -c "${size:-0}" "$log" 2>/dev/null | tail -c "+$((start + 1))" | tail -n "$TAIL_LINES" | wc -c) ))
    [ "$off" -eq "$start" ] || printf 'fm-job: from the last %s lines of the log; earlier output is in %s\n' "$TAIL_LINES" "$log"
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
  printf '\nfm-job: job %s ended: %s' "$(job_get "$rec" job)" "$outcome"
  [ -z "$code" ] || printf ' (exit %s)' "$code"
  ran_for "$rec"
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

cmd_detached() {
  local rec=${FM_JOB_RECORD-} rl=0
  if [ -n "$rec" ] && [ -f "$rec" ] && [ -z "$(job_get "$rec" outcome)" ]; then
    runner_live "$rec" || rl=$?
    [ "$rl" = 1 ] || return 0
  fi
  printf 'fm-job: not running as a detached job, so this would stop with the session that started it.\n' >&2
  printf 'Start it with: %s start --firstmate [--timeout <secs>] [--log <file>] -- <command> [args...]\n' "$SELF" >&2
  return 1
}

# lock_owners: "<leader-pid>\t<owner>" for every running job's command, the
# owner reading "task <id> job <n>" or "firstmate job <n>". A job's command
# leads its own process group, so its leader pid is its recorded command_pgid.
lock_owners() {
  local rec id
  for rec in "$STATE"/*.jobs/*/record "$FIRSTMATE_JOBS"/*/record; do
    [ -f "$rec" ] || continue
    [ -z "$(job_get "$rec" outcome)" ] || continue
    command_live "$rec" || continue
    if [ "${rec%/*/record}" = "$FIRSTMATE_JOBS" ]; then
      id=firstmate
    else
      id=${rec%/*/record}
      id=${id##*/}
      id="task ${id%.jobs}"
    fi
    printf '%s\t%s job %s\n' "$(job_get "$rec" command_pgid)" "$id" "$(job_get "$rec" job)"
  done
}

# lock_scan: one tab-separated row per lockf or flock wrapper on the host, read
# from a single process-table snapshot:
#   <role> <lock file> <seconds> <owner> <idle seconds> <holder id> <command>
# role is `waiting` while the wrapper has not started the command it guards
# (it forks that command once it holds the lock, so a waiting wrapper has no
# child) and `holding` after; seconds is how long it has waited, or how long
# its command has held the lock. owner is the job whose command the wrapper
# runs under (lock_owners; any ancestor counts), or "pid <wrapper pid>" outside
# every running job of this home. A holder's idle seconds are nonzero only
# when everything it guards is a sleep or cat under at most shells (a
# placeholder holding the lock while nothing runs): the age of its youngest
# such process. holder id is "<wrapper pid>:<child pid>", empty for a waiter;
# command is the guarded command, cut to 160 characters. The lock file is the
# first operand after the wrapper's options, read from its space-joined
# arguments, so a lock path holding a space is not read, and a relative one is
# compared as written. flock's file-descriptor form names no file and is
# skipped.
lock_scan() {
  local owners
  owners=$(lock_owners)
  # shellcheck disable=SC2016 # awk program, not shell.
  ps -A -ww -o pid= -o ppid= -o etime= -o args= 2>/dev/null | FM_JOB_LOCK_OWNERS=$owners awk '
    function secs(e,   d, n, p, s, i) {
      d = 0
      if (index(e, "-")) { d = substr(e, 1, index(e, "-") - 1); e = substr(e, index(e, "-") + 1) }
      n = split(e, p, ":")
      s = 0
      for (i = 1; i <= n; i++) s = s * 60 + p[i]
      return d * 86400 + s
    }
    function base(a) { sub(/^.*\//, "", a); sub(/^-/, "", a); return a }
    function idle_of(p,   ks, i, n, r, m) {
      if (!(p in nkids)) return (name[p] == "sleep" || name[p] == "cat") ? age[p] : 0
      if (name[p] !~ /^(bash|sh|zsh|dash|ksh)$/) return 0
      n = split(kids[p], ks, " ")
      m = -1
      for (i = 1; i <= n; i++) {
        r = idle_of(ks[i])
        if (r == 0) return 0
        if (m < 0 || r < m) m = r
      }
      return m < 0 ? 0 : m
    }
    function owner_of(p,   i) {
      for (i = 0; i < 64 && p + 0 > 1; i++) {
        if (p in owner) return owner[p]
        p = ppid[p]
      }
      return ""
    }
    function clean(s) { gsub(/[\t\r\n]/, " ", s); sub(/ +$/, "", s); return substr(s, 1, 160) }
    BEGIN {
      # BSD awk refuses a newline in a -v value, so the list comes through the environment.
      n = split(ENVIRON["FM_JOB_LOCK_OWNERS"], o, "\n")
      for (i = 1; i <= n; i++) {
        if (split(o[i], f, "\t") == 2) owner[f[1]] = f[2]
      }
    }
    {
      if (!match($0, /^ *[0-9]+ +[0-9]+ +[0-9:-]+ */)) next
      pid = $1
      ppid[pid] = $2
      age[pid] = secs($3)
      args[pid] = substr($0, RLENGTH + 1)
      split(args[pid], a, " ")
      name[pid] = base(a[1])
      kids[$2] = kids[$2] " " pid
      nkids[$2]++
    }
    END {
      for (pid in name) {
        if (name[pid] != "lockf" && name[pid] != "flock") continue
        n = split(args[pid], t, " ")
        for (i = 2; i <= n; i++) {
          if (t[i] == "--") { i++; break }
          if (t[i] !~ /^-/) break
          if (name[pid] == "lockf" && t[i] ~ /^-[A-Za-z]*t$/) i++
          else if (name[pid] == "flock" && (t[i] ~ /^-[A-Za-z]*[wE]$/ || t[i] == "--wait" || t[i] == "--timeout" || t[i] == "--conflict-exit-code")) i++
        }
        if (i > n || t[i] ~ /^[0-9]+$/) continue
        lock = t[i]
        who = owner_of(pid)
        if (who == "") who = "pid " pid
        if (pid in nkids) {
          split(kids[pid], ks, " ")
          c = ks[1]
          printf "holding\t%s\t%s\t%s\t%s\t%s:%s\t%s\n", lock, age[c], who, idle_of(c), pid, c, clean(args[c])
        } else {
          cmd = ""
          for (j = i + 1; j <= n; j++) cmd = cmd (cmd == "" ? "" : " ") t[j]
          printf "waiting\t%s\t%s\t%s\t0\t\t%s\n", lock, age[pid], who, clean(cmd)
        }
      }
    }
  '
}

# lock_report <mode> [<owner>]: read lock_scan rows on stdin. `locks` prints
# each lock a job of this home waits on or holds, with its holders and waiters;
# `now <owner>` prints "waiting <time> for its lock <lock>, held by <holders>"
# for each lock <owner> ("task <id> job <n>" or "firstmate job <n>") waits on;
# `alerts` prints "<key>\t<wake reason>" for each lock queue or idle holder
# past its threshold (cmd_contention owns what happens to them).
lock_report() {
  # shellcheck disable=SC2016 # awk program, not shell.
  awk -F '\t' -v mode="$1" -v who="${2-}" -v wait_alert="$LOCK_WAIT_ALERT" -v idle_alert="$LOCK_IDLE_ALERT" '
    function dur(s) {
      s += 0
      if (s < 60) return s "s"
      if (s < 3600) return int(s / 60) "m"
      return int(s / 3600) "h" sprintf("%02d", int((s % 3600) / 60)) "m"
    }
    function ours(w) { return w !~ /^pid / }
    function idle(x) { return R_idle[x] + 0 >= idle_alert }
    function holder(x,   s) {
      s = R_who[x] " for " dur(R_secs[x])
      if (idle(x)) s = s ", only running `" R_cmd[x] "` for " dur(R_idle[x]) " (an idle placeholder)"
      return s
    }
    function holders(l,   i, s) {
      s = ""
      for (i = 1; i <= nh[l]; i++) s = s (s == "" ? "" : "; ") holder(H[l, i])
      if (s == "") s = "no lockf or flock wrapper (another process holds it, or it was just released)"
      return s
    }
    function waiters(l,   i, s, x) {
      s = ""
      for (i = 1; i <= nw[l]; i++) {
        x = W[l, i]
        s = s (s == "" ? "" : ", ") R_who[x] " " dur(R_secs[x])
      }
      return s
    }
    NF >= 7 {
      n++
      R_secs[n] = $3; R_who[n] = $4; R_idle[n] = $5; R_id[n] = $6; R_cmd[n] = $7
      if (!($2 in seen)) { seen[$2] = 1; order[++nl] = $2 }
      if (ours($4)) mine[$2] = 1
      if ($1 == "holding") H[$2, ++nh[$2]] = n
      else W[$2, ++nw[$2]] = n
    }
    END {
      for (k = 1; k <= nl; k++) {
        l = order[k]
        if (!(l in mine)) continue
        if (mode == "locks") {
          print l
          for (i = 1; i <= nh[l]; i++) {
            x = H[l, i]
            printf "  held by %s: %s\n", holder(x), R_cmd[x]
          }
          if (!nh[l]) printf "  held by %s\n", holders(l)
          for (i = 1; i <= nw[l]; i++) {
            x = W[l, i]
            printf "  waiting %s: %s: %s\n", dur(R_secs[x]), R_who[x], R_cmd[x]
          }
        } else if (mode == "now") {
          for (i = 1; i <= nw[l]; i++) {
            x = W[l, i]
            if (R_who[x] == who) printf "waiting %s for its lock %s, held by %s\n", dur(R_secs[x]), l, holders(l)
          }
        } else if (mode == "alerts") {
          longest = 0
          ourwait = 0
          for (i = 1; i <= nw[l]; i++) {
            x = W[l, i]
            if (!ours(R_who[x])) continue
            ourwait++
            if (R_secs[x] + 0 > longest) longest = R_secs[x] + 0
          }
          ids = ""
          for (i = 1; i <= nh[l]; i++) ids = ids (ids == "" ? "" : ",") R_id[H[l, i]]
          if (longest >= wait_alert)
            printf "queue:%s:%s\tcheck: workers are queued behind a shared lock: %s is held by %s; waiting: %s. Unblock them: ask the holder to finish or release it, or tell the waiters to stop waiting and come back later (bin/fm-job.sh locks shows the queue now)\n", ids, l, l, holders(l), waiters(l)
          for (i = 1; i <= nh[l]; i++) {
            x = H[l, i]
            # An idle holder outside this home matters only to a job of ours waiting behind it.
            if (!idle(x) || (!ours(R_who[x]) && !ourwait)) continue
            line = "idle:" R_id[x] ":" l "\tcheck: an idle placeholder holds a shared lock: " l " is held by " holder(x)
            if (nw[l]) line = line "; waiting: " waiters(l)
            if (ours(R_who[x])) {
              split(R_who[x], wp, " ")
              if (wp[1] == "task") line = line ". Steer that worker to stop it (bin/fm-job.sh stop " wp[2] " " wp[4] ") and take the lock only around its heavy run"
              else line = line ". Stop your own placeholder (bin/fm-job.sh stop --firstmate " wp[3] ")"
            } else {
              line = line ". It runs outside this home'"'"'s jobs, so find who started that process before stopping anything"
            }
            print line
          }
        }
      }
    }
  '
}

cmd_now() {
  local rec state rows='' scanned=0 who wait
  resolve_owner "${1-}"
  for rec in "$JOBS"/*/record; do
    [ -f "$rec" ] || continue
    [ -z "$(job_get "$rec" outcome)" ] || continue
    runner_live "$rec" || [ "$?" = 2 ] || continue
    state=running
    if command_live "$rec"; then
      [ "$scanned" = 1 ] || { rows=$(lock_scan); scanned=1; }
      if [ "$OWNER" = firstmate ]; then who="firstmate job $(job_get "$rec" job)"; else who="task $OWNER job $(job_get "$rec" job)"; fi
      wait=$(printf '%s\n' "$rows" | lock_report now "$who" | head -n 1)
      [ -z "$wait" ] || state=$wait
    fi
    printf 'job %s %s\n' "$(job_get "$rec" job)" "$state"
  done
}

cmd_locks() {
  [ -n "$(lock_owners)" ] || return 0
  lock_scan | lock_report locks
}

# cmd_contention: queue one check wake per lock queue or idle holder that
# lock_report alerts on, print its reason for the watcher, and remember its key
# in LOCK_ALERTS while the condition lasts, so it is raised once per episode.
cmd_contention() {
  local alerts key reason active='' tmp
  [ -d "$STATE" ] || return 2
  if [ -z "$(lock_owners)" ]; then
    rm -f -- "$LOCK_ALERTS"
    return 0
  fi
  alerts=$(lock_scan | lock_report alerts)
  [ -n "$alerts" ] || { rm -f -- "$LOCK_ALERTS"; return 0; }
  touch "$LOCK_ALERTS" || return 2
  while IFS=$'\t' read -r key reason; do
    [ -n "$key" ] || continue
    active="$active$key"$'\n'
    ! grep -qxF -- "$key" "$LOCK_ALERTS" || continue
    # An unqueued wake stays unremembered, so the next cycle raises it again.
    fm_wake_append check "job-lock:$key" "$reason" || continue
    printf '%s\n' "$key" >> "$LOCK_ALERTS"
    printf '%s\n' "$reason"
  done <<EOF
$alerts
EOF
  # Forget an episode that ended, so its lock raises a fresh one next time.
  tmp="$LOCK_ALERTS.$$"
  printf '%s' "$active" | grep -xF -f "$LOCK_ALERTS" > "$tmp" || true
  mv -f -- "$tmp" "$LOCK_ALERTS"
  return 0
}

# clean_text: drop terminal escapes and control characters, cap each line.
clean_text() {
  sed $'s/\x1b\\[[0-9;?]*[A-Za-z]//g' | LC_ALL=C tr -d '\000-\010\013-\037\177' | cut -c1-300
}

result_message() {  # <record>
  local rec=$1 outcome code log tail_text
  outcome=$(job_get "$rec" outcome)
  code=$(job_get "$rec" exit)
  log=$(job_get "$rec" log)
  printf 'Your detached job %s ended: %s' "$(job_get "$rec" job)" "$outcome"
  [ -z "$code" ] || printf ' (exit %s)' "$code"
  ran_for "$rec"
  printf '.\nCommand: %s\nLog: %s\n' "$(job_get "$rec" command)" "$log"
  [ "$outcome" != lost ] || printf 'Its runner is gone without recording a result (the machine restarted or it was killed); rerun it if you still need it.\n'
  tail_text=$(log_tail "$rec" "$TAIL_LINES" | clean_text)
  [ -z "$tail_text" ] || printf 'Last lines of the log:\n%s\n' "$tail_text"
  printf 'No follow of this job saw it end, so this is its result: carry on with your task (resolve any paused wait you declared for it).'
}

# firstmate_wake <record>: queue firstmate's wake for its own ended job, then
# print the reason for the watcher to wake with.
firstmate_wake() {
  local rec=$1 outcome code last reason
  outcome=$(job_get "$rec" outcome)
  code=$(job_get "$rec" exit)
  reason="check: firstmate job $(job_get "$rec" job) ended: $outcome"
  [ -z "$code" ] || reason="$reason (exit $code)"
  reason="$reason$(ran_for "$rec")"
  [ "$outcome" != lost ] || reason="$reason - its runner is gone without recording a result (the machine restarted or it was killed), so whatever it was making is not done"
  reason="$reason; command: $(job_get "$rec" command | cut -c1-300); log: $(job_get "$rec" log)"
  last=$(log_tail "$rec" 20 | clean_text | awk 'NF { line = $0 } END { print line }')
  [ -z "$last" ] || reason="$reason; last output: $last"
  fm_wake_append check "firstmate-job:$(job_get "$rec" job):$(job_get "$rec" started)" "$reason" || return 1
  printf '%s\n' "$reason"
}

# forget_delivered <dir>: remove one of firstmate's ended, delivered jobs once
# FM_JOB_KEEP seconds have passed since delivery.
forget_delivered() {
  local rec="$1/record" notified
  [ -n "$(job_get "$rec" outcome)" ] || return 0
  notified=$(job_get "$rec" notified)
  case "$notified" in ''|*[!0-9]*) return 0 ;; esac
  [ "$(($(now) - notified))" -ge "$KEEP" ] || return 0
  rm -rf -- "$1"
}

cmd_deliver() {
  local rec dir id started rl finished
  [ -d "$STATE" ] || return 2
  for rec in "$STATE"/*.jobs/*/record "$FIRSTMATE_JOBS"/*/record; do
    [ -f "$rec" ] || continue
    dir=${rec%/record}
    if [ "${dir%/*}" = "$FIRSTMATE_JOBS" ]; then
      id=''
    else
      id=${dir%/*}
      id=${id##*/}
      id=${id%.jobs}
      [ -f "$STATE/$id.meta" ] || continue
    fi
    if [ -n "$(job_get "$rec" notified)" ]; then
      [ -n "$id" ] || forget_delivered "$dir"
      continue
    fi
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
    if [ -z "$id" ]; then
      firstmate_wake "$rec" && job_put "$rec" notified "$(now)"
    elif FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-send.sh" "$id" "$(result_message "$rec")" >/dev/null 2>&1; then
      job_put "$rec" notified "$(now)"
    fi
  done
  return 0
}

cmd_reap() {
  local id=${1-} dir failed=''
  [ "$id" != --firstmate ] || die "firstmate's own jobs are never reaped; stop one with fm-job.sh stop --firstmate <job>" 2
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
  locks) shift; cmd_locks ;;
  contention) shift; cmd_contention ;;
  detached) shift; cmd_detached ;;
  reap) shift; cmd_reap "$@" ;;
  _run) shift; cmd_run "$@" ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 2 ;;
esac
