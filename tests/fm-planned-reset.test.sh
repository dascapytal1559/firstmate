#!/usr/bin/env bash
# Behavior tests for bin/fm-planned-reset.sh and the weekly score's planned-reset
# inflation (quota_weekly and quota_planned_reset in bin/fm-quota-axi-lib.sh):
# a mark is set against the account's current weekly reset and its banked
# reset's expiry from T3's reading, listed as standing, ended or unread,
# cleared, and named in one digest line; while it stands the account's weekly
# score counts an extra week, and it ends by itself at the expiry, when the
# banked reset is applied, or when the week moves on.
#
# Each case writes a fake T3 data folder (userdata/settings.json and
# caches/<instance>.json, the shapes T3 saves). No real account is read.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-planned-reset)
TOOL="$ROOT/bin/fm-planned-reset.sh"
NOW=1796600000
RESET_A=2026-12-09T01:59:59.771Z
RESET_B=2026-12-10T06:00:00.080Z
EXPIRY=2026-12-10T22:00:00.000Z
EARLY_EXPIRY=2026-12-08T12:00:00.000Z

# new_case <name> -> sets CASE T3 HOME_DIR
new_case() {
  CASE="$TMP_ROOT/$1"
  T3="$CASE/t3"
  HOME_DIR="$CASE/home"
  mkdir -p "$T3/userdata" "$T3/caches" "$HOME_DIR/config" "$CASE/user-home"
  printf '{"providerInstances":{}}\n' > "$T3/userdata/settings.json"
}

# instance <id> [homePath]: a Claude instance in T3's settings.
instance() {
  local s="$T3/userdata/settings.json"
  jq --arg i "$1" --arg h "${2-}" '.providerInstances[$i] = {driver: "claudeAgent", enabled: true, config: {homePath: $h}}' \
    "$s" > "$s.tmp" && mv "$s.tmp" "$s"
}

# reading <id> <weekly-reset> [weekly-resets-banked expiry]: a fresh T3
# reading of that instance, with its banked resets as T3 saves them (a Fable
# reset always banked beside; no weekly one when the count is 0 or absent).
reading() {
  jq -n --arg i "$1" --arg r "$2" --arg n "${3-}" --arg e "${4-}" --arg at "$(jq -nr --argjson t "$((NOW - 60))" '$t | todate')" '
    ([if ($n != "" and ($n | tonumber) > 0) then {creditId: "full-reset-2611", kind: "weekly", label: "Weekly reset",
        availableCount: ($n | tonumber), expiresAt: $e} else empty end]
     + [{creditId: "launch-2610-fable", kind: "fable", label: "Fable reset", availableCount: 3, expiresAt: "2027-03-09T07:59:00.000Z"}]) as $o |
    {instanceId: $i, driver: "claudeAgent", enabled: true, auth: {email: "\($i)@example.test"},
     usageLimits: ({checkedAt: $at, windows: [
       {id: "seven_day", kind: "weekly", label: "Weekly", usedPercent: 62, windowDurationMins: 10080, resetsAt: $r}]}
       + (if $n == "" then {} else {resetCredits: {availableCount: ([$o[].availableCount] | add), options: $o}} end))}' \
    > "$T3/caches/$1.json"
}

# What every digest line with a standing mark says a mark does.
DIGEST_MEANING="the captain plans to apply each one's banked weekly reset, so its allowance left this week is to be used up: while a mark holds a banked reset, every job starts there whether or not it fits, and the reset is due when it runs out. Their weekly scores read inflated on purpose; not a bug. bin/fm-planned-reset.sh list"

run_tool() {
  env -i HOME="$CASE/user-home" PATH="$PATH" FM_HOME="$HOME_DIR" FM_PLANNED_RESET_NOW="${AT:-$NOW}" FM_QUOTA_NOW="$NOW" \
    ${TZ+TZ="$TZ"} "$TOOL" "$@" --t3-home "$T3"
}
run_clear() {
  env -i HOME="$CASE/user-home" PATH="$PATH" FM_HOME="$HOME_DIR" FM_PLANNED_RESET_NOW="$NOW" "$TOOL" clear "$@"
}
# marks_json: the marks the ranking reads now (fm_planned_resets_json).
marks_json() {
  # shellcheck disable=SC2016  # the inner script reads its own positional arguments.
  env -i HOME="$CASE/user-home" PATH="$PATH" FM_PLANNED_RESET_NOW="${AT:-$NOW}" \
    bash -c '. "$1/bin/fm-planned-reset-lib.sh"; fm_planned_resets_json "$2" "$3"' _ "$ROOT" "$HOME_DIR/config" "$T3" |
    jq -c '[.[].instance]'
}

