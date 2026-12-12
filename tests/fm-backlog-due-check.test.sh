#!/usr/bin/env bash
# tests/fm-backlog-due-check.test.sh - bin/fm-backlog-due-check.sh, the standing
# check that wakes firstmate when a queued backlog item's date has passed.
#
# Drives the real executable and the real tasks-axi against hermetic homes and pins:
#   1. `list` names exactly the queued rows whose hold-until date has arrived:
#      time gates, external waits and kindless dated rows; never a captain call,
#      a parked row, an idea, a blocked row, an in-flight or done row, or a date
#      still ahead.
#   2. `check` reports each (item, date) pair once, reports a re-dated item
#      again, and forgets a pair whose row no longer qualifies.
#   3. A configured start (config/backlog-due-start) runs once, as firstmate's
#      own detached job given the item id and date, and the line names the job.
#   4. An unreadable backlog is reported once per distinct error; an empty one
#      is an ordinary read.
#   5. `arm` binds a shim the watcher trusts, refuses a malformed start file,
#      and `disarm` retires it.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DUE="$ROOT/bin/fm-backlog-due-check.sh"
TMP_ROOT=$(fm_test_tmproot fm-backlog-due-check)
trap fm_test_cleanup EXIT

if ! command -v tasks-axi >/dev/null 2>&1; then
  printf '1..1\nok - skip: tasks-axi not found\n'
  exit 0
fi

new_home() {  # <name> [<queued-line>...] ; with no line, reads them from stdin; prints the home
  local h="$TMP_ROOT/$1" rows
  shift
  if [ "$#" -gt 0 ]; then rows=$(printf '%s\n' "$@"); else rows=$(cat); fi
  mkdir -p "$h/data" "$h/state" "$h/config"
  fm_test_tasks_toml "$h/.tasks.toml"
  {
    printf '# Backlog\n\n## In flight\n'
    printf '%s\n' '- [ ] flying - In flight with a passed date (kind: task) (since 2026-11-01) (hold: wait) (hold-kind: future) (hold-until: 2026-11-02)'
    printf '\n## Queued\n'
    printf '%s\n' "$rows"
    printf '\n## Done\n'
    printf '%s\n' '- [x] finished - Done with a passed date (kind: task) (since 2026-11-01) (hold-until: 2026-11-02)'
  } > "$h/data/backlog.md"
  printf '%s\n' "$h"
}

rows_standard() {
  printf '%s\n' \
    '- [ ] gate - A time gate, with, commas (kind: task) (since 2026-11-01) (hold: wait) (hold-kind: future) (hold-until: 2026-11-10)' \
    '- [ ] ahead - Not yet (kind: task) (since 2026-11-01) (hold: wait) (hold-kind: future) (hold-until: 2026-11-20)' \
    '- [ ] outside - External recheck (kind: task) (since 2026-11-01) (hold: vendor) (hold-kind: external) (hold-until: 2026-11-12)' \
    '- [ ] bare - Dated, no kind (kind: task) (since 2026-11-01) (hold: later) (hold-until: 2026-11-14)' \
    '- [ ] call - A captain call (kind: captain) (since 2026-11-01) (hold: pick) (hold-kind: captain) (hold-until: 2026-11-10)' \
    '- [ ] callship - Captain-held ship (kind: ship) (since 2026-11-01) (hold: pick) (hold-kind: captain) (hold-until: 2026-11-10)' \
    '- [ ] pile - Parked (kind: task) (since 2026-11-01) (hold: later) (hold-kind: parked) (hold-until: 2026-11-10)' \
    '- [ ] thought - An idea (kind: idea) (since 2026-11-01) (hold: someday) (hold-kind: future) (hold-until: 2026-11-10)' \
    '- [ ] waiter - Waits on gate blocked-by: gate (kind: task) (since 2026-11-01) (hold: wait) (hold-kind: future) (hold-until: 2026-11-10)' \
    '- [ ] undated - No date (kind: task) (since 2026-11-01)'
}

run_due() {  # <home> <args...>
  local h=$1
  shift
  FM_HOME="$h" bash "$DUE" "$@"
}

