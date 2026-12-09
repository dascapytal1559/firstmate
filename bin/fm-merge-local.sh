#!/usr/bin/env bash
# Perform the approved local merge for a local-only ship task: fast-forward the
# project's landing branch to the commit the task's newest ready report names,
# the last `done: ready in branch <branch> at <commit id>` line of
# state/<task-id>.status as bin/fm-dod-lib.sh reads it. A task with no ready
# report, or whose newest one names no commit on its branch, refuses with the
# line to write. Exactly the reported commit lands: later commits on the branch
# that no report names stay there, and the output says how many.
# The landing branch is the task's recorded base_branch= (bin/fm-spawn.sh writes
# it from --base-branch) when there is one, read from the task record and never
# from the clone's origin/HEAD record, so a task based on a named feature or
# release branch lands on that branch without anyone re-pointing the clone's
# default-branch record by hand; a task with no recorded base lands on the
# default branch exactly as before. The project's main checkout must be on that
# landing branch and clean; a checkout on any other branch, including the
# default branch when the task recorded a base, is refused by name rather than
# landed somewhere else.
#
# Usage:
#   fm-merge-local.sh <task-id> [--expected-head <full-commit-id>]
#   fm-merge-local.sh -h | --help
#
# --expected-head names the commit the approver reviewed, one full lowercase hex
# id of 40 or 64 characters. The landing then refuses unless the newest report
# names that commit, or a rebase of it that fm_dod_local_rebase_matches proves
# carries exactly its changes; the refusal names the commits that differ. A task
# whose record does not say yolo=on lands on the captain's approval of one
# commit, so it requires the flag.
#
# This is firstmate's merge gate-action (the captain's merge authority applied
# locally instead of via a GitHub PR). It is the one sanctioned exception to hard
# rule #1 "never run state-changing git in projects/", and it is narrow: it only
# runs for mode=local-only tasks, only after the captain approves (or yolo=on
# auto-approves), and only as a clean fast-forward. A diverged branch needs a
# rebase and a fresh ready report before landing, under bin/fm-dod-lib.sh's
# ready-report contract. See AGENTS.md prime directives,
# project management, and task lifecycle.
# The task's existing per-task control lock serializes the captain-hold check
# through that fast-forward. A still-held or unreadable row refuses before the
# merge, so a captain approval must be recorded as an `answer --release` before
# this entrypoint is invoked. The lock ends when the fast-forward returns;
# docs/captain-hold-lifecycle.md owns the accepted merge-to-cleanup residual.
# A per-checkout lock in the project's Git directory serializes different
# tasks across the checks, checkout update, ref transaction, and rollback.
# AWAY LANDING OF A NIGHTLY UPSTREAM MERGE. The supervision branch never lands
# local-only work, with one exception the captain approved: while a live away
# record stands (bin/fm-lease-lib.sh fm_lease_away_relocated), a task whose
# record says upstream_sync=1 (written only by bin/fm-spawn.sh --upstream-sync,
# the nightly routine's FirstMate and T3 Code upstream merges) may be landed by
# the branch once it has passed its checks: its newest status event is the
# ready report itself, so no question, blocker, or further work followed it.
# Every other gate below still applies, --expected-head included when yolo is off, and the
# away record's lock is held from that recheck through the ref transaction so
# a return cannot land between them. Every other local-only task refuses the
# branch in both postures. The record never bars main, which lands a yolo=on
# task the branch hands back while away (bin/fm-branch-prompt.sh "Postures").
# A landing is recorded on the task as meta landed_head= (the full id landed)
# and landed_at= (epoch seconds), which bin/fm-dod-lib.sh's
# fm_dod_local_ready_landed reads.
# A change that touches a declared project's phone screens is refused until
# its screen check in data/<task-id>/screens/ is complete, and its landing is
# recorded for the nightly screen check (bin/fm-screen-check-lib.sh).
# A ready report that does not declare its switch-ons, or names one that is not
# yet applied, is refused with each unapplied item and the command to run
# again (bin/fm-switch-on-lib.sh).
# tests/fm-merge-local.test.sh covers reported-commit landing, successive
# reports, refusals, the approved-commit check, and race refusals.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-t3-origin-lib.sh
. "$SCRIPT_DIR/fm-t3-origin-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"

usage() {
  sed -n '2,${/^#/!q;p;}' "$0" | sed 's/^# \{0,1\}//'
}

