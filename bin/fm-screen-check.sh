#!/usr/bin/env bash
# fm-screen-check.sh - the phone screen check's firstmate side: a task's gate
# verdict, and the nightly comparison of the default branch with last night's.
# bin/fm-screen-check-lib.sh owns the gate, config/screen-check and the
# output contract; this script owns the nightly folders and morning line.
#
# Usage:
#   fm-screen-check.sh check <task-id>
#   fm-screen-check.sh nightly plan <project-name> [--dry-run]
#   fm-screen-check.sh nightly report [--no-write]
#   fm-screen-check.sh -h | --help
#
# check: the landing gate's verdict for a task's change as its copy stands
#   now: the worker copy's HEAD (or, with the copy gone, the newest ready
#   report's commit) against its merge base with the default branch. Prints
#   "not needed", "complete", or every missing piece. A worker runs it before
#   reporting done. Exit 0 when landing would pass, 1 when it would refuse.
#
# nightly plan: the range tonight's screen check covers for a declared
#   project, and where its output goes. It prints `before=`, `after=` and
#   `out=` lines; the screen check is then run with those (for the T3 Code
#   fork: `vp run mobile:screens run --before <before> --after <after> --out
#   <out>` in a worker's copy, on the simulator). `after` is the default
#   branch now; `before` is the `after` of the newest night whose output is
#   complete, else the default branch's first-parent commit of 24 hours ago.
#   The plan lives in data/screen-check/<project>/nightly/<stamp>/range. A
#   planned night with no output yet is reused, its `after` moved to now, so
#   a night that did not run is covered by the next. Exit 3, with nothing
#   written, when nothing landed since `before`. --dry-run prints the same
#   lines and writes nothing (bin/fm-night.sh start --dry-run uses it).
#
# nightly report: one step of bin/fm-nightly-checks.sh. For each project in
#   config/screen-check, every planned night not yet reported is read:
#   - Complete output: each changed picture (changed_pixels not 0) is matched
#     against the marks of the tasks that landed in its range (the landing
#     record, bin/fm-screen-check-lib.sh). A changed picture no task marked
#     meant or fixed, a picture not taken (-1), and a layout finding new
#     since last night go in one line of the morning briefing,
#     data/morning/<local date>.md under "## Phone screen check", naming
#     review.html; the night is then marked reported.
#   - No output yet: one line says the planned check has not run; the night
#     stays open for the next plan.
#   - No night planned although commits touching the phone screens landed
#     since the last covered point: one line says no screen check was planned.
#   A clean night writes nothing to the briefing. Every project gets one
#   summary line on stdout. --no-write prints the briefing lines instead.
#   Exit 0 when every project was read, 1 when any could not be.
#
# Requires git, awk and jq. No model is called, and nothing in the project is
# changed: the project is only read.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export FM_HOME
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
PROJECTS="${FM_PROJECTS_OVERRIDE:-$FM_HOME/projects}"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-security-log-lib.sh
. "$SCRIPT_DIR/fm-security-log-lib.sh"

usage() {
  sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"
}

die() {
  echo "fm-screen-check: $1" >&2
  exit "${2:-1}"
}

# --- check -------------------------------------------------------------------

