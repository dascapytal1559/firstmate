#!/usr/bin/env bash
# Tests for bin/fm-parked-pile.sh, the one owner of the captain's parked pile:
# a park keeps a call's question and never carries a date, unpark gives back
# exactly what was parked, list prints the pile, and a park written around the
# script is named and refused rather than guessed at.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-parked-pile)
TASKS_AXI_BIN=$(command -v tasks-axi || true)

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

# shellcheck source=tests/captain-hold-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/captain-hold-helpers.sh"

run_wrapper() {  # <home> <command args...>
  local home=$1
  shift
  PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    "$ROOT/bin/fm-tasks-axi.sh" "$@"
}

# One field of `tasks-axi show --full`, decoded from its JSON string form.
shown() {  # <home> <id> <field>
  local value
  value=$(tasks_in "$1" show "$2" --full | sed -n "s/^  $3: //p" | head -n 1)
  case "$value" in
    \"*\") printf '%s' "$value" | jq -r . ;;
    *) printf '%s' "$value" ;;
  esac
}

# A row's hold reason as the wrapper shows it, decoded.
reason_of() {  # <home> <id>
  run_wrapper "$1" show "$2" | sed -n 's/^  hold_reason: //p' | jq -r .
}

# A body's non-blank lines other than the hold-set stamp, sorted: what a call
# carries apart from its hold lifecycle stamp and blank-line layout.
body_facts() {  # <body>
  printf '%s\n' "$1" | awk 'NF && !/^Captain hold set: /' | LC_ALL=C sort
}

# The origin bin/fm-fleet-snapshot.sh reads for a held row, which is what counts
# a call against the worker that raised it; "null" when it reads none.
hold_origin_of() {  # <home> <id>
  PATH="$1/fakebin:$PATH" FM_HOME="$1" FM_STATE_OVERRIDE="$1/state" FM_DATA_OVERRIDE="$1/data" \
    FM_CONFIG_OVERRIDE="$1/config" FM_PROJECTS_OVERRIDE="$1/projects" \
    "$ROOT/bin/fm-fleet-snapshot.sh" --json \
    | jq -r --arg id "$2" '.backlog.records[] | select(.id == $id) | .hold_origin // "null"'
}

run_drain() {  # <home>
  PATH="$1/fakebin:$PATH" FM_HOME="$1" FM_STATE_OVERRIDE="$1/state" FM_DATA_OVERRIDE="$1/data" \
    FM_CONFIG_OVERRIDE="$1/config" "$ROOT/bin/fm-wake-drain.sh"
}

# A call with a multi-line question, options in parentheses, an origin, a key
# its origin still has open, and a date he named.
make_call() {  # <home> <id>
  printf 'needs-decision [key=pick] [at=1]: pick a or b\n' > "$1/state/origin-$2.status"
  FM_CAPTAIN_HOLD_NOW=2026-11-01T09:00:00Z run_captain "$1" hold "$2" --title "Voice pen design" \
    --reason "$(printf 'Pick a direction (A, B or C):\nA metal, recommended\nB wood\nC resin')" \
    --origin "origin-$2" --key pick --until 2099-01-01 --repo sample >/dev/null \
    || fail "could not hold the call fixture $2"
}

