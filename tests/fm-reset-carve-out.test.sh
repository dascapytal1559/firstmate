#!/usr/bin/env bash
# Behavior tests for bin/fm-reset-carve-out.sh and the weekly score's carve-out
# inflation (quota_weekly and quota_carve_out in bin/fm-quota-axi-lib.sh): an
# entry is added from the captain's words against the banked resets T3's
# reading shows, changed, ended, listed as standing, ended or unread, named in
# one digest line, and asked whether a reset may be applied; it ends by itself
# at its stop point, a banked count or a time; while it stands the account's
# weekly score counts an extra week, for Claude and Codex alike.
#
# Each case writes a fake T3 data folder (userdata/settings.json and
# caches/<instance>.json, the shapes T3 saves). No real account is read.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-reset-carve-out)
TOOL="$ROOT/bin/fm-reset-carve-out.sh"
NOW=1796600000
SAID=2026-12-09T08:07:00Z
WORDS="Hey u should have put them on account2 and apply reset when needed"

# new_case <name> -> sets CASE T3 HOME_DIR
new_case() {
  CASE="$TMP_ROOT/$1"
  T3="$CASE/t3"
  HOME_DIR="$CASE/home"
  mkdir -p "$T3/userdata" "$T3/caches" "$HOME_DIR/config" "$CASE/user-home"
  printf '{"providerInstances":{}}\n' > "$T3/userdata/settings.json"
}

# instance <id> [homePath] [driver]: an instance in T3's settings (Claude by default).
instance() {
  local s="$T3/userdata/settings.json"
  jq --arg i "$1" --arg h "${2-}" --arg d "${3:-claudeAgent}" '.providerInstances[$i] = {driver: $d, enabled: true, config: {homePath: $h}}' \
    "$s" > "$s.tmp" && mv "$s.tmp" "$s"
}

# reading <id> [weekly-resets-banked]: a fresh T3 reading of a Claude
# instance, with its banked resets as T3 saves them (a Fable reset always
# banked beside, which never counts; no reset credits at all when the count
# is absent).
reading() {
  jq -n --arg i "$1" --arg n "${2-}" '
    ([if ($n != "" and ($n | tonumber) > 0) then {creditId: "full-reset-2611", kind: "weekly", label: "Weekly reset",
        availableCount: ($n | tonumber), expiresAt: "2026-12-10T22:00:00.000Z"} else empty end]
     + [{creditId: "launch-2610-fable", kind: "fable", label: "Fable reset", availableCount: 3, expiresAt: "2027-03-09T07:59:00.000Z"}]) as $o |
    {instanceId: $i, driver: "claudeAgent", enabled: true,
     usageLimits: ({windows: [{id: "seven_day", kind: "weekly", usedPercent: 62, resetsAt: "2026-12-10T06:00:00.080Z"}]}
       + (if $n == "" then {} else {resetCredits: {availableCount: ([$o[].availableCount] | add), options: $o}} end))}' \
    > "$T3/caches/$1.json"
}

# codex_reading <id> <banked>: a Codex reading, whose resets have no kinds.
codex_reading() {
  jq -n --arg i "$1" --argjson n "$2" '{instanceId: $i, driver: "codex", enabled: true,
    usageLimits: {windows: [{id: "primary", usedPercent: 13, resetsAt: "2026-12-10T08:10:05.000Z"}],
      resetCredits: {availableCount: $n, nextExpiresAt: "2026-12-12T22:50:25.000Z"}}}' > "$T3/caches/$1.json"
}

