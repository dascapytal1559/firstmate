#!/usr/bin/env bash
# The phone screen-check gate: a change that touches a declared project's phone
# screens does not land, and its done is not accepted, until its screen check
# output is complete; the nightly report names what changed that no landed
# task marked.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$ROOT/bin/fm-dod-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-screen-check)
fm_git_identity fmtest fmtest@example.invalid
TAB=$'\t'

# A home with a project named phone whose screens are under app/screens, a
# worker copy on fm/<id>, and a task record.
make_case() {  # <name> [<task-id>]
  CASE="$TMP_ROOT/$1"
  ID=${2:-phone-task}
  HOME_DIR="$CASE/home"
  PROJ="$HOME_DIR/projects/phone"
  WT="$CASE/worker"
  STATE_DIR="$HOME_DIR/state"
  mkdir -p "$STATE_DIR" "$HOME_DIR/data" "$HOME_DIR/config" "$HOME_DIR/bin"
  printf '#!/bin/sh\nexit 0\n' > "$HOME_DIR/bin/fm-guard.sh"
  chmod +x "$HOME_DIR/bin/fm-guard.sh"
  fm_git_worktree "$PROJ" "$WT" "fm/$ID"
  BASE=$(git -C "$PROJ" rev-parse HEAD)
  printf '# screen gate\nphone app/screens :(exclude,glob)**/*.test.ts\n' > "$HOME_DIR/config/screen-check"
  printf 'kind=ship\nmode=local-only\nyolo=on\nbranch=fm/%s\nproject=%s\nworktree=%s\nspawn_gen=fixture-1\n' \
    "$ID" "$PROJ" "$WT" > "$STATE_DIR/$ID.meta"
  : > "$STATE_DIR/$ID.status"
  SCREENS="$HOME_DIR/data/$ID/screens"
}

commit_file() {  # <path>: the worker commits one made-up file and prints the commit
  mkdir -p "$WT/$(dirname "$1")"
  printf '%s\n' "$1" > "$WT/$1"
  git -C "$WT" add "$1"
  git -C "$WT" commit -q -m "$1"
  git -C "$WT" rev-parse HEAD
}

report() {
  printf 'done [at=1790000001] [switch-ons=none]: ready in branch fm/%s at %s\n' "$ID" "$(git -C "$WT" rev-parse HEAD)" \
    >> "$STATE_DIR/$ID.status"
}

# Complete screen-check output: two pictures, one changed, no new finding.
write_screens() {  # [<dir>]
  local dir=${1:-$SCREENS}
  mkdir -p "$dir"
  printf '<html>review</html>\n' > "$dir/review.html"
  {
    printf 'screen\tstate\ttheme\tchanged_pixels\tbefore_png\tafter_png\n'
    printf 'workers\tfour\tlight\t1200\tshots/a.before.png\tshots/a.after.png\n'
    printf 'workers\tfour\tdark\t0\tshots/b.before.png\tshots/b.after.png\n'
  } > "$dir/changes.tsv"
  printf '[{"screen":"workers","state":"four","theme":"light","kind":"overlap","new_vs_main":false}]\n' > "$dir/audit.json"
  printf 'screen\tstate\ttheme\tverdict\tnote\n' > "$dir/marks.tsv"
}

mark() {  # <screen> <state> <theme> <verdict> [<dir>]
  printf '%s\t%s\t%s\t%s\tnote\n' "$1" "$2" "$3" "$4" >> "${5:-$SCREENS}/marks.tsv"
}

gate() {  # <head>
  FM_HOME="$HOME_DIR" fm_screen_check_gate phone "$PROJ" "$BASE" "$1" "$ID"
}

accept() {
  FM_HOME="$HOME_DIR" fm_dod_accept_ship_done ship local-only "$WT" "$PROJ" "$(tail -1 "$STATE_DIR/$ID.status")" \
    "$STATE_DIR" "$ID" "$STATE_DIR/$ID.meta"
}

land() {
  FM_ROOT_OVERRIDE="$HOME_DIR" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$STATE_DIR" \
    bash "$ROOT/bin/fm-merge-local.sh" "$ID"
}

screen_cli() {
  FM_HOME="$HOME_DIR" bash "$ROOT/bin/fm-screen-check.sh" "$@"
}

test_a_change_off_the_screens_needs_no_check() {
  local head out
  make_case off-screens
  head=$(commit_file server/api.ts)
  out=$(gate "$head") || fail "a change off the screens was refused: $out"
  head=$(commit_file app/screens/home.test.ts)
  out=$(gate "$head") || fail "a test-only change excluded by its pathspec was refused: $out"
  rm "$HOME_DIR/config/screen-check"
  head=$(commit_file app/screens/home.tsx)
  out=$(gate "$head") || fail "a project that declares no check was refused: $out"
  pass 'a change off the declared screens, or in an undeclared project, needs no screen check'
}

