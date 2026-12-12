#!/usr/bin/env bash
# fm-go-live.sh - the one step after a landing: make the landed work live and
# record which commit is live. Firstmate runs it after every landing; nothing
# runs it on a landing by itself (the captain declined a landing-hook runner,
# 29 Nov 2026), so cleanup ties it to a later step instead: bin/fm-teardown.sh
# refuses a landed ship whose project is not live at its commit (`check`).
#
# His words this holds. On the copy (12 Oct 2026, approved again 1 Dec): his
# copy of a project and firstmate's are one project; after every landing,
# fast-forward his copy, and if it is off its default branch, dirty where the
# fast-forward would touch, or diverged, stop and tell him. On the go-live
# (29 Nov 2026): "We should make each projects go live into a command ... Go
# Live can either be a run book or a command. I don't mind that. 1st mate
# handles it." On the grant (8 Nov 2026): "we have to establish this rule for
# each project like they don't automatically get auto-deploy. If we establish
# it, then you can deploy it for me." So a project goes live only through the
# go-live its registry entry declares, and declaring one is that grant.
#
# What a project declares is read only through bin/fm-project-mode.sh, which
# owns the registry tokens: --go-live (none, a command, or a runbook) and
# --copy (none, or the captain's own copy). The landed commit is the tip of
# the clone's landing branch, <projects>/<name> on its default branch
# (fm_dod_local_default_branch); a PR project's clone is refreshed through the
# guarded fleet-sync path before this runs (ship-landing skill).
#
# Usage:
#   fm-go-live.sh run <project>
#       Make the clone's landed commit live. In order, stopping at the first
#       step that does not finish:
#         1. The captain's copy, when one is declared and is not the clone
#            itself, is fast-forwarded to the landed commit. It stops, changing
#            nothing and naming the reason, when the copy is off the landing
#            branch, has local changes (tracked or untracked) in paths the
#            fast-forward would touch, or has diverged. A copy already holding
#            the commit is left alone.
#         2. A declared command runs from the clone with no arguments, stdin
#            closed, and FM_GO_LIVE_PROJECT, FM_GO_LIVE_COMMIT (the full landed
#            commit) and FM_GO_LIVE_COPY (the copy's path, or empty) in its
#            environment. A command that exits 0 makes the commit live.
#            A declared runbook cannot be run by a script: this prints the
#            runbook and the exact `live` command to record it once its go-live
#            steps are followed. With no go-live, the fast-forward is the
#            whole go-live.
#         3. The live commit is recorded.
#       A project that declares neither has nothing to do. A commit already
#       live is not made live again. The landed commit is read after taking
#       the project's go-live lock, and a declared command is refused, before
#       any step runs, unless the clone is on the landing branch at that
#       commit with no local changes.
#   fm-go-live.sh live <project> <commit>
#       Record <commit> live after following a declared runbook's go-live
#       steps. Refused for a project whose go-live is a command (run it with
#       `run`) or none, and while the captain's copy does not yet hold the
#       commit.
#   fm-go-live.sh not-live <project> <commit> <reason...>
#       Record that <commit> landed and is deliberately not made live, and
#       why (for example: batched into the next build, or the captain's copy
#       waits on him). Cleanup accepts it as the stated reason; `status` keeps
#       showing the project as not live with that reason until a later commit
#       goes live.
#   fm-go-live.sh status [<project>...]
#       One line per project that declares a go-live or a copy (every clone
#       under <projects> when none is named): live at the landed commit, or
#       landed but not live with the live commit and any stated reason. The
#       last line counts the projects landed but not live. Read-only.
#   fm-go-live.sh check <project> <commit> [<clone> [<branch> [<merge commit>]]]
#       Cleanup's test (bin/fm-teardown.sh), for a commit cleanup has proved
#       landed: exit 0 when the project declares nothing to do, the commit
#       landed on a <branch> other than the landing branch (it goes live once
#       it reaches the landing branch), or a live or not-live record covers
#       the landing; else exit 1 naming the command to run. The landing is
#       <merge commit>, the one the forge names for the task's pull request,
#       which must be on the landing branch. Without one it is <commit> when
#       that is on the landing branch, else (a squash or rebase landing) the
#       first commit there that holds its work. It is the commit the refusal
#       names. With no such commit, check refuses. <clone> is the clone the
#       task's record names, when it is not <projects>/<project>. An empty
#       <branch> or <merge commit> is the same as none. Read-only.
#
# A record covers a commit when the recorded one holds its work: the commit is
# an ancestor of the recorded one, or merging it into the recorded one is
# clean and changes nothing. Only a project's newest live record says what is
# live now, so no older one covers anything. A not-live record older than it
# covers only the recorded commit and its ancestors.
#
# Record: <data>/go-live.log (data/ of FM_HOME, or FM_DATA_OVERRIDE), one
# tab-separated line per event, appended only by this script:
#   at=<epoch> event=live project=<name> commit=<full id> how=command|runbook|copy
#   at=<epoch> event=not-live project=<name> commit=<full id> reason=<one line>
# `how=copy` is a project whose only go-live is the copy's fast-forward.
#
# Exit: 0 finished (live recorded, already live, or nothing to do); 1 a failure
# (the command failed, the clone was not on the landed commit with a clean
# tree, a record could not be written, another run holds the project, or check
# found the commit not live); 2 usage; 3 the registry
# refused the project's go-live or copy token; 4 the captain's copy needs him,
# nothing changed; 5 a runbook's steps remain, the commit is not yet live.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
PROJECTS="${FM_PROJECTS_OVERRIDE:-$FM_HOME/projects}"
RECORD="$DATA/go-live.log"
export FM_HOME
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"

