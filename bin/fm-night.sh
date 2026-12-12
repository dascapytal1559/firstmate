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
#          profile with its stated reason as --dispatch-override. Where the
#          home's backlog applies (bin/fm-backlog-transition-lib.sh), the
#          task's item is filed first when it has none, because fm-spawn
#          refuses a task without one; a failed start's item stays queued, and
#          the retry uses it. A spawn that
#          launches is `started`; one bin/fm-spawn.sh defers (exit 75 or 76)
#          is `deferred`, already recorded to start by itself; any other exit
#          is `failed`, with the log named. A start that failed after its
#          terminal window opened can leave that window open to be inspected
#          (a Claude start on tmux does); the retry then fails too, saying the
#          window already exists, until someone closes it.
#          A bedtime item whose start is recorded (`queue` below) has its hold
#          cleared and is run through bin/fm-deferred-start.sh run; one with
#          no recorded start is `waiting`, printed with its hold reason, for
#          firstmate to start by hand and `note`. An item whose start failed
#          tonight is tried again by the next call, its hold already cleared.
#          When the backlog cannot be read, `bedtime` itself is `failed`.
#          A project with a reviewed line and no review job of the plan due
#          tonight is `waiting` too (review:<project>), and one whose
#          reviewed-line entry cannot be read is `failed` (review:<project>),
#          so a project cannot silently drop out of the night. A later call
#          that finds that project covered, the reviewed lines listed
#          (review:coverage), or the backlog read (bedtime) records the open
#          line it answers as `settled`.
#          Idempotent per night: a job already started, deferred or noted
#          tonight is not started again, so a second call starts only what is
#          missing; a skip or refusal is decided afresh at each call.
#          --only limits the call to the named jobs (`bedtime` names every
#          bedtime item). --note appends firstmate's text for tonight to that
#          job's Firstmate spec, as written (no placeholder in it is filled);
#          the text may run over several lines. --skip records firstmate's
#          reason for not starting that job tonight (`noted`) instead of
#          starting it. Either may be given more than once for a job, every
#          text kept in order, and each must name a job of the night plan.
#          --now is the captain's "review and deploy now" for named review
#          jobs (with --only), at any time: no window, no start-by, and every
#          outcome is recorded with `-now` after it (`started-now`,
#          `deferred-now`, ...), which never counts as that night's.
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
# 10th; when the review window runs past day-end, the night ends at the
# window's end instead, so every start inside one window belongs to one night;
# a job's task id is its template with {night} as YYYYMMDD. An id a task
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
# job's template that was launched). A placeholder unknown or with no value
# for the job refuses it; every placeholder is filled in one pass, so text a
# placeholder inserts (a commit subject, the captain's words) is never read
# for placeholders.
#
# Record: <data>/nights/<night>.tsv (data/ of FM_HOME, or FM_DATA_OVERRIDE),
# one tab-separated line per outcome, never rewritten:
#   <epoch> <job> <outcome> <task or -> <detail>
# outcome: started deferred skipped refused noted settled (answered) | failed
# waiting (open), each with `-now` after it for a "now" review, never the night's. A
# job's newest line without `-now` is its state for the night, and its newest
# line with it is its state for a "now" review.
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

DAY_END=06:00 NIGHT_END='' WINDOW='' PROFILE_ARGS='' PROFILE_WHY='' INTENT_NIGHT='' INTENT_NOW=''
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
  local d s e
  d=$(minutes_of "$DAY_END") s=$(minutes_of "${WINDOW%-*}") e=$(minutes_of "${WINDOW#*-}")
  NIGHT_END=$d
  if { [ "$s" -lt "$e" ] && [ "$d" -gt "$s" ] && [ "$d" -lt "$e" ]; } \
    || { [ "$s" -gt "$e" ] && { [ "$d" -gt "$s" ] || [ "$d" -lt "$e" ]; }; }; then
    NIGHT_END=$e
  fi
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

