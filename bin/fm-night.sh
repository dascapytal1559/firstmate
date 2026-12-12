#!/usr/bin/env bash
# fm-night.sh - the mechanical part of bedtime in one call: it reads this
# home's night plan, works out the night, writes each night job's brief and
# starts it through bin/fm-spawn.sh, starts the work queued for bedtime, and
# prints what it started and what it could not. The goodnight journal's asks
# and the away posture stay with firstmate; this never plans them.
#
# Usage:
#   fm-night.sh start (--words-file <file> | --words <text>) [--only <job>]...
#                     [--note <job>=<text>]... [--skip <job>=<reason>]...
#                     [--now] [--dry-run [--at <epoch | YYYY-MM-DDTHH:MM>]]
#   fm-night.sh queue <item> --reason <text> -- <fm-spawn args...>
#   fm-night.sh note (<job> | --night) (--started <task> | --reason <text>)
#   fm-night.sh check [--since <epoch>]
#   fm-night.sh -h | --help
#
# start    The bedtime call, with the captain's goodnight words. For each job
#          of the night plan due tonight (below), in plan order, then each
#          backlog item held "At bedtime" (bin/fm-hold-count-lib.sh owns that
#          rule):
#          - a review: asks bin/fm-reviewed-line.sh pending for the reviewed
#            line as the captain's copy holds it and main in the landing copy;
#            nothing landed since the line is `skipped`, a project the owner
#            refuses is `refused` with its reason, and outside the review
#            window it is `refused` (a review not started by the window's end
#            waits for the next night). A review starts with --nightly-review
#            and --start-by <window end>; with screen=<project>,
#            bin/fm-screen-check.sh nightly plan gives the screen check's range.
#          - a sync starts with --upstream-sync (--mode local-only).
#          - a scout starts as a scout.
#          Every start is --upkeep. Each start's brief is scaffolded by
#          bin/fm-brief.sh and its two Task sections filled from the job's
#          brief file (below); bin/fm-dispatch-resolve.sh records the dispatch
#          decision bin/fm-spawn.sh requires, and the start passes the plan's
#          profile with its stated reason as --dispatch-override. A spawn that
#          launches is `started`; one bin/fm-spawn.sh defers (exit 75 or 76)
#          is `deferred`, already recorded to start by itself; any other exit
#          is `failed`, with the log named.
#          A bedtime item whose start is recorded (`queue` below) has its hold
#          cleared and is run through bin/fm-deferred-start.sh run; one with
#          no recorded start is `waiting`, printed with its hold reason, for
#          firstmate to start by hand and `note`.
#          A project with a reviewed line and no review job due tonight is
#          `waiting` too (review:<project>), so a project cannot silently drop
#          out of the night; when the reviewed lines cannot be listed at all,
#          review:coverage is `failed`.
#          Idempotent: a job already started, deferred or noted tonight is
#          not started again, so a second call starts only what is missing,
#          except that a review is identified by the range it reviews (the
#          reviewed line to main), not by the night: a review of a range
#          already under way on any night - started, started now, or deferred
#          while its recorded start still waits or has launched - is not
#          started again (`skipped`, or `already` for tonight's own start),
#          and a range that moved, such as work landed after an early-morning
#          goodnight, starts a review that same night. A deferred start that
#          was dropped never ran, so its range is started again, and a review
#          from another night holds its range only while its task record
#          exists, so one that ended without landing is started again. A skip or
#          refusal is decided afresh at each call, but never recorded over a
#          review already started or deferred tonight: that call prints
#          `already` and the night keeps its start.
#          --only limits the call to the named jobs (`bedtime` names every
#          bedtime item). --note appends firstmate's text for tonight to that
#          job's Firstmate spec. --skip records firstmate's reason for not
#          starting that job tonight (`noted`) instead of starting it.
#          --now is the captain's "review and deploy now" for named review
#          jobs (with --only), at any time: no window, no start-by, and the
#          start is recorded as `started-now`, which never counts as that
#          night's review.
#          --dry-run plans and writes every brief into a scratch folder,
#          prints each start's exact fm-spawn command, and changes nothing in
#          the home: no spawn, no record, no hold, no screen-check plan.
#          --at runs that plan as at another time (the replay of a past night).
#          Exit 0 when every due job was started, deferred, skipped, refused
#          or noted; 1 when anything failed or waits for firstmate; 2 usage or
#          a night plan that cannot be read.
# queue    Hold a backlog item "At bedtime: <text>" (bin/fm-tasks-axi.sh hold
#          --kind future) and record its start (bin/fm-deferred-start.sh
#          record, which keeps it waiting while it is held), so the next start
#          call launches it. The spawn arguments' task id must be <item>.
#          Recurring night work is a job in the night plan, not a queued item.
# note     Record firstmate's word for a job tonight: the task it started by
#          hand, or why it is not starting. --night records a reason for the
#          whole night (no night routine tonight), which answers every job.
# check    The bedtime backstop (config/turnend-check runs it in the away
#          record's first hour): exit 0 when tonight's record exists and every
#          job due tonight, and every bedtime item and project it listed, has
#          a started task or a stated reason (a skip or refusal counts only
#          when it was decided inside the review window, so a daytime call
#          cannot answer the night); else exit 3 printing one reason
#          line naming each job still open and the command that settles it.
#          It reads the record and the plan only, never git or the backlog.
#          --since is the away record's entry time: an entry outside the
#          review window is not a bedtime, and the check passes.
#
# The night: its date is the date the day-end time (day-end, default 06:00)
# has not yet passed, so a goodnight at 01:30 on the 11th is the night of the
# 10th; a job's task id is its template with {night} as YYYYMMDD. An id a task
# or brief already uses (an earlier night under the old naming, or a "now"
# review) takes the first free suffix b, c, ... A failed start's own brief is
# rewritten on the retry.
#
# Night plan: <config>/night-plan (config/ of FM_HOME, or FM_CONFIG_OVERRIDE),
# one setting per line, `#` comments, where the captain's words for each
# setting are kept beside it:
#   day-end HH:MM                  the day's end (default 06:00)
#   review-window HH:MM-HH:MM      when a review may start (required)
#   profile harness=<h> [model=<m>] [effort=<e>] why=<reason to line end>
#   intent-night <line>            the Captain's intent's first line at night
#   intent-now <line>              ... and for a "now" review
#                                  ({words}, {date} as "9 Dec", {time})
#   job <name> kind=review|sync|scout task=<template with {night}>
#       project=<reviewed-line project (review) | directory (sync, scout)>
#       [mode=local-only|no-mistakes (review)] [yolo=on|off (review, sync)]
#       [base-branch=<branch>] [screen=<config/screen-check project>]
#       [nights=all|<mon,tue,...>] [until=YYYY-MM-DD]
#       [harness=<h>] [model=<m>] [effort=<e>]
# A directory is absolute or relative to FM_HOME. A no-mistakes review is
# scaffolded with bin/fm-brief.sh --nightly-review.
# Brief files: <config>/night-briefs/<job>.md, holding a `## Captain's intent`
# section (the standing words, after the intent line) and a `## Firstmate
# spec` section; a review's spec is followed by night-briefs/review-tail.md
# when present. Placeholders: {task} {night} {home} {data} {prev_task}
# {project} {landing} {copy} {marker} {line} {head} {head_full} {count}
# {commits} {screen_before} {screen_after} {screen_out}; a line opening
# `[screen] ` is kept only when a screen check is planned and `[prev] ` only
# when an earlier task of the job exists ({prev_task}: the newest task of the
# job's template that was launched). A placeholder left unfilled refuses the
# job.
#
# Record: <data>/nights/<night>.tsv (data/ of FM_HOME, or FM_DATA_OVERRIDE),
# one tab-separated line per outcome, never rewritten:
#   <epoch> <job> <outcome> <task or -> <detail> <range or ->
# where range is a review's <line>..<head> (full commits), once it is known.
# outcome: started deferred skipped refused noted (answered) | failed waiting
# (open) | started-now (a "now" review, not the night's). A job's newest
# line other than started-now is its state for the night.
#
# Environment: FM_HOME, FM_CONFIG_OVERRIDE, FM_DATA_OVERRIDE,
# FM_STATE_OVERRIDE; FM_NIGHT_NOW pins the clock (epoch), as --at does for a
# dry run.
set -u
shopt -u patsub_replacement 2>/dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export FM_HOME
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
PLAN_FILE="$CONFIG/night-plan"
BRIEFS_DIR="$CONFIG/night-briefs"
NIGHTS_DIR="$DATA/nights"
TAB=$(printf '\t')
NL='
'

