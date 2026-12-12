#!/usr/bin/env bash
# Behavior tests for opt-in worker sizing: bin/fm-size.sh's pick, queue,
# finish, due, report and refit, and bin/fm-spawn.sh starting on the picked
# account or deferring a start no account has room for.
#
# Every account's login folder is a fake T3 instance with a fresh reading, so
# bin/fm-quota.sh answers it; the fake quota-axi then answers with a quota-axi
# --full --json snapshot fixture from <login-folder>/quota.json and logs every read
# (tests/fixtures.sh owns both fakes). FM_SIZE_NOW pins the clock. No test
# reads a real account.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-size)
# T3 keeps a homePath exactly as written, ~ included; the literal is the point.
# shellcheck disable=SC2088
TILDE_THIRD='~/third'
TOOL="$ROOT/bin/fm-size.sh"
NOW=1794800000
unset QUOTA_AXI_SNAPSHOT QUOTA_AXI_CLAUDE_PROFILES T3CODE_HOME ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN FM_T3CODE_SPAWN_INSTANCE

# make_fakes <fakebin> <case-dir>: quota-axi from fixtures, and a claude whose
# sign-in check passes for a root holding .credentials.json.
make_fakes() {
  fm_test_fake_quota_axi_by_instance "$1/quota-axi" "$2/t3-map" "$2/reads"
  cat > "$1/claude" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = auth ] && [ "\${2:-}" = status ]; then
  [ -f "\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}/.credentials.json" ]
  exit
fi
printf 'CLAUDE_CONFIG_DIR=%s\n' "\${CLAUDE_CONFIG_DIR-unset}" > '$2/claude-worker'
SH
  chmod +x "$1/claude"
}

# new_case <name> -> sets CASE HOME_DIR FAKEBIN USER_HOME, and T3_FIX, the T3
# data folder `account` registers each login folder in (~/.t3 of the fake
# user, the one a tmux start reads; empty registers nothing).
new_case() {
  CASE="$TMP_ROOT/$1"
  HOME_DIR="$CASE/home"
  FAKEBIN="$CASE/fakebin"
  USER_HOME="$CASE/user-home"
  T3_FIX="$USER_HOME/.t3"
  mkdir -p "$HOME_DIR/config" "$HOME_DIR/state" "$HOME_DIR/data" "$FAKEBIN" "$USER_HOME"
  make_fakes "$FAKEBIN" "$CASE"
}

# sizing_config [accounts-json]: a small cost table. Plan small has a 5-hour
# window and a Fable rate; plan big has weekly rates only.
sizing_config() {
  local accounts=${1:-"[{\"id\":\"$CASE/a1\",\"plan\":\"small\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\"}]"}
  jq -n --argjson accounts "$accounts" '{
    accounts: $accounts,
    reserve: {five_hour: 10, weekly: 2},
    queue_notice_minutes: 60,
    plans: {
      small: {five_hour: {fable: 2, other: 1}, weekly: {fable: 0.25, other: 0.1}, fable_weekly: {fable: 0.5}},
      big: {weekly: {fable: 0.13, other: 0.07}}
    },
    classes: [
      {kind: "ship", model: "opus", effort: "high", p75: 5, p90: 8, busy_p90: 90},
      {kind: "ship", model: "fable", effort: "xhigh", p75: 30, p90: 40, busy_p90: 250},
      {kind: "pipeline", model: "opus", effort: "high", p75: 12, p90: 22, busy_p90: 90}
    ]
  }' > "$HOME_DIR/config/worker-sizing.json"
}

# account <dir> <five|-> <five-reset-min> <week> <week-reset-hours> [fable|-] [-|unknown] [spendPriority]
# The all_models scope is bounded by the 5-hour window (when given) and the
# week. The week's pace is its real share of time left, so its weekly score
# follows from <week> and <week-reset-hours> as quota_weekly computes it
# (<week> / share of the week left x the reset weight, 10 in the last day);
# unknown leaves the week with no pace. The 5-hour window carries no pace, and
# quota-axi's own spendPriority (the last argument, else 1) is published
# beside them unused, so only the week can rank. <dir> is a login folder, $CASE/ordinary standing for
# the ordinary login; T3_FIX gets an instance named after it that reads that
# login.
account() {
  local dir=$1 five=$2 five_min=$3 week=$4 week_h=$5 fable=${6:--} weekly=${7:--} spend=${8:-1}
  mkdir -p "$dir"
  jq -n --arg five "$five" --argjson five_at "$((NOW + five_min * 60))" --arg week "$week" \
    --argjson week_at "$((NOW + week_h * 3600))" --argjson week_h "$week_h" --arg fable "$fable" \
    --arg weekly "$weekly" --arg spend "$spend" '
    def at($at): $at | todate | sub("Z$"; ".123456+00:00");
    def win($id; $kind; $pct; $at): if $pct == "-" then [] else [{id: $id, kind: $kind, percentRemaining: ($pct | tonumber), resetsAt: at($at)}] end;
    (100 * $week_h * 3600 / 604800) as $left_time |
    ($week | tonumber) as $w |
    (if $weekly == "unknown" then {status: "unknown", reason: "missing_usage"}
     else {status: "behind", timeRemainingPercent: $left_time, cycleSeconds: 604800, burnMultiple: 1} end) as $pace |
    {schemaVersion: 5, providers: [{provider: "claude", state: {status: "fresh"},
      windows: (win("five_hour"; "session"; $five; $five_at) + [win("seven_day"; "weekly"; $week; $week_at)[] | . + {pace: $pace}]
        + win("model:fable"; "model"; $fable; $week_at)),
      quotaSemantics: {status: "known", effectiveAvailability: [{scope: "all_models", status: "known",
        boundedBy: ((if $five == "-" then [] else ["five_hour"] end) + ["seven_day"]),
        effectivePercentRemaining: $w, runway: {status: "through_reset"},
        selection: (if ($spend | test("^-?[0-9.]+$") | not) then {status: "unknown"} else {status: "known", spendPriority: ($spend | tonumber)} end)}]}}]}' > "$dir/quota.json"
  [ -z "$T3_FIX" ] || fm_test_t3_reading "$T3_FIX" "$(basename "$dir")" claudeAgent \
    "$([ "$dir" = "$CASE/ordinary" ] || printf '%s' "$dir")" "$CASE/t3-map" "$dir"
  [ -z "$T3_FIX" ] || bank "$(basename "$dir")"
}

# bank <instance> [count]: T3's saved reading of that instance shows <count>
# banked weekly resets (the case keeps it, so a later `account` keeps it too);
# with no count, the one the case last gave it, if any.
bank() {
  local f="$T3_FIX/caches/$1.json" count=${2-}
  if [ -n "$count" ]; then printf '%s\n' "$count" > "$CASE/banked.$1"; else count=$(cat "$CASE/banked.$1" 2>/dev/null) || return 0; fi
  [ -f "$f" ] || return 0
  jq --argjson n "$count" '.usageLimits.resetCredits = {availableCount: $n,
    options: (if $n > 0 then [{kind: "weekly", availableCount: $n, expiresAt: "2099-01-01T00:00:00Z"}] else [] end)}' \
    "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}

# RUN_TMPDIR, when set, is the tool's TMPDIR: a folder that does not exist
# leaves the sizing pass no scratch folder, so it cannot run.
run_tool() {
  env -i HOME="$USER_HOME" PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" FM_SIZE_NOW="${SIZE_NOW:-$NOW}" \
    FM_CARVE_OUT_NOW="${SIZE_NOW:-$NOW}" ${RUN_TMPDIR:+TMPDIR="$RUN_TMPDIR"} "$TOOL" "$@"
}
pick() {  # <task> [args...]: stdout and stderr together
  local task=$1
  shift
  run_tool pick --task "$task" --kind ship --model claude-opus-5-5 --effort high --backend tmux "$@" 2>&1
}
records() { cat "$HOME_DIR/data/worker-sizing/records.jsonl"; }
last_record() { tail -1 "$HOME_DIR/data/worker-sizing/records.jsonl"; }

test_absent_config_reads_nothing() {
  local out rc
  new_case off
  account "$CASE/a1" 50 300 50 48
  out=$(pick off-1); rc=$?
  expect_code 0 "$rc" "no config means no sizing"
  assert_equals "" "$out" "no config prints nothing"
  assert_absent "$CASE/reads" "no config reads no quota"
  assert_absent "$HOME_DIR/data/worker-sizing" "no config writes no record"
  pass "without config/worker-sizing.json nothing is read, printed, or recorded"
}

