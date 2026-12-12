#!/usr/bin/env bash
# Behavior tests for bin/fm-night.sh: the night's date and review window, the
# briefs and fm-spawn arguments of each night job, what a night skips or
# refuses, the per-night record that keeps a second call from starting twice,
# the bedtime backstop's check, the dry run, and the bedtime queue.
#
# A stand-in fm-spawn.sh in a symlinked bin records each start's arguments;
# fm-brief.sh, fm-dispatch-resolve.sh and fm-reviewed-line.sh are the real ones.
# The backlog case puts the real fm-spawn.sh back, with a stand-in terminal.
# FM_NIGHT_NOW pins the clock; TZ pins its zone.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-night)
export TZ=UTC
NL='
'

at() {  # <YYYY-MM-DD HH:MM>: epoch in TZ
  date -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s 2>/dev/null || date -d "$1:00" +%s
}

# A home with one project reviewed after landing (main two commits past its
# reviewed line), a night plan of one review, one sync and one scout, and a
# bin whose fm-spawn.sh records its arguments and exits STANDIN_RC.
make_world() {  # <name>
  W="$TMP_ROOT/$1"
  HOME_DIR="$W/home" PROJ="$W/proj" BIN="$W/bin"
  mkdir -p "$HOME_DIR/state" "$HOME_DIR/data" "$HOME_DIR/config/night-briefs" "$BIN"
  fm_test_tasks_toml "$HOME_DIR/.tasks.toml"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$HOME_DIR/data/backlog.md"
  git init -q -b main "$PROJ"
  git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base
  git -C "$PROJ" branch nightly-reviewed
  git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'Land the first change'
  git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'Land the second change'
  printf 'proj landing=%s copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' "$PROJ" "$PROJ" \
    > "$HOME_DIR/config/reviewed-line"
  cat > "$HOME_DIR/config/night-plan" <<'EOF'
# test plan
day-end 06:00
review-window 18:00-07:00
profile harness=claude model=claude-opus-5-5 effort=high why=nightly routine job, default lane
intent-night "{words}" ({date}, about {time}). This task is part of the routine the bedtime triggers.
intent-now "{words}" ({date}, about {time}). This task is a review and deploy now.
job proj-review kind=review project=proj mode=local-only yolo=on base-branch=nightly-reviewed task=proj-nightly-{night}
job proj-sync kind=sync project=../proj yolo=on task=proj-sync-{night}
job weekly kind=scout project=. nights=sat task=weekly-{night}
EOF
  printf '%s\n' "## Captain's intent" 'Standing words for the review.' '' '## Firstmate spec' \
    'Review {marker}..{head} in {copy} ({count} commits):' '{commits}' '[prev] Last time: {prev_task}.' \
    > "$HOME_DIR/config/night-briefs/proj-review.md"
  printf '%s\n' 'Run {home}/bin/fm-reviewed-line.sh check {project} <run id> --repair before approving.' \
    > "$HOME_DIR/config/night-briefs/review-tail.md"
  printf '%s\n' "## Captain's intent" 'Standing words for the sync.' '' '## Firstmate spec' 'Merge upstream; report at {data}/report.md.' \
    > "$HOME_DIR/config/night-briefs/proj-sync.md"
  printf '%s\n' "## Captain's intent" 'Weekly words.' '' '## Firstmate spec' 'Run the whole suite.' \
    > "$HOME_DIR/config/night-briefs/weekly.md"
  local f
  for f in "$ROOT/bin"/*; do ln -s "$f" "$BIN/${f##*/}"; done
  rm -f "$BIN/fm-spawn.sh"
  cat > "$BIN/fm-spawn.sh" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> '$W/spawns'
mkdir -p '$HOME_DIR/data/'"\$1"
[ "\${STANDIN_RC:-0}" -ne 0 ] || printf 'launch\n' > '$HOME_DIR/data/'"\$1"/launch-brief.md
[ "\${STANDIN_RC:-0}" -ne 75 ] || echo "deferred: the away-posture record caps working workers"
[ "\${STANDIN_RC:-0}" -eq 0 ] || [ "\${STANDIN_RC:-0}" -eq 75 ] || echo "error: the stand-in refused"
exit "\${STANDIN_RC:-0}"
SH
  chmod +x "$BIN/fm-spawn.sh"
  : > "$W/spawns"
}

night() {  # <clock "YYYY-MM-DD HH:MM"> <args...>
  local clock=$1
  shift
  FM_HOME="$HOME_DIR" FM_ROOT_OVERRIDE="$ROOT" FM_NIGHT_NOW="$(at "$clock")" "$BIN/fm-night.sh" "$@"
}

