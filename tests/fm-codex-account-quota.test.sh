#!/usr/bin/env bash
# Behavior tests for bin/fm-codex-account-quota.sh: each account declared in
# config/codex-accounts is measured from T3's reading of its own login folder
# and its quota facts and uncertainty are printed, never a choice.
#
# Every account folder is a fake T3 instance with a fresh reading; the fake
# quota-axi answers from <root>/quota.json and logs the root and arguments of
# every read (tests/fixtures.sh owns both fakes).
# tests/fm-claude-account-quota.test.sh covers the shared row format in depth.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-codex-account-quota)
TOOL="$ROOT/bin/fm-codex-account-quota.sh"

# new_case <name> -> sets CASE HOME_DIR FAKEBIN
new_case() {
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  FAKEBIN="$CASE/fakebin"
  mkdir -p "$HOME_DIR/config" "$FAKEBIN" "$CASE/user-home"
  fm_test_fake_quota_axi_by_instance "$FAKEBIN/quota-axi" "$CASE/t3-map" "$CASE/reads"
}

# t3_login <dir>: the fake user's ~/.t3 gets a Codex instance named after the
# login folder <dir> that reads it (~/.codex is the ordinary login).
t3_login() {
  if [ "$1" = "$CASE/user-home/.codex" ]; then
    fm_test_t3_reading "$CASE/user-home/.t3" ordinary codex "" "$CASE/t3-map" "$1"
  else
    fm_test_t3_reading "$CASE/user-home/.t3" "$(basename "$1")" codex "$1" "$CASE/t3-map" "$1"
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

# account <dir> <all_models-percent> <all_models-weekly-score> [runway] [usableRunwaySeconds]
# A Codex home whose T3 reading reports these numbers.
account() {
  local dir=$1 pct=$2 sp=$3 runway=${4:-through_reset} seconds=${5:-}
  mkdir -p "$dir"
  jq -n --argjson pct "$pct" --argjson sp "$sp" --arg runway "$runway" --arg seconds "$seconds" "$WITH_WEEKS"'{
    schemaVersion: 5,
    providers: [{
      provider: "codex",
      quotaSemantics: {
        status: "known",
        effectiveAvailability: [
          {scope: "all_models", status: "known", effectivePercentRemaining: $pct,
           runway: ({status: $runway} + (if $seconds == "" then {} else {usableRunwaySeconds: ($seconds | tonumber), projectionConfidence: "established"} end)),
           selection: {spendPriority: $sp}},
          {scope: "model:gpt-5.5", status: "known", effectivePercentRemaining: 40,
           runway: {status: "through_reset"}, selection: {spendPriority: 0.7}}
        ]
      }
    }]
  } | with_weeks' > "$dir/quota.json"
  t3_login "$dir"
}

run_tool() {
  env -i HOME="$CASE/user-home" PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" \
    QUOTA_AXI_SNAPSHOT="$CASE/shared-fixture.json" CODEX_HOME="$CASE/ambient" "$TOOL" "$@" 2>&1
}

assert_no_choice() {
  assert_not_contains "$1" "--account" "the tool must not print a chosen account"
  assert_not_contains "$1" "eligible" "the tool must not judge eligibility"
}

test_each_codex_home_prints_its_own_rows() {
  local out rc
  new_case two
  account "$CASE/work" 70 0.2
  account "$CASE/personal" 30 0.9 projected_exhaustion 2700
  printf '%s\n%s\n' "$CASE/work" "$CASE/personal" > "$HOME_DIR/config/codex-accounts"
  out=$(run_tool); rc=$?
  expect_code 0 "$rc" "measuring two declared Codex accounts should succeed: $out"
  assert_contains "$out" "codex-account-quota:" "the block should name Codex"
  assert_contains "$out" "row: $CASE/work  root=$CASE/work  scope=all_models  status=known  remaining=70%  weeklyScore=0.2  runway=through_reset" \
    "the first account's own row should be shown"
  assert_contains "$out" "row: $CASE/personal  root=$CASE/personal  scope=all_models  status=known  remaining=30%  weeklyScore=0.9  runway=projected_exhaustion  usableRunwaySeconds=2700  confidence=established" \
    "the second account's own row and runway seconds should be shown"
  assert_not_contains "$out" "scope=model:gpt-5.5" "a model scope does not apply without --model"
  assert_no_choice "$out"
  assert_grep "$CASE/work|--provider codex --full --json" "$CASE/reads" \
    "the first account should be read in isolation from its own login's T3 reading"
  assert_grep "$CASE/personal|--provider codex --full --json" "$CASE/reads" \
    "the second account should be read in isolation from its own login's T3 reading"
  out=$(run_tool --model gpt-5.5)
  assert_contains "$out" "row: $CASE/work  root=$CASE/work  scope=model:gpt-5.5  status=known  remaining=40%  weeklyScore=0.7" \
    "the model scope should be printed for that model"
  pass "each declared Codex home prints its own quota rows, read from its own login's T3 reading"
}

