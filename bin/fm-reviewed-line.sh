#!/usr/bin/env bash
# The one owner of a project's reviewed line: the only script that moves it and
# the only one that publishes it. A project lands its own work on main at once,
# unreviewed; the reviewed line is a branch that trails main and is what the
# cloud gets. It moves only to the exact commit a finished no-mistakes run ended
# on, only when the tool's own record shows every changed file read after its
# last change, and only as a straight fast-forward; the reviewed commit then
# joins main by a merge (never a rewrite), the line moves, the line is pushed
# behind the copy's privacy guard, and one record line is written. A push that
# does not go through is never silent: its outcome and git's own words for why
# go in the record, `status` shows them, and the morning report gets a line.
#
# Usage:
#   fm-reviewed-line.sh status [<project>...]
#   fm-reviewed-line.sh pending [<project>...]
#   fm-reviewed-line.sh init <project> [--at <commit>]
#   fm-reviewed-line.sh check <project> <run-id> [--repair]
#   fm-reviewed-line.sh land <task-id> [--expected-head <commit>] [--captain-accepts <words>]
#   fm-reviewed-line.sh land-run <project> <run-id> --expected-head <commit> [--captain-accepts <words>]
#   fm-reviewed-line.sh push <project>
#   fm-reviewed-line.sh report
#   fm-reviewed-line.sh project <landing-dir>
#   fm-reviewed-line.sh -h | --help
#
# status   For each project (all configured ones by default): the reviewed
#          line's commit, how far it is ahead of the cloud (a missed push) or
#          behind it (the cloud holds commits the line does not), and how far
#          main is ahead of it (work still waiting for review). A line not
#          published also names its newest recorded push and why it did not
#          go through, or that no landing or push of that commit is recorded
#          (the line was moved outside this script). Read-only; the
#          cloud position is the copy's remote-tracking branch, which this
#          script's own pushes keep current.
# pending  The machine-read form of what is waiting for review, for
#          bin/fm-night.sh: one line per project (all configured ones by
#          default), `project=<name> landing=<dir> copy=<dir> main=<branch>
#          marker=<branch> line=<commit> head=<commit>` where line is the
#          reviewed line as the captain's copy holds it and head is main in
#          the landing copy, `project=<name> refused=<why>` when no review
#          can start from it (no line, no main, or main not containing the
#          line), or `project=<name> error=<why>` when its entry cannot be
#          read, and the projects after it are still printed. Read-only;
#          prints nothing when no project is configured; exits 0 when every
#          project was read, 1 when any could not be.
# init     Create a project's reviewed line where it is absent: at the cloud
#          branch's commit by default, or at --at. Refuses an existing line.
# check    The review gate's check, for the worker driving a run before it
#          approves the review: the coverage verdict below for the run's latest
#          review round. With --repair and files left out, it first asks the
#          tool for its own repair (`no-mistakes axi respond --run <id> --step
#          review --action complete-coverage`), which the tool accepts only
#          while the run is parked at its review gate with no open finding, and
#          then checks again. Exits 0 only when nothing is left out. It moves
#          and writes nothing in any repository.
# land     Land a finished nightly review: the task's record must carry the
#          nightly-review mark (bin/fm-spawn.sh --nightly-review). The newest
#          no-mistakes run on the task's branch must be finished: completed,
#          handed off, or running only because it waits on its own open pull
#          request (every other step done, CI ready, the pull request carrying
#          the run's final commit), which this landing's push merges. Its final
#          commit is what lands. Then, in order:
#          verify (below), join main by a merge in the landing copy, move the
#          line in the captain's copy, publish the line (below), append the
#          record. A refusal before the join changes nothing anywhere. A push
#          that does not go through after the line moved exits 4: the line is
#          then ahead of the cloud, as status and the morning report show, and
#          `push` retries it once its cause is settled.
#          Authority mirrors bin/fm-merge-local.sh: a task whose record does
#          not say yolo=on needs --expected-head naming the run's final commit,
#          a task still held for the captain refuses, and the supervision
#          branch is refused unless the captain's away record is live, the
#          task carries the mark, the worker's newest done or failed report
#          is a done report, and no question or blocker is open after it
#          (other lines after it, such as suite results, do not hold it). --captain-accepts
#          passes files the record shows were never read and commits made
#          after the last review round (below), only for main, only with
#          --expected-head naming the commit he approved, only with the
#          captain's own words, which the record keeps beside the count of
#          files and the id of every commit they passed. The worker's
#          newest ready report must declare its switch-ons, each one applied
#          (bin/fm-switch-on-lib.sh).
# land-run Land a finished run that has no marked task record, such as a
#          review that finished before its project's line was set up or before
#          it was started with the mark: the same verification, join, move,
#          publish and record as land, keyed by the run instead of a task.
#          Main only, never the supervision branch (a run alone carries none of
#          the away landing's evidence), and always with --expected-head naming
#          the commit the run ended on. A run on the branch of a marked nightly
#          review task of this project is refused before anything moves: it
#          lands only through `land <task-id>`, which checks its switch-ons.
# push     Publish the reviewed line where it is ahead of the cloud (the retry
#          after a push that did not go through). Refuses unless the newest
#          land, init or push record of the project names the line's commit,
#          so a line moved outside this script is never published by it.
#          Appends a record line.
# report   The morning report's check, a step of bin/fm-nightly-checks.sh:
#          one morning line (below) for each project with a cloud whose line
#          is not published, with what status says of it. Writes nothing when
#          every line is published or no project is configured; exits 1 only
#          when a project could not be read.
# project  Print the configured project whose landing copy is <landing-dir>,
#          or exit 1; bin/fm-spawn.sh --nightly-review asks it.
#
# Publishing, in land and push: where the project names an upstream, first
# fetch that branch into the captain's copy, so the copy's privacy guard,
# which passes over what the upstream remote already holds, reads only the
# fork's own commits (after an upstream merge it otherwise stops on upstream
# authors' addresses); a failed fetch is noted and the push still tried. Then
# push the line to the cloud. The outcome is one word: pushed; stopped (the
# copy's pre-push hook, its privacy guard where guard=required, refused before
# anything was sent); rejected (the cloud refused it); failed (anything else,
# such as an unreachable cloud); none (no cloud). For any but pushed and none,
# the record keeps git's and the hook's own words (why=), and the morning
# report gets a line at once.
#
# Morning lines go in <data>/morning/<local date>.md under "## Pushes after
# review", once per project and day (bin/fm-security-log-lib.sh's
# fm_security_briefing_line): "<project> not published" with the reason, and,
# when a later push or the report finds the line published after such a line
# that day, "<project> published after all".
#
# Verification, for a run whose review step recorded rounds 1..n:
#   - the run belongs to this project: its gate repository is the landing
#     copy's `no-mistakes` remote;
#   - the last round's base (the commit the review diffed from) is on the
#     reviewed line, so nothing between them escaped the review;
#   - the final commit is a straight fast-forward of the reviewed line;
#   - coverage: every file changed between the reviewed line and the last
#     reviewed head is in that round's scope and was reported read by some
#     round whose head already had the file's final content (a file read in an
#     earlier round and unchanged since counts, as the tool's own repair does);
#   - commits after the last reviewed head are only the tool's document and
#     lint steps (subject `no-mistakes(document): ...` or `no-mistakes(lint):
#     ...`, never a merge, and on the branch's own first-parent history),
#     which the tool makes by design after its last pass. Any other commit
#     there, a review, test or CI fix, a merge, or any commit a merge brought
#     in (another run's document step included) holds the line, named: no
#     review round read it. Only the captain's word (--captain-accepts, with
#     --expected-head naming the run's final commit) passes it. The record counts the files every commit
#     after the last reviewed head changed;
#   - the run's approved head, when recorded, is that last reviewed head.
# The record is the tool's own database (<NM_HOME or ~/.no-mistakes>/
# state.sqlite, opened read-only) because its command-line interface does not
# show coverage; a tool update can change that record, so the nightly tool
# update review runs tests/fm-reviewed-line.test.sh. Verification reads the
# run's commits through the gate's object store as an alternate, so it writes
# nothing; only a landing fetches the final commit into the copies it moves.
#
# Configuration: <config>/reviewed-line (config/ of FM_HOME, or
# FM_CONFIG_OVERRIDE), one project per line, `#` comments:
#   <project> landing=<dir> copy=<dir> main=<branch> marker=<branch> cloud=<remote>/<branch>|none upstream=<remote>/<branch>|none guard=required|none
# landing  the copy firstmate lands work in (a task record's project=), where
#          main is joined, under bin/fm-merge-local.sh's landing lock;
# copy     the captain's copy, which holds the reviewed line and pushes it;
#          it may be the landing copy itself;
# cloud    the remote branch the line is published to, or none;
# upstream the branch of the project's upstream, a remote of the captain's
#          copy, fetched before every push (a fork), or none;
# guard    required: the copy's own pre-push hook (the privacy guard) must be
#          installed and executable, or nothing moves; none: published with no
#          such check, and the record says so.
# Every setting is required.
# Record: <data>/reviewed-line.log (data/ of FM_HOME, or FM_DATA_OVERRIDE), one
# line per move or push: tab-separated key=value fields, never rewritten; a
# land or push line's push= is the outcome word above and why= its reason.
#
# Exit codes: 0 done (or nothing to do); 1 refused or failed before anything
# moved; 2 usage; 4 the line moved (or, for push, stood) but its push did not
# go through; 6 the supervision branch holds no authority for this action
# (bin/fm-lease-lib.sh).
# docs/configuration.md "Reviewed line" owns the operator view;
# tests/fm-reviewed-line.test.sh covers every rule above.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG_DIR="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA_DIR="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG_FILE="$CONFIG_DIR/reviewed-line"
RECORD_FILE="$DATA_DIR/reviewed-line.log"
ZERO_SHA=0000000000000000000000000000000000000000