test_park_keeps_a_call_and_drops_its_date() {
  local home stored body rc
  home=$(make_home park-call)
  make_call "$home" pen
  stored=$(tasks_in "$home" show pen --full | sed -n 's/^  hold_reason: //p')
  body=$(shown "$home" pen body)

  FM_PARKED_PILE_NOW=2026-12-04T06:13:13Z run_pile "$home" park pen --words "lets park this" > "$home/park.out" \
    || fail "park refused a call: $(cat "$home/park.out")"
  assert_grep "parked: pen (call)" "$home/park.out" "park did not say it parked a call"
  assert_equals parked "$(shown "$home" pen hold_kind)" "the call is not parked"
  assert_equals - "$(shown "$home" pen hold_until)" "the park kept the date he had named for the call"
  assert_equals yes "$(shown "$home" pen held)" "the parked call is not held"
  assert_equals "$stored" "$(tasks_in "$home" show pen --full | sed -n 's/^  hold_reason: //p')" \
    "the park changed the call's stored question"
  assert_equals "$(printf '%s\n\nParked: 2026-12-04T06:13:13Z: lets park this' "$(printf '%s' "$body" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')")" \
    "$(shown "$home" pen body | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')" \
    "the park changed the call's body beyond its one record line"

  rc=0; run_wrapper "$home" hold pen --kind future --reason "Snoozed in T3" --until 2099-01-01 2> "$home/hold.err" || rc=$?
  expect_code 2 "$rc" "a hold over a parked call"
  assert_grep "bin/fm-parked-pile.sh unpark pen" "$home/hold.err" "the hold refusal did not name unpark"
  assert_equals parked "$(shown "$home" pen hold_kind)" "a refused hold took the call off the pile"
  assert_equals "$stored" "$(tasks_in "$home" show pen --full | sed -n 's/^  hold_reason: //p')" \
    "a refused hold replaced the call's question"

  run_pile "$home" park pen --words "again" > "$home/again.out" || fail "a repeated park failed"
  assert_grep "already parked: pen" "$home/again.out" "a repeated park did not say the call is already parked"
  assert_equals 1 "$(shown "$home" pen body | grep -c '^Parked: ')" "a repeated park wrote a second record"
  pass "park keeps a call's question, origin and key and drops its date"
}

test_unpark_gives_back_the_call() {
  local home stored before after
  home=$(make_home unpark-call)
  make_call "$home" pen
  stored=$(tasks_in "$home" show pen --full | sed -n 's/^  hold_reason: //p')
  before=$(body_facts "$(shown "$home" pen body)")
  run_pile "$home" park pen --words "lets park this" >/dev/null || fail "could not park the call"

  FM_CAPTAIN_HOLD_NOW=2026-12-05T08:00:00Z run_pile "$home" unpark pen > "$home/unpark.out" \
    || fail "unpark failed: $(cat "$home/unpark.out")"
  assert_grep "unparked: pen (call, waiting on the captain)" "$home/unpark.out" "unpark did not say the call is back"
  assert_equals captain "$(shown "$home" pen hold_kind)" "the call did not come back as a captain call"
  assert_equals - "$(shown "$home" pen hold_until)" "the call came back with a date"
  assert_equals "$stored" "$(tasks_in "$home" show pen --full | sed -n 's/^  hold_reason: //p')" \
    "unpark changed the call's question"
  after=$(body_facts "$(shown "$home" pen body)")
  assert_equals "$before" "$after" "unpark did not give back the call's origin, key and notes exactly"
  assert_contains "$(shown "$home" pen body)" "Captain hold set: 2026-12-05T08:00:00Z" \
    "the call came back with its old hold-set stamp, so it would read as aged"
  run_wrapper "$home" list --state held > "$home/list.out" || fail "could not list held rows"
  assert_grep "pen" "$home/list.out" "the call is not held after unpark"

  # An unpark interrupted after the call came back leaves its line; the next
  # unpark only removes it.
  tasks_in "$home" update pen --body "$(printf '%s\n\nParked: 2026-12-04T06:13:13Z: lets park this' "$(shown "$home" pen body)")" >/dev/null \
    || fail "could not stage a leftover record line"
  run_pile "$home" unpark pen > "$home/leftover.out" || fail "unpark did not clear a leftover line"
  assert_grep "not parked: pen" "$home/leftover.out" "unpark did not say the row was no longer parked"
  assert_equals 0 "$(shown "$home" pen body | grep -c '^Parked: ')" "the leftover record line stayed"
  pass "unpark gives back the call exactly, live again today"
}

