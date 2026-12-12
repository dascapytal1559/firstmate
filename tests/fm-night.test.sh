#!/usr/bin/env bash
# Behavior tests for bin/fm-night.sh: the night's date and review window, the
# briefs and fm-spawn arguments of each night job, what a night skips or
# refuses, the per-night record that keeps a second call from starting twice,
# the bedtime backstop's check, the dry run, and the bedtime queue.
#
# A stand-in fm-spawn.sh in a symlinked bin records each start's arguments;
# fm-brief.sh, fm-dispatch-resolve.sh and fm-reviewed-line.sh are the real ones.
# FM_NIGHT_NOW pins the clock; TZ pins its zone.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-night)
export TZ=UTC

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
  assert_grep "proj-nightly-20261209 $PROJ --mode local-only --yolo on --harness claude --model claude-opus-5-5 --effort high --dispatch-override nightly routine job, default lane --upkeep --base-branch nightly-reviewed --nightly-review --start-by 07:00" "$W/spawns" "the review's spawn arguments"
  assert_line "^proj-sync-20261209 $W/home/\.\./proj --mode local-only --yolo on .* --upkeep --upstream-sync$" "$W/spawns" "the sync's spawn arguments"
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

# A review is identified by its range, not the night's date. The 12 Dec
# goodnight came at 06:50, night 20261212; a goodnight before 06:00 on 13 Dec
# is the same night, and must still review what landed since; the same range
# is never started twice, that night or a later one.
test_a_review_runs_by_its_range_not_the_date() {
  local out rc=0 first
  make_world range
  out=$(night '2026-12-12 06:50' start --words 'going to bed now' --only proj-review 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the late goodnight exited $rc: $out"
  assert_contains "$out" "started proj-review as proj-nightly-20261212" "the late goodnight's review"
  out=$(night '2026-12-12 06:55' start --words 'bed' --only proj-review 2>&1)
  assert_contains "$out" "already proj-review started tonight as proj-nightly-20261212" "a second call over the same range"
  first=$(git -C "$PROJ" rev-parse main)
  git -C "$PROJ" branch -f nightly-reviewed "$first"
  git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'Land the day after the late goodnight'
  rc=0
  out=$(night '2026-12-13 04:30' start --words 'bed again' --only proj-review 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the early-morning goodnight exited $rc: $out"
  assert_contains "$out" "night 20261212" "the early-morning goodnight is the same night"
  assert_contains "$out" "started proj-review as proj-nightly-20261212b" "work landed since the last review is reviewed that same night"
  assert_line '^[0-9a-f]{10} Land the day after the late goodnight$' "$HOME_DIR/data/proj-nightly-20261212b/brief.md" "the new review's range"
  assert_no_grep 'Land the second change' "$HOME_DIR/data/proj-nightly-20261212b/brief.md" "the new review reviewed the reviewed range again"
  rc=0
  printf 'kind=ship\n' > "$HOME_DIR/state/proj-nightly-20261212b.meta"
  out=$(night '2026-12-13 23:00' start --words 'night' --only proj-review 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the next night exited $rc: $out"
  assert_contains "$out" "skipped proj-review: the same range" "a range under review on an earlier night"
  assert_contains "$out" "already under review as proj-nightly-20261212b (started, night 20261212)" "the skip names the review"
  [ "$(grep -c '^proj-nightly' "$W/spawns")" -eq 2 ] || fail "a range was started twice: $(cat "$W/spawns")"
  pass "a review starts for each new range, even within one night's date, and never twice for one range"
}

# A deferred start that was dropped never reviewed its range, so the next
# night starts it; one that launched holds it like a start. A now review holds
# its range too, so the night does not review it again.
test_a_range_is_held_only_by_a_review_that_ran() {
  local out rc=0
  make_world dropped
  out=$(STANDIN_RC=75 night '2026-12-12 23:00' start --words 'bed' --only proj-review 2>&1)
  assert_contains "$out" "deferred proj-review (proj-nightly-20261212)" "the deferred start"
  out=$(night '2026-12-13 23:00' start --words 'bed' --only proj-review 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the night after a dropped start exited $rc: $out"
  assert_contains "$out" "started proj-review as proj-nightly-20261213" "a dropped start's range is reviewed the next night"

  make_world launched
  out=$(STANDIN_RC=75 night '2026-12-12 23:00' start --words 'bed' --only proj-review 2>&1)
  assert_contains "$out" "deferred proj-review (proj-nightly-20261212)" "the deferred start"
  printf 'launch\n' > "$HOME_DIR/data/proj-nightly-20261212/launch-brief.md"
  printf 'kind=ship\n' > "$HOME_DIR/state/proj-nightly-20261212.meta"
  out=$(night '2026-12-13 23:00' start --words 'bed' --only proj-review 2>&1)
  assert_contains "$out" "already under review as proj-nightly-20261212 (deferred, night 20261212)" "a launched deferred start holds its range"

  make_world now-held
  out=$(night '2026-12-12 15:00' start --now --only proj-review --words 'review and deploy now' 2>&1) || fail "the now review failed: $out"
  out=$(night '2026-12-12 23:00' start --words 'bed' --only proj-review 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the bedtime after a now review exited $rc: $out"
  assert_contains "$out" "already under review as proj-nightly-20261212 (started-now, night 20261212)" "a now review holds its range"
  [ "$(grep -c '^proj-nightly' "$W/spawns")" -eq 1 ] || fail "the now review's range was started again: $(cat "$W/spawns")"
  out=$(night '2026-12-12 23:05' check 2>&1)
  assert_not_contains "$out" "proj-review" "the held range left the review open in the check"
  pass "only a review that started, launched or was started now holds its range"
}

# A review from an earlier night holds its range only while its task record
# exists: one that ended without landing leaves the reviewed line where it was,
# so a later night reviews that range again. Within its own night it still
# holds the range, so a failed review is not started twice in one night.
test_an_ended_review_holds_its_range_only_on_its_night() {
  local out rc=0
  make_world ended
  out=$(night '2026-12-12 23:00' start --words 'bed' --only proj-review 2>&1) || fail "the goodnight failed: $out"
  assert_contains "$out" "started proj-review as proj-nightly-20261212" "the night's review"
  out=$(night '2026-12-13 01:00' start --words 'bed' --only proj-review 2>&1)
  assert_contains "$out" "already proj-review started tonight as proj-nightly-20261212" "the same night with no task record"
  out=$(night '2026-12-13 23:00' start --words 'bed' --only proj-review 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the next night exited $rc: $out"
  assert_contains "$out" "started proj-review as proj-nightly-20261213" "an ended review's range is reviewed again on a later night"
  [ "$(grep -c '^proj-nightly' "$W/spawns")" -eq 2 ] || fail "the spawns: $(cat "$W/spawns")"
  pass "an ended review holds its range only on its own night"
}

# A call after the review window closes, on the night a review started, keeps
# that start as the night's answer instead of recording a refusal over it.
test_a_later_call_keeps_tonights_review_start() {
  local out rc=0
  make_world held
  sed -i.bak 's/^review-window .*/review-window 18:00-02:00/' "$HOME_DIR/config/night-plan"
  out=$(night '2026-12-12 23:00' start --words 'bed' 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the goodnight exited $rc: $out"
  assert_contains "$out" "started proj-review as proj-nightly-20261212" "the night's review"
  rc=0
  out=$(night '2026-12-13 03:00' start --words 'bed again' --only proj-review 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the call after the window exited $rc: $out"
  assert_contains "$out" "already proj-review started tonight as proj-nightly-20261212: refused now: outside the review window" "the later call"
  assert_no_regex "$(printf '\trefused\t')" "$HOME_DIR/data/nights/20261212.tsv" "a refusal recorded over the started review"
  rc=0
  out=$(night '2026-12-13 03:05' check 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "the check reopened the started review: $out"
  pass "a later call keeps tonight's review start"
}

# A commit subject or the captain's words holding a placeholder's spelling are
# put in as written: a filled value is never read again as a placeholder.
test_filled_values_are_not_read_as_placeholders() {
  local out rc=0 brief
  make_world braces
  git -C "$PROJ" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'Name task ids with {night} and {words}'
  out=$(night '2026-12-10 01:25' start --words 'bed {date} {unknown}' --only proj-review 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a subject holding braces failed the review: $out"
  brief="$HOME_DIR/data/proj-nightly-20261209/brief.md"
  assert_line '^[0-9a-f]{10} Name task ids with \{night\} and \{words\}$' "$brief" "the subject as written"
  assert_grep '"bed {date} {unknown}" (10 Dec, about 01:25).' "$brief" "the words as written"
  printf '%s\n' "## Captain's intent" 'Standing words.' '' '## Firstmate spec' 'Review {nope}.' > "$HOME_DIR/config/night-briefs/proj-sync.md"
  out=$(night '2026-12-10 01:26' start --words 'bed' --only proj-sync 2>&1) && fail "an unknown placeholder in a brief file was accepted: $out"
  assert_contains "$out" "the placeholder {nope} is unknown" "an unknown placeholder in the brief file"
  pass "filled values are put in as written, and only a brief file's own unknown placeholder refuses"
}

# The 30 Nov daytime start: a review outside the window is refused with the
# rule's reason, while the sync still starts; --now starts it anyway, as
# started-now, which the night's own start does not count.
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

# A review job past its until= date is not due, so it does not cover its
# project: the project waits for firstmate instead of dropping out of the night.
test_an_expired_review_job_does_not_cover_its_project() {
  local out rc=0
  make_world expired
  sed -i.bak 's/^job proj-review kind=review /job proj-review kind=review until=2026-12-01 /' "$HOME_DIR/config/night-plan"
  out=$(night '2026-12-12 23:10' start --words 'night' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a night with an expired review job exited $rc: $out"
  assert_not_contains "$out" "started proj-review" "an expired review job started"
  assert_contains "$out" "WAITING FOR FIRSTMATE review:proj: proj has a reviewed line" "the project the expired job covered"
  pass "an expired review job leaves its project waiting for firstmate"
}

# A project whose reviewed-line settings cannot be read is listed as refused,
# and the projects after it are still listed, so none drops out of the night.
test_an_unreadable_project_does_not_hide_the_others() {
  local out rc=0 config
  make_world unreadable
  config="$HOME_DIR/config/reviewed-line"
  { printf 'broken landing=relative/path copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' "$PROJ"
    cat "$config"
    printf 'other landing=%s copy=%s main=main marker=nightly-reviewed cloud=none upstream=none guard=none\n' "$PROJ" "$PROJ"
  } > "$config.new" && mv "$config.new" "$config"
  out=$(FM_HOME="$HOME_DIR" "$BIN/fm-reviewed-line.sh" pending 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a listing with an unreadable project exited $rc: $out"
  assert_contains "$out" "project=broken refused=project broken: landing must be an absolute path" "the unreadable project's line"
  assert_contains "$out" "project=proj landing=$PROJ" "the project after it"
  assert_contains "$out" "project=other landing=$PROJ" "the last project"
  rc=0
  out=$(night '2026-12-12 23:10' start --words 'night' --only proj-review 2>&1) || rc=$?
  assert_contains "$out" "started proj-review as proj-nightly-20261212" "the readable project's review"
  rc=0
  out=$(night '2026-12-12 23:11' start --words 'night' 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "a night with projects left out exited $rc: $out"
  assert_contains "$out" "WAITING FOR FIRSTMATE review:broken" "the unreadable project"
  assert_contains "$out" "WAITING FOR FIRSTMATE review:other" "the project listed after it"
  pass "an unreadable project is listed as refused and hides no other project"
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
  assert_line "^bed-task $PROJ --mode local-only --yolo on --harness claude$" "$W/spawns" "the recorded spawn arguments"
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

fm_test_run \
  test_a_night_starts_each_due_job_with_its_brief \
  test_a_second_call_starts_only_what_is_missing \
  test_a_review_runs_by_its_range_not_the_date \
  test_a_range_is_held_only_by_a_review_that_ran \
  test_an_ended_review_holds_its_range_only_on_its_night \
  test_a_later_call_keeps_tonights_review_start \
  test_filled_values_are_not_read_as_placeholders \
  test_a_review_waits_for_the_night_unless_it_is_now \
  test_skips_and_gaps_are_stated \
  test_an_expired_review_job_does_not_cover_its_project \
  test_an_unreadable_project_does_not_hide_the_others \
  test_the_check_holds_the_bedtime_turn_until_every_start_is_answered \
  test_the_dry_run_changes_nothing \
  test_queued_bedtime_work_starts_at_bedtime