usage() {
  sed -n '2,${/^#/!q;p;}' "$0" | sed 's/^# \{0,1\}//'
}

die() {  # <message> [<exit>]
  printf 'fm-reviewed-line: %s\n' "$1" >&2
  exit "${2:-1}"
}

# --- configuration --------------------------------------------------------

# Load project $1's entry into P_NAME, P_LANDING, P_COPY, P_MAIN, P_MARKER,
# P_REMOTE, P_CLOUD_BRANCH (both empty for cloud=none), P_UP_REMOTE,
# P_UP_BRANCH (both empty for upstream=none) and P_GUARD.
load_project() {  # <project>
  local want=$1 line name rest field key value found=0
  [ -f "$CONFIG_FILE" ] || die "no reviewed-line configuration at $CONFIG_FILE"
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%%#*}
    read -r name rest <<<"$line" || true
    [ -n "${name:-}" ] || continue
    [ "$name" = "$want" ] || continue
    found=1
    P_NAME=$name P_LANDING='' P_COPY='' P_MAIN='' P_MARKER='' P_REMOTE='' P_CLOUD_BRANCH='' P_GUARD=''
    P_UP_REMOTE='' P_UP_BRANCH=''
    local cloud='' upstream=''
    for field in $rest; do
      key=${field%%=*} value=${field#*=}
      [ "$key" != "$field" ] || die "project $want: '$field' is not key=value"
      case "$key" in
        landing) P_LANDING=$value ;;
        copy) P_COPY=$value ;;
        main) P_MAIN=$value ;;
        marker) P_MARKER=$value ;;
        cloud) cloud=$value ;;
        upstream) upstream=$value ;;
        guard) P_GUARD=$value ;;
        *) die "project $want: unknown setting '$key'" ;;
      esac
    done
    break
  done < "$CONFIG_FILE"
  [ "$found" -eq 1 ] || die "project '$want' is not configured in $CONFIG_FILE"
  case "$P_LANDING" in /*) ;; *) die "project $want: landing must be an absolute path" ;; esac
  case "$P_COPY" in /*) ;; *) die "project $want: copy must be an absolute path" ;; esac
  { [ -n "$P_MAIN" ] && git check-ref-format --branch "$P_MAIN" >/dev/null 2>&1; } || die "project $want: main must name a branch"
  { [ -n "$P_MARKER" ] && git check-ref-format --branch "$P_MARKER" >/dev/null 2>&1; } || die "project $want: marker must name a branch"
  [ "$P_MARKER" != "$P_MAIN" ] || die "project $want: the marker cannot be main itself"
  case "$cloud" in
    none) ;;
    */*)
      P_REMOTE=${cloud%%/*} P_CLOUD_BRANCH=${cloud#*/}
      { [ -n "$P_REMOTE" ] && git check-ref-format --branch "$P_CLOUD_BRANCH" >/dev/null 2>&1; } \
        || die "project $want: cloud must be <remote>/<branch> or none"
      ;;
    *) die "project $want: cloud must be <remote>/<branch> or none" ;;
  esac
  case "$upstream" in
    none) ;;
    */*)
      P_UP_REMOTE=${upstream%%/*} P_UP_BRANCH=${upstream#*/}
      { [ -n "$P_UP_REMOTE" ] && git check-ref-format --branch "$P_UP_BRANCH" >/dev/null 2>&1; } \
        || die "project $want: upstream must be <remote>/<branch> or none"
      ;;
    *) die "project $want: upstream must be <remote>/<branch> or none" ;;
  esac
  case "$P_GUARD" in
    required|none) ;;
    *) die "project $want: guard must be required or none" ;;
  esac
  { [ -d "$P_LANDING" ] && git -C "$P_LANDING" rev-parse --git-dir >/dev/null 2>&1; } || die "project $want: landing copy $P_LANDING is not a git repository"
  { [ -d "$P_COPY" ] && git -C "$P_COPY" rev-parse --git-dir >/dev/null 2>&1; } || die "project $want: copy $P_COPY is not a git repository"
  [ -z "$P_UP_REMOTE" ] || git -C "$P_COPY" remote get-url "$P_UP_REMOTE" >/dev/null 2>&1 \
    || die "project $want: upstream remote $P_UP_REMOTE is not a remote of $P_COPY"
}

configured_projects() {
  [ -f "$CONFIG_FILE" ] || die "no reviewed-line configuration at $CONFIG_FILE"
  sed -e 's/#.*//' "$CONFIG_FILE" | awk 'NF { print $1 }'
}

# The configured project whose landing copy is $1, or nothing.
project_for_landing() {  # <dir>
  local want name
  want=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  for name in $(configured_projects); do
    (
      load_project "$name"
      [ "$(cd "$P_LANDING" && pwd -P)" = "$want" ] && printf '%s\n' "$name"
    ) 2>/dev/null && return 0
  done
  return 1
}

marker_ref() { printf 'refs/heads/%s\n' "$P_MARKER"; }
cloud_ref() { printf 'refs/remotes/%s/%s\n' "$P_REMOTE" "$P_CLOUD_BRANCH"; }

# --- the review tool's record ---------------------------------------------

nm_root() {
  local root=${NM_HOME:-$HOME/.no-mistakes}
  printf '%s\n' "${root%/}"
}

nm_query() {  # <sql> [<param>...] - single-quoted literals only; params are escaped
  local sql=$1 db
  db="$(nm_root)/state.sqlite"
  [ -f "$db" ] || die "the review tool's record $db does not exist"
  sqlite3 -cmd '.timeout 5000' -separator $'\x1f' "file:$db?mode=ro" "$sql"
}

sql_quote() { printf "'%s'" "${1//\'/\'\'}"; }