run_tool() {
  env -i HOME="$CASE/user-home" PATH="${TOOL_PATH:-$PATH}" FM_HOME="$HOME_DIR" FM_CARVE_OUT_NOW="${AT:-$NOW}" \
    ${TZ+TZ="$TZ"} "$TOOL" "$@" --t3-home "$T3"
}
run_end() {
  env -i HOME="$CASE/user-home" PATH="$PATH" FM_HOME="$HOME_DIR" FM_CARVE_OUT_NOW="$NOW" "$TOOL" end "$@"
}
# carves <jq>: the standing entries the readers see now (fm_carve_outs_json), through <jq>.
carves() {
  # shellcheck disable=SC2016  # the inner script reads its own positional arguments.
  env -i HOME="$CASE/user-home" PATH="$PATH" FM_CARVE_OUT_NOW="${AT:-$NOW}" \
    bash -c '. "$1/bin/fm-reset-carve-out-lib.sh"; fm_carve_outs_json "$2" "$3"' _ "$ROOT" "$HOME_DIR/config" "$T3" |
    jq -c "${1:-[.[].instance]}"
}
epoch() { jq -nr --arg t "$1" '$t | fromdateiso8601'; }

test_add_list_digest_change_and_end() {
  local out rc file
  new_case basic
  file="$HOME_DIR/config/reset-carve-outs"
  instance claudeAgent "$CASE/one"
  instance claudeSecond
  instance codex '' codex
  reading claudeAgent 2
  reading claudeSecond 1
  codex_reading codex 2
  printf 'claude=claudeSecond\n' > "$HOME_DIR/config/t3code-instances"

  out=$(run_tool digest); rc=$?
  expect_code 0 "$rc" "digest with no entries succeeds"
  assert_equals "" "$out" "digest prints nothing with no entries"

  out=$(run_tool add default --treat takes-every-job --words "$WORDS" --said "$SAID" 2>&1); rc=$?
  expect_code 0 "$rc" "add succeeds: $out"
  assert_contains "$out" "claudeSecond added: takes-every-job, use 1 of 1 banked resets, stops at banked:0" \
    "add names the treatment, the resets and the default stop point"
  assert_contains "$(head -1 "$file")" "Reset carve-outs" "the file opens with its note"
  assert_grep "weekly score reads inflated ON PURPOSE" "$file" "the note says why a high score is not a bug"
  assert_grep "claudeSecond use=1/1 treat=takes-every-job stop=banked:0 said=$SAID words=$WORDS" "$file" \
    "the entry records the resets, treatment, stop point, time and words"

  out=$(run_tool add claudeagent --treat first-in-line-must-fit --stop at:2026-12-12T00:00:00Z --words "account 1 next, if it fits" 2>&1); rc=$?
  expect_code 0 "$rc" "a lane key names its instance: $out"
  assert_grep "claudeAgent use=1/2 treat=first-in-line-must-fit stop=at:2026-12-12T00:00:00Z said=2026-12-06T23:33:20Z words=account 1 next, if it fits" "$file" \
    "a stop time is kept, and said= defaults to now"
  out=$(run_tool add codex --treat takes-every-job --use 2 --words "burn codex, use both resets" 2>&1); rc=$?
  expect_code 0 "$rc" "a Codex instance takes an entry: $out"
  assert_grep "codex use=2/2 treat=takes-every-job stop=banked:0 " "$file" "Codex counts its banked resets too"

  out=$(run_tool add claudeSecond --treat takes-every-job --words again 2>&1); rc=$?
  expect_code 1 "$rc" "a second entry for one account is refused"
  assert_contains "$out" "claudeSecond already has a reset carve-out; change or end it" "and says to change it"

  out=$(run_tool list)
  assert_contains "$out" "claudeSecond state=standing treat=takes-every-job use=1/1 applied=0 banked=1 can-apply=yes stop=banked:0 said=$SAID words=$WORDS" \
    "list shows the entry, what T3 shows now and whether a reset may be applied"
  assert_contains "$out" "claudeAgent state=standing treat=first-in-line-must-fit use=1/2 applied=0 banked=2 can-apply=yes" "both stand"
  assert_contains "$out" "codex state=standing treat=takes-every-job use=2/2 applied=0 banked=2 can-apply=yes" "the Codex entry stands"
  assert_equals '["claudeSecond","claudeAgent","codex"]' "$(carves)" "the readers see every entry, in the file's order"
  assert_equals '[["claudeSecond","root:"],["claudeAgent","root:'"$CASE"'/one"],["codex"]]' "$(carves '[.[].ids]')" \
    "a Claude entry is known by its instance and its login folder (the ordinary one is root:), a Codex one by its instance"

  out=$(run_tool digest)
  assert_contains "$out" "RESET CARVE-OUTS (checked before sizing; an account with none is sized normally): claudeSecond takes every job, fit or not, use 1 of 1 resets (0 used, 1 banked now) until T3 shows 0 banked; his words $SAID: \"$WORDS\"" \
    "the digest names each account's treatment, when it stops and his words with their time"
  assert_contains "$out" "claudeAgent first in line, must fit, use 1 of 2 resets (0 used, 2 banked now) until 2026-12-12T00:00:00Z" "a stop time is named"
  assert_contains "$out" ". Their weekly scores read inflated on purpose. bin/fm-reset-carve-out.sh list" "and that the high scores are deliberate"

  out=$(run_tool change claudeAgent --use 2 --words "use both on account 1" 2>&1); rc=$?
  expect_code 0 "$rc" "change succeeds: $out"
  assert_grep "claudeAgent use=2/2 treat=first-in-line-must-fit stop=at:2026-12-12T00:00:00Z said=2026-12-06T23:33:20Z words=use both on account 1" "$file" \
    "change keeps a stop time the captain gave"
  out=$(run_tool change codex --use 1 --words "only one codex reset" --said 2026-12-09T09:00:00Z 2>&1)
  assert_grep "codex use=1/2 treat=takes-every-job stop=banked:1 said=2026-12-09T09:00:00Z words=only one codex reset" "$file" \
    "a default stop follows a new --use"
  out=$(run_tool change codex --words "nothing to change" 2>&1); rc=$?
  expect_code 1 "$rc" "change with nothing to change is refused"
  out=$(run_tool change claudeThird --treat takes-every-job --words x 2>&1); rc=$?
  expect_code 1 "$rc" "change of an account with no entry is refused"
  assert_contains "$out" "claudeThird has no reset carve-out" "and says so"
  [ "$(sed -n '9p' "$file" | cut -d' ' -f1)" = claudeSecond ] || fail "a change keeps the file's order: $(cat "$file")"

  out=$(run_end codex); rc=$?
  expect_code 0 "$rc" "end succeeds"
  assert_contains "$out" "reset carve-out: codex ended" "end says so"
  ! grep -q '^codex ' "$file" || fail "end removes the entry"
  run_end claudeAgent >/dev/null
  run_end claudeSecond >/dev/null
  assert_absent "$file" "ending the last entry removes the file"
  out=$(run_end claudeSecond 2>&1); rc=$?
  expect_code 1 "$rc" "ending an entry that does not exist is refused"
  pass "entries are added from his words, listed, named in the digest, changed and ended"
}