usage() {
  sed -n '2,${/^#/!q;p;}' "$0" | sed 's/^# \{0,1\}//'
}

die() {  # <message> [<exit>]
  printf 'fm-night: %s\n' "$1" >&2
  exit "${2:-1}"
}

# --- time -------------------------------------------------------------------

fmt_epoch() {  # <epoch> <format>
  date -r "$1" "+$2" 2>/dev/null || date -d "@$1" "+$2"
}

parse_at() {  # <epoch | YYYY-MM-DDTHH:MM>: epoch on stdout
  case "$1" in
    *[!0-9]*)
      date -j -f '%Y-%m-%dT%H:%M:%S' "$1:00" +%s 2>/dev/null \
        || date -d "${1/T/ }:00" +%s 2>/dev/null \
        || return 1
      ;;
    '') return 1 ;;
    *) printf '%s\n' "$1" ;;
  esac
}

minutes_of() {  # <HH:MM>: minutes since midnight, or exit 1
  case "$1" in
    [0-2][0-9]:[0-5][0-9]) ;;
    *) return 1 ;;
  esac
  local h=${1%%:*} m=${1#*:}
  h=$((10#$h)) m=$((10#$m))
  [ "$h" -le 23 ] || return 1
  printf '%s\n' $((h * 60 + m))
}

# --- night plan -------------------------------------------------------------

DAY_END=06:00 WINDOW='' PROFILE_ARGS='' PROFILE_WHY='' INTENT_NIGHT='' INTENT_NOW=''
JOB_NAMES=''

job_var() {  # <job> <key>: the variable holding that job's setting
  local j=${1//-/_}
  printf 'JOB_%s__%s' "$j" "${2//-/_}"
}

job_get() {  # <job> <key>
  local v
  v=$(job_var "$1" "$2")
  printf '%s' "${!v:-}"
}

load_plan() {
  local line key rest field k v name n=0
  [ -r "$PLAN_FILE" ] || die "no night plan at $PLAN_FILE" 2
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%% *}
    rest=${line#"$key"}
    rest=${rest# }
    case "$key" in
      day-end) DAY_END=$rest ;;
      review-window) WINDOW=$rest ;;
      intent-night) INTENT_NIGHT=$rest ;;
      intent-now) INTENT_NOW=$rest ;;
      profile)
        case "$rest" in *why=*) PROFILE_WHY=${rest#*why=} ;; *) die "$PLAN_FILE line $n: profile needs why=<reason>" 2 ;; esac
        PROFILE_ARGS=''
        for field in ${rest%%why=*}; do
          k=${field%%=*} v=${field#*=}
          case "$k" in
            harness|model|effort) PROFILE_ARGS="$PROFILE_ARGS --$k $v" ;;
            *) die "$PLAN_FILE line $n: unknown profile setting '$k'" 2 ;;
          esac
        done
        ;;
      job)
        name=${rest%% *}
        case "$name" in ''|*[!a-z0-9-]*|-*) die "$PLAN_FILE line $n: a job name is lowercase letters, digits and dashes" 2 ;; esac
        case " $JOB_NAMES " in *" $name "*) die "$PLAN_FILE line $n: job $name is named twice" 2 ;; esac
        JOB_NAMES="$JOB_NAMES $name"
        for field in ${rest#"$name"}; do
          k=${field%%=*} v=${field#*=}
          [ "$k" != "$field" ] || die "$PLAN_FILE line $n: '$field' is not key=value" 2
          case "$k" in
            kind|task|project|mode|yolo|base-branch|screen|nights|until|harness|model|effort)
              printf -v "$(job_var "$name" "$k")" '%s' "$v"
              ;;
            *) die "$PLAN_FILE line $n: unknown job setting '$k'" 2 ;;
          esac
        done
        check_job "$name" "$n"
        ;;
      *) die "$PLAN_FILE line $n: unknown setting '$key'" 2 ;;
    esac
  done < "$PLAN_FILE"
  minutes_of "$DAY_END" >/dev/null || die "$PLAN_FILE: day-end must be HH:MM" 2
  case "$WINDOW" in
    *-*)
      if ! minutes_of "${WINDOW%-*}" >/dev/null || ! minutes_of "${WINDOW#*-}" >/dev/null; then
        die "$PLAN_FILE: review-window must be HH:MM-HH:MM" 2
      fi
      ;;
    *) die "$PLAN_FILE: review-window must be HH:MM-HH:MM" 2 ;;
  esac
  [ -n "$PROFILE_ARGS" ] || die "$PLAN_FILE: a profile line is required" 2
  [ -n "$INTENT_NIGHT" ] || die "$PLAN_FILE: an intent-night line is required" 2
  [ -n "$INTENT_NOW" ] || die "$PLAN_FILE: an intent-now line is required" 2
}