# Load run $1 into R_STATUS, R_REPO, R_BRANCH, R_HEAD, R_APPROVED, R_GATE, and
# what run_finished reads of its pull request: R_PR_STATE, R_CI_READY,
# R_PUSHED and R_OPEN_STEPS (every step neither completed nor skipped, as
# <name>:<status>, space-separated).
load_run() {  # <run-id>
  local row
  case "$1" in ''|*[!A-Za-z0-9]*) die "'$1' is not a run id" ;; esac
  row=$(nm_query "select status, repo_id, branch, head_sha, ifnull(review_approved_head_sha,''), ifnull(pr_url,''), ifnull(pr_state,''), ifnull(ci_ready_at,''), ifnull(last_pushed_sha,'') from runs where id=$(sql_quote "$1")") \
    || die "the review tool's record could not be read"
  [ -n "$row" ] || die "no review run $1 in the tool's record"
  IFS=$'\x1f' read -r R_STATUS R_REPO R_BRANCH R_HEAD R_APPROVED R_PR_URL R_PR_STATE R_CI_READY R_PUSHED <<<"$row"
  R_OPEN_STEPS=$(nm_query "select step_name || ':' || status from step_results where run_id=$(sql_quote "$1") and status not in ('completed','skipped') order by step_order") \
    || die "the steps of run $1 could not be read"
  R_OPEN_STEPS=$(printf '%s' "$R_OPEN_STEPS" | tr '\n' ' ')
  R_OPEN_STEPS=${R_OPEN_STEPS% }
  R_ID=$1
  R_GATE="$(nm_root)/repos/$R_REPO.git"
  [ -d "$R_GATE" ] || die "run $1's gate repository $R_GATE is missing"
}

# A run is finished when the tool says completed or handed off, or when the
# only thing it still waits for is its own pull request: every step but ci is
# done, ci is running with the tool's CI-ready mark set, the pull request is
# open and carries the run's final commit. Such a run stays running until the
# pull request merges, and only this script's push merges it (GitHub shows the
# reviewed commit reaching main as the pull request merged), so a pull-request
# project's review could never land without this.
run_finished() {
  case "$R_STATUS" in
    completed|handed_off) return 0 ;;
    running) run_waits_only_on_its_pull_request ;;
    *) return 1 ;;
  esac
}
run_waits_only_on_its_pull_request() {
  [ "$R_OPEN_STEPS" = 'ci:running' ] && [ -n "$R_PR_URL" ] && [ "$R_PR_STATE" = open ] \
    && [ -n "$R_CI_READY" ] && [ "$R_PUSHED" = "$R_HEAD" ]
}

# The run belongs to this project: the landing copy's `no-mistakes` remote is
# the run's gate repository.
check_run_identity() {
  local url gate
  url=$(git -C "$P_LANDING" remote get-url no-mistakes 2>/dev/null) \
    || die "the landing copy $P_LANDING has no no-mistakes remote, so no run can be matched to it"
  url=${url#file://}
  url=$(cd "$url" 2>/dev/null && pwd -P) || die "the landing copy's no-mistakes remote $url is not a directory"
  gate=$(cd "$R_GATE" && pwd -P)
  [ "$url" = "$gate" ] || die "run $R_ID belongs to another repository (its gate is $gate; $P_NAME's is $url)"
}

# Load the review step's rounds of run $R_ID into ROUND_HEADS (one per line),
# the last round's head LAST_HEAD, base LAST_BASE and scope file SCOPE_FILE,
# and every round's reviewed paths into READ_DIR/<round>. Refuses a run whose
# review recorded no round.
load_rounds() {
  local rows round head base
  rows=$(nm_query "select ro.round, ro.reviewed_head_sha from step_rounds ro join step_results sr on sr.id=ro.step_result_id where sr.run_id=$(sql_quote "$R_ID") and sr.step_name='review' order by ro.round") \
    || die "the review rounds of run $R_ID could not be read"
  [ -n "$rows" ] || die "run $R_ID recorded no review round, so nothing shows its work was read"
  ROUND_HEADS='' ROUNDS=''
  READ_DIR="$WORK/read"
  mkdir -p "$READ_DIR"
  while IFS=$'\x1f' read -r round head; do
    case "$head" in *[!0-9a-f]*|'') die "run $R_ID round $round names no reviewed head" ;; esac
    { nm_query "select ifnull(json_extract(ro.findings_json,'\$.reviewed_paths'),'[]') from step_rounds ro join step_results sr on sr.id=ro.step_result_id where sr.run_id=$(sql_quote "$R_ID") and sr.step_name='review' and ro.round=$round" > "$WORK/paths.json" \
      && jq -r '.[]' < "$WORK/paths.json" > "$READ_DIR/$round"; } || die "run $R_ID round $round's reviewed files could not be read"
    ROUNDS="$ROUNDS $round"
    ROUND_HEADS="$ROUND_HEADS $head"
    LAST_ROUND=$round LAST_HEAD=$head
  done <<<"$rows"
  SCOPE_FILE="$WORK/scope"
  base=$(nm_query "select ifnull(json_extract(ro.findings_json,'\$.review_coverage_scope.base_sha'),'') from step_rounds ro join step_results sr on sr.id=ro.step_result_id where sr.run_id=$(sql_quote "$R_ID") and sr.step_name='review' and ro.round=$LAST_ROUND") \
    || die "run $R_ID's review scope could not be read"
  nm_query "select ifnull(json_extract(ro.findings_json,'\$.review_coverage_scope.paths'),'null') from step_rounds ro join step_results sr on sr.id=ro.step_result_id where sr.run_id=$(sql_quote "$R_ID") and sr.step_name='review' and ro.round=$LAST_ROUND" \
    | jq -er '.[]' > "$SCOPE_FILE" 2>/dev/null || [ -s "$SCOPE_FILE" ] \
    || die "run $R_ID's last review round recorded no coverage scope, so nothing shows which files it had to read"
  case "$base" in ''|"$ZERO_SHA"|*[!0-9a-f]*) die "run $R_ID's last review round recorded no base commit" ;; esac
  LAST_BASE=$base
}

# --- git in the copies ----------------------------------------------------

# Git in copy $1 that also reads the run's gate objects, writing nothing.
vgit() {  # <dir> <git args...>
  local dir=$1
  shift
  GIT_ALTERNATE_OBJECT_DIRECTORIES="$R_GATE/objects${GIT_ALTERNATE_OBJECT_DIRECTORIES:+:$GIT_ALTERNATE_OBJECT_DIRECTORIES}" \
    git -C "$dir" -c core.quotePath=false "$@"
}

is_ancestor() {  # <dir> <a> <b>
  vgit "$1" merge-base --is-ancestor "$2" "$3" 2>/dev/null
}

short() { printf '%s\n' "${1:0:12}"; }