test_add_refuses_what_it_cannot_count() {
  local out rc
  new_case refusals
  instance claudeAgent
  instance grok '' grok
  reading claudeAgent 1

  out=$(run_tool add claudeMissing --treat takes-every-job --words x 2>&1); rc=$?
  expect_code 1 "$rc" "an unknown instance is refused"
  assert_contains "$out" "claudeMissing is not a Claude or Codex instance" "and says so"
  out=$(run_tool add grok --treat takes-every-job --words x 2>&1); rc=$?
  expect_code 1 "$rc" "an instance with no banked resets is refused"

  out=$(run_tool add claudeAgent --treat takes-every-job --use 2 --words x 2>&1); rc=$?
  expect_code 1 "$rc" "using more resets than it holds is refused"
  assert_contains "$out" "claudeAgent holds 1 banked reset, fewer than --use 2" "and says how many it holds"
  out=$(run_tool add claudeAgent --treat takes-every-job --use 0 --words x 2>&1); rc=$?
  expect_code 1 "$rc" "--use 0 with no stop is refused"
  out=$(run_tool add claudeAgent --treat first-in-line-must-fit --use 0 --stop banked:1 --words x 2>&1); rc=$?
  expect_code 1 "$rc" "an entry already at its stop point is refused"
  assert_contains "$out" "so the entry would already have ended" "and says so"
  out=$(run_tool add claudeAgent --treat first-in-line-must-fit --stop at:2026-12-01T00:00:00Z --words x 2>&1); rc=$?
  expect_code 1 "$rc" "a stop time already past is refused"

  out=$(run_tool add claudeAgent --treat all --words x 2>&1); rc=$?
  expect_code 2 "$rc" "an unknown treatment is a usage error"
  out=$(run_tool add claudeAgent --treat takes-every-job 2>&1); rc=$?
  expect_code 2 "$rc" "an entry needs his words"
  out=$(run_tool add claudeAgent --treat takes-every-job --words "  " 2>&1); rc=$?
  expect_code 2 "$rc" "blank words are refused"
  out=$(run_tool add claudeAgent --words x 2>&1); rc=$?
  expect_code 2 "$rc" "add needs a treatment"
  out=$(run_tool add claudeAgent --treat takes-every-job --stop soon --words x 2>&1); rc=$?
  expect_code 2 "$rc" "a stop that is neither a count nor a time is a usage error"

  # A reading that says nothing about reset credits cannot be counted against.
  jq 'del(.usageLimits.resetCredits)' "$T3/caches/claudeAgent.json" > "$T3/caches/claudeAgent.json.tmp" &&
    mv "$T3/caches/claudeAgent.json.tmp" "$T3/caches/claudeAgent.json"
  out=$(run_tool add claudeAgent --treat takes-every-job --words x 2>&1); rc=$?
  expect_code 1 "$rc" "with no banked count to count against, add is refused"
  assert_contains "$out" "says nothing about its banked resets" "and says so"
  assert_absent "$HOME_DIR/config/reset-carve-outs" "no refusal writes the file"
  pass "add refuses an instance, a count or a stop point it cannot honour"
}