test_ordinary_unreadable_and_rate_limited_codex_accounts() {
  local out
  new_case mixed
  account "$CASE/user-home/.codex" 50 0.3
  mkdir -p "$CASE/unread" "$CASE/limited"
  jq -n '{schemaVersion: 5, providers: [{provider: "codex",
    state: {status: "rate_limited", error: "Codex usage endpoint rate limited"},
    quotaSemantics: {status: "unknown", effectiveAvailability: []}}]}' > "$CASE/limited/quota.json"
  : > "$CASE/limited/exit-1"
  t3_login "$CASE/limited"
  printf '%s\n' ordinary "$CASE/unread" "$CASE/limited" > "$HOME_DIR/config/codex-accounts"
  out=$(run_tool)
  assert_contains "$out" "row: ordinary  root=$CASE/user-home/.codex  scope=all_models  status=known  remaining=50%  weeklyScore=0.3" \
    "ordinary should be measured from ~/.codex"
  assert_contains "$out" "row: $CASE/unread  root=$CASE/unread  uncertainty: no T3 instance answers codex login $CASE/unread; reported unknown" \
    "a login T3 does not read is disclosed uncertainty"
  assert_contains "$out" "row: $CASE/limited  root=$CASE/limited  uncertainty: quota unknown (rate_limited: Codex usage endpoint rate limited)" \
    "a rate-limited read keeps quota-axi's own reason"
  assert_no_choice "$out"
  pass "ordinary, unreadable, and rate-limited Codex accounts print facts and uncertainty"
}

test_a_carve_out_inflates_only_its_own_codex_account() {
  local out
  new_case carved
  account "$CASE/user-home/.codex" 50 0.3
  account "$CASE/work" 70 0.2
  printf '%s\n' ordinary "$CASE/work" > "$HOME_DIR/config/codex-accounts"
  # The standing Claude instance reads the ordinary Claude login, the one
  # whose login folder normalizes to the same empty root as ~/.codex.
  fm_test_t3_reading "$CASE/user-home/.t3" claudeDefault claudeAgent "" "$CASE/t3-map" "$CASE/claude-default"
  printf '%s\n%s\n' \
    'claudeDefault use=0/0 treat=takes-every-job stop=at:2026-12-09T00:00:00Z said=2026-12-07T04:00:00Z words=use the Claude login first' \
    'work use=0/0 treat=first-in-line-must-fit stop=at:2026-12-09T00:00:00Z said=2026-12-07T04:00:00Z words=use work before its reset' \
    > "$HOME_DIR/config/reset-carve-outs"
  out=$(env -i HOME="$CASE/user-home" PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" \
    QUOTA_AXI_SNAPSHOT="$CASE/shared-fixture.json" CODEX_HOME="$CASE/ambient" \
    FM_CARVE_OUT_NOW="$(jq -nr '"2026-12-08T00:00:00Z" | fromdateiso8601')" "$TOOL" 2>&1)
  assert_contains "$out" "row: $CASE/work  root=$CASE/work  scope=all_models  status=known  remaining=70%  weeklyScore=1.2  inflated=carve-out  runway=through_reset" \
    "the carved-out Codex account's score counts an extra week and says so"
  assert_contains "$out" "row: ordinary  root=$CASE/user-home/.codex  scope=all_models  status=known  remaining=50%  weeklyScore=0.3  runway=through_reset" \
    "a carve-out on the ordinary Claude login leaves the ordinary Codex account unchanged"
  pass "a reset carve-out inflates its own Codex account and never another provider's"
}

test_absent_or_malformed_codex_lists_refuse() {
  local out rc
  new_case refuse
  printf '%s\n' "$CASE/a" > "$HOME_DIR/config/claude-accounts"
  out=$(run_tool); rc=$?
  expect_code 2 "$rc" "an absent Codex list must refuse even beside a Claude list"
  assert_contains "$out" "declares no config/codex-accounts" "the refusal should name the missing list"
  printf 'relative\n' > "$HOME_DIR/config/codex-accounts"
  out=$(run_tool); rc=$?
  expect_code 2 "$rc" "a malformed list must refuse"
  assert_contains "$out" "config/codex-accounts must hold one account per line" "the refusal should name the format"
  assert_absent "$CASE/reads" "a refused list must not read any quota"
  pass "an absent or malformed Codex list refuses before any quota read"
}

test_each_codex_home_prints_its_own_rows
test_ordinary_unreadable_and_rate_limited_codex_accounts
test_a_carve_out_inflates_only_its_own_codex_account
test_absent_or_malformed_codex_lists_refuse

echo "# all fm-codex-account-quota tests passed"