test_fit_picks_the_highest_weekly_score() {
  local out rc
  new_case fit
  sizing_config
  # a1 holds 80% of its week with two days to go (80 / 28.57 x 1.83 = 5.1333);
  # a2 resets a day sooner but holds only 10% (10 / 14.29 x 2 = 1.4).
  account "$CASE/a1" 50 300 80 48
  account "$CASE/a2" - 0 10 24
  out=$(run_tool pick --task fit-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "stdout is the account holding more of its week, though the other resets sooner"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/a1 (small) | 5h 50-0 held-10 reserve, needs 8: ok | week 80-0 held-2 reserve, needs 0.8: ok | 0 running | weekly score 5.1333 (all_models)" "one line per account, with its weekly score"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/a2 (big) | 5h not reported, unchecked | week 10-0 held-2 reserve, needs 0.6: ok" "a reading with no 5-hour window says that window went unchecked"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a1 - fits; highest weekly score of the accounts that fit, 5.1333 on all_models" "the decision line names the pick and its weekly score"
  [ "$(wc -l < "$CASE/err" | tr -d ' ')" = 3 ] || fail "two accounts print three lines: $(cat "$CASE/err")"
  [ "$(last_record | jq -r '[.event, .decision, .account, .class.match, .lines, .weekly.value, .weekly.scope] | join(" ")')" = "start start $CASE/a1 exact 3 5.1333 all_models" ] ||
    fail "the start record names the decision, the account, the class and the weekly score used: $(last_record)"
  [ "$(last_record | jq -c '[.accounts[].weekly.value]')" = "[5.1333,1.4]" ] || fail "the record keeps every account's weekly score: $(last_record)"
  [ "$(last_record | jq '.accounts | length')" = 2 ] || fail "the record keeps every account's reading"
  assert_grep "$CASE/a1|--provider claude --full --json" "$CASE/reads" "each account is read once, from T3's reading of its login"
  pass "a job that fits starts on the fitting account with the highest weekly score, not the soonest reset, and the pick is recorded"
}

test_fit_ranks_unknown_weekly_score_last() {
  local out rc
  new_case fit-unknown
  sizing_config
  account "$CASE/a1" 50 300 3 48
  account "$CASE/a2" - 0 50 24 - unknown
  out=$(run_tool pick --task fit-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a measured weekly score, even a low one, ranks before an unknown one"
  assert_contains "$(cat "$CASE/err")" "| weekly score unknown (all_models)" "the unknown weekly score is shown, not hidden"
  pass "an account whose weekly score is unknown ranks after every measured one"
}

test_an_untouched_five_hour_window_does_not_outrank_the_week() {
  local out rc
  new_case fit-five
  sizing_config
  # As on 7 Dec: a1's 5-hour window is untouched and quota-axi's spendPriority,
  # averaging it in, scores a1 a perfect 1; a2's week projects more allowance
  # unused, but its spendPriority is lower.
  account "$CASE/a1" 100 300 90 48 - - 1
  account "$CASE/a2" 50 300 50 24 - - 0.82
  out=$(run_tool pick --task fit-5 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "the higher weekly score wins over a perfect 5-hour window"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a2 - fits; highest weekly score of the accounts that fit, 7 on all_models" "the decision names the weekly score"
  pass "an untouched 5-hour window does not outrank an account whose weekly score is higher"
}

test_an_account_near_its_weekly_reset_outranks_the_same_leftover() {
  local out rc
  new_case fit-reset
  sizing_config
  # The same share of each week left for the time left (1.4), but a1 resets
  # in 12 hours, inside its last day, and a2 in 96: the reset weight is 10
  # against 1.5.
  account "$CASE/a1" - 0 10 12
  account "$CASE/a2" - 0 80 96
  out=$(run_tool pick --task fit-6 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "the same pace with less of the week to spend it scores higher"
  assert_contains "$(cat "$CASE/err")" "| weekly score 14 (all_models)" "the near-reset account's score: 10 / 7.14 x 10"
  assert_contains "$(cat "$CASE/err")" "| weekly score 2.1 (all_models)" "the far-from-reset account's score: 80 / 57.14 x 1.5"
  pass "an account near its weekly reset outranks one with the same pace further from reset"
}

test_the_last_day_is_a_cliff() {
  local out rc
  new_case fit-cliff
  sizing_config
  # 20% left on both: a1 resets in 25 hours (weight just under 2), a2 in 23
  # (inside the last 24 hours, weight 10). Two hours apart, five times the score.
  account "$CASE/a1" - 0 20 25
  account "$CASE/a2" - 0 20 23
  out=$(run_tool pick --task fit-7 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "the account in its last day outranks one just outside it"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/a1 (small) | 5h not reported, unchecked | week 20-0 held-2 reserve, needs 0.8: ok | 0 running | weekly score 2.6787 (all_models)" "a day and an hour out: 20 / 14.88 x 1.99"
  assert_contains "$(cat "$CASE/err")" "| weekly score 14.6087 (all_models)" "23 hours out: 20 / 13.69 x 10"
  pass "the reset weight jumps to 10 inside an account's last 24 hours"
}

test_todays_accounts_rank_before_a_fresh_week() {
  local out rc
  new_case fit-today
  sizing_config "[{\"id\":\"$CASE/a1\",\"plan\":\"big\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\"},{\"id\":\"$CASE/a3\",\"plan\":\"big\"}]"
  # The captain's three accounts on 7 Dec: account 1 with 38% left and 1.97
  # days to go, account 2 with 60% and 3.1 days, and account 3 a fresh week.
  # The burn-based score ranked the fresh week first; with no carve-outs
  # set, the two older weeks must now rank first.
  account "$CASE/a1" - 0 38 47
  account "$CASE/a2" - 0 60 74
  account "$CASE/a3" - 0 100 168
  out=$(run_tool pick --task fit-8 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "account 1 ranks first"
  assert_contains "$(cat "$CASE/err")" "| weekly score 2.4996 (all_models)" "account 1: 38 / 27.98 x 1.84"
  assert_contains "$(cat "$CASE/err")" "| weekly score 2.2514 (all_models)" "account 2: 60 / 44.05 x 1.65"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/a3 (big) | 5h not reported, unchecked | week 100-0 held-2 reserve, needs 0.6: ok | 0 running | weekly score 1 (all_models)" "a fresh week is measured at about 1, not unknown"
  [ "$(last_record | jq -c '[.accounts[] | .weekly.value] | . == (sort | reverse) and .[2] < .[1]')" = true ] ||
    fail "accounts 1 and 2 score above the fresh week: $(last_record | jq -c '[.accounts[] | .weekly.value]')"
  pass "today's figures rank accounts 1 and 2 above the fresh account 3 with no carve-out set"
}

test_the_last_day_never_piles_work_past_what_fits() {
  local out rc
  new_case fit-lastday
  sizing_config "[{\"id\":\"$CASE/a1\",\"plan\":\"big\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\"}]"
  # a1 is in its last day (weight 10) with 6% left; a2 is mid-week. a1 ranks
  # far first, but two ships already running there hold 2 x 5 x 0.07 = 0.7
  # points, so 6 - 0.7 - 2 reserve leaves 3.3, enough for one more (0.56).
  account "$CASE/a1" - 0 6 20
  account "$CASE/a2" - 0 60 96
  running_ship r1 "$CASE/a1" claude-opus-5-5 0
  running_ship r2 "$CASE/a1" claude-opus-5-5 0
  out=$(run_tool pick --task last-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "the last-day account takes work while it fits"
  # Now the real week holds only 3% left, and the start just picked there is
  # held too: 3 - 1.05 held - 2 reserve is less than the job's 0.56, so a1's
  # top score (3 / 11.9 x 10 = 2.52) does not start it there.
  account "$CASE/a1" - 0 3 20
  out=$(run_tool pick --task last-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "the job starts elsewhere: $(cat "$CASE/err")"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/a1 (big) | 5h not reported, unchecked | week 3-1.1 held-2 reserve, needs 0.6: short | 3 running | weekly score 2.52 (all_models)" "the last-day account is short on its real figures, counting its running work"
  assert_equals "$CASE/a2" "$out" "a top-ranked account in its last day gets no more work than its real allowance holds"
  pass "the last day's weight changes which account ranks first, never whether a job fits on real figures and running work"
}

# carve <instance> <treat> [banked] [stop]: a reset carve-out for that T3
# instance, told to use one reset of one held, with <banked> (default 1)
# banked weekly resets in T3's reading of it, ending at <stop> (default a
# time far off, so only the banked count decides whether it can apply one).
carve() {
  [ -f "$HOME_DIR/config/reset-carve-outs" ] || printf '# Reset carve-outs - test entries.\n' > "$HOME_DIR/config/reset-carve-outs"
  printf '%s use=1/1 treat=%s stop=%s said=2026-12-06T23:33:20Z words=use it before the reset\n' \
    "$1" "$2" "${4:-at:2099-01-01T00:00:00Z}" >> "$HOME_DIR/config/reset-carve-outs"
  bank "$1" "${3:-1}"
}
# What a decision says of a carve-out that can still apply its one reset.
CARVED='(use 1 of 1 resets, 0 used, 1 banked; his words 2026-12-06T23:33:20Z: "use it before the reset")'

test_a_carve_out_that_takes_every_job_skips_the_fit() {
  local out rc
  new_case carve-all
  sizing_config "[{\"id\":\"$CASE/a1\",\"plan\":\"big\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\"}]"
  # With no carve-out, a1 (60% left, 3.1 days) outscores a2 (30%, 1.97 days).
  account "$CASE/a1" - 0 60 74
  account "$CASE/a2" - 0 30 47
  out=$(run_tool pick --task pr-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "with no carve-out the real figures rank a1 first"
  assert_contains "$(cat "$CASE/err")" "| weekly score 1.9734 (all_models)" "a2's real score"
  assert_not_contains "$(cat "$CASE/err")" "carve-out" "no carve-out, none named"

  # The captain carves a2 out to take every job: it takes the job, and every
  # line that shows its figure says why it is high.
  carve a2 takes-every-job
  out=$(run_tool pick --task pr-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a carved-out start goes ahead: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "a carve-out that takes every job takes the job"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/a2 (big) | 5h not reported, unchecked | week 30-0 held-2 reserve, needs 0.6: ok | 0 running | weekly score 8.5514 (all_models), inflated by its carve-out | carve-out: takes every job, fit or not" \
    "the account line names the inflation and the treatment, the fit still on the real 30%"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a2 - carve-out $CASE/a2: takes every job, fit or not $CARVED; it fits (ship" \
    "the decision names the carve-out that decided it first, with his words"
  [ "$(last_record | jq -r '.accounts[] | select(.id | endswith("/a2")) | .reading.carve_out.instance')" = a2 ] ||
    fail "the record keeps the carve-out: $(last_record | jq -c '.accounts')"
  [ "$(last_record | jq -r '.accounts[] | select(.id | endswith("/a2")) | .reading.week.left')" = 30 ] ||
    fail "the record keeps the real week: $(last_record | jq -c '.accounts')"

  # On its real figures a2 is out, as on 9 Dec: it still takes the job, and
  # the line and record say it does not fit.
  account "$CASE/a2" - 0 2 47
  out=$(run_tool pick --task pr-3 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a carved-out start goes ahead though it does not fit: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "a carved-out account that does not fit on real figures was passed over"
  assert_contains "$(cat "$CASE/err")" "week 2-0.4 held-2 reserve, needs 0.6: short | 1 running | weekly score 6.7096 (all_models), inflated by its carve-out" "the fit check still reads the real 2%"
  [ "$(last_record | jq -r '[.decision, .account, .warning] | join(" ")')" = "start $CASE/a2 false" ] ||
    fail "the record keeps a plain start on the carved-out account: $(last_record | jq -c '{decision, account, warning}')"
  assert_contains "$(last_record | jq -r .why)" "carve-out $CASE/a2: takes every job, fit or not" "the record names the carve-out"
  assert_contains "$(last_record | jq -r .why)" "it does not fit on its real figures, so a reset is due when it runs out" "the record says it does not fit"

  # An explicit choice still wins over the carve-out.
  out=$(run_tool pick --task pr-x --kind ship --model claude-opus-5-5 --effort high --backend tmux --account "$CASE/a1" 2>"$CASE/err")
  assert_equals "$CASE/a1" "$out" "a carve-out took a start firstmate chose explicitly"

  # Its 5-hour window spent right now: this start falls through to the
  # normal pick, which names the account passed over.
  account "$CASE/a2" 0 120 2 47
  out=$(run_tool pick --task pr-5 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a carved-out account with a spent 5-hour window took the job"
  assert_contains "$(cat "$CASE/err")" "carve-out passed over for this start: $CASE/a2, its 5-hour window spent until $(jq -nr --argjson t "$((NOW + 120 * 60))" '$t | strftime("%Y-%m-%dT%H:%MZ")')" "the decision names the account passed over"
  # Some of its 5-hour window left: it takes the job again.
  account "$CASE/a2" 3 120 2 47
  out=$(run_tool pick --task pr-6 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err")
  assert_equals "$CASE/a2" "$out" "a carved-out account with 5-hour room left was passed over: $(cat "$CASE/err")"

  # Its week spent right now (a reset that failed to apply): passed over too,
  # so no start dies on an empty account.
  account "$CASE/a2" - 0 0 47
  out=$(run_tool pick --task pr-8 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a carved-out account with a spent week took the job"
  assert_contains "$(cat "$CASE/err")" "carve-out passed over for this start: $CASE/a2, its week spent until $(jq -nr --argjson t "$((NOW + 47 * 3600))" '$t | strftime("%Y-%m-%dT%H:%MZ")')" "the decision names the spent week"

  # Its Fable allowance spent right now: a Fable job is passed over too, while
  # a job on another model, which draws nothing from it, still goes there.
  account "$CASE/a2" - 0 30 47 0
  out=$(run_tool pick --task pr-f1 --kind ship --model claude-fable-5-2 --effort xhigh --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a Fable job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a carved-out account with a spent Fable allowance took a Fable job"
  assert_contains "$(cat "$CASE/err")" "carve-out passed over for this start: $CASE/a2, its Fable allowance spent until $(jq -nr --argjson t "$((NOW + 47 * 3600))" '$t | strftime("%Y-%m-%dT%H:%MZ")')" "the decision names the spent Fable allowance"
  out=$(run_tool pick --task pr-f2 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err")
  assert_equals "$CASE/a2" "$out" "a spent Fable allowance passed the account over for an Opus job: $(cat "$CASE/err")"

  # T3 shows no banked reset left, though the entry stands until its stop
  # time: with no reset to apply it is only first in line, so on its real 2%
  # the job does not fit and a1 gets it.
  bank a2 0
  account "$CASE/a2" - 0 2 47
  out=$(run_tool pick --task pr-9 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a carve-out with no reset to apply took a job that does not fit"
  assert_contains "$(cat "$CASE/err")" "weekly score 6.7096 (all_models), inflated by its carve-out | carve-out: takes every job, but no reset it can apply now, so first in line, must fit" "the line says it is only first in line"
  assert_contains "$(cat "$CASE/err")" "carve-out passed over for this start: $CASE/a2, first in line but the job does not fit" "the decision says why it was passed over"
  # Where the job fits, it is first in line.
  account "$CASE/a2" - 0 30 47
  out=$(run_tool pick --task pr-10 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err")
  assert_equals "$CASE/a2" "$out" "a carved-out account that fits was not first in line: $(cat "$CASE/err")"
  assert_contains "$(last_record | jq -r .why)" "carve-out $CASE/a2: takes every job, but no reset it can apply now, so first in line, must fit (use 1 of 1 resets, 1 used, 0 banked;" "the record names the carve-out and why it had to fit"
  assert_contains "$(last_record | jq -r .why)" "; it fits, weekly score 8.5514" "and that it fits"
  # T3 later shows a banked reset again: it takes every job once more.
  bank a2 1
  account "$CASE/a2" - 0 2 47
  out=$(run_tool pick --task pr-11 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err")
  assert_equals "$CASE/a2" "$out" "a carve-out whose account shows a banked reset was fit-checked: $(cat "$CASE/err")"

  # Unmeasured, the carve-out is matched by name and still takes the job over
  # a measured account that fits.
  rm -f "$CASE/a2/quota.json"
  out=$(run_tool pick --task pr-7 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a carved-out start goes ahead: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "an unmeasured carved-out account lost the job to one that fits"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a2 - carve-out $CASE/a2: takes every job, fit or not $CARVED; could not be measured, starting there with a warning" "the decision names the carve-out, unmeasured"
  [ "$(last_record | jq -r .warning)" = true ] || fail "an unmeasured carved-out start carries the warning: $(last_record | jq -c '{warning, why}')"

  # The reset was applied and the entry stopped at that count: it ends by
  # itself, and fit and score decide again.
  rm -f "$HOME_DIR/config/reset-carve-outs"
  carve a2 takes-every-job 0 banked:0
  account "$CASE/a2" - 0 100 168
  out=$(run_tool pick --task pr-4 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_not_contains "$(cat "$CASE/err")" "carve-out" "an ended carve-out decides nothing"
  assert_equals "$CASE/a1" "$out" "after its stop point the real figures rank again"
  pass "a carve-out that takes every job and can apply a reset takes the job fit or not, unless its 5-hour window, week, or a Fable job's allowance is spent; with no reset to apply it is first in line and must fit; it ends at its stop point"
}

test_a_first_in_line_carve_out_must_fit() {
  local out rc
  new_case carve-line
  sizing_config "[{\"id\":\"$CASE/a1\",\"plan\":\"big\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\"}]"
  # a1 is in its last day (weight 10), so its score far outranks a2's even
  # with a2's extra week: first in line is a place, not a score.
  account "$CASE/a1" - 0 60 20
  account "$CASE/a2" - 0 30 47
  carve a2 first-in-line-must-fit
  out=$(run_tool pick --task line-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "the account first in line lost the job to a higher score"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a2 - carve-out $CASE/a2: first in line, must fit $CARVED; it fits, weekly score 8.5514 (ship" \
    "the decision names the carve-out first"
  account "$CASE/a2" - 0 2 47
  out=$(run_tool pick --task line-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a first-in-line account took a job that does not fit"
  assert_contains "$(last_record | jq -r .why)" "fits; highest weekly score of the accounts that fit" "the start that fits is a plain fit"
  assert_contains "$(last_record | jq -r .why)" "carve-out passed over for this start: $CASE/a2, first in line but the job does not fit" "and names the carve-out passed over"
  pass "a first-in-line carve-out ranks its account ahead of every other, but a job starts there only when it fits"
}

test_a_malformed_carve_out_file_ranks_on_real_figures() {
  local out rc
  new_case carve-bad
  sizing_config "[{\"id\":\"$CASE/a1\",\"plan\":\"big\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\"}]"
  account "$CASE/a1" - 0 60 74
  account "$CASE/a2" - 0 30 47
  printf 'a2 not an entry\n' > "$HOME_DIR/config/reset-carve-outs"
  out=$(run_tool pick --task bad-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a malformed file never stops a start: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "the real figures rank"
  assert_contains "$(cat "$CASE/err")" "warning: reset carve-outs ignored, ranking on real figures:" "the problem is named"
  pass "a malformed carve-out file is ignored with a warning"
}



test_fit_tie_picks_the_soonest_weekly_reset() {
  local out rc
  new_case fit-tie
  sizing_config
  # 48% with two days left and 22% with one score alike: 48 / 28.57 x 1.83 =
  # 22 / 14.29 x 2 = 3.08.
  account "$CASE/a1" 50 300 48 48
  account "$CASE/a2" - 0 22 24
  out=$(run_tool pick --task fit-3 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "a weekly score tie goes to the soonest weekly reset"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a2 - fits; highest weekly score of the accounts that fit, 3.08 on all_models; tied, soonest weekly reset" "the decision line names the tie"
  pass "a weekly score tie among fitting accounts goes to the soonest weekly reset"
}

# watcher_runs_retry_check: run the retry check through the watcher's own trust
# gate for custom state checks, failing as the watcher would reject it.
watcher_runs_retry_check() {
  (
    . "$ROOT/bin/fm-pr-lib.sh"
    . "$ROOT/bin/fm-check-lib.sh"
    fm_custom_check_snapshot_prepare "$HOME_DIR/state" worker-sizing-retry || { echo "rejected"; exit 1; }
    FM_SIZE_NOW="${SIZE_NOW:-$NOW}" bash "$FM_CUSTOM_CHECK_SNAPSHOT"
    rc=$?
    fm_custom_check_snapshot_cleanup
    exit "$rc"
  )
}

test_no_fit_queues_until_the_soonest_reset() {
  local out rc
  new_case queue
  sizing_config
  account "$CASE/a1" 15 90 50 48
  account "$CASE/a2" - 0 2 30
  out=$(pick queue-1); rc=$?
  expect_code 76 "$rc" "no room means the start is queued: $out"
  assert_contains "$out" "5h 15-0 held-10 reserve, needs 8: short" "the short limit is named"
  assert_contains "$out" "sizing: queued - no account fits now; soonest fit after a reset; $CASE/a1 at $(jq -nr "$((NOW + 5400)) | todate | sub(\":[0-9]{2}Z$\"; \"Z\")") (in 90 min)" "the soonest fit is named"
  assert_contains "$out" "the wait passes 60 minutes - tell the captain" "a wait over an hour says to tell the captain"
  assert_grep "at=$((NOW + 5400))" "$HOME_DIR/state/worker-sizing/queue/queue-1" "the retry time is queued"
  [ "$(last_record | jq -r '.event')" = queue ] || fail "the queue decision is recorded"
  out=$(watcher_runs_retry_check) || fail "the watcher accepts the retry check it is handed: $out"
  assert_equals "" "$out" "nothing is due before the reset"
  out=$(SIZE_NOW=$((NOW + 5400)) run_tool due)
  assert_contains "$out" "check: worker sizing: queued start of queue-1 is due (expected to fit on $CASE/a1) after 90 min; dispatch it again" "the due start wakes firstmate"
  assert_absent "$HOME_DIR/state/worker-sizing/queue/queue-1" "a due entry is retired"
  assert_absent "$HOME_DIR/state/worker-sizing-retry.check.sh" "with nothing queued the retry check is retired"
  assert_absent "$HOME_DIR/state/worker-sizing-retry.check-trust" "and so is its trust binding"
  pass "a job no account has room for is queued until the soonest reset where it fits, and the retry wakes firstmate"
}

# running_ship <id> <account-root> <model> <spent-output-tokens> [status]
running_ship() {
  local id=$1 root=$2 model=$3 tokens=$4 status=${5:-working} wt dir
  wt="$CASE/wt-$id"
  mkdir -p "$wt"
  printf 'kind=ship\nharness=claude\nmodel=%s\neffort=xhigh\nworktree=%s\naccount=%s\nspawn_gen=s%s.1.1\nmode=local-only\n' \
    "$model" "$wt" "$root" "$((NOW - 600))" > "$HOME_DIR/state/$id.meta"
  printf '%s [at=1]: going\n' "$status" > "$HOME_DIR/state/$id.status"
  dir="$root/projects/$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')"
  mkdir -p "$dir/sess/subagents"
  jq -nc --arg m "$model" --argjson o "$tokens" --arg ts "$(jq -nr "$((NOW - 300)) | todate")" \
    '{type: "assistant", requestId: "r1", timestamp: $ts, message: {model: $m, usage: {input_tokens: 0, output_tokens: $o}}}' > "$dir/sess.jsonl"
  # A duplicate of the same request in a subagent file counts once.
  cp "$dir/sess.jsonl" "$dir/sess/subagents/agent.jsonl"
}

test_running_work_is_counted() {
  local out rc
  new_case running
  sizing_config "[{\"id\":\"$CASE/a1\",\"plan\":\"small\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\"}]"
  account "$CASE/a1" 50 300 90 24
  account "$CASE/a2" - 0 90 48
  # A Fable ship on a1 that has spent $10 still holds 30 - 10 = 20 at 2 per unit.
  running_ship big-fable "$CASE/a1" claude-fable-5-2 250000
  out=$(pick run-1 2>&1); rc=$?
  expect_code 0 "$rc" "a second account has room: $out"
  assert_contains "$out" "5h 50-40 held-10 reserve, needs 8: short | week 90-5 held-2 reserve, needs 0.8: ok | 1 running" "the running ship's remainder is held"
  assert_contains "$out" "sizing: start $CASE/a2" "the start moves to the account with room"
  [ "$(last_record | jq -c '.running[0] | [.task, .spent, .source]')" = '["big-fable",10,"worker"]' ] ||
    fail "the record names the running work and what it spent: $(last_record | jq -c .running)"
  # A record from before any account was recorded is placed by its transcripts.
  grep -v '^account=' "$HOME_DIR/state/big-fable.meta" > "$CASE/m" && mv "$CASE/m" "$HOME_DIR/state/big-fable.meta"
  pick run-legacy >/dev/null 2>&1
  [ "$(last_record | jq -c '.running[] | select(.task == "big-fable") | [.account, .assumed]')" = "[\"$CASE/a1\",false]" ] ||
    fail "a task with no recorded account is placed where its transcripts are: $(last_record | jq -c .running)"
  # Moved to a2 and stopped there: the new stop record names only that account.
  printf 'instance=%s\n' "$CASE/a2" > "$HOME_DIR/state/big-fable.usage-limit"
  pick run-stopped --account "$CASE/a2" >/dev/null 2>&1
  [ "$(last_record | jq -r '[.task, (.running[] | select(.task == "big-fable") | .account)] | join(" ")')" = "run-stopped $CASE/a2" ] ||
    fail "a worker stopped on a second account is held there: $(last_record)"
  rm "$HOME_DIR/state/big-fable.usage-limit"
  printf 'done [at=2]: ready\n' >> "$HOME_DIR/state/big-fable.status"
  out=$(pick run-2 2>&1)
  assert_contains "$out" "| 0 running" "a finished worker holds nothing"
  assert_contains "$out" "sizing: start $CASE/a1" "with the worker done the sooner account fits again"
  # The start just picked holds its place until its task record exists.
  out=$(pick run-3 2>&1)
  assert_contains "$out" "$CASE/a1 (small) | 5h 50-5 held" "a start picked moments ago is counted"
  pass "running workers and moments-old starts are held at their remainder, so a job moves to an account with room"
}

# nm_config <claude-launcher|-> [extra-line]: the no-mistakes config the
# pipeline reads, under the case's home, naming that launcher or none.
nm_config() {
  mkdir -p "$USER_HOME/.no-mistakes"
  {
    printf '# Which Claude account the pipeline runs on.\nagent: claude\n'
    [ "$1" = - ] || printf 'agent_path_override:\n  claude: "%s"   # set at bedtime\n' "$1"
    printf 'review_agent_timeout: "1h"\n'
  } > "$USER_HOME/.no-mistakes/config.yaml"
}

pipeline_record_account() {
  last_record | jq -r '[.running[] | select(.source == "pipeline") | .account] | join(",")'
}

test_pipeline_runs_count_on_the_launchers_account() {
  local out rc
  new_case pipeline
  sizing_config "[{\"id\":\"$CASE/a1\",\"plan\":\"small\",\"pipeline_launcher\":\"~/bin/claude-a1\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\",\"pipeline_launcher\":\"$CASE/claude-a2\"}]"
  account "$CASE/a1" 90 300 90 24
  account "$CASE/a2" - 0 90 48
  running_ship gated "$CASE/a1" claude-opus-5-5 0
  printf 'mode=no-mistakes\nbranch=fm/gated\n' >> "$HOME_DIR/state/gated.meta"
  cat > "$FAKEBIN/no-mistakes" <<'SH'
#!/usr/bin/env bash
[ "$1 $2" = "axi status" ] || exit 2
printf 'runs[1]{id,branch,status}:\n  r1,fm/gated,running\n'
SH
  chmod +x "$FAKEBIN/no-mistakes"

  # The literal tilde is the point: no-mistakes' config and the account both name ~.
  # shellcheck disable=SC2088
  nm_config "~/bin/claude-a1"
  out=$(pick pl-1 2>&1); rc=$?
  expect_code 0 "$rc" "the start is sized: $out"
  assert_equals "$CASE/a1" "$(pipeline_record_account)" "the run is held on the account whose launcher no-mistakes names, ~ expanded on both sides"
  assert_contains "$out" "$CASE/a1 (small) | 5h 90-17 held" "the worker and its pipeline run are both held there"

  nm_config "$CASE/claude-a2"
  pick pl-2 >/dev/null 2>&1
  assert_equals "$CASE/a2" "$(pipeline_record_account)" "moving the launcher moves where the run is held, with nothing else to change"

  nm_config "$CASE/claude-other"
  out=$(pick pl-3 2>&1)
  assert_contains "$out" "sizing: no-mistakes run of gated not counted: no-mistakes runs claude through $CASE/claude-other, which no account names as its pipeline_launcher" "a launcher no account names is reported"
  assert_equals "" "$(pipeline_record_account)" "and its run is not held anywhere"

  nm_config -
  out=$(pick pl-4 2>&1)
  assert_contains "$out" "sizing: no-mistakes run of gated not counted: $USER_HOME/.no-mistakes/config.yaml names no claude launcher" "a config naming no launcher is reported"

  jq '.pipeline_account = "x"' "$HOME_DIR/config/worker-sizing.json" > "$CASE/c" && mv "$CASE/c" "$HOME_DIR/config/worker-sizing.json"
  out=$(pick pl-5); rc=$?
  expect_code 2 "$rc" "the retired key is an error"
  assert_contains "$out" "pipeline_account is retired" "the error names the retired key and its replacement"
  pass "a no-mistakes run is held on the account whose pipeline_launcher is the launcher no-mistakes' own config names"
}

test_fable_allowance_is_checked() {
  local out rc
  new_case fable
  sizing_config
  account "$CASE/a1" 100 300 90 24 10
  account "$CASE/a2" - 0 90 48 60
  out=$(run_tool pick --task fable-1 --kind ship --model claude-fable-5-2 --effort xhigh --backend tmux 2>&1); rc=$?
  expect_code 0 "$rc" "a Fable job starts where its allowance has room: $out"
  assert_contains "$out" "5h 100-0 held-10 reserve, needs 80: ok | week 90-0 held-2 reserve, needs 10: ok | fable 10-0 held-2 reserve, needs 20: short" "the Fable allowance is sized at the plan's Fable rate"
  assert_contains "$out" "fable 60-0 held-2 reserve, needs 5.2 (weekly rate): ok" "a plan without a Fable rate sizes it at its weekly rate"
  assert_contains "$out" "sizing: start $CASE/a2" "the Fable job moves off the account whose allowance is short"
  pass "a Fable job is sized against the Fable allowance as well as the 5-hour window and the week"
}

test_unmeasured_account_proceeds_with_a_warning() {
  local out rc
  new_case unmeasured
  sizing_config
  account "$CASE/a1" 12 90 50 48
  mkdir -p "$CASE/a2"
  out=$(pick um-1); rc=$?
  expect_code 0 "$rc" "an unmeasured account does not block: $out"
  assert_contains "$out" "sizing: $CASE/a2 (big) | not measured: no T3 instance answers claude login $CASE/a2; reported unknown" "the unmeasured account is named with T3's reason"
  assert_contains "$out" "could not be measured, starting there with a warning" "the decision says why"
  [ "$(last_record | jq -r '.warning')" = true ] || fail "the warning is recorded"
  pass "when no measured account fits, an account that could not be measured is used with a warning"
}

# all_stale_case <name> [seconds]: the start of 7 Dec (la-review-fixes-1207)
# as a fixture: three accounts in the file's order claudeThird, claudeSecond,
# claudeAgent, each with room, and every T3 reading that old (default eight
# days, past the last-known week, so none can be measured; 7 Dec's were 11
# minutes old).
all_stale_case() {
  new_case "$1"
  sizing_config "[{\"id\":\"$CASE/claudeThird\",\"plan\":\"big\"},{\"id\":\"$CASE/claudeSecond\",\"plan\":\"big\"},{\"id\":\"$CASE/claudeAgent\",\"plan\":\"big\"}]"
  account "$CASE/claudeThird" - 0 90 120
  account "$CASE/claudeSecond" - 0 60 71
  account "$CASE/claudeAgent" - 0 40 47
  stale_readings "${2:-691200}"
}

test_eleven_minute_old_figures_rank_as_last_known() {
  local out rc
  all_stale_case last-known 660
  # 7 Dec's start: every reading 11 minutes old and T3 unable to read again.
  # The figures still rank: claudeAgent's 40% with two days to go scores
  # highest, where the file's order once put the worker on claudeThird.
  out=$(run_tool pick --task lk-0 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a start on last-known figures goes ahead: $(cat "$CASE/err")"
  assert_equals "$CASE/claudeAgent" "$out" "the highest weekly score on last-known figures gets the start"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/claudeThird (big) | 5h not reported, unchecked | week 90-0 held-2 reserve, needs 0.6: ok | last known, 11 min old" "each line says its figures are last known and how old"
  assert_contains "$(cat "$CASE/err")" "on last-known figures 11 min old, as no account that fits has measured ones (claude on T3 instance claudeAgent: T3 reading is 11m old, over the 10m limit; T3 was not asked to read it again: FirstMate is not signed in to T3 (no config/t3code-token); used as last known)" \
    "the decision says the figures were last known, how old, and why"
  [ "$(last_record | jq -r '[.decision, .warning, .last_known] | join(" ")')" = "start false true" ] ||
    fail "the record keeps a plain start flagged last known: $(last_record | jq -c '{decision, warning, last_known}')"
  [ "$(last_record | jq -r '[.accounts[].reading | "\(.trust) \(.age >= 660)"] | unique | join(",")')" = "last-known true" ] ||
    fail "each account's reading is flagged last known with its age: $(last_record | jq -c '[.accounts[].reading | {trust, age}]')"

  # One account read again: its measured figures go first, though its score
  # is lower than the last-known ones.
  account "$CASE/claudeThird" - 0 90 120
  out=$(run_tool pick --task lk-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err")
  assert_equals "$CASE/claudeThird" "$out" "a last-known account outranked a measured one: $(cat "$CASE/err")"
  [ "$(last_record | jq -r '.last_known')" = false ] || fail "a measured pick is flagged last known"
  [ "$(sed -n 's|^sizing: .*/\([A-Za-z]*\) (big) .*|\1|p' "$CASE/err" | tr '\n' ' ')" = "claudeThird claudeAgent claudeSecond " ] ||
    fail "the lines rank measured first, then last known by weekly score: $(cat "$CASE/err")"
  pass "figures T3 could not read again rank as last known, below measured ones, flagged in the lines and the record"
}

test_no_account_measured_still_honours_carve_outs() {
  local out rc
  all_stale_case unmeasured-carved
  # With no carve-out the file's order decides, as it did on 7 Dec.
  out=$(run_tool pick --task stale-0 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "an unmeasured start does not block: $(cat "$CASE/err")"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/claudeThird (big) | not measured: claude on T3 instance claudeThird: T3 reading is 8d old, over the 7d last-known limit;" "each account names the stale reading"
  assert_equals "$CASE/claudeThird" "$out" "with no carve-out, the first account in the file"

  # The captain carves out accounts two and one: the first of them in the
  # file gets the start, never claudeThird.
  carve claudeSecond takes-every-job 1 banked:0
  carve claudeAgent takes-every-job
  out=$(run_tool pick --task stale-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "an unmeasured start does not block: $(cat "$CASE/err")"
  assert_equals "$CASE/claudeSecond" "$out" "the start went to an account with no carve-out while carve-outs stand"
  assert_contains "$(cat "$CASE/err")" "reported unknown | carve-out: takes every job, fit or not" "a carved-out account's line names its carve-out"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/claudeSecond - carve-out $CASE/claudeSecond: takes every job, fit or not $CARVED; could not be measured, starting there with a warning" "the decision line names the carve-out"
  [ "$(last_record | jq -r '[.decision, .warning, (.why | test("^carve-out "))] | join(" ")')" = "start true true" ] ||
    fail "the record keeps the start, the warning and why: $(last_record | jq -c '{decision, warning, why}')"
  [ "$(last_record | jq -c '[.accounts[] | .carve_out.instance]')" = '[null,"claudeSecond","claudeAgent"]' ] ||
    fail "the record names each account's carve-out: $(last_record | jq -c '[.accounts[] | {id, carve_out}]')"

  # claudeSecond's reset was applied, so its entry has reached its stop
  # point; claudeAgent's stands.
  bank claudeSecond 0
  out=$(run_tool pick --task stale-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err")
  assert_equals "$CASE/claudeAgent" "$out" "an ended carve-out still ranked first, or a standing one was ignored: $(cat "$CASE/err")"
  pass "when no account can be measured, the start goes to the first account with a standing carve-out, and the line and record say so"
}

test_a_start_sizing_cannot_run_for_still_honours_carve_outs() {
  local out rc
  all_stale_case unsized-carved
  out=$(RUN_TMPDIR="$CASE/no-such-folder" run_tool pick --task unsized-0 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a skipped sizing never blocks: $(cat "$CASE/err")"
  assert_equals "" "$out" "with no carve-out, a skipped sizing picks nothing"
  assert_contains "$(cat "$CASE/err")" "warning: worker sizing skipped: no scratch directory" "the warning names why"

  carve claudeAgent takes-every-job
  carve claudeSecond first-in-line-must-fit
  out=$(RUN_TMPDIR="$CASE/no-such-folder" run_tool pick --task unsized-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a skipped sizing never blocks: $(cat "$CASE/err")"
  assert_equals "$CASE/claudeSecond" "$out" "a skipped sizing passed over the first carved-out account in the file"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/claudeSecond - carve-out $CASE/claudeSecond puts it first (bin/fm-reset-carve-out.sh list); sizing skipped (no scratch directory), so starting there with a warning" "the line names the carve-out first"
  [ "$(last_record | jq -r '[.task, .account, .warning, .skipped] | join(" ")')" = "unsized-1 $CASE/claudeSecond true true" ] ||
    fail "the skipped start is recorded, so the next pick counts it: $(last_record)"

  # An explicit choice still wins, and nothing is picked for it.
  out=$(RUN_TMPDIR="$CASE/no-such-folder" run_tool pick --task unsized-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux --account "$CASE/claudeThird" 2>"$CASE/err")
  assert_equals "" "$out" "an explicit start had an account picked over it"
  pass "a start sizing cannot run for still goes to the first account with a standing carve-out"
}

test_explicit_account_wins_and_is_recorded() {
  local out rc
  new_case explicit
  sizing_config
  account "$CASE/a1" 12 90 50 48
  account "$CASE/a2" - 0 50 24
  out=$(run_tool pick --task ex-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux --account "$CASE/a1" 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "an explicit account starts even when it does not fit"
  assert_equals "$CASE/a1" "$out" "the explicit account is the pick"
  assert_contains "$(cat "$CASE/err")" "sizing: explicit $CASE/a1 - chosen by firstmate; does not fit, starting anyway as chosen" "the line says it does not fit"
  [ "$(last_record | jq -r '.decision')" = explicit ] || fail "the explicit choice is recorded"
  pass "firstmate's explicit account wins, and the record keeps whether it fit"
}

# purpose <name> <account>: the file's purposes give jobs of kind <name> a
# fixed account, with his words.
purpose() {
  jq --arg n "$1" --arg a "$2" '.purposes[$n] = {account: $a, said: "2026-12-05T09:00:00Z", words: "carve outs are artifacts on account1"}' \
    "$HOME_DIR/config/worker-sizing.json" > "$CASE/c" && mv "$CASE/c" "$HOME_DIR/config/worker-sizing.json"
}
PURPOSE_WORDS='(his words 2026-12-05T09:00:00Z: "carve outs are artifacts on account1")'

test_a_purpose_starts_on_its_account() {
  local out rc
  new_case purpose
  sizing_config
  account "$CASE/a1" 50 300 50 48
  account "$CASE/a2" - 0 80 24
  out=$(run_tool pick --task pu-0 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>/dev/null)
  assert_equals "$CASE/a2" "$out" "with no purpose the higher weekly score wins"
  purpose shareable-page "$CASE/a1"
  out=$(run_tool pick --task pu-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux --for shareable-page 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a purpose's start goes ahead: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a purpose's start went to the ranking's pick, not its fixed account"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a1 - for shareable-page: $CASE/a1 $PURPOSE_WORDS; it fits" "the decision names the purpose and his words"
  [ "$(last_record | jq -r '[.event, .decision, .purpose, .account] | join(" ")')" = "start purpose shareable-page $CASE/a1" ] ||
    fail "the record keeps the purpose: $(last_record | jq -c '{event, decision, purpose, account}')"
  # It still starts there when it does not fit, and a carve-out elsewhere does not take it.
  account "$CASE/a1" 12 90 50 48
  carve a2 takes-every-job
  out=$(run_tool pick --task pu-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux --for shareable-page 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a purpose's start goes ahead though it does not fit: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a carve-out or the fit check moved a purpose's start"
  assert_contains "$(cat "$CASE/err")" "$PURPOSE_WORDS; it does not fit, starting there anyway" "the decision says it does not fit"
  rm -f "$HOME_DIR/config/reset-carve-outs"
  # Sizing that cannot run still starts it on its account.
  out=$(RUN_TMPDIR="$CASE/no-such-folder" run_tool pick --task pu-3 --kind ship --model claude-opus-5-5 --effort high --backend tmux --for shareable-page 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "an unsized purpose start goes ahead"
  assert_equals "$CASE/a1" "$out" "with sizing skipped a purpose's start lost its account"
  [ "$(last_record | jq -r '[.decision, .purpose, .skipped] | join(" ")')" = "purpose shareable-page true" ] || fail "the skipped record keeps the purpose: $(last_record)"
  out=$(pick pu-4 --for nope); rc=$?
  expect_code 2 "$rc" "an unknown purpose is an error"
  assert_contains "$out" "no purpose 'nope' in $HOME_DIR/config/worker-sizing.json (it names: shareable-page)" "the error names the purposes the file has"
  out=$(pick pu-5 --for shareable-page --account "$CASE/a2"); rc=$?
  expect_code 2 "$rc" "--for beside --account is an error"
  purpose other "$CASE/a9"
  out=$(pick pu-6); rc=$?
  expect_code 2 "$rc" "a purpose naming an account the file lacks is an error"
  assert_contains "$out" "purpose other names an account the file does not list" "the error names the purpose"
  pass "a purpose's start goes to its fixed account, fit or not, carve-outs or not, and the decision and record carry his words"
}

test_a_move_never_returns_to_the_stopped_account_or_queues() {
  local out rc
  new_case move
  sizing_config
  account "$CASE/a1" 50 300 50 48
  account "$CASE/a2" - 0 80 24
  out=$(run_tool pick --task mv-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux --moving-from "$CASE/a2" 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a move is sized: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a move went back to the account it stopped on"
  assert_contains "$(cat "$CASE/err")" "sizing: move $CASE/a1 - fits; highest weekly score" "the line says it is a move"
  assert_not_contains "$(cat "$CASE/err")" "sizing: $CASE/a2" "the stopped account was a candidate"
  [ "$(last_record | jq -r '[.event, .decision, .account, .moving_from] | join(" ")')" = "move start $CASE/a1 $CASE/a2" ] ||
    fail "the move is recorded as a move: $(last_record | jq -c '{event, decision, account, moving_from}')"
  account "$CASE/a1" 5 300 50 48
  out=$(run_tool pick --task mv-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux --moving-from "$CASE/a2" 2>"$CASE/err"); rc=$?
  expect_code 76 "$rc" "a move with no room names no account"
  assert_equals "" "$out" "a move with no room printed an account"
  assert_contains "$(cat "$CASE/err")" "sizing: not moved off $CASE/a2 - no account fits now; soonest fit after a reset; $CASE/a1 at " "the line names the soonest reset"
  assert_absent "$HOME_DIR/state/worker-sizing/queue/mv-2" "a move was queued as a start"
  assert_absent "$HOME_DIR/state/worker-sizing-retry.check.sh" "a move registered the start retry"
  [ "$(last_record | jq -r '[.event, .decision] | join(" ")')" = "move queue" ] || fail "the failed move is recorded: $(last_record | jq -c '{event, decision}')"
  out=$(pick mv-3 --moving-from "$CASE/a2" --account "$CASE/a1"); rc=$?
  expect_code 2 "$rc" "--moving-from beside --account is an error"
  pass "a move is sized on every account but the one it stopped on, and one with no room is reported, never queued"
}

test_a_headless_run_goes_where_a_worker_would_start() {
  local out rc
  pipeline_case headless
  account "$CASE/a1" 90 300 90 48
  account "$CASE/a2" - 0 30 24
  out=$(run_tool headless 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a headless run gets a launcher: $(cat "$CASE/err")"
  assert_equals "$CASE/launch-a1" "$out" "the launcher is the highest-scoring fitting account's"
  assert_contains "$(cat "$CASE/err")" "sizing: headless $CASE/a1 - fits; highest weekly score of the accounts that fit" "the line says why"
  [ "$(last_record | jq -r '[.event, .account, .launcher, .class.kind] | join(" ")')" = "headless $CASE/a1 $CASE/launch-a1 ship" ] ||
    fail "the headless pick is recorded: $(last_record | jq -c '{event, account, launcher, class}')"
  # A carve-out that takes every job takes a headless run that does not fit.
  account "$CASE/a2" - 0 2 24
  carve a2 takes-every-job
  out=$(run_tool headless --model claude-opus-5-5 --effort high 2>"$CASE/err")
  assert_equals "$CASE/launch-a2" "$out" "a headless run ignored the standing carve-out: $(cat "$CASE/err")"
  assert_contains "$(cat "$CASE/err")" "sizing: headless $CASE/a2 - carve-out $CASE/a2: takes every job, fit or not" "the line names the carve-out"
  rm -f "$HOME_DIR/config/reset-carve-outs"
  # Nothing fits and the run cannot wait: the highest-ranked account whose week is not out.
  account "$CASE/a1" 5 300 90 48
  out=$(run_tool headless 2>"$CASE/err")
  assert_equals "$CASE/launch-a1" "$out" "with no fit a headless run landed on an account out of its week: $(cat "$CASE/err")"
  assert_contains "$(cat "$CASE/err")" "the run is starting now, so the highest-ranked account whose week is not out" "the line says why"
  purpose shareable-page "$CASE/a2"
  out=$(run_tool headless --for shareable-page 2>"$CASE/err")
  assert_equals "$CASE/launch-a2" "$out" "a purpose's headless run went elsewhere"
  assert_contains "$(cat "$CASE/err")" "sizing: headless $CASE/a2 - for shareable-page: $CASE/a2 $PURPOSE_WORDS" "the line names the purpose and his words"
  [ "$(last_record | jq -r '[.event, .decision, .purpose, .account, .launcher] | join(" ")')" = "headless purpose shareable-page $CASE/a2 $CASE/launch-a2" ] ||
    fail "a purpose's headless run is recorded: $(last_record)"
  jq '.accounts |= map(del(.pipeline_launcher))' "$HOME_DIR/config/worker-sizing.json" > "$CASE/c" && mv "$CASE/c" "$HOME_DIR/config/worker-sizing.json"
  out=$(run_tool headless 2>&1); rc=$?
  expect_code 1 "$rc" "with no launcher named there is nothing to run"
  assert_contains "$out" "no account in $HOME_DIR/config/worker-sizing.json names a pipeline_launcher" "the error says why"
  pass "a headless run gets the launcher of the account a worker would start on, carve-outs and purposes first, and never waits"
}

# The account-two morning of 9 Dec (data/rm-account-two-miss): at 08:07 he
# said "Hey u should have put them on account2 and apply reset when needed";
# at 08:21 a new session started and at 08:51 it put two rule manager scouts
# and their headless trials on account three. Replayed with his words written
# as a reset carve-out at 08:07, the scouts' starts and the trials' launcher,
# asked from separate processes with nothing carried between them, both land
# on account two.
test_the_account_two_morning_follows_the_field() {
  local out rc NOW=1796806260 said=1796803620 a
  new_case account-two
  T3_FIX="$CASE/t3"
  sizing_config "[{\"id\":\"claudeThird\",\"plan\":\"big\",\"pipeline_launcher\":\"$CASE/launch-3\"},{\"id\":\"claudeSecond\",\"plan\":\"big\",\"pipeline_launcher\":\"$CASE/launch-2\"},{\"id\":\"claudeAgent\",\"plan\":\"big\",\"pipeline_launcher\":\"$CASE/launch-1\"}]"
  jq --arg t3 "$T3_FIX" '. + {t3_home: $t3}' "$HOME_DIR/config/worker-sizing.json" > "$CASE/c" && mv "$CASE/c" "$HOME_DIR/config/worker-sizing.json"
  printf 't3code\n' > "$HOME_DIR/config/backend"
  # Account two 2% of its week left with one banked reset; account three 93%.
  account "$CASE/claudeThird" - 0 93 100
  account "$CASE/claudeSecond" - 0 2 40
  account "$CASE/claudeAgent" - 0 40 60
  bank claudeSecond 1
  # 08:07, the first session: his words become the entry.
  out=$(env -i HOME="$USER_HOME" PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" FM_CARVE_OUT_NOW="$said" \
    "$ROOT/bin/fm-reset-carve-out.sh" add claudeSecond --treat takes-every-job \
    --words "Hey u should have put them on account2 and apply reset when needed" --t3-home "$T3_FIX" 2>&1); rc=$?
  expect_code 0 "$rc" "the 08:07 entry is written: $out"
  # 08:51, a later session: each start and the trials' launcher, each its own process.
  for a in rm-settings-scripting rm-model-release-rules; do
    out=$(SIZE_NOW=$NOW run_tool pick --task "$a" --kind scout --model claude-opus-5-5 --effort high --backend t3code 2>"$CASE/err"); rc=$?
    expect_code 0 "$rc" "the 08:51 scout starts: $(cat "$CASE/err")"
    assert_equals claudeSecond "$out" "scout $a left account two"
    assert_contains "$(cat "$CASE/err")" "carve-out claudeSecond: takes every job, fit or not (use 1 of 1 resets, 0 used, 1 banked; his words 2026-12-09T08:07:00Z: \"Hey u should have put them on account2 and apply reset when needed\"); it does not fit on its real figures, so a reset is due when it runs out" "the decision carries his 08:07 words"
  done
  for a in 1 2; do
    out=$(SIZE_NOW=$NOW run_tool headless --model claude-opus-5-5 --effort high 2>"$CASE/err"); rc=$?
    expect_code 0 "$rc" "the trials get a launcher: $(cat "$CASE/err")"
    assert_equals "$CASE/launch-2" "$out" "headless trial $a left account two"
  done
  pass "the account-two morning: his 08:07 words, written as a field, put the 08:51 scouts and their headless trials on account two from a fresh process"
}

test_a_malformed_config_is_an_error() {
  local out rc
  new_case malformed
  printf '{"accounts":[{"id":"x","plan":"nope"}],"plans":{},"classes":[]}\n' > "$HOME_DIR/config/worker-sizing.json"
  out=$(pick bad-1); rc=$?
  expect_code 2 "$rc" "a malformed table is an error"
  assert_contains "$out" "names an undefined plan" "the problem is named"
  printf 'not json\n' > "$HOME_DIR/config/worker-sizing.json"
  out=$(pick bad-2); rc=$?
  expect_code 2 "$rc" "invalid JSON is an error"
  assert_absent "$CASE/reads" "a malformed table reads no quota"
  pass "a malformed sizing file is reported, never sized around"
}

test_t3_accounts_are_instances_with_their_own_login_folders() {
  local out rc
  new_case t3
  sizing_config '[{"id":"claudeAgent","plan":"big"},{"id":"claudeThird","plan":"small"}]'
  jq --arg t3 "$CASE/t3" '. + {t3_home: $t3}' "$HOME_DIR/config/worker-sizing.json" > "$CASE/c" && mv "$CASE/c" "$HOME_DIR/config/worker-sizing.json"
  T3_FIX=
  account "$CASE/ordinary" - 0 50 48
  account "$USER_HOME/third" 50 300 50 24
  fm_test_t3_reading "$CASE/t3" claudeAgent claudeAgent "" "$CASE/t3-map" "$CASE/ordinary"
  fm_test_t3_reading "$CASE/t3" claudeThird claudeAgent "$TILDE_THIRD" "$CASE/t3-map" "$USER_HOME/third"
  out=$(run_tool pick --task t3-1 --kind scout --model default --effort default --backend t3code 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a T3 start is sized: $(cat "$CASE/err")"
  assert_equals claudeThird "$out" "the pick is a T3 instance id"
  assert_grep "unset|--provider" "$CASE/reads" "an instance with no homePath is read as the ordinary login"
  assert_grep "$TILDE_THIRD|--provider" "$CASE/reads" "an instance is read under its own login folder"
  assert_contains "$(cat "$CASE/err")" "(scout opus high sized as ship opus high, same model and effort)" "a default model and effort use the table's defaults"
  pass "on T3 Code each account is a provider instance read under its own login folder"
}

test_t3_data_folder_is_the_signed_in_servers() {
  local out rc
  new_case t3-discover
  sizing_config '[{"id":"claudeThird","plan":"small"}]'
  printf '{"environment_id":"env-fork"}\n' > "$HOME_DIR/config/t3code-token"
  # ~/.t3 belongs to another T3 install; the fork keeps its own folder.
  mkdir -p "$USER_HOME/.t3/userdata" "$USER_HOME/.t3-fork/userdata"
  printf 'env-other\n' > "$USER_HOME/.t3/userdata/environment-id"
  printf 'env-fork\n' > "$USER_HOME/.t3-fork/userdata/environment-id"
  jq -n '{providerInstances: {claudeThird: {driver: "claudeAgent", config: {homePath: "~/wrong"}}}}' > "$USER_HOME/.t3/userdata/settings.json"
  T3_FIX=
  account "$USER_HOME/third" 50 300 50 24
  fm_test_t3_reading "$USER_HOME/.t3-fork" claudeThird claudeAgent "$TILDE_THIRD" "$CASE/t3-map" "$USER_HOME/third"
  out=$(run_tool pick --task disc-1 --kind ship --model claude-opus-5-5 --effort high --backend t3code 2>&1); rc=$?
  expect_code 0 "$rc" "the signed-in server's settings are found without t3_home: $out"
  assert_contains "$out" "sizing: start claudeThird" "the instance is measured"
  assert_grep "$TILDE_THIRD|" "$CASE/reads" "the login folder comes from the folder whose environment id matches the credential"
  pass "without t3_home, T3's data folder is the one whose environment id matches the signed-in server"
}

test_finish_reads_the_account_a_move_put_the_task_on() {
  local wt n
  new_case finish-move
  sizing_config
  account "$CASE/a1" 50 300 50 48
  account "$CASE/a2" - 0 80 24
  pick fm-1 --account "$CASE/a1" >/dev/null
  [ "$(last_record | jq -r '[.event, .account] | join(" ")')" = "start $CASE/a1" ] || fail "the start is on a1: $(last_record)"
  wt="$CASE/wt-fm-1"
  mkdir -p "$wt"
  printf 'kind=ship\nworktree=%s\n' "$wt" > "$HOME_DIR/state/fm-1.meta"
  # 0.1M output on a1 weighs 2, 0.2M on a2 weighs 4 (20 per million output).
  for n in 1 2; do
    mkdir -p "$CASE/a$n/projects/$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')"
    jq -nc --arg ts "$(jq -nr "$((NOW + 60)) | todate")" --argjson out "$((n * 100000))" '{type: "assistant", requestId: "a", timestamp: $ts,
      message: {model: "claude-opus-5-5", usage: {input_tokens: 0, output_tokens: $out}}}' \
      > "$CASE/a$n/projects/$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')/s.jsonl"
  done
  # The move is sized onto a2, then T3 refuses it: nothing moved.
  printf 'thread=t\ninstance=%s\n' "$CASE/a1" > "$HOME_DIR/state/fm-1.usage-limit"
  run_tool pick --task fm-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux --moving-from "$CASE/a1" >/dev/null 2>&1
  [ "$(last_record | jq -r '[.event, .account] | join(" ")')" = "move $CASE/a2" ] || fail "the move is sized onto a2: $(last_record)"
  SIZE_NOW=$((NOW + 1800)) run_tool finish --task fm-1 || fail "finish exits 0"
  [ "$(last_record | jq -c '[.event, .account, .usage.weight, .moved_to]')" = "[\"finish\",\"$CASE/a1\",2,null]" ] ||
    fail "after a refused move finish must read the account the task stayed on: $(last_record)"
  # The move goes through: the usage-limit record names the account.
  printf 'moved_to=%s\n' "$CASE/a2" >> "$HOME_DIR/state/fm-1.usage-limit"
  SIZE_NOW=$((NOW + 1800)) run_tool finish --task fm-1 || fail "finish exits 0"
  [ "$(last_record | jq -c '[.event, .account, .usage.weight, .duration_minutes]')" = "[\"finish\",\"$CASE/a2\",4,30]" ] ||
    fail "after a move finish must read the account the task moved to: $(last_record)"
  # A move to a named account (--instance) is never sized, so no move record.
  wt="$CASE/wt-fm-2"
  mkdir -p "$wt"
  printf 'kind=ship\nworktree=%s\n' "$wt" > "$HOME_DIR/state/fm-2.meta"
  pick fm-2 --account "$CASE/a1" >/dev/null
  for n in 1 2; do
    mkdir -p "$CASE/a$n/projects/$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')"
    cp "$CASE/a$n/projects/$(printf '%s' "$CASE/wt-fm-1" | sed 's/[^A-Za-z0-9]/-/g')/s.jsonl" \
      "$CASE/a$n/projects/$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')/s.jsonl"
  done
  printf 'instance=%s\nmoved_to=%s\n' "$CASE/a1" "$CASE/a2" > "$HOME_DIR/state/fm-2.usage-limit"
  SIZE_NOW=$((NOW + 1800)) run_tool finish --task fm-2 || fail "finish exits 0"
  [ "$(last_record | jq -c '[.event, .task, .account, .usage.weight]')" = "[\"finish\",\"fm-2\",\"$CASE/a2\",4]" ] ||
    fail "after a move to a named account finish must read that account: $(last_record)"
  # Moved to a2, then stopped there: the new stop replaces the record, which
  # names only the account the latest run stopped on.
  printf 'instance=%s\nresumed_at=%s\n' "$CASE/a2" "$NOW" > "$HOME_DIR/state/fm-2.usage-limit"
  SIZE_NOW=$((NOW + 1800)) run_tool finish --task fm-2 || fail "finish exits 0"
  [ "$(last_record | jq -c '[.event, .account, .usage.weight]')" = "[\"finish\",\"$CASE/a2\",4]" ] ||
    fail "after a second stop finish must read the account that stop names: $(last_record)"
  printf 'instance=-\n' > "$HOME_DIR/state/fm-2.usage-limit"
  SIZE_NOW=$((NOW + 1800)) run_tool finish --task fm-2 || fail "finish exits 0"
  [ "$(last_record | jq -c '[.event, .account, .usage.weight]')" = "[\"finish\",\"$CASE/a1\",2]" ] ||
    fail "a stop that names no account leaves the task on its start account: $(last_record)"
  pass "finish reads the account a move put the task on, sized or named, and a sized move that never happened leaves it where it was"
}

test_finish_report_and_refit() {
  local out wt dir
  new_case finish
  sizing_config
  account "$CASE/a1" 50 300 50 48
  account "$CASE/a2" - 0 50 72
  pick fin-1 >/dev/null
  wt="$CASE/wt-fin-1"
  mkdir -p "$wt"
  printf 'kind=ship\nworktree=%s\n' "$wt" > "$HOME_DIR/state/fin-1.meta"
  printf 'window=five_hour\nmoved_to=%s\n' "$CASE/a2" > "$HOME_DIR/state/fin-1.usage-limit"
  dir="$CASE/a2/projects/$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')"
  mkdir -p "$dir"
  {
    jq -nc --arg ts "$(jq -nr "$((NOW + 60)) | todate")" '{type: "assistant", requestId: "a", timestamp: $ts,
      message: {model: "claude-opus-5-5", usage: {input_tokens: 1000000, output_tokens: 100000, cache_creation_input_tokens: 500000,
        cache_creation: {ephemeral_1h_input_tokens: 500000, ephemeral_5m_input_tokens: 0}, cache_read_input_tokens: 9000000}}}'
    jq -nc --arg ts "$(jq -nr "$((NOW + 1260)) | todate")" '{type: "assistant", requestId: "b", timestamp: $ts,
      message: {model: "claude-opus-5-5", usage: {input_tokens: 0, output_tokens: 50000}}}'
    printf 'not json\n'
    jq -nc --arg ts "$(jq -nr "$((NOW - 9999)) | todate")" '{type: "assistant", requestId: "old", timestamp: $ts,
      message: {model: "claude-opus-5-5", usage: {output_tokens: 9999999}}}'
  } > "$dir/s.jsonl"
  SIZE_NOW=$((NOW + 1800)) run_tool finish --task fin-1 || fail "finish exits 0"
  # 1M input * 4 + 0.5M 1-hour writes * 2 * 4 + 0.15M output * 20 = 4 + 4 + 3.
  [ "$(last_record | jq -c '[.event, .usage.weight, .usage.calls, .usage.busy_minutes, .cut_off, .cut_off_window, .duration_minutes, .moved_to]')" = "[\"finish\",11,2,10,true,\"five_hour\",30,\"$CASE/a2\"]" ] ||
    fail "finish records the actual weight, busy minutes, cut-off, move and duration: $(last_record)"
  [ "$(last_record | jq -r '.reading.measured')" = true ] || fail "finish keeps the account's reading"
  run_tool finish --task never-sized || fail "finish of a task never sized is a quiet no-op"
  [ "$(records | jq -r 'select(.task == "never-sized")' | wc -l | tr -d ' ')" = 0 ] || fail "a task never sized gets no record"
  out=$(run_tool report)
  assert_contains "$out" "starts 1 (0 explicit, 0 for a purpose, 0 on an unmeasured account), queued 0, finished 1" "the report counts starts and finishes"
  assert_contains "$out" "cut off by a usage limit: 1 of 1 finished (ship opus high)" "the report counts cut-offs"
  assert_contains "$out" "ship opus high: 1, 8 / 5, 11 / 11, 1 above" "the report sets the estimate against the actual"
  assert_contains "$out" "sizing step: median" "the report shows the sizing step's own cost"
  out=$(run_tool refit)
  assert_contains "$out" "no class has enough finished records yet" "refit needs enough records"
  out=$(run_tool refit --min 1 --write)
  assert_contains "$out" "ship opus high: n 1, p75 11, p90 11, busy_p90 10" "refit names the new figures"
  [ "$(jq -c '.classes[] | select(.kind == "ship" and .model == "opus") | [.p75, .p90, .busy_p90]' "$HOME_DIR/config/worker-sizing.json")" = '[11,11,10]' ] ||
    fail "refit --write updates the table"
  ls "$HOME_DIR/config/worker-sizing.json.bak-"* >/dev/null 2>&1 || fail "refit --write keeps a backup"

  # Review runs have no cleanup: refit reads a run picked over a day ago from
  # its own transcripts on the account it picked, and leaves a younger one out.
  local run old_dir new_dir
  for run in 01RUNOLD:$((NOW - 90000)) 01RUNNEW:$((NOW - 600)); do
    jq -nc --arg r "${run%%:*}" --arg a "$CASE/a1" --argjson ts "${run#*:}" '{event: "pipeline", ts: $ts, run: $r, account: $a}' \
      >> "$HOME_DIR/data/worker-sizing/records.jsonl"
  done
  old_dir="$CASE/a1/projects/-nm-worktrees-repo-01RUNOLD"
  new_dir="$CASE/a1/projects/-nm-worktrees-repo-01RUNNEW"
  mkdir -p "$old_dir" "$new_dir"
  {
    jq -nc --arg ts "$(jq -nr "$((NOW - 89000)) | todate")" '{type: "assistant", requestId: "p1", timestamp: $ts,
      message: {model: "claude-opus-5-5", usage: {output_tokens: 100000}}}'
    jq -nc --arg ts "$(jq -nr "$((NOW - 88880)) | todate")" '{type: "assistant", requestId: "p2", timestamp: $ts,
      message: {model: "claude-opus-5-5", usage: {output_tokens: 50000}}}'
  } > "$old_dir/s.jsonl"
  jq -nc --arg ts "$(jq -nr "$((NOW - 500)) | todate")" '{type: "assistant", requestId: "p3", timestamp: $ts,
    message: {model: "claude-opus-5-5", usage: {output_tokens: 900000}}}' > "$new_dir/s.jsonl"
  out=$(run_tool refit --min 1)
  # 0.15M output * 20 = 3; two calls two minutes apart.
  assert_contains "$out" "pipeline opus high: n 1, p75 3, p90 3, busy_p90 2" "refit sizes the pipeline class from finished review runs' transcripts"
  pass "cleanup records the actual, and report and refit read the records and review runs"
}

# --- through fm-spawn ---------------------------------------------------------

new_spawn_case() {
  new_case "$1"
  PROJ="$CASE/project"
  WT="$CASE/wt"
  FAKEBIN=$(fm_test_make_spawn_fakebin "$CASE/fake")
  # fm_test_run_spawn runs with HOME at $HOME_DIR/user-home.
  T3_FIX="$HOME_DIR/user-home/.t3"
  make_fakes "$FAKEBIN" "$CASE"
  fm_test_spawn_home "$HOME_DIR" claude
  fm_git_worktree "$PROJ" "$WT" "wt-$1"
  mkdir -p "$CASE/a1" "$CASE/a2"
  printf '{}\n' > "$CASE/a1/.credentials.json"
  printf '{}\n' > "$CASE/a2/.credentials.json"
  printf '%s\n' "$CASE/a1" "$CASE/a2" > "$HOME_DIR/config/claude-accounts"
}

spawn_ship() {  # <id> [fm-spawn args...]
  local id=$1
  shift
  fm_test_spawn_brief "$HOME_DIR" "$id"
  : > "$CASE/launch.log"
  FM_FAKE_LAUNCH_LOG="$CASE/launch.log" FM_SIZE_NOW=$NOW \
    fm_test_run_spawn "$HOME_DIR" "$WT" "$FAKEBIN" "$id" "$PROJ" --mode local-only --yolo off "$@"
}

test_spawn_starts_on_the_pick_or_defers() {
  local out rc line why
  new_spawn_case spawn
  sizing_config
  account "$CASE/a1" 50 300 50 48
  account "$CASE/a2" - 0 50 24
  out=$(spawn_ship sz-pick --model claude-opus-5-5 --effort high); rc=$?
  expect_code 0 "$rc" "a sized start launches: $out"
  assert_contains "$out" "sizing: start $CASE/a2" "the sizing lines reach the caller"
  assert_grep "account=$CASE/a2" "$HOME_DIR/state/sz-pick.meta" "the worker starts on the picked account"
  line=$(printf '%s\n' "$out" | grep '^spawned sz-pick ')
  why=$(jq -r 'select(.task == "sz-pick") | .why' "$HOME_DIR/data/worker-sizing/records.jsonl" | tail -1)
  case "$line" in *" sizing=\"$why\"") ;; *) fail "the spawned line does not end with the pick's reason \"$why\": $line" ;; esac
  assert_contains "$why" "fits; highest weekly score" "the reason is the decision's why"
  account "$CASE/a1" 12 90 50 48
  account "$CASE/a2" - 0 2 24
  out=$(spawn_ship sz-queue --model claude-opus-5-5 --effort high); rc=$?
  expect_code 76 "$rc" "no room defers the start: $out"
  assert_contains "$out" "deferred: task sz-queue was not launched and its backlog item stays queued" "the deferral is named"
  assert_absent "$HOME_DIR/state/sz-queue.meta" "a deferred start publishes no task record"
  [ ! -s "$CASE/launch.log" ] || fail "a deferred start launches nothing: $(cat "$CASE/launch.log")"
  out=$(spawn_ship sz-explicit --model claude-opus-5-5 --effort high --account "$CASE/a1"); rc=$?
  expect_code 0 "$rc" "an explicit account starts anyway: $out"
  assert_grep "account=$CASE/a1" "$HOME_DIR/state/sz-explicit.meta" "the explicit account is used"
  assert_contains "$(printf '%s\n' "$out" | grep '^spawned sz-explicit ')" ' sizing="chosen by firstmate; does not fit, starting anyway as chosen"' "the spawned line names an explicit choice"
  # A carve-out that decides the pick leads the spawned line's reason, so a
  # read of that line alone names it.
  carve a1 takes-every-job
  out=$(spawn_ship sz-carved --model claude-opus-5-5 --effort high); rc=$?
  expect_code 0 "$rc" "a carved-out start launches: $out"
  # The spawn makes the reason's double quotes single and keeps 240 characters.
  assert_contains "$(printf '%s\n' "$out" | grep '^spawned sz-carved ')" " sizing=\"carve-out $CASE/a1: takes every job, fit or not $(printf '%s' "$CARVED" | tr '"' "'")" \
    "the spawned line's reason names the carve-out that decided the pick first"
  rm -f "$HOME_DIR/config/reset-carve-outs"
  # A purpose's start goes to its fixed account, and the spawned line says why.
  purpose shareable-page "$CASE/a2"
  out=$(spawn_ship sz-page --model claude-opus-5-5 --effort high --for shareable-page); rc=$?
  expect_code 0 "$rc" "a purpose's start launches: $out"
  assert_grep "account=$CASE/a2" "$HOME_DIR/state/sz-page.meta" "the worker starts on the purpose's account"
  assert_contains "$(printf '%s\n' "$out" | grep '^spawned sz-page ')" " sizing=\"for shareable-page: $CASE/a2 $(printf '%s' "$PURPOSE_WORDS" | tr '"' "'")" \
    "the spawned line's reason names the purpose and his words"
  out=$(spawn_ship sz-page2 --model claude-opus-5-5 --for shareable-page --account "$CASE/a1"); rc=$?
  expect_code 1 "$rc" "--for beside --account refuses"
  assert_contains "$out" "--for picks the account itself" "the refusal says why"
  out=$(spawn_ship sz-t3flag --model claude-opus-5-5 --t3-instance claudeThird); rc=$?
  expect_code 1 "$rc" "--t3-instance refuses on a pane backend"
  assert_contains "$out" "--t3-instance applies only to backend=t3code" "the refusal names the backend"
  rm -f "$HOME_DIR/config/worker-sizing.json"
  out=$(spawn_ship sz-off --model claude-opus-5-5 --account "$CASE/a1"); rc=$?
  expect_code 0 "$rc" "without the file the spawn is unchanged: $out"
  assert_not_contains "$out" "sizing:" "without the file nothing is sized"
  assert_not_contains "$out" "sizing=" "without the file the spawned line names no sizing reason"
  out=$(spawn_ship sz-off-page --model claude-opus-5-5 --for shareable-page); rc=$?
  expect_code 1 "$rc" "--for without the file refuses"
  assert_contains "$out" "--for needs $HOME_DIR/config/worker-sizing.json" "the refusal names the file"
  pass "fm-spawn starts on the picked account and names why on its spawned line, defers a start with no room, keeps an explicit choice, and starts a purpose on its account"
}

test_t3_spawn_instance_rides_the_backend_lookup() {
  local out
  new_case t3-lookup
  printf 'claude=claudeAgent\n' > "$HOME_DIR/config/t3code-instances"
  out=$(FM_BACKEND_CONFIG_DIR="$HOME_DIR/config" bash -c '. "$1"; fm_backend_t3code_instance_id claude' _ "$ROOT/bin/backends/t3code.sh")
  assert_equals claudeAgent "$out" "the standing mapping answers without a per-start instance"
  out=$(FM_T3CODE_SPAWN_INSTANCE=claude=claudeThird FM_BACKEND_CONFIG_DIR="$HOME_DIR/config" \
    bash -c '. "$1"; fm_backend_t3code_instance_id claude; echo /; fm_backend_t3code_instance_id codex; echo /' _ "$ROOT/bin/backends/t3code.sh")
  assert_equals $'claudeThird/\n/' "$out" "a per-start instance answers for its own harness only"
  assert_grep "claude=claudeAgent" "$HOME_DIR/config/t3code-instances" "the standing mapping is never rewritten"
  pass "a per-start T3 instance overrides the standing mapping for that harness without rewriting it"
}

# pipeline_case <name>: two accounts, each naming a stand-in launcher that
# logs which account it is and the arguments it got, a no-mistakes home with
# run folders, and quota-axi only where quota_axi_path names it, as on a
# daemon whose PATH lacks it.
pipeline_case() {
  new_case "$1"
  sizing_config "[{\"id\":\"$CASE/a1\",\"plan\":\"small\",\"pipeline_launcher\":\"$CASE/launch-a1\"},{\"id\":\"$CASE/a2\",\"plan\":\"big\",\"pipeline_launcher\":\"$CASE/launch-a2\"}]"
  jq --arg qa "$CASE/qa/quota-axi" '. + {quota_axi_path: $qa}' "$HOME_DIR/config/worker-sizing.json" > "$CASE/c" &&
    mv "$CASE/c" "$HOME_DIR/config/worker-sizing.json"
  mkdir -p "$CASE/qa"
  mv "$FAKEBIN/quota-axi" "$CASE/qa/quota-axi"
  local a
  for a in a1 a2; do
    printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" %s "$*" >> %q\n' "$a" "$CASE/launched" > "$CASE/launch-$a"
    chmod +x "$CASE/launch-$a"
  done
  mkdir -p "$CASE/nm/worktrees/repo/01RUNA/sub" "$CASE/nm/worktrees/repo/01RUNB" "$CASE/nm/worktrees/repo/01RUNC" "$CASE/elsewhere"
  LAUNCH_PATH="$FAKEBIN:$(dirname "$(command -v jq)"):/usr/bin:/bin"
}

# launch <folder> [claude args...]: start the pipeline's claude launcher there
# as the no-mistakes daemon does, in the case's home.
launch() {
  local dir=$1
  shift
  ( cd "$dir" && env -i HOME="$USER_HOME" PATH="$LAUNCH_PATH" NM_HOME="$CASE/nm" FM_HOME=/nonexistent \
      FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
      FM_SIZE_NOW="${SIZE_NOW:-$NOW}" FM_CARVE_OUT_NOW="${SIZE_NOW:-$NOW}" ${RUN_TMPDIR:+TMPDIR="$RUN_TMPDIR"} \
      "$ROOT/bin/fm-nm-claude.sh" "$@" )
}
pipeline_records() { jq -c 'select(.event == "pipeline")' "$HOME_DIR/data/worker-sizing/records.jsonl" 2>/dev/null; }
reads() { wc -l < "$CASE/reads" 2>/dev/null | tr -d ' '; }

test_pipeline_run_picks_once_and_keeps_its_account() {
  local rc rec n
  pipeline_case pipeline-pick
  if env PATH="$LAUNCH_PATH" bash -c 'command -v quota-axi' >/dev/null 2>&1; then
    fail "the launch PATH must lack quota-axi for this test to prove quota_axi_path"
  fi
  account "$CASE/a1" 90 300 90 48
  account "$CASE/a2" - 0 90 24
  launch "$CASE/nm/worktrees/repo/01RUNA/sub" -p "review this" --model opus; rc=$?
  expect_code 0 "$rc" "the launcher returns the agent's own status"
  assert_equals "a2 -p review this --model opus" "$(cat "$CASE/launched")" "the run starts on the highest-ranked account where a review fits, arguments untouched"
  rec=$(pipeline_records | tail -1)
  [ "$(printf '%s' "$rec" | jq -r '[.run, .account, .launcher, .fallback, .class.kind, (.accounts | length)] | join(" ")')" = "01RUNA $CASE/a2 $CASE/launch-a2 false pipeline 2" ] ||
    fail "the pick is recorded with its run, account, launcher and the pipeline class: $rec"
  assert_contains "$(printf '%s' "$rec" | jq -r .why)" "highest weekly score of the accounts that fit, 12.6 on all_models" "the record says why"
  assert_grep "account=$CASE/a2" "$HOME_DIR/state/worker-sizing/pipeline/01RUNA" "the run's pick is kept for its later starts"
  n=$(reads)

  # Mid-run the other account becomes the higher-scoring one: the run stays.
  account "$CASE/a1" 90 300 90 12
  launch "$CASE/nm/worktrees/repo/01RUNA" --resume x
  assert_equals "a2 --resume x" "$(tail -1 "$CASE/launched")" "a later start of the same run stays on its account"
  assert_equals "$n" "$(reads)" "a later start reads no quota"
  assert_equals 1 "$(pipeline_records | wc -l | tr -d ' ')" "and records no second pick"

  launch "$CASE/nm/worktrees/repo/01RUNB" -p next
  assert_equals "a1 -p next" "$(tail -1 "$CASE/launched")" "a new run picks afresh"

  # Two first starts of one run at once still land on one account.
  printf 'sleep 1\n' >> "$CASE/qa/quota-axi"
  launch "$CASE/nm/worktrees/repo/01RUNC" one &
  launch "$CASE/nm/worktrees/repo/01RUNC" two
  wait
  [ "$(grep -E ' (one|two)$' "$CASE/launched" | cut -d' ' -f1 | sort -u | wc -l | tr -d ' ')" = 1 ] ||
    fail "simultaneous first starts of one run split across accounts: $(cat "$CASE/launched")"
  assert_equals 1 "$(pipeline_records | jq -r 'select(.run == "01RUNC") | .run' | wc -l | tr -d ' ')" "one pick is recorded for the run"
  pass "a review run picks the highest-ranked account where it fits at its first claude start and keeps it for the whole run"
}

test_pipeline_falls_back_and_never_stops_a_review() {
  local rec rc
  pipeline_case pipeline-fallback
  # Both accounts are short: a review cannot wait, so the highest-ranked one.
  account "$CASE/a1" 12 300 5 48
  account "$CASE/a2" - 0 3 24
  launch "$CASE/nm/worktrees/repo/01RUNA"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "with no room anywhere the review runs on the highest-ranked account"
  rec=$(pipeline_records | tail -1)
  [ "$(printf '%s' "$rec" | jq -r '[.decision, .fallback] | join(" ")')" = "queue false" ] || fail "the record keeps the would-be queue: $rec"
  assert_contains "$(printf '%s' "$rec" | jq -r .why)" "no account fits now and a review cannot wait, so the highest-ranked account, weekly score 0.42 on all_models" "the record says why"

  # No quota can be read: stay on the most recent pick, and say so.
  rm -f "$CASE/a1/quota.json" "$CASE/a2/quota.json"
  launch "$CASE/nm/worktrees/repo/01RUNB"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "unreadable quota keeps the most recent pick"
  rec=$(pipeline_records | tail -1)
  [ "$(printf '%s' "$rec" | jq -r '.fallback')" = true ] || fail "the record marks the fallback: $rec"
  assert_contains "$(printf '%s' "$rec" | jq -r .why)" "quota could not be read ($CASE/a1: quota-axi could not measure it; $CASE/a2: quota-axi could not measure it); staying on the most recent pick, $CASE/a2, from run 01RUNA" "the record says quota could not be read and what it fell back to"

  # Outside a run folder: the most recent pick, nothing recorded.
  launch "$CASE/elsewhere" --version
  assert_equals "a2 --version" "$(tail -1 "$CASE/launched")" "a start outside a run uses the most recent pick"
  assert_equals 2 "$(pipeline_records | wc -l | tr -d ' ')" "and records nothing"

  # With no earlier pick, unreadable quota takes the first account of the ranking.
  rm -rf "${HOME_DIR:?}/state/worker-sizing/pipeline"
  launch "$CASE/nm/worktrees/repo/01RUNC"
  assert_equals "a1 " "$(tail -1 "$CASE/launched")" "with nothing to stay on, the first ranked account"
  assert_contains "$(pipeline_records | tail -1 | jq -r .why)" "no earlier pick to stay on, so $CASE/a1" "the record says so"

  # A malformed sizing file and no earlier pick: claude still starts.
  rm -rf "${HOME_DIR:?}/state/worker-sizing/pipeline"
  printf '{' > "$HOME_DIR/config/worker-sizing.json"
  rm -f "$CASE/claude-worker"
  launch "$CASE/nm/worktrees/repo/01RUNA/sub" -p x; rc=$?
  expect_code 0 "$rc" "claude still starts"
  assert_grep "CLAUDE_CONFIG_DIR=unset" "$CASE/claude-worker" "with no launcher to name, claude on PATH runs"
  pass "a review never waits or stops: no room runs on the highest-ranked account, unreadable quota stays on the most recent pick"
}

# stale_readings [seconds] [instance]: age every saved T3 reading in the case
# (or that one instance's) by that many seconds (default an hour), past
# bin/fm-quota.sh's limit, as on 7 Dec when the readings were hours old. No
# T3 is signed in here, so each stays last known.
stale_readings() {
  local f at
  at=$(jq -nr --argjson s "${1:-3600}" 'now - $s | strftime("%Y-%m-%dT%H:%M:%S.000Z")')
  for f in "$T3_FIX"/caches/${2:-*}.json; do
    jq --arg at "$at" '.usageLimits.checkedAt = $at' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  done
}

test_pipeline_sizes_on_last_known_figures_and_never_lands_on_an_account_known_out() {
  local rec
  pipeline_case pipeline-out
  # As on 7 Dec: the night's reviews went to a1, which then ran out of its week.
  account "$CASE/a1" 90 300 90 48 - 0.9
  account "$CASE/a2" - 0 60 48 - 0.2
  launch "$CASE/nm/worktrees/repo/01RUNA"
  assert_equals "a1 " "$(tail -1 "$CASE/launched")" "the first run picks a1"

  # Every reading is now an hour old and T3 cannot read again; a1's last one
  # shows its week gone. The review is sized on those last-known figures.
  account "$CASE/a1" 90 300 1 48 - 0.9
  account "$CASE/a2" - 0 60 48 - 0.2
  stale_readings
  launch "$CASE/nm/worktrees/repo/01RUNB"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "a rerun on last-known readings landed on the account they show out"
  rec=$(pipeline_records | tail -1)
  [ "$(printf '%s' "$rec" | jq -r '[.fallback, .last_known, .decision] | join(" ")')" = "false true start" ] ||
    fail "the record does not say it sized on last-known figures, not as a fallback: $rec"
  assert_contains "$(printf '%s' "$rec" | jq -r .why)" "on last-known figures 60 min old, as no account that fits has measured ones (claude on T3 instance a2: T3 reading is 60m old, over the 10m limit" \
    "the record does not say how old the figures were and why"
  [ "$(printf '%s' "$rec" | jq -r '[.accounts[].reading.trust] | unique | join(" ")')" = last-known ] ||
    fail "each account's reading is not flagged last known: $rec"

  # Nothing fits on them either: still not the account that is out.
  account "$CASE/a1" 90 300 2 1 - 0.9
  account "$CASE/a2" - 0 3 48 - 0.2
  stale_readings
  launch "$CASE/nm/worktrees/repo/01RUNC"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "with nothing fitting, the review started on the account that is out"
  assert_contains "$(pipeline_records | tail -1 | jq -r .why)" "but $CASE/a1 has no more of its week than the reserve, so $CASE/a2" "the record does not say why it passed over the top account"

  # Fresh readings, nothing fits: the highest score is out, so the next one.
  # An hour from its reset, the reserve's 2% left ranks first (7 December's
  # shape): the ranking alone would start the review there.
  account "$CASE/a1" 90 300 2 1 - 5
  account "$CASE/a2" - 0 3 48 - 0.2
  mkdir -p "$CASE/nm/worktrees/repo/01RUNE"
  launch "$CASE/nm/worktrees/repo/01RUNE"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "a review that cannot wait started on the account that is out"
  assert_contains "$(pipeline_records | tail -1 | jq -r .why)" "but $CASE/a1 has no more of its week than the reserve, so $CASE/a2" "the record does not say why it passed over the top account"
  [ "$(pipeline_records | tail -1 | jq -r .last_known)" = false ] || fail "a pick on measured figures is flagged last known"
  pass "a review sizes on last-known figures when T3 cannot read again, and never lands on an account they show out while another is not"
}

test_pipeline_fallback_honours_carve_outs() {
  local rec
  pipeline_case pipeline-carved
  # With no carve-out, a1 (90% left, 2 days) outscores a2 (30%, 1 day).
  account "$CASE/a1" 90 300 90 48
  account "$CASE/a2" - 0 30 24
  launch "$CASE/nm/worktrees/repo/01RUNA"
  assert_equals "a1 " "$(tail -1 "$CASE/launched")" "the first run picks a1"

  # Every reading 11 minutes old, as on 7 Dec, and a2 carved out: on those
  # last-known figures the carve-out takes the review.
  carve a2 takes-every-job
  stale_readings 660
  launch "$CASE/nm/worktrees/repo/01RUNB"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "on last-known readings a review ignored the standing carve-out"
  assert_contains "$(pipeline_records | tail -1 | jq -r .why)" "carve-out $CASE/a2: takes every job, fit or not" "the record does not name the carve-out"
  assert_contains "$(pipeline_records | tail -1 | jq -r .why)" "on last-known figures 11 min old" "the record does not say the figures were last known"

  # No reading at all: the carved-out account goes before the most recent pick.
  printf '01RUNA\n' > "$HOME_DIR/state/worker-sizing/pipeline/.last"
  rm -f "$CASE/a1/quota.json" "$CASE/a2/quota.json"
  launch "$CASE/nm/worktrees/repo/01RUNC"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "with no reading a review stayed on the most recent pick over a standing carve-out"
  rec=$(pipeline_records | tail -1)
  assert_contains "$(printf '%s' "$rec" | jq -r .why)" "quota could not be read" "the record does not say quota could not be read"
  assert_contains "$(printf '%s' "$rec" | jq -r .why)" "carve-out $CASE/a2 puts it first (bin/fm-reset-carve-out.sh list)" "the record does not say the carve-out chose it"
  [ "$(printf '%s' "$rec" | jq -r .fallback)" = true ] || fail "the record does not mark the fallback: $rec"

  # No sizing pass at all: the carve-out is still found by name.
  mkdir -p "$CASE/nm/worktrees/repo/01RUND"
  RUN_TMPDIR="$CASE/no-such-folder" launch "$CASE/nm/worktrees/repo/01RUND"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "with no sizing pass a review ignored the standing carve-out"
  assert_contains "$(pipeline_records | tail -1 | jq -r .why)" "no scratch directory" "the record does not say sizing could not run"
  pass "a review's fallbacks put an account with a standing carve-out first, with last-known readings, no readings, or no sizing pass"
}

test_pipeline_runs_count_on_their_own_pick() {
  local out
  pipeline_case pipeline-count
  account "$CASE/a1" 90 300 90 48
  account "$CASE/a2" - 0 90 24
  running_ship gated "$CASE/a1" claude-opus-5-5 0
  printf 'mode=no-mistakes\nbranch=fm/gated\n' >> "$HOME_DIR/state/gated.meta"
  cat > "$FAKEBIN/no-mistakes" <<'SH'
#!/usr/bin/env bash
[ "$1 $2" = "axi status" ] || exit 2
printf 'runs[2]{id,branch,status,head,pr}:\n  "01RUNA",fm/gated,running,abc,""\n  "01RUNOLD",fm/gated,completed,abd,""\n'
SH
  chmod +x "$FAKEBIN/no-mistakes"
  nm_config "$ROOT/bin/fm-nm-claude.sh"
  out=$(pick cnt-1 2>&1)
  assert_contains "$out" "sizing: no-mistakes run of gated not counted: it has not picked its account yet" "a run before its first claude start is not placed"
  launch "$CASE/nm/worktrees/repo/01RUNA"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "the run picked the highest-ranked account"
  pick cnt-2 >/dev/null 2>&1
  assert_equals "$CASE/a2" "$(pipeline_record_account)" "the executing run is held on the account it picked, not one the config names"
  [ "$(last_record | jq -r '.running[] | select(.source == "pipeline") | .run')" = 01RUNA ] || fail "the held run is named: $(last_record | jq -c .running)"
  # A local-only nightly review drives its own run, which counts the same way.
  sed -i.bak 's/^mode=no-mistakes$/mode=local-only/' "$HOME_DIR/state/gated.meta"
  pick cnt-3 >/dev/null 2>&1
  assert_equals "" "$(pipeline_record_account)" "an ordinary local-only task's run was counted"
  printf 'nightly_review=1\n' >> "$HOME_DIR/state/gated.meta"
  pick cnt-4 >/dev/null 2>&1
  assert_equals "$CASE/a2" "$(pipeline_record_account)" "a local-only nightly review's run is not counted against the account it picked"
  pass "a running review, a local-only nightly review's included, is counted against the account its run picked"
}

test_absent_config_reads_nothing
test_fit_picks_the_highest_weekly_score
test_fit_ranks_unknown_weekly_score_last
test_an_untouched_five_hour_window_does_not_outrank_the_week
test_an_account_near_its_weekly_reset_outranks_the_same_leftover
test_the_last_day_is_a_cliff
test_todays_accounts_rank_before_a_fresh_week
test_the_last_day_never_piles_work_past_what_fits
test_a_carve_out_that_takes_every_job_skips_the_fit
test_a_first_in_line_carve_out_must_fit
test_a_malformed_carve_out_file_ranks_on_real_figures
test_fit_tie_picks_the_soonest_weekly_reset
test_no_fit_queues_until_the_soonest_reset
test_running_work_is_counted
test_pipeline_runs_count_on_the_launchers_account
test_pipeline_run_picks_once_and_keeps_its_account
test_pipeline_falls_back_and_never_stops_a_review
test_pipeline_sizes_on_last_known_figures_and_never_lands_on_an_account_known_out
test_pipeline_fallback_honours_carve_outs
test_pipeline_runs_count_on_their_own_pick
test_fable_allowance_is_checked
test_unmeasured_account_proceeds_with_a_warning
test_eleven_minute_old_figures_rank_as_last_known
test_no_account_measured_still_honours_carve_outs
test_a_start_sizing_cannot_run_for_still_honours_carve_outs
test_explicit_account_wins_and_is_recorded
test_a_purpose_starts_on_its_account
test_a_move_never_returns_to_the_stopped_account_or_queues
test_a_headless_run_goes_where_a_worker_would_start
test_the_account_two_morning_follows_the_field
test_a_malformed_config_is_an_error
test_t3_accounts_are_instances_with_their_own_login_folders
test_t3_data_folder_is_the_signed_in_servers
test_finish_reads_the_account_a_move_put_the_task_on
test_finish_report_and_refit
test_spawn_starts_on_the_pick_or_defers
test_t3_spawn_instance_rides_the_backend_lookup

echo "# all fm-size tests passed"