test_a_screen_change_names_every_missing_piece() {
  local head out
  make_case missing
  head=$(commit_file app/screens/home.tsx)
  out=$(gate "$head") && fail 'a screen change with no screen check passed'
  assert_contains "$out" "screen check in $SCREENS is incomplete: the folder is missing" 'the refusal did not name the missing folder'
  assert_contains "$out" 'app/screens/home.tsx' 'the refusal did not name the touched file'
  mkdir -p "$SCREENS"
  out=$(gate "$head") && fail 'an empty screens folder passed'
  for piece in 'review.html is missing' 'changes.tsv is missing' 'audit.json is missing' 'marks.tsv is missing'; do
    assert_contains "$out" "$piece" 'the refusal did not name each missing file'
  done
  write_screens
  printf 'screen\tstate\n' > "$SCREENS/changes.tsv"
  out=$(gate "$head") && fail 'a changes.tsv with the wrong header passed'
  assert_contains "$out" 'changes.tsv does not start with the header' 'a wrong header was not named'
  printf 'screen\tstate\ttheme\tchanged_pixels\tbefore_png\tafter_png\n' > "$SCREENS/changes.tsv"
  out=$(gate "$head") && fail 'a run that pictured nothing passed'
  assert_contains "$out" 'nothing was pictured' 'an empty run was not named'
  pass 'a screen change without complete output is refused, naming every missing piece'
}

test_every_changed_picture_needs_a_mark() {
  local head out
  make_case marks
  head=$(commit_file app/screens/home.tsx)
  write_screens
  printf 'queue\tone\tlight\t-1\t\tshots/q.after.png\n' >> "$SCREENS/changes.tsv"
  out=$(gate "$head") && fail 'unmarked changed pictures passed'
  assert_contains "$out" 'leaves 2 of 2 changed picture(s) unmarked (workers/four light, queue/one light)' \
    'the unmarked pictures, a picture not taken among them, were not named'
  mark workers four light meant
  mark queue one light maybe
  out=$(gate "$head") && fail 'a verdict other than meant or fixed counted as a mark'
  assert_contains "$out" 'leaves 1 of 2' 'a wrong verdict counted'
  mark queue one light fixed
  out=$(gate "$head") || fail "fully marked output was refused: $out"
  pass 'every changed picture, a picture not taken included, needs a meant or fixed mark'
}

test_a_new_layout_finding_refuses() {
  local head out
  make_case findings
  head=$(commit_file app/screens/home.tsx)
  write_screens
  mark workers four light meant
  printf '[{"screen":"agent-thread","state":"at-rest","theme":"dark","kind":"overlap","new_vs_main":true}]\n' > "$SCREENS/audit.json"
  out=$(gate "$head") && fail 'a new layout finding passed'
  assert_contains "$out" '1 new layout finding(s) the default branch does not have (overlap on agent-thread/at-rest dark)' \
    'the new finding was not named'
  printf '{"not":"a list"}\n' > "$SCREENS/audit.json"
  out=$(gate "$head") && fail 'an audit.json that is not a list passed'
  assert_contains "$out" 'not a JSON list' 'a malformed audit.json was not named'
  pass 'a layout finding new against the default branch refuses the landing'
}

test_a_malformed_declaration_refuses() {
  local head out
  make_case malformed
  head=$(commit_file app/screens/home.tsx)
  printf 'phone app/screens\nphone other\n' > "$HOME_DIR/config/screen-check"
  out=$(gate "$head") && fail 'a project declared twice passed'
  assert_contains "$out" 'names phone a second time' 'the malformed line was not named'
  printf 'phone\n' > "$HOME_DIR/config/screen-check"
  out=$(gate "$head") && fail 'a declaration with no pathspec passed'
  assert_contains "$out" 'names no pathspec' 'a line without pathspec was not named'
  pass 'a malformed declaration refuses rather than skip the check'
}

test_the_done_line_waits_for_the_screen_check() {
  local out
  make_case done-line
  commit_file app/screens/home.tsx >/dev/null
  report
  out=$(accept) && fail 'a done for a screen change without its check was accepted'
  assert_contains "$out" 'its screen check in' 'the done refusal did not name the screen check'
  write_screens
  mark workers four light meant
  out=$(accept) || fail "a done with a complete check was refused: $out"
  pass 'a ship done that touches the phone screens is accepted only with a complete check'
}