test_park_and_unpark_work() {
  local home
  home=$(make_home park-work)
  tasks_in "$home" add radar-key "Request the radar key" --kind ship --repo sample >/dev/null \
    || fail "could not create the work fixture"
  FM_PARKED_PILE_NOW=2026-12-01T10:00:00Z run_pile "$home" park radar-key --words "drop it for now (no email)" \
    > "$home/park.out" || fail "park refused unheld work: $(cat "$home/park.out")"
  assert_grep "parked: radar-key (work)" "$home/park.out" "park did not say it parked work"
  assert_equals parked "$(shown "$home" radar-key hold_kind)" "the work is not parked"
  run_wrapper "$home" show radar-key > "$home/show.out" || fail "could not show the parked work"
  assert_grep 'hold_reason: "Parked: 2026-12-01T10:00:00Z: drop it for now (no email)"' "$home/show.out" \
    "the park's record is not the work's hold reason"
  assert_equals "" "$(shown "$home" radar-key body)" "the park wrote into the work's body"
  run_wrapper "$home" ready > "$home/ready.out" || fail "ready failed"
  assert_no_grep "radar-key" "$home/ready.out" "parked work reads as ready"
  run_wrapper "$home" ready --include-held > "$home/ready.out" || fail "ready --include-held failed"
  assert_no_grep "radar-key" "$home/ready.out" "ready --include-held named parked work in its held group"
  assert_no_grep "drop it for now" "$home/ready.out" "ready --include-held printed the park's words"

  run_pile "$home" unpark radar-key > "$home/unpark.out" || fail "unpark of work failed"
  assert_grep "unparked: radar-key (work, free to start)" "$home/unpark.out" "unpark did not free the work"
  assert_equals no "$(shown "$home" radar-key held)" "the work is still held"
  assert_equals - "$(shown "$home" radar-key hold_kind)" "the work kept a hold kind"
  run_wrapper "$home" ready > "$home/ready.out" || fail "ready failed"
  assert_grep "radar-key" "$home/ready.out" "unparked work is not ready to start"
  pass "park and unpark of unheld work"
}

test_park_refuses_what_it_cannot_give_back() {
  local home rc
  home=$(make_home park-refusals)
  tasks_in "$home" add vendor-wait "Wait for the vendor" --kind ship --repo sample >/dev/null || fail "fixture"
  tasks_in "$home" hold vendor-wait --kind external --reason "waiting on the vendor" >/dev/null || fail "fixture"
  tasks_in "$home" add an-idea "Some idea" --kind idea --repo sample >/dev/null || fail "fixture"
  tasks_in "$home" add finished "Finished work" --kind ship --repo sample >/dev/null || fail "fixture"
  tasks_in "$home" "done" finished >/dev/null || fail "fixture"
  tasks_in "$home" add plain "Plain work" --kind ship --repo sample >/dev/null || fail "fixture"

  rc=0; run_pile "$home" park vendor-wait --words "x" 2> "$home/err" || rc=$?
  expect_code 1 "$rc" "park of an outside wait"
  assert_grep "held external" "$home/err" "the refusal did not name the other hold"
  assert_equals external "$(shown "$home" vendor-wait hold_kind)" "a refused park changed the hold"
  rc=0; run_pile "$home" park an-idea --words "x" 2>/dev/null || rc=$?
  expect_code 1 "$rc" "park of an idea"
  rc=0; run_pile "$home" park finished --words "x" 2>/dev/null || rc=$?
  expect_code 1 "$rc" "park of a closed row"
  rc=0; run_pile "$home" park plain --words "x" --was work 2>/dev/null || rc=$?
  expect_code 2 "$rc" "the removed --was option"
  rc=0; run_pile "$home" park plain --words "  " 2>/dev/null || rc=$?
  expect_code 1 "$rc" "park with no words"
  rc=0; run_pile "$home" park plain --words "$(printf 'two\nlines')" 2>/dev/null || rc=$?
  expect_code 1 "$rc" "park with words on two lines"
  rc=0; run_pile "$home" park plain --words "$(printf 'later\tmaybe')" 2> "$home/err" || rc=$?
  expect_code 1 "$rc" "park with a tab in his words"
  assert_grep "one line of printable text" "$home/err" "the control-character refusal did not say why"
  rc=0; run_pile "$home" park missing --words "x" 2>/dev/null || rc=$?
  expect_code 1 "$rc" "park of a row that does not exist"
  rc=0; run_pile "$home" unpark plain 2>/dev/null || rc=$?
  expect_code 1 "$rc" "unpark of a row that is not parked"
  assert_equals - "$(shown "$home" plain hold_kind)" "a refused park held the row"
  pass "park refuses what unpark could not give back exactly"
}