check_job() {  # <job> <line number>
  local j=$1 at="$PLAN_FILE line $2" kind task
  kind=$(job_get "$j" kind) task=$(job_get "$j" task)
  case "$kind" in review|sync|scout) ;; *) die "$at: job $j needs kind=review, sync or scout" 2 ;; esac
  case "$task" in *'{night}'*) ;; *) die "$at: job $j needs task=<template with {night}>" 2 ;; esac
  [ -n "$(job_get "$j" project)" ] || die "$at: job $j needs project=" 2
  case "$kind:$(job_get "$j" mode)" in
    review:local-only|review:no-mistakes|sync:|sync:local-only|scout:) ;;
    *) die "$at: job $j: mode= is local-only or no-mistakes for a review, local-only or absent for a sync, and absent for a scout" 2 ;;
  esac
  case "$kind:$(job_get "$j" yolo)" in
    review:on|review:off|sync:on|sync:off|scout:) ;;
    *) die "$at: job $j: yolo=on|off is required for a review or sync and refused for a scout" 2 ;;
  esac
  case "$(job_get "$j" until)" in ''|[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) die "$at: job $j: until= is YYYY-MM-DD" 2 ;; esac
  [ -z "$(job_get "$j" screen)" ] || [ "$kind" = review ] || die "$at: job $j: screen= belongs to a review" 2
}

# --- the night --------------------------------------------------------------

NOW='' NIGHT='' NIGHT_DAY=''
PLACEHOLDERS='task night home data prev_task project landing copy marker line head head_full count commits screen_before screen_after screen_out words date time'

set_night() {  # uses NOW
  local end
  end=$(minutes_of "$DAY_END")
  NIGHT=$(fmt_epoch $((NOW - end * 60)) %Y%m%d)
  NIGHT_DAY=$(fmt_epoch $((NOW - end * 60)) %a | tr '[:upper:]' '[:lower:]')
}

in_window() {  # [<epoch>]: that time (default NOW) is in the review window
  local start end m at=${1:-$NOW}
  start=$(minutes_of "${WINDOW%-*}") end=$(minutes_of "${WINDOW#*-}")
  m=$(( 10#$(fmt_epoch "$at" %H) * 60 + 10#$(fmt_epoch "$at" %M) ))
  if [ "$start" -gt "$end" ]; then
    [ "$m" -ge "$start" ] || [ "$m" -lt "$end" ]
  else
    [ "$m" -ge "$start" ] && [ "$m" -lt "$end" ]
  fi
}

job_due() {  # <job>: due on this night
  local nights until
  nights=$(job_get "$1" nights) until=$(job_get "$1" until)
  if [ -n "$until" ] && [ "$NIGHT" -gt "${until//-/}" ]; then return 1; fi
  case "${nights:-all}" in
    all) return 0 ;;
    *) case ",$nights," in *",${NIGHT_DAY},"*) return 0 ;; *) return 1 ;; esac ;;
  esac
}

# --- the record -------------------------------------------------------------

RECORD=''
# The review range (<line>..<head>, full commits) of the review job being
# started, written with each of its lines; empty for every other line.
RANGE=''

record_line() {  # <job> <outcome> <task> <detail>
  [ "$DRY" -eq 0 ] || return 0
  mkdir -p "$NIGHTS_DIR" || die "cannot create $NIGHTS_DIR"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$NOW" "$1" "$2" "${3:--}" "$(printf '%s' "$4" | tr '\t\n' '  ')" "${RANGE:--}" >> "$RECORD" \
    || die "cannot write $RECORD"
}

# The job's newest line other than started-now:
# "<outcome>\t<task>\t<detail>\t<epoch>\t<range>".
record_state() {  # <job>
  [ -f "$RECORD" ] || return 0
  awk -F '\t' -v job="$1" '$2 == job && $3 != "started-now" { s = $3 "\t" $4 "\t" $5 "\t" $1 "\t" ($6 == "" ? "-" : $6) } END { if (s != "") print s }' "$RECORD"
}