cmd_check() {
  local id=$1 meta project wt mode repo head line default base verdict rc=0
  fm_pr_task_id_valid "$id" || die "invalid task id '$id'" 2
  meta="$STATE/$id.meta"
  [ -f "$meta" ] || die "no record for task $id at $meta"
  project=$(fm_dod_meta_value "$meta" project)
  wt=$(fm_dod_meta_value "$meta" worktree)
  mode=$(fm_dod_meta_value "$meta" mode)
  [ -n "$project" ] && [ -d "$project" ] || die "task $id records no project directory"
  fm_screen_check_pathspecs "$(basename "$project")" >/dev/null || rc=$?
  case "$rc" in
    0) ;;
    1) echo "not needed: $(basename "$project") declares no phone screen check"; return 0 ;;
    *) die "$(fm_screen_check_pathspecs "$(basename "$project")")" ;;
  esac
  head=''
  repo=$project
  if [ -n "$wt" ] && [ -d "$wt" ]; then
    repo=$wt
    head=$(git -C "$wt" rev-parse --verify --quiet HEAD 2>/dev/null) || head=''
  elif [ "$mode" = local-only ] && line=$(fm_dod_local_newest_ready "$STATE/$id.status"); then
    head=$(fm_dod_local_ready_head "$project" "$line") || head=''
  fi
  [ -n "$head" ] || die "task $id has no worker copy and no ready report naming a commit"
  default=$(fm_dod_local_default_branch "$repo") || die "cannot find the default branch of $repo"
  base=$(git -C "$repo" merge-base "$default" "$head" 2>/dev/null) \
    || die "$head has no merge base with $default"
  rc=0
  fm_screen_check_touches "$(basename "$project")" "$repo" "$base" "$head" >/dev/null || rc=$?
  case "$rc" in
    1) echo "not needed: the change does not touch the phone screens"; return 0 ;;
  esac
  if verdict=$(fm_screen_check_gate "$(basename "$project")" "$repo" "$base" "$head" "$id"); then
    echo "complete: $DATA/$id/screens passes the landing gate"
    return 0
  fi
  echo "$verdict"
  return 1
}

# --- nightly -----------------------------------------------------------------

night_root() {  # <project-name>
  printf '%s/screen-check/%s/nightly\n' "$DATA" "$1"
}

range_value() {  # <range-file> <key>
  grep "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2-
}

night_complete() {  # <night-dir>
  [ -f "$1/screens/changes.tsv" ]
}

# The nights of a project, oldest first (stamps sort by time).
nights() {  # <project-name>
  local root
  root=$(night_root "$1")
  [ -d "$root" ] || return 0
  find "$root" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | sort
}

# The commit last night's check covered up to, or the default branch's
# first-parent commit of 24 hours ago when no night is complete.
covered_point() {  # <project-name> <project-dir> <default>
  local night last=''
  while IFS= read -r night; do
    [ -n "$night" ] || continue
    night_complete "$night" && last=$(range_value "$night/range" after)
  done <<EOF
$(nights "$1")
EOF
  if [ -n "$last" ]; then
    printf '%s\n' "$last"
    return 0
  fi
  git -C "$2" rev-list -1 --first-parent --before='24 hours ago' "refs/heads/$3" 2>/dev/null
}

project_dir() {  # <project-name>
  local dir="$PROJECTS/$1"
  [ -d "$dir" ] && git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || return 1
  printf '%s\n' "$dir"
}

cmd_plan() {
  local name=$1 dry=${2:-} dir default after before night open='' rc=0
  fm_screen_check_pathspecs "$name" >/dev/null || rc=$?
  case "$rc" in
    0) ;;
    1) die "$name declares no phone screen check in config/screen-check" ;;
    *) die "$(fm_screen_check_pathspecs "$name")" ;;
  esac
  dir=$(project_dir "$name") || die "no project clone at $PROJECTS/$name"
  default=$(fm_dod_local_default_branch "$dir") || die "cannot find the default branch of $dir"
  after=$(git -C "$dir" rev-parse --verify "refs/heads/$default^{commit}") || die "cannot read $default in $dir"
  before=$(covered_point "$name" "$dir" "$default")
  if [ -z "$before" ] || [ "$before" = "$after" ]; then
    echo "nothing to check: nothing landed on $default since ${before:0:12}"
    return 3
  fi
  while IFS= read -r night; do
    [ -n "$night" ] || continue
    night_complete "$night" || [ -e "$night/reported" ] || open=$night
  done <<EOF