test_an_entry_ends_by_itself() {
  local out
  new_case ends
  instance claudeAgent
  instance claudeSecond
  reading claudeAgent 2
  reading claudeSecond 1
  run_tool add claudeAgent --treat takes-every-job --words "use one of the two" >/dev/null 2>&1
  run_tool add claudeSecond --treat first-in-line-must-fit --stop at:2026-12-10T00:00:00+00:00 --words "until Thursday" >/dev/null 2>&1
  assert_equals '[true,true]' "$(carves '[.[].can_apply]')" "both can apply a reset at first"

  # The captain, or the watch, applied one of claudeAgent's two resets.
  reading claudeAgent 1
  out=$(run_tool list)
  assert_contains "$out" "claudeAgent state=ended treat=takes-every-job use=1/2 applied=1 banked=1 can-apply=no stop=banked:1" "its stop point ends it"
  assert_contains "$out" "why=T3 shows 1 banked reset, its stop point" "and says why"
  assert_equals '["claudeSecond"]' "$(carves)" "the readers no longer see it, with no one touching the file"
  assert_contains "$(run_tool digest)" "Ended, to remove: claudeAgent: T3 shows 1 banked reset, its stop point" "the digest names it to remove"

  # A time stop holds whatever the banked count does, until the time comes.
  reading claudeSecond 0
  out=$(run_tool list)
  assert_contains "$out" "claudeSecond state=standing treat=first-in-line-must-fit use=1/1 applied=1 banked=0 can-apply=no" \
    "an entry with a time stop stands with no reset left, though it can apply none"
  out=$(AT=$(epoch 2026-12-10T00:00:00Z) run_tool list)
  assert_contains "$out" "claudeSecond state=ended" "at its stop time it has ended"
  assert_contains "$out" "why=its stop time 2026-12-10T00:00:00+00:00 has passed" "read at its own offset"
  out=$(TZ=Australia/Melbourne AT=$(( $(epoch 2026-12-10T00:00:00Z) - 60 )) run_tool list)
  assert_contains "$out" "claudeSecond state=standing" "a minute before, it stands on a host eleven hours ahead of UTC too"

  # No reading: a banked stop cannot be checked, so the entry stands unread.
  rm "$T3/caches/claudeAgent.json"
  out=$(run_tool list)
  assert_contains "$out" "claudeAgent state=unread treat=takes-every-job use=1/2 applied=- banked=- can-apply=no" "no reading is unread"
  assert_equals '[{"instance":"claudeAgent","banked":null,"can_apply":false}]' "$(carves '[.[] | select(.instance == "claudeAgent") | {instance, banked, can_apply}]')" \
    "with no reading it still stands for a pick that falls back to unmeasured accounts, but can apply nothing"
  pass "an entry ends by itself at its stop point, a banked count or a time, and at nothing else"
}