EXPECTED_HEAD=
case "$#:${1:-}:${2:-}" in
  1:-h:|1:--help:)
    usage
    exit 0
    ;;
  1:*:) ;;
  3:*:--expected-head)
    EXPECTED_HEAD=$3
    case "$EXPECTED_HEAD" in ''|*[!0-9a-f]*) EXPECTED_HEAD= ;; esac
    case ${#EXPECTED_HEAD} in
      40|64) ;;
      *)
        echo "error: --expected-head takes one full lowercase hex commit id" >&2
        exit 2
        ;;
    esac
    ;;
  *)
    echo "error: invalid local merge request" >&2
    exit 2
    ;;
esac
if ! fm_pr_task_id_valid "$1"; then
  echo "error: invalid local merge request" >&2
  exit 2
fi
ID=$1
fm_backlog_directory_present "$STATE" "state directory" || {
  echo "error: local merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
}
META="$STATE/$ID.meta"

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
"$FM_ROOT/bin/fm-guard.sh" || true
# Role partition: landing local-only work is MAIN-owned; the Pi supervision
# branch reports readiness and never lands (contract: bin/fm-lease-lib.sh;
# no-op in homes without a branch actor). This action is NOT relocated under
# the away-posture record, except for a nightly upstream merge (header): the
# branch is refused here, before anything else is read, unless the record is
# live and the task's own record carries that mark.
# shellcheck source=bin/fm-lease-lib.sh
. "$SCRIPT_DIR/fm-lease-lib.sh"
MERGE_AWAY_UPSTREAM_SYNC=0
merge_actor=$(fm_lease_actor) || exit "$FM_LEASE_REFUSE_EXIT"
if [ "$merge_actor" = branch ] && fm_lease_away_relocated \
  && [ "$(grep '^upstream_sync=' "$META" 2>/dev/null | tail -1 | cut -d= -f2-)" = 1 ]; then
  MERGE_AWAY_UPSTREAM_SYNC=1
  echo "note: local-only landing (fm-merge-local) of nightly upstream merge $ID proceeds for the supervision branch under the away-posture record; this script's own gates still apply" >&2
else
  fm_lease_forbid_branch "local-only landing (fm-merge-local)"
fi

[ -f "$META" ] || { echo "error: no meta for task $ID at $META" >&2; exit 1; }
# A nightly review (fm-spawn --nightly-review) lands only through its project's
# reviewed line, which joins main by a merge and publishes (bin/fm-reviewed-line.sh).
if [ "$(grep '^nightly_review=' "$META" | tail -1 | cut -d= -f2-)" = 1 ]; then
  echo "error: task $ID is a nightly review; land it with bin/fm-reviewed-line.sh land $ID" >&2
  exit 1
fi
if ! fm_backlog_meta_spawn_gen_optional "$META" "$STATE"; then
  echo "error: local merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
fi
MERGE_EXPECTED_SPAWN_GEN=$FM_BACKLOG_META_SPAWN_GEN

MERGE_CONTROL_LOCK=
MERGE_META_LOCK=
MERGE_PROJECT_LOCK=
merge_control_cleanup() {
  [ "${MERGE_AFK_LOCK:-0}" -eq 0 ] || fm_afk_contract_lock_release || true
  [ -z "$MERGE_PROJECT_LOCK" ] || fm_lock_release "$MERGE_PROJECT_LOCK" || true
  [ -z "$MERGE_META_LOCK" ] || fm_lock_release "$MERGE_META_LOCK" || true
  [ -z "$MERGE_CONTROL_LOCK" ] || fm_lock_release "$MERGE_CONTROL_LOCK" || true
}
trap merge_control_cleanup EXIT
MERGE_CONTROL_LOCK="$STATE/.control-$ID.lock"
fm_lock_acquire_wait "$MERGE_CONTROL_LOCK"
MERGE_META_LOCK=$(fm_meta_lock_path "$META")
fm_lock_acquire_wait "$MERGE_META_LOCK"
if ! fm_backlog_meta_spawn_gen_optional "$META" "$STATE"; then
  echo "error: task $ID changed while waiting to merge; refusing: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
fi
if [ "$FM_BACKLOG_META_SPAWN_GEN" != "$MERGE_EXPECTED_SPAWN_GEN" ]; then
  echo "error: task $ID changed incarnation while waiting to merge; refusing" >&2
  exit 1
fi

