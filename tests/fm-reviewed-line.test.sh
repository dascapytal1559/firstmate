#!/usr/bin/env bash
# The reviewed line moves only to the exact commit a finished review run ended
# on, only with every changed file read after its last change, only as a
# straight fast-forward; the reviewed commit joins main by a merge, the line is
# pushed behind the copy's guard, and every move leaves one record line.
# Every repository here is a throwaway fixture, and the review tool's record is
# a made-up database in the tool's own shape (bin/fm-reviewed-line.sh header).
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-reviewed-line)
fm_git_identity fmtest fmtest@example.invalid
SCRIPT="$ROOT/bin/fm-reviewed-line.sh"
RUN_SEQ=0

# A fresh world: a bare "cloud", the captain's copy cloned from it, a landing
# copy (the same directory with --same, else a clone of the captain's copy), a
# gate repository for the review tool, and a home with config and state.
make_case() {  # <name> [--same]
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  NM="$CASE/nm"
  CLOUD="$CASE/cloud.git"
  COPY="$CASE/copy"
  GATE_ID=gate$RANDOM$RANDOM
  GATE="$NM/repos/$GATE_ID.git"
  mkdir -p "$HOME_DIR/state" "$HOME_DIR/data" "$HOME_DIR/config" "$NM/repos"
  fm_git_init_commit "$CASE/seed"
  printf 'one\n' > "$CASE/seed/a.txt"
  printf 'two\n' > "$CASE/seed/b.txt"
  git -C "$CASE/seed" add a.txt b.txt
  git -C "$CASE/seed" commit -qm 'seed files'
  git clone -q --bare "$CASE/seed" "$CLOUD"
  git clone -q "$CLOUD" "$COPY"
  if [ "${2:-}" = --same ]; then
    LAND=$COPY
  else
    LAND="$CASE/landing"
    git clone -q "$COPY" "$LAND"
  fi
  git init -q --bare "$GATE"
  git -C "$LAND" remote add no-mistakes "$GATE"
  git -C "$COPY" branch nightly-reviewed main
  printf 'proj landing=%s copy=%s main=main marker=nightly-reviewed cloud=origin/main upstream=none guard=none\n' "$LAND" "$COPY" \
    > "$HOME_DIR/config/reviewed-line"
  sqlite3 "$NM/state.sqlite" <<'SQL'
CREATE TABLE runs (id TEXT PRIMARY KEY, repo_id TEXT NOT NULL, branch TEXT NOT NULL, head_sha TEXT NOT NULL,
  base_sha TEXT NOT NULL, review_approved_head_sha TEXT, status TEXT NOT NULL, pr_url TEXT, pr_state TEXT,
  ci_ready_at INTEGER, last_pushed_sha TEXT, created_at INTEGER NOT NULL);
CREATE TABLE step_results (id TEXT PRIMARY KEY, run_id TEXT NOT NULL, step_name TEXT NOT NULL, step_order INTEGER NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending');
CREATE TABLE step_rounds (id TEXT PRIMARY KEY, step_result_id TEXT NOT NULL, round INTEGER NOT NULL,
  trigger_type TEXT NOT NULL, findings_json TEXT, reviewed_head_sha TEXT, duration_ms INTEGER NOT NULL, created_at INTEGER NOT NULL);
SQL
  WT="$CASE/worker"
  git -C "$LAND" worktree add -q -b fm/nightly "$WT" main
  TASK=nightly
  META="$HOME_DIR/state/$TASK.meta"
  STATUS="$HOME_DIR/state/$TASK.status"
  printf 'kind=ship\nmode=local-only\nyolo=on\nbranch=fm/nightly\nproject=%s\nworktree=%s\nnightly_review=1\n' "$LAND" "$WT" > "$META"
  AT=1790000000
  : > "$STATUS"
  BASE=$(git -C "$COPY" rev-parse main)
}

rl() {  # <script arguments>
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" NM_HOME="$NM" \
    bash "$SCRIPT" "$@"
}

work() {  # <file> <content> [<subject>]: the worker commits one change
  printf '%s\n' "$2" > "$WT/$1"
  git -C "$WT" add "$1"
  git -C "$WT" commit -qm "${3:-change $1}"
  git -C "$WT" rev-parse HEAD
}

daytime() {  # <file> <content>: an unreviewed landing on main in the landing copy
  printf '%s\n' "$2" > "$LAND/$1"
  git -C "$LAND" add "$1"
  git -C "$LAND" commit -qm "daytime $1"
}

# Record one run in the tool's shape: rounds given as "<head>|<read,paths>".
# The scope of the last round is every file changed from <base> to its head.
nm_run() {  # <status> <base> <final> <approved|-> <round>...
  local status=$1 base=$2 final=$3 approved=$4 rid sid n=0 r head paths scope json
  shift 4
  RUN_SEQ=$((RUN_SEQ + 1))
  rid=RUN$RUN_SEQ
  sid=SR$RUN_SEQ
  git -C "$WT" push -q --force "$GATE" "fm/nightly:refs/heads/fm/nightly"
  [ "$approved" != - ] || approved=''
  sqlite3 "$NM/state.sqlite" "insert into runs (id, repo_id, branch, head_sha, base_sha, review_approved_head_sha, status, created_at)
      values('$rid','$GATE_ID','fm/nightly','$final','0000000000000000000000000000000000000000',nullif('$approved',''),'$status',$((1790000000 + RUN_SEQ)));
    insert into step_results values('$sid','$rid','review',3,'completed');"
  for r in "$@"; do
    n=$((n + 1))
    head=${r%%|*} paths=${r#*|}
    scope=$(git -C "$WT" diff --name-only --no-renames "$base" "$head" 2>/dev/null | jq -R . | jq -sc .)
    json=$(jq -nc --arg base "$base" --arg paths "$paths" --argjson scope "$scope" \
      '{reviewed_paths: ($paths | split(",") | map(select(. != ""))), review_coverage_scope: {base_sha: $base, paths: $scope}}')
    sqlite3 "$NM/state.sqlite" "insert into step_rounds values('$sid-$n','$sid',$n,'auto_fix','${json//\'/\'\'}','$head',1,1);"
  done
  RUN=$rid
  # The worker reports its run done; land reads that report's switch-ons.
  say "done [switch-ons=none]: review run $rid ended"
}

# Make run $RUN a pull-request run parked at its ci step, the way the tool
# leaves one that waits for its pull request to merge: every step before ci
# completed, ci running, CI ready, the pull request open on the final commit.
pr_parked() {  # <final>
  sqlite3 "$NM/state.sqlite" "update runs set status='running', pr_url='https://example.invalid/pull/1', pr_state='open',
      ci_ready_at=1790000000, last_pushed_sha='$1' where id='$RUN';
    insert into step_results values('$RUN-push','$RUN','push',7,'completed');
    insert into step_results values('$RUN-pr','$RUN','pr',8,'completed');
    insert into step_results values('$RUN-ci','$RUN','ci',9,'running');"
}

say() {  # <status line after the stamp>
  AT=$((AT + 1))
  printf '%s\n' "${1%%:*} [at=$AT]:${1#*:}" >> "$STATUS"
}

marker() { git -C "$COPY" rev-parse nightly-reviewed; }
short_sha() { printf '%s\n' "${1:0:12}"; }
cloud() { git -C "$CLOUD" rev-parse main; }
landing_main() { git -C "$LAND" rev-parse main; }

assert_nothing_moved() {  # <what>
  [ "$(marker)" = "$BASE" ] || fail "$1 moved the reviewed line"
  [ "$(cloud)" = "$BASE" ] || fail "$1 pushed"
  [ "$(landing_main)" = "$LANDING_BEFORE" ] || fail "$1 moved main"
  [ ! -s "$HOME_DIR/data/reviewed-line.log" ] || fail "$1 wrote a record line"
}

expect_refused() {  # <label> <land arguments...>
  local label=$1 rc=0
  shift
  LANDING_BEFORE=$(landing_main)
  OUT=$(rl land "$TASK" "$@" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "$label: landing unexpectedly succeeded: $OUT"
  assert_nothing_moved "$label"
}

test_a_clean_review_lands_and_publishes() {
  local f out record
  make_case clean
  work a.txt 'one, reviewed' >/dev/null
  f=$(work b.txt 'two, reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt,b.txt"
  say "done [switch-ons=none]: ready in branch fm/nightly at $f"
  out=$(rl land "$TASK" 2>&1) || fail "a clean review was refused: $out"
  [ "$(marker)" = "$f" ] || fail 'the line did not move to the run'"'"'s final commit'
  [ "$(cloud)" = "$f" ] || fail 'the line was not pushed'
  [ "$(landing_main)" = "$f" ] || fail 'main did not take the reviewed commit by fast-forward'
  assert_contains "$out" 'published to origin/main' 'the outcome did not say it published'
  record=$(cat "$HOME_DIR/data/reviewed-line.log")
  [ "$(wc -l < "$HOME_DIR/data/reviewed-line.log" | tr -d ' ')" = 1 ] || fail "one move wrote more than one record line: $record"
  assert_contains "$record" "to=$f" 'the record does not name the reviewed commit'
  assert_contains "$record" "run=$RUN" 'the record does not name the run'
  assert_contains "$record" 'push=pushed' 'the record does not say it published'
  out=$(rl status proj) || fail "status failed: $out"
  assert_contains "$out" 'published (origin/main matches)' 'status did not show the line published'
  assert_contains "$out" 'main is 0 commit(s), 0 file(s) ahead of it' 'status did not show main level with the line'
  pass 'a finished review with every file read lands, moves the line to its final commit, publishes it and records one line'
}

test_a_review_lands_only_with_its_switch_ons_applied() {
  local f out
  make_case switch-ons
  f=$(work a.txt 'one, reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  say "done: ready in branch fm/nightly at $f"
  expect_refused 'an undeclared report'
  assert_contains "$OUT" 'does not declare its switch-ons' 'the refusal did not say the report is not ready'
  mkdir -p "$HOME_DIR/data/$TASK/private"
  printf '%s\n' '- the old rule' > "$HOME_DIR/data/rules.md"
  printf '%s\n' 'target: data/rules.md' 'label: rules.new' '--- present' '- the new rule' > "$HOME_DIR/data/$TASK/private/rules.md"
  say "done [switch-ons=rules.md]: ready in branch fm/nightly at $f"
  expect_refused 'an unapplied switch-on'
  assert_contains "$OUT" 'rules.md: data/rules.md does not contain its present text yet' 'the refusal did not name the switch-on'
  assert_contains "$OUT" "run again: bin/fm-reviewed-line.sh land $TASK" 'the refusal did not give the command to run again'
  printf '%s\n' '- the new rule' > "$HOME_DIR/data/rules.md"
  out=$(rl land "$TASK" 2>&1) || fail "a review with its switch-on applied was refused: $out"
  [ "$(marker)" = "$f" ] || fail 'the line did not move once the switch-on was applied'
  pass 'a nightly review lands only once its ready report declares its switch-ons and each one is applied'
}

test_daytime_work_joins_by_a_merge_and_keeps_the_reviewed_commit() {
  local f out m parents
  make_case merge --same
  f=$(work a.txt 'one, reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  daytime c.txt 'landed during the review'
  local day
  day=$(landing_main)
  out=$(rl land "$TASK" 2>&1) || fail "a review with later daytime work was refused: $out"
  m=$(landing_main)
  parents=$(git -C "$LAND" rev-list --parents -n1 "$m")
  [ "$parents" = "$m $day $f" ] || fail "main did not join the reviewed commit by a merge of ($day, $f): $parents"
  [ "$(marker)" = "$f" ] || fail 'the line did not move to the reviewed commit itself'
  [ "$(cloud)" = "$f" ] || fail 'the cloud did not get exactly the reviewed commit'
  [ "$(git -C "$LAND" show "$m:c.txt")" = 'landed during the review' ] || fail 'the merge lost the daytime work'
  [ -z "$(git -C "$LAND" status --porcelain)" ] || fail 'the join left the landing copy dirty'
  out=$(rl status proj)
  assert_contains "$out" 'main is 2 commit(s), 1 file(s) ahead of it' 'status did not count the unreviewed daytime work'
  pass 'daytime work landed during the review joins by a merge; the reviewed commit keeps its identity and only it is published'
}

test_a_conflict_with_main_moves_nothing() {
  local f
  make_case conflict
  f=$(work a.txt 'reviewed side')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  daytime a.txt 'daytime side'
  expect_refused 'a conflicting join'
  assert_contains "$OUT" 'conflict' 'the refusal did not name the conflict'
  assert_contains "$OUT" 'a.txt' 'the refusal did not name the conflicting file'
  pass 'a reviewed commit that conflicts with main moves nothing anywhere'
}

test_an_unread_file_holds_the_line_until_the_captain_passes_it() {
  local f out
  make_case gap
  work a.txt 'one, changed' >/dev/null
  f=$(work b.txt 'two, changed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  expect_refused 'a coverage gap'
  assert_contains "$OUT" 'b.txt' 'the refusal did not name the unread file'
  assert_contains "$OUT" 'never read after their last change' 'the refusal did not say why'
  expect_refused 'the captain'"'"'s word with no approved commit' --captain-accepts 'publish it, I read b myself'
  assert_contains "$OUT" "--expected-head $f" 'the refusal did not name the commit his word must be pinned to'
  out=$(rl land "$TASK" --expected-head "$f" --captain-accepts 'publish it, I read b myself' 2>&1) || fail "the captain's word did not pass the gap: $out"
  [ "$(marker)" = "$f" ] || fail 'the line did not move on the captain'"'"'s word'
  assert_grep 'unread_accepted=1' "$HOME_DIR/data/reviewed-line.log"
  assert_grep 'words=publish it, I read b myself' "$HOME_DIR/data/reviewed-line.log"
  pass 'a file the record shows never read holds the line, named, until the captain passes it in his own words'
}

test_credit_counts_only_reads_after_the_last_change() {
  local h1 h2
  make_case credit
  work a.txt 'one, first' >/dev/null
  h1=$(work b.txt 'two, first')
  h2=$(work a.txt 'one, fixed' 'no-mistakes(review): fix a')
  # Round 1 read both; round 2 re-read only b. a changed after round 1's read.
  nm_run completed "$BASE" "$h2" "$h2" "$h1|a.txt,b.txt" "$h2|b.txt"
  expect_refused 'a file changed after its only read'
  assert_contains "$OUT" 'a.txt' 'a file changed after its read was credited'
  assert_not_contains "$OUT" '  b.txt' 'a file read in the final round was named as unread'
  # Round 2 re-reads nothing but a; b's round-1 read still counts, unchanged since.
  make_case credit2
  work a.txt 'one, first' >/dev/null
  h1=$(work b.txt 'two, first')
  h2=$(work a.txt 'one, fixed' 'no-mistakes(review): fix a')
  nm_run completed "$BASE" "$h2" "$h2" "$h1|a.txt,b.txt" "$h2|a.txt"
  rl land "$TASK" >/dev/null 2>&1 || fail 'a file read in an earlier round and unchanged since was not credited'
  pass 'a read counts only when the file has not changed since; an earlier unchanged read counts as the tool'"'"'s repair does'
}

test_tool_post_review_edits_are_listed_and_other_commits_refused() {
  local h f out step
  make_case tool
  h=$(work a.txt 'one, reviewed')
  work README.md 'docs' 'no-mistakes(document): sync docs' >/dev/null
  f=$(work .lintrc 'lint' 'no-mistakes(lint): fix lint')
  nm_run completed "$BASE" "$f" "$h" "$h|a.txt"
  out=$(rl land "$TASK" 2>&1) || fail "the tool's own document and lint commits held the line: $out"
  [ "$(marker)" = "$f" ] || fail 'the line did not move to the run'"'"'s final commit'
  assert_grep 'after_review_files=2' "$HOME_DIR/data/reviewed-line.log"
  assert_grep 'commits_accepted=	' "$HOME_DIR/data/reviewed-line.log"
  make_case tool2
  h=$(work a.txt 'one, reviewed')
  f=$(work c.txt 'slipped in after the review')
  nm_run completed "$BASE" "$f" "$h" "$h|a.txt"
  expect_refused 'a non-tool commit after the last review'
  assert_contains "$OUT" 'no review round read it' 'the refusal did not say why'
  for step in test ci review; do
    make_case "tool-$step"
    h=$(work a.txt 'one, reviewed')
    f=$(work a.txt "one, changed by the $step step" "no-mistakes($step): fix after the review")
    nm_run completed "$BASE" "$f" "$h" "$h|a.txt"
    expect_refused "a $step-step commit after the last review"
    assert_contains "$OUT" "$(short_sha "$f")" "the $step-step refusal did not name the commit"
    assert_contains "$OUT" 'no review round read it' "the $step-step refusal did not say why"
    assert_contains "$OUT" '--captain-accepts' "the $step-step refusal did not name the captain's word as the way past it"
  done
  pass "only the tool's document and lint commits after the last review are listed, not held; a test, CI or review fix or any other commit there refuses"
}

test_a_commit_after_the_last_review_lands_only_on_the_captains_word() {
  local h t1 t2 f out rc record
  make_case late
  h=$(work a.txt 'one, reviewed')
  t1=$(work a.txt 'one, test fixed' 'no-mistakes(test): fix a failing test')
  t2=$(work b.txt 'two, slipped in')
  f=$(work README.md 'docs' 'no-mistakes(document): sync docs')
  nm_run completed "$BASE" "$f" "$h" "$h|a.txt"
  expect_refused 'commits after the last review, without his word'
  assert_contains "$OUT" "$(short_sha "$t1")" 'the refusal did not name the first late commit'
  assert_contains "$OUT" "$(short_sha "$t2")" 'the refusal did not name every late commit'
  assert_not_contains "$OUT" "commit $(short_sha "$f") (" "the refusal named the tool's own document commit"
  assert_contains "$OUT" '--captain-accepts' "the refusal did not name the captain's word as the way past it"
  rc=0; OUT=$(FM_SUPERVISION_ACTOR=branch rl land "$TASK" --captain-accepts 'fine' 2>&1) || rc=$?
  expect_code 6 "$rc" 'the supervision branch passing a late commit'
  assert_nothing_moved 'the supervision branch passing a late commit'
  expect_refused 'the captain'"'"'s word on late commits with no approved commit' --captain-accepts 'Yes, fine.'
  assert_contains "$OUT" "--expected-head $f" 'the refusal did not name the commit his word must be pinned to'
  out=$(rl land "$TASK" --expected-head "$f" --captain-accepts 'Yes, fine.' 2>&1) || fail "the captain's word did not pass the late commits: $out"
  [ "$(marker)" = "$f" ] || fail 'the line did not move to the run'"'"'s final commit on the captain'"'"'s word'
  [ "$(cloud)" = "$f" ] || fail 'the accepted landing did not publish'
  assert_contains "$out" "passed on the captain's word" 'the outcome did not say commits were passed on his word'
  record=$(cat "$HOME_DIR/data/reviewed-line.log")
  assert_contains "$record" "commits_accepted=$t1,$t2"$'\t' 'the record does not name each commit his word passed'
  assert_contains "$record" 'words=Yes, fine.' 'the record does not keep his words'
  assert_contains "$record" 'unread_accepted=0' 'the record counted unread files where there were none'
  # A merge after the last review is passed the same way, named.
  make_case late-merge
  h=$(work a.txt 'one, reviewed')
  git -C "$WT" checkout -q -b side "$h"
  t1=$(work c.txt 'from the side')
  git -C "$WT" checkout -q fm/nightly
  work b.txt 'two, on the branch' 'no-mistakes(lint): fix lint' >/dev/null
  git -C "$WT" merge -q --no-ff -m 'merge side' side
  f=$(git -C "$WT" rev-parse HEAD)
  nm_run completed "$BASE" "$f" "$h" "$h|a.txt"
  expect_refused 'a merge after the last review, without his word'
  assert_contains "$OUT" 'is a merge' 'the refusal did not say the late commit is a merge'
  # land-run takes only a run with no marked task; a marked one lands through
  # its task, as test_land_run_refuses_a_marked_tasks_run pins.
  rm -f "$META"
  out=$(rl land-run proj "$RUN" --expected-head "$f" --captain-accepts 'merge is fine' 2>&1) || fail "the captain's word did not pass a late merge through land-run: $out"
  [ "$(marker)" = "$f" ] || fail 'land-run did not move the line on the captain'"'"'s word'
  assert_grep "commits_accepted=$t1,$f" "$HOME_DIR/data/reviewed-line.log"
  # Another run's document step brought in by a merge is no step of this run.
  make_case late-merge-tool
  h=$(work a.txt 'one, reviewed')
  git -C "$WT" checkout -q -b other "$h"
  t1=$(work c.txt 'another run'"'"'s docs' 'no-mistakes(document): sync docs')
  git -C "$WT" checkout -q fm/nightly
  work b.txt 'two, on the branch' 'no-mistakes(lint): fix lint' >/dev/null
  git -C "$WT" merge -q --no-ff -m 'merge other' other
  f=$(git -C "$WT" rev-parse HEAD)
  nm_run completed "$BASE" "$f" "$h" "$h|a.txt"
  expect_refused 'a merged-in document commit, without his word'
  assert_contains "$OUT" "$(short_sha "$t1")" 'the refusal did not name the document commit the merge brought in'
  assert_contains "$OUT" 'through a merge' 'the refusal did not say the merge brought it in'
  rm -f "$META"
  out=$(rl land-run proj "$RUN" --expected-head "$f" --captain-accepts 'merge is fine' 2>&1) || fail "the captain's word did not pass a merged-in document commit: $out"
  assert_grep "commits_accepted=$t1,$f" "$HOME_DIR/data/reviewed-line.log"
  pass "a commit made after the last review holds the line, named, until main passes it on the captain's own words, which the record keeps beside each commit id"
}

test_an_unresolvable_round_head_credits_nothing() {
  local f rc=0 out bogus=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
  make_case lost-round
  work a.txt 'one, changed' >/dev/null
  f=$(work b.txt 'two, changed')
  # Round 1's head is in neither the copy nor the gate; round 2 re-read only b.
  nm_run completed "$BASE" "$f" "$f" "$bogus|a.txt,b.txt" "$f|b.txt"
  expect_refused 'a round whose head cannot be resolved'
  assert_contains "$OUT" "round 1's head $(short_sha "$bogus") is in neither the copy nor the gate" 'the refusal did not name the lost round'
  out=$(rl check proj "$RUN" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "check credited a round whose head cannot be resolved: $out"
  assert_contains "$out" 'is in neither the copy nor the gate' 'check did not name the lost round'
  pass 'a review round whose head cannot be resolved refuses the check and the landing instead of crediting what it read'
}

test_only_a_straight_fast_forward_moves_the_line() {
  local f other
  # The review began after the line: commits between were never reviewed.
  make_case late-base
  work a.txt 'unreviewed, before the review base' >/dev/null
  local late
  late=$(git -C "$WT" rev-parse HEAD)
  f=$(work b.txt 'reviewed')
  nm_run completed "$late" "$f" "$f" "$f|b.txt"
  expect_refused 'a review that began after the line'
  assert_contains "$OUT" 'not on the reviewed line' 'the refusal did not explain the late base'
  # The line moved elsewhere: the run is no longer a fast-forward of it.
  make_case diverged
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  other=$(git -C "$COPY" commit-tree "$(git -C "$COPY" rev-parse 'main^{tree}')" -p "$BASE" -m elsewhere)
  git -C "$COPY" update-ref refs/heads/nightly-reviewed "$other"
  BASE=$other
  LANDING_BEFORE=$(landing_main)
  local rc=0
  OUT=$(rl land "$TASK" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail 'a non-fast-forward move succeeded'
  [ "$(marker)" = "$other" ] || fail 'a refused non-fast-forward moved the line'
  [ "$(landing_main)" = "$LANDING_BEFORE" ] || fail 'a refused non-fast-forward moved main'
  pass 'the line moves only by a straight fast-forward from a review that began on it'
}

test_unfinished_or_mismatched_runs_refuse() {
  local f
  make_case unfinished
  f=$(work a.txt 'reviewed')
  nm_run running "$BASE" "$f" '-' "$f|a.txt"
  expect_refused 'a running review'
  assert_contains "$OUT" 'not finished' 'the refusal did not say the run is unfinished'
  make_case approved-elsewhere
  local h
  h=$(work a.txt 'reviewed')
  f=$(work b.txt 'fixed after approval' 'no-mistakes(review): late fix')
  nm_run completed "$BASE" "$f" "$f" "$h|a.txt"
  expect_refused 'a review fix no round read'
  make_case report-mismatch
  h=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$h" "$h" "$h|a.txt"
  f=$(work z.txt 'more work after the run')
  say "done [switch-ons=none]: ready in branch fm/nightly at $f"
  expect_refused 'a ready report naming another commit'
  assert_contains "$OUT" 'land what the review read' 'the refusal did not say why'
  make_case unmarked
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  sed -i.bak '/^nightly_review=/d' "$META"
  expect_refused 'a task with no nightly-review mark'
  assert_contains "$OUT" 'not a nightly review' 'the refusal did not say why'
  make_case yolo-off
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  sed -i.bak 's/^yolo=on/yolo=off/' "$META"
  expect_refused 'a yolo-off landing with no approved commit'
  rl land "$TASK" --expected-head "$f" >/dev/null 2>&1 || fail 'a yolo-off landing naming the run'"'"'s commit refused'
  pass 'an unfinished run, a fix no round read, a report naming other work, an unmarked task and an unapproved landing all refuse'
}

test_a_run_waiting_only_on_its_pull_request_lands() {
  local f
  make_case pr-parked
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  pr_parked "$f"
  sqlite3 "$NM/state.sqlite" "update runs set ci_ready_at=null where id='$RUN'"
  expect_refused 'a pull-request run whose CI is not ready'
  assert_contains "$OUT" 'is running, not finished' 'the refusal did not say the run is unfinished'
  sqlite3 "$NM/state.sqlite" "update runs set ci_ready_at=1790000000, last_pushed_sha='$BASE' where id='$RUN'"
  expect_refused 'a pull-request run whose pull request holds another commit'
  assert_contains "$OUT" 'is running, not finished' 'a pull-request run whose pull request holds another commit: refused for another reason'
  sqlite3 "$NM/state.sqlite" "update runs set last_pushed_sha='$f', pr_state='closed' where id='$RUN'"
  expect_refused 'a pull-request run whose pull request is closed'
  assert_contains "$OUT" 'is running, not finished' 'a pull-request run whose pull request is closed: refused for another reason'
  sqlite3 "$NM/state.sqlite" "update runs set pr_state='open' where id='$RUN'; update step_results set status='running' where id='$RUN-pr'"
  expect_refused 'a pull-request run with another step still open'
  assert_contains "$OUT" 'is running, not finished' 'a pull-request run with another step still open: refused for another reason'
  sqlite3 "$NM/state.sqlite" "update step_results set status='completed' where id='$RUN-pr'"
  rl land "$TASK" >/dev/null 2>&1 || fail "a run waiting only on its open pull request did not land: $(rl land "$TASK" 2>&1)"
  [ "$(marker)" = "$f" ] || fail 'the reviewed line did not move to the run'"'"'s commit'
  [ "$(cloud)" = "$f" ] || fail 'the reviewed commit was not pushed, which is what merges the pull request'
  pass 'a run that waits only on its own open pull request, CI ready and carrying the final commit, lands; any other open step refuses'
}

# The tool leaves review_approved_head_sha null on a run nobody approved, and a
# pull-request run carries its pull request's address beside it: an empty
# column must stay empty, not pass its neighbour's value along.
test_a_run_with_no_approved_commit_and_a_pull_request_reads_its_own_columns() {
  local f out
  make_case pr-no-approval
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" - "$f|a.txt"
  pr_parked "$f"
  out=$(rl land "$TASK" 2>&1) || fail "a pull-request run with no approved commit, parked at ci, was refused: $out"
  [ "$(marker)" = "$f" ] || fail 'the reviewed line did not move to the parked run'"'"'s commit'
  make_case completed-pr-no-approval
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" - "$f|a.txt"
  sqlite3 "$NM/state.sqlite" "update runs set pr_url='https://example.invalid/pull/2', pr_state='merged' where id='$RUN'"
  out=$(rl land "$TASK" 2>&1) || fail "a completed pull-request run with no approved commit was refused: $out"
  [ "$(marker)" = "$f" ] || fail 'the reviewed line did not move to the completed run'"'"'s commit'
  pass 'a run with no approved commit and a pull-request address reads each column as itself and lands'
}

test_the_guard_is_required_and_runs() {
  local f hooks out
  make_case guard
  sed -i.bak 's/guard=none/guard=required/' "$HOME_DIR/config/reviewed-line"
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  expect_refused 'a copy with no guard installed'
  assert_contains "$OUT" 'privacy guard' 'the refusal did not name the missing guard'
  hooks=$(git -C "$COPY" rev-parse --path-format=absolute --git-common-dir)/hooks
  mkdir -p "$hooks"
  printf '#!/bin/sh\necho guard-ran >> "%s"\nexit 0\n' "$CASE/guard.log" > "$hooks/pre-push"
  chmod +x "$hooks/pre-push"
  out=$(rl land "$TASK" 2>&1) || fail "a guarded copy refused: $out"
  [ -s "$CASE/guard.log" ] || fail 'the push skipped the copy'"'"'s guard'
  pass 'a project that requires the privacy guard moves nothing without it, and its push runs through it'
}

morning() { printf '%s/data/morning/%s.md\n' "$HOME_DIR" "$(date +%F)"; }

# Install a pre-push hook in the captain's copy that runs <script body>.
copy_hook() {  # <script body>
  local hooks
  hooks=$(git -C "$COPY" rev-parse --path-format=absolute --git-common-dir)/hooks
  mkdir -p "$hooks"
  printf '#!/bin/sh\n%s\n' "$1" > "$hooks/pre-push"
  chmod +x "$hooks/pre-push"
}

test_a_failed_push_is_visible_and_retried() {
  local f out rc=0 extra
  make_case push-fail
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  extra=$(git -C "$CLOUD" commit-tree "$(git -C "$CLOUD" rev-parse 'main^{tree}')" -p "$BASE" -m 'pushed by hand elsewhere')
  git -C "$CLOUD" update-ref refs/heads/main "$extra"
  out=$(rl land "$TASK" 2>&1) || rc=$?
  [ "$rc" -eq 4 ] || fail "a rejected push exited $rc, not 4: $out"
  [ "$(marker)" = "$f" ] || fail 'the line did not move before its push'
  assert_contains "$out" 'did not go through (rejected): origin refused it' 'the landing did not say the cloud refused the push'
  assert_grep 'push=rejected' "$HOME_DIR/data/reviewed-line.log"
  assert_grep 'why=origin refused it: [rejected]' "$HOME_DIR/data/reviewed-line.log"
  assert_grep '- **proj not published:**' "$(morning)"
  git -C "$COPY" fetch -q origin
  out=$(rl status proj)
  assert_contains "$out" 'NOT PUBLISHED: reviewed is 1 commit(s) ahead of origin/main' 'status hid the missed push'
  assert_contains "$out" 'holds 1 commit(s) not on the reviewed line' 'status hid the cloud'"'"'s stray commit'
  assert_contains "$out" 'was refused: origin refused it' 'status did not say why the push did not go through'
  git -C "$CLOUD" update-ref refs/heads/main "$BASE"
  git -C "$COPY" fetch -q --prune origin '+refs/heads/main:refs/remotes/origin/main'
  out=$(rl push proj 2>&1) || fail "the retry failed: $out"
  [ "$(cloud)" = "$f" ] || fail 'the retry did not publish the line'
  [ "$(grep -c 'event=push' "$HOME_DIR/data/reviewed-line.log")" = 1 ] || fail 'the retry wrote no record line'
  assert_grep '- **proj published after all:**' "$(morning)"
  out=$(rl push proj 2>&1) || fail "a second retry failed: $out"
  assert_contains "$out" 'nothing to publish' 'a published line was pushed again'
  pass 'a refused push leaves the line moved, exits 4 with the reason, and shows in status and the morning report until push retries it'
}

test_a_guard_stop_is_recorded_shown_and_reported() {
  local f out rc=0
  make_case guard-stop
  sed -i.bak 's/guard=none/guard=required/' "$HOME_DIR/config/reviewed-line"
  copy_hook 'echo "privacy guard: 1 finding stopped (rule private-term, finding f1)" >&2; exit 1'
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  out=$(rl land "$TASK" 2>&1) || rc=$?
  [ "$rc" -eq 4 ] || fail "a guard-stopped push exited $rc, not 4: $out"
  [ "$(marker)" = "$f" ] || fail 'the line did not move before its push'
  [ "$(cloud)" = "$BASE" ] || fail 'a stopped push reached the cloud'
  assert_contains "$out" 'did not go through (stopped)' 'the landing did not say the guard stopped the push'
  assert_grep 'push=stopped' "$HOME_DIR/data/reviewed-line.log"
  assert_grep "why=the copy's pre-push hook (its privacy guard) said: privacy guard: 1 finding stopped (rule private-term, finding f1)" "$HOME_DIR/data/reviewed-line.log"
  out=$(rl status proj)
  assert_contains "$out" 'NOT PUBLISHED: reviewed is 1 commit(s) ahead of origin/main' 'status hid the stopped push'
  assert_contains "$out" 'was stopped before anything was sent: the copy'"'"'s pre-push hook (its privacy guard) said: privacy guard: 1 finding stopped' 'status did not say the guard stopped it'
  assert_grep '## Pushes after review' "$(morning)"
  assert_grep '- **proj not published:** the reviewed line is 1 commit(s) ahead of origin/main' "$(morning)"
  assert_grep 'privacy guard: 1 finding stopped' "$(morning)"
  rc=0; out=$(rl report 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the report failed: $out"
  [ "$(grep -c 'proj not published' "$(morning)")" = 1 ] || fail 'the report wrote a second morning line for the same stop'
  copy_hook 'exit 0'
  out=$(rl push proj 2>&1) || fail "the retry after the stop was settled failed: $out"
  [ "$(cloud)" = "$f" ] || fail 'the retry did not publish the line'
  assert_grep '- **proj published after all:**' "$(morning)"
  pass 'a push the privacy guard stops is recorded with its words, shown by status and put in the morning report at once, once a day'
}

# The known case (5 and 9 Dec): after an upstream merge the guard stops on
# upstream authors' commits until the copy's upstream remote-tracking branch
# holds them. This hook stands in for that rule of the guard.
test_an_upstream_merge_pushes_once_upstream_is_fetched() {
  local up u f out rc=0
  make_case upstream
  sed -i.bak 's/guard=none/guard=required/' "$HOME_DIR/config/reviewed-line"
  up="$CASE/upstream.git"
  git clone -q --bare "$CLOUD" "$up"
  git clone -q "$up" "$CASE/up-work"
  printf 'upstream work\n' > "$CASE/up-work/u.txt"
  git -C "$CASE/up-work" add u.txt
  GIT_AUTHOR_EMAIL=someone@upstream.invalid git -C "$CASE/up-work" commit -qm 'upstream change'
  git -C "$CASE/up-work" push -q origin HEAD:main
  u=$(git -C "$up" rev-parse main)
  git -C "$COPY" remote add upstream "$up"
  # shellcheck disable=SC2016 # the hook's own shell expands these
  copy_hook 'while read -r _ local _ remote; do
  for c in $(git rev-list "$local" --not --remotes=origin --remotes=upstream); do
    [ "$(git log -1 --format=%ae "$c")" = fmtest@example.invalid ] && continue
    echo "privacy guard: commit $c has an author address that is not a noreply address" >&2; exit 1
  done
done
exit 0'
  git -C "$WT" fetch -q "$up" main
  git -C "$WT" merge -q --no-edit FETCH_HEAD
  f=$(git -C "$WT" rev-parse HEAD)
  nm_run completed "$BASE" "$f" "$f" "$f|u.txt"
  out=$(rl land "$TASK" 2>&1) || rc=$?
  [ "$rc" -eq 4 ] || fail "with no upstream configured the stand-in guard should have stopped the push, exit $rc: $out"
  assert_contains "$out" 'did not go through (stopped)' 'the stop on upstream authors was not named'
  sed -i.bak 's/upstream=none/upstream=upstream\/main/' "$HOME_DIR/config/reviewed-line"
  out=$(rl push proj 2>&1) || fail "the push with upstream fetched first was stopped: $out"
  [ "$(cloud)" = "$f" ] || fail 'the line was not published'
  [ "$(git -C "$COPY" rev-parse refs/remotes/upstream/main)" = "$u" ] || fail 'the push did not fetch upstream first'
  git -C "$COPY" remote remove upstream
  rl status proj >/dev/null 2>&1 && fail 'a project naming an upstream its copy lacks was accepted'
  pass 'a project naming its upstream fetches it before every push, so the guard passes over upstream authors'"'"' commits'
}

# The 2-4 Dec nights: the line was moved by hand and its push never ran. No
# review covers such a commit, so push refuses it ("Nothing reaches the cloud
# unreviewed"); setting the line back to its recorded commit settles it.
test_a_line_moved_by_hand_is_caught_in_the_morning() {
  local f out rc=0
  make_case by-hand
  f=$(work a.txt 'reviewed')
  git -C "$COPY" fetch -q "$WT" HEAD
  git -C "$COPY" update-ref refs/heads/nightly-reviewed "$f"
  out=$(rl status proj)
  assert_contains "$out" "NOT PUBLISHED: reviewed is 1 commit(s) ahead of origin/main; no landing or push of $(short_sha "$f") is recorded" 'status did not show the unrecorded move'
  [ ! -e "$(morning)" ] || fail 'status wrote to the morning report'
  out=$(rl push proj 2>&1) || rc=$?
  expect_code 1 "$rc" 'a push of a line nothing recorded'
  assert_contains "$out" "no landing or push of $(short_sha "$f") is recorded, so the line was moved outside this script and no review covers it; nothing pushed. Settle how it moved; nothing records nightly-reviewed at all" 'the refusal did not say why'
  [ "$(cloud)" = "$BASE" ] || fail 'a line moved by hand was pushed'
  assert_absent "$HOME_DIR/data/reviewed-line.log" 'a refused push wrote a record line'
  git -C "$COPY" branch -D -q nightly-reviewed
  rl init proj >/dev/null 2>&1 || fail 'init failed'
  git -C "$COPY" update-ref refs/heads/nightly-reviewed "$f"
  out=$(rl report 2>&1) || fail "the report failed: $out"
  assert_contains "$out" 'proj: NOT PUBLISHED' 'the report did not print the unpublished line'
  assert_grep "- **proj not published:** the reviewed line is 1 commit(s) ahead of origin/main; no landing or push of $(short_sha "$f") is recorded, so the line was moved outside this script and never pushed. Push refuses it. Settle how it moved and set nightly-reviewed back to its last recorded commit $(short_sha "$BASE")." "$(morning)" 'the morning line did not name the recorded commit to go back to'
  assert_no_grep 'bin/fm-reviewed-line.sh push proj' "$(morning)" 'the morning line advised pushing a line moved by hand'
  rc=0
  out=$(rl push proj 2>&1) || rc=$?
  expect_code 1 "$rc" 'a push of a line moved by hand past its init'
  [ "$(cloud)" = "$BASE" ] || fail 'a line moved by hand past its init was pushed'
  assert_no_grep 'event=push' "$HOME_DIR/data/reviewed-line.log" 'a refused push wrote a record line'
  git -C "$COPY" update-ref refs/heads/nightly-reviewed "$BASE"
  out=$(rl report 2>&1) || fail "the report failed: $out"
  [ -z "$out" ] || fail "the report printed a published line: $out"
  [ "$(grep -c 'published after all' "$(morning)")" = 1 ] || fail 'the morning report did not say the line was published after all, once'
  rm -f "$HOME_DIR/config/reviewed-line"
  out=$(rl report 2>&1) || fail "the report failed with no projects configured: $out"
  pass 'a line moved outside the script is named by status and the morning report, and push refuses it until it is back at a recorded commit'
}

test_init_and_status_without_a_line() {
  local out
  make_case init
  git -C "$COPY" branch -D -q nightly-reviewed
  out=$(rl status proj)
  assert_contains "$out" 'no reviewed line' 'status did not report the missing line'
  out=$(rl init proj 2>&1) || fail "init failed: $out"
  [ "$(marker)" = "$(cloud)" ] || fail 'init did not start the line at the cloud'
  rl init proj >/dev/null 2>&1 && fail 'init moved an existing line'
  git -C "$COPY" branch -D -q nightly-reviewed
  git -C "$COPY" commit -q --allow-empty -m 'ahead of the cloud'
  rl init proj --at "$(git -C "$COPY" rev-parse HEAD)" >/dev/null 2>&1 || fail 'init --at failed'
  out=$(rl status proj)
  assert_contains "$out" 'NOT PUBLISHED: reviewed is 1 commit(s) ahead of origin/main; init set the line there and nothing has pushed it since' 'status misnamed a line init set ahead of the cloud'
  pass 'init creates a missing line at the cloud and never moves an existing one; a line it sets ahead of the cloud shows as never pushed'
}

away_land() { FM_SUPERVISION_ACTOR=branch rl land "$TASK" "$@"; }
go_away() {
  FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" "$ROOT/bin/fm-afk-contract.sh" enter \
    --words 'Okay, I am going to bed.' >/dev/null 2>&1 || fail 'away entry failed'
}

test_the_supervisor_lands_a_finished_review_only_while_away() {
  local f rc=0 out
  make_case away
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  say "done [switch-ons=none]: ready in branch fm/nightly at $f"
  LANDING_BEFORE=$(landing_main)
  out=$(away_land 2>&1) || rc=$?
  [ "$rc" -eq 6 ] || fail "the supervisor landed while the captain was present (exit $rc): $out"
  assert_nothing_moved 'an attended supervisor landing'
  go_away
  say 'needs-decision: one finding needs the captain'
  rc=0
  out=$(away_land 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "a review with a question for the captain landed while away: $out"
  assert_nothing_moved 'a landing with a question open'
  say "done [switch-ons=none]: ready in branch fm/nightly at $f"
  rc=0
  out=$(away_land --captain-accepts 'anything' 2>&1) || rc=$?
  [ "$rc" -eq 6 ] || fail "the supervisor passed unread files (exit $rc): $out"
  out=$(away_land 2>&1) || fail "the supervisor's away landing refused: $out"
  assert_contains "$out" 'proceeds for the supervision branch' 'the away landing did not say why it proceeds'
  [ "$(cloud)" = "$f" ] || fail 'the away landing did not publish'
  pass 'the supervisor lands and publishes a finished review with no open question while the captain is away, and never otherwise'
}

test_lines_after_the_done_report_hold_only_when_they_ask() {
  local f rc out
  make_case away-after-done
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  say "done [switch-ons=none]: ready in branch fm/nightly at $f"
  go_away
  say 'blocked [key=suite]: the whole suite cannot start'
  rc=0
  out=$(away_land 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "a review with an open blocker after its done report landed while away: $out"
  assert_contains "$out" 'still open (suite)' 'the refusal did not name the open blocker'
  say 'resolved [key=suite]: the suite started'
  say 'failed: the suite run broke the copy'
  rc=0
  out=$(away_land 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "a review whose newest report is failed landed while away: $out"
  say "done [switch-ons=none]: ready in branch fm/nightly at $f"
  say 'working: whole suite running after the review'
  say 'note: whole suite finished, 2 failures kept as findings'
  out=$(away_land 2>&1) || fail "housekeeping lines after the done report held the landing: $out"
  [ "$(cloud)" = "$f" ] || fail 'the away landing did not publish'
  pass 'while away, lines after the done report hold the landing only when a question or blocker stays open or a failed report follows'
}

test_check_runs_the_tools_repair_first() {
  local f fake out rc=0
  make_case check
  work a.txt 'one, reviewed' >/dev/null
  f=$(work b.txt 'two, reviewed')
  nm_run fixing "$BASE" "$f" '-' "$f|a.txt"
  out=$(rl check proj "$RUN" 2>&1) && fail "check passed a gap: $out"
  assert_contains "$out" 'b.txt' 'check did not name the unread file'
  fake="$CASE/bin"
  mkdir -p "$fake"
  cat > "$fake/no-mistakes" <<EOF
#!/bin/sh
echo "\$*" >> "$CASE/nm-calls"
json='{"reviewed_paths":["b.txt"],"review_coverage_scope":{"base_sha":"$BASE","paths":["a.txt","b.txt"]}}'
sqlite3 "$NM/state.sqlite" "insert into step_rounds values('SR$RUN_SEQ-9','SR$RUN_SEQ',9,'coverage','\$json','$f',1,1);"
EOF
  chmod +x "$fake/no-mistakes"
  out=$(PATH="$fake:$PATH" rl check proj "$RUN" --repair 2>&1) || fail "check did not pass after the repair: $out"
  assert_grep "respond --run $RUN --step review --action complete-coverage" "$CASE/nm-calls"
  printf '#!/bin/sh\necho "refused: findings are open" >&2\nexit 1\n' > "$fake/no-mistakes"
  make_case check-refused
  work a.txt 'one, again' >/dev/null
  f=$(work b.txt 'two, again')
  nm_run fixing "$BASE" "$f" '-' "$f|a.txt"
  out=$(PATH="$fake:$PATH" rl check proj "$RUN" --repair 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail 'check passed when the tool refused its repair'
  assert_contains "$out" 'refused its coverage repair' 'check did not say the repair was refused'
  [ "$(marker)" = "$BASE" ] || fail 'check moved the line'
  pass "check asks for the tool's own coverage repair first and passes only when nothing is left out"
}

test_a_run_from_another_project_refuses() {
  local f out
  make_case foreign
  f=$(work a.txt 'reviewed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  git init -q --bare "$CASE/other-gate.git"
  git -C "$LAND" remote set-url no-mistakes "$CASE/other-gate.git"
  out=$(rl check proj "$RUN" 2>&1) && fail "check accepted another repository's run: $out"
  assert_contains "$out" 'belongs to another repository' 'the refusal did not say why'
  pass 'a run whose gate is not the project'"'"'s own is refused'
}

test_land_run_lands_an_unmarked_run_for_main_only() {
  local f out rc record
  # Last night's run finished before the line was switched on: no marked task
  # record, and its reviewed commit already on main.
  make_case land-run
  f=$(work a.txt 'reviewed before the switch-on')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  rm -f "$META"
  git -C "$LAND" merge -q --ff-only fm/nightly
  LANDING_BEFORE=$(landing_main)
  rc=0; out=$(rl land-run proj "$RUN" 2>&1) || rc=$?
  expect_code 2 "$rc" 'land-run with no approved commit'
  rc=0; out=$(rl land-run proj "$RUN" --expected-head "$BASE" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "land-run moved to a commit the run did not end on: $out"
  assert_contains "$out" 'not the approved' 'the refusal did not say the commit differs'
  rc=0; out=$(FM_SUPERVISION_ACTOR=branch rl land-run proj "$RUN" --expected-head "$f" 2>&1) || rc=$?
  expect_code 6 "$rc" 'land-run from the supervision branch'
  [ "$(marker)" = "$BASE" ] || fail 'a refused land-run moved the line'
  [ "$(cloud)" = "$BASE" ] || fail 'a refused land-run pushed'
  [ "$(landing_main)" = "$LANDING_BEFORE" ] || fail 'a refused land-run moved main'
  out=$(rl land-run proj "$RUN" --expected-head "$f" 2>&1) || fail "land-run refused a finished, fully read run: $out"
  [ "$(marker)" = "$f" ] || fail 'land-run did not move the line to the run'"'"'s final commit'
  [ "$(cloud)" = "$f" ] || fail 'land-run did not publish the line'
  [ "$(landing_main)" = "$LANDING_BEFORE" ] || fail 'land-run moved a main that already held the reviewed commit'
  assert_contains "$out" 'main contained' 'the outcome did not say main already held the commit'
  record=$(cat "$HOME_DIR/data/reviewed-line.log")
  assert_contains "$record" 'task=-' 'the record does not show the landing had no task'
  assert_contains "$record" "run=$RUN" 'the record does not name the run'
  # The same verification as land: an unread file holds it without his words.
  make_case land-run-gap
  work a.txt 'one, changed' >/dev/null
  f=$(work b.txt 'two, changed')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  rm -f "$META"
  LANDING_BEFORE=$(landing_main)
  rc=0; OUT=$(rl land-run proj "$RUN" --expected-head "$f" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "land-run passed an unread file: $OUT"
  assert_contains "$OUT" 'b.txt' 'the refusal did not name the unread file'
  assert_nothing_moved 'a land-run with an unread file'
  pass 'land-run lands a finished run with no marked task, with the same checks, for main only and only on a named commit'
}

# A marked nightly review's run lands only through its task, where its
# switch-ons are checked: land-run refuses it before anything moves.
test_land_run_refuses_a_marked_tasks_run() {
  local f rc
  make_case land-run-marked
  f=$(work a.txt 'reviewed by the marked task')
  nm_run completed "$BASE" "$f" "$f" "$f|a.txt"
  LANDING_BEFORE=$(landing_main)
  rc=0; OUT=$(rl land-run proj "$RUN" --expected-head "$f" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "land-run landed a marked nightly review's run: $OUT"
  assert_contains "$OUT" "bin/fm-reviewed-line.sh land $TASK" 'the refusal did not name the task landing'
  assert_nothing_moved 'a land-run of a marked task'"'"'s run'
  pass 'land-run refuses a marked nightly review'"'"'s run and names the task landing'
}

test_help_and_bad_requests() {
  local rc
  rl --help | grep -q 'fm-reviewed-line.sh land <task-id>' || fail 'help does not show usage'
  rl --help | grep -q 'fm-reviewed-line.sh land-run <project> <run-id>' || fail 'help does not show land-run'
  rc=0; rl >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" 'no subcommand'
  rc=0; rl land >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" 'land with no task'
  make_case bad
  printf 'proj landing=relative copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' "$COPY" > "$HOME_DIR/config/reviewed-line"
  rl status proj >/dev/null 2>&1 && fail 'a relative landing path was accepted'
  printf 'proj landing=%s copy=%s main=main marker=nightly-reviewed cloud=none guard=none\n' "$LAND" "$COPY" > "$HOME_DIR/config/reviewed-line"
  rl status proj >/dev/null 2>&1 && fail 'a project with no upstream setting was accepted'
  pass 'help prints the usage, and bad requests and configuration are refused'
}

fm_test_run test_a_clean_review_lands_and_publishes \
  test_daytime_work_joins_by_a_merge_and_keeps_the_reviewed_commit \
  test_a_conflict_with_main_moves_nothing \
  test_an_unread_file_holds_the_line_until_the_captain_passes_it \
  test_credit_counts_only_reads_after_the_last_change \
  test_tool_post_review_edits_are_listed_and_other_commits_refused \
  test_a_commit_after_the_last_review_lands_only_on_the_captains_word \
  test_an_unresolvable_round_head_credits_nothing \
  test_only_a_straight_fast_forward_moves_the_line \
  test_unfinished_or_mismatched_runs_refuse \
  test_a_run_waiting_only_on_its_pull_request_lands \
  test_a_run_with_no_approved_commit_and_a_pull_request_reads_its_own_columns \
  test_the_guard_is_required_and_runs \
  test_a_failed_push_is_visible_and_retried \
  test_a_guard_stop_is_recorded_shown_and_reported \
  test_an_upstream_merge_pushes_once_upstream_is_fetched \
  test_a_line_moved_by_hand_is_caught_in_the_morning \
  test_init_and_status_without_a_line \
  test_the_supervisor_lands_a_finished_review_only_while_away \
  test_lines_after_the_done_report_hold_only_when_they_ask \
  test_check_runs_the_tools_repair_first \
  test_a_run_from_another_project_refuses \
  test_land_run_lands_an_unmarked_run_for_main_only \
  test_land_run_refuses_a_marked_tasks_run \
  test_help_and_bad_requests \
  test_a_review_lands_only_with_its_switch_ons_applied