test_fable_resets_never_count() {
  local out
  new_case fable
  instance claudeAgent
  reading claudeAgent 0
  out=$(run_tool add claudeAgent --treat takes-every-job --words x 2>&1)
  assert_contains "$out" "claudeAgent holds 0 banked resets, fewer than --use 1" "a Fable reset is not a reset of the week"
  jq '.usageLimits.resetCredits.options += [{creditId: "full-1", kind: "full", availableCount: 1, expiresAt: "2026-12-20T00:00:00Z"}]' \
    "$T3/caches/claudeAgent.json" > "$T3/caches/claudeAgent.json.tmp" && mv "$T3/caches/claudeAgent.json.tmp" "$T3/caches/claudeAgent.json"
  out=$(run_tool add claudeAgent --treat takes-every-job --words x 2>&1)
  assert_contains "$out" "use 1 of 1 banked resets" "a full reset refills the week, so it counts"
  pass "only resets that refill the week are counted: weekly and full, never Fable"
}

test_allows_says_whether_a_reset_may_be_applied() {
  local out rc
  new_case allows
  instance claudeAgent
  instance claudeSecond
  reading claudeAgent 2
  reading claudeSecond 1
  out=$(run_tool allows claudeAgent); rc=$?
  expect_code 1 "$rc" "with no entry nothing may be applied"
  assert_contains "$out" "no: claudeAgent has no reset carve-out, so no reset is to be applied on it" "and says so"

  run_tool add claudeAgent --treat takes-every-job --stop at:2026-12-12T00:00:00Z --words "use one" >/dev/null 2>&1
  out=$(run_tool allows claudeagent); rc=$?
  expect_code 0 "$rc" "a standing entry with a reset to use allows one: $out"
  assert_contains "$out" "yes: claudeAgent takes-every-job, use 1 of 2 resets (0 used, 2 banked now), stop at:2026-12-12T00:00:00Z; his words" "and names the entry"
  reading claudeAgent 1
  out=$(run_tool allows claudeAgent); rc=$?
  expect_code 1 "$rc" "once the resets it allows are used, no more may be applied"
  assert_contains "$out" "no: claudeAgent has used the 1 reset its carve-out allows" "and says so"

  run_tool add claudeSecond --treat first-in-line-must-fit --stop at:2026-12-12T00:00:00Z --words "maybe" >/dev/null 2>&1
  reading claudeSecond 0
  out=$(run_tool allows claudeSecond); rc=$?
  expect_code 1 "$rc" "with no banked reset there is nothing to apply"
  out=$(AT=$(epoch 2026-12-12T00:00:00Z) run_tool allows claudeSecond); rc=$?
  expect_code 1 "$rc" "an ended entry allows nothing"
  assert_contains "$out" "no: claudeSecond's carve-out has ended" "and says so"
  pass "allows answers yes only while a standing entry has a banked reset left to use"
}