PROJ=$(grep '^project=' "$META" | cut -d= -f2-)
MODE=$(grep '^mode=' "$META" | cut -d= -f2- || true)
[ "$MODE" = local-only ] || { echo "error: task $ID is mode=$MODE, not local-only; merge PR tasks with bin/fm-pr-merge.sh <id> <PR url> after approval" >&2; exit 1; }
YOLO=$(grep '^yolo=' "$META" | tail -1 | cut -d= -f2- || true)

BASE_BRANCH=$(grep '^base_branch=' "$META" | cut -d= -f2- || true)
BRANCH=$(grep '^branch=' "$META" | cut -d= -f2- || true)
[ -n "$BRANCH" ] || BRANCH="fm/$ID"
if ! git check-ref-format --branch "$BRANCH" >/dev/null 2>&1; then
  echo "error: task $ID has an invalid recorded ship branch '$BRANCH'" >&2
  exit 1
fi
branch_head() {
  git -C "$PROJ" rev-parse --verify --quiet "refs/heads/$BRANCH^{commit}"
}
ready_line() {
  fm_dod_local_newest_ready "$STATE/$ID.status"
}
project_git_dir=$(git -C "$PROJ" rev-parse --absolute-git-dir) || {
  echo "error: cannot determine the project checkout's Git directory" >&2
  exit 1
}
MERGE_PROJECT_LOCK="$project_git_dir/fm-local-landing.lock"
fm_lock_acquire_wait "$MERGE_PROJECT_LOCK"
BRANCH_HEAD=$(branch_head) || { echo "error: branch $BRANCH is missing; refusing" >&2; exit 1; }
READY_LINE=$(ready_line) || {
  echo "error: task $ID has no ready report in its status log; report readiness before approval" >&2
  exit 1
}
# The commit that lands is the one this report names, never the branch tip.
MERGE_HEAD=$(fm_dod_local_ready_head "$PROJ" "$READY_LINE" "$BRANCH") || {
  echo "error: $MERGE_HEAD" >&2
  exit 1
}
if ! git -C "$PROJ" merge-base --is-ancestor "$MERGE_HEAD" "$BRANCH_HEAD" >/dev/null 2>&1; then
  echo "error: the newest ready report of task $ID names $MERGE_HEAD, which is not on branch $BRANCH; after a rebase or an amend, have the worker append a fresh ready report naming the branch's current commit" >&2
  exit 1
fi

# The landing branch: the task's recorded base when it has one, else the
# project's default branch. A recorded base is read from the task record only.
if [ -n "$BASE_BRANCH" ]; then
  fm_base_branch_valid "$BASE_BRANCH" local-only none "fm-merge-local.sh $ID" || exit 1
  git -C "$PROJ" rev-parse --verify --quiet "refs/heads/$BASE_BRANCH" >/dev/null || {
    echo "error: task $ID lands on its recorded base branch '$BASE_BRANCH', but $PROJ has no local branch of that name; create or check it out there, then retry" >&2
    exit 1
  }
  DEFAULT=$BASE_BRANCH
else
  DEFAULT=$(fm_dod_local_default_branch "$PROJ") || { echo "error: cannot determine default branch for $PROJ; expected origin/HEAD, main, or master" >&2; exit 1; }
fi

# The project's main checkout must be on the landing branch and clean, so the
# fast-forward lands predictably (firstmate never writes here otherwise).
cur=$(git -C "$PROJ" symbolic-ref HEAD 2>/dev/null || echo "")
cur=${cur#refs/heads/}
if [ "$cur" != "$DEFAULT" ]; then
  if [ -n "$BASE_BRANCH" ]; then
    echo "error: $PROJ is on '$cur', but task $ID lands on its recorded base branch '$BASE_BRANCH'; check out $BASE_BRANCH in $PROJ before retrying, because the base named at intake is the landing branch and is not re-pointed here" >&2
  else
    echo "error: $PROJ is on '$cur', expected default branch '$DEFAULT'; cannot merge safely" >&2
  fi
  exit 1
fi
if [ -n "$(git -C "$PROJ" status --porcelain 2>/dev/null | head -1)" ]; then
  echo "error: $PROJ has a dirty working tree; refusing to merge into it" >&2
  exit 1
fi

# Clean fast-forward only: DEFAULT must be a strict ancestor of the reported commit.
before=$(git -C "$PROJ" rev-parse --verify "refs/heads/$DEFAULT^{commit}")
if git -C "$PROJ" merge-base --is-ancestor "$MERGE_HEAD" "$before"; then
  echo "error: nothing to land: the newest ready report of task $ID names $MERGE_HEAD, which is already on $DEFAULT" >&2
  exit 1
fi
if ! git -C "$PROJ" merge-base --is-ancestor "$before" "$MERGE_HEAD"; then
  echo "REFUSED: $BRANCH is not a fast-forward of $DEFAULT (it has diverged)." >&2
  echo "Have the crewmate rebase $BRANCH onto $DEFAULT and report ready again, then retry." >&2
  exit 1
fi

# A change that touches a declared project's phone screens lands only with a
# complete screen check (bin/fm-screen-check-lib.sh owns the gate).
if ! screen_refusal=$(fm_screen_check_gate "$(basename "$PROJ")" "$PROJ" "$before" "$MERGE_HEAD" "$ID"); then
  echo "error: task $ID is not landed: $screen_refusal" >&2
  exit 1
fi
SCREEN_CHECK_APPLIED=0
fm_screen_check_touches "$(basename "$PROJ")" "$PROJ" "$before" "$MERGE_HEAD" >/dev/null && SCREEN_CHECK_APPLIED=1

hold_status=0
FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
  "$SCRIPT_DIR/fm-captain-hold.sh" open "$ID" --distinguish-absent || hold_status=$?
case "$hold_status" in
  0)
    echo "error: task $ID is still held for the captain; release it before merging" >&2
    exit 1
    ;;
  1|3) ;;
  *)
    echo "error: could not determine whether task $ID is still held for the captain; refusing to merge" >&2
    exit 1
    ;;