# The newest review of exactly <range> for <job> on any night that is under
# way: started, started now, or deferred while its recorded start still waits
# (bin/fm-deferred-start.sh list) or has launched. A deferred start that was
# dropped never ran, so it does not count, and one that ran on another night
# counts only while its task record (state/<task>.meta) exists, so a review
# that ended without landing is started again on a later night. Prints
# "<outcome>\t<task>\t<night>", or nothing.
range_started() {  # <job> <range>
  local files=("$NIGHTS_DIR"/*.tsv) outcome task night found='' queued
  [ -f "${files[0]}" ] || return 0
  queued=$("$SCRIPT_DIR/fm-deferred-start.sh" list 2>/dev/null) || queued=''
  while IFS="$TAB" read -r outcome task night; do
    [ -n "$outcome" ] || continue
    if [ "$outcome" = deferred ] && [ ! -f "$DATA/$task/launch-brief.md" ]; then
      case "$NL$queued" in *"$NL$task: "*) ;; *) continue ;; esac
    elif [ "$night" != "$NIGHT" ] && [ ! -f "$STATE/$task.meta" ]; then
      continue
    fi
    found=$outcome$TAB$task$TAB$night
  done <<EOF
$(awk -F '\t' -v job="$1" -v range="$2" '
    $2 == job && $6 == range && ($3 == "started" || $3 == "started-now" || $3 == "deferred") {
      n = FILENAME; sub(/.*\//, "", n); sub(/\.tsv$/, "", n); print $3 "\t" $4 "\t" n
    }' "${files[@]}")
EOF
  [ -z "$found" ] || printf '%s\n' "$found"
}

night_noted() {
  [ -f "$RECORD" ] && awk -F '\t' '$2 == "*" && $3 == "noted" { f = 1 } END { exit !f }' "$RECORD"
}

# --- output -----------------------------------------------------------------

OPEN=0

say() {  # <outcome> <job> <task> <detail>
  local what
  case "$1" in
    started) what="started $2 as $3" ;;
    started-now) what="started $2 now as $3" ;;
    deferred) what="deferred $2 ($3): it starts by itself when there is room" ;;
    skipped) what="skipped $2" ;;
    refused) what="refused $2" ;;
    noted) what="noted $2" ;;
    failed) what="FAILED $2${3:+ ($3)}"; OPEN=1 ;;
    waiting) what="WAITING FOR FIRSTMATE $2"; OPEN=1 ;;
    would) what="would start $2 as $3" ;;
    already) what="already $2 tonight as $3" ;;
  esac
  printf '%s%s\n' "$what" "${4:+: $4}"
}

settle() {  # <outcome> <job> <task> <detail>
  say "$@"
  case "$1" in would|already) return 0 ;; esac
  record_line "$2" "$1" "$3" "$4"
}

# A review started or deferred tonight keeps that line as its answer: a later
# call that would refuse, skip or fail before starting anything says so
# without recording over it. <held> is the review's record_state, or empty.
settle_review() {  # <held> <outcome> <job> <detail>
  if [ -n "$1" ]; then
    say already "$3 ${1%%"$TAB"*}" "$(printf '%s' "$1" | cut -f2)" "$2 now: $4"
    return 0
  fi
  settle "$2" "$3" - "$4"
}

# --- briefs -----------------------------------------------------------------

brief_section() {  # <file> <heading>: the section's text
  awk -v want="$2" '
    /^## / { on = ($0 == want); next }
    on { print }' "$1" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed -e '/./,$!d'
}

# Fill placeholders from the PH_* variables and keep conditional lines. The
# text is read once, left to right, so a value put in (a commit subject, the
# captain's words) is never read again as a placeholder.
fill() {  # <text>: filled text on stdout, or exit 1 naming what is left
  local text=$1 rest='' out='' line key value re='\{([a-z_]*)\}'
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '[screen] '*) [ -n "${PH_screen_out:-}" ] || continue; line=${line#'[screen] '} ;;
      '[prev] '*) [ -n "${PH_prev_task:-}" ] || continue; line=${line#'[prev] '} ;;
    esac
    rest="$rest$line$NL"
  done <<EOF
$text
EOF
  while [[ $rest =~ $re ]]; do
    key=${BASH_REMATCH[1]}
    case " $PLACEHOLDERS " in
      *" $key "*) ;;
      *) printf 'the placeholder {%s} is unknown\n' "$key"; return 1 ;;
    esac
    value=PH_$key
    [ -n "${!value+set}" ] || { printf 'the placeholder {%s} has no value for this job\n' "$key"; return 1; }
    out=$out${rest%%"{$key}"*}${!value}
    rest=${rest#*"{$key}"}
  done
  out=$out$rest
  printf '%s' "${out%"$NL"}"
}

# The newest launched task of a template other than <exclude>.
prev_task() {  # <template> <exclude>
  local f newest=''
  for f in "$DATA/${1%%'{night}'*}"*"${1#*'{night}'}"/launch-brief.md; do
    [ -f "$f" ] || continue
    [ "$(basename "$(dirname "$f")")" != "$2" ] || continue
    [ -z "$newest" ] || [ "$f" -nt "$newest" ] || continue
    newest=$f
  done
  [ -z "$newest" ] || basename "$(dirname "$newest")"
}

# A free task id for a job: its template's id, or the first free suffix.
# Prints the id; a failed start of this job tonight keeps its own id.
pick_id() {  # <job>
  local base id s state
  base=$(job_get "$1" task)
  base=${base//'{night}'/$NIGHT}
  state=$(record_state "$1")
  if [ "${state%%"$TAB"*}" = failed ]; then
    id=$(printf '%s' "$state" | cut -f2)
    if [ -n "$id" ] && [ "$id" != - ] && [ ! -e "$STATE/$id.meta" ]; then
      [ "$DRY" -eq 1 ] || rm -f "$DATA/$id/brief.md" "$DATA/$id/dispatch-resolution.json"
      printf '%s' "$id"
      return 0
    fi
  fi
  for s in '' b c d e f g h; do
    id=$base$s
    [ -e "$DATA/$id" ] || [ -e "$STATE/$id.meta" ] || { printf '%s' "$id"; return 0; }
  done
  return 1
}

project_dir() {  # <setting>
  case "$1" in
    /*) printf '%s' "$1" ;;
    .) printf '%s' "$FM_HOME" ;;
    *) printf '%s' "$FM_HOME/$1" ;;
  esac
}

# --- one job ----------------------------------------------------------------

DRY=0 NOW_MODE=0 WORDS='' SCRATCH=''
NOTES='' SKIPS=''

opt_for() {  # <list> <job>: the text given for the job, or exit 1
  local item
  while IFS= read -r item; do
    [ -n "$item" ] || continue
    [ "${item%%=*}" = "$2" ] && { printf '%s' "${item#*=}"; return 0; }
  done <<EOF
$1
EOF
  return 1
}

# shellcheck disable=SC2034 # the PH_* placeholders are read by fill through ${!name}
start_job() {  # <job>
  local j=$1 kind state id dir repo p mode yolo base screen spec intent \
    brief_file brief brief_args=() spawn_args=() rc log out text why note='' note_text err started \
    held='' outcome task night RANGE=''
  kind=$(job_get "$j" kind)
  if why=$(opt_for "$SKIPS" "$j"); then
    settle noted "$j" - "$why"
    return 0
  fi
  state=$(record_state "$j")
  # A review is identified by the range it reviews (below), so a started or
  # deferred line answers it only for that range; a note, and a start
  # recorded with no range, answer the night.
  if [ "$NOW_MODE" -eq 0 ]; then
    case "${state%%"$TAB"*}:$kind:$(printf '%s' "$state" | cut -f5)" in
      started:review:*[!-]*|deferred:review:*[!-]*) ;;
      started:*|deferred:*|noted:*)
        say already "$j ${state%%"$TAB"*}" "$(printf '%s' "$state" | cut -f2)" "$(printf '%s' "$state" | cut -f3)"
        return 0
        ;;
    esac
  fi
  # Placeholders every job has.
  PH_home=$FM_HOME PH_night=$NIGHT PH_words=$WORDS
  PH_date=$(fmt_epoch "$NOW" '%-d %b') PH_time=$(fmt_epoch "$NOW" %H:%M)
  unset PH_project PH_landing PH_copy PH_marker PH_line PH_head PH_head_full PH_count PH_commits \
    PH_screen_before PH_screen_after PH_screen_out
  mode=$(job_get "$j" mode) yolo=$(job_get "$j" yolo) base=$(job_get "$j" base-branch)
  if [ "$kind" = review ]; then
    case "${state%%"$TAB"*}" in started|deferred) held=$state ;; esac
    if [ "$NOW_MODE" -eq 0 ] && ! in_window; then
      settle_review "$held" refused "$j" "outside the review window $WINDOW: a review not started by ${WINDOW#*-} waits for the next night"
      return 0
    fi
    out=$("$SCRIPT_DIR/fm-reviewed-line.sh" pending "$(job_get "$j" project)" 2>&1) || {
      settle_review "$held" failed "$j" "the reviewed line could not be read: $out"
      return 0
    }
    case "$out" in
      *' refused='*) settle_review "$held" refused "$j" "${out#* refused=}"; return 0 ;;
    esac
    for p in $out; do
      case "$p" in
        project=*) PH_project=${p#*=} ;;
        landing=*) PH_landing=${p#*=} ;;
        copy=*) PH_copy=${p#*=} ;;
        marker=*) PH_marker=${p#*=} ;;
        line=*) PH_line=${p#*=} ;;
        head=*) PH_head_full=${p#*=} ;;
      esac
    done
    if [ "$PH_line" = "$PH_head_full" ]; then
      settle_review "$held" skipped "$j" "nothing landed since the reviewed line (${PH_line:0:10})"
      return 0
    fi
    RANGE=$PH_line..$PH_head_full
    if [ "$NOW_MODE" -eq 0 ] && started=$(range_started "$j" "$RANGE") && [ -n "$started" ]; then
      IFS="$TAB" read -r outcome task night <<<"$started"
      if [ "$night" = "$NIGHT" ] && [ "$outcome" != started-now ]; then
        say already "$j $outcome" "$task" "the same range ${PH_line:0:10}..${PH_head_full:0:10}"
      else
        settle_review "$held" skipped "$j" "the same range ${PH_line:0:10}..${PH_head_full:0:10} is already under review as $task ($outcome, night $night)"
      fi
      return 0
    fi
    PH_head=${PH_head_full:0:10}
    PH_line=${PH_line:0:10}
    PH_commits=$(git -C "$PH_landing" log --first-parent --abbrev=10 --format='%h %s' "$PH_line..$PH_head_full" | cut -c1-110)
    PH_count=$(printf '%s\n' "$PH_commits" | grep -c .)
    dir=$PH_landing repo=$PH_project
    screen=$(job_get "$j" screen)
    if [ -n "$screen" ]; then
      rc=0
      if [ "$DRY" -eq 1 ]; then
        out=$("$SCRIPT_DIR/fm-screen-check.sh" nightly plan "$screen" --dry-run 2>&1) || rc=$?
      else
        out=$("$SCRIPT_DIR/fm-screen-check.sh" nightly plan "$screen" 2>&1) || rc=$?
      fi
      case "$rc" in
        0)
          PH_screen_before=$(printf '%s\n' "$out" | sed -n 's/^before=//p')
          PH_screen_after=$(printf '%s\n' "$out" | sed -n 's/^after=//p')
          PH_screen_out=$(printf '%s\n' "$out" | sed -n 's/^out=//p')
          note="screen check $(printf '%.10s..%.10s' "$PH_screen_before" "$PH_screen_after")"
          ;;
        3) note="no screen check: nothing landed on the phone's range" ;;
        *) note="the screen check could not be planned: $(printf '%s' "$out" | tail -1)" ;;
      esac
    fi
  else
    dir=$(project_dir "$(job_get "$j" project)")
    [ -d "$dir" ] || { settle failed "$j" - "no project directory $dir"; return 0; }
    repo=$(basename "$dir")
  fi
  id=$(pick_id "$j") || { settle failed "$j" - "no free task id for its template"; return 0; }
  PH_task=$id PH_data=$DATA/$id
  PH_prev_task=$(prev_task "$(job_get "$j" task)" "$id")
  [ -n "$PH_prev_task" ] || unset PH_prev_task

  brief_file="$BRIEFS_DIR/$j.md"
  [ -r "$brief_file" ] || { settle failed "$j" - "no brief file $brief_file"; return 0; }
  if [ "$NOW_MODE" -eq 1 ]; then intent=$INTENT_NOW; else intent=$INTENT_NIGHT; fi
  text="$intent$NL$NL$(brief_section "$brief_file" "## Captain's intent")"
  intent=$(fill "$text") || { settle failed "$j" - "$brief_file: $intent"; return 0; }
  text=$(brief_section "$brief_file" "## Firstmate spec")
  if [ "$kind" = review ] && [ -r "$BRIEFS_DIR/review-tail.md" ]; then
    text="$text$NL$NL$(cat "$BRIEFS_DIR/review-tail.md")"
  fi
  if note_text=$(opt_for "$NOTES" "$j"); then text="$text$NL$NL$note_text"; fi
  spec=$(fill "$text") || { settle failed "$j" - "$brief_file: $spec"; return 0; }

  case "$kind" in
    review)
      brief_args=(--mode "$mode")
      [ "$mode" != no-mistakes ] || brief_args+=(--nightly-review)
      ;;
    sync) mode=local-only; brief_args=(--mode local-only) ;;
    scout) brief_args=(--scout) ;;
  esac
  [ -z "$base" ] || brief_args+=(--base-branch "$base")
  [ "$kind" = scout ] || brief_args+=(--project "$dir")
  err=$(FM_DATA_OVERRIDE="$BRIEF_DATA" "$SCRIPT_DIR/fm-brief.sh" "$id" "$repo" "${brief_args[@]}" 2>&1 >/dev/null) || {
    settle failed "$j" "$id" "fm-brief.sh refused: $(printf '%s' "$err" | tail -1)"
    return 0
  }
  brief="$BRIEF_DATA/$id/brief.md"
  out=$(cat "$brief")
  out=${out//'{TASK}'/$intent}
  out=${out//'{FIRSTMATE_SPEC}'/$spec}
  if ! printf '%s\n' "$out" > "$brief.tmp" || ! mv "$brief.tmp" "$brief"; then
    settle failed "$j" "$id" "cannot write $brief"
    return 0
  fi
  FM_DATA_OVERRIDE="$BRIEF_DATA" "$SCRIPT_DIR/fm-dispatch-resolve.sh" "$brief" --project "$repo" >/dev/null 2>&1 || true
  [ -f "$BRIEF_DATA/$id/dispatch-resolution.json" ] || { settle failed "$j" "$id" "no dispatch record was written for $brief"; return 0; }

  spawn_args=("$id" "$dir")
  case "$kind" in
    review|sync) spawn_args+=(--mode "$mode" --yolo "$yolo") ;;
    scout) spawn_args+=(--scout) ;;
  esac
  # shellcheck disable=SC2086 # the profile's settings are single words
  set -- $PROFILE_ARGS
  local h m e
  h=$(job_get "$j" harness) m=$(job_get "$j" model) e=$(job_get "$j" effort)
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --harness) [ -n "$h" ] || h=$2 ;;
      --model) [ -n "$m" ] || m=$2 ;;
      --effort) [ -n "$e" ] || e=$2 ;;
    esac
    shift 2
  done
  spawn_args+=(--harness "$h")
  [ -z "$m" ] || spawn_args+=(--model "$m")
  [ -z "$e" ] || spawn_args+=(--effort "$e")
  spawn_args+=(--dispatch-override "$PROFILE_WHY" --upkeep)
  [ -z "$base" ] || spawn_args+=(--base-branch "$base")
  case "$kind" in
    review)
      spawn_args+=(--nightly-review)
      [ "$NOW_MODE" -eq 1 ] || spawn_args+=(--start-by "${WINDOW#*-}")
      ;;
    sync) spawn_args+=(--upstream-sync) ;;
  esac
  [ "$kind" != review ] || note="${PH_count} commits ${PH_line}..${PH_head}${note:+; $note}"

  if [ "$DRY" -eq 1 ]; then
    say would "$j" "$id" "${note:+$note; }brief $brief"
    printf '  (cd %q && %q' "$FM_HOME" "$SCRIPT_DIR/fm-spawn.sh"
    printf ' %q' "${spawn_args[@]}"
    printf ')\n'
    return 0
  fi
  log="$DATA/$id/night-start.log"
  rc=0
  (cd "$FM_HOME" && "$SCRIPT_DIR/fm-spawn.sh" "${spawn_args[@]}") > "$log" 2>&1 || rc=$?
  case "$rc" in
    0) if [ "$NOW_MODE" -eq 1 ]; then settle started-now "$j" "$id" "$note"; else settle started "$j" "$id" "$note"; fi ;;
    75|76) settle deferred "$j" "$id" "$(grep -m1 '^deferred' "$log" || tail -1 "$log")" ;;
    *) settle failed "$j" "$id" "fm-spawn.sh exited $rc: $(tail -1 "$log") (log $log)" ;;
  esac
}

# Every configured reviewed line has a review job, or the night says so.
check_review_coverage() {
  local projects name j found out rc=0
  out=$("$SCRIPT_DIR/fm-reviewed-line.sh" pending 2>&1) || rc=$?
  projects=$(printf '%s\n' "$out" | sed -n 's/^project=\([^ ]*\).*/\1/p')
  if [ "$rc" -ne 0 ] && [ -z "$projects" ]; then
    settle failed review:coverage - "the reviewed lines could not be listed (bin/fm-reviewed-line.sh pending exited $rc): $(printf '%s\n' "$out" | tail -1)"
    return 0
  fi
  for name in $projects; do
    found=0
    for j in $JOB_NAMES; do
      [ "$(job_get "$j" kind)" = review ] && [ "$(job_get "$j" project)" = "$name" ] && job_due "$j" && found=1
    done
    [ "$found" -eq 1 ] && continue
    case "$(record_state "review:$name")" in noted*) continue ;; esac
    settle waiting "review:$name" - "$name has a reviewed line (config/reviewed-line) but no review job due tonight in $PLAN_FILE: add one, or note why not"
  done
}