# A park written around this script - by a bare tasks-axi, with or without a
# date - is never guessed at: list names it in a warning, and park and unpark
# refuse it until unpark --as says what it was. Its date never brings it back.
test_a_stray_park_is_named_and_refused() {
  local home rc
  home=$(make_home park-stray)
  tasks_in "$home" add tally "Tally board" --kind scout --repo sample >/dev/null || fail "fixture"
  tasks_in "$home" hold tally --kind parked --reason "Snoozed in T3" --until 2020-01-01 >/dev/null || fail "fixture"
  make_call "$home" cap
  tasks_in "$home" hold cap --kind parked --reason "Snoozed in T3 by the captain" >/dev/null || fail "fixture"

  PATH="$home/fakebin:$PATH" FM_HOME="$home" "$ROOT/bin/fm-hold-count.sh" > "$home/counts" \
    || fail "fm-hold-count failed"
  assert_grep "$(printf 'parked\ttally\t')" "$home/counts" "a dated stray park is not counted as parked"
  assert_no_regex "^(captain|put-off)	tally	" "$home/counts" "a dated stray park came back on its date"
  tasks_in "$home" add free "Free work" --kind ship --repo sample >/dev/null || fail "fixture"
  run_wrapper "$home" ready > "$home/ready.out" || fail "ready failed"
  assert_no_grep "tally" "$home/ready.out" "a stray park listed as ready once its date passed"
  assert_grep "free" "$home/ready.out" "ready left out unheld work"
  assert_grep "count: 1" "$home/ready.out" "ready did not count only the dispatchable work"
  run_wrapper "$home" ready --include-held > "$home/ready.out" || fail "ready --include-held failed"
  assert_no_regex "tally|cap|Snoozed" "$home/ready.out" "ready --include-held named a stray park"

  run_pile "$home" list > "$home/list.out" || fail "list failed"
  assert_grep "Parked: 0" "$home/list.out" "a stray park was counted into the pile"
  assert_grep "warning: tally is parked with no record of what it was" "$home/list.out" "list did not warn of the stray work park"
  assert_grep "warning: cap is parked with no record of what it was" "$home/list.out" "list did not warn of the stray call park"
  assert_no_regex "no record  " "$home/list.out" "list still prints the removed no-record pile line"
  for id in tally cap; do
    rc=0; run_pile "$home" unpark "$id" 2> "$home/err" || rc=$?
    expect_code 1 "$rc" "unpark of a stray park ($id)"
    assert_grep "no record of what it was" "$home/err" "the unpark refusal did not say why"
    rc=0; run_pile "$home" park "$id" --words "snooze it" 2> "$home/err" || rc=$?
    expect_code 1 "$rc" "park of a stray park ($id)"
    assert_grep "no record of what it was" "$home/err" "the park refusal did not say why"
    assert_grep "bin/fm-parked-pile.sh unpark $id --as call" "$home/err" "the refusal did not name the way back for a call"
    assert_grep "or --as work" "$home/err" "the refusal did not name the way back for work"
    assert_no_grep "tasks-axi unhold" "$home/err" "the refusal sent the user to a bare tasks-axi"
  done
  assert_equals parked "$(shown "$home" tally hold_kind)" "a refused park changed the stray hold"
  rc=0; run_pile "$home" unpark cap --as later 2>/dev/null || rc=$?
  expect_code 2 "$rc" "unpark --as with neither call nor work"

  # The way back the refusal names: --as work frees work to start, and --as
  # call holds a call for the captain again with its hold reason as the
  # question, after which it parks as the call it was.
  run_pile "$home" unpark tally --as work > "$home/unpark.out" || fail "unpark --as work failed: $(cat "$home/unpark.out")"
  assert_grep "unparked: tally (work, free to start)" "$home/unpark.out" "unpark --as work did not free the work"
  assert_equals - "$(shown "$home" tally hold_kind)" "the stray work kept a hold"
  run_wrapper "$home" ready > "$home/ready.out" || fail "ready failed"
  assert_grep "tally" "$home/ready.out" "the stray work is not free to start after unpark --as work"
  FM_CAPTAIN_HOLD_NOW=2026-12-05T08:00:00Z run_pile "$home" unpark cap --as call > "$home/unpark.out" \
    || fail "unpark --as call failed: $(cat "$home/unpark.out")"
  assert_grep "unparked: cap (call, waiting on the captain)" "$home/unpark.out" "unpark --as call did not bring the call back"
  assert_equals captain "$(shown "$home" cap hold_kind)" "the stray call did not come back as a captain call"
  assert_equals "Snoozed in T3 by the captain" "$(reason_of "$home" cap)" \
    "the stray call did not come back with its hold reason as the question"
  run_pile "$home" park cap --words "later" > "$home/park.out" || fail "the recovered call could not be parked"
  assert_grep "parked: cap (call)" "$home/park.out" "the recovered stray did not park as a call"
  assert_equals "Snoozed in T3 by the captain" "$(reason_of "$home" cap)" \
    "the recovered call did not keep its question"
  rc=0; run_pile "$home" unpark cap --as work 2> "$home/err" || rc=$?
  expect_code 1 "$rc" "unpark --as of a park with its record"
  assert_grep "unpark it without --as" "$home/err" "the --as refusal on a recorded park did not say why"
  assert_equals parked "$(shown "$home" cap hold_kind)" "a refused --as took a recorded call off the pile"
  pass "a stray park is warned of in list and refused by park and unpark until unpark --as names what it was"
}