$(nights "$name")
EOF
  if [ -n "$dry" ]; then
    printf 'before=%s\nafter=%s\nout=%s\n' "$before" "$after" "${open:-$(night_root "$name")/$(date +%Y%m%d-%H%M%S)}/screens"
    return 0
  fi
  if [ -n "$open" ]; then
    night=$open
  else
    # A new night never takes over an existing one, even one stamped this same
    # second; a suffix keeps it sorting after that night.
    mkdir -p "$(night_root "$name")" || die "cannot create $(night_root "$name")"
    night="$(night_root "$name")/$(date +%Y%m%d-%H%M%S)"
    local n=0 stem=$night
    until mkdir "$night" 2>/dev/null; do
      [ -d "$night" ] || die "cannot create $night"
      n=$((n + 1))
      night="$stem-$n"
    done
  fi
  if ! printf 'project=%s\nbefore=%s\nafter=%s\nplanned=%s\n' "$name" "$before" "$after" "$(date +%s)" > "$night/range.tmp" \
    || ! mv "$night/range.tmp" "$night/range"; then
    die "cannot write $night/range"
  fi
  printf 'before=%s\nafter=%s\nout=%s\n' "$before" "$after" "$night/screens"
}

# The keys `screen\tstate\ttheme` that tasks landed in before..after marked
# meant or fixed.
marked_keys() {  # <project-name> <project-dir> <before> <after>
  local ledger commits task marks
  ledger="$DATA/screen-check/$1/landed.tsv"
  [ -f "$ledger" ] || return 0
  commits=$(git -C "$2" rev-list "$3..$4" 2>/dev/null) || return 0
  awk -F'\t' 'NR == FNR { inrange[$1] = 1; next } ($1 in inrange) { print $2 }' \
    <(printf '%s\n' "$commits") "$ledger" | sort -u | while IFS= read -r task; do
    fm_pr_task_id_valid "$task" || continue
    marks="$DATA/$task/screens/marks.tsv"
    [ -f "$marks" ] || continue
    awk -F'\t' 'NR > 1 && ($4 == "meant" || $4 == "fixed") { print $1 "\t" $2 "\t" $3 }' "$marks"
  done | sort -u
}