start_bedtime_items() {
  local snapshot items item reason entries line state rc out
  # shellcheck source=bin/fm-hold-count-lib.sh
  . "$SCRIPT_DIR/fm-hold-count-lib.sh"
  snapshot=$("$SCRIPT_DIR/fm-fleet-snapshot.sh" --json --contribution-input 2>/dev/null) || {
    settle failed bedtime - "the backlog could not be read (bin/fm-fleet-snapshot.sh)"
    return 0
  }
  items=$(printf '%s' "$snapshot" | fm_hold_counts | awk -F '\t' '$1 == "bedtime" && $2 == $3 { print $3 }' | awk '!seen[$0]++')
  entries=$("$SCRIPT_DIR/fm-deferred-start.sh" list 2>/dev/null)
  for item in $items; do
    state=$(record_state "bedtime:$item")
    case "${state%%"$TAB"*}" in
      started|deferred|noted)
        say already "bedtime:$item ${state%%"$TAB"*}" "$(printf '%s' "$state" | cut -f2)" ""
        continue
        ;;
    esac
    reason=$(printf '%s' "$snapshot" | jq -r --arg id "$item" '.backlog.records[] | select(.id == $id) | .hold_reason // ""' | head -1)
    line=$(printf '%s\n' "$entries" | grep -m1 "^$item: " || true)
    if [ -z "$line" ]; then
      settle waiting "bedtime:$item" - "no recorded start (bin/fm-night.sh queue); its hold says: $reason"
      continue
    fi
    if [ "$DRY" -eq 1 ]; then
      say would "bedtime:$item" "$item" "clear its hold and run its recorded start: ${line#*: fm-spawn.sh}"
      continue
    fi
    out=$("$SCRIPT_DIR/fm-tasks-axi.sh" unhold "$item" 2>&1) || {
      settle failed "bedtime:$item" "$item" "its hold could not be cleared: $(printf '%s' "$out" | tail -1)"
      continue
    }
    rc=0
    out=$(cd "$FM_HOME" && "$SCRIPT_DIR/fm-deferred-start.sh" run "$item" 2>&1) || rc=$?
    case "$rc" in
      0) settle started "bedtime:$item" "$item" "" ;;
      75) settle deferred "bedtime:$item" "$item" "$(printf '%s\n' "$out" | grep -m1 '^deferred' || printf '%s' "$out" | tail -1)" ;;
      *) settle failed "bedtime:$item" "$item" "its recorded start exited $rc: $(printf '%s' "$out" | tail -1)" ;;
    esac
  done
}