# marks_banked: each mark's banked count as the ranking reads it.
marks_banked() {
  # shellcheck disable=SC2016  # the inner script reads its own positional arguments.
  env -i HOME="$CASE/user-home" PATH="$PATH" FM_PLANNED_RESET_NOW="${AT:-$NOW}" \
    bash -c '. "$1/bin/fm-planned-reset-lib.sh"; fm_planned_resets_json "$2" "$3"' _ "$ROOT" "$HOME_DIR/config" "$T3" |
    jq -c '[.[].banked]'
}

test_set_list_digest_and_clear() {
  local out rc file
  new_case basic
  file="$HOME_DIR/config/claude-planned-resets"
  instance claudeAgent "$CASE/one"
  instance claudeSecond
  reading claudeAgent "$RESET_A" 1 "$EXPIRY"
  reading claudeSecond "$RESET_B" 1 "$EXPIRY"
  printf 'claude=claudeSecond\n' > "$HOME_DIR/config/t3code-instances"

  out=$(run_tool digest); rc=$?
  expect_code 0 "$rc" "digest with no marks succeeds"
  assert_equals "" "$out" "digest prints nothing with no marks"

  out=$(run_tool set claudeagent --words "use account 1 before I apply its reset" 2>&1); rc=$?
  expect_code 0 "$rc" "set succeeds: $out"
  assert_contains "$out" "claudeAgent marked against its weekly reset $RESET_A; it reads inflated until $EXPIRY (from T3's reading of its banked weekly reset)" \
    "set names the reset it was set against and the banked reset's expiry from T3"
  assert_contains "$(head -1 "$file")" "read inflated ON PURPOSE" "the file opens with the note saying why"
  assert_grep "# claudeAgent reads inflated until $EXPIRY, or until its banked reset is applied." "$file" "the note names the expiry"
  assert_grep "claudeAgent reset=$RESET_A expires=$EXPIRY credits=1 set=2026-12-06T23:33:20Z words=use account 1 before I apply its reset" "$file" \
    "the mark records instance, reset, expiry, banked count, time and words"

  out=$(run_tool set default --words "and account 2" 2>&1); rc=$?
  expect_code 0 "$rc" "default names the standing instance: $out"
  assert_grep "claudeSecond reset=$RESET_B expires=$EXPIRY " "$file" "the standing instance is marked"

  out=$(run_tool set claudeAgent --words "account 1, again" 2>&1)
  [ "$(grep -c '^claudeAgent ' "$file")" = 1 ] || fail "setting again replaces the mark: $(cat "$file")"
  assert_grep " words=account 1, again" "$file" "the new words are kept"

  out=$(run_tool list)
  assert_contains "$out" "claudeAgent state=standing reset=$RESET_A now=$RESET_A expires=$EXPIRY " "a matching reset stands"
  assert_contains "$out" "claudeSecond state=standing reset=$RESET_B now=$RESET_B " "both stand"
  assert_contains "$out" "claudeAgent state=standing reset=$RESET_A now=$RESET_A expires=$EXPIRY banked=1 set=" "list names the banked resets held"
  assert_equals '["claudeSecond","claudeAgent"]' "$(marks_json)" "the ranking reads both marks"
  assert_equals '[1,1]' "$(marks_banked)" "the ranking reads each mark's banked resets"

  out=$(run_tool digest)
  assert_equals "PLANNED RESETS: claudeSecond (standing until $EXPIRY), claudeAgent (standing until $EXPIRY) - $DIGEST_MEANING" \
    "$out" "digest prints one line naming each marked account, until when, and what a mark does"

  out=$(run_clear claudeAgent); rc=$?
  expect_code 0 "$rc" "clear succeeds"
  assert_not_contains "$(cat "$file")" "claudeAgent reset=" "the mark is gone"
  out=$(run_clear claudeAgent 2>&1); rc=$?
  expect_code 1 "$rc" "clearing an unmarked account is refused"
  run_clear claudeSecond >/dev/null
  assert_absent "$file" "clearing the last mark removes the file"
  pass "set records a mark against the current reset and the banked reset's expiry, list and digest show it, clear removes it"
}