# The verdict for the run loaded above against the reviewed line $1 in the
# copy. Sets GAP_FILE (files never read after their last change, one per line)
# and leaves explanations on stderr. Returns 1 on a structural refusal.
coverage_verdict() {  # <reviewed-commit>
  local reviewed=$1 round head changed
  vgit "$P_COPY" cat-file -e "$LAST_HEAD^{commit}" 2>/dev/null \
    || { echo "the run's last reviewed head $(short "$LAST_HEAD") is in neither the copy nor the gate" >&2; return 1; }
  vgit "$P_COPY" cat-file -e "$LAST_BASE^{commit}" 2>/dev/null \
    || { echo "the review's base $(short "$LAST_BASE") is in neither the copy nor the gate" >&2; return 1; }
  if ! is_ancestor "$P_COPY" "$LAST_BASE" "$reviewed"; then
    echo "the review began at $(short "$LAST_BASE"), which is not on the reviewed line at $(short "$reviewed"): the commits between them were never in front of this review; start the review from the reviewed line" >&2
    return 1
  fi
  if ! is_ancestor "$P_COPY" "$reviewed" "$LAST_HEAD"; then
    echo "the reviewed head $(short "$LAST_HEAD") does not descend from the reviewed line at $(short "$reviewed"), so the line cannot move to it by a straight fast-forward" >&2
    return 1
  fi
  vgit "$P_COPY" diff --name-only --no-renames "$reviewed" "$LAST_HEAD" > "$WORK/required" \
    || { echo "the files changed since the reviewed line could not be listed" >&2; return 1; }
  sort -u "$WORK/required" -o "$WORK/required"
  sort -u "$SCOPE_FILE" > "$WORK/scope.sorted"
  : > "$WORK/credited"
  # shellcheck disable=SC2086 # the heads are hex ids, split on purpose
  set -- $ROUND_HEADS
  for round in $ROUNDS; do
    head=$1
    shift
    changed="$WORK/changed.$round"
    vgit "$P_COPY" diff --name-only --no-renames "$head^{commit}" "$LAST_HEAD" > "$changed" 2>/dev/null \
      || { echo "round $round's head $(short "$head") is in neither the copy nor the gate, so what it read cannot be credited" >&2; return 1; }
    sort -u "$changed" -o "$changed"
    sort -u "$READ_DIR/$round" | comm -23 - "$changed" >> "$WORK/credited"
  done
  sort -u "$WORK/credited" -o "$WORK/credited"
  GAP_FILE="$WORK/gap"
  {
    comm -23 "$WORK/required" "$WORK/scope.sorted"
    comm -12 "$WORK/required" "$WORK/scope.sorted" | comm -23 - "$WORK/credited"
  } | sort -u > "$GAP_FILE"
  return 0
}

# Commits after the last reviewed head. Sets LATE_FILE (every one that is not
# the tool's own document or lint step, as <commit> <subject>, one per line,
# each also explained on stderr) and AFTER_REVIEW_FILES (count of files all of
# them change). Returns 1 on a structural refusal.
post_review_commits() {  # <final>
  local final=$1 line commit parents subject
  if ! is_ancestor "$P_COPY" "$LAST_HEAD" "$final"; then
    echo "the run ended on $(short "$final"), which does not descend from its last reviewed head $(short "$LAST_HEAD")" >&2
    return 1
  fi
  vgit "$P_COPY" rev-list --first-parent "$LAST_HEAD..$final" > "$WORK/first-parent" \
    || { echo "the commits after the last review could not be listed" >&2; return 1; }
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    commit=${line%% *} line=${line#* }
    parents=${line%%|*} subject=${line#*|}
    case "$parents" in
      *' '*)
        echo "commit $(short "$commit") (\"$subject\") after the last review is a merge, which no review read" >&2
        printf '%s %s\n' "$commit" "$subject" >> "$LATE_FILE"
        continue
        ;;
    esac
    if ! grep -qx "$commit" "$WORK/first-parent"; then
      echo "commit $(short "$commit") (\"$subject\") came after the last review through a merge; no review round read it" >&2
      printf '%s %s\n' "$commit" "$subject" >> "$LATE_FILE"
      continue
    fi
    case "$subject" in
      'no-mistakes(document): '*|'no-mistakes(lint): '*) ;;
      *)
        echo "commit $(short "$commit") (\"$subject\") came after the last review and is not the tool's document or lint step; no review round read it" >&2
        printf '%s %s\n' "$commit" "$subject" >> "$LATE_FILE"
        ;;
    esac
  done < <(vgit "$P_COPY" log --topo-order --reverse --format='%H %P|%s' "$LAST_HEAD..$final")
  vgit "$P_COPY" diff --name-only --no-renames "$LAST_HEAD" "$final" > "$WORK/after-review-files" \
    || { echo "the files changed after the last review could not be listed" >&2; return 1; }
  AFTER_REVIEW_FILES=$(wc -l < "$WORK/after-review-files" | tr -d ' ')
  return 0
}

print_gap() {  # <gap-file>
  local n
  n=$(wc -l < "$1" | tr -d ' ')
  printf '%s file(s) changed since the reviewed line were never read after their last change:\n' "$n" >&2
  sed -n '1,30s/^/  /p' "$1" >&2
  [ "$n" -le 30 ] || printf '  ... and %s more\n' "$((n - 30))" >&2
}

guard_ok() {
  local hooks
  [ "$P_GUARD" = required ] || return 0
  hooks=$(env -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS git -C "$P_COPY" rev-parse --path-format=absolute --git-path hooks 2>/dev/null) || return 1
  [ -x "$hooks/pre-push" ]
}

record() {  # <key=value>...
  local line field
  mkdir -p "$DATA_DIR" || return 1
  line="at=$(date +%s)"
  for field in "$@"; do
    field=${field//$'\t'/ }
    field=${field//$'\n'/ }
    line="$line"$'\t'"$field"
  done
  printf '%s\n' "$line" >> "$RECORD_FILE"
}

# The words a command left in file $1, on one line: git's generic closing
# error and its hints left out, at most five lines and 400 characters.
words_of() {  # <file>
  grep -v -e '^hint:' -e '^error: failed to push some refs' "$1" 2>/dev/null \
    | tr -d '\r' | tr '\t' ' ' | sed -e 's/[[:space:]]*$//' -e '/^$/d' | head -5 \
    | paste -sd' ' - | cut -c1-400
}

# Publish the reviewed line ("Publishing" above). Sets PUSH_OUTCOME and
# PUSH_WHY; returns 0 only for pushed and none.
publish_line() {
  local rc=0 out="$WORK/push.out" err="$WORK/push.err" fetch_note='' refused words
  PUSH_OUTCOME=none PUSH_WHY=''
  [ -n "$P_REMOTE" ] || return 0
  if [ -n "$P_UP_REMOTE" ] && ! git -C "$P_COPY" fetch --quiet --no-tags "$P_UP_REMOTE" \
      "+refs/heads/$P_UP_BRANCH:refs/remotes/$P_UP_REMOTE/$P_UP_BRANCH" 2> "$err"; then
    cat "$err" >&2
    fetch_note="the fetch of $P_UP_REMOTE/$P_UP_BRANCH before it failed ($(words_of "$err")); "
  fi
  # --porcelain gives one stable line per ref git tried to send, so a refusal
  # by the cloud is told apart from a stop before anything was sent.
  git -C "$P_COPY" push --porcelain "$P_REMOTE" "$(marker_ref):refs/heads/$P_CLOUD_BRANCH" > "$out" 2> "$err" || rc=$?
  cat "$err" >&2
  if [ "$rc" -eq 0 ]; then
    PUSH_OUTCOME=pushed
    return 0
  fi
  words=$(words_of "$err")
  refused=$(grep "^!"$'\t' "$out" | head -1 | cut -f3)
  if [ -n "$refused" ]; then
    PUSH_OUTCOME=rejected PUSH_WHY="$P_REMOTE refused it: $refused${words:+ ($words)}"
  elif [ "$rc" -eq 1 ] && ! grep -q "^."$'\t' "$out"; then
    PUSH_OUTCOME=stopped PUSH_WHY="the copy's pre-push hook$([ "$P_GUARD" != required ] || printf ' (its privacy guard)') said: ${words:-nothing}"
  else
    PUSH_OUTCOME=failed PUSH_WHY="git exited $rc: ${words:-no words}"
  fi
  PUSH_WHY="$fetch_note$PUSH_WHY"
  return 1
}

# A field of a record line.
record_field() {  # <line> <key>
  printf '%s\n' "$1" | tr '\t' '\n' | sed -n "s/^$2=//p" | head -1
}

# The newest record line of project P_* (init, land or push): sets LAST_EVENT,
# LAST_AT, LAST_TO, LAST_PUSH and LAST_WHY, all empty when there is none.
last_publication() {
  local line=''
  LAST_EVENT='' LAST_AT='' LAST_TO='' LAST_PUSH='' LAST_WHY=''
  [ -f "$RECORD_FILE" ] && line=$(awk -F'\t' -v p="project=$P_NAME" '
    { for (i = 1; i <= NF; i++) if ($i == p) last = $0 }
    END { if (last != "") print last }' "$RECORD_FILE")
  [ -n "$line" ] || return 0
  LAST_EVENT=$(record_field "$line" event)
  LAST_AT=$(record_field "$line" at)
  LAST_TO=$(record_field "$line" to)
  LAST_PUSH=$(record_field "$line" push)
  LAST_WHY=$(record_field "$line" why)
}

when() {  # <epoch>
  date -r "$1" '+%H:%M on %e %b' 2>/dev/null || date -d "@$1" '+%H:%M on %e %b' 2>/dev/null || printf '%s' "$1"
}

# What became of the push of the line at <reviewed>, from the record, for a
# line that is not published: one clause, or nothing when the record holds no
# reason (its push went through, so the cloud moved since).
push_clause() {  # <reviewed>
  local what
  last_publication
  if [ "$LAST_TO" != "$1" ]; then
    printf 'no landing or push of %s is recorded, so the line was moved outside this script and never pushed' "$(short "$1")"
    return 0
  fi
  if [ "$LAST_EVENT" = init ]; then
    printf 'init set the line there and nothing has pushed it since'
    return 0
  fi
  case "$LAST_PUSH" in
    stopped) what='was stopped before anything was sent' ;;
    rejected) what='was refused' ;;
    pushed|none|'') return 0 ;;
    *) what='failed' ;;
  esac
  printf 'its push at %s %s%s' "$(when "$LAST_AT" | sed 's/  */ /g')" "$what" "${LAST_WHY:+: $LAST_WHY}"
}