usage() {  # [<exit status>]
  sed -n '/^# Usage:/,/^# A record covers/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2
  exit "${1:-2}"
}

# The project's declared go-live and copy, from the one registry reader.
# Sets GO_LIVE_KIND (none|command|runbook), GO_LIVE_PATH, and COPY (empty
# for none); returns 3 when the registry refuses either token.
read_declarations() {  # <project>
  local golive copy
  golive=$("$SCRIPT_DIR/fm-project-mode.sh" --go-live "$1" 2>/dev/null) || {
    "$SCRIPT_DIR/fm-project-mode.sh" --go-live "$1" >/dev/null || true
    return 3
  }
  copy=$("$SCRIPT_DIR/fm-project-mode.sh" --copy "$1" 2>/dev/null) || {
    "$SCRIPT_DIR/fm-project-mode.sh" --copy "$1" >/dev/null || true
    return 3
  }
  GO_LIVE_KIND=${golive%% *}
  GO_LIVE_PATH=
  [ "$GO_LIVE_KIND" = none ] || GO_LIVE_PATH=${golive#* }
  COPY=
  [ "$copy" = none ] || COPY=$copy
}

declares_something() {
  [ "$GO_LIVE_KIND" != none ] || [ -n "$COPY" ]
}

# The clone and its landing branch. Sets CLONE, BRANCH, LANDED.
read_landing() {  # <project> [<clone>]
  CLONE=${2:-$PROJECTS/$1}
  if ! git -C "$CLONE" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "error: $1 has no clone at $CLONE" >&2
    return 1
  fi
  BRANCH=$(fm_dod_local_default_branch "$CLONE") || {
    echo "error: cannot determine the landing branch of $CLONE; expected origin/HEAD, main, or master" >&2
    return 1
  }
  LANDED=$(git -C "$CLONE" rev-parse --verify --quiet "refs/heads/$BRANCH^{commit}") || {
    echo "error: $CLONE has no local branch $BRANCH" >&2
    return 1
  }
}

# A full commit id on the landing branch, or a refusal.
landed_commit() {  # <project> <commit>
  local full
  full=$(git -C "$CLONE" rev-parse --verify --quiet "$2^{commit}") || {
    echo "error: $2 is not a commit in $CLONE" >&2
    return 1
  }
  git -C "$CLONE" merge-base --is-ancestor "$full" "refs/heads/$BRANCH" || {
    echo "error: $full is not on $1's landing branch $BRANCH" >&2
    return 1
  }
  printf '%s\n' "$full"
}

# Does <holder> hold the work of <commit>?
covers() {  # <holder> <commit>
  local tree merged
  git -C "$CLONE" cat-file -e "$1^{commit}" 2>/dev/null || return 1
  git -C "$CLONE" cat-file -e "$2^{commit}" 2>/dev/null || return 1
  git -C "$CLONE" merge-base --is-ancestor "$2" "$1" && return 0
  tree=$(git -C "$CLONE" rev-parse "$1^{tree}") || return 1
  merged=$(git -C "$CLONE" merge-tree --write-tree --no-messages "$1" "$2" 2>/dev/null) || return 1
  [ "$merged" = "$tree" ]
}

# The commit on the landing branch that landed <commit>'s work: itself, or the
# first one there that holds it. Fails when none does.
landing_of() {  # <commit>
  local full base c
  full=$(git -C "$CLONE" rev-parse --verify --quiet "$1^{commit}") || return 1
  if git -C "$CLONE" merge-base --is-ancestor "$full" "$LANDED"; then
    printf '%s\n' "$full"
    return 0
  fi
  base=$(git -C "$CLONE" merge-base "$full" "$LANDED") || return 1
  while IFS= read -r c; do
    if covers "$c" "$full"; then
      printf '%s\n' "$c"
      return 0
    fi
  done <<EOF
$base
$(git -C "$CLONE" rev-list --reverse --first-parent "$base..$LANDED")
EOF
  return 1
}

# Print "<event>\t<commit>\t<how or reason>" for each of the project's records,
# oldest first.
project_records() {  # <project>
  [ -f "$RECORD" ] || return 0
  awk -F '\t' -v p="project=$1" '
    $3 == p {
      ev = substr($2, 7); c = substr($4, 8); x = $5; sub(/^[a-z]+=/, "", x)
      print ev "\t" c "\t" x
    }' "$RECORD"
}

# The newest live commit, or nothing.
newest_live() {  # <project>
  project_records "$1" | awk -F '\t' '$1 == "live" { c = $2 } END { if (c != "") print c }'
}

# The live commit, when it covers <commit>.
live_covering() {  # <project> <commit>
  local live
  live=$(newest_live "$1")
  [ -n "$live" ] && covers "$live" "$2" && printf '%s\n' "$live"
}

# The reason of the newest not-live record that covers <commit>.
not_live_reason() {  # <project> <commit>
  local ev c x superseded=0
  while IFS="$(printf '\t')" read -r ev c x; do
    case "$ev" in
      live) superseded=1; continue ;;
      not-live) ;;
      *) continue ;;
    esac
    if git -C "$CLONE" merge-base --is-ancestor "$2" "$c" 2>/dev/null \
      || { [ "$superseded" -eq 0 ] && covers "$c" "$2"; }; then
      printf '%s\n' "$x"
      return 0
    fi
  done <<EOF