# assert_line <extended regex> <file> <msg>: a line of <file> matches.
assert_line() {
  grep -E -- "$1" "$2" >/dev/null || fail "$3: $(cat "$2" 2>/dev/null)"
}

# 01:25 on Thu 10 Dec is the night of Wed 9 Dec: the review and sync start
# with their night flags, the weekly scout is not due, and each brief carries
# the words, the range and the filled spec.
test_a_night_starts_each_due_job_with_its_brief() {
  local out rc=0 brief
  make_world starts
  out=$(night '2026-12-10 01:25' start --words 'Im going to bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the night start exited $rc: $out"
  assert_contains "$out" "night 20261209" "the night's date with the 06:00 day end"
  assert_contains "$out" "started proj-review as proj-nightly-20261209" "the review start line"
  assert_contains "$out" "started proj-sync as proj-sync-20261209" "the sync start line"
  assert_not_contains "$out" "weekly" "a Saturday job started on a Wednesday night"
  assert_grep "proj-nightly-20261209 $PROJ --mode local-only --yolo on --harness claude --model claude-opus-5-5 --effort high --dispatch-override nightly routine job, default lane --upkeep --close-on-refusal --base-branch nightly-reviewed --nightly-review --start-by 07:00" "$W/spawns" "the review's spawn arguments"
  assert_line "^proj-sync-20261209 $W/home/\.\./proj --mode local-only --yolo on .* --upkeep --close-on-refusal --upstream-sync$" "$W/spawns" "the sync's spawn arguments"
  brief="$HOME_DIR/data/proj-nightly-20261209/brief.md"
  assert_grep '"Im going to bed" (10 Dec, about 01:25). This task is part of the routine the bedtime triggers.' "$brief" "the intent line"
  assert_grep 'Standing words for the review.' "$brief" "the standing words"
  assert_line "^Review nightly-reviewed\.\.[0-9a-f]{10} in $PROJ \(2 commits\):$" "$brief" "the range"
  assert_line '^[0-9a-f]{10} Land the second change$' "$brief" "the commit list"
  assert_grep "fm-reviewed-line.sh check proj <run id> --repair" "$brief" "the review tail"
  assert_no_grep 'Last time' "$brief" "a [prev] line kept with no earlier task"
  assert_no_regex '\{TASK\}|\{FIRSTMATE_SPEC\}' "$brief" "a placeholder left in the brief"
  assert_line '^Base branch: nightly-reviewed' "$brief" "the base branch line"
  assert_present "$HOME_DIR/data/proj-nightly-20261209/dispatch-resolution.json" "no dispatch record"
  assert_grep "$(printf 'proj-review\tstarted\tproj-nightly-20261209\t2 commits')" "$HOME_DIR/data/nights/20261209.tsv" "the record line"
  pass "a night starts each due job once, with its night flags and a brief filled from its brief file"
}

# A second call starts nothing again; a failed start is retried under its own
# id with its brief rewritten; a deferred start counts as started.
test_a_second_call_starts_only_what_is_missing() {
  local out rc=0
  make_world again
  out=$(STANDIN_RC=1 night '2026-12-10 01:25' start --words 'Im going to bed' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a night with failed starts exited $rc: $out"
  assert_contains "$out" "FAILED proj-review (proj-nightly-20261209): fm-spawn.sh exited 1: error: the stand-in refused" "the failure line"
  rc=0
  out=$(night '2026-12-10 01:40' start --words 'Im going to bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the retry exited $rc: $out"
  assert_contains "$out" "started proj-review as proj-nightly-20261209" "the retry kept the failed start's id"
  rc=0
  out=$(STANDIN_RC=75 night '2026-12-10 01:50' start --words 'Im going to bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the third call exited $rc: $out"
  assert_contains "$out" "already proj-review started tonight as proj-nightly-20261209" "an already started job"
  [ "$(grep -c '^proj-nightly' "$W/spawns")" -eq 2 ] || fail "the review was spawned again: $(cat "$W/spawns")"
  pass "a second call starts only what is missing, and a failed start is retried under its own id"
}

# The 30 Nov daytime start: a review outside the window is refused with the
# rule's reason, while the sync still starts; --now starts it anyway, and the
# night's own start does not count it.
test_a_review_waits_for_the_night_unless_it_is_now() {
  local out rc=0
  make_world window
  out=$(night '2026-11-30 15:24' start --words 'go' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a daytime start exited $rc: $out"
  assert_contains "$out" "refused proj-review: outside the review window 18:00-07:00: a review not started by 07:00 waits for the next night" "the refusal"
  assert_contains "$out" "started proj-sync" "the sync started by day"
  assert_no_regex '^proj-nightly' "$W/spawns" "a review spawned by day"
  rc=0
  out=$(night '2026-11-30 23:00' check 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "a daytime refusal answered the night's check: $out"
  assert_contains "$out" "proj-review (not started tonight: its refused line is from the day)" "the daytime refusal in the check"
  rc=0
  out=$(night '2026-11-30 15:30' start --now --only proj-review --words 'review and deploy now' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a now review exited $rc: $out"
  assert_contains "$out" "started proj-review now as proj-nightly-20261130" "the now review"
  assert_line '^proj-nightly-20261130 .* --nightly-review$' "$W/spawns" "a now review carried a start-by"
  assert_grep 'This task is a review and deploy now.' "$HOME_DIR/data/proj-nightly-20261130/brief.md" "the now intent line"
  git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'Land an evening change'
  rc=0
  out=$(night '2026-11-30 23:10' start --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the bedtime after a now review exited $rc: $out"
  assert_contains "$out" "started proj-review as proj-nightly-20261130b" "the night's review after a now review takes the next free id"
  assert_grep 'Last time: proj-nightly-20261130.' "$HOME_DIR/data/proj-nightly-20261130b/brief.md" "the [prev] line naming the job's last launched task"
  out=$(night '2026-11-30 15:31' start --now --only proj-sync --words 'x' 2>&1) && fail "--now started a sync"
  assert_contains "$out" "--now starts review jobs only" "--now on a sync"
  pass "a review outside the window waits for the night, and a now review starts at once without counting as the night's"
}

# Nothing landed since the reviewed line: skipped. A project with a reviewed
# line and no review job waits for firstmate. --skip records the stated reason.
test_skips_and_gaps_are_stated() {
  local out rc=0
  make_world skips
  git -C "$PROJ" branch -f nightly-reviewed main
  printf 'other landing=%s copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' "$PROJ" "$PROJ" \
    >> "$HOME_DIR/config/reviewed-line"
  out=$(night '2026-12-12 23:10' start --words 'night' --skip proj-sync='upstream is on hold tonight' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a night with a project left out exited $rc: $out"
  assert_contains "$out" "skipped proj-review: nothing landed since the reviewed line" "nothing landed"
  assert_contains "$out" "noted proj-sync: upstream is on hold tonight" "a skipped job"
  assert_contains "$out" "started weekly as weekly-20261212" "the Saturday scout"
  assert_line '^weekly-20261212 .* --scout --harness claude' "$W/spawns" "the scout's spawn arguments"
  assert_contains "$out" "WAITING FOR FIRSTMATE review:other: other has a reviewed line" "a project with no review job"
  pass "nothing landed, a skipped job and a project with no review job each get a stated outcome"
}

# The backstop: no record, then a night whose syncs never started (6 Dec), are
# refused naming what to run; a complete night, a noted job and an away entry
# made by day pass.
test_the_check_holds_the_bedtime_turn_until_every_start_is_answered() {
  local out rc=0
  make_world check
  out=$(night '2026-12-10 01:25' check 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "a night with no record exited $rc: $out"
  assert_contains "$out" "the night routine has not started for night 20261209" "no record"
  rc=0
  out=$(night '2026-12-10 14:00' check --since "$(at '2026-12-10 14:00')" 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "an away entry by day was checked as a bedtime: $out"
  night '2026-12-10 01:25' start --words 'bed' --only proj-review >/dev/null 2>&1 || fail "the review start failed"
  rc=0
  out=$(night '2026-12-10 01:30' check --since "$(at '2026-12-10 01:26')" 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "a night whose sync never started exited $rc: $out"
  assert_contains "$out" "proj-sync (not started)" "the missing sync"
  assert_contains "$out" "fm-night.sh start --words-file" "the command that settles it"
  assert_not_contains "$out" "proj-review" "the started review named as open"
  night '2026-12-10 01:31' note proj-sync --reason 'upstream is frozen for the release' >/dev/null || fail "note failed"
  rc=0
  out=$(night '2026-12-10 01:32' check 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a night with every start answered exited $rc: $out"
  pass "the check holds the bedtime turn until every planned start has a task or a stated reason"
}

# The dry run plans and renders every brief, prints each exact spawn, and
# writes nothing: no spawn, no record, no task folder.
test_the_dry_run_changes_nothing() {
  local out rc=0 dir
  make_world dry
  out=$(FM_HOME="$HOME_DIR" FM_ROOT_OVERRIDE="$ROOT" "$BIN/fm-night.sh" start --dry-run --at 2026-12-02T04:30 --words 'ok im going to bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the dry run exited $rc: $out"
  assert_contains "$out" "DRY RUN" "the dry-run banner"
  assert_contains "$out" "night 20261201" "the replayed night"
  assert_contains "$out" "would start proj-review as proj-nightly-20261201" "the planned review"
  assert_contains "$out" "fm-spawn.sh proj-nightly-20261201 $PROJ --mode local-only" "the printed spawn"
  dir=$(printf '%s\n' "$out" | sed -n 's/^DRY RUN.*under //p')
  assert_present "$dir/proj-nightly-20261201/brief.md" "the rendered brief"
  [ ! -s "$W/spawns" ] || fail "the dry run spawned: $(cat "$W/spawns")"
  assert_absent "$HOME_DIR/data/nights" "the dry run wrote a record"
  assert_absent "$HOME_DIR/data/proj-nightly-20261201" "the dry run wrote a task folder"
  out=$(night '2026-12-02 04:30' start --at 2026-12-02T04:30 --words x 2>&1) && fail "--at was accepted without --dry-run"
  assert_contains "$out" "--at replays a past night and needs --dry-run" "--at without --dry-run"
  pass "the dry run plans every start and changes nothing"
}

# A queued bedtime item is held "At bedtime" with its start recorded; the
# night clears the hold and runs that start. An item held with no recorded
# start waits for firstmate, and the check names it until it is noted.
test_queued_bedtime_work_starts_at_bedtime() {
  local out rc=0
  make_world queue
  FM_HOME="$HOME_DIR" "$ROOT/bin/fm-tasks-axi.sh" add bed-task 'A task for bedtime' --repo proj >/dev/null 2>&1 \
    || fail "could not add the backlog item"
  FM_HOME="$HOME_DIR" "$ROOT/bin/fm-tasks-axi.sh" add bed-other 'A step by hand' --repo proj >/dev/null 2>&1 \
    || fail "could not add the second backlog item"
  FM_HOME="$HOME_DIR" "$ROOT/bin/fm-tasks-axi.sh" hold bed-other --kind future --reason 'At bedtime: restart the board server' >/dev/null 2>&1 \
    || fail "could not hold the second item"
  out=$(night '2026-12-09 20:00' queue bed-task --reason 'run the long sweep' -- bed-task "$PROJ" --mode local-only --yolo on --harness claude 2>&1) \
    || fail "queue failed: $out"
  assert_contains "$out" "queued bed-task for bedtime" "the queue line"
  rc=0
  out=$(night '2026-12-10 01:25' start --only bedtime --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a night with an item waiting for firstmate exited $rc: $out"
  assert_contains "$out" "started bedtime:bed-task as bed-task" "the queued start"
  assert_line "^bed-task $PROJ --mode local-only --yolo on --harness claude --close-on-refusal$" "$W/spawns" "the recorded spawn arguments"
  assert_contains "$out" "WAITING FOR FIRSTMATE bedtime:bed-other: no recorded start (bin/fm-night.sh queue); its hold says: At bedtime: restart the board server" "an item with no recorded start"
  night '2026-12-10 01:26' start --only proj-review --only proj-sync --words bed >/dev/null 2>&1 || fail "the night jobs failed"
  rc=0
  out=$(night '2026-12-10 01:27' check 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "the check passed an item waiting for firstmate: $out"
  assert_contains "$out" "bedtime:bed-other (waiting" "the open item"
  night '2026-12-10 01:28' note bedtime:bed-other --started board-restart >/dev/null || fail "note failed"
  night '2026-12-10 01:29' check >/dev/null 2>&1 || fail "the check still refused after the note"
  pass "queued bedtime work starts at bedtime, and an item with no recorded start is held open until firstmate answers it"
}

# A "now" review the fleet defers is the captain's, not the night's: that
# evening's bedtime still starts the night's review, and a failed "now" start
# is retried under its own id.
test_a_deferred_now_review_leaves_the_night_its_own() {
  local out rc=0
  make_world deferred-now
  out=$(STANDIN_RC=75 night '2026-11-30 15:30' start --now --only proj-review --words 'review and deploy now' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a deferred now review exited $rc: $out"
  assert_contains "$out" "deferred proj-review (proj-nightly-20261130)" "the deferred now review"
  assert_grep "$(printf 'proj-review\tdeferred-now\tproj-nightly-20261130')" "$HOME_DIR/data/nights/20261130.tsv" "the now record line"
  rc=0
  out=$(night '2026-11-30 23:00' check 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "a deferred now review answered the night's check: $out"
  assert_contains "$out" "proj-review (not started)" "the night's review still open"
  rc=0
  out=$(night '2026-11-30 23:10' start --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the bedtime after a deferred now review exited $rc: $out"
  assert_not_contains "$out" "already proj-review" "the deferred now review counted as the night's"
  assert_contains "$out" "started proj-review as proj-nightly-20261130b" "the night's own review"
  rc=0
  out=$(STANDIN_RC=1 night '2026-11-30 23:20' start --now --only proj-review --words 'now again' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a failed now review exited $rc: $out"
  assert_contains "$out" "FAILED proj-review (proj-nightly-20261130c)" "the failed now review"
  night '2026-11-30 23:30' check >/dev/null 2>&1 || fail "a failed now review reopened the night's started review"
  rc=0
  out=$(night '2026-11-30 23:40' start --now --only proj-review --words 'now again' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the now retry exited $rc: $out"
  assert_contains "$out" "started proj-review now as proj-nightly-20261130c" "the now retry kept its failed start's id"
  pass "a now review's outcome, deferred or failed, never stands for the night's review"
}

# Text a placeholder inserts is never read for placeholders: a landed commit
# subject naming {night} or {date}, words holding an & or naming {task} or the
# scaffold's {FIRSTMATE_SPEC}, and a note naming {marker} all reach the brief as
# written.
test_inserted_text_is_never_filled_again() {
  local out rc=0 brief
  make_world fill-once
  git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'Land {night} and {date} as words'
  out=$(night '2026-12-10 01:25' start --only proj-review --words 'journal done & bed {task} {FIRSTMATE_SPEC}' --note 'proj-review=Mind {marker} literally' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a night with braces in inserted text exited $rc: $out"
  brief="$HOME_DIR/data/proj-nightly-20261209/brief.md"
  assert_line '^[0-9a-f]{10} Land \{night\} and \{date\} as words$' "$brief" "the commit subject as landed"
  assert_grep '"journal done & bed {task} {FIRSTMATE_SPEC}" (10 Dec, about 01:25).' "$brief" "the captain's words as said"
  assert_grep 'Mind {marker} literally' "$brief" "the note as written"
  [ "$(grep -c '^Review nightly-reviewed' "$brief")" -eq 1 ] || fail "the spec was inserted more than once: $(cat "$brief")"
  printf '%s\n' "## Captain's intent" 'Words.' '' '## Firstmate spec' 'Use {nonsense}.' > "$HOME_DIR/config/night-briefs/proj-sync.md"
  rc=0
  out=$(night '2026-12-10 01:30' start --only proj-sync --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a brief file with an unknown placeholder exited $rc: $out"
  assert_contains "$out" "the placeholder {nonsense} is unknown" "the unknown placeholder"
  pass "every placeholder is filled in one pass, and only a brief file's own unknown placeholder refuses a job"
}

# Every --note and --skip for a job is kept whole: several lines, and one given
# again. One for a job the plan does not have is refused before anything starts.
test_every_note_and_skip_is_kept_in_full() {
  local out rc=0 brief record
  make_world notes
  out=$(night '2026-12-10 01:25' start --words 'bed' \
    --note "proj-review=First paragraph.${NL}${NL}Second paragraph: do not land X." --note 'proj-review=A later thought.' \
    --skip "proj-sync=Upstream is frozen${NL}until Monday." --skip 'proj-sync=He said so twice.' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a night with long notes exited $rc: $out"
  brief=$(cat "$HOME_DIR/data/proj-nightly-20261209/brief.md")
  assert_contains "$brief" "First paragraph.${NL}${NL}Second paragraph: do not land X.${NL}${NL}A later thought." "both notes, whole and in order"
  record=$(grep "$(printf 'proj-sync\tnoted')" "$HOME_DIR/data/nights/20261209.tsv")
  assert_contains "$record" "Upstream is frozen until Monday." "every line of the first reason"
  assert_contains "$record" "He said so twice." "the second reason"
  : > "$W/spawns"
  rc=0
  out=$(night '2026-12-10 23:10' start --words 'bed' --note 'proj-reveiw=Do not land X.' 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "a note for no job exited $rc: $out"
  assert_contains "$out" "names no job of the night plan: proj-reveiw" "the misnamed note"
  [ ! -s "$W/spawns" ] || fail "a night with a misnamed note started work: $(cat "$W/spawns")"
  pass "every note and skip reaches the night in full, and one for no job is refused"
}

# The backlog cannot be read: the night says so, its check holds the turn, and
# the next call that reads it answers that line and no other.
test_an_unreadable_backlog_holds_the_night_until_it_is_read() {
  local out rc=0
  make_world backlog
  night '2026-12-10 01:20' start --only proj-review --only proj-sync --words bed >/dev/null 2>&1 || fail "the night jobs failed"
  printf 'other landing=%s copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' "$PROJ" "$PROJ" \
    >> "$HOME_DIR/config/reviewed-line"
  rm "$BIN/fm-fleet-snapshot.sh"
  printf '#!/bin/sh\nexit 1\n' > "$BIN/fm-fleet-snapshot.sh"
  chmod +x "$BIN/fm-fleet-snapshot.sh"
  out=$(night '2026-12-10 01:25' start --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a night with an unreadable backlog exited $rc: $out"
  rc=0
  out=$(night '2026-12-10 01:26' check 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "the check passed a night whose queued work was never read: $out"
  assert_contains "$out" "bedtime (failed: the backlog could not be read" "the unread backlog in the check"
  ln -sf "$ROOT/bin/fm-fleet-snapshot.sh" "$BIN/fm-fleet-snapshot.sh"
  night '2026-12-10 01:27' start --words 'bed' >/dev/null 2>&1
  rc=0
  out=$(night '2026-12-10 01:28' check 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "reading the backlog answered the project with no review: $out"
  assert_contains "$out" "review:other (waiting" "the line the backlog does not answer"
  assert_not_contains "$out" "bedtime (" "the backlog's own line after it was read"
  pass "an unreadable backlog holds the night open until a later call reads it, which answers nothing else"
}

# A project found uncovered is answered by the call that finds it covered; the
# one still uncovered stays open.
test_a_project_covered_later_is_settled() {
  local out rc=0 name
  make_world cover-later
  for name in other third; do
    printf '%s landing=%s copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' "$name" "$PROJ" "$PROJ" \
      >> "$HOME_DIR/config/reviewed-line"
  done
  night '2026-12-10 01:25' start --words 'bed' >/dev/null 2>&1 && fail "a night with two projects uncovered exited 0"
  printf '%s\n' 'job other-review kind=review project=other mode=local-only yolo=on task=other-nightly-{night}' \
    >> "$HOME_DIR/config/night-plan"
  cp "$HOME_DIR/config/night-briefs/proj-review.md" "$HOME_DIR/config/night-briefs/other-review.md"
  out=$(night '2026-12-10 01:30' start --words 'bed' 2>&1)
  assert_contains "$out" "started other-review as other-nightly-20261209" "the review added"
  rc=0
  out=$(night '2026-12-10 01:31' check 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "the check passed with a project still uncovered: $out"
  assert_contains "$out" "review:third (waiting" "the project still uncovered"
  assert_not_contains "$out" "review:other" "the project covered since"
  night '2026-12-10 01:32' note review:third --reason 'he reviews it himself' >/dev/null || fail "note failed"
  night '2026-12-10 01:33' check >/dev/null 2>&1 || fail "the check still refused a night with every project answered"
  pass "a project covered by a later call is settled, and one still uncovered stays open"
}

# A queued item whose start fails has lost its hold and its recorded start; the
# next call puts the start back and runs it with the same arguments.
test_a_failed_bedtime_start_is_retried() {
  local out rc=0
  make_world retry-item
  FM_HOME="$HOME_DIR" "$ROOT/bin/fm-tasks-axi.sh" add bed-task 'A task for bedtime' --repo proj >/dev/null 2>&1 \
    || fail "could not add the backlog item"
  night '2026-12-09 20:00' queue bed-task --reason 'run the long sweep' -- bed-task "$PROJ" --mode local-only --yolo on --harness claude >/dev/null 2>&1 \
    || fail "queue failed"
  out=$(STANDIN_RC=1 night '2026-12-10 01:25' start --only bedtime --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a failed bedtime start exited $rc: $out"
  assert_contains "$out" "FAILED bedtime:bed-task (bed-task)" "the failed start"
  night '2026-12-10 01:26' start --only bedtime --dry-run --words 'bed' 2>&1 | grep -F 'would start bedtime:bed-task' >/dev/null \
    || fail "the dry run left out the start to retry"
  rc=0
  out=$(night '2026-12-10 01:30' start --only bedtime --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the retry exited $rc: $out"
  assert_contains "$out" "started bedtime:bed-task as bed-task" "the retried start"
  [ "$(grep -cx "bed-task $PROJ --mode local-only --yolo on --harness claude --close-on-refusal" "$W/spawns")" -eq 2 ] \
    || fail "the retry did not run the same start again: $(cat "$W/spawns")"
  out=$(night '2026-12-10 01:31' start --only bedtime --words 'bed' 2>&1) || fail "a call after the retry failed: $out"
  [ "$(grep -c '^bed-task' "$W/spawns")" -eq 2 ] || fail "a started item was started again: $(cat "$W/spawns")"
  pass "a bedtime item whose start failed is started again by the next call, once"
}

# The test plan's window (18:00-07:00) runs past its day end (06:00): a start
# at 06:30 belongs to the night that is ending, so it never answers the
# coming night.
test_a_window_past_the_day_end_keeps_one_night() {
  local out rc=0
  make_world window-end
  out=$(night '2026-12-10 06:30' start --only proj-review --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a start at 06:30 exited $rc: $out"
  assert_contains "$out" "night 20261209" "the night a 06:30 start belongs to"
  assert_contains "$out" "started proj-review as proj-nightly-20261209" "the 06:30 review"
  git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'Land a day change'
  rc=0
  out=$(night '2026-12-10 23:00' start --only proj-review --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "that evening's start exited $rc: $out"
  assert_contains "$out" "night 20261210" "the evening's night"
  assert_contains "$out" "started proj-review as proj-nightly-20261210" "the evening's own review"
  out=$(night '2026-12-10 07:00' start --only proj-review --words 'bed' 2>&1) || true
  assert_contains "$out" "night 20261210" "a start at the window's end opens the next night"
  pass "every start inside one review window belongs to one night, even past the day end"
}

# Every configured project is accounted for: one whose entry cannot be read
# fails by name, the projects after it are still read, and a review job not
# due tonight does not cover its project.
test_every_reviewed_project_is_accounted_for_tonight() {
  local out rc=0
  make_world coverage
  printf 'broken landing=%s copy=%s main=main marker=nightly-reviewed cloud=none guard=none\n' "$PROJ" "$PROJ" \
    >> "$HOME_DIR/config/reviewed-line"
  printf 'other landing=%s copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' "$PROJ" "$PROJ" \
    >> "$HOME_DIR/config/reviewed-line"
  printf '%s\n' 'job other-review kind=review project=other mode=local-only yolo=on nights=sat task=other-nightly-{night}' \
    >> "$HOME_DIR/config/night-plan"
  out=$(night '2026-12-10 01:25' start --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a night with a project unaccounted for exited $rc: $out"
  assert_contains "$out" "started proj-review as proj-nightly-20261209" "the readable project's review"
  assert_contains "$out" "FAILED review:broken: its entry in config/reviewed-line cannot be read: project broken: upstream must be" "the unreadable entry"
  assert_contains "$out" "WAITING FOR FIRSTMATE review:other: other has a reviewed line (config/reviewed-line) but no review job due tonight" "a project whose review is not due"
  rc=0
  out=$(night '2026-12-10 01:30' check 2>&1) || rc=$?
  [ "$rc" -eq 3 ] || fail "the check passed with projects unaccounted for: $out"
  assert_contains "$out" "review:broken (failed" "the unreadable entry in the check"
  assert_contains "$out" "review:other (waiting" "the project with no review due in the check"
  pass "a project whose entry cannot be read, or whose review is not due tonight, is named, never dropped"
}

row_state() {  # <task>: its backlog item's state, or nothing
  FM_HOME="$HOME_DIR" "$ROOT/bin/fm-tasks-axi.sh" show "$1" 2>/dev/null | sed -n 's/^  state: *//p' | head -1
}

# Put the real fm-spawn.sh back in the world's bin, with a stand-in terminal that
# remembers its open windows, and plan one review and one scout. Each job is
# started by its own real_night call, which hands the stand-in terminal that
# job's worktree.
use_the_real_spawn() {
  rm -f "$BIN/fm-spawn.sh"
  ln -s "$ROOT/bin/fm-spawn.sh" "$BIN/fm-spawn.sh"
  # The ids carry this process's number because fm-spawn keeps a
  # folder per task id directly under /tmp.
  sed -e "s|task=proj-nightly-|task=nightreview$$-|" -e '/^job proj-sync/d' \
    -e "s|^job weekly .*|job sweep kind=scout project=../proj task=nightsweep$$-{night}|" \
    "$HOME_DIR/config/night-plan" > "$W/plan" && mv "$W/plan" "$HOME_DIR/config/night-plan"
  mv "$HOME_DIR/config/night-briefs/weekly.md" "$HOME_DIR/config/night-briefs/sweep.md"
  fm_git_add_origin "$PROJ" "$W/proj.git"
  git -C "$PROJ" fetch -q origin
  git -C "$PROJ" worktree add -q --detach "$W/wt-review" nightly-reviewed
  git -C "$PROJ" worktree add -q --detach "$W/wt-sweep" main
  touch "$HOME_DIR/state/.last-watcher-beat"
  fakebin=$(fm_fakebin "$W")
  fm_fake_exit0 "$fakebin" treehouse gh gh-axi no-mistakes
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
dir=$(dirname "$0")
case "$*" in *"#{pane_current_path}"*) printf '%s\n' "$FM_FAKE_PANE_PATH"; exit 0 ;; esac
case "${1:-}" in
  display-message) printf 'firstmate\n' ;;
  list-windows) [ ! -e "$dir/windows" ] || cat "$dir/windows" ;;
  kill-window)
    while [ "$#" -gt 1 ] && [ "$1" != -t ]; do shift; done
    grep -vxF -- "${2##*:=}" "$dir/windows" > "$dir/windows.left"
    mv "$dir/windows.left" "$dir/windows"
    ;;
  new-window)
    [ ! -e "$dir/no-window" ] || { echo 'no terminal' >&2; exit 1; }
    while [ "$#" -gt 1 ]; do [ "$1" != -n ] || printf '%s\n' "$2" >> "$dir/windows"; shift; done
    ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  mkdir -p "$W/user-home"
}

real_night() {  # <worktree> <args...>
  local wt=$1
  shift
  HOME="$W/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$wt" TMUX=fake,1,0 \
    PATH="$fakebin:$PATH" night '2026-12-10 01:25' start --words 'bed' "$@" 2>&1
}

# The real fm-spawn.sh refuses a task with no backlog item, so the goodnight
# files each job's own: nothing is added by hand, a dry run adds nothing, and a
# failed start's item is used again by the retry.
test_the_night_files_the_backlog_items_the_real_spawn_needs() {
  local out rc=0 before review="nightreview$$-20261209" sweep="nightsweep$$-20261209"
  make_world real-spawn
  use_the_real_spawn
  before=$(cat "$HOME_DIR/data/backlog.md")
  real_night "$W/wt-review" --dry-run >/dev/null || fail "the dry run failed"
  assert_equals "$before" "$(cat "$HOME_DIR/data/backlog.md")" "the dry run changed the backlog"

  touch "$fakebin/no-window"
  out=$(real_night "$W/wt-review" --only proj-review) && fail "a start with no terminal exited 0: $out"
  assert_equals queued "$(row_state "$review")" "a failed start's item: $out"
  rm -f "$fakebin/no-window"
  out=$(real_night "$W/wt-review" --only proj-review) || rc=$?
  [ "$rc" -eq 0 ] || fail "the retry exited $rc: $out"
  assert_contains "$out" "started proj-review as $review" "the retried review"
  out=$(real_night "$W/wt-sweep" --only sweep) || fail "the scout did not start: $out"
  assert_contains "$out" "started sweep as $sweep" "the scout"
  assert_equals in_flight "$(row_state "$review")" "the started review's item"
  assert_equals in_flight "$(row_state "$sweep")" "the started scout's item"
  assert_equals 1 "$(grep -c "$review" "$HOME_DIR/data/backlog.md")" "the review's items after a retry"
  rm -rf "/tmp/fm-$review" "/tmp/fm-$review+"* "/tmp/fm-$sweep" "/tmp/fm-$sweep+"*
  pass "the goodnight files each night job's backlog item, so the real spawn starts it"
}

# A start refused after its terminal window opened, here because the copy cannot
# fetch its base, is started by the next goodnight call with nothing closed by
# hand (the start command's documented promise).
test_a_start_refused_after_its_window_opened_is_retried() {
  local out rc=0 review="nightreview$$-20261209"
  make_world refused-window
  use_the_real_spawn
  git -C "$PROJ" remote set-url origin "$W/gone.git"
  out=$(real_night "$W/wt-review" --only proj-review) || rc=$?
  [ "$rc" -eq 1 ] || fail "a start that could not fetch its base exited $rc: $out"
  assert_contains "$out" "could not fetch" "the first refusal, after the window opened"
  git -C "$PROJ" remote set-url origin "$W/proj.git"
  rc=0
  out=$(real_night "$W/wt-review" --only proj-review) || rc=$?
  [ "$rc" -eq 0 ] || fail "the retry exited $rc: $out"
  assert_contains "$out" "started proj-review as $review" "the retried review"
  assert_equals "fm-$review" "$(cat "$fakebin/windows")" "the windows open after the retry"
  rm -rf "/tmp/fm-$review" "/tmp/fm-$review+"*
  pass "a night job refused after its window opened is started by the next call"
}

fm_test_run \
  test_a_night_starts_each_due_job_with_its_brief \
  test_a_second_call_starts_only_what_is_missing \
  test_a_review_waits_for_the_night_unless_it_is_now \
  test_skips_and_gaps_are_stated \
  test_the_check_holds_the_bedtime_turn_until_every_start_is_answered \
  test_the_dry_run_changes_nothing \
  test_queued_bedtime_work_starts_at_bedtime \
  test_a_deferred_now_review_leaves_the_night_its_own \
  test_inserted_text_is_never_filled_again \
  test_every_note_and_skip_is_kept_in_full \
  test_an_unreadable_backlog_holds_the_night_until_it_is_read \
  test_a_project_covered_later_is_settled \
  test_a_failed_bedtime_start_is_retried \
  test_a_window_past_the_day_end_keeps_one_night \
  test_every_reviewed_project_is_accounted_for_tonight \
  test_the_night_files_the_backlog_items_the_real_spawn_needs \
  test_a_start_refused_after_its_window_opened_is_retried
