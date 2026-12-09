#!/usr/bin/env bash
# Behavior tests for bin/fm-claude-account-quota.sh: each account declared in
# config/claude-accounts is measured from T3's reading of its own login folder
# and its quota facts and uncertainty are printed, never a choice.
#
# Every account folder is a fake T3 instance with a fresh reading, so
# bin/fm-quota.sh answers it; the fake quota-axi answers from
# <root>/quota.json and logs the root and arguments of every read
# (tests/fixtures.sh owns both fakes).
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-claude-account-quota)
TOOL="$ROOT/bin/fm-claude-account-quota.sh"

# new_case <name> -> sets CASE HOME_DIR FAKEBIN
new_case() {
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  FAKEBIN="$CASE/fakebin"
  mkdir -p "$HOME_DIR/config" "$FAKEBIN" "$CASE/user-home"
  fm_test_fake_quota_axi_by_instance "$FAKEBIN/quota-axi" "$CASE/t3-map" "$CASE/reads"
}

# t3_login <dir>: the fake user's ~/.t3 gets an instance named after the login
# folder <dir> that reads it (~/.claude is the ordinary login).
t3_login() {
  if [ "$1" = "$CASE/user-home/.claude" ]; then
    fm_test_t3_reading "$CASE/user-home/.t3" ordinary claudeAgent "" "$CASE/t3-map" "$1"
  else
    fm_test_t3_reading "$CASE/user-home/.t3" "$(basename "$1")" claudeAgent "$1" "$CASE/t3-map" "$1"
  fi
}

# WITH_WEEKS: each scope's selection spendPriority is the weekly score the
# test states; publish it as a weekly window that gives that score under
# quota_weekly (a whole week left, weight 1, and the score's share of it
# remaining), beside an untouched 5-hour window bounding
# every scope, and set quota-axi's own spendPriority to the perfect 1 that
# untouched window would earn, so a row shows the week's score alone.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
WITH_WEEKS='
  def with_weeks:
    .providers[] |= (
      .windows = ([{id: "five_hour", kind: "session", percentRemaining: 100}] +
        [.quotaSemantics.effectiveAvailability[] | {id: "week:\(.scope)", kind: "weekly", percentRemaining: (.selection.spendPriority * 100),
          pace: {status: "behind", timeRemainingPercent: 100, cycleSeconds: 604800}}])
      | .quotaSemantics.effectiveAvailability |= map(. + {boundedBy: ["five_hour", "week:\(.scope)"], selection: {status: "known", spendPriority: 1}}));
'

# account <dir> <all_models-percent> <all_models-weekly-score> [runway] [model-scope-weekly-score] [usableRunwaySeconds]
# A Claude root whose T3 reading reports these numbers.
account() {
  local dir=$1 pct=$2 sp=$3 runway=${4:-through_reset} model_sp=${5:-} seconds=${6:-}
  mkdir -p "$dir"
  jq -n --argjson pct "$pct" --argjson sp "$sp" --arg runway "$runway" --arg model_sp "$model_sp" --arg seconds "$seconds" "$WITH_WEEKS"'{
    schemaVersion: 5,
    providers: [{
      provider: "claude",
      quotaSemantics: {
        status: "known",
        effectiveAvailability: ([
          {scope: "all_models", status: "known", effectivePercentRemaining: $pct,
           runway: ({status: $runway} + (if $seconds == "" then {} else {usableRunwaySeconds: ($seconds | tonumber), projectionConfidence: "established"} end)),
           selection: {spendPriority: $sp}}
        ] + (if $model_sp == "" then [] else [
          {scope: "model:opus", status: "known", effectivePercentRemaining: 50,
           runway: {status: "through_reset"}, selection: {spendPriority: ($model_sp | tonumber)}}
        ] end))
      }
    }]
  } | with_weeks' > "$dir/quota.json"
  t3_login "$dir"
}

# rate_limited_account <dir>: a root whose read the vendor rate-limits, which
# quota-axi reports with exit 1 and a snapshot naming that state.
rate_limited_account() {
  mkdir -p "$1"
  jq -n '{
    schemaVersion: 5,
    providers: [{
      provider: "claude",
      state: {status: "rate_limited", error: "Claude quota endpoint rate limited"},
      quotaSemantics: {status: "unknown", effectiveAvailability: []}
    }]
  }' > "$1/quota.json"
  : > "$1/exit-1"
  t3_login "$1"
}