set_night() {  # uses NOW
  NIGHT=$(fmt_epoch $((NOW - NIGHT_END * 60)) %Y%m%d)
  NIGHT_DAY=$(fmt_epoch $((NOW - NIGHT_END * 60)) %a | tr '[:upper:]' '[:lower:]')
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

record_line() {  # <job> <outcome> <task> <detail>
  [ "$DRY" -eq 0 ] || return 0
  mkdir -p "$NIGHTS_DIR" || die "cannot create $NIGHTS_DIR"
  printf '%s\t%s\t%s%s\t%s\t%s\n' "$NOW" "$1" "$2" "$([ "$NOW_MODE" -eq 0 ] || printf -- -now)" "${3:--}" "$(printf '%s' "$4" | tr '\t\n' '  ')" >> "$RECORD" \
    || die "cannot write $RECORD"
}

# The job's newest line of this call's mode (a "now" review's lines carry
# -now, the night's do not): "<outcome>\t<task>\t<detail>\t<epoch>".
record_state() {  # <job>
  [ -f "$RECORD" ] || return 0
  awk -F '\t' -v job="$1" -v now="$NOW_MODE" '
    $2 == job && (($3 ~ /-now$/) == (now == 1)) { o = $3; sub(/-now$/, "", o); s = o "\t" $4 "\t" $5 "\t" $1 }
    END { if (s != "") print s }' "$RECORD"
}

night_noted() {
  [ -f "$RECORD" ] && awk -F '\t' '$2 == "*" && $3 == "noted" { f = 1 } END { exit !f }' "$RECORD"
}

# --- output -----------------------------------------------------------------

OPEN=0

say() {  # <outcome> <job> <task> <detail>
  local what
  case "$1" in
    started) what="started $2$([ "$NOW_MODE" -eq 0 ] || printf ' now') as $3" ;;
    deferred) what="deferred $2 ($3): it starts by itself when there is room" ;;
    skipped) what="skipped $2" ;;
    refused) what="refused $2" ;;
    noted) what="noted $2" ;;
    settled) what="settled $2" ;;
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

# Answer a line an earlier call left open, when this call proves it good.
settle_open() {  # <job> <detail>
  [ "$DRY" -eq 0 ] || return 0
  case "$(record_state "$1")" in
    failed*|waiting*) settle settled "$1" - "$2" ;;
  esac
}

# --- briefs -----------------------------------------------------------------

brief_section() {  # <file> <heading>: the section's text
  awk -v want="$2" '
    /^## / { on = ($0 == want); next }
    on { print }' "$1" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed -e '/./,$!d'
}

PLACEHOLDERS=' task night home data prev_task project landing copy marker line head head_full count commits screen_before screen_after screen_out words date time '

# Fill placeholders from the PH_* variables and keep conditional lines.
fill() {  # <text>: filled text on stdout, or exit 1 naming what is left
  local text=$1 out='' line key value rest filled=''
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '[screen] '*) [ -n "${PH_screen_out:-}" ] || continue; line=${line#'[screen] '} ;;
      '[prev] '*) [ -n "${PH_prev_task:-}" ] || continue; line=${line#'[prev] '} ;;
    esac
    out="$out$line$NL"
  done <<EOF
$text
EOF
  for key in $(printf '%s' "$out" | grep -o '{[a-z_]*}' | tr -d '{}' | awk '!seen[$0]++'); do
    case "$PLACEHOLDERS" in *" $key "*) ;; *) printf 'the placeholder {%s} is unknown\n' "$key"; return 1 ;; esac
    value=PH_$key
    [ -n "${!value+set}" ] || { printf 'the placeholder {%s} has no value for this job\n' "$key"; return 1; }
  done
  rest=$out
  while :; do
    case "$rest" in *'{'*) ;; *) break ;; esac
    filled="$filled${rest%%'{'*}"
    rest=${rest#*'{'}
    key=${rest%%'}'*}
    [ "$key" != "$rest" ] || key=''
    case "$key" in
      ''|*[!a-z_]*) ;;
      *)
        case "$PLACEHOLDERS" in
          *" $key "*)
            value=PH_$key
            filled="$filled${!value}"
            rest=${rest#*'}'}
            continue
            ;;
        esac
        ;;
    esac
    filled="$filled{"
  done
  out="$filled$rest"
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
OPTS=()

opt_for() {  # <note|skip> <job>: every text given for the job, or exit 1
  local item out='' rc=1
  for item in ${OPTS[@]+"${OPTS[@]}"}; do
    case "$item" in
      "$1 $2="*) out="$out${out:+$NL$NL}${item#*=}"; rc=0 ;;
    esac
  done
  printf '%s' "$out"
  return "$rc"
}