# One briefing line for a complete night, or nothing when it is clean.
night_line() {  # <project-name> <project-dir> <night-dir>
  local name=$1 dir=$2 night=$3 before after out marked unmarked notpictured findings parts=() count
  before=$(range_value "$night/range" before)
  after=$(range_value "$night/range" after)
  out="$night/screens"
  marked=$(marked_keys "$name" "$dir" "$before" "$after")
  unmarked=$(awk -F'\t' '
    NR == FNR { ok[$0] = 1; next }
    FNR == 1 || !NF || $4 == "0" || $4 == "-1" { next }
    !(($1 "\t" $2 "\t" $3) in ok) { n++; if (n <= 6) list = list (n > 1 ? ", " : "") $1 "/" $2 " " $3 }
    END { if (n) printf "%d\t%s", n, list }' <(printf '%s\n' "$marked") "$out/changes.tsv")
  notpictured=$(awk -F'\t' '
    FNR == 1 || !NF || $4 != "-1" { next }
    { n++; if (n <= 6) list = list (n > 1 ? ", " : "") $1 "/" $2 " " $3 }
    END { if (n) printf "%d\t%s", n, list }' "$out/changes.tsv")
  findings=''
  if [ -f "$out/audit.json" ]; then
    findings=$(jq -r '[.[] | select(.new_vs_main == true)] | if length == 0 then "" else (length | tostring) + "\t" + ([.[:6][] | "\(.kind) on \(.screen)/\(.state) \(.theme)"] | join(", ")) end' "$out/audit.json" 2>/dev/null) \
      || findings=$'?\taudit.json could not be read'
  fi
  [ -z "$unmarked" ] || parts+=("${unmarked%%$'\t'*} changed picture(s) no task marked (${unmarked#*$'\t'})")
  [ -z "$findings" ] || parts+=("${findings%%$'\t'*} new layout finding(s) (${findings#*$'\t'})")
  [ -z "$notpictured" ] || parts+=("${notpictured%%$'\t'*} picture(s) not taken (${notpictured#*$'\t'})")
  [ "${#parts[@]}" -gt 0 ] || return 0
  count=$(git -C "$dir" rev-list --count "$before..$after" 2>/dev/null || echo '?')
  local text='' i
  for ((i = 0; i < ${#parts[@]}; i++)); do
    [ -z "$text" ] || text="$text; "
    text="$text${parts[$i]}"
  done
  printf -- '- **%s:** %s, over %s commit(s) %s..%s; review: %s\n' \
    "$name" "$text" "$count" "${before:0:10}" "${after:0:10}" "$out/review.html"
}

cmd_report() {
  local write=$1 config names name dir default night line status=0 briefing planned_any covered touched
  config=$(fm_screen_check_config)
  [ -f "$config" ] || { echo "fm-screen-check: no project declares a phone screen check"; return 0; }
  briefing="$DATA/morning/$(date +%F).md"
  names=$(awk '/^[ \t]*$/ || /^[ \t]*#/ { next } { print $1 }' "$config")
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if ! fm_screen_check_pathspecs "$name" >/dev/null; then
      echo "fm-screen-check: $name: $(fm_screen_check_pathspecs "$name")" >&2
      status=1
      continue
    fi
    if ! dir=$(project_dir "$name"); then
      echo "fm-screen-check: $name: no project clone at $PROJECTS/$name" >&2
      status=1
      continue
    fi
    line=''
    planned_any=0
    while IFS= read -r night; do
      [ -n "$night" ] && [ ! -e "$night/reported" ] || continue
      planned_any=1
      if night_complete "$night"; then
        line=$(night_line "$name" "$dir" "$night")
        [ "$write" = 0 ] || printf '%s\n' "${line:-clean}" > "$night/reported"
      else
        line="- **$name:** the screen check planned $(date -r "$(range_value "$night/range" planned)" '+%a %H:%M' 2>/dev/null || echo 'last night') has not run; its plan stays open for tonight ($night)"
      fi
      emit_line "$write" "$briefing" "$line"
      echo "fm-screen-check: $name: ${line:-clean night $(basename "$night")}"
    done <<EOF
$(nights "$name")
EOF
    [ "$planned_any" = 0 ] || continue
    default=$(fm_dod_local_default_branch "$dir") || { status=1; continue; }
    covered=$(covered_point "$name" "$dir" "$default")
    touched=''
    if [ -n "$covered" ]; then
      touched=$(fm_screen_check_touches "$name" "$dir" "$covered" "refs/heads/$default") || touched=''
    fi
    if [ -n "$touched" ]; then
      line="- **$name:** no screen check was planned, though phone-screen changes landed on $default since ${covered:0:10} (first: $touched)"
      emit_line "$write" "$briefing" "$line"
      echo "fm-screen-check: $name: $line"
    else
      echo "fm-screen-check: $name: nothing to report"
    fi
  done <<EOF
$names
EOF
  return "$status"
}

emit_line() {  # <write> <briefing> <line>
  [ -n "$3" ] || return 0
  if [ "$1" = 0 ]; then
    printf 'would write to %s: %s\n' "$2" "$3"
  else
    fm_security_briefing_line "$2" '## Phone screen check' "$3"
  fi
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  check)
    [ "$#" -eq 2 ] || die "usage: fm-screen-check.sh check <task-id>" 2
    cmd_check "$2"
    ;;
  nightly)
    case "${2:-}:$#" in
      plan:3) cmd_plan "$3" ;;
      plan:4)
        [ "$4" = --dry-run ] || die "nightly plan takes only --dry-run" 2
        cmd_plan "$3" dry
        ;;
      report:2) cmd_report 1 ;;
      report:3)
        [ "$3" = --no-write ] || die "nightly report takes only --no-write" 2
        cmd_report 0
        ;;
      *) die "usage: fm-screen-check.sh nightly plan <project-name> [--dry-run] | nightly report [--no-write]" 2 ;;
    esac
    ;;
  *) usage >&2; exit 2 ;;
esac