$(project_records "$1" | sed -n '1!G;h;$p')
EOF
  return 1
}

append_record() {  # <event> <project> <commit> <field>
  mkdir -p "$DATA"
  printf 'at=%s\tevent=%s\tproject=%s\tcommit=%s\t%s\n' "$(date +%s)" "$1" "$2" "$3" "$4" >> "$RECORD" || {
    echo "error: could not append to $RECORD" >&2
    return 1
  }
}

# Fast-forward the captain's copy to $LANDED. Returns 4 with the reason when the
# copy needs him; prints what it did.
fast_forward_copy() {  # <project>
  local head on fetched behind dirty touched
  if [ "$(cd "$COPY" && pwd -P)" = "$(cd "$CLONE" && pwd -P)" ]; then
    return 0
  fi
  if ! git -C "$COPY" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "stopped: $1's copy $COPY is not a git working copy; nothing changed" >&2
    return 4
  fi
  on=$(git -C "$COPY" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "a detached HEAD")
  if [ "$on" != "$BRANCH" ]; then
    echo "stopped: $1's copy $COPY is on $on, not $BRANCH; nothing changed" >&2
    return 4
  fi
  head=$(git -C "$COPY" rev-parse HEAD)
  [ "$head" != "$LANDED" ] || return 0
  if git -C "$COPY" cat-file -e "$LANDED^{commit}" 2>/dev/null \
    && git -C "$COPY" merge-base --is-ancestor "$LANDED" "$head"; then
    echo "$1's copy $COPY already holds ${LANDED:0:12} ($(git -C "$COPY" rev-list --count "$LANDED..$head") later commit(s) of its own); left alone"
    return 0
  fi
  git -C "$COPY" fetch --quiet --no-tags "$CLONE" "refs/heads/$BRANCH" || {
    echo "error: could not fetch $BRANCH from $CLONE into $COPY" >&2
    return 1
  }
  fetched=$(git -C "$COPY" rev-parse FETCH_HEAD)
  if [ "$fetched" != "$LANDED" ]; then
    echo "error: $1's landing branch moved during this go-live (now ${fetched:0:12}); run it again" >&2
    return 1
  fi
  if ! git -C "$COPY" merge-base --is-ancestor "$head" "$LANDED"; then
    echo "stopped: $1's copy $COPY has diverged from $BRANCH (it holds commits the landing does not); nothing changed" >&2
    return 4
  fi
  behind=$(git -C "$COPY" rev-list --count "$head..$LANDED")
  dirty=$(git -C "$COPY" status --porcelain --untracked-files=all | cut -c4- | sed 's/.* -> //')
  if [ -n "$dirty" ]; then
    touched=$(git -C "$COPY" diff --name-only --no-renames "$head" "$LANDED" | grep -Fxf - <(printf '%s\n' "$dirty") || true)
    if [ -n "$touched" ]; then
      echo "stopped: $1's copy $COPY has local changes where the fast-forward would touch; nothing changed:" >&2
      printf '%s\n' "$touched" | head -10 | sed 's/^/  /' >&2
      return 4
    fi
  fi
  git -C "$COPY" merge --ff-only --quiet "$LANDED" || {
    echo "stopped: git refused to fast-forward $1's copy $COPY; nothing changed" >&2
    return 4
  }
  echo "fast-forwarded $1's copy $COPY by $behind commit(s) to ${LANDED:0:12}"
}