# RUN_ENV holds extra space-separated NAME=value pairs for the tool's environment.
run_tool() {
  # shellcheck disable=SC2086  # RUN_ENV is split into separate assignments.
  env -i HOME="$CASE/user-home" PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" \
    QUOTA_AXI_SNAPSHOT="$CASE/shared-fixture.json" ${RUN_ENV:-} "$TOOL" "$@" 2>&1
}

assert_no_choice() {
  assert_not_contains "$1" "--account" "the tool must not print a chosen account"
  assert_not_contains "$1" "status: " "the tool must not print a verdict status"
  assert_not_contains "$1" "eligible" "the tool must not judge eligibility"
}

test_two_accounts_print_their_own_rows() {
  local out rc
  new_case two
  account "$CASE/a" 70 0.2
  account "$CASE/b" 60 0.5
  printf '%s\n%s\n' "$CASE/a" "$CASE/b" > "$HOME_DIR/config/claude-accounts"
  out=$(run_tool); rc=$?
  expect_code 0 "$rc" "measuring two declared accounts should succeed: $out"
  assert_contains "$out" "row: $CASE/a  root=$CASE/a  scope=all_models  status=known  remaining=70%  weeklyScore=0.2  runway=through_reset" "account a's own row should be shown"
  assert_contains "$out" "row: $CASE/b  root=$CASE/b  scope=all_models  status=known  remaining=60%  weeklyScore=0.5  runway=through_reset" "account b's own row should be shown"
  assert_no_choice "$out"
  assert_grep "$CASE/a|--provider claude --full --json" "$CASE/reads" "account a should be read in isolation from its own login's T3 reading"
  assert_grep "$CASE/b|--provider claude --full --json" "$CASE/reads" "account b should be read in isolation from its own login's T3 reading"
  pass "each declared account prints its own quota row, read from its own login's T3 reading"
}

test_a_last_known_reading_says_so() {
  local out f
  new_case last-known
  account "$CASE/a" 70 0.2
  account "$CASE/b" 60 0.5
  printf '%s\n%s\n' "$CASE/a" "$CASE/b" > "$HOME_DIR/config/claude-accounts"
  # T3 last read account b an hour ago and cannot read it again.
  f="$CASE/user-home/.t3/caches/b.json"
  jq --arg at "$(jq -nr 'now - 3600 | floor | todate')" '.usageLimits.checkedAt = $at' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  out=$(run_tool)
  assert_contains "$out" "row: $CASE/a  root=$CASE/a  scope=all_models  status=known  remaining=70%  weeklyScore=0.2  runway=through_reset" "a measured row carries no flag"
  assert_contains "$out" "row: $CASE/b  root=$CASE/b  scope=all_models  status=known  remaining=60%  weeklyScore=0.5  trust=last-known age=36" "a last-known row keeps its figures and says how old they are"
  pass "a row on figures T3 could not read again is printed with its trust and age"
}

test_the_model_scope_is_printed() {
  local out
  new_case model
  account "$CASE/a" 70 0.2 through_reset 0.9
  printf '%s\n' "$CASE/a" > "$HOME_DIR/config/claude-accounts"
  out=$(run_tool --model opus)
  assert_contains "$out" "row: $CASE/a  root=$CASE/a  scope=all_models  status=known  remaining=70%  weeklyScore=0.2" "the all_models scope applies to the model"
  assert_contains "$out" "row: $CASE/a  root=$CASE/a  scope=model:opus  status=known  remaining=50%  weeklyScore=0.9" "the model scope should be printed"
  out=$(run_tool)
  assert_not_contains "$out" "scope=model:opus" "a model scope does not apply without --model"
  assert_no_choice "$out"
  pass "a model-specific scope is printed only for that model"
}

test_exhausted_and_unreadable_accounts_print_facts() {
  local out
  new_case gates
  account "$CASE/spent" 0 0.9
  account "$CASE/dry" 40 0.8 exhausted_now
  mkdir -p "$CASE/unread"
  printf '%s\n' "$CASE/spent" "$CASE/dry" "$CASE/unread" > "$HOME_DIR/config/claude-accounts"
  out=$(run_tool)
  assert_contains "$out" "row: $CASE/spent  root=$CASE/spent  scope=all_models  status=known  remaining=0%  weeklyScore=0.9  runway=through_reset" "a 0% account prints its facts"
  assert_contains "$out" "row: $CASE/dry  root=$CASE/dry  scope=all_models  status=known  remaining=40%  weeklyScore=0.8  runway=exhausted_now" "an exhausted account prints its runway"
  assert_contains "$out" "row: $CASE/unread  root=$CASE/unread  uncertainty: no T3 instance answers claude login $CASE/unread; reported unknown" "a login T3 does not read is disclosed uncertainty"
  assert_no_choice "$out"
  pass "exhausted, 0%, and unreadable accounts print facts and uncertainty without a verdict"
}