LOCK=''

release_lock() {
  [ -z "$LOCK" ] || rm -rf "$LOCK"
}

take_lock() {
  LOCK="$STATE/night.lock"
  mkdir -p "$STATE" || die "cannot create $STATE"
  if ! mkdir "$LOCK" 2>/dev/null; then
    local pid
    pid=$(cat "$LOCK/pid" 2>/dev/null)
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      LOCK=''
      die "another night start is running (pid $pid)"
    fi
    rm -rf "$LOCK"
    mkdir "$LOCK" 2>/dev/null || { LOCK=''; die "cannot take $STATE/night.lock"; }
  fi
  printf '%s\n' "$$" > "$LOCK/pid"
  trap release_lock EXIT
}

cmd_start() {
  local words_file='' at='' only='' j any=0 want
  WORDS=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --words-file) [ "$#" -ge 2 ] || die "--words-file needs a file" 2; words_file=$2; shift 2 ;;
      --words) [ "$#" -ge 2 ] || die "--words needs text" 2; WORDS=$2; shift 2 ;;
      --only) [ "$#" -ge 2 ] || die "--only needs a job" 2; only="$only $2"; shift 2 ;;
      --note) [ "$#" -ge 2 ] && [ "${2#*=}" != "$2" ] || die "--note needs <job>=<text>" 2; NOTES="$NOTES$2$NL"; shift 2 ;;
      --skip) [ "$#" -ge 2 ] && [ "${2#*=}" != "$2" ] || die "--skip needs <job>=<reason>" 2; SKIPS="$SKIPS$2$NL"; shift 2 ;;
      --now) NOW_MODE=1; shift ;;
      --dry-run) DRY=1; shift ;;
      --at) [ "$#" -ge 2 ] || die "--at needs a time" 2; at=$2; shift 2 ;;
      *) die "unknown start argument '$1'" 2 ;;
    esac
  done
  if [ -n "$words_file" ]; then
    [ -r "$words_file" ] || die "cannot read $words_file" 2
    WORDS=$(cat "$words_file")
  fi
  WORDS=$(printf '%s' "$WORDS" | tr '\n' ' ' | sed -e 's/^ *//' -e 's/ *$//')
  [ -n "$WORDS" ] || die "start needs the captain's words (--words-file or --words)" 2
  [ -z "$at" ] || [ "$DRY" -eq 1 ] || die "--at replays a past night and needs --dry-run" 2
  [ "$NOW_MODE" -eq 0 ] || [ -n "$only" ] || die "--now names the review jobs to start now with --only" 2
  load_plan
  for want in $only; do
    case "$want" in bedtime) continue ;; esac
    case " $JOB_NAMES " in *" $want "*) ;; *) die "--only names no job of the night plan: $want" 2 ;; esac
    [ "$NOW_MODE" -eq 0 ] || [ "$(job_get "$want" kind)" = review ] || die "--now starts review jobs only; $want is a $(job_get "$want" kind)" 2
  done
  if [ -n "$at" ]; then
    NOW=$(parse_at "$at") || die "--at takes an epoch or YYYY-MM-DDTHH:MM" 2
  else
    NOW=${FM_NIGHT_NOW:-$(date +%s)}
  fi
  set_night
  RECORD="$NIGHTS_DIR/$NIGHT.tsv"
  if [ "$DRY" -eq 1 ]; then
    SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/fm-night-dry.XXXXXX") || die "no scratch directory"
    BRIEF_DATA=$SCRATCH
    printf 'DRY RUN: nothing is started or recorded; briefs are written under %s\n' "$SCRATCH"
  else
    BRIEF_DATA=$DATA
    take_lock
  fi
  printf 'night %s (%s), %s; reviews may start %s\n' "$NIGHT" "$(fmt_epoch "$NOW" '%a %-d %b %H:%M')" \
    "$([ "$NOW_MODE" -eq 1 ] && printf 'review and deploy now' || printf 'bedtime')" \
    "$([ "$NOW_MODE" -eq 1 ] && printf 'now' || printf 'within %s' "$WINDOW")"
  if [ "$NOW_MODE" -eq 0 ] && night_noted; then
    say already "the night" - "$(awk -F '\t' '$2 == "*" && $3 == "noted" { d = $5 } END { print d }' "$RECORD")"
  fi
  for j in $JOB_NAMES; do
    [ -z "$only" ] || case " $only " in *" $j "*) ;; *) continue ;; esac
    job_due "$j" || continue
    any=1
    start_job "$j"
  done
  if [ "$NOW_MODE" -eq 0 ]; then
    [ -n "$only" ] || check_review_coverage
    { [ -z "$only" ] || case " $only " in *' bedtime '*) true ;; *) false ;; esac; } && start_bedtime_items
  fi
  [ "$any" -eq 1 ] || [ -n "$only" ] || printf 'no job of the night plan is due on night %s\n' "$NIGHT"
  [ "$DRY" -eq 1 ] || printf 'record: %s\n' "$RECORD"
  [ "$OPEN" -eq 0 ] || return 1
  return 0
}