esac
# The approver's commit, when named, must be what the newest report carries.
if [ -n "$EXPECTED_HEAD" ]; then
  if [ "$EXPECTED_HEAD" != "$MERGE_HEAD" ] \
    && ! rebase_diff=$(fm_dod_local_rebase_matches "$PROJ" "$EXPECTED_HEAD" "$MERGE_HEAD" "$before"); then
    echo "error: the newest ready report of task $ID names $MERGE_HEAD, which is not the approved $EXPECTED_HEAD and does not carry exactly its changes; refusing: $rebase_diff" >&2
    exit 1
  fi
elif [ "$YOLO" != on ]; then
  echo "error: task $ID lands on the captain's approval of one commit; pass --expected-head <full-commit-id> naming the commit he approved (the newest ready report names $MERGE_HEAD)" >&2
  exit 1
fi
# Nothing lands half done: every switch-on the ready report names must already
# be applied (bin/fm-switch-on-lib.sh owns the declaration and the test).
if ! switch_on_refusal=$(fm_switch_on_landing_gate "$ID" "$READY_LINE" "$PROJ" \
  "bin/fm-merge-local.sh $ID${EXPECTED_HEAD:+ --expected-head $EXPECTED_HEAD}"); then
  echo "error: $switch_on_refusal" >&2
  exit 1
fi
# Recheck after the approval read. Git's ref transaction below verifies and
# locks the worker branch together with the landing-branch update.
if [ "$(ready_line)" != "$READY_LINE" ] || [ "$(branch_head)" != "$BRANCH_HEAD" ]; then
  echo "error: the ready report or branch changed during approval check; refusing" >&2
  exit 1
fi
# The away landing holds the record's own lock (bin/fm-afk-contract.sh owns
# it) through the ref transaction, after the task and project locks, so the
# record cannot be archived between this recheck and the landing.
MERGE_AFK_LOCK=0
if [ "$MERGE_AWAY_UPSTREAM_SYNC" -eq 1 ]; then
  # shellcheck source=bin/fm-afk-contract.sh
  . "$SCRIPT_DIR/fm-afk-contract.sh"
  fm_afk_contract_lock_hold "$STATE" || {
    echo "error: the away-posture record could not be locked for this landing; nothing was landed" >&2
    exit 1
  }
  MERGE_AFK_LOCK=1
  if ! fm_lease_away_relocated; then
    fm_afk_contract_lock_release || true
    echo "error: the away-posture record ended before nightly upstream merge $ID landed; it waits for the captain" >&2
    exit "$FM_LEASE_REFUSE_EXIT"
  fi
  # A nightly upstream merge landed while away must have passed its checks:
  # the worker's newest event is this ready report, with nothing after it.
  # shellcheck source=bin/fm-classify-lib.sh
  . "$SCRIPT_DIR/fm-classify-lib.sh"
  if [ "$(last_status_line "$STATE/$ID.status")" != "$READY_LINE" ]; then
    fm_afk_contract_lock_release || true
    echo "error: nightly upstream merge $ID is not landed while away: its newest status is not its ready report, so its checks are not known to have passed; it waits for the captain" >&2
    exit 1
  fi