test_the_read_timeout_is_honored() {
  local out
  new_case timeout
  account "$CASE/slow" 70 0.2
  printf '3\n' > "$CASE/slow/sleep"
  printf '%s\n' "$CASE/slow" > "$HOME_DIR/config/claude-accounts"
  out=$(RUN_ENV="FM_ACCOUNT_QUOTA_SECONDS=1" run_tool)
  assert_contains "$out" "row: $CASE/slow  root=$CASE/slow  uncertainty: quota-axi could not read this account" \
    "a read slower than FM_ACCOUNT_QUOTA_SECONDS should be cut off as unreadable"
  out=$(RUN_ENV="FM_ACCOUNT_QUOTA_SECONDS=10" run_tool)
  assert_contains "$out" "row: $CASE/slow  root=$CASE/slow  scope=all_models  status=known  remaining=70%" \
    "a read inside FM_ACCOUNT_QUOTA_SECONDS should be measured"
  pass "FM_ACCOUNT_QUOTA_SECONDS bounds each account read"
}

test_projected_runway_prints_its_seconds() {
  local out
  new_case runway
  account "$CASE/long" 80 0.4 projected_exhaustion "" 241920
  account "$CASE/short" 30 0.9 projected_exhaustion "" 2700
  account "$CASE/unknown" 50 0.5 projected_exhaustion
  printf '%s\n' "$CASE/long" "$CASE/short" "$CASE/unknown" > "$HOME_DIR/config/claude-accounts"
  out=$(run_tool)
  assert_contains "$out" "row: $CASE/long  root=$CASE/long  scope=all_models  status=known  remaining=80%  weeklyScore=0.4  runway=projected_exhaustion  usableRunwaySeconds=241920  confidence=established" \
    "a projected exhaustion should carry its runway seconds"
  assert_contains "$out" "row: $CASE/short  root=$CASE/short  scope=all_models  status=known  remaining=30%  weeklyScore=0.9  runway=projected_exhaustion  usableRunwaySeconds=2700  confidence=established" \
    "each account should carry its own runway seconds"
  assert_contains "$out" "row: $CASE/unknown  root=$CASE/unknown  scope=all_models  status=known  remaining=50%  weeklyScore=0.5  runway=projected_exhaustion  usableRunwaySeconds=-" \
    "a projection without seconds should show that it is missing"
  assert_not_contains "$out" "runway=through_reset  usableRunwaySeconds" "through_reset carries no runway seconds"
  assert_no_choice "$out"
  pass "a projected exhaustion prints each account's own runway seconds and confidence without a verdict"
}

test_a_rate_limited_account_names_the_vendor_reason() {
  local out
  new_case rate-limited
  rate_limited_account "$CASE/limited"
  printf '%s\n' "$CASE/limited" > "$HOME_DIR/config/claude-accounts"
  out=$(run_tool)
  assert_contains "$out" "row: $CASE/limited  root=$CASE/limited  uncertainty: quota unknown (rate_limited: Claude quota endpoint rate limited)" \
    "a rate-limited read should keep quota-axi's own reason, not report an unreadable account"
  assert_not_contains "$out" "could not read" "a rate-limited snapshot is not an unreadable root"
  assert_no_choice "$out"
  pass "a rate-limited account names the vendor's reason"
}

test_ordinary_is_measured_from_the_default_root() {
  local out
  new_case ordinary
  account "$CASE/user-home/.claude" 50 0.3
  printf 'ordinary\n' > "$HOME_DIR/config/claude-accounts"
  out=$(run_tool)
  assert_contains "$out" "row: ordinary  root=$CASE/user-home/.claude  scope=all_models  status=known  remaining=50%  weeklyScore=0.3" "the ordinary account should be measurable"
  assert_no_choice "$out"
  assert_grep "unset|--provider claude --full --json" "$CASE/reads" "ordinary should be read from the T3 instance with no homePath"
  pass "ordinary is measured from the default ~/.claude root"
}