# File the task's backlog item when this home's backlog applies and has none;
# exit 1 with the reason when it cannot be filed. A backlog that cannot be read
# is left to fm-spawn.sh, which refuses the start and says why.
file_backlog_item() {  # <task> <ship|scout> <project name> <title>
  local out
  # shellcheck source=bin/fm-tasks-axi-lib.sh
  . "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
  # shellcheck source=bin/fm-backlog-transition-lib.sh
  . "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
  fm_backlog_transition_applies "$CONFIG" "$DATA" "$2" || return 0
  ! fm_backlog_row_probe "$DATA" "$1" || return 0
  [ "$FM_BACKLOG_ROW_RESULT" = not_found ] || return 0
  out=$("$SCRIPT_DIR/fm-tasks-axi.sh" add "$1" "$4" --kind "$2" --repo "$3" 2>&1) && return 0
  printf '%s' "$out" | head -1
  return 1
}

# shellcheck disable=SC2034 # the PH_* placeholders are read by fill through ${!name}
start_job() {  # <job>
  local j=$1 kind state id dir repo p mode yolo base screen spec intent \
    brief_file brief brief_args=() spawn_args=() rc log out text why note='' note_text err
  kind=$(job_get "$j" kind)
  if why=$(opt_for skip "$j"); then
    settle noted "$j" - "$why"
    return 0
  fi
  state=$(record_state "$j")
  if [ "$NOW_MODE" -eq 0 ]; then
    case "${state%%"$TAB"*}" in
      started|deferred|noted)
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
    if [ "$NOW_MODE" -eq 0 ] && ! in_window; then
      settle refused "$j" - "outside the review window $WINDOW: a review not started by ${WINDOW#*-} waits for the next night"
      return 0
    fi
    out=$("$SCRIPT_DIR/fm-reviewed-line.sh" pending "$(job_get "$j" project)" 2>&1) || {
      settle failed "$j" - "the reviewed line could not be read: ${out#* error=}"
      return 0
    }
    case "$out" in
      *' refused='*) settle refused "$j" - "${out#* refused=}"; return 0 ;;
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
      settle skipped "$j" - "nothing landed since the reviewed line (${PH_line:0:10})"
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
  spec=$(fill "$text") || { settle failed "$j" - "$brief_file: $spec"; return 0; }
  if note_text=$(opt_for note "$j"); then spec="$spec$NL$NL$note_text"; fi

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
  case "$out" in
    *'{FIRSTMATE_SPEC}'*)
      text=${out%%'{FIRSTMATE_SPEC}'*}
      out="${text//'{TASK}'/$intent}$spec${out#*'{FIRSTMATE_SPEC}'}"
      ;;
    *) out=${out//'{TASK}'/$intent} ;;
  esac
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
  err=$(file_backlog_item "$id" "$([ "$kind" = scout ] && printf scout || printf ship)" "$repo" "Night job $j, night $NIGHT") || {
    settle failed "$j" "$id" "its backlog item could not be filed: $err"
    return 0
  }
  log="$DATA/$id/night-start.log"
  rc=0
  (cd "$FM_HOME" && "$SCRIPT_DIR/fm-spawn.sh" "${spawn_args[@]}") > "$log" 2>&1 || rc=$?
  case "$rc" in
    0) settle started "$j" "$id" "$note" ;;
    75|76) settle deferred "$j" "$id" "$(grep -m1 '^deferred' "$log" || tail -1 "$log")" ;;
    *) settle failed "$j" "$id" "fm-spawn.sh exited $rc: $(tail -1 "$log") (log $log)" ;;
  esac
}

# Every configured reviewed line has a review job due tonight, or the night
# says so; a reviewed-line entry that cannot be read is named, never dropped.
check_review_coverage() {
  local out rc=0 line name j found
  out=$("$SCRIPT_DIR/fm-reviewed-line.sh" pending 2>&1) || rc=$?
  if [ "$rc" -ne 0 ] && ! printf '%s\n' "$out" | grep -q '^project=[^ ]* error='; then
    settle failed review:coverage "" "the reviewed lines could not be listed: $(printf '%s' "$out" | tail -1)"
    return 0
  fi
  settle_open review:coverage "the reviewed lines are listed now"
  while IFS= read -r line; do
    case "$line" in project=*) ;; *) continue ;; esac
    name=${line#project=}
    name=${name%% *}
    found=0
    for j in $JOB_NAMES; do
      [ "$(job_get "$j" kind)" = review ] && [ "$(job_get "$j" project)" = "$name" ] && job_due "$j" && found=1
    done
    if [ "$found" -eq 1 ]; then
      case "$line" in *' error='*) ;; *) settle_open "review:$name" "a review job of $name is due tonight" ;; esac
      continue
    fi
    case "$(record_state "review:$name")" in noted*) continue ;; esac
    case "$line" in
      *' error='*) settle failed "review:$name" "" "its entry in config/reviewed-line cannot be read: ${line#* error=}" ;;
      *) settle waiting "review:$name" - "$name has a reviewed line (config/reviewed-line) but no review job due tonight in $PLAN_FILE: add one, or note why not" ;;
    esac
  done <<EOF