# The go-live command runs from the clone, so the clone must hold exactly the
# landed tree: on the landing branch, at $LANDED, with nothing changed.
clone_matches_landing() {  # <project>
  local on head
  on=$(git -C "$CLONE" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "a detached HEAD")
  head=$(git -C "$CLONE" rev-parse --verify --quiet HEAD) || head=
  if [ "$on" != "$BRANCH" ] || [ "$head" != "$LANDED" ]; then
    echo "error: $1's clone $CLONE is on $on at ${head:0:12}, not $BRANCH at ${LANDED:0:12}; check it out there, then run it again. Nothing ran" >&2
    return 1
  fi
  if [ -n "$(git -C "$CLONE" status --porcelain 2>/dev/null || echo unreadable)" ]; then
    echo "error: $1's clone $CLONE has local changes, so its tree is not the landed ${LANDED:0:12}; settle them, then run it again. Nothing ran" >&2
    return 1
  fi
}

cmd_run() {  # <project>
  local project=$1 rc how prior
  read_declarations "$project" || return
  if ! declares_something; then
    echo "$project declares no go-live and no copy; landing is the end, nothing to do"
    return 0
  fi
  # shellcheck source=bin/fm-wake-lib.sh
  . "$SCRIPT_DIR/fm-wake-lib.sh"
  mkdir -p "$STATE"
  GO_LIVE_LOCK="$STATE/.go-live-$project.lock"
  fm_lock_try_acquire "$GO_LIVE_LOCK" || {
    echo "error: another go-live of $project is running${FM_LOCK_HELD_PID:+ (pid $FM_LOCK_HELD_PID)}; let it finish" >&2
    return 1
  }
  trap 'fm_lock_release "$GO_LIVE_LOCK"' EXIT
  read_landing "$project" || return 1
  if prior=$(live_covering "$project" "$LANDED"); then
    echo "$project is already live at $prior, which holds ${LANDED:0:12}"
    return 0
  fi
  if [ "$GO_LIVE_KIND" = command ]; then
    clone_matches_landing "$project" || return 1
  fi
  if [ -n "$COPY" ]; then
    rc=0
    fast_forward_copy "$project" || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  fi
  case "$GO_LIVE_KIND" in
    none) how="copy" ;;
    command)
      echo "running $project's go-live: $GO_LIVE_PATH (for ${LANDED:0:12})"
      rc=0
      ( cd "$CLONE" && FM_GO_LIVE_PROJECT=$project FM_GO_LIVE_COMMIT=$LANDED FM_GO_LIVE_COPY=$COPY \
          "$GO_LIVE_PATH" </dev/null ) || rc=$?
      if [ "$rc" -ne 0 ]; then
        echo "error: $project's go-live command exited $rc; ${LANDED:0:12} is not live and nothing was recorded" >&2
        return 1
      fi
      how="command"
      ;;
    runbook)
      echo "$project goes live by its runbook: follow the go-live steps in $GO_LIVE_PATH for ${LANDED:0:12}, then record it:"
      echo "  bin/fm-go-live.sh live $project $LANDED"
      echo "or, to leave it not live for a stated reason:"
      echo "  bin/fm-go-live.sh not-live $project $LANDED <reason>"
      return 5
      ;;
  esac
  append_record live "$project" "$LANDED" "how=$how" || return 1
  echo "$project is live at ${LANDED:0:12}"
}

