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

# account <dir> <five|-> <five-reset-min> <week> <week-reset-hours> [fable|-] [weekly|unknown|bm=<burn>] [spendPriority]
# The all_models scope is bounded by the 5-hour window (when given) and the
# week. Its weekly score defaults to 1: the week's burn multiple is solved for
# that score (so it can come out unphysical; only the score matters), bm=<burn>
# gives the burn multiple itself, and unknown leaves the week with no pace.
# The 5-hour window carries no pace, and quota-axi's own spendPriority (the
# last argument, else the weekly score) is published beside them unused, so
# only the week can rank. <dir> is a login folder, $CASE/ordinary standing for
# the ordinary login; T3_FIX gets an instance named after it that reads that
# login.
account() {
  local dir=$1 five=$2 five_min=$3 week=$4 week_h=$5 fable=${6:--} weekly=${7:-1} spend=${8:-}
  mkdir -p "$dir"
  jq -n --arg five "$five" --argjson five_at "$((NOW + five_min * 60))" --arg week "$week" \
    --argjson week_at "$((NOW + week_h * 3600))" --argjson week_h "$week_h" --arg fable "$fable" \
    --arg weekly "$weekly" --arg spend "${spend:-$weekly}" '
    def at($at): $at | todate | sub("Z$"; ".123456+00:00");
    def win($id; $kind; $pct; $at): if $pct == "-" then [] else [{id: $id, kind: $kind, percentRemaining: ($pct | tonumber), resetsAt: at($at)}] end;
    (100 * $week_h * 3600 / 604800) as $left_time |
    ($week | tonumber) as $w |
    (if $weekly == "unknown" then {status: "unknown", reason: "missing_usage"}
     else {status: "behind", timeRemainingPercent: $left_time, cycleSeconds: 604800,
       burnMultiple: (if ($weekly | startswith("bm=")) then ($weekly | ltrimstr("bm=") | tonumber)
                      else $w / $left_time - ($weekly | tonumber) end)} end) as $pace |
    {schemaVersion: 5, providers: [{provider: "claude", state: {status: "fresh"},
      windows: (win("five_hour"; "session"; $five; $five_at) + [win("seven_day"; "weekly"; $week; $week_at)[] | . + {pace: $pace}]
        + win("model:fable"; "model"; $fable; $week_at)),
      quotaSemantics: {status: "known", effectiveAvailability: [{scope: "all_models", status: "known",
        boundedBy: ((if $five == "-" then [] else ["five_hour"] end) + ["seven_day"]),
        effectivePercentRemaining: $w, runway: {status: "through_reset"},
        selection: (if ($spend | test("^-?[0-9.]+$") | not) then {status: "unknown"} else {status: "known", spendPriority: ($spend | tonumber)} end)}]}}]}' > "$dir/quota.json"
  [ -z "$T3_FIX" ] || fm_test_t3_reading "$T3_FIX" "$(basename "$dir")" claudeAgent \
    "$([ "$dir" = "$CASE/ordinary" ] || printf '%s' "$dir")" "$CASE/t3-map" "$dir"
}