cmd_queue() {
  local item=${1:-} reason='' out
  [ -n "$item" ] || die "queue needs an item" 2
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --reason) [ "$#" -ge 2 ] || die "--reason needs text" 2; reason=$2; shift 2 ;;
      --) shift; break ;;
      *) die "unknown queue argument '$1'" 2 ;;
    esac
  done
  [ -n "$reason" ] || die "queue needs --reason" 2
  [ "${1:-}" = "$item" ] || die "the spawn arguments after -- must start with the task id $item" 2
  out=$("$SCRIPT_DIR/fm-tasks-axi.sh" hold "$item" --kind future --reason "At bedtime: $reason" 2>&1) \
    || die "the hold was refused: $out"
  "$SCRIPT_DIR/fm-deferred-start.sh" record "$item" --cwd "$FM_HOME" --reason "At bedtime: $reason" -- "$@" \
    || die "the start could not be recorded; $item is held At bedtime with no recorded start"
  printf 'queued %s for bedtime: held "At bedtime: %s", its start recorded\n' "$item" "$reason"
}

cmd_note() {
  local job=${1:-} task='' reason=''
  [ -n "$job" ] || die "note needs a job or --night" 2
  shift
  [ "$job" != --night ] || job='*'
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --started) [ "$#" -ge 2 ] || die "--started needs a task" 2; task=$2; shift 2 ;;
      --reason) [ "$#" -ge 2 ] || die "--reason needs text" 2; reason=$2; shift 2 ;;
      *) die "unknown note argument '$1'" 2 ;;
    esac
  done
  { [ -n "$task" ] && [ -z "$reason" ]; } || { [ -z "$task" ] && [ -n "$reason" ]; } \
    || die "note takes one of --started <task> or --reason <text>" 2
  [ "$job" != '*' ] || [ -n "$reason" ] || die "a note for the whole night is a --reason" 2
  load_plan
  NOW=${FM_NIGHT_NOW:-$(date +%s)}
  set_night
  RECORD="$NIGHTS_DIR/$NIGHT.tsv"
  if [ -n "$task" ]; then
    record_line "$job" started "$task" "started by firstmate"
    printf 'noted: %s started as %s on night %s\n' "$job" "$task" "$NIGHT"
  else
    record_line "$job" noted - "$reason"
    printf 'noted: %s on night %s: %s\n' "$job" "$NIGHT" "$reason"
  fi
}