test_a_planned_reset_reads_inflated() {
  local out reset
  new_case planned
  account "$CASE/a" 70 0.2
  account "$CASE/b" 60 0.5
  # Give each account a real weekly window with a reset time, the week a
  # planned-reset mark is set against.
  reset=2026-12-09T02:00:00Z
  for d in "$CASE/a" "$CASE/b"; do
    jq --arg r "$reset" '.providers[0] |= (.windows |= map(if .id == "week:all_models" then .id = "seven_day" | .resetsAt = $r else . end)
      | .quotaSemantics.effectiveAvailability |= map(if .scope == "all_models" then .boundedBy = ["five_hour", "seven_day"] else . end))' \
      "$d/quota.json" > "$d/quota.json.tmp" && mv "$d/quota.json.tmp" "$d/quota.json"
  done
  printf '%s\n%s\n' "$CASE/a" "$CASE/b" > "$HOME_DIR/config/claude-accounts"
  printf 'a reset=2026-12-09T01:59:59.771Z expires=2099-01-01T00:00:00Z credits=- set=2026-12-07T04:00:00Z words=use a before its reset\n' > "$HOME_DIR/config/claude-planned-resets"
  # Marks are read on 8 Dec, inside the week they were set for.
  RUN_ENV="FM_PLANNED_RESET_NOW=$(jq -nr '"2026-12-08T00:00:00Z" | fromdateiso8601')"
  out=$(run_tool)
  assert_contains "$out" "row: $CASE/a  root=$CASE/a  scope=all_models  status=known  remaining=70%  weeklyScore=1.2  inflated=planned-reset  runway=through_reset" \
    "the marked account's score counts an extra week and says so, its remaining figure real"
  assert_contains "$out" "row: $CASE/b  root=$CASE/b  scope=all_models  status=known  remaining=60%  weeklyScore=0.5  runway=through_reset" "an unmarked account is unchanged"
  # The account's reset is now over an hour from the one the mark was set
  # against (the banked reset was applied and a fresh week started): the mark
  # matches nothing.
  printf 'a reset=2026-12-09T03:00:01Z expires=2099-01-01T00:00:00Z credits=- set=2026-12-07T04:00:00Z words=use a before its reset\n' > "$HOME_DIR/config/claude-planned-resets"
  out=$(run_tool)
  RUN_ENV=
  assert_contains "$out" "row: $CASE/a  root=$CASE/a  scope=all_models  status=known  remaining=70%  weeklyScore=0.2  runway=through_reset" "a mark whose reset moved over an hour inflates nothing"
  pass "a planned-reset account reads inflated, named as such, until its weekly reset moves"
}

test_another_t3_environment_names_why() {
  local out
  new_case other-env
  account "$CASE/a" 70 0.2
  printf '%s\n' "$CASE/a" > "$HOME_DIR/config/claude-accounts"
  # FirstMate is signed in to env-1, but the only T3 data folder is env-other's.
  printf '{"environment_id":"env-1"}\n' > "$HOME_DIR/config/t3code-token"
  printf 'env-other\n' > "$CASE/user-home/.t3/userdata/environment-id"
  out=$(run_tool)
  assert_contains "$out" "row: $CASE/a  root=$CASE/a  uncertainty: T3 data at $CASE/user-home/.t3 belongs to env-other T3 environment, not the signed-in server env-1, so no reading is used; reported unknown" \
    "an account whose T3 data is another server's is unmeasured with that reason"
  pass "an account read from another T3 server's data names why it is unmeasured"
}

test_absent_or_malformed_lists_refuse() {
  local out rc
  new_case refuse
  out=$(run_tool); rc=$?
  expect_code 2 "$rc" "an absent list must refuse"
  assert_contains "$out" "declares no config/claude-accounts" "the refusal should name the missing list"
  printf 'relative\n' > "$HOME_DIR/config/claude-accounts"
  out=$(run_tool); rc=$?
  expect_code 2 "$rc" "a malformed list must refuse"
  assert_contains "$out" "config/claude-accounts must hold one account per line" "the refusal should name the format"
  assert_absent "$CASE/reads" "a refused list must not read any quota"
  pass "an absent or malformed list refuses before any quota read"
}

test_two_accounts_print_their_own_rows
test_a_last_known_reading_says_so
test_the_model_scope_is_printed
test_exhausted_and_unreadable_accounts_print_facts
test_the_read_timeout_is_honored
test_projected_runway_prints_its_seconds
test_a_rate_limited_account_names_the_vendor_reason
test_ordinary_is_measured_from_the_default_root
test_another_t3_environment_names_why
test_absent_or_malformed_lists_refuse
test_a_planned_reset_reads_inflated

echo "# all fm-claude-account-quota tests passed"