test_set_refuses_without_an_instance_a_reset_or_an_expiry() {
  local out rc file
  new_case refuse
  file="$HOME_DIR/config/claude-planned-resets"
  instance claudeAgent
  out=$(run_tool set claudeNope --words x 2>&1); rc=$?
  expect_code 1 "$rc" "an unknown instance is refused"
  assert_contains "$out" "claudeNope is not a Claude instance" "the refusal names the account"
  out=$(run_tool set claudeAgent --words x 2>&1); rc=$?
  expect_code 1 "$rc" "no reading means no known reset, so set is refused"
  assert_contains "$out" "T3 has no current weekly reset for claudeAgent" "the refusal says why"
  out=$(run_tool set claudeAgent 2>&1); rc=$?
  expect_code 2 "$rc" "the captain's words are required"
  # T3 reads the week but names no banked weekly reset: the expiry must be given.
  reading claudeAgent "$RESET_A" 0
  out=$(run_tool set claudeAgent --words x 2>&1); rc=$?
  expect_code 1 "$rc" "no known expiry is refused"
  assert_contains "$out" "names no banked weekly reset for claudeAgent, so its expiry is unknown; give it with --expires" "the refusal says how to give it"
  assert_absent "$file" "a refused set writes nothing"
  out=$(run_tool set claudeAgent --words x --expires 2026-12-10T22:00:00Z 2>&1); rc=$?
  expect_code 0 "$rc" "a hand-given expiry is accepted: $out"
  assert_contains "$out" "until 2026-12-10T22:00:00Z (given by hand: T3's reading names no banked weekly reset)" "set says the expiry was given by hand"
  assert_grep "claudeAgent reset=$RESET_A expires=2026-12-10T22:00:00Z credits=0 " "$file" "the hand-given expiry is recorded"
  pass "set refuses an unknown account, reset, or expiry, and takes a hand-given expiry only when T3 names none"
}

test_a_mark_ends_by_itself() {
  local out rolled
  new_case expiry
  instance claudeAgent
  reading claudeAgent "$RESET_A" 1 "$EXPIRY"
  run_tool set claudeAgent --words "use it" >/dev/null 2>&1
  # A slightly different reading of the same reset still matches.
  reading claudeAgent 2026-12-09T02:00:30Z 1 "$EXPIRY"
  assert_contains "$(run_tool list)" "claudeAgent state=standing" "the same reset read seconds apart still stands"

  # Past the banked reset's expiry, routing is back to normal with no one
  # touching anything.
  out=$(AT=$(( $(jq -nr --arg e "$EXPIRY" '$e | sub("\\.[0-9]+"; "") | fromdateiso8601') + 1 )) run_tool list)
  assert_contains "$out" "claudeAgent state=ended" "past its expiry the mark has ended"
  assert_contains "$out" "why=its banked reset expired at $EXPIRY" "and says why"
  # A second account whose banked reset expires on 8 Dec, before its week
  # resets on 10 Dec: between the two, only the expiry can end its mark.
  instance claudeEarly
  reading claudeEarly "$RESET_B" 1 "$EARLY_EXPIRY"
  run_tool set claudeEarly --words "use it early" >/dev/null 2>&1
  assert_equals '["claudeAgent","claudeEarly"]' "$(marks_json)" "before the expiry, the ranking reads the mark"
  assert_equals '["claudeAgent"]' \
    "$(AT=$(( $(jq -nr --arg e "$EARLY_EXPIRY" '$e | sub("\\.[0-9]+"; "") | fromdateiso8601') + 1 )) marks_json)" \
    "the ranking reads no mark past its expiry, while its week and banked count still stand"
  run_clear claudeEarly >/dev/null

  # The captain applied the banked reset: T3 shows none left, before the
  # fresh week is even read.
  reading claudeAgent "$RESET_A" 0
  assert_contains "$(run_tool list)" "why=a banked reset was applied (0 left of 1)" "a dropped banked count ends the mark"
  assert_equals '[]' "$(marks_json)" "the ranking reads no mark once the reset is applied"

  # A fresh week started.
  reading claudeAgent 2026-12-13T05:00:00Z 1 "$EXPIRY"
  assert_contains "$(run_tool list)" "claudeAgent state=ended reset=$RESET_A now=2026-12-13T05:00:00Z expires=$EXPIRY" "a moved reset ends the mark"
  # No reading: nothing inflates until one matches.
  rm "$T3/caches/claudeAgent.json"
  assert_contains "$(run_tool list)" "claudeAgent state=unread reset=$RESET_A now=- " "no reading is unread"
  assert_equals '["claudeAgent"]' "$(marks_json)" "with no reading the mark still stands for a pick that falls back to unmeasured accounts"
  # Still no reading, but the week it was set against has rolled over.
  rolled=$(( $(jq -nr --arg e "$RESET_A" '$e | sub("\\.[0-9]+"; "") | fromdateiso8601') + 1 ))
  out=$(AT=$rolled run_tool list)
  assert_contains "$out" "claudeAgent state=ended reset=$RESET_A now=- " "past its week's reset the mark has ended, reading or not"
  assert_contains "$out" "why=its week rolled over" "and says why"
  assert_equals '[]' "$(AT=$rolled marks_json)" \
    "the ranking reads no mark past its week's reset, even with no reading to match it against"
  pass "a mark ends by itself at the banked reset's expiry, when the reset is applied, or when the week moves on, read or not"
}