# A parked call still follows the key it was placed for: once that key reads
# resolved, the divergence report names it until the follower settles it, as
# it would an active call, so it never comes back answered already.
test_a_parked_call_settles_when_its_key_resolves() {
  local home out show
  home=$(make_home park-key)
  make_call "$home" pen
  run_pile "$home" park pen --words "lets park this" >/dev/null || fail "could not park the call"
  printf 'resolved [key=pick]: the worker picked a\n' >> "$home/state/origin-pen.status"

  out=$(run_captain "$home" diverged) || fail "diverged failed"
  assert_contains "$out" "$(printf 'pen\torigin-pen\tpick')" "the divergence report missed a parked call whose key resolved"
  run_captain "$home" follow-keys > "$home/follow.out" || fail "follow-keys failed: $(cat "$home/follow.out")"
  show=$(tasks_in "$home" show pen --full)
  assert_contains "$show" "state: done" "the parked call outlived its resolved key"
  assert_contains "$show" "Resolution mode: key-closed" "the parked call closed without evidence"
  out=$(run_captain "$home" diverged) || fail "diverged failed"
  assert_equals "" "$out" "the settled call still reads as divergent"
  run_pile "$home" list > "$home/list.out" || fail "list failed"
  assert_equals "Parked: 0" "$(cat "$home/list.out")" "the settled call stayed on the pile"
  pass "a parked call settles when its key resolves, and diverged names it until then"
}

# A work item held for the captain on its worker's key, then parked.
make_keyed_work_call() {  # <home> <id> <status-lines>
  printf '%s' "$3" > "$1/state/origin-$2.status"
  tasks_in "$1" add "$2" "Voice pen build" --kind ship --repo sample >/dev/null || fail "could not add $2"
  run_captain "$1" hold "$2" --reason "Pick a pen (A or B)" --origin "origin-$2" --key pick >/dev/null \
    || fail "could not hold $2 for the captain"
  run_pile "$1" park "$2" --words "lets park this" >/dev/null || fail "could not park $2"
}