# Whether project P_*'s line is published: sets REVIEWED (empty when there is
# no line), PUB_OK (1 when the cloud holds exactly the line) and PUB_TEXT (the
# status clause about the cloud).
publication_state() {
  local cloud ahead behind clause
  PUB_OK=0 PUB_TEXT=''
  REVIEWED=$(git -C "$P_COPY" rev-parse --verify --quiet "$(marker_ref)^{commit}") || {
    REVIEWED=''
    PUB_TEXT="no reviewed line ($P_MARKER is absent from $P_COPY; create it with init)"
    return 0
  }
  if [ -z "$P_REMOTE" ]; then
    PUB_OK=1 PUB_TEXT='no cloud'
    return 0
  fi
  if ! cloud=$(git -C "$P_COPY" rev-parse --verify --quiet "$(cloud_ref)^{commit}"); then
    PUB_TEXT="cloud $P_REMOTE/$P_CLOUD_BRANCH unknown (no remote-tracking branch)"
  else
    ahead=$(git -C "$P_COPY" rev-list --count "$cloud..$REVIEWED")
    behind=$(git -C "$P_COPY" rev-list --count "$REVIEWED..$cloud")
    if [ "$ahead" = 0 ] && [ "$behind" = 0 ]; then
      PUB_OK=1 PUB_TEXT="published ($P_REMOTE/$P_CLOUD_BRANCH matches)"
      return 0
    fi
    [ "$ahead" = 0 ] || PUB_TEXT="NOT PUBLISHED: reviewed is $ahead commit(s) ahead of $P_REMOTE/$P_CLOUD_BRANCH"
    [ "$behind" = 0 ] || PUB_TEXT="${PUB_TEXT:+$PUB_TEXT; }$P_REMOTE/$P_CLOUD_BRANCH holds $behind commit(s) not on the reviewed line"
  fi
  clause=$(push_clause "$REVIEWED")
  PUB_TEXT="$PUB_TEXT${clause:+; $clause}"
}

# --- the morning report ------------------------------------------------------

MORNING_HEADING='## Pushes after review'
morning_file() { printf '%s/morning/%s.md\n' "$DATA_DIR" "$(date +%F)"; }

# Today's morning line for project P_*, from publication_state's verdict.
morning_note() {
  local file text
  file=$(morning_file)
  if [ "$PUB_OK" = 1 ]; then
    [ -n "$P_REMOTE" ] && [ -f "$file" ] && grep -qF -- "- **$P_NAME not published:**" "$file" || return 0
    fm_security_briefing_line "$file" "$MORNING_HEADING" \
      "- **$P_NAME published after all:** $P_REMOTE/$P_CLOUD_BRANCH holds the reviewed line at $(short "$REVIEWED") as of $(date +%H:%M)."
  else
    text=$PUB_TEXT
    case "$text" in "NOT PUBLISHED: reviewed is "*) text="the reviewed line is ${text#NOT PUBLISHED: reviewed is }" ;; esac
    last_publication
    if [ -z "$REVIEWED" ]; then
      text="$text."
    elif [ "$LAST_TO" = "$REVIEWED" ]; then
      text="$text. Once the cause is settled: bin/fm-reviewed-line.sh push $P_NAME"
    else
      text="$text. Push refuses it. $(recorded_remedy)"
    fi
    fm_security_briefing_line "$file" "$MORNING_HEADING" "- **$P_NAME not published:** $text"
  fi
}

# What settles a line no record names, from last_publication's LAST_TO.
recorded_remedy() {
  if [ -n "$LAST_TO" ]; then
    printf 'Settle how it moved and set %s back to its last recorded commit %s.' "$P_MARKER" "$(short "$LAST_TO")"
  else
    printf 'Settle how it moved; nothing records %s at all, so it is set up again with init.' "$P_MARKER"
  fi
}

# --- locks ------------------------------------------------------------------

LOCKS=()
lock_take() {  # <path>
  fm_lock_acquire_wait "$1" || die "could not take the lock $1"
  LOCKS+=("$1")
}
cleanup() {
  local l
  for l in "${LOCKS[@]+"${LOCKS[@]}"}"; do fm_lock_release "$l" >/dev/null 2>&1 || true; done
  [ -z "${WORK:-}" ] || rm -rf "$WORK"
}

# --- subcommands ------------------------------------------------------------

cmd_status() {
  local name main waiting files out rc=0
  # shellcheck disable=SC2046 # project names hold no whitespace
  [ "$#" -gt 0 ] || set -- $(configured_projects)
  for name in "$@"; do
    if ! out=$(
      load_project "$name"
      publication_state
      if [ -z "$REVIEWED" ]; then
        printf '%s: %s\n' "$name" "$PUB_TEXT"
        exit 0
      fi
      line="$name: reviewed at $(short "$REVIEWED") ($(git -C "$P_COPY" log -1 --format=%cd --date=format:'%Y-%m-%d %H:%M' "$REVIEWED")); $PUB_TEXT"
      main=$(git -C "$P_LANDING" rev-parse --verify --quiet "refs/heads/$P_MAIN^{commit}") || {
        printf '%s; main unknown (no %s in %s)\n' "$line" "$P_MAIN" "$P_LANDING"
        exit 0
      }
      if git -C "$P_LANDING" cat-file -e "$REVIEWED^{commit}" 2>/dev/null; then
        waiting=$(git -C "$P_LANDING" rev-list --count "$REVIEWED..$main")
        files=$(git -C "$P_LANDING" diff --name-only --no-renames "$REVIEWED" "$main" | wc -l | tr -d ' ')
        if git -C "$P_LANDING" merge-base --is-ancestor "$REVIEWED" "$main"; then
          line="$line; main is $waiting commit(s), $files file(s) ahead of it"
        else
          line="$line; main does not contain the reviewed line ($waiting commit(s), $files file(s) differ): join it"
        fi
      else
        line="$line; main's distance unknown (the reviewed commit is not in $P_LANDING)"
      fi
      printf '%s\n' "$line"
    ); then
      rc=1
    fi
    [ -z "$out" ] || printf '%s\n' "$out"
  done
  return "$rc"
}