test_list_names_only_overdue_unstarted_rows() {
  local h out
  h=$(rows_standard | new_home list)
  out=$(run_due "$h" list --today 2026-11-15) || fail "list failed: $out"
  [ "$(printf '%s\n' "$out" | cut -f1,2 | tr '\t' ' ' | tr '\n' ';')" = 'gate 2026-11-10;outside 2026-11-12;bare 2026-11-14;' ] \
    || fail "list named the wrong rows: $out"
  printf '%s\n' "$out" | grep -q $'^gate\t2026-11-10\ttask\t-\tA time gate, with, commas' \
    || fail "list lost a title with commas: $out"
  out=$(run_due "$h" list --today 2026-11-09)
  [ -z "$out" ] || fail "a date still ahead was listed: $out"
  pass "list names queued rows whose date arrived, leaving out captain calls, parked rows, ideas, blocked, started and undated rows"
}

test_check_reports_each_pair_once() {
  local h out
  h=$(rows_standard | new_home once)
  out=$(run_due "$h" check --today 2026-11-12)
  [ "$out" = 'overdue, date passed and not started: gate (due 2026-11-10), outside (due 2026-11-12); bin/fm-backlog-due-check.sh list shows each' ] \
    || fail "first check line: $out"
  out=$(run_due "$h" check --today 2026-11-12)
  [ -z "$out" ] || fail "a reported pair was reported again: $out"
  out=$(run_due "$h" check --today 2026-11-14)
  [ "$out" = 'overdue, date passed and not started: bare (due 2026-11-14); bin/fm-backlog-due-check.sh list shows each' ] \
    || fail "the next arrival was not reported alone: $out"
  # Re-dated to a later date that has also passed: a new pair, reported again.
  sed -i.bak 's/(hold-until: 2026-11-10)$/(hold-until: 2026-11-13)/' "$h/data/backlog.md"
  grep -q '^- \[ \] gate .*2026-11-13' "$h/data/backlog.md" || fail "fixture re-date did not apply"
  out=$(run_due "$h" check --today 2026-11-14)
  [ "$out" = 'overdue, date passed and not started: gate (due 2026-11-13); bin/fm-backlog-due-check.sh list shows each' ] \
    || fail "a re-dated item was not reported again: $out"
  grep -q $'^gate\t2026-11-10$' "$h/state/.backlog-due" && fail "the old pair was kept after the re-date"
  pass "check reports each item and date once, again after a re-date, and forgets pairs that stop qualifying"
}

test_configured_start_runs_once_as_a_firstmate_job() {
  local h out i=0 job
  h=$(new_home start \
    '- [ ] weekly - Weekly review (kind: scout) (since 2026-11-01) (hold: weekly) (hold-kind: future) (hold-until: 2026-11-15)')
  # shellcheck disable=SC2016 # the command line is written literally, for bash -c to expand
  printf '# his words would sit here\nweekly printf "%%s %%s\\n" "$1" "$2" > "$PWD/started.txt"\n' > "$h/config/backlog-due-start"
  out=$(run_due "$h" check --today 2026-11-15)
  case "$out" in
    *"weekly (due 2026-11-15); started weekly's job 1 (bin/fm-job.sh status --firstmate 1)"*) ;;
    *) fail "the line did not name the started job: $out" ;;
  esac
  while [ ! -s "$h/started.txt" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ "$(cat "$h/started.txt" 2>/dev/null)" = 'weekly 2026-11-15' ] \
    || fail "the job did not run in FM_HOME with the id and date: $(cat "$h/started.txt" 2>/dev/null)"
  job=$(FM_HOME="$h" "$ROOT/bin/fm-job.sh" status --firstmate 1)
  printf '%s\n' "$job" | grep -q 'fm-backlog-due:weekly' || fail "the job record does not name its item: $job"
  out=$(run_due "$h" check --today 2026-11-16)
  [ -z "$out" ] || fail "the start ran again for the same date: $out"
  [ ! -d "$h/state/firstmate-jobs/2" ] || fail "a second job was started"
  pass "a configured start runs once as firstmate's own job with the item id and date"
}

test_unreadable_backlog_reported_once() {
  local h out
  h=$(new_home broken '- [ ] gate - Gate (kind: task) (since 2026-11-01) (hold: wait) (hold-kind: future) (hold-until: 2026-11-10)')
  rm -f "$h/data/backlog.md"
  ln -s "$TMP_ROOT/nowhere.md" "$h/data/backlog.md"
  out=$(run_due "$h" check --today 2026-11-12)
  case "$out" in 'overdue check could not read the backlog: '*) ;; *) fail "read failure not reported: $out" ;; esac
  out=$(run_due "$h" check --today 2026-11-12)
  [ -z "$out" ] || fail "the same read failure was reported twice: $out"
  rm -f "$h/data/backlog.md"
  printf '# Backlog\n\n## Queued\n\n## Done\n' > "$h/data/backlog.md"
  out=$(run_due "$h" check --today 2026-11-12)
  [ -z "$out" ] || fail "an empty backlog read as a failure: $out"
  [ ! -e "$h/state/.backlog-due-error" ] || fail "a good read kept the error record"
  pass "an unreadable backlog is reported once per distinct error, and an empty one is not an error"
}