test_the_digest_names_banked_resets_and_ended_marks() {
  local out file
  new_case digest
  file="$HOME_DIR/config/claude-planned-resets"
  instance claudeAgent
  instance claudeSecond
  # claudeAgent: a mark given by hand with no banked reset; claudeSecond: one
  # holding a banked reset.
  reading claudeAgent "$RESET_A" 0
  reading claudeSecond "$RESET_B" 1 "$EXPIRY"
  run_tool set claudeAgent --words "use account 1" --expires "$EXPIRY" >/dev/null 2>&1
  run_tool set claudeSecond --words "use account 2" >/dev/null 2>&1
  assert_equals '[0,1]' "$(marks_banked)" "the ranking reads a hand-given mark as holding no banked reset"
  out=$(run_tool digest)
  assert_equals "PLANNED RESETS: claudeAgent (standing until $EXPIRY, no banked reset: ranks first only), claudeSecond (standing until $EXPIRY) - $DIGEST_MEANING" \
    "$out" "a mark with no banked reset is named as ranking first only"
  assert_not_contains "$(cat "$file")" "still checked on real figures" "the note still says fit is checked on real figures"
  assert_grep "every" "$file" "the note says a mark holding a banked reset takes every job"

  # claudeSecond's reset was applied: it is listed to clear beside the one standing.
  reading claudeSecond "$RESET_B" 0
  out=$(run_tool digest)
  assert_equals "PLANNED RESETS: claudeAgent (standing until $EXPIRY, no banked reset: ranks first only) - ${DIGEST_MEANING% bin/fm-planned-reset.sh list} Ended marks to clear: claudeSecond: a banked reset was applied (0 left of 1). bin/fm-planned-reset.sh list" \
    "$out" "an ended mark beside a standing one is named to clear"

  # Every mark has ended: nothing reads inflated, and the line says so.
  out=$(AT=$(( $(jq -nr --arg e "$EXPIRY" '$e | sub("\\.[0-9]+"; "") | fromdateiso8601') + 1 )) run_tool digest)
  assert_equals "PLANNED RESETS: none standing; ended marks to clear: claudeAgent: its banked reset expired at $EXPIRY; claudeSecond: its banked reset expired at $EXPIRY (bin/fm-planned-reset.sh clear <account>)" \
    "$out" "with every mark ended the digest names those to clear"
  assert_not_contains "$out" "inflated" "an all-ended digest says accounts read inflated"
  pass "the digest names whether each standing mark holds a banked reset, and the ended marks to clear"
}