test_landing_waits_for_the_screen_check_and_records_it() {
  local head out ledger
  make_case landing
  head=$(commit_file app/screens/home.tsx)
  report
  out=$(land 2>&1) && fail "a screen change landed without its check: $out"
  assert_contains "$out" "task $ID is not landed" 'the landing refusal lost its lead'
  assert_contains "$out" 'the folder is missing' 'the landing refusal did not name the missing piece'
  [ "$(git -C "$PROJ" rev-parse main)" = "$BASE" ] || fail 'a refused landing moved main'
  write_screens
  mark workers four light meant
  out=$(land 2>&1) || fail "a complete check did not land: $out"
  [ "$(git -C "$PROJ" rev-parse main)" = "$head" ] || fail 'the landing did not move main to the reported commit'
  ledger="$HOME_DIR/data/screen-check/phone/landed.tsv"
  assert_grep "$head$TAB$ID$TAB" "$ledger" 'the landing was not recorded for the nightly check'
  pass 'landing refuses a screen change until its check is complete, then records the landing'
}

test_landing_off_the_screens_is_not_recorded() {
  local out
  make_case landing-off
  commit_file server/api.ts >/dev/null
  report
  out=$(land 2>&1) || fail "a change off the screens did not land: $out"
  assert_absent "$HOME_DIR/data/screen-check/phone/landed.tsv" 'a landing off the screens was recorded'
  pass 'a landing off the screens lands as before and is not recorded'
}

test_check_reports_the_verdict_for_the_worker() {
  local out rc
  make_case cli-check
  out=$(screen_cli check "$ID") || fail "check refused a task with no change: $out"
  assert_contains "$out" 'not needed' 'a copy with no screen change was not called not needed'
  commit_file app/screens/home.tsx >/dev/null
  rc=0
  out=$(screen_cli check "$ID") || rc=$?
  expect_code 1 "$rc" 'check of an incomplete screen change'
  assert_contains "$out" "$SCREENS is incomplete: the folder is missing" 'check did not name the missing folder'
  write_screens
  mark workers four light fixed
  out=$(screen_cli check "$ID") || fail "check refused complete output: $out"
  assert_contains "$out" 'complete' 'check did not say the output is complete'
  pass 'check tells the worker what landing still needs'
}

# Land one screen change through the gate, so the ledger and its marks exist.
land_marked_change() {  # <file> <screen> <state> <theme>
  commit_file "$1" >/dev/null
  report
  write_screens
  {
    printf 'screen\tstate\ttheme\tchanged_pixels\tbefore_png\tafter_png\n'
    printf '%s\t%s\t%s\t50\ta\tb\n' "$2" "$3" "$4"
  } > "$SCREENS/changes.tsv"
  mark "$2" "$3" "$4" meant
  land >/dev/null 2>&1 || fail 'the marked change did not land'
}