$out
EOF
}

# The bedtime items whose newest line tonight is a failed start.
failed_bedtime_items() {
  [ -f "$RECORD" ] || return 0
  awk -F '\t' '$2 ~ /^bedtime:/ { s[$2] = $3 } END { for (j in s) if (s[j] == "failed") print substr(j, 9) }' "$RECORD" | sort
}

run_bedtime_item() {  # <item>
  local item=$1 rc=0 out
  out=$(cd "$FM_HOME" && "$SCRIPT_DIR/fm-deferred-start.sh" run "$item" 2>&1) || rc=$?
  case "$rc" in
    0) settle started "bedtime:$item" "$item" "" ;;
    75) settle deferred "bedtime:$item" "$item" "$(printf '%s\n' "$out" | grep -m1 '^deferred' || printf '%s' "$out" | tail -1)" ;;
    *) settle failed "bedtime:$item" "$item" "its recorded start exited $rc: $(printf '%s' "$out" | tail -1)" ;;
  esac
}

start_bedtime_items() {
  local snapshot counts held items item reason entries line state out
  # shellcheck source=bin/fm-hold-count-lib.sh
  . "$SCRIPT_DIR/fm-hold-count-lib.sh"
  if ! snapshot=$("$SCRIPT_DIR/fm-fleet-snapshot.sh" --json --contribution-input 2>/dev/null) \
    || ! counts=$(printf '%s' "$snapshot" | fm_hold_counts 2>/dev/null); then
    settle failed bedtime - "the backlog could not be read (bin/fm-fleet-snapshot.sh)"
    return 0
  fi
  settle_open bedtime "the backlog is read now"
  held=$(printf '%s\n' "$counts" | awk -F '\t' '$1 == "bedtime" && $2 == $3 && !seen[$3]++ { print $3 }')
  items=$(printf '%s\n' "$held"; failed_bedtime_items)
  items=$(printf '%s\n' "$items" | awk '!seen[$0]++')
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
    case "$NL$held$NL" in
      *"$NL$item$NL"*) ;;
      *)
        if [ "$DRY" -eq 1 ]; then
          say would "bedtime:$item" "$item" "run again its recorded start, which failed tonight"
        elif out=$("$SCRIPT_DIR/fm-deferred-start.sh" requeue "$item" 2>&1); then
          run_bedtime_item "$item"
        else
          settle failed "bedtime:$item" "$item" "its failed start could not be put back: $(printf '%s' "$out" | tail -1)"
        fi
        continue
        ;;
    esac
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
    run_bedtime_item "$item"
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
  local words_file='' at='' only='' opt_jobs='' j any=0 want
  WORDS=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --words-file) [ "$#" -ge 2 ] || die "--words-file needs a file" 2; words_file=$2; shift 2 ;;
      --words) [ "$#" -ge 2 ] || die "--words needs text" 2; WORDS=$2; shift 2 ;;
      --only) [ "$#" -ge 2 ] || die "--only needs a job" 2; only="$only $2"; shift 2 ;;
      --note) [ "$#" -ge 2 ] && [ "${2#*=}" != "$2" ] || die "--note needs <job>=<text>" 2; OPTS+=("note $2"); opt_jobs="$opt_jobs$NL${2%%=*}"; shift 2 ;;
      --skip) [ "$#" -ge 2 ] && [ "${2#*=}" != "$2" ] || die "--skip needs <job>=<reason>" 2; OPTS+=("skip $2"); opt_jobs="$opt_jobs$NL${2%%=*}"; shift 2 ;;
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
  while IFS= read -r want; do
    [ -n "$want" ] || continue
    case " $JOB_NAMES " in *" $want "*) ;; *) die "--note or --skip names no job of the night plan: $want" 2 ;; esac
  done <<EOF
$opt_jobs
EOF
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
  jobs="$jobs $(awk -F '\t' '$2 ~ /^(bedtime$|bedtime:|review:)/ && !seen[$2]++ { printf "%s ", $2 }' "$RECORD")"
  for j in $jobs; do
    state=$(record_state "$j")
    case "${state%%"$TAB"*}" in
      started|deferred|noted|settled) ;;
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