test_digest_reads_only_saved_readings() {
  local out rc
  new_case digest-cached
  instance claudeAgent
  reading claudeAgent "$RESET_A" 1 "$EXPIRY"
  run_tool set claudeAgent --words "use it" >/dev/null 2>&1
  # An hour on, the reading is old and FirstMate is signed in to T3, so a read
  # that asks T3 to read it again runs node, which records its call here.
  mkdir -p "$CASE/fakebin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/node-calls"\nexit 1\n' "$CASE" > "$CASE/fakebin/node"
  chmod +x "$CASE/fakebin/node"
  printf '{}\n' > "$HOME_DIR/config/t3code-token"
  out=$(env -i HOME="$CASE/user-home" PATH="$CASE/fakebin:$PATH" FM_HOME="$HOME_DIR" FM_PLANNED_RESET_NOW="$NOW" \
    FM_QUOTA_NOW="$((NOW + 3600))" "$TOOL" digest --t3-home "$T3"); rc=$?
  expect_code 0 "$rc" "digest succeeds"
  assert_contains "$out" "PLANNED RESETS: claudeAgent (standing until $EXPIRY)" "digest reads the saved reading, kept as last known"
  assert_absent "$CASE/node-calls" "digest never asks T3 to read again"
  env -i HOME="$CASE/user-home" PATH="$CASE/fakebin:$PATH" FM_HOME="$HOME_DIR" FM_PLANNED_RESET_NOW="$NOW" \
    FM_QUOTA_NOW="$((NOW + 3600))" "$TOOL" list --t3-home "$T3" >/dev/null
  assert_grep "usage-refresh" "$CASE/node-calls" "list does ask T3 to read the old reading again"
  pass "digest answers from T3's saved readings alone, never waiting on T3"
}

test_no_marks_print_nothing_without_jq() {
  local out rc tool
  new_case no-jq
  mkdir -p "$CASE/bin"
  for tool in bash dirname; do ln -s "$(command -v "$tool")" "$CASE/bin/$tool"; done
  out=$(env -i HOME="$CASE/user-home" PATH="$CASE/bin" FM_HOME="$HOME_DIR" "$TOOL" digest 2>&1); rc=$?
  expect_code 0 "$rc" "digest with no marks succeeds without jq"
  assert_equals "" "$out" "and prints nothing, not an error"
  out=$(env -i HOME="$CASE/user-home" PATH="$CASE/bin" FM_HOME="$HOME_DIR" "$TOOL" list 2>&1); rc=$?
  expect_code 0 "$rc" "list with no marks succeeds without jq"
  assert_equals "" "$out" "and prints nothing"
  printf 'claudeAgent reset=%s expires=%s credits=1 set=2026-12-06T23:33:20Z words=x\n' "$RESET_A" "$EXPIRY" > "$HOME_DIR/config/claude-planned-resets"
  out=$(env -i HOME="$CASE/user-home" PATH="$CASE/bin" FM_HOME="$HOME_DIR" "$TOOL" digest 2>&1); rc=$?
  expect_code 2 "$rc" "with a mark recorded, digest needs jq"
  assert_contains "$out" "jq is required" "and says so"
  pass "with no mark recorded, list and digest print nothing even where jq is missing"
}

test_a_zoned_time_is_the_same_instant_on_any_host() {
  local out
  new_case zoned
  instance claudeAgent
  reading claudeAgent "$RESET_A" 0
  # A host eleven hours ahead of UTC must read +00:00 as UTC, so an hour
  # after the expiry the mark has ended there too.
  TZ=Australia/Melbourne run_tool set claudeAgent --words x --expires 2026-12-10T22:00:00+00:00 >/dev/null 2>&1
  out=$(TZ=Australia/Melbourne AT=$(jq -nr '"2026-12-10T23:00:00Z" | fromdateiso8601') run_tool list)
  assert_contains "$out" "claudeAgent state=ended" "an hour past a +00:00 expiry the mark has ended"
  assert_contains "$out" "why=its banked reset expired at 2026-12-10T22:00:00+00:00" "because its banked reset expired, read at its own offset"
  pass "a time with a UTC offset is read as that instant whatever the host's time zone"
}

test_a_malformed_file_is_refused_by_the_command() {
  local out rc
  new_case malformed
  printf 'claudeAgent reset=soon expires=2026-12-10T22:00:00Z credits=1 set=now words=x\n' > "$HOME_DIR/config/claude-planned-resets"
  out=$(run_tool list 2>&1); rc=$?
  expect_code 2 "$rc" "a malformed file is an error"
  assert_contains "$out" "line 1: reset=, expires= and set= must be ISO times" "the line and problem are named"
  printf 'claudeAgent reset=2026-12-09T02:00:00Z set=2026-12-07T00:00:00Z words=x\n' > "$HOME_DIR/config/claude-planned-resets"
  out=$(run_tool list 2>&1); rc=$?
  expect_code 2 "$rc" "a mark without an expiry is an error"
  assert_contains "$out" "expected expires= next" "the missing expiry is named"
  printf 'claudeAgent reset=2026-12-09T02:00:00Z expires=2026-12-10T22:00:00Z credits=1 set=2026-12-07T00:00:00Z\n' > "$HOME_DIR/config/claude-planned-resets"
  out=$(run_tool list 2>&1); rc=$?
  expect_code 2 "$rc" "a mark without the captain's words is an error"
  assert_contains "$out" "no words=" "the missing words are named"
  pass "a malformed planned-reset file is refused with its line and problem"
}