cmd_pending() {
  local name out rc=0 err="$WORK/pending.err"
  if [ "$#" -eq 0 ]; then
    [ -f "$CONFIG_FILE" ] || return 0
    # shellcheck disable=SC2046 # project names hold no whitespace
    set -- $(configured_projects)
  fi
  for name in "$@"; do
    if ! out=$(
      exec 2>"$err"
      load_project "$name"
      reviewed=$(git -C "$P_COPY" rev-parse --verify --quiet "$(marker_ref)^{commit}") || {
        printf 'project=%s refused=no reviewed line (%s is absent from %s; create it with init)\n' "$name" "$P_MARKER" "$P_COPY"
        exit 0
      }
      main=$(git -C "$P_LANDING" rev-parse --verify --quiet "refs/heads/$P_MAIN^{commit}") || {
        printf 'project=%s refused=main unknown (no %s in %s)\n' "$name" "$P_MAIN" "$P_LANDING"
        exit 0
      }
      if ! git -C "$P_LANDING" cat-file -e "$reviewed^{commit}" 2>/dev/null \
        || ! git -C "$P_LANDING" merge-base --is-ancestor "$reviewed" "$main"; then
        printf 'project=%s refused=main in %s does not contain the reviewed line %s: join it first\n' "$name" "$P_LANDING" "$(short "$reviewed")"
        exit 0
      fi
      printf 'project=%s landing=%s copy=%s main=%s marker=%s line=%s head=%s\n' \
        "$name" "$P_LANDING" "$P_COPY" "$P_MAIN" "$P_MARKER" "$reviewed" "$main"
    ); then
      rc=1
      out="project=$name error=$(sed 's/^fm-reviewed-line: //' "$err" | paste -sd' ' -)"
    fi
    printf '%s\n' "$out"
  done
  return "$rc"
}

cmd_report() {
  local name out rc=0
  [ "$#" -eq 0 ] || { usage >&2; exit 2; }
  [ -f "$CONFIG_FILE" ] || return 0
  for name in $(configured_projects); do
    if ! out=$(
      load_project "$name"
      [ -n "$P_REMOTE" ] || exit 0
      publication_state
      morning_note || die "could not write the morning line for $name to $(morning_file)"
      [ "$PUB_OK" = 1 ] || printf '%s: %s\n' "$name" "$PUB_TEXT"
    ); then
      rc=1
    fi
    [ -z "$out" ] || printf '%s\n' "$out"
  done
  return "$rc"
}

cmd_init() {
  local name=${1:-} at='' target
  [ -n "$name" ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --at) [ "$#" -ge 2 ] || die '--at needs a commit' 2; at=$2; shift 2 ;;
      *) die "unknown init argument '$1'" 2 ;;
    esac
  done
  load_project "$name"
  ! git -C "$P_COPY" rev-parse --verify --quiet "$(marker_ref)" >/dev/null || die "$P_NAME already has a reviewed line ($P_MARKER in $P_COPY); only land and push move it"
  if [ -n "$at" ]; then
    target=$(git -C "$P_COPY" rev-parse --verify --quiet "$at^{commit}") || die "$at is not a commit in $P_COPY"
  else
    [ -n "$P_REMOTE" ] || die "$P_NAME has no cloud; name the reviewed point with --at"
    target=$(git -C "$P_COPY" rev-parse --verify --quiet "$(cloud_ref)^{commit}") || die "$P_COPY has no $(cloud_ref); fetch it first or name the point with --at"
  fi
  git -C "$P_COPY" update-ref -m "fm-reviewed-line: init" "$(marker_ref)" "$target" "$ZERO_SHA" || die "could not create $P_MARKER"
  record "event=init" "project=$P_NAME" "to=$target"
  printf '%s: reviewed line %s created at %s\n' "$P_NAME" "$P_MARKER" "$(short "$target")"
}

cmd_check() {
  local name=${1:-} run=${2:-} repair=0 reviewed out rc
  [ -n "$name" ] && [ -n "$run" ] || { usage >&2; exit 2; }
  shift 2
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repair) repair=1; shift ;;
      *) die "unknown check argument '$1'" 2 ;;
    esac
  done
  load_project "$name"
  load_run "$run"
  check_run_identity
  reviewed=$(git -C "$P_COPY" rev-parse --verify --quiet "$(marker_ref)^{commit}") || die "$P_NAME has no reviewed line; create it with init"
  load_rounds
  coverage_verdict "$reviewed" || exit 1
  if [ -s "$GAP_FILE" ] && [ "$repair" -eq 1 ]; then
    print_gap "$GAP_FILE"
    echo "asking the review tool for its own coverage repair" >&2
    rc=0
    out=$(no-mistakes axi respond --run "$run" --step review --action complete-coverage 2>&1) || rc=$?
    printf '%s\n' "$out" >&2
    [ "$rc" -eq 0 ] || die "the review tool refused its coverage repair (it runs only while the run is parked at the review gate with no open finding; settle the findings first)"
    load_rounds
    coverage_verdict "$reviewed" || exit 1
  fi
  if [ -s "$GAP_FILE" ]; then
    print_gap "$GAP_FILE"
    exit 1
  fi
  printf '%s: run %s round %s read every file changed since the reviewed line at %s after its last change\n' \
    "$P_NAME" "$run" "$LAST_ROUND" "$(short "$reviewed")"
}

cmd_land() {
  local id=${1:-} expected='' words='' actor meta landing name newest hold_rc run_row final
  local status_file line verb named retry refusal open
  [ -n "$id" ] || { usage >&2; exit 2; }
  printf -v retry ' %q' "$@"
  retry="bin/fm-reviewed-line.sh land$retry"
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --expected-head) [ "$#" -ge 2 ] || die '--expected-head needs a commit' 2; expected=$2; shift 2 ;;
      --captain-accepts) [ "$#" -ge 2 ] && [ -n "$2" ] || die '--captain-accepts needs his words' 2; words=$2; shift 2 ;;
      *) die "unknown land argument '$1'" 2 ;;
    esac
  done
  fm_lease_valid_id "$id" || die "'$id' is not a task id" 2
  meta="$STATE/$id.meta"
  status_file="$STATE/$id.status"
  [ -f "$meta" ] || die "no record for task $id at $meta"
  meta_value() { grep "^$1=" "$meta" 2>/dev/null | tail -1 | cut -d= -f2-; }

  # Who may land: main, or the supervision branch for a marked nightly review
  # while the captain's away record is live (bin/fm-lease-lib.sh).
  actor=$(fm_lease_actor) || exit "$FM_LEASE_REFUSE_EXIT"
  if [ "$actor" = branch ] && fm_lease_away_relocated && [ "$(meta_value nightly_review)" = 1 ]; then
    [ -z "$words" ] || die "only main passes unread files or commits made after the last review, and only with the captain's own words" "$FM_LEASE_REFUSE_EXIT"
    echo "note: the landing of nightly review $id proceeds for the supervision branch under the away-posture record; this script's own gates still apply" >&2
  else
    fm_lease_forbid_branch "nightly review landing (fm-reviewed-line)"
  fi
  [ "$(meta_value nightly_review)" = 1 ] \
    || die "task $id is not a nightly review (its record carries no nightly-review mark from fm-spawn --nightly-review); land it the ordinary way"

  lock_take "$STATE/.control-$id.lock"
  landing=$(meta_value project)
  [ -n "$landing" ] || die "task $id records no project"
  name=$(project_for_landing "$landing") || die "task $id's project $landing has no reviewed line configured in $CONFIG_FILE"
  load_project "$name"

  hold_rc=0
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-captain-hold.sh" open "$id" --distinguish-absent >/dev/null 2>&1 || hold_rc=$?
  case "$hold_rc" in
    0) die "task $id is still held for the captain; release it before landing" ;;
    1|3) ;;
    *) die "could not tell whether task $id is held for the captain; refusing" ;;
  esac
  if [ "$actor" = branch ]; then
    # Lines after the done report (suite results, housekeeping) do not hold the
    # landing; a later failed report or a question or blocker still open does.
    newest=$(newest_terminal_report "$status_file")
    status_line_verb "$newest" verb
    [ "$verb" = "done" ] || die "nightly review $id is not landed while away: its newest report is not a done report, so it waits for the captain"
    open=$(status_open_decisions "$status_file")
    [ -z "$open" ] || die "nightly review $id is not landed while away: a question or blocker after its done report is still open (${open%%$'\t'*}); it waits for the captain"
  fi

  # The run: the newest one on the task's branch, finished.
  local branch gate_url repo_id
  branch=$(meta_value branch)
  [ -n "$branch" ] || branch="fm/$id"
  gate_url=$(git -C "$P_LANDING" remote get-url no-mistakes 2>/dev/null) || die "the landing copy $P_LANDING has no no-mistakes remote"
  repo_id=$(basename "${gate_url%/}" .git)
  run_row=$(nm_query "select id from runs where repo_id=$(sql_quote "$repo_id") and branch=$(sql_quote "$branch") order by created_at desc limit 1") \
    || die "the review tool's record could not be read"
  [ -n "$run_row" ] || die "no review run on branch $branch of $P_NAME"
  load_run "$run_row"
  run_finished || die "the newest review run on $branch ($R_ID) is $R_STATUS, not finished"
  check_run_identity
  final=$R_HEAD

  if [ -n "$expected" ]; then
    [ "$expected" = "$final" ] || die "the run ended on $final, not the approved $expected"
  elif [ "$(meta_value yolo)" != on ]; then
    die "task $id lands on the captain's approval of one commit; pass --expected-head $final, the commit the run ended on"
  fi
  [ -z "$words" ] || [ -n "$expected" ] \
    || die "the captain's word passes only the commit he approved; pass --expected-head $final, the commit the run ended on, with --captain-accepts"
  # A local-only ready report, when there is one, must name the run's commit.
  line=$(fm_dod_local_newest_ready "$status_file" || true)
  case "$line" in
    *'ready in branch '*' at '*)
      named=${line##* at }
      named=${named%%[!0-9a-f]*}
      case "$final" in "$named"*) ;; *) die "the newest ready report names $named, but the review run ended on $final; land what the review read" ;; esac
      ;;
  esac
  # Nothing lands half done: the newest ready report declares its switch-ons and
  # each one it names is already applied (bin/fm-switch-on-lib.sh).
  [ -n "$line" ] || die "nightly review $id has no ready report in its status log, so its switch-ons are not declared; have the worker report ready with its switch-ons tag"
  refusal=$(fm_switch_on_landing_gate "$id" "$line" "$landing" "$retry") || die "$refusal"

  land_final "$id" "$final" "$words"
}