test_list_and_digest_read_only_saved_readings() {
  local out rc
  new_case saved-only
  instance claudeAgent
  reading claudeAgent 1
  run_tool add claudeAgent --treat takes-every-job --words "use it" >/dev/null 2>&1
  # FirstMate is signed in to T3, so anything asking T3 to read again would
  # run node, which records its call here.
  mkdir -p "$CASE/fakebin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/node-calls"\nexit 1\n' "$CASE" > "$CASE/fakebin/node"
  chmod +x "$CASE/fakebin/node"
  out=$(TOOL_PATH="$CASE/fakebin:$PATH" run_tool digest); rc=$?
  expect_code 0 "$rc" "digest succeeds"
  assert_contains "$out" "claudeAgent takes every job, fit or not" "digest reads the saved reading"
  TOOL_PATH="$CASE/fakebin:$PATH" run_tool list >/dev/null
  TOOL_PATH="$CASE/fakebin:$PATH" run_tool allows claudeAgent >/dev/null
  assert_absent "$CASE/node-calls" "nothing asks T3 to read again"
  pass "list, digest and allows answer from T3's saved readings alone, never waiting on T3"
}

test_no_entries_print_nothing_without_jq() {
  local out rc tool
  new_case no-jq
  mkdir -p "$CASE/bin"
  for tool in bash dirname; do ln -s "$(command -v "$tool")" "$CASE/bin/$tool"; done
  out=$(env -i HOME="$CASE/user-home" PATH="$CASE/bin" FM_HOME="$HOME_DIR" "$TOOL" digest 2>&1); rc=$?
  expect_code 0 "$rc" "digest with no entries succeeds without jq"
  assert_equals "" "$out" "and prints nothing, not an error"
  out=$(env -i HOME="$CASE/user-home" PATH="$CASE/bin" FM_HOME="$HOME_DIR" "$TOOL" list 2>&1); rc=$?
  expect_code 0 "$rc" "list with no entries succeeds without jq"
  assert_equals "" "$out" "and prints nothing"
  printf 'claudeAgent use=1/1 treat=takes-every-job stop=banked:0 said=%s words=x\n' "$SAID" > "$HOME_DIR/config/reset-carve-outs"
  out=$(env -i HOME="$CASE/user-home" PATH="$CASE/bin" FM_HOME="$HOME_DIR" "$TOOL" digest 2>&1); rc=$?
  expect_code 2 "$rc" "with an entry recorded, digest needs jq"
  assert_contains "$out" "jq is required" "and says so"
  pass "with no entry recorded, list and digest print nothing even where jq is missing"
}

test_a_malformed_file_is_refused() {
  local out rc file
  new_case malformed
  file="$HOME_DIR/config/reset-carve-outs"
  printf 'claudeAgent use=2/1 treat=takes-every-job stop=banked:0 said=%s words=x\n' "$SAID" > "$file"
  out=$(run_tool list 2>&1); rc=$?
  expect_code 2 "$rc" "more resets to use than held is an error"
  assert_contains "$out" "line 1: use= must be <n>/<held> with n no more than held" "the line and problem are named"
  printf 'claudeAgent use=1/1 treat=sometimes stop=banked:0 said=%s words=x\n' "$SAID" > "$file"
  out=$(run_tool list 2>&1); rc=$?
  assert_contains "$out" "treat= must be takes-every-job or first-in-line-must-fit" "an unknown treatment is named"
  printf 'claudeAgent use=1/1 treat=takes-every-job stop=friday said=%s words=x\n' "$SAID" > "$file"
  out=$(run_tool list 2>&1); rc=$?
  assert_contains "$out" "stop= must be banked:<n> or at:<iso time>" "a bad stop point is named"
  printf 'claudeAgent use=1/1 treat=takes-every-job said=%s words=x\n' "$SAID" > "$file"
  out=$(run_tool list 2>&1); rc=$?
  assert_contains "$out" "expected stop= next" "a missing field is named"
  printf 'claudeAgent use=1/1 treat=takes-every-job stop=banked:0 said=%s\n' "$SAID" > "$file"
  out=$(run_tool list 2>&1); rc=$?
  assert_contains "$out" "no words=" "the missing words are named"
  printf 'claudeAgent use=1/1 treat=takes-every-job stop=banked:0 said=%s words=x\nclaudeAgent use=1/1 treat=takes-every-job stop=banked:0 said=%s words=y\n' "$SAID" "$SAID" > "$file"
  out=$(run_tool list 2>&1); rc=$?
  expect_code 2 "$rc" "two entries for one account is an error"
  assert_contains "$out" "line 2: claudeAgent has two entries" "and names the second"
  out=$(carves 2>&1)
  assert_contains "$out" "warning: reset carve-outs ignored, ranking on real figures" "the readers warn and rank on real figures"
  pass "a malformed carve-out file is refused with its line and problem"
}