# A released key never takes a parked item off the pile, which only the
# captain's word does: released with no other decision open, it stays parked
# as it was, and follows no key any more.
test_a_parked_item_stays_parked_when_its_key_is_released() {
  local home out
  home=$(make_home park-key-released)
  make_keyed_work_call "$home" pen 'needs-decision [key=pick] [at=1]: pick a or b
'
  printf 'resolved [key=pick]: the worker picked a\n' >> "$home/state/origin-pen.status"
  run_captain "$home" follow-keys > "$home/follow.out" || fail "follow-keys failed: $(cat "$home/follow.out")"
  assert_grep "settled: pen" "$home/follow.out" "follow-keys did not report the settled parked item"
  assert_equals parked "$(shown "$home" pen hold_kind)" "a released key took the item off the pile"
  assert_equals "Pick a pen (A or B)" "$(reason_of "$home" pen)" "a released key changed the parked question"
  assert_no_grep "Captain hold key:" <(shown "$home" pen body) "the parked item still follows its released key"
  run_pile "$home" list > "$home/list.out" || fail "list failed"
  grep -Eq '^pen  parked .*  call  Voice pen build: lets park this$' "$home/list.out" || fail "the item left the pile: $(cat "$home/list.out")"
  out=$(run_captain "$home" diverged) || fail "diverged failed"
  assert_equals "" "$out" "the settled item still reads as divergent"
  run_captain "$home" follow-keys > "$home/follow.out" || fail "a second follow-keys failed"
  assert_equals parked "$(shown "$home" pen hold_kind)" "a second follow-keys took the item off the pile"
  run_pile "$home" unpark pen > "$home/unpark.out" || fail "unpark after a settled key failed: $(cat "$home/unpark.out")"
  assert_equals captain "$(shown "$home" pen hold_kind)" "the settled item did not come back as a call"
  assert_equals origin-pen "$(hold_origin_of "$home" pen)" "the call given back after its key settled lost its origin"
  pass "a parked item stays parked as it was when its key is released, and comes back with its origin"
}

# Released while the worker waits on another decision, the parked item carries
# that decision as its question and follows its key, and stays parked.
test_a_parked_item_stays_parked_when_its_key_carries() {
  local home
  home=$(make_home park-key-carried)
  make_keyed_work_call "$home" pen 'needs-decision [key=pick] [at=1]: pick a or b
needs-decision [key=ink] [at=2]: pick an ink, blue or black
'
  printf 'resolved [key=pick]: the worker picked a\n' >> "$home/state/origin-pen.status"
  run_captain "$home" follow-keys > "$home/follow.out" || fail "follow-keys failed: $(cat "$home/follow.out")"
  assert_equals "carried: pen (key pick resolved in origin-pen; now follows ink; it stays parked)" "$(cat "$home/follow.out")" \
    "the carried line did not say the parked item stays parked"
  assert_equals parked "$(shown "$home" pen hold_kind)" "a carried key took the item off the pile"
  assert_equals "pick an ink, blue or black" "$(reason_of "$home" pen)" \
    "the parked item did not carry the worker's next question"
  assert_grep "Captain hold key: ink on origin-pen" <(shown "$home" pen body) "the parked item does not follow the next key"
  run_pile "$home" list > "$home/list.out" || fail "list failed"
  grep -Eq '^pen  parked .*  call  Voice pen build: lets park this$' "$home/list.out" || fail "the carried item left the pile: $(cat "$home/list.out")"
  assert_equals origin-pen "$(hold_origin_of "$home" pen)" "the carried item lost its origin"
  run_drain "$home" > "$home/drain.out" || fail "drain failed: $(cat "$home/drain.out")"
  assert_grep "origin-pen [key=ink] needs-decision (parked, not waiting on the captain), " \
    "$home/drain.out" "the drain did not mark the carried decision parked: $(cat "$home/drain.out")"
  pass "a parked item carried to its worker's next decision stays parked with that question"
}