# The task's newest done or failed report, or nothing.
newest_terminal_report() {  # <status-file>
  local line verb last=''
  [ -f "$1" ] && [ -r "$1" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in *:*) ;; *) continue ;; esac
    status_line_verb "$line" verb
    case "$verb" in done|failed) last=$line ;; esac
  done < "$1"
  printf '%s\n' "$last"
}

# Verify run R_* against project P_*'s line, join main, move the line, publish
# it and record the move: land's and land-run's shared steps.
land_final() {  # <task-id or -> <final commit> <captain's words or empty>
  local id=$1 final=$2 words=$3 reviewed accepted=0 late_accepted='' late_count=0 ways join merge_commit before tree msg outcome
  # Preflight that needs no lock: the guard is installed before anything moves.
  guard_ok || die "the copy $P_COPY has no executable pre-push hook (its privacy guard); nothing moved"

  lock_take "$(git -C "$P_LANDING" rev-parse --absolute-git-dir)/fm-local-landing.lock"
  [ "$(cd "$P_COPY" && pwd -P)" = "$(cd "$P_LANDING" && pwd -P)" ] \
    || lock_take "$(git -C "$P_COPY" rev-parse --absolute-git-dir)/fm-reviewed-line.lock"

  reviewed=$(git -C "$P_COPY" rev-parse --verify --quiet "$(marker_ref)^{commit}") || die "$P_NAME has no reviewed line; create it with init"
  [ "$final" != "$reviewed" ] || die "the reviewed line is already at $(short "$final"); nothing to land"
  load_rounds
  if [ -n "$R_APPROVED" ] && [ "$R_APPROVED" != "$LAST_HEAD" ]; then
    die "the run's review was approved at $(short "$R_APPROVED"), but its last round read $(short "$LAST_HEAD")"
  fi
  coverage_verdict "$reviewed" || die "refused; nothing moved"
  post_review_commits "$final" || die "refused; nothing moved"
  [ ! -s "$GAP_FILE" ] || print_gap "$GAP_FILE"
  if [ -s "$GAP_FILE" ] || [ -s "$LATE_FILE" ]; then
    if [ -z "$words" ]; then
      ways=''
      [ ! -s "$GAP_FILE" ] || ways="run the review tool's repair at the gate or review these files"
      [ ! -s "$LATE_FILE" ] || ways="${ways:+$ways; }have a review round read the commit(s) made after the last review"
      die "refused; nothing moved. To land, $ways, or pass them only on the captain's word (--captain-accepts <his words> --expected-head $final)"
    fi
    if [ -s "$GAP_FILE" ]; then
      accepted=$(wc -l < "$GAP_FILE" | tr -d ' ')
      echo "passing $accepted unread file(s) on the captain's word" >&2
    fi
    if [ -s "$LATE_FILE" ]; then
      late_count=$(wc -l < "$LATE_FILE" | tr -d ' ')
      late_accepted=$(cut -d' ' -f1 "$LATE_FILE" | paste -sd, -)
      echo "passing $late_count commit(s) made after the last review on the captain's word: $late_accepted" >&2
    fi
  fi

  # Join main in the landing copy by a merge, never a rewrite.
  git -C "$P_LANDING" fetch --quiet --no-tags --no-write-fetch-head "$R_GATE" "$final" \
    || die "could not bring the reviewed commit into $P_LANDING; nothing moved"
  [ "$(git -C "$P_LANDING" symbolic-ref --quiet --short HEAD)" = "$P_MAIN" ] \
    || die "$P_LANDING is not on $P_MAIN; nothing moved"
  [ -z "$(git -C "$P_LANDING" status --porcelain | head -1)" ] \
    || die "$P_LANDING has uncommitted changes; nothing moved"
  before=$(git -C "$P_LANDING" rev-parse "refs/heads/$P_MAIN")
  if git -C "$P_LANDING" merge-base --is-ancestor "$final" "$before"; then
    join=contained merge_commit=$before
  elif git -C "$P_LANDING" merge-base --is-ancestor "$before" "$final"; then
    join=fast-forward merge_commit=$final
  else
    tree=$(git -C "$P_LANDING" merge-tree --write-tree --name-only "$before" "$final" 2>/dev/null) || {
      printf 'main and the reviewed work conflict in:\n%s\n' "$(printf '%s\n' "$tree" | sed '1d;/^$/,$d;s/^/  /')" >&2
      die "refused; nothing moved. Resolve the merge of $(short "$final") into $P_MAIN as ordinary work, land it, then land this review again"
    }
    tree=${tree%%$'\n'*}
    msg="Merge reviewed work at $(short "$final") into $P_MAIN

No-mistakes run $R_ID ($R_BRANCH) ended on $final.
It joins main by a merge so the reviewed commit keeps its identity."
    merge_commit=$(git -C "$P_LANDING" commit-tree "$tree" -p "$before" -p "$final" -m "$msg") || die "could not write the merge commit; nothing moved"
    join=merge
  fi
  if [ "$join" != contained ]; then
    git -C "$P_LANDING" read-tree -m -u "$before" "$merge_commit" || die "could not update $P_LANDING's files to the joined main; nothing moved"
    if ! git -C "$P_LANDING" update-ref -m "fm-reviewed-line: join reviewed $(short "$final")" "refs/heads/$P_MAIN" "$merge_commit" "$before"; then
      git -C "$P_LANDING" read-tree -m -u "$merge_commit" "$before" >/dev/null 2>&1 || true
      die "main moved during the landing; nothing moved"
    fi
  fi

  # Move the line in the captain's copy, then publish it.
  git -C "$P_COPY" fetch --quiet --no-tags --no-write-fetch-head "$R_GATE" "$final" \
    || die "main is joined, but the reviewed commit could not be brought into $P_COPY; the line did not move; land again"
  git -C "$P_COPY" update-ref -m "fm-reviewed-line: run $R_ID" "$(marker_ref)" "$final" "$reviewed" \
    || die "main is joined, but the reviewed line moved meanwhile; it did not move; land again"
  publish_line || true
  outcome=$PUSH_OUTCOME
  record "event=land" "project=$P_NAME" "task=$id" "run=$R_ID" "from=$reviewed" "to=$final" \
    "main=$join:$merge_commit" "after_review_files=$AFTER_REVIEW_FILES" "unread_accepted=$accepted" \
    "commits_accepted=$late_accepted" "words=$words" \
    "cloud=${P_REMOTE:+$P_REMOTE/$P_CLOUD_BRANCH}" "push=$outcome" "why=$PUSH_WHY" "guard=$P_GUARD" \
    || echo "fm-reviewed-line: warning: the record line could not be written to $RECORD_FILE" >&2
  publish_morning
  printf '%s: reviewed line moved %s -> %s (run %s); main %s' "$P_NAME" "$(short "$reviewed")" "$(short "$final")" "$R_ID" "$join"
  [ "$join" != merge ] || printf ' at %s' "$(short "$merge_commit")"
  if [ "$late_count" != 0 ]; then
    printf '; %s file(s) changed after the last review pass, in %s commit(s) passed on the captain'"'"'s word and any tool step' "$AFTER_REVIEW_FILES" "$late_count"
  elif [ "$AFTER_REVIEW_FILES" != 0 ]; then
    printf '; %s file(s) changed by the tool after its last review pass' "$AFTER_REVIEW_FILES"
  fi
  case "$outcome" in
    pushed) printf '; published to %s/%s\n' "$P_REMOTE" "$P_CLOUD_BRANCH" ;;
    none) printf '; no cloud\n' ;;
    *)
      printf '; NOT PUBLISHED: the push to %s/%s did not go through (%s): %s (in the morning report; once the cause is settled: %s push %s)\n' \
        "$P_REMOTE" "$P_CLOUD_BRANCH" "$outcome" "$PUSH_WHY" "$0" "$P_NAME"
      exit 4
      ;;
  esac
}