cmd_check() {
  local j state open='' jobs since=''
  case "$#:${1:-}" in
    0:) ;;
    2:--since) case "$2" in ''|*[!0-9]*) die "--since takes an epoch" 2 ;; esac; since=$2 ;;
    *) die "check takes only --since <epoch>" 2 ;;
  esac
  load_plan
  NOW=${FM_NIGHT_NOW:-$(date +%s)}
  [ -z "$since" ] || in_window "$since" || return 0
  set_night
  RECORD="$NIGHTS_DIR/$NIGHT.tsv"
  if [ ! -f "$RECORD" ]; then
    printf "the night routine has not started for night %s: run %s start --words-file <the goodnight words>, or record why there is none tonight with %s note --night --reason '<why>'.\n" \
      "$NIGHT" "$SCRIPT_DIR/fm-night.sh" "$SCRIPT_DIR/fm-night.sh"
    return 3
  fi
  night_noted && return 0
  jobs=''
  for j in $JOB_NAMES; do job_due "$j" && jobs="$jobs $j"; done
  jobs="$jobs $(awk -F '\t' '$2 ~ /^(bedtime|review):/ && !seen[$2]++ { printf "%s ", $2 }' "$RECORD")"
  for j in $jobs; do
    state=$(record_state "$j")
    case "${state%%"$TAB"*}" in
      started|deferred|noted) ;;
      skipped|refused) in_window "$(printf '%s' "$state" | cut -f4)" || open="${open:+$open; }$j (not started tonight: its ${state%%"$TAB"*} line is from the day)" ;;
      '') open="${open:+$open; }$j (not started)" ;;
      *) open="${open:+$open; }$j (${state%%"$TAB"*}: $(printf '%s' "$state" | cut -f3 | cut -c1-120))" ;;
    esac
  done
  [ -n "$open" ] || return 0
  printf "the bedtime turn cannot end yet: night %s has planned starts with no started task and no stated reason: %s. Run %s start --words-file <the goodnight words> again (it starts only what is missing), or record each with %s note <job> --started <task> | --reason '<why>'.\n" \
    "$NIGHT" "$open" "$SCRIPT_DIR/fm-night.sh" "$SCRIPT_DIR/fm-night.sh"
  return 3
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  start|queue|note|check) ;;
  *) usage >&2; exit 2 ;;
esac
command -v jq >/dev/null 2>&1 || die "jq is required" 2
sub=$1
shift
"cmd_$sub" "$@"