cmd_live() {  # <project> <commit>
  local project=$1 commit
  read_declarations "$project" || return
  case "$GO_LIVE_KIND" in
    runbook) ;;
    command) echo "error: $project goes live by its command; run bin/fm-go-live.sh run $project" >&2; return 1 ;;
    none) echo "error: $project declares no runbook; run bin/fm-go-live.sh run $project" >&2; return 1 ;;
  esac
  read_landing "$project" || return 1
  commit=$(landed_commit "$project" "$2") || return 1
  if [ -n "$COPY" ] && [ "$(cd "$COPY" && pwd -P)" != "$(cd "$CLONE" && pwd -P)" ]; then
    if ! git -C "$COPY" cat-file -e "$commit^{commit}" 2>/dev/null \
      || ! git -C "$COPY" merge-base --is-ancestor "$commit" HEAD; then
      echo "error: $project's copy $COPY does not hold ${commit:0:12} yet; run bin/fm-go-live.sh run $project first" >&2
      return 1
    fi
  fi
  append_record live "$project" "$commit" "how=runbook" || return 1
  echo "$project is live at ${commit:0:12}"
}

cmd_not_live() {  # <project> <commit> <reason...>
  local project=$1 commit reason
  shift
  [ "$#" -ge 2 ] || usage
  read_declarations "$project" || return
  declares_something || { echo "error: $project declares no go-live and no copy; there is nothing to leave not live" >&2; return 1; }
  read_landing "$project" || return 1
  commit=$(landed_commit "$project" "$1") || return 1
  shift
  reason=$(printf '%s' "$*" | tr '\t\n\r' '   ')
  case "$reason" in *[![:space:]]*) ;; *) echo "error: not-live needs a reason" >&2; return 2 ;; esac
  append_record not-live "$project" "$commit" "reason=$reason" || return 1
  echo "$project stays not live at ${commit:0:12}: $reason"
}

# Where the captain's copy stands against $LANDED, for status: nothing when no
# copy is declared or it is the clone itself.
copy_state() {
  local on head
  [ -n "$COPY" ] || return 0
  [ "$(cd "$COPY" && pwd -P)" != "$(cd "$CLONE" && pwd -P)" ] || return 0
  git -C "$COPY" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "; his copy is not a git working copy"; return 0; }
  on=$(git -C "$COPY" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "a detached HEAD")
  [ "$on" = "$BRANCH" ] || { echo "; his copy is on $on"; return 0; }
  head=$(git -C "$COPY" rev-parse HEAD)
  if git -C "$COPY" cat-file -e "$LANDED^{commit}" 2>/dev/null && git -C "$COPY" merge-base --is-ancestor "$LANDED" "$head"; then
    echo "; his copy holds it"
  elif git -C "$CLONE" cat-file -e "$head^{commit}" 2>/dev/null && git -C "$CLONE" merge-base --is-ancestor "$head" "$LANDED"; then
    echo "; his copy is $(git -C "$CLONE" rev-list --count "$head..$LANDED") commit(s) behind"
  else
    echo "; his copy has diverged"
  fi
}