test_nightly_names_changes_no_task_marked() {
  local out night briefing
  make_case nightly
  out=$(screen_cli nightly plan phone)
  expect_code 3 "$?" 'plan with nothing landed'
  assert_contains "$out" 'nothing to check' 'an unchanged branch was planned'
  # The first night starts from the commit of 24 hours ago, so make the base old.
  GIT_COMMITTER_DATE="$(($(date +%s) - 259200)) +0000" git -C "$PROJ" commit -q --amend --no-edit --allow-empty
  BASE=$(git -C "$PROJ" rev-parse HEAD)
  git -C "$WT" reset -q --hard "$BASE"
  land_marked_change app/screens/home.tsx workers four light
  out=$(screen_cli nightly plan phone) || fail "plan refused a moved branch: $out"
  assert_contains "$out" "before=$BASE" 'the first night did not start from the commit of a day ago'
  assert_contains "$out" "after=$(git -C "$PROJ" rev-parse main)" 'the night did not end at main'
  night=$(printf '%s\n' "$out" | sed -n 's/^out=//p')
  briefing="$HOME_DIR/data/morning/$(date +%F).md"
  # The run has not happened yet: the morning says so, and the plan stays open.
  out=$(screen_cli nightly report) || fail "report failed: $out"
  assert_grep 'has not run' "$briefing" 'a planned night with no output was not named'
  assert_absent "$(dirname "$night")/reported" 'an unrun night was closed'
  rm "$briefing"
  write_screens "$night"
  {
    printf 'workers\tfour\tdark\t70\ta\tb\n'
    printf 'queue\tone\tlight\t-1\t\tb\n'
  } >> "$night/changes.tsv"
  printf '[{"screen":"queue","state":"one","theme":"dark","kind":"cut-off","new_vs_main":true}]\n' > "$night/audit.json"
  out=$(screen_cli nightly report --no-write) || fail "report --no-write failed: $out"
  assert_absent "$briefing" 'report --no-write wrote the briefing'
  out=$(screen_cli nightly report) || fail "report failed: $out"
  assert_grep '## Phone screen check' "$briefing" 'the briefing has no screen check heading'
  assert_grep '1 changed picture(s) no task marked (workers/four dark)' "$briefing" \
    'the unmarked change was not named, or the landed task'"'"'s mark did not count'
  assert_grep '1 new layout finding(s) (cut-off on queue/one dark)' "$briefing" 'the new finding was not named'
  assert_grep '1 picture(s) not taken (queue/one light)' "$briefing" 'the missing picture was not named'
  assert_grep "$night/review.html" "$briefing" 'the line does not point at the review page'
  assert_present "$(dirname "$night")/reported" 'a reported night stayed open'
  # The next night starts where this one ended, and never takes over it, even
  # when planned in the same second: date stamps the new night with the
  # reported night's name.
  commit_file server/next.ts >/dev/null
  report
  land >/dev/null 2>&1 || fail 'the next change did not land'
  local shim="$CASE/same-second" last_after
  last_after=$(sed -n 's/^after=//p' "$(dirname "$night")/range")
  mkdir -p "$shim"
  # shellcheck disable=SC2016 # $1 and $@ belong to the shim
  printf '#!/bin/sh\nif [ "$1" = +%%Y%%m%%d-%%H%%M%%S ]; then echo %s; else exec /bin/date "$@"; fi\n' \
    "$(basename "$(dirname "$night")")" > "$shim/date"
  chmod +x "$shim/date"
  out=$(PATH="$shim:$PATH" screen_cli nightly plan phone) || fail "the next plan refused: $out"
  assert_contains "$out" "before=$last_after" 'the next night did not start where the last ended'
  [ "$(sed -n 's/^after=//p' "$(dirname "$night")/range")" = "$last_after" ] \
    || fail 'a night planned in the same second overwrote the reported night'
  case "$out" in *"out=$(dirname "$night")/screens"*) fail 'the next night reused the reported night' ;; esac
  pass 'the nightly report names changed pictures no landed task marked, new findings and missing pictures'
}

test_nightly_names_an_unplanned_screen_change() {
  local out briefing
  make_case unplanned
  write_screens "$HOME_DIR/data/screen-check/phone/nightly/20260101-000000/screens"
  printf 'project=phone\nbefore=%s\nafter=%s\nplanned=1\n' "$BASE" "$BASE" \
    > "$HOME_DIR/data/screen-check/phone/nightly/20260101-000000/range"
  : > "$HOME_DIR/data/screen-check/phone/nightly/20260101-000000/reported"
  briefing="$HOME_DIR/data/morning/$(date +%F).md"
  out=$(screen_cli nightly report) || fail "report failed: $out"
  assert_absent "$briefing" 'a quiet branch wrote a briefing line'
  land_marked_change app/screens/home.tsx workers four light
  out=$(screen_cli nightly report) || fail "report failed: $out"
  assert_grep 'no screen check was planned' "$briefing" 'an unplanned screen change was not named'
  pass 'a phone-screen change with no nightly check planned is named in the morning'
}

test_brief_tells_the_worker_what_landing_needs() {
  local out
  make_case brief
  out=$(FM_HOME="$HOME_DIR" fm_screen_check_brief_block phone "$ID")
  assert_contains "$out" '# Phone screen check' 'a declared project got no screen check instructions'
  assert_contains "$out" "$SCREENS" 'the instructions do not name the output folder'
  assert_contains "$out" "bin/fm-screen-check.sh check $ID" 'the instructions do not name the self-check'
  out=$(FM_HOME="$HOME_DIR" fm_screen_check_brief_block other "$ID")
  [ -z "$out" ] || fail "an undeclared project got screen check instructions: $out"
  pass 'a declared project brief tells the worker what landing needs, others get nothing'
}

fm_test_run test_a_change_off_the_screens_needs_no_check \
  test_a_screen_change_names_every_missing_piece test_every_changed_picture_needs_a_mark \
  test_a_new_layout_finding_refuses test_a_malformed_declaration_refuses \
  test_the_done_line_waits_for_the_screen_check \
  test_landing_waits_for_the_screen_check_and_records_it test_landing_off_the_screens_is_not_recorded \
  test_check_reports_the_verdict_for_the_worker test_nightly_names_changes_no_task_marked \
  test_nightly_names_an_unplanned_screen_change test_brief_tells_the_worker_what_landing_needs