test_the_score_counts_an_extra_week_while_a_mark_stands() {
  local out
  # One weekly window: 30% left with 2 days (28.57% of the week) to go,
  # weight 1 + 5/6. Unmarked 30 / 28.57 x 1.8333 = 1.925; marked, 130%.
  out=$(bash -c '. "$1/bin/fm-quota-axi-lib.sh"; jq -nc "$FM_QUOTA_WEEKLY_JQ"'"'"'
    {provider: "claude", accountKey: "claudeagent",
     windows: [{id: "five_hour", kind: "session", percentRemaining: 1},
               {id: "seven_day", kind: "weekly", percentRemaining: 30, resetsAt: "2026-12-09T01:59:59.771+00:00",
                pace: {timeRemainingPercent: (200 / 7), cycleSeconds: 604800}}]} as $row |
    {boundedBy: ["five_hour", "seven_day"]} as $e |
    [{instance: "claudeAgent", ids: ["claudeAgent"], reset: "2026-12-09T02:00:00Z"}] as $marks |
    [quota_weekly($row; $e),
     quota_weekly($row; $e; quota_planned_reset($marks; $row; ["claudeAgent"])),
     quota_planned_reset($marks; $row; ["claudeSecond"]),
     quota_planned_reset($marks; $row | .windows[1].resetsAt = "2026-12-16T02:00:00Z"; ["claudeAgent"]),
     quota_planned_reset($marks; $row | .provider = "codex"; ["claudeAgent"])]'"'"'' _ "$ROOT")
  assert_equals '[{"value":1.925,"windows":["seven_day"],"why":null,"inflated":false},{"value":8.3417,"windows":["seven_day"],"why":null,"inflated":true},null,null,null]' \
    "$out" "a standing mark adds 100 to the week; another account, a moved reset, or another provider gets none"
  pass "quota_weekly counts an extra week only for the marked Claude account while its reset matches"
}

test_a_login_folder_with_quotes_keeps_its_mark() {
  local folder out rc
  new_case odd-folder
  folder="$CASE/a \"quoted\" \\ folder"
  instance claudeOdd "$folder"
  reading claudeOdd "$RESET_A" 1 "$EXPIRY"
  printf 'claudeOdd reset=%s expires=%s credits=1 set=2026-12-06T23:33:20Z words=a folder with quotes\n' "$RESET_A" "$EXPIRY" \
    > "$HOME_DIR/config/claude-planned-resets"
  # shellcheck disable=SC2016  # the inner script reads its own positional arguments.
  out=$(env -i HOME="$CASE/user-home" PATH="$PATH" FM_PLANNED_RESET_NOW="$NOW" \
    bash -c '. "$1/bin/fm-planned-reset-lib.sh"; fm_planned_resets_json "$2" "$3"' _ "$ROOT" "$HOME_DIR/config" "$T3" 2>&1); rc=$?
  expect_code 0 "$rc" "a login folder with a double quote and a backslash reads: $out"
  assert_equals "$(jq -cn --arg root "root:$folder" '["claudeOdd", $root]')" "$(jq -c '.[0].ids' <<< "$out")" \
    "the mark keeps its instance id and its login folder exactly as T3's settings name it"
  pass "a mark on a login folder whose path holds a double quote or a backslash still stands"
}

test_set_list_digest_and_clear
test_a_login_folder_with_quotes_keeps_its_mark
test_set_refuses_without_an_instance_a_reset_or_an_expiry
test_a_mark_ends_by_itself
test_the_digest_names_banked_resets_and_ended_marks
test_digest_reads_only_saved_readings
test_no_marks_print_nothing_without_jq
test_a_zoned_time_is_the_same_instant_on_any_host
test_a_malformed_file_is_refused_by_the_command
test_the_score_counts_an_extra_week_while_a_mark_stands

echo "# all fm-planned-reset tests passed"