# A stand-in tasks-axi first in PATH: prints a table of three rows with a
# diagnostic on stderr between them, or (short) only two of the three.
fake_tasks_axi() {  # <dir> <full|short>
  mkdir -p "$1"
  {
    printf '#!/bin/sh\n'
    printf 'printf "count: 3\\ntasks[3]{id,state,kind,repo,title,hold_kind,hold_until,blocked}:\\n"\n'
    printf 'printf "  gate,queued,task,\\"-\\",A gate,future,2026-11-10,no\\n"\n'
    printf 'echo "warning: a stray diagnostic" >&2\n'
    printf 'printf "  bare,queued,task,\\"-\\",Bare,,2026-11-11,no\\n"\n'
    [ "$2" = short ] || printf 'printf "  later,queued,task,\\"-\\",Later,future,2026-11-30,no\\n"\n'
  } > "$1/tasks-axi"
  chmod +x "$1/tasks-axi"
}

# Diagnostics never mix with the rows: tasks-axi's stderr is not parsed as
# part of its table, and a short table is reported as one stable line with
# none of the rows read before it.
test_diagnostics_stay_out_of_the_rows() {
  local h out
  h=$(new_home diagnostics </dev/null)
  fake_tasks_axi "$h/fakebin" full
  out=$(PATH="$h/fakebin:$PATH" run_due "$h" check --today 2026-11-12)
  [ "$out" = 'overdue, date passed and not started: gate (due 2026-11-10), bare (due 2026-11-11); bin/fm-backlog-due-check.sh list shows each' ] \
    || fail "tasks-axi's stderr was read as part of its table: $out"
  fake_tasks_axi "$h/fakebin" short
  out=$(PATH="$h/fakebin:$PATH" run_due "$h" check --today 2026-11-12)
  [ "$out" = 'overdue check could not read the backlog: backlog list showed 2 of 3 rows' ] \
    || fail "a short table was not one stable line: $out"
  [ "$(cat "$h/state/.backlog-due-error")" = 'backlog list showed 2 of 3 rows' ] \
    || fail "the error record holds more than the diagnostic: $(cat "$h/state/.backlog-due-error")"
  pass "tasks-axi's diagnostics and a short table's rows stay out of the parsed rows and the error line"
}

test_arm_binds_and_disarm_retires() {
  local h out
  h=$(new_home arm '- [ ] gate - Gate (kind: task) (since 2026-11-01)')
  printf 'not/an/id do things\n' > "$h/config/backlog-due-start"
  if out=$(run_due "$h" arm 2>&1); then fail "arm accepted a malformed start file"; fi
  case "$out" in *"line 1 is not"*) ;; *) fail "arm refusal did not name the line: $out" ;; esac
  [ ! -e "$h/state/backlog-due.check.sh" ] || fail "a refused arm left a shim"
  printf 'gate echo hi\n' > "$h/config/backlog-due-start"
  out=$(run_due "$h" arm) || fail "arm failed: $out"
  [ "$out" = 'armed: state/backlog-due.check.sh' ] || fail "arm output: $out"
  (
    # shellcheck source=bin/fm-pr-lib.sh
    . "$ROOT/bin/fm-pr-lib.sh"
    # shellcheck source=bin/fm-check-lib.sh
    . "$ROOT/bin/fm-check-lib.sh"
    fm_custom_check_registered "$h/state" backlog-due
  ) || fail "the armed shim is not trusted by the watcher's check binding"
  out=$(bash "$h/state/backlog-due.check.sh")
  [ -z "$out" ] || fail "the shim printed for an undated backlog: $out"
  out=$(run_due "$h" disarm) || fail "disarm failed: $out"
  [ ! -e "$h/state/backlog-due.check.sh" ] && [ ! -e "$h/state/backlog-due.check-trust" ] \
    || fail "disarm left the shim or its trust"
  pass "arm binds a trusted shim and refuses a malformed start file; disarm retires it"
}

fm_test_run \
  test_list_names_only_overdue_unstarted_rows \
  test_check_reports_each_pair_once \
  test_configured_start_runs_once_as_a_firstmate_job \
  test_unreadable_backlog_reported_once \
  test_diagnostics_stay_out_of_the_rows \
  test_arm_binds_and_disarm_retires