run_tool() {
  env -i HOME="$USER_HOME" PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" FM_SIZE_NOW="${SIZE_NOW:-$NOW}" "$TOOL" "$@"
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
  account "$CASE/a1" 50 300 50 48 - 0.4
  account "$CASE/a2" - 0 50 24 - -0.3
  out=$(run_tool pick --task fit-1 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "stdout is the under-paced account, though the over-paced one resets sooner"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/a1 (small) | 5h 50-0 held-10 reserve, needs 8: ok | week 50-0 held-2 reserve, needs 0.8: ok | 0 running | weekly score 0.4 (all_models)" "one line per account, with its weekly score"
  assert_contains "$(cat "$CASE/err")" "sizing: $CASE/a2 (big) | 5h not reported, unchecked | week 50-0 held-2 reserve, needs 0.6: ok" "a reading with no 5-hour window says that window went unchecked"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a1 - fits; highest weekly score of the accounts that fit, 0.4 on all_models" "the decision line names the pick and its weekly score"
  [ "$(wc -l < "$CASE/err" | tr -d ' ')" = 3 ] || fail "two accounts print three lines: $(cat "$CASE/err")"
  [ "$(last_record | jq -r '[.event, .decision, .account, .class.match, .lines, .weekly.value, .weekly.scope] | join(" ")')" = "start start $CASE/a1 exact 3 0.4 all_models" ] ||
    fail "the start record names the decision, the account, the class and the weekly score used: $(last_record)"
  [ "$(last_record | jq -c '[.accounts[].weekly.value]')" = "[0.4,-0.3]" ] || fail "the record keeps every account's weekly score: $(last_record)"
  [ "$(last_record | jq '.accounts | length')" = 2 ] || fail "the record keeps every account's reading"
  assert_grep "$CASE/a1|--provider claude --full --json" "$CASE/reads" "each account is read once, from T3's reading of its login"
  pass "a job that fits starts on the fitting account with the highest weekly score, not the soonest reset, and the pick is recorded"
}

test_fit_ranks_unknown_weekly_score_last() {
  local out rc
  new_case fit-unknown
  sizing_config
  account "$CASE/a1" 50 300 50 48 - -0.5
  account "$CASE/a2" - 0 50 24 - unknown
  out=$(run_tool pick --task fit-2 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "a measured weekly score, even overdrawn, ranks before an unknown one"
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
  account "$CASE/a1" 100 300 90 48 - 0.2 1
  account "$CASE/a2" 50 300 50 24 - 0.85 0.82
  out=$(run_tool pick --task fit-5 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "the higher weekly score wins over a perfect 5-hour window"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a2 - fits; highest weekly score of the accounts that fit, 0.85 on all_models" "the decision names the weekly score"
  pass "an untouched 5-hour window does not outrank an account whose weekly score is higher"
}

test_an_account_near_its_weekly_reset_outranks_the_same_leftover() {
  local out rc
  new_case fit-reset
  sizing_config
  # Both weeks project 6 points to reach reset unused at a burn multiple of
  # 0.98 (13 - 0.98 x 7.14 and 62 - 0.98 x 57.14); a1 resets in 12 hours, a2
  # in 96.
  account "$CASE/a1" - 0 13 12 - bm=0.98
  account "$CASE/a2" - 0 62 96 - bm=0.98
  out=$(run_tool pick --task fit-6 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a1" "$out" "the same leftover with less of the week to spend it scores higher"
  assert_contains "$(cat "$CASE/err")" "| weekly score 0.84 (all_models)" "the near-reset account's score"
  assert_contains "$(cat "$CASE/err")" "| weekly score 0.105 (all_models)" "the far-from-reset account's score"
  pass "an account near its weekly reset outranks one with the same projected leftover further from reset"
}

test_fit_tie_picks_the_soonest_weekly_reset() {
  local out rc
  new_case fit-tie
  sizing_config
  account "$CASE/a1" 50 300 50 48
  account "$CASE/a2" - 0 50 24
  out=$(run_tool pick --task fit-3 --kind ship --model claude-opus-5-5 --effort high --backend tmux 2>"$CASE/err"); rc=$?
  expect_code 0 "$rc" "a job that fits starts: $(cat "$CASE/err")"
  assert_equals "$CASE/a2" "$out" "a weekly score tie goes to the soonest weekly reset"
  assert_contains "$(cat "$CASE/err")" "sizing: start $CASE/a2 - fits; highest weekly score of the accounts that fit, 1 on all_models; tied, soonest weekly reset" "the decision line names the tie"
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
  dir="$CASE/a1/projects/$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')"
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
  assert_contains "$out" "starts 1 (0 explicit, 0 on an unmeasured account), queued 0, finished 1" "the report counts starts and finishes"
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
  pass "cleanup records the actual, and report and refit read the records"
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
  local out rc
  new_spawn_case spawn
  sizing_config
  account "$CASE/a1" 50 300 50 48
  account "$CASE/a2" - 0 50 24
  out=$(spawn_ship sz-pick --model claude-opus-5-5 --effort high); rc=$?
  expect_code 0 "$rc" "a sized start launches: $out"
  assert_contains "$out" "sizing: start $CASE/a2" "the sizing lines reach the caller"
  assert_grep "account=$CASE/a2" "$HOME_DIR/state/sz-pick.meta" "the worker starts on the picked account"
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
  out=$(spawn_ship sz-t3flag --model claude-opus-5-5 --t3-instance claudeThird); rc=$?
  expect_code 1 "$rc" "--t3-instance refuses on a pane backend"
  assert_contains "$out" "--t3-instance applies only to backend=t3code" "the refusal names the backend"
  rm -f "$HOME_DIR/config/worker-sizing.json"
  out=$(spawn_ship sz-off --model claude-opus-5-5 --account "$CASE/a1"); rc=$?
  expect_code 0 "$rc" "without the file the spawn is unchanged: $out"
  assert_not_contains "$out" "sizing:" "without the file nothing is sized"
  pass "fm-spawn starts on the picked account, defers a start with no room, and keeps an explicit choice"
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
      FM_SIZE_NOW="${SIZE_NOW:-$NOW}" "$ROOT/bin/fm-nm-claude.sh" "$@" )
}
pipeline_records() { jq -c 'select(.event == "pipeline")' "$HOME_DIR/data/worker-sizing/records.jsonl" 2>/dev/null; }
reads() { wc -l < "$CASE/reads" 2>/dev/null | tr -d ' '; }

test_pipeline_run_picks_once_and_keeps_its_account() {
  local rc rec n
  pipeline_case pipeline-pick
  if env PATH="$LAUNCH_PATH" bash -c 'command -v quota-axi' >/dev/null 2>&1; then
    fail "the launch PATH must lack quota-axi for this test to prove quota_axi_path"
  fi
  account "$CASE/a1" 90 300 90 48 - 0.2
  account "$CASE/a2" - 0 90 24 - 0.6
  launch "$CASE/nm/worktrees/repo/01RUNA/sub" -p "review this" --model opus; rc=$?
  expect_code 0 "$rc" "the launcher returns the agent's own status"
  assert_equals "a2 -p review this --model opus" "$(cat "$CASE/launched")" "the run starts on the most under-paced account where a review fits, arguments untouched"
  rec=$(pipeline_records | tail -1)
  [ "$(printf '%s' "$rec" | jq -r '[.run, .account, .launcher, .fallback, .class.kind, (.accounts | length)] | join(" ")')" = "01RUNA $CASE/a2 $CASE/launch-a2 false pipeline 2" ] ||
    fail "the pick is recorded with its run, account, launcher and the pipeline class: $rec"
  assert_contains "$(printf '%s' "$rec" | jq -r .why)" "highest weekly score of the accounts that fit, 0.6 on all_models" "the record says why"
  assert_grep "account=$CASE/a2" "$HOME_DIR/state/worker-sizing/pipeline/01RUNA" "the run's pick is kept for its later starts"
  n=$(reads)

  # Mid-run the other account becomes the more under-paced one: the run stays.
  account "$CASE/a1" 90 300 90 48 - 0.9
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
  pass "a review run picks the most under-paced account where it fits at its first claude start and keeps it for the whole run"
}

test_pipeline_falls_back_and_never_stops_a_review() {
  local rec rc
  pipeline_case pipeline-fallback
  # Both accounts are short: a review cannot wait, so the most under-paced one.
  account "$CASE/a1" 12 300 90 48 - 0.1
  account "$CASE/a2" - 0 3 24 - 0.5
  launch "$CASE/nm/worktrees/repo/01RUNA"
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "with no room anywhere the review runs on the most under-paced account"
  rec=$(pipeline_records | tail -1)
  [ "$(printf '%s' "$rec" | jq -r '[.decision, .fallback] | join(" ")')" = "queue false" ] || fail "the record keeps the would-be queue: $rec"
  assert_contains "$(printf '%s' "$rec" | jq -r .why)" "no account fits now and a review cannot wait, so the most under-paced account, weekly score 0.5 on all_models" "the record says why"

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
  pass "a review never waits or stops: no room runs on the most under-paced account, unreadable quota stays on the most recent pick"
}

test_pipeline_runs_count_on_their_own_pick() {
  local out
  pipeline_case pipeline-count
  account "$CASE/a1" 90 300 90 24 - 0.2
  account "$CASE/a2" - 0 90 48 - 0.6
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
  assert_equals "a2 " "$(tail -1 "$CASE/launched")" "the run picked the under-paced account"
  pick cnt-2 >/dev/null 2>&1
  assert_equals "$CASE/a2" "$(pipeline_record_account)" "the executing run is held on the account it picked, not one the config names"
  [ "$(last_record | jq -r '.running[] | select(.source == "pipeline") | .run')" = 01RUNA ] || fail "the held run is named: $(last_record | jq -c .running)"
  pass "a running review is counted against the account its run picked"
}

test_absent_config_reads_nothing
test_fit_picks_the_highest_weekly_score
test_fit_ranks_unknown_weekly_score_last
test_an_untouched_five_hour_window_does_not_outrank_the_week
test_an_account_near_its_weekly_reset_outranks_the_same_leftover
test_fit_tie_picks_the_soonest_weekly_reset
test_no_fit_queues_until_the_soonest_reset
test_running_work_is_counted
test_pipeline_runs_count_on_the_launchers_account
test_pipeline_run_picks_once_and_keeps_its_account
test_pipeline_falls_back_and_never_stops_a_review
test_pipeline_runs_count_on_their_own_pick
test_fable_allowance_is_checked
test_unmeasured_account_proceeds_with_a_warning
test_explicit_account_wins_and_is_recorded
test_a_malformed_config_is_an_error
test_t3_accounts_are_instances_with_their_own_login_folders
test_t3_data_folder_is_the_signed_in_servers
test_finish_report_and_refit
test_spawn_starts_on_the_pick_or_defers
test_t3_spawn_instance_rides_the_backend_lookup

echo "# all fm-size tests passed"