test_the_score_counts_an_extra_week_while_an_entry_stands() {
  local out
  # One weekly window: 30% left with 2 days (28.57% of the week) to go,
  # weight 1 + 5/6. Plain 30 / 28.57 x 1.8333 = 1.925; carved out, 130%.
  out=$(bash -c '. "$1/bin/fm-quota-axi-lib.sh"; jq -nc "$FM_QUOTA_WEEKLY_JQ"'"'"'
    {provider: "claude", accountKey: "claudeagent",
     windows: [{id: "five_hour", kind: "session", percentRemaining: 1},
               {id: "seven_day", kind: "weekly", percentRemaining: 30, resetsAt: "2026-12-09T01:59:59.771+00:00",
                pace: {timeRemainingPercent: (200 / 7), cycleSeconds: 604800}}]} as $row |
    {boundedBy: ["five_hour", "seven_day"]} as $e |
    [{instance: "claudeAgent", ids: ["claudeAgent"]}, {instance: "codex", ids: ["codex"]}] as $carves |
    [quota_weekly($row; $e),
     quota_weekly($row; $e; quota_carve_out($carves; $row; ["claudeAgent"])),
     quota_carve_out($carves; $row; ["claudeSecond"]),
     (quota_carve_out($carves; $row | .provider = "codex"; ["codex"]) | .instance),
     quota_carve_out($carves; null; ["claudeAgent"]),
     (quota_account_carve_out($carves; ["claudeAgent"]) | .instance)]'"'"'' _ "$ROOT")
  assert_equals '[{"value":1.925,"windows":["seven_day"],"why":null,"inflated":false},{"value":8.3417,"windows":["seven_day"],"why":null,"inflated":true},null,"codex",null,"claudeAgent"]' \
    "$out" "a standing entry adds 100 to the week for the account it names, of any provider; another account gets none"
  pass "quota_weekly counts an extra week for exactly the carved-out account"
}

test_a_login_folder_with_quotes_keeps_its_entry() {
  local folder out rc
  new_case odd-folder
  folder="$CASE/a \"quoted\" \\ folder"
  instance claudeOdd "$folder"
  reading claudeOdd 1
  printf 'claudeOdd use=1/1 treat=takes-every-job stop=banked:0 said=%s words=a folder with quotes\n' "$SAID" \
    > "$HOME_DIR/config/reset-carve-outs"
  out=$(carves '.[0].ids' 2>&1); rc=$?
  expect_code 0 "$rc" "a login folder with a double quote and a backslash reads: $out"
  assert_equals "$(jq -cn --arg root "root:$folder" '["claudeOdd", $root]')" "$out" \
    "the entry keeps its instance id and its login folder exactly as T3's settings name it"
  pass "an entry on a login folder whose path holds a double quote or a backslash still stands"
}

test_add_list_digest_change_and_end
test_add_refuses_what_it_cannot_count
test_an_entry_ends_by_itself
test_fable_resets_never_count
test_allows_says_whether_a_reset_may_be_applied
test_list_and_digest_read_only_saved_readings
test_no_entries_print_nothing_without_jq
test_a_malformed_file_is_refused
test_the_score_counts_an_extra_week_while_an_entry_stands
test_a_login_folder_with_quotes_keeps_its_entry

echo "# all fm-reset-carve-out tests passed"