fi
merge_status=0
# Stage the fast-forward with Git's two-tree checkout, which preserves local
# changes made since the clean-tree check and refuses obstructing files.
git -C "$PROJ" read-tree -m -u "$before" "$MERGE_HEAD" || exit $?
git -C "$PROJ" update-ref -m "merge $BRANCH: Fast-forward" --stdin >/dev/null <<EOF || merge_status=$?
start
verify refs/heads/$BRANCH $BRANCH_HEAD
update refs/heads/$DEFAULT $MERGE_HEAD $before
prepare
commit
EOF
if [ "$MERGE_AFK_LOCK" -eq 1 ]; then
  fm_afk_contract_lock_release || true
  MERGE_AFK_LOCK=0
fi
if [ "$merge_status" -ne 0 ]; then
  # The transaction left the landing branch untouched. Undo only the staged fast-forward;
  # the two-tree checkout also protects any intervening local edits here.
  git -C "$PROJ" read-tree -m -u "$MERGE_HEAD" "$before" || {
    echo "error: local merge refused and checkout restoration failed in $PROJ" >&2
    exit 1
  }
fi
# Record the landing on the task, still under its meta lock: the full id that
# landed and when, replacing any earlier landing of the same task. A reader of
# the task (bin/fm-dod-lib.sh's fm_dod_local_ready_landed) then knows its newest
# ready report is landed, so a worker that carries on after a ready report never
# reads as waiting for landing. The rewrite is private (0600, as
# bin/fm-pr-check.sh writes the record). A failed write leaves the landing intact.
record_landing() {
  local tmp line
  tmp=$(mktemp "$STATE/.fm-merge-local-meta.XXXXXX") || return 1
  if {
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in landed_head=*|landed_at=*) ;; *) printf '%s\n' "$line" ;; esac
    done < "$META"
    printf 'landed_head=%s\nlanded_at=%s\n' "$MERGE_HEAD" "$(date +%s)"
  } > "$tmp" && mv -f -- "$tmp" "$META"; then
    return 0
  fi
  rm -f -- "$tmp"
  return 1
}
if [ "$merge_status" -eq 0 ] && ! record_landing; then
  echo "warning: landed, but the landing record for $ID could not be written to its task record" >&2
fi
fm_lock_release "$MERGE_META_LOCK" || true
MERGE_META_LOCK=
fm_lock_release "$MERGE_CONTROL_LOCK" || true
MERGE_CONTROL_LOCK=
[ "$merge_status" -eq 0 ] || exit "$merge_status"
after=$(git -C "$PROJ" rev-parse --short "refs/heads/$DEFAULT")
later=$(git -C "$PROJ" rev-list --count "$MERGE_HEAD..$BRANCH_HEAD")
fm_lock_release "$MERGE_PROJECT_LOCK" || true
MERGE_PROJECT_LOCK=
# The nightly screen check reads which task's marks explain a landed change.
[ "$SCREEN_CHECK_APPLIED" != 1 ] || fm_screen_check_record_landing "$(basename "$PROJ")" "$ID" "$MERGE_HEAD" \
  || echo "warning: landed, but the screen-check landing record for $ID could not be written" >&2
# The latest landed origin, which a T3 restart names (bin/fm-t3-origin-lib.sh).
fm_t3_origin_landed_record "$STATE" "$ID"
# Opt-in fleet activity ledger (docs/fleet-ledger.md); off costs one file test.
[ ! -e "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/fleet-ledger" ] || FM_HOME=$FM_HOME FM_STATE_OVERRIDE=$STATE "$SCRIPT_DIR/fm-fleet-ledger.sh" merged "$ID" local || true
echo "merged $BRANCH into local $DEFAULT ($before -> $after) in $PROJ"
[ "$later" = 0 ] \
  || echo "landed the reported commit $MERGE_HEAD; $BRANCH has $later later commit(s) that no ready report names, left on the branch"
# Landing is not going live: name the next step for a project that declares one
# (bin/fm-go-live.sh owns it, and cleanup waits for it).
project_name=${PROJ##*/}
if [ "$("$SCRIPT_DIR/fm-project-mode.sh" --go-live "$project_name" 2>/dev/null || echo refused)" != none ] \
  || [ "$("$SCRIPT_DIR/fm-project-mode.sh" --copy "$project_name" 2>/dev/null || echo refused)" != none ]; then
  echo "next: bin/fm-go-live.sh run $project_name"
fi