# A carried call that was never parked keeps its origin as well, so it still
# counts as waiting on the worker that raised it.
test_a_carried_call_keeps_its_origin() {
  local home
  home=$(make_home carry-origin)
  printf 'needs-decision [key=pick] [at=1]: pick a or b\nneeds-decision [key=ink] [at=2]: pick an ink\n' \
    > "$home/state/origin-pen.status"
  tasks_in "$home" add pen "Voice pen build" --kind ship --repo sample >/dev/null || fail "could not add pen"
  run_captain "$home" hold pen --reason "Pick a pen (A or B)" --origin origin-pen --key pick >/dev/null \
    || fail "could not hold pen for the captain"
  printf 'resolved [key=pick]: the worker picked a\n' >> "$home/state/origin-pen.status"
  run_captain "$home" follow-keys > "$home/follow.out" || fail "follow-keys failed: $(cat "$home/follow.out")"
  assert_grep "carried: pen" "$home/follow.out" "follow-keys did not carry the call"
  assert_equals captain "$(shown "$home" pen hold_kind)" "the carried call is not held for the captain"
  assert_equals origin-pen "$(hold_origin_of "$home" pen)" "the carried call lost its origin"
  run_drain "$home" > "$home/drain.out" || fail "drain failed: $(cat "$home/drain.out")"
  assert_grep "origin-pen [key=ink] needs-decision, " "$home/drain.out" \
    "the drain did not list the carried decision as waiting on the captain: $(cat "$home/drain.out")"
  pass "a call carried to its worker's next decision keeps its origin"
}

# His answer that releases a parked call ends the park, so its record line goes
# with it: unpark then reads the row as not parked, not as an interrupted unpark.
test_a_released_parked_call_drops_its_record() {
  local home rc
  home=$(make_home park-answer-release)
  make_call "$home" pen
  run_pile "$home" park pen --words "lets park this" >/dev/null || fail "could not park the call"
  printf 'Go with A.\n' > "$home/answer.txt"
  run_captain "$home" answer pen --decision-file "$home/answer.txt" --release > "$home/answer.out" \
    || fail "answer --release failed: $(cat "$home/answer.out")"
  assert_equals no "$(shown "$home" pen held)" "the released call is still held"
  assert_equals 0 "$(shown "$home" pen body | grep -c '^Parked: ')" "the released call kept its park record"
  rc=0; run_pile "$home" unpark pen > "$home/unpark.out" 2> "$home/unpark.err" || rc=$?
  expect_code 1 "$rc" "unpark of a released call"
  assert_grep "pen is not parked" "$home/unpark.err" "unpark did not read the released call as not parked"
  pass "his release of a parked call drops its park record"
}

test_list_prints_the_pile_oldest_first() {
  local home
  home=$(make_home park-list)
  make_call "$home" pen
  tasks_in "$home" add older "Older work" --kind ship --repo sample >/dev/null || fail "fixture"
  tasks_in "$home" add kept "Kept work" --kind ship --repo sample >/dev/null || fail "fixture"
  FM_PARKED_PILE_NOW=2026-12-03T10:00:00Z run_pile "$home" park pen --words "lets park this" >/dev/null || fail "park"
  FM_PARKED_PILE_NOW=2026-11-20T10:00:00Z run_pile "$home" park older --words "later, maybe" >/dev/null || fail "park"

  FM_PARKED_PILE_NOW=2026-12-04T10:00:00Z run_pile "$home" list > "$home/list.out" || fail "list failed"
  assert_equals "Parked: 2 (oldest first; bin/fm-parked-pile.sh unpark <id> brings one back)
older  parked 2026-11-20, 14 d ago  work  Older work: later, maybe
pen  parked 2026-12-03, 1 d ago  call  Voice pen design: lets park this" "$(cat "$home/list.out")" \
    "list did not print the pile oldest first with each item's age and words"

  run_pile "$home" unpark older >/dev/null || fail "unpark"
  run_pile "$home" unpark pen >/dev/null || fail "unpark"
  run_pile "$home" list > "$home/list.out" || fail "list of an empty pile failed"
  assert_equals "Parked: 0" "$(cat "$home/list.out")" "an empty pile did not say so"
  pass "list prints the pile oldest first, with each item's age and his words"
}

fm_test_run \
  test_park_keeps_a_call_and_drops_its_date \
  test_unpark_gives_back_the_call \
  test_park_and_unpark_work \
  test_park_refuses_what_it_cannot_give_back \
  test_a_stray_park_is_named_and_refused \
  test_a_parked_call_settles_when_its_key_resolves \
  test_a_parked_item_stays_parked_when_its_key_is_released \
  test_a_parked_item_stays_parked_when_its_key_carries \
  test_a_carried_call_keeps_its_origin \
  test_a_released_parked_call_drops_its_record \
  test_list_prints_the_pile_oldest_first