# After a push: today's morning line for the project, from the line's state.
publish_morning() {
  publication_state
  morning_note || echo "fm-reviewed-line: warning: the morning line could not be written to $(morning_file)" >&2
}

cmd_land_run() {
  local name=${1:-} run=${2:-} expected='' words=''
  [ -n "$name" ] && [ -n "$run" ] || { usage >&2; exit 2; }
  shift 2
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --expected-head) [ "$#" -ge 2 ] || die '--expected-head needs a commit' 2; expected=$2; shift 2 ;;
      --captain-accepts) [ "$#" -ge 2 ] && [ -n "$2" ] || die '--captain-accepts needs his words' 2; words=$2; shift 2 ;;
      *) die "unknown land-run argument '$1'" 2 ;;
    esac
  done
  fm_lease_forbid_branch "landing a review run with no marked task (fm-reviewed-line land-run)"
  [ -n "$expected" ] || die "land-run lands one approved commit: pass --expected-head <the commit the run ended on>" 2
  load_project "$name"
  load_run "$run"
  run_finished || die "run $R_ID is $R_STATUS, not finished"
  check_run_identity
  local marked
  marked=$(run_marked_task) \
    && die "run $R_ID is nightly review $marked's run, which lands only through its task, where its switch-ons are checked: bin/fm-reviewed-line.sh land $marked --expected-head $R_HEAD"
  [ "$expected" = "$R_HEAD" ] || die "the run ended on $R_HEAD, not the approved $expected"
  land_final - "$R_HEAD" "$words"
}

# Print the marked nightly review task whose record names this project's
# landing copy and the branch run $R_ID is on, or return 1.
run_marked_task() {
  local meta id branch landing here
  here=$(cd "$P_LANDING" && pwd -P) || return 1
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] || continue
    [ "$(grep '^nightly_review=' "$meta" | tail -1 | cut -d= -f2-)" = 1 ] || continue
    id=${meta##*/}
    id=${id%.meta}
    branch=$(grep '^branch=' "$meta" | tail -1 | cut -d= -f2-)
    [ "${branch:-fm/$id}" = "$R_BRANCH" ] || continue
    landing=$(grep '^project=' "$meta" | tail -1 | cut -d= -f2-)
    [ -n "$landing" ] && [ "$(cd "$landing" 2>/dev/null && pwd -P)" = "$here" ] || continue
    printf '%s\n' "$id"
    return 0
  done
  return 1
}

cmd_push() {
  local name=${1:-} reviewed cloud outcome
  [ -n "$name" ] && [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  fm_lease_forbid_branch "reviewed line push (fm-reviewed-line)"
  load_project "$name"
  [ -n "$P_REMOTE" ] || die "$P_NAME has no cloud to publish to"
  guard_ok || die "the copy $P_COPY has no executable pre-push hook (its privacy guard); nothing pushed"
  lock_take "$(git -C "$P_COPY" rev-parse --absolute-git-dir)/fm-reviewed-line.lock"
  reviewed=$(git -C "$P_COPY" rev-parse --verify --quiet "$(marker_ref)^{commit}") || die "$P_NAME has no reviewed line"
  cloud=$(git -C "$P_COPY" rev-parse --verify --quiet "$(cloud_ref)^{commit}" || true)
  if [ "$cloud" = "$reviewed" ]; then
    printf '%s: nothing to publish; %s/%s is at the reviewed line\n' "$P_NAME" "$P_REMOTE" "$P_CLOUD_BRANCH"
    return 0
  fi
  last_publication
  [ "$LAST_TO" = "$reviewed" ] \
    || die "no landing or push of $(short "$reviewed") is recorded, so the line was moved outside this script and no review covers it; nothing pushed. $(recorded_remedy)"
  publish_line || true
  outcome=$PUSH_OUTCOME
  record "event=push" "project=$P_NAME" "to=$reviewed" "cloud=$P_REMOTE/$P_CLOUD_BRANCH" "push=$outcome" "why=$PUSH_WHY" "guard=$P_GUARD" \
    || echo "fm-reviewed-line: warning: the record line could not be written to $RECORD_FILE" >&2
  publish_morning
  [ "$outcome" = pushed ] || die "the push of $(short "$reviewed") to $P_REMOTE/$P_CLOUD_BRANCH did not go through ($outcome): $PUSH_WHY (in the morning report)" 4
  printf '%s: published %s to %s/%s\n' "$P_NAME" "$(short "$reviewed")" "$P_REMOTE" "$P_CLOUD_BRANCH"
}

cmd_project() {
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  project_for_landing "$1" || die "$1 is the landing copy of no project in $CONFIG_FILE"
}

# --- main -------------------------------------------------------------------

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  status|pending|init|check|land|push|report|project) ;;
  land-run) set -- land_run "${@:2}" ;;
  *) usage >&2; exit 2 ;;
esac
{ command -v jq >/dev/null 2>&1 && command -v sqlite3 >/dev/null 2>&1; } || die "jq and sqlite3 are required"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-lease-lib.sh
. "$SCRIPT_DIR/fm-lease-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-security-log-lib.sh
. "$SCRIPT_DIR/fm-security-log-lib.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-reviewed-line.XXXXXX") || die "no scratch directory"
trap cleanup EXIT
AFTER_REVIEW_FILES=0
LATE_FILE="$WORK/late-commits"
: > "$LATE_FILE"
sub=$1
shift
"cmd_$sub" "$@"