status_line() {  # <project>
  local project=$1 live held
  read_declarations "$project" 2>/dev/null || { echo "$project: the registry refuses its go-live or copy token (bin/fm-project-mode.sh --go-live $project)"; NOT_LIVE=$((NOT_LIVE + 1)); return 0; }
  declares_something || return 0
  read_landing "$project" 2>/dev/null || { echo "$project: no landing branch to read"; return 0; }
  if live_covering "$project" "$LANDED" >/dev/null; then
    echo "$project: live at ${LANDED:0:12}"
    return 0
  fi
  NOT_LIVE=$((NOT_LIVE + 1))
  live=$(newest_live "$project")
  live=${live:0:12}
  if held=$(not_live_reason "$project" "$LANDED"); then
    echo "$project: landed ${LANDED:0:12}, not live (live: ${live:-never}$(copy_state)); stated reason: $held"
  else
    echo "$project: landed ${LANDED:0:12}, not live (live: ${live:-never}$(copy_state)); run bin/fm-go-live.sh run $project"
  fi
}

cmd_status() {
  local project dir
  NOT_LIVE=0
  if [ "$#" -gt 0 ]; then
    for project in "$@"; do status_line "$project"; done
  else
    for dir in "$PROJECTS"/*/; do
      [ -d "$dir" ] || continue
      project=${dir%/}
      status_line "${project##*/}"
    done
  fi
  echo "landed but not live: $NOT_LIVE"
}

cmd_check() {  # <project> <commit> [<clone> [<branch> [<merge commit>]]]
  local project=$1 commit=$2 clone=${3:-} landed_on=${4:-} merge_commit=${5:-} landing missing rc
  rc=0
  read_declarations "$project" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "REFUSED: $project's go-live cannot be read from the registry; correct its entry, then run bin/fm-go-live.sh run $project" >&2
    return 1
  fi
  declares_something || return 0
  read_landing "$project" "$clone" || return 1
  [ -z "$landed_on" ] || [ "$landed_on" = "$BRANCH" ] || return 0
  if [ -n "$merge_commit" ]; then
    missing="its pull request's merge commit ${merge_commit:0:12} is not on $BRANCH in $CLONE"
    landing=$(landed_commit "$project" "$merge_commit" 2>/dev/null) || landing=
  else
    missing="no commit on $BRANCH in $CLONE is proven to hold its work"
    landing=$(landing_of "$commit") || landing=
  fi
  [ -n "$landing" ] || {
    echo "REFUSED: $project is not live at ${commit:0:12}: $missing." >&2
    echo "Bring $BRANCH there up to the landing, run bin/fm-go-live.sh run $project, then retry the cleanup." >&2
    return 1
  }
  live_covering "$project" "$landing" >/dev/null && return 0
  not_live_reason "$project" "$landing" >/dev/null && return 0
  echo "REFUSED: $project is not live at ${landing:0:12}, which landed the work of ${commit:0:12}." >&2
  echo "Run bin/fm-go-live.sh run $project, or state why it stays not live with bin/fm-go-live.sh not-live $project ${landing:0:12} <reason>, then retry the cleanup." >&2
  return 1
}

[ "$#" -ge 1 ] || usage
verb=$1
shift
case "$verb" in
  run) [ "$#" -eq 1 ] || usage; cmd_run "$1" ;;
  live) [ "$#" -eq 2 ] || usage; cmd_live "$1" "$2" ;;
  not-live) [ "$#" -ge 3 ] || usage; cmd_not_live "$@" ;;
  status) cmd_status "$@" ;;
  check) [ "$#" -ge 2 ] && [ "$#" -le 5 ] || usage; cmd_check "$@" ;;
  -h|--help) usage 0 ;;
  *) usage ;;
esac
